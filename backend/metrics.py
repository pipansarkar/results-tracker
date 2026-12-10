"""Valuation and quality ratios from quarterly results + latest price.

TTM ("trailing twelve months") = sum of the latest 4 consecutive quarters.
All money in ₹ crore; shares in crore; prices in ₹.

Ratios are left out (None) when they'd be misleading: negative earnings
for P/E, non-positive growth for PEG, and debt/EV-based ratios for banks.
"""
from __future__ import annotations

import csv
import io
import zipfile
from datetime import date, timedelta
from typing import Dict, List, Optional


def _ttm(quarters: List[Dict], key: str, start: int) -> Optional[float]:
    """Sum of 4 consecutive quarters starting at index `start` (0 = latest,
    4 = a year earlier). SME half-years: 2 halves, start in quarters / 2."""
    half = bool(quarters) and (quarters[0].get("period") or "").startswith("H")
    n, lo, hi = (2, 170, 195) if half else (4, 80, 100)
    start = start // 2 if half else start
    qs = quarters[start:start + n]
    if len(qs) < n:
        return None
    # Periods must be consecutive (~3 or ~6 months apart).
    for a, b in zip(qs, qs[1:]):
        gap = (date.fromisoformat(a["endDate"]) - date.fromisoformat(b["endDate"])).days
        if not lo <= gap <= hi:
            return None
    vals = [q.get(key) for q in qs]
    if any(v is None for v in vals):
        return None
    return sum(vals)


_HALF_KEYS = ("revenue", "pat", "ebitda", "eps", "pbt", "financeCost")


def as_halves(quarters: List[Dict]) -> List[Dict]:
    """Companies that moved from SME (half-yearly) to quarterly reporting:
    pair Q1+Q2 / Q3+Q4 of a year into H1 / H2 and keep the older halves, so
    the latest half compares with the year-ago half. Newest first."""
    out, by = [], {q["period"]: q for q in quarters}
    for q in quarters:
        p = q["period"]
        if p.startswith("H"):
            out.append(q)
        elif p[:2] in ("Q2", "Q4"):
            first = by.get(("Q1" if p[:2] == "Q2" else "Q3") + p[2:])
            if first:
                h = {"period": ("H1" if p[:2] == "Q2" else "H2") + p[2:], "endDate": q["endDate"]}
                for k in _HALF_KEYS:
                    a, b = q.get(k), first.get(k)
                    h[k] = None if a is None or b is None else a + b
                out.append(h)
    seen, uniq = set(), []
    for h in sorted(out, key=lambda h: h["endDate"], reverse=True):
        if h["period"] not in seen:
            seen.add(h["period"])
            uniq.append(h)
    return uniq


def _half_growth(m: Dict, quarters: List[Dict]) -> None:
    """Growth on a half-year basis when the year-ago quarter isn't on record
    but the year-ago half is (ex-SME companies)."""
    if quarters[0]["period"].startswith("H") or not any(q["period"].startswith("H") for q in quarters):
        return
    hv = as_halves(quarters)
    if not hv or hv[0]["endDate"] != quarters[0]["endDate"]:
        return  # the latest quarter doesn't close a half (Q1 / Q3)
    h0 = hv[0]
    ago = next((h for h in hv[1:] if h["period"][:2] == h0["period"][:2]), None)
    if m["rg"] is None and ago:
        m["rg"] = _r(_pct(h0.get("revenue"), ago.get("revenue")), 1)
        m["pg"] = _r(_pct(h0.get("pat"), ago.get("pat")), 1)
        if m["rg"] is not None:
            m["rgh"] = 1  # half-year basis
    if m["rgt"] is None:
        rev, prev = _ttm(hv, "revenue", 0), _ttm(hv, "revenue", 4)
        m["rgt"] = _r(_pct(rev, prev), 1)
        m["pgt"] = _r(_pct(_ttm(hv, "pat", 0), _ttm(hv, "pat", 4)), 1)
        if m["rev"] is None and rev is not None:
            m["rev"] = _r(rev, 0)


def _pct(now: Optional[float], before: Optional[float]) -> Optional[float]:
    if now is None or before is None or before <= 0:
        return None
    return (now - before) / before * 100


def _r(v: Optional[float], nd: int = 2) -> Optional[float]:
    return None if v is None else round(v, nd)


