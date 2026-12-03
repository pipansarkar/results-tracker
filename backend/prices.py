"""Two years of daily closing prices for every NSE stock, from the free
bhavcopy files, plus price signals for the screener.

Storage: one Firestore doc per half-month, prices/{YYYY-MM}{a|b}
  {"days": [...], "blob": base64(zlib(json({day: {symbol: [close, value_lakh, prev_close]}})))}
prev_close is NSE's previous close *adjusted for splits/bonuses on that
day*, so dividing it by the stored close of the previous day gives the
exact corporate-action factor.
"""
from __future__ import annotations

import base64
import csv
import io
import json
import logging
import zipfile
import zlib
from bisect import bisect_left, bisect_right
from datetime import date, timedelta
from statistics import median, pstdev
from typing import Dict, List, Optional, Tuple

log = logging.getLogger("pipeline")

HIST_DAYS = 730
BHAV_URL = "https://nsearchives.nseindia.com/content/cm/BhavCopy_NSE_CM_0_0_0_{d}_F_0000.csv.zip"
SERIES = ("EQ", "BE", "BZ")
ADJ_MIN = 0.03  # previous-close changes smaller than this are rounding / dividends


def doc_id(d: date) -> str:
    return f"{d:%Y-%m}{'a' if d.day <= 15 else 'b'}"


def parse_bhav(raw: bytes) -> Dict[str, list]:
    z = zipfile.ZipFile(io.BytesIO(raw))
    text = z.read(z.namelist()[0]).decode("utf-8", errors="replace")
    out: Dict[str, list] = {}
    for r in csv.DictReader(io.StringIO(text)):
        if r.get("SctySrs") not in SERIES:
            continue
        try:
            close = round(float(r["ClsPric"]), 2)
            value = round(float(r.get("TtlTrfVal") or 0) / 1e5)  # ₹ lakh
            prev = round(float(r.get("PrvsClsgPric") or 0), 2)
        except (TypeError, ValueError):
            continue
        if close > 0:
            out[r["TckrSymb"]] = [close, value, prev]
    return out


def fetch_day(nse, d: date) -> Optional[Dict[str, list]]:
    """That day's prices, or None when there is no file (holiday / not out yet)."""
    try:
        raw = nse.download(BHAV_URL.format(d=d.strftime("%Y%m%d")))
        return parse_bhav(raw) or None
    except Exception:
        return None


def pack(days: Dict[str, Dict[str, list]]) -> Dict:
    raw = json.dumps(days, separators=(",", ":")).encode()
    return {"days": sorted(days), "blob": base64.b64encode(zlib.compress(raw, 9)).decode()}


def unpack(doc: Optional[Dict]) -> Dict[str, Dict[str, list]]:
    if not doc or not doc.get("blob"):
        return {}
    return json.loads(zlib.decompress(base64.b64decode(doc["blob"])))


# Price factors of real NSE splits (1:2, 1:4, 1:5, 1:10, 2:5), bonus issues
# (1:1, 1:2, 1:3, 1:4, 1:5, 2:1, 3:1, 3:2, 1:10) and their reverse (consolidations).
_CA_RATIOS = sorted({1 / 2, 1 / 4, 1 / 5, 1 / 10, 2 / 5, 2 / 3, 3 / 4, 4 / 5, 5 / 6, 1 / 3, 10 / 11}
                    | {2.0, 4.0, 5.0, 10.0, 2.5})


def _clean_ratio(r: float, tol: float = 0.015) -> bool:
    """True if r matches a typical split / bonus / consolidation factor."""
    return any(abs(r - x) <= tol * x for x in _CA_RATIOS)


