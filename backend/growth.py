"""Growth signals: extra metrics plus a 0-100 Growth Score per company.

Rule-based and transparent (no AI): each of six pillars averages a few
banded inputs (0-100), and the score is their weighted average. It is a
summary of facts, not a prediction or a recommendation.

Row keys added to screener rows (all optional):
  r3 / p3  sales / profit CAGR %, over cy years (3, else 2)
  cs / cn  quarters with YoY profit growth / quarters checked (last 8)
  ac       sales growth acceleration: latest-quarter YoY minus TTM YoY (pp)
  mt       EBITDA margin change, TTM vs the previous TTM (pp)
  ol       operating leverage: TTM profit growth / TTM sales growth
  ph / ih  1-year change in promoter / FII+DII holding (pp); pl pledge %
  fpeg     P/E divided by management's guided profit growth
  sg / sp  sector median TTM sales / profit growth %
  gs, gx   Growth Score and its six pillar scores
"""
from __future__ import annotations

from datetime import date
from statistics import median, pstdev
from typing import Dict, List, Optional

from metrics import _pct, _r, _ttm

PILLARS = ("momentum", "quality", "outlook", "track", "sector", "ownership", "price", "visibility")
WEIGHTS = (35, 10, 15, 10, 20, 10, 0, 0)
STALE_CALL_DAYS = 200
MIN_SECTOR = 5


def _band(v: Optional[float], lo: float, hi: float) -> Optional[float]:
    """0 at or below lo, 100 at or above hi, linear between (lo > hi inverts)."""
    if v is None:
        return None
    return max(0.0, min(100.0, (v - lo) / (hi - lo) * 100))


def _avg(vals) -> Optional[int]:
    vals = [v for v in vals if v is not None]
    return round(sum(vals) / len(vals)) if vals else None


def _cagr(now: Optional[float], before: Optional[float], years: int) -> Optional[float]:
    if now is None or before is None or before <= 0 or now <= 0:
        return None
    return ((now / before) ** (1 / years) - 1) * 100


def management(numbers: Optional[Dict]) -> Dict:
    """Management outlook from the latest concall / analyst meet (call_numbers):
    conf 0-100 confidence, dem demand (1 strong / 0 stable / -1 weak),
    mgo margin outlook (1 expanding / 0 stable / -1 contracting),
    gny / gmy guided revenue growth % next year / per year over 2-3 years."""
    if not numbers:
        return {}
    out: Dict = {}
    if numbers.get("confidence") is not None:
        out["conf"] = max(0, min(100, int(numbers["confidence"])))
    out["dem"] = {"strong": 1, "stable": 0, "weak": -1}.get(numbers.get("demand"))
    out["mgo"] = {"expanding": 1, "stable": 0, "contracting": -1}.get(numbers.get("marginOutlook"))
    if numbers.get("qaDirectness") is not None:
        out["qad"] = max(0, min(100, int(numbers["qaDirectness"])))
    for src, key in (("guidedGrowthNextYearPct", "gny"), ("guidedGrowthMultiYearPct", "gmy")):
        if numbers.get(src) is not None:
            out[key] = _r(numbers[src], 1)
    return {k: v for k, v in out.items() if v is not None}


def visibility(numbers: Optional[Dict], quarters: List[Dict], row: Dict) -> Dict:
    """Forward visibility from the latest concall's numbers (call_numbers.py):
    ob order book / TTM revenue (years), cx planned capex / fixed assets (%),
    ce capacity being added (%), tg revenue-target or stated growth target (% a year)."""
    if not numbers:
        return {}
    from call_numbers import fy_end_year
    out: Dict = {}
    rev = row.get("rev")
    if numbers.get("orderBookCr") and rev and rev > 0:
        out["ob"] = _r(numbers["orderBookCr"] / rev, 2)
    if numbers.get("orderBookCr") and numbers.get("prevOrderBookCr"):
        # Growth in the order book since the previous call: research finds
        # investors under-react to backlog changes.
        out["obg"] = _r((numbers["orderBookCr"] / numbers["prevOrderBookCr"] - 1) * 100, 1)
    fixed = next(((q.get("bs") or {}).get("fixedAssets") for q in quarters
                  if (q.get("bs") or {}).get("fixedAssets")), None)
    if numbers.get("capexCr") and fixed and fixed > 0:
        out["cx"] = _r(numbers["capexCr"] / fixed * 100, 0)
    if numbers.get("capacityAddPct") is not None:
        out["ce"] = _r(numbers["capacityAddPct"], 0)
    target, fy = numbers.get("revenueTargetCr"), fy_end_year(numbers.get("revenueTargetFY"))
    if target and fy and rev and rev > 0 and quarters:
        try:
            years = (date(fy, 3, 31) - date.fromisoformat(quarters[0]["endDate"])).days / 365
        except (KeyError, ValueError):
            years = 0
        if 0.75 <= years <= 6:
            out["tg"] = _r(((target / rev) ** (1 / years) - 1) * 100, 1)
    if "tg" not in out and numbers.get("growthTargetPct") is not None:
        out["tg"] = _r(numbers["growthTargetPct"], 1)
    return {k: v for k, v in out.items() if v is not None}


