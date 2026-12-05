"""Macro and global conditions for the ML model, from free public FRED data:
Brent crude, USD/INR, the US 10-year yield and India's 10-year yield.

A ranking model compares stocks with each other in the same month, so a raw
macro number (the same for every stock) tells it nothing. What matters is how
a stock's *sector* responds: each sector's sensitivity ("beta") to each macro
series is measured on the previous 3 years of monthly data (no look-ahead),
and the feature is sensitivity x the series' move over the last 6 months.
E.g. an oil-sensitive sector while crude is up 30%.
"""
from __future__ import annotations

import csv
import io
from bisect import bisect_right
from datetime import date, timedelta
from statistics import median
from typing import Dict, List, Optional, Tuple

FRED = "https://fred.stlouisfed.org/graph/fredgraph.csv?id={id}"
# feature name: (FRED series, how to measure a move)
SERIES: Dict[str, Tuple[str, str]] = {
    "crude": ("DCOILBRENTEU", "pct"),    # Brent, $/barrel (daily)
    "inr": ("DEXINUS", "pct"),           # rupees per US dollar (daily)
    "us10": ("DGS10", "diff"),           # US 10-year yield, % (daily)
    "in10": ("INDIRLTLT01STM", "diff"),  # India 10-year yield, % (monthly)
}
FEATURES = ("xcrude", "xinr", "xus10", "xin10", "srel")
BETA_MONTHS = 36
MIN_PAIRS = 18
MOVE_MONTHS = 6


class Macro:
    def __init__(self, data: Dict[str, Tuple[List[str], List[float]]]):
        self.data = data  # name -> (dates ascending, values)

    @classmethod
    def fetch(cls, session=None) -> "Macro":
        import requests

        get = (session or requests).get
        data = {}
        for name, (sid, _) in SERIES.items():
            r = get(FRED.format(id=sid), headers={"User-Agent": "results-tracker/1.0"}, timeout=30)
            r.raise_for_status()
            data[name] = parse_csv(r.text)
        return cls(data)

    def value(self, name: str, t: str) -> Optional[float]:
        ds, vs = self.data.get(name, ([], []))
        i = bisect_right(ds, t) - 1
        max_gap = 80 if name == "in10" else 45  # monthly series, published with a lag
        if i < 0 or (date.fromisoformat(t) - date.fromisoformat(ds[i])).days > max_gap:
            return None
        return vs[i]

    def move(self, name: str, t: str, months: int) -> Optional[float]:
        """Change over `months` to date t: % for prices, points for yields."""
        before = (date.fromisoformat(t) - timedelta(days=round(months * 30.44))).isoformat()
        a, b = self.value(name, before), self.value(name, t)
        if a is None or b is None:
            return None
        return (b / a - 1) * 100 if SERIES[name][1] == "pct" and a else b - a


def parse_csv(text: str) -> Tuple[List[str], List[float]]:
    ds, vs = [], []
    for row in csv.reader(io.StringIO(text)):
        if len(row) < 2 or not row[0][:4].isdigit():
            continue
        try:
            v = float(row[1])
        except ValueError:
            continue  # "." = no value that day
        ds.append(row[0][:10])
        vs.append(v)
    return ds, vs


def _beta(pairs: List[Tuple[float, float]]) -> Optional[float]:
    """Slope of sector return on the macro move (least squares)."""
    if len(pairs) < MIN_PAIRS:
        return None
    mx = sum(x for x, _ in pairs) / len(pairs)
    my = sum(y for _, y in pairs) / len(pairs)
    vx = sum((x - mx) ** 2 for x, _ in pairs)
    if vx <= 0:
        return None
    return sum((x - mx) * (y - my) for x, y in pairs) / vx


def sector_returns(rows: Dict[str, Dict], sector_of: Dict[str, str]) -> Dict[str, float]:
    """Median 1-month return per sector (each stock's 'm1', the month to t)."""
    by: Dict[str, List[float]] = {}
    for s, f in rows.items():
        sec = sector_of.get(s)
        if sec and f.get("m1") is not None:
            by.setdefault(sec, []).append(f["m1"])
    return {sec: median(v) for sec, v in by.items() if len(v) >= 5}


def betas_asof(history: List[Tuple[str, Dict[str, float]]], macro: Macro, t: str) -> Dict[str, Dict[str, float]]:
    """{sector: {macro name: beta}} from the BETA_MONTHS months up to t (inclusive:
    the returns are already past at t)."""
    window = [(m, r) for m, r in history if m <= t][-BETA_MONTHS:]
    out: Dict[str, Dict[str, float]] = {}
    for name in SERIES:
        moves = {m: macro.move(name, m, 1) for m, _ in window}
        secs = {sec for _, r in window for sec in r}
        for sec in secs:
            pairs = [(moves[m], r[sec]) for m, r in window if moves[m] is not None and sec in r]
            b = _beta(pairs)
            if b is not None:
                out.setdefault(sec, {})[name] = round(b, 4)
    return out


def apply(rows: Dict[str, Dict], sector_of: Dict[str, str], betas: Dict[str, Dict[str, float]],
          macro: Optional[Macro], t: str) -> None:
    """Add the macro features to one month's rows in place."""
    m6s = [f["m6"] for f in rows.values() if f.get("m6") is not None]
    mid = median(m6s) if len(m6s) >= 50 else None
    moves = {name: (macro.move(name, t, MOVE_MONTHS) if macro else None) for name in SERIES}
    for s, f in rows.items():
        b = betas.get(sector_of.get(s) or "", {})
        for name in SERIES:
            f["x" + name] = (b[name] * moves[name]) if name in b and moves[name] is not None else None
        f["srel"] = f["sm6"] - mid if f.get("sm6") is not None and mid is not None else None


def add_to_snapshots(snaps: Dict[str, Dict[str, Dict]], sector_of: Dict[str, str],
                     macro: Optional[Macro]) -> Dict[str, Dict[str, float]]:
    """Macro features for every training month (betas from that month's past
    only). Returns the latest betas, for scoring today's stocks."""
    history: List[Tuple[str, Dict[str, float]]] = []
    betas: Dict[str, Dict[str, float]] = {}
    for t in sorted(snaps):
        history.append((t, sector_returns(snaps[t], sector_of)))
        betas = betas_asof(history, macro, t) if macro else {}
        apply(snaps[t], sector_of, betas, macro, t)
    return betas


def summary(macro: Optional[Macro], t: str) -> Dict[str, Optional[float]]:
    """Current macro moves (6 months), for the app and logs."""
    if not macro:
        return {}
    return {name: (round(v, 2) if (v := macro.move(name, t, MOVE_MONTHS)) is not None else None) for name in SERIES}