class History:
    """All stored days, with split/bonus-adjusted series per symbol."""

    def __init__(self, days: Dict[str, Dict[str, list]]):
        self.days = dict(sorted(days.items()))
        self.dates = list(self.days)

    @classmethod
    def load(cls, store, today: date) -> "History":
        cutoff = doc_id(today - timedelta(days=HIST_DAYS + 20))
        days: Dict[str, Dict[str, list]] = {}
        for did, doc in store.list("prices"):
            if did >= cutoff:
                days.update(unpack(doc))
        return cls(days)

    def series(self, sym: str) -> Tuple[List[str], List[float], List[float]]:
        """(dates, adjusted closes, traded value ₹ lakh), oldest first."""
        ds, cl, val, factors = [], [], [], []
        last = last_idx = None
        for idx, d in enumerate(self.dates):
            row = self.days[d].get(sym)
            if not row:
                continue
            close, value, prev = row[0], row[1], row[2] if len(row) > 2 else 0
            f = 1.0
            # NSE's previous close is the stock's own last traded close, so a
            # mismatch means a split/bonus. Thinly traded stocks skip days: across
            # such a gap, accept only clean split/bonus ratios (1:2, 1:5, 2:3...).
            if last and prev > 0:
                r = prev / last
                if abs(r - 1) > ADJ_MIN and (last_idx == idx - 1 or _clean_ratio(r)):
                    f = r  # split / bonus on this day: scale earlier prices
            factors.append(f)
            ds.append(d)
            cl.append(close)
            val.append(value)
            last, last_idx = close, idx
        # Apply factors backwards so the whole series is in today's terms.
        mult = 1.0
        for i in range(len(cl) - 1, -1, -1):
            cl[i] *= mult
            mult *= factors[i]
        return ds, cl, val


def _ret(cl: List[float], ds: List[str], end: date, days: int) -> Optional[float]:
    """% change from the close on/before end-days to the latest close."""
    i = bisect_right(ds, (end - timedelta(days=days)).isoformat()) - 1
    if i < 0 or (end - date.fromisoformat(ds[i])).days > days + 10 or not cl[i]:
        return None
    return (cl[-1] / cl[i] - 1) * 100


def signals(ds: List[str], cl: List[float], val: List[float], today: date) -> Dict:
    """Price signals for one stock (keys go into screener rows):
    m1/m3/m6/m12 returns %, hi52/lo52, vol, liq."""
    if len(cl) < 20 or (today - date.fromisoformat(ds[-1])).days > 10:
        return {}
    out: Dict = {}
    for key, days in (("m1", 30), ("m3", 91), ("m6", 182), ("m12", 365)):
        v = _ret(cl, ds, today, days)
        if v is not None:
            out[key] = round(v, 1)
    i = bisect_left(ds, (today - timedelta(days=365)).isoformat())
    year = cl[i:]
    if len(year) >= 120:
        out["hi52"] = round((cl[-1] / max(year) - 1) * 100, 1)   # ≤ 0
        out["lo52"] = round((cl[-1] / min(year) - 1) * 100, 1)   # ≥ 0
        rets = [b / a - 1 for a, b in zip(year, year[1:]) if a]
        if len(rets) > 60:
            out["vol"] = round(pstdev(rets) * (250 ** 0.5) * 100, 1)
    for n, key in ((200, "a200"), (50, "a50")):
        if len(cl) >= n:
            avg = sum(cl[-n:]) / n
            out[key] = 1 if cl[-1] > avg else 0
            if n == 200 and avg:
                out["ext200"] = round((cl[-1] / avg - 1) * 100, 1)
    if len(cl) >= 2 and cl[-2]:
        out["d1"] = round((cl[-1] / cl[-2] - 1) * 100, 2)
    j = bisect_left(ds, (today - timedelta(days=91)).isoformat())
    recent = [v for v in val[j:] if v is not None]
    if len(recent) >= 20:
        out["liq"] = round(median(recent) / 100, 2)  # median daily traded value, ₹ Cr
    return out


def all_signals(hist: History, symbols, today: date) -> Dict[str, Dict]:
    """Signals for every symbol plus relative strength vs the universe median."""
    out = {s: signals(*hist.series(s), today) for s in symbols}
    for key, rs in (("m6", "rs6"), ("m12", "rs12")):
        vals = [v[key] for v in out.values() if v.get(key) is not None]
        if len(vals) >= 50:
            med = median(vals)
            for v in out.values():
                if v.get(key) is not None:
                    v[rs] = round(v[key] - med, 1)
    return {s: v for s, v in out.items() if v}


def missing_days(stored: set, no_file: set, today: date) -> List[date]:
    """Weekdays in the last HIST_DAYS without stored prices, newest first.
    Days already found to have no file are retried only within 3 days."""
    out = []
    for i in range(HIST_DAYS):
        d = today - timedelta(days=i)
        iso = d.isoformat()
        if d.weekday() >= 5 or iso in stored or (iso in no_file and i > 3):
            continue
        out.append(d)
    return out