def _same_q_last_year(quarters: List[Dict], i: int) -> Optional[Dict]:
    q = quarters[i]
    return next((x for x in quarters[i + 1:i + 6] if x.get("period", "")[:2] == q.get("period", "")[:2]
                 and x.get("period") != q.get("period")), None)


def surprise(quarters: List[Dict], today: Optional[date] = None) -> Dict:
    """Earnings surprise signals (post-results drift / earnings acceleration):
    sue  latest EPS change vs a year ago, in units of how much that change
         usually varies (standardised unexpected earnings, last ~8 quarters)
    eacc quarters (of the last 2) in which YoY profit growth sped up (0-2)
    rx   share price move on the latest results day (%), if recent."""
    out: Dict = {}
    diffs = []
    for i in range(min(8, len(quarters))):
        ago = _same_q_last_year(quarters, i)
        if ago and quarters[i].get("eps") is not None and ago.get("eps") is not None:
            diffs.append(quarters[i]["eps"] - ago["eps"])
        elif i == 0:
            break
    if len(diffs) >= 5:
        sd = pstdev(diffs[1:])
        if sd > 0:
            out["sue"] = _r(max(-5.0, min(5.0, diffs[0] / sd)), 2)
    gr = []
    for i in range(3):
        if i >= len(quarters):
            break
        ago = _same_q_last_year(quarters, i)
        p, p0 = quarters[i].get("pat"), (ago or {}).get("pat")
        gr.append((p - p0) / p0 * 100 if p is not None and p0 and p0 > 0 else None)
    if len(gr) == 3 and None not in gr:
        out["eacc"] = int(gr[0] > gr[1]) + int(gr[1] > gr[2])
    if quarters and quarters[0].get("reaction") is not None:
        out["rx"] = quarters[0]["reaction"]
    return out


