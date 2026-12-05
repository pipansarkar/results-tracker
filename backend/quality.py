"""Multibagger quality checks from stored results, shareholding and flags.

Red flags (things that often come before blow-ups):
  cc     cash conversion: operating cash flow / net profit, last 2 years (x)
  rdd    change in receivable days over a year (days; up = customers pay slower)
  idd    change in inventory days over a year (days)
  dil3   share count growth over ~3 years (%)
  pld    change in promoter pledge over a year (pts)
  evf    high-severity events in 2 years (auditor exit, default, fraud, ...)
  rf     number of red flags tripped, rfl their codes
Compounding engine:
  iroce  incremental ROCE: extra operating profit / extra capital over ~3 years (%)
  reinv  capex / operating cash flow, latest year (%)
  gyrs   consecutive years of sales growth (up to 7)
Under-discovered:
  inst   FII + DII holding (%)
  calls12 earnings/analyst calls in the last 12 months (coverage proxy)
"""
from __future__ import annotations

from datetime import date, timedelta
from typing import Dict, List, Optional

import metrics


def _ttm(qs, key, start):
    return metrics._ttm(qs, key, start)


def _year_ago(items: List[Dict], key: str, days: int = 330) -> Optional[Dict]:
    """First item at least `days` older than items[0] (newest first) that has `key`."""
    if not items:
        return None
    d0 = date.fromisoformat(items[0]["endDate"])
    for q in items[1:]:
        if (d0 - date.fromisoformat(q["endDate"])).days >= days and key in q:
            return q
    return None


def _days(bs_q: Dict, field: str, revenue: Optional[float]) -> Optional[float]:
    v = (bs_q.get("bs") or {}).get(field)
    return v / revenue * 365 if v is not None and revenue and revenue > 0 else None


def _years(quarters: List[Dict], long_run: Optional[List[Dict]]) -> List[Dict]:
    """Yearly rows (fy, r, p, e, c), newest first: recent from quarters, older from long_run."""
    by = {y["fy"]: y for y in (long_run or [])}
    by.update({y["fy"]: y for y in metrics.long_run(quarters)})
    return sorted(by.values(), key=lambda y: int(y["fy"][2:]) if y["fy"][2:].isdigit() else 0, reverse=True)