def shares_of(quarters: List[Dict]) -> Optional[float]:
    """Shares outstanding (crore), newest first quarters.

    Filings give paid-up capital and face value, and a few report the face
    value in odd units, putting the count off by 10x-100,000x. Cross-check
    against profit / EPS of the latest quarter and use that when they
    disagree by more than 3x."""
    shares = next((q["shares"] for q in quarters if q.get("shares")), None)
    implied = next((q["pat"] / q["eps"] for q in quarters[:4]
                    if q.get("pat") and q.get("eps") and abs(q["eps"]) >= 0.05
                    and q["pat"] * q["eps"] > 0 and abs(q["pat"]) >= 1), None)
    if implied and (not shares or not 1 / 3 < shares / implied < 3):
        return implied
    return shares


def compute(quarters: List[Dict], price: Optional[float],
            dividends: Optional[List[Dict]] = None, today: Optional[date] = None) -> Dict:
    """quarters: newest first, as stored in companies/{symbol}."""
    if not quarters:
        return {}
    q0 = quarters[0]
    ago = next((q for q in quarters[1:] if q["period"][:2] == q0["period"][:2]), None)

    rev, pat = _ttm(quarters, "revenue", 0), _ttm(quarters, "pat", 0)
    ebitda, eps = _ttm(quarters, "ebitda", 0), _ttm(quarters, "eps", 0)
    pbt, fin = _ttm(quarters, "pbt", 0), _ttm(quarters, "financeCost", 0)
    rev_prev, pat_prev = _ttm(quarters, "revenue", 4), _ttm(quarters, "pat", 4)
    eps_prev = _ttm(quarters, "eps", 4)

    bs = next((q for q in quarters if q.get("equity")), {})
    bs_prev = next((q for q in quarters if q.get("equity") and q["endDate"] < bs.get("endDate", "")
                    and (date.fromisoformat(bs["endDate"]) - date.fromisoformat(q["endDate"])).days > 300), None) if bs else None
    shares = shares_of(quarters)
    bank = bool(bs.get("isBank"))
    equity, debt, cash = bs.get("equity"), bs.get("debt"), bs.get("cash")
    avg_equity = (equity + bs_prev["equity"]) / 2 if equity and bs_prev else equity

    m: Dict = {
        "q": q0["period"],
        "rev": _r(rev, 0), "pat": _r(pat, 0),
        "rg": _r(_pct(q0.get("revenue"), (ago or {}).get("revenue")), 1),   # latest qtr YoY
        "pg": _r(_pct(q0.get("pat"), (ago or {}).get("pat")), 1),
        "rgt": _r(_pct(rev, rev_prev), 1),                                 # TTM YoY
        "pgt": _r(_pct(pat, pat_prev), 1),
        "ebm": _r(ebitda / rev * 100 if ebitda is not None and rev else None, 1),
        "npm": _r(pat / rev * 100 if pat is not None and rev else None, 1),
        "eps": _r(eps),
        "roe": _r(pat / avg_equity * 100 if pat is not None and avg_equity and avg_equity > 0 else None, 1),
        "bank": bank or None,
    }
    if m["rg"] is None or m["rgt"] is None:
        _half_growth(m, quarters)
    m["qs"] = quarter_stats(quarters) or None
    # Quarter-level record for companies with a short history on NSE: how many
    # quarters in a row (newest first) sales grew 10%+ year on year.
    streak, stats = 0, quarter_stats(quarters, n=8)
    for s in stats:
        if s.get("rg") is None or s["rg"] < 10:
            break
        streak += 1
    m["qrec"] = streak
    m["qyy"] = sum(1 for s in stats if s.get("rg") is not None)  # quarters with a year-ago figure
    m.update(seasonality(quarters))
    # Is the profit real and repeatable? Share of pre-tax profit from other
    # income and one-off gains; latest quarter's share of the year's profit;
    # last year's net margin (a tiny base makes any % growth look huge).
    oi, exc = _ttm(quarters, "otherIncome", 0), _ttm(quarters, "exceptional", 0)
    if pbt and pbt > 0 and oi is not None:
        m["oip"] = _r((oi + max(exc or 0, 0)) / pbt * 100, 1)
    if pat and pat > 0 and q0.get("pat") is not None:
        m["spk"] = _r(q0["pat"] / pat * 100, 1)
    if rev_prev and pat_prev is not None:
        m["npy"] = _r(pat_prev / rev_prev * 100, 1)
    m["fy"] = year_stats(quarters) or None
    if not bank:
        cap_employed = (equity or 0) + (debt or 0)
        m["roce"] = _r((pbt + fin) / cap_employed * 100 if pbt is not None and fin is not None
                       and equity and cap_employed > 0 else None, 1)
        m["de"] = _r(debt / equity if debt is not None and equity and equity > 0 else None)

    if price and shares:
        mcap = price * shares
        m["p"] = _r(price)
        m["mc"] = _r(mcap, 0)
        m["pe"] = _r(price / eps if eps and eps > 0 else None, 1)
        g = _pct(eps, eps_prev)
        m["peg"] = _r(m["pe"] / g if m["pe"] and g and g > 0 else None)
        m["pb"] = _r(mcap / equity if equity and equity > 0 else None)
        m["bv"] = _r(equity / shares if equity else None)
        if not bank and ebitda and ebitda > 0:
            m["ev"] = _r((mcap + (debt or 0) - (cash or 0)) / ebitda, 1)
    if price and dividends:
        cutoff = ((today or date.today()) - timedelta(days=365)).isoformat()
        dps = sum(d.get("amount") or 0 for d in dividends if (d.get("exDate") or "") >= cutoff)
        if dps > 0:
            m["dps"] = _r(dps)
            m["dy"] = _r(dps / price * 100)
    return {k: v for k, v in m.items() if v is not None}


