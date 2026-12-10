"""Ten years of weekly prices for every NSE stock, for the ML model.

Built from NSE's free daily bhavcopy files, processed oldest first so every
day's corporate-action factor (NSE's adjusted previous close ÷ our last
raw close) is exact. Each week keeps, per stock: the week's last raw close,
the median daily traded value (₹ lakh) and the week's adjustment factor.

Stocks are keyed by the first 9 characters of their ISIN (issuer + security
type), which survive renames and face-value splits; `names` maps keys to the
latest NSE symbol.

Storage: pricesWeekly/{YYYY}q{1-4} =
  {"weeks": [iso dates], "names": {key: symbol},
   "blob": base64(zlib(json({key: [[close, value, factor?] | 0, ...]})))}
"""
from __future__ import annotations

import base64
import csv
import io
import json
import zipfile
import zlib
from datetime import date, timedelta
from statistics import median
from typing import Dict, List, Optional, Tuple

YEARS = 10
NEW_FORMAT_FROM = date(2024, 7, 8)
NEW_URL = "https://nsearchives.nseindia.com/content/cm/BhavCopy_NSE_CM_0_0_0_{d}_F_0000.csv.zip"
OLD_URL = "https://nsearchives.nseindia.com/content/historical/EQUITIES/{y}/{mon}/cm{dd}{mon}{y}bhav.csv.zip"
SME_SERIES = ("SM", "ST")
SERIES = ("EQ", "BE", "BZ") + SME_SERIES  # SME too (ML picker), since 2026-12
ADJ_MIN = 0.03


def day_url(d: date) -> str:
    if d >= NEW_FORMAT_FROM:
        return NEW_URL.format(d=d.strftime("%Y%m%d"))
    mon = d.strftime("%b").upper()
    return OLD_URL.format(y=d.year, mon=mon, dd=d.strftime("%d"))


def parse_day(raw: bytes, series_ok: Tuple[str, ...] = SERIES) -> Dict[str, Tuple[str, float, float, float]]:
    """{key: (symbol, close, value ₹ lakh, adjusted prev close)} for both file formats."""
    z = zipfile.ZipFile(io.BytesIO(raw))
    text = z.read(z.namelist()[0]).decode("utf-8", errors="replace")
    out = {}
    for r in csv.DictReader(io.StringIO(text)):
        new = "TckrSymb" in r
        series = r.get("SctySrs") if new else (r.get("SERIES") or "").strip()
        if series not in series_ok:
            continue
        isin = (r.get("ISIN") or "").strip()
        if len(isin) < 9:
            continue
        try:
            sym = (r["TckrSymb"] if new else r["SYMBOL"]).strip()
            close = float(r["ClsPric"] if new else r["CLOSE"])
            value = float((r.get("TtlTrfVal") if new else r.get("TOTTRDVAL")) or 0) / 1e5
            prev = float((r.get("PrvsClsgPric") if new else r.get("PREVCLOSE")) or 0)
        except (KeyError, TypeError, ValueError):
            continue
        if close > 0:
            out[isin[:9]] = (sym, close, value, prev)
    return out


def doc_id(d: date) -> str:
    return f"{d.year}q{(d.month - 1) // 3 + 1}"


def pack(doc: Dict) -> Dict:
    raw = json.dumps(doc["data"], separators=(",", ":")).encode()
    return {"weeks": doc["weeks"], "names": doc["names"],
            "blob": base64.b64encode(zlib.compress(raw, 9)).decode()}


def unpack(doc: Optional[Dict]) -> Dict:
    if not doc or not doc.get("blob"):
        return {"weeks": [], "names": {}, "data": {}}
    return {"weeks": list(doc.get("weeks") or []), "names": dict(doc.get("names") or {}),
            "data": json.loads(zlib.decompress(base64.b64decode(doc["blob"])))}


