"""Sector Potential: is the sector in a tailwind or a headwind?

Good results alone don't lift a sector when macro, policy or global
conditions are against it. Free real-time macro data isn't reliable, so this
uses two signals that already price macro in, plus fundamentals:
  growth 30   median sales / profit growth, share of strong Growth Scores
  market 30   median 6- and 12-month return vs all stocks, share near 52w high
  mgmt   20   concall tone (positive vs cautious) and guidance raised vs cut
  margin 10   median margin trend
  smart  10   share of companies with fund / well-known-investor or promoter buying
Score 0-100: >= 60 Tailwind, <= 40 Headwind, else Neutral.
"""
from __future__ import annotations

from statistics import median
from typing import Dict, List

from growth import _avg, _band

WEIGHTS = {"growth": 30, "market": 30, "mgmt": 20, "margin": 10, "smart": 10}
MIN_COMPANIES = 5


def _med(rows, key):
    v = [r[key] for r in rows if r.get(key) is not None]
    return median(v) if v else None


def _share(rows, cond, need):
    have = [r for r in rows if need(r)]
    return sum(1 for r in have if cond(r)) / len(have) * 100 if len(have) >= 3 else None


def label(score: float) -> str:
    return "Tailwind" if score >= 60 else "Headwind" if score <= 40 else "Neutral"


def compute(rows: List[Dict], sector_of: Dict[str, str]) -> List[Dict]:
    by: Dict[str, List[Dict]] = {}
    for r in rows:
        sec = sector_of.get(r["s"])
        if sec:
            by.setdefault(sec, []).append(r)
    all_m6, all_m12 = _med(rows, "m6"), _med(rows, "m12")
    out = []
    for sec, rs in by.items():
        if len(rs) < MIN_COMPANIES:
            continue
        st = {
            "n": len(rs),
            "sales": _med(rs, "rgt"), "profit": _med(rs, "pgt"),
            "strong": _share(rs, lambda r: r["gs"] >= 60, lambda r: r.get("gs") is not None),
            "rel6": None if _med(rs, "m6") is None or all_m6 is None else _med(rs, "m6") - all_m6,
            "rel12": None if _med(rs, "m12") is None or all_m12 is None else _med(rs, "m12") - all_m12,
            "nearHigh": _share(rs, lambda r: r["hi52"] >= -10, lambda r: r.get("hi52") is not None),
            "positive": _share(rs, lambda r: r["tn"] > 0, lambda r: r.get("tn") is not None),
            "cautious": _share(rs, lambda r: r["tn"] < 0, lambda r: r.get("tn") is not None),
            "raised": sum(1 for r in rs if (r.get("gd") or 0) > 0),
            "cut": sum(1 for r in rs if (r.get("gd") or 0) < 0),
            "margin": _med(rs, "mt"),
            "buying": _share(rs, lambda r: (r.get("inst6") or 0) > 0 or (r.get("star12") or 0) > 0
                             or (r.get("pb12") or 0) > 0, lambda r: True),
        }
        guided = st["raised"] + st["cut"]
        parts = {
            "growth": _avg([_band(st["sales"], 0, 20), _band(st["profit"], 0, 25), _band(st["strong"], 10, 50)]),
            "market": _avg([_band(st["rel6"], -15, 15), _band(st["rel12"], -25, 25), _band(st["nearHigh"], 5, 40)]),
            "mgmt": _avg([_band((st["positive"] or 0) - (st["cautious"] or 0), -30, 50)
                          if st["positive"] is not None else None,
                          _band((st["raised"] - st["cut"]) / guided * 100, -50, 50) if guided >= 3 else None]),
            "margin": _band(st["margin"], -2, 2),
            "smart": _band(st["buying"], 5, 30),
        }
        have = [(v, WEIGHTS[k]) for k, v in parts.items() if v is not None]
        if not have:
            continue
        score = round(sum(v * w for v, w in have) / sum(w for _, w in have))
        out.append({"name": sec, "score": score, "label": label(score),
                    "parts": {k: v for k, v in parts.items() if v is not None},
                    "stats": {k: (round(v, 1) if isinstance(v, float) else v) for k, v in st.items() if v is not None},
                    "reasons": reasons(st)})
    return sorted(out, key=lambda s: -s["score"])


def reasons(st: Dict) -> List[str]:
    out = []
    if st.get("sales") is not None:
        out.append(f"Median sales growth {st['sales']:+.0f}%, profit {st['profit']:+.0f}%"
                   if st.get("profit") is not None else f"Median sales growth {st['sales']:+.0f}%")
    if st.get("rel6") is not None:
        out.append(f"Stocks {'beat' if st['rel6'] >= 0 else 'lagged'} the market by "
                   f"{abs(st['rel6']):.0f} pts over 6 months")
    if st.get("positive") is not None:
        out.append(f"{st['positive']:.0f}% of recent concalls positive, {st.get('cautious') or 0:.0f}% cautious")
    if st["raised"] + st["cut"]:
        out.append(f"Guidance raised by {st['raised']}, cut by {st['cut']} companies")
    if st.get("buying") is not None and st["buying"] >= 15:
        out.append(f"{st['buying']:.0f}% of companies saw promoter / fund buying")
    return out
