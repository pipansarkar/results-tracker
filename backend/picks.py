"""Multibagger Potential score and a live, public track record of picks.

mb (0-100) blends, for stocks that pass the safety gates:
  Growth Score 40 · compounding engine 15 · smart money 15 ·
  under-discovered 10 · price strength 10 · management (promises, tone) 10
Gates: no high-severity event flags, at most one red flag, Growth Score
>= 55, market cap <= ₹20,000 Cr (room to multiply), traded value >= ₹0.3
Cr a day. It is a rules-based shortlist, not advice; once the ML model
passes its out-of-sample test its picks are tracked alongside.

Each month the top 20 are saved to picks/{YYYY-MM} with the date and
price; picks/summary tracks how every month's list has done since,
against the median stock over the same days.
"""
from __future__ import annotations

from datetime import date
from statistics import median
from typing import Dict, List, Optional

from growth import _avg, _band

WEIGHTS = {"growth": 40, "compound": 15, "smart": 15, "undiscovered": 10, "price": 10, "mgmt": 10}
N_PICKS = 20


def parts(r: Dict) -> Dict[str, Optional[int]]:
    g = r.get
    gx = g("gx") or []
    smart_bits = [_band(g("pb12"), 0, 0.5), _band(g("inst6"), 0, 1), _band(g("star12"), 0, 0.5)]
    if g("nstar"):
        smart_bits.append(100)
    if g("ib12") is not None:
        smart_bits.append(_band(g("ib12"), -2, 3))
    return {
        "growth": g("gs"),
        "compound": _avg([_band(g("iroce"), 10, 35), _band(g("gyrs"), 1, 6), _band(g("cc"), 0.5, 1.0)]),
        "smart": _avg(smart_bits),
        "undiscovered": _avg([_band(g("inst"), 30, 3), _band(g("calls12"), 6, 0), _band(g("mc"), 20000, 500)]),
        "price": gx[6] if len(gx) > 6 else None,
        "mgmt": _avg([_band(g("promise"), 30, 90), _band(g("toneTrend"), -1, 1)]),
    }


def eligible(r: Dict) -> bool:
    g = r.get
    return (g("gs") is not None and g("gs") >= 55 and (g("evf") or 0) == 0 and (g("rf") or 0) <= 1
            and g("mc") is not None and g("mc") <= 20000 and (g("liq") is None or g("liq") >= 0.3))


def score(r: Dict) -> Dict:
    """{'mb': 0-100, 'mbx': [parts]} for eligible stocks, else {}."""
    if not eligible(r):
        return {}
    p = parts(r)
    have = [(v, WEIGHTS[k]) for k, v in p.items() if v is not None]
    if not have:
        return {}
    return {"mb": round(sum(v * w for v, w in have) / sum(w for _, w in have)),
            "mbx": [p[k] for k in WEIGHTS]}


def choose(rows: List[Dict], key: str = "mb", n: int = N_PICKS) -> List[Dict]:
    ranked = sorted((r for r in rows if r.get(key) is not None), key=lambda r: -r[key])
    return [{"s": r["s"], "p": r.get("p"), key: r[key], "gs": r.get("gs"), "mc": r.get("mc")} for r in ranked[:n]]


def track(picks_docs: Dict[str, Dict], price_on, bench_since, today: date) -> Dict:
    """Performance of every saved month. price_on(sym, iso_date) -> adjusted
    close on/before that date (one split-adjusted basis); bench_since(iso_date)
    -> median return of all tracked stocks since that date."""
    months = []
    for m, doc in sorted(picks_docs.items()):
        if not doc.get("items") or not doc.get("date"):
            continue
        rets = []
        for it in doc["items"]:
            p0, p1 = price_on(it["s"], doc["date"]), price_on(it["s"], today.isoformat())
            if p0 and p1:
                rets.append((it["s"], p1 / p0 - 1))
        if not rets:
            continue
        bench = bench_since(doc["date"])
        vals = [x for _, x in rets]
        best = max(rets, key=lambda x: x[1])
        months.append({"m": m, "date": doc["date"], "n": len(rets),
                       "avg": round(sum(vals) / len(vals) * 100, 1), "median": round(median(vals) * 100, 1),
                       "bench": None if bench is None else round(bench * 100, 1),
                       "doubled": sum(1 for x in vals if x >= 1), "best": {"s": best[0], "ret": round(best[1] * 100, 1)},
                       "kind": doc.get("kind", "rules")})
    return {"updated": today.isoformat(), "months": months}