def checks(quarters: List[Dict], holding: Optional[List[Dict]] = None,
           flags: Optional[List] = None, call_info: Optional[Dict] = None,
           today: Optional[date] = None, long_run: Optional[List[Dict]] = None) -> Dict:
    """quarters newest first (current + history). flags: [[date, type, severity], ...].
    long_run: yearly summary (metrics.long_run) covering older years."""
    out: Dict = {}
    qs = quarters or []
    today = today or date.today()
    if not qs:
        return out
    bank = any(q.get("isBank") for q in qs[:4])

    # Cash conversion over the last two annual cash-flow statements.
    annual = [q for q in qs if (q.get("cf") or {}).get("months") == 12 and q["cf"].get("cfo") is not None]
    if annual and not bank:
        cfo = sum(q["cf"]["cfo"] for q in annual[:2])
        pat = 0.0
        for q in annual[:2]:
            i = qs.index(q)
            p = _ttm(qs, "pat", i)
            if p is None:
                pat = None
                break
            pat += p
        if pat and pat > 0:
            out["cc"] = round(cfo / pat, 2)
        cf = annual[0]["cf"]
        if cf.get("capex") is not None and cf.get("cfo") and cf["cfo"] > 0:
            out["reinv"] = round(abs(cf["capex"]) / cf["cfo"] * 100, 0)

    # Working-capital days, latest balance sheet vs a year earlier.
    bss = [q for q in qs if q.get("bs")]
    if bss and not bank:
        i0 = qs.index(bss[0])
        prev = _year_ago(bss, "bs")
        if prev:
            i1 = qs.index(prev)
            r0, r1 = _ttm(qs, "revenue", i0), _ttm(qs, "revenue", i1)
            for field, key in (("receivables", "rdd"), ("inventories", "idd")):
                a, b = _days(bss[0], field, r0), _days(prev, field, r1)
                if a is not None and b is not None:
                    out[key] = round(a - b, 0)

    # Dilution over ~3 years.
    sh0 = metrics.shares_of(qs)
    old = [q for q in qs if (date.fromisoformat(qs[0]["endDate"]) - date.fromisoformat(q["endDate"])).days >= 1000]
    sh1 = metrics.shares_of(old) if old else None
    if sh0 and sh1:
        out["dil3"] = round((sh0 / sh1 - 1) * 100, 1)

    # Yearly view (up to ~8 years): growth streak, 3-year incremental ROCE,
    # 5-year sales / profit CAGR.
    years = _years(qs, long_run)
    streak = 0
    for a, b in zip(years, years[1:]):
        if a.get("r") and b.get("r") and int(a["fy"][2:]) == int(b["fy"][2:]) + 1 and a["r"] > b["r"]:
            streak += 1
        else:
            break
    if len(years) >= 2:
        out["gyrs"] = streak
    # Cyclical by the numbers (not just the industry name): years profit fell,
    # and the deepest fall of EBIT margin from an earlier peak (points).
    out["yrs"] = len(years)
    recent = years[:7]
    if len(recent) >= 3:
        out["pdy"] = sum(1 for a, b in zip(recent, recent[1:])
                         if a.get("p") is not None and b.get("p") is not None and a["p"] < b["p"])
        margins = [y["e"] / y["r"] * 100 for y in reversed(recent) if y.get("e") is not None and (y.get("r") or 0) > 0]
        peak, dd, rel = None, 0.0, 0.0
        for m in margins:  # oldest -> newest
            peak = m if peak is None else max(peak, m)
            dd = max(dd, peak - m)
            if peak > 0:
                rel = max(rel, (peak - m) / peak * 100)
        if len(margins) >= 3:
            out["mdd"] = round(dd, 1)        # points
            out["mddr"] = round(rel, 1)      # % of the peak margin
    if not bank and len(years) >= 4:
        y0, y3 = years[0], years[3]
        if all(k in y for y in (y0, y3) for k in ("e", "c")) and y0["c"] - y3["c"] > 0:
            out["iroce"] = round((y0["e"] - y3["e"]) / (y0["c"] - y3["c"]) * 100, 1)
    if len(years) >= 4:
        y0, y3 = years[0], years[3]
        for k, key in (("r", "r3y"), ("p", "p3y")):
            if (y0.get(k) or 0) > 0 and (y3.get(k) or 0) > 0:
                out[key] = round(((y0[k] / y3[k]) ** (1 / 3) - 1) * 100, 1)
    if len(years) >= 6:
        y0, y5 = years[0], years[5]
        for k, key in (("r", "r5"), ("p", "p5")):
            if (y0.get(k) or 0) > 0 and (y5.get(k) or 0) > 0:
                out[key] = round(((y0[k] / y5[k]) ** (1 / 5) - 1) * 100, 1)

    # Shareholding: institutions and pledge change.
    pts = sorted((h for h in holding or [] if h.get("date")), key=lambda h: h["date"], reverse=True)
    if pts:
        now = pts[0]
        if now.get("fii") is not None and now.get("dii") is not None:
            out["inst"] = round(now["fii"] + now["dii"], 2)
        d0 = date.fromisoformat(now["date"][:10])
        old_h = next((h for h in pts[1:] if (d0 - date.fromisoformat(h["date"][:10])).days >= 300), None)
        if old_h and now.get("pledge") is not None:
            out["pld"] = round(now["pledge"] - (old_h.get("pledge") or 0), 2)

    # Announcement red flags in the last two years.
    cutoff = (today - timedelta(days=730)).isoformat()
    high = [f for f in flags or [] if f[0] >= cutoff and f[2] == "high"]
    if flags is not None:
        out["evf"] = len(high)
    if call_info and call_info.get("calls12") is not None:
        out["calls12"] = call_info["calls12"]

    rfl = []
    if out.get("cc") is not None:
        out["cc"] = min(out["cc"], 3.0)  # tiny profits make the ratio meaningless
    if out.get("cc") is not None and out["cc"] < 0.5:
        rfl.append("cash")
    if out.get("rdd") is not None and out["rdd"] > 30:
        rfl.append("receivables")
    if out.get("idd") is not None and out["idd"] > 45:
        rfl.append("inventory")
    if out.get("dil3") is not None and out["dil3"] > 25:
        rfl.append("dilution")
    if out.get("pld") is not None and out["pld"] > 5:
        rfl.append("pledge")
    if out.get("evf"):
        rfl += sorted({f[1] for f in high})
    out["rf"] = len(rfl)
    if rfl:
        out["rfl"] = ",".join(rfl)
    return out
