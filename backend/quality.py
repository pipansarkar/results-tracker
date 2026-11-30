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


def checks(quarters: List[Dict], holding: Optional[List[Dict]] = None,
           flags: Optional[List] = None, call_info: Optional[Dict] = None,
           today: Optional[date] = None) -> Dict:
    """quarters newest first (current + history). flags: [[date, type, severity], ...]."""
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

    # Incremental ROCE over ~3 years (EBIT = PBT + finance cost; capital = equity + debt).
    if not bank:
        j = next((k for k, q in enumerate(qs) if (date.fromisoformat(qs[0]["endDate"])
                                                  - date.fromisoformat(q["endDate"])).days >= 1000), None)
        if j is not None:
            e0 = _ttm(qs, "pbt", 0), _ttm(qs, "financeCost", 0)
            e1 = _ttm(qs, "pbt", j), _ttm(qs, "financeCost", j)
            c0 = next(((q.get("equity") or 0) + (q.get("debt") or 0) for q in qs[:3] if q.get("equity")), None)
            c1 = next(((q.get("equity") or 0) + (q.get("debt") or 0) for q in qs[j:j + 3] if q.get("equity")), None)
            if None not in e0 and None not in e1 and c0 and c1 and c0 - c1 > 0:
                out["iroce"] = round(((e0[0] + e0[1]) - (e1[0] + e1[1])) / (c0 - c1) * 100, 1)

    # Consecutive years of sales growth (full fiscal years).
    years = metrics.year_stats(qs, n=8)
    run_ = 0
    for y in years:
        if y.get("rg") is not None and y["rg"] > 0:
            run_ += 1
        else:
            break
    if years:
        out["gyrs"] = run_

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