def company_metrics(quarters: List[Dict], holding: Optional[List[Dict]], row: Dict,
                    numbers: Optional[Dict] = None) -> Dict:
    """New per-company metrics from stored quarters (newest first), holding
    history and the latest concall's numbers."""
    out: Dict = visibility(numbers, quarters, row)
    out.update(management(numbers))
    out.update(surprise(quarters))
    if quarters:
        for years in (3, 2):
            rev0, rev1 = _ttm(quarters, "revenue", 0), _ttm(quarters, "revenue", 4 * years)
            if rev1 is not None:
                pat0, pat1 = _ttm(quarters, "pat", 0), _ttm(quarters, "pat", 4 * years)
                out.update(r3=_r(_cagr(rev0, rev1, years), 1), p3=_r(_cagr(pat0, pat1, years), 1), cy=years)
                break
        grew = checked = 0
        for i, q in enumerate(quarters[:8]):
            ago = next((x for x in quarters[i + 1:i + 6] if x.get("period", "")[:2] == q.get("period", "")[:2]
                        and x.get("period") != q.get("period")), None)
            if ago and q.get("pat") is not None and ago.get("pat") is not None:
                checked += 1
                grew += q["pat"] > ago["pat"]
        if checked >= 4:
            out.update(cs=grew, cn=checked)
        e0, s0 = _ttm(quarters, "ebitda", 0), _ttm(quarters, "revenue", 0)
        e1, s1 = _ttm(quarters, "ebitda", 4), _ttm(quarters, "revenue", 4)
        p1 = _ttm(quarters, "pat", 4)
        # Profit growth from a tiny base (turnarounds) is not lasting growth.
        if p1 is not None and s1 and s1 > 0 and p1 / s1 < 0.03:
            out["lb"] = 1
        # Margin far above the company's own recent normal: possible peak of
        # a cycle (commodities etc.), when P/E looks cheapest.
        if e0 is not None and s0 and s0 > 0 and not row.get("bank"):
            older = [q["ebitda"] / q["revenue"] * 100 for q in quarters[4:12]
                     if q.get("ebitda") is not None and q.get("revenue")]
            if len(older) >= 6:
                base = median(older)
                now = e0 / s0 * 100
                if now >= base + 5 and base > 0 and now >= base * 1.5:
                    out["cyc"] = 1
        if not row.get("bank") and None not in (e0, s0, e1, s1) and s0 > 0 and s1 > 0:
            out["mt"] = _r((e0 / s0 - e1 / s1) * 100, 1)
        # Total assets growing faster than EBITDA: spending that isn't
        # (yet) earning, a warning sign in multibagger studies.
        bss = [q for q in quarters if (q.get("bs") or {}).get("totalAssets")]
        if bss and not row.get("bank") and e0 is not None and e1 and e1 > 0:
            try:
                d0 = date.fromisoformat(bss[0]["endDate"])
                a1 = next((q for q in bss[1:] if (d0 - date.fromisoformat(q["endDate"])).days >= 350), None)
            except (KeyError, ValueError):
                a1 = None
            if a1 and a1["bs"]["totalAssets"] > 0:
                ag = (bss[0]["bs"]["totalAssets"] / a1["bs"]["totalAssets"] - 1) * 100
                out["ag"] = _r(ag - (e0 / e1 - 1) * 100, 1)
    if row.get("rg") is not None and row.get("rgt") is not None:
        out["ac"] = _r(row["rg"] - row["rgt"], 1)
    if row.get("pgt") is not None and row.get("rgt") is not None and row["rgt"] >= 2:
        out["ol"] = _r(row["pgt"] / row["rgt"], 1)
    if row.get("pe") and row.get("gp") and row["gp"] > 0:
        out["fpeg"] = _r(row["pe"] / row["gp"], 2)
    out.update(_holding_change(holding or []))
    return {k: v for k, v in out.items() if v is not None}


def _holding_change(hist: List[Dict]) -> Dict:
    pts = sorted((h for h in hist if h.get("date")), key=lambda h: h["date"], reverse=True)
    if not pts:
        return {}
    now = pts[0]
    out: Dict = {}
    if now.get("pledge") is not None:
        out["pl"] = _r(now["pledge"], 1)
    try:
        d0 = date.fromisoformat(now["date"][:10])
        old = next((h for h in pts[1:] if (d0 - date.fromisoformat(h["date"][:10])).days >= 300), None)
        if old is None and len(pts) > 1 and (d0 - date.fromisoformat(pts[-1]["date"][:10])).days >= 150:
            old = pts[-1]
    except ValueError:
        return out
    if old:
        if now.get("promoter") is not None and old.get("promoter") is not None:
            out["ph"] = _r(now["promoter"] - old["promoter"], 2)
        inst = [(h.get("fii"), h.get("dii")) for h in (now, old)]
        if all(a is not None and b is not None for a, b in inst):
            out["ih"] = _r(sum(inst[0]) - sum(inst[1]), 2)
    return out


def sector_stats(rows: List[Dict], sector_of: Dict[str, str]) -> Dict[str, Dict]:
    by: Dict[str, Dict[str, List[float]]] = {}
    for r in rows:
        sec = sector_of.get(r.get("s"))
        if not sec:
            continue
        b = by.setdefault(sec, {"rg": [], "pg": []})
        if r.get("rgt") is not None:
            b["rg"].append(r["rgt"])
        if r.get("pgt") is not None:
            b["pg"].append(r["pgt"])
    out = {}
    for sec, b in by.items():
        st = {}
        if len(b["rg"]) >= MIN_SECTOR:
            st["sg"] = _r(median(b["rg"]), 1)
        if len(b["pg"]) >= MIN_SECTOR:
            st["sp"] = _r(median(b["pg"]), 1)
        if st:
            out[sec] = st
    return out