class WeekBuilder:
    """Feed trading days oldest first; emits one row per stock per week."""

    def __init__(self, last: Optional[Dict[str, float]] = None):
        self.last = dict(last or {})     # key -> last raw close (carried across runs)
        self.reset()

    def reset(self):
        self.factor: Dict[str, float] = {}
        self.values: Dict[str, List[float]] = {}
        self.close: Dict[str, float] = {}
        self.names: Dict[str, str] = {}
        self.week_end: Optional[str] = None

    def add_day(self, d: date, rows: Dict[str, Tuple[str, float, float, float]]):
        for key, (sym, close, value, prev) in rows.items():
            last = self.last.get(key)
            if last and prev > 0:
                r = prev / last
                if abs(r - 1) > ADJ_MIN:
                    self.factor[key] = self.factor.get(key, 1.0) * r
            self.close[key] = close
            self.values.setdefault(key, []).append(value)
            self.names[key] = sym
            self.last[key] = close
        self.week_end = d.isoformat()

    def finish(self) -> Optional[Tuple[str, Dict[str, list], Dict[str, str]]]:
        if not self.week_end:
            return None
        rows = {}
        for key, close in self.close.items():
            row = [round(close, 2), round(median(self.values[key]))]
            f = self.factor.get(key, 1.0)
            if abs(f - 1) > 1e-9:
                row.append(round(f, 6))
            rows[key] = row
        out = (self.week_end, rows, dict(self.names))
        self.reset()
        return out


def add_week(doc: Dict, week_end: str, rows: Dict[str, list], names: Dict[str, str]) -> None:
    """Append one week to an unpacked half-year doc (keys aligned by week index)."""
    if week_end in doc["weeks"]:
        return
    n = len(doc["weeks"])
    doc["weeks"].append(week_end)
    for key in set(doc["data"]) | set(rows):
        col = doc["data"].setdefault(key, [0] * n)
        col.extend([0] * (n - len(col)))
        col.append(rows.get(key, 0))
    doc["names"].update(names)


def merge_week(doc: Dict, week_end: str, rows: Dict[str, list], names: Dict[str, str]) -> bool:
    """Put rows (stocks missing from that week, e.g. SME) into a stored week."""
    if week_end not in doc["weeks"]:
        return False
    i, n = doc["weeks"].index(week_end), len(doc["weeks"])
    changed = False
    for key, row in rows.items():
        col = doc["data"].setdefault(key, [0] * n)
        col.extend([0] * (n - len(col)))
        if not col[i]:
            col[i] = row
            changed = True
    doc["names"].update({k: v for k, v in names.items() if k in rows})
    return changed


class Weekly:
    """All stored weeks with split/bonus-adjusted series per key."""

    def __init__(self, docs: List[Dict]):
        weeks: List[str] = []
        data: Dict[str, List] = {}
        self.names: Dict[str, str] = {}
        for d in sorted(docs, key=lambda d: (d["weeks"] or [""])[0]):
            n0 = len(weeks)
            weeks += d["weeks"]
            for key, col in d["data"].items():
                arr = data.setdefault(key, [])
                arr.extend([0] * (n0 - len(arr)))
                arr.extend(col + [0] * (len(d["weeks"]) - len(col)))
            self.names.update(d["names"])
        for arr in data.values():
            arr.extend([0] * (len(weeks) - len(arr)))
        self.weeks = weeks
        self.data = data
        self.key_of = {s: k for k, s in self.names.items()}

    @classmethod
    def load(cls, store) -> "Weekly":
        return cls([unpack(doc) for _, doc in store.list("pricesWeekly")])

    def series(self, key: str) -> Tuple[List[str], List[float], List[float]]:
        """(week dates, adjusted closes, median daily value ₹ lakh) where traded."""
        col = self.data.get(key) or []
        ds, cl, val, fac = [], [], [], []
        for w, cell in zip(self.weeks, col):
            if not cell:
                continue
            ds.append(w)
            cl.append(cell[0])
            val.append(cell[1])
            fac.append(cell[2] if len(cell) > 2 else 1.0)
        mult = 1.0
        for i in range(len(cl) - 1, -1, -1):
            cl[i] *= mult
            mult *= fac[i]
        return ds, cl, val


def pending_days(next_day: date, today: date) -> List[date]:
    """Weekdays from next_day up to the last completed week (ending Friday before today)."""
    last_friday = today - timedelta(days=(today.weekday() - 4) % 7 or 7)
    out, d = [], next_day
    while d <= last_friday:
        if d.weekday() < 5:
            out.append(d)
        d += timedelta(days=1)
    return out