def quarter_stats(quarters: List[Dict], n: int = 4) -> List[Dict]:
    """Per-quarter figures for the screener's quarter filter (newest first):
    q period, r revenue, p profit, rg/pg YoY %, rq/pq QoQ %, em EBITDA margin %, nm net margin %."""
    out = []
    for i, q in enumerate(quarters[:n]):
        ago = next((x for x in quarters[i + 1:i + 6] if x["period"][:2] == q["period"][:2]
                    and x["period"][4:] != q["period"][4:]), None)
        prev = quarters[i + 1] if i + 1 < len(quarters) else None
        try:  # QoQ only against the directly preceding quarter
            gap = (date.fromisoformat(q["endDate"]) - date.fromisoformat(prev["endDate"])).days if prev else 0
            if not 80 <= gap <= 100:
                prev = None
        except (KeyError, TypeError, ValueError):
            prev = None
        rev, pat, ebitda = q.get("revenue"), q.get("pat"), q.get("ebitda")
        s = {
            "q": q["period"], "r": _r(rev, 0), "p": _r(pat, 0),
            "rg": _r(_pct(rev, (ago or {}).get("revenue")), 1),
            "pg": _r(_pct(pat, (ago or {}).get("pat")), 1),
            "rq": _r(_pct(rev, (prev or {}).get("revenue")), 1),
            "pq": _r(_pct(pat, (prev or {}).get("pat")), 1),
            "em": _r(ebitda / rev * 100 if ebitda is not None and rev else None, 1),
            "nm": _r(pat / rev * 100 if pat is not None and rev else None, 1),
        }
        out.append({k: v for k, v in s.items() if v is not None})
    return out


def long_run(quarters: List[Dict]) -> List[Dict]:
    """Compact yearly summary for up to ~8 fiscal years (newest first):
    fy, r revenue, p profit, e EBIT (PBT + finance cost), c capital employed
    (equity + debt at the latest quarter of that year that has them)."""
    years: Dict[str, Dict[str, Dict]] = {}
    for q in quarters:
        per = q.get("period") or ""
        if len(per) >= 6 and per[0] in "QH" and per[2:4] == "FY":
            years.setdefault(per[2:], {}).setdefault(per[:2], q)
    out = []
    for y, qs in years.items():
        if len(qs) != 4:
            continue
        def tot(k):
            v = [x.get(k) for x in qs.values()]
            return sum(v) if all(a is not None for a in v) else None
        row = {"fy": y, "r": _r(tot("revenue"), 0), "p": _r(tot("pat"), 0)}
        pbt, fin = tot("pbt"), tot("financeCost")
        if pbt is not None and fin is not None:
            row["e"] = _r(pbt + fin, 0)
        for key in ("Q4", "Q3", "Q2", "Q1"):
            q = qs.get(key) or {}
            if q.get("equity"):
                row["c"] = _r((q.get("equity") or 0) + (q.get("debt") or 0), 0)
                break
        out.append({k: v for k, v in row.items() if v is not None})
    return sorted(out, key=lambda r: int(r["fy"][2:]) if r["fy"][2:].isdigit() else 0, reverse=True)