def _wavg(pairs) -> Optional[int]:
    pairs = [(v, w) for v, w in pairs if v is not None]
    return round(sum(v * w for v, w in pairs) / sum(w for _, w in pairs)) if pairs else None


def pillars(row: Dict) -> List[Optional[int]]:
    """Weights inside and across pillars follow a backtest on NSE stocks
    (Nov 2024 / Nov 2025 -> Nov 2026): steady quarter-after-quarter profit
    growth, sector growth and improving margins predicted returns best;
    return ratios and valuation alone barely did over 1-2 years."""
    g = row.get
    cons = g("cs") / g("cn") * 100 if g("cn") else None
    # A profit jump from a tiny base counts at most as average growth.
    pgt = g("pgt")
    pgt_b = _band(pgt, 0, 30)
    if g("lb") and pgt_b is not None:
        pgt_b = min(pgt_b, 50)
    mt_b = _band(g("mt"), -3, 3)
    if g("cyc") and mt_b is not None:
        mt_b = min(mt_b, 50)  # a margin spike at a cycle peak is not an improvement
    momentum = _wavg([(_band(cons, 25, 100), 3), (_band(g("rgt"), 0, 25), 1), (pgt_b, 1),
                      (_band(g("r3"), 0, 25), 1), (_band(g("p3"), 0, 30), 1), (mt_b, 1),
                      (_band(g("ac"), -10, 10), 0.5)])
    lender = g("bank") or g("fin")  # borrowing is the business for banks/NBFCs
    ret = g("roe") if lender else (g("roce") if g("roce") is not None else g("roe"))
    quality = _wavg([(_band(ret, 8, 25), 1), (None if lender else _band(g("de"), 3, 0.5), 0.5),
                     (_band(g("pl"), 30, 0) if g("pl") else None, 1),
                     (_band(g("ag"), 30, 0), 0.5)])  # assets growing faster than EBITDA
    fresh = g("lc") is not None and g("lc") <= STALE_CALL_DAYS
    guided = max((x for x in (g("gr"), g("gp"), g("gny"), g("gmy")) if x is not None), default=None)
    outlook = _avg([_band(guided, 0, 25), {1: 100, 0: 60, -1: 0}.get(g("gd")),
                    {1: 100, 0: 55, -1: 10}.get(g("tn")), _band(g("conf"), 40, 85),
                    {1: 100, 0: 55, -1: 0}.get(g("dem"))]) if fresh else None
    track = _avg([_band(g("cr"), 30, 90)])
    sector = _avg([_band(g("sg"), 0, 20), _band(g("sp"), 0, 25)])
    ownership = _avg([_band(g("ph"), -3, 3), _band(g("ih"), -3, 3)])
    # Near the 52-week high and beating the market over 6 months; the
    # last 1-3 months tend to reverse, so they are left out.
    price = _avg([_band(g("hi52"), -40, 0), _band(g("rs6"), -30, 30)])
    visibility = _avg([_band(g("ob"), 0.5, 3), _band(g("ce"), 0, 50), _band(g("tg"), 5, 30)])
    return [momentum, quality, outlook, track, sector, ownership, price, visibility]


def score(row: Dict) -> Dict:
    """{'gs': 0-100, 'gx': six pillar scores} or {} when there is too little data."""
    px = pillars(row)
    have = [(p, w) for p, w in zip(px, WEIGHTS) if p is not None]
    if px[0] is None or len(have) < 3:
        return {}
    return {"gs": round(sum(p * w for p, w in have) / sum(w for _, w in have)), "gx": px}


def enrich(rows: List[Dict], companies: Dict[str, Dict], sector_of: Dict[str, str],
           prices: Optional[Dict[str, Dict]] = None) -> None:
    """Add the new metrics, price signals, sector medians and Growth Score to
    screener rows in place."""
    for r in rows:
        doc = companies.get(r["s"]) or {}
        r.update(company_metrics(doc.get("quarters", []), doc.get("holding"), r, doc.get("callNumbers")))
        r.update((prices or {}).get(r["s"], {}))
    stats = sector_stats(rows, sector_of)
    for r in rows:
        r.update(stats.get(sector_of.get(r["s"]), {}))
        fin = "financ" in (sector_of.get(r["s"]) or "").lower()
        r.update(score({**r, "fin": fin}))