def year_stats(quarters: List[Dict], n: int = 3) -> List[Dict]:
    """Full financial years (all four quarters reported), newest first:
    q 'FY26', r revenue, p profit, rg/pg YoY % vs the previous full year,
    em EBITDA margin %, nm net margin %."""
    years: Dict[str, Dict[str, Dict]] = {}
    for q in quarters:
        per = q.get("period") or ""
        if len(per) >= 6 and per[0] == "Q" and per[2:4] == "FY":
            years.setdefault(per[2:], {}).setdefault(per[:2], q)

    def total(qs: Dict[str, Dict], key: str) -> Optional[float]:
        vals = [x.get(key) for x in qs.values()]
        return sum(vals) if all(v is not None for v in vals) else None

    full = {y: qs for y, qs in years.items()
            if len(qs) == 4 and all(k[0] == "Q" for k in qs) or len(qs) == 2 and all(k[0] == "H" for k in qs)}
    out = []
    for y in sorted(full, key=lambda y: int(y[2:]) if y[2:].isdigit() else 0, reverse=True)[:n]:
        qs = full[y]
        prev = full.get(f"FY{int(y[2:]) - 1:02d}") if y[2:].isdigit() else None
        rev, pat, ebitda = total(qs, "revenue"), total(qs, "pat"), total(qs, "ebitda")
        st = {
            "q": y, "r": _r(rev, 0), "p": _r(pat, 0),
            "rg": _r(_pct(rev, total(prev, "revenue") if prev else None), 1),
            "pg": _r(_pct(pat, total(prev, "pat") if prev else None), 1),
            "em": _r(ebitda / rev * 100 if ebitda is not None and rev else None, 1),
            "nm": _r(pat / rev * 100 if pat is not None and rev else None, 1),
        }
        out.append({k: v for k, v in st.items() if v is not None})
    return out


# --------------------------------------------------------------- prices

BHAV_URL = "https://nsearchives.nseindia.com/content/cm/BhavCopy_NSE_CM_0_0_0_{d}_F_0000.csv.zip"


def latest_prices(nse, today: date, lookback: int = 7):
    """Closing prices from NSE's daily bhavcopy (one file for all stocks).
    Returns (trade_date_iso, {symbol: close}) for the latest available day."""
    for i in range(lookback):
        d = today - timedelta(days=i)
        if d.weekday() >= 5:
            continue
        try:
            raw = nse.download(BHAV_URL.format(d=d.strftime("%Y%m%d")))
            z = zipfile.ZipFile(io.BytesIO(raw))
        except Exception:
            continue
        text = z.read(z.namelist()[0]).decode("utf-8", errors="replace")
        prices = {}
        for r in csv.DictReader(io.StringIO(text)):
            if r.get("SctySrs") in ("EQ", "BE", "BZ", "SM", "ST") and r.get("ClsPric"):
                try:
                    prices[r["TckrSymb"]] = float(r["ClsPric"])
                except ValueError:
                    pass
        if prices:
            return d.isoformat(), prices
    return None, {}


def seasonality(quarters: List[Dict], min_share: float = 33.0) -> Dict:
    """Seasonal business: the same quarter of the year is the biggest in both of
    the last two years and brings 33%+ of that year's sales (an even year is
    25% each). The latest quarter being biggest is just growth, so it doesn't count.
    Returns {"seas": biggest share % this year, "sea": 1 if seasonal}."""
    w0, w1 = quarters[:4], quarters[4:8]
    if len(w1) < 4 or any(not (q.get("revenue") or 0) > 0 for q in w0 + w1):
        return {}
    out: Dict = {}
    peaks = []
    for w in (w0, w1):
        tot = sum(q["revenue"] for q in w)
        top = max(w, key=lambda q: q["revenue"])
        peaks.append((top["period"][:2], top["revenue"] / tot * 100, top is w[0]))
    out["seas"] = round(peaks[0][1], 1)
    (lab0, sh0, latest0), (lab1, sh1, _) = peaks
    if lab0 == lab1 and sh0 >= min_share and sh1 >= min_share and not latest0:
        out["sea"] = 1
    return out
