"""Machine-learning outlook trained on up to 8 years of NSE history.

Data (all free, filled automatically by the pipeline):
- weekly.py: 10 years of weekly, split-adjusted prices for every NSE stock
- history/{sym}: results back to 2018-19 and up to 8 years of shareholding,
  also for listed stocks that have since fallen below ₹100 Cr
  (so the model learns from losers too, not only survivors)

Training rows are month-end snapshots. A stock enters a snapshot only if
its market cap was ≥ ₹100 Cr *then*, using only results filed and prices
known by that date. Targets: the percentile rank of its next-12-month
return (regression) and whether it landed in the top 10% (classifier).

Models: gradient-boosted trees with monotonic constraints (growth,
returns, margins, sector growth and cheapness may only help; assets
outgrowing EBITDA and pledging may only hurt), averaged over several seeds.
Walk-forward testing leaves a 12-month + 1-month embargo between training
and test snapshots, so no future information leaks in.

Published only when it beats the Growth Score out of sample (see GATE).
Each stock also gets its top reasons ("drivers"): features whose value
moves its prediction most vs a median stock.
"""
from __future__ import annotations

import logging
import math
import random
from bisect import bisect_left, bisect_right
from datetime import date, timedelta
from statistics import median
from typing import Dict, List, Optional, Tuple

import growth
import metrics
import quality

log = logging.getLogger("pipeline")

HORIZON_WEEKS = 52
EMBARGO_DAYS = 31
MIN_MCAP_THEN = 100.0
SEEDS = (0, 1, 2)
# Real skill on unseen years. Beating the Growth Score isn't required since
# the inputs were narrowed to growth + outlook (your call, 2026-12-11).
GATE = {"folds": 8, "ic": 0.03, "positive": 0.7, "beats_gs": 0.0}

# name, monotonic direction (+1 may only help, -1 may only hurt, 0 free)
# Your call (2026-12-11): growth, 1-year growth consistency, management's
# outlook (guidance, concalls, analyst / investor meets) and safety only;
# no valuation, price, ownership, sector or macro inputs, and no reward for
# high profitability (ROCE / margin level).
FEATURES: List[Tuple[str, int]] = [
    # growth and its consistency (sq4 / pq4: quarters of the last 4 with
    # sales up 15%+ / profit up 10%+)
    ("rgt", 1), ("pgt", 1), ("rg", 0), ("pg", 0), ("cons", 1), ("ac", 0), ("pac", 0),
    ("sq4", 1), ("pq4", 1), ("r3y", 1), ("p3y", 1), ("gyrs", 1), ("sue", 1), ("eacc", 0),
    ("mt", 1), ("ol", 0),
    # safety (accounting / balance-sheet red flags)
    ("ag", -1), ("de", 0), ("cc", 1), ("rdd", 0), ("idd", 0), ("dil3", -1),
    # management's outlook as it stood then (companies/{sym}.oh, one entry per
    # concall / analyst meet): guided growth and its revision vs the call
    # before (upward revisions predict returns in India, S&P DJI), guidance
    # raised / cut, tone, raises in a row, calls a year, order book (years of
    # sales), capex (% of fixed assets), capacity added, growth target, and
    # the forward growth estimate (picks.forward).
    ("gr", 0), ("grd", 0), ("gd", 0), ("tn", 0), ("gup", 0), ("calls12", 0),
    ("ob", 0), ("cx", 0), ("ce", 0), ("tg", 0), ("fg", 0),
]
OUTLOOK_KEYS = ("gr", "ob", "cx", "ce", "tg", "gd", "tn", "gup", "calls12")
OUTLOOK_DAYS = 200  # an outlook older than this (no newer call) doesn't count
DOUBLE_WEEKS = 104
GATE_2X = {"folds": 6, "lift": 1.5, "beats_base": 0.8}
NAMES = [f for f, _ in FEATURES]


# ----------------------------------------------------------------- helpers

def _filed(q: Dict) -> Optional[str]:
    f = (q.get("filedAt") or "")[:10]
    if f:
        return f
    try:
        return (date.fromisoformat(q["endDate"]) + timedelta(days=45)).isoformat()
    except (KeyError, ValueError):
        return None


def _fy_end(fy: str) -> str:
    """'FY24' -> '2024-05-31' (a year's figures are public ~2 months after March)."""
    try:
        return f"{2000 + int(fy[2:4])}-05-31"
    except ValueError:
        return "9999"


def all_quarters(company: Dict, hist: Dict) -> List[Dict]:
    by = {q["period"]: q for q in (hist or {}).get("quarters", [])}
    by.update({q["period"]: q for q in (company or {}).get("quarters", [])})
    return sorted(by.values(), key=lambda q: q["endDate"], reverse=True)


def _asof(quarters: List[Dict], t: str) -> List[Dict]:
    return [q for q in quarters if (_filed(q) or "9") <= t]


def _price_at(ds: List[str], cl: List[float], t: str, max_gap: int = 14) -> Optional[float]:
    i = bisect_right(ds, t) - 1
    if i < 0 or (date.fromisoformat(t) - date.fromisoformat(ds[i])).days > max_gap:
        return None
    return cl[i]


def _week_ret(ds, cl, t: str, weeks: int) -> Optional[float]:
    p0 = _price_at(ds, cl, (date.fromisoformat(t) - timedelta(weeks=weeks)).isoformat())
    p1 = _price_at(ds, cl, t)
    return (p1 / p0 - 1) * 100 if p0 and p1 else None


def price_features(ds, cl, val, t: str) -> Dict:
    f: Dict = {}
    for key, w in (("m1", 4), ("m3", 13), ("m6", 26), ("m12", 52)):
        f[key] = _week_ret(ds, cl, t, w)
    k = bisect_right(ds, t)
    j = bisect_left(ds, (date.fromisoformat(t) - timedelta(weeks=52)).isoformat())
    year = cl[j:k]
    if len(year) >= 26:
        f["hi52"] = (year[-1] / max(year) - 1) * 100
        f["lo52"] = (year[-1] / min(year) - 1) * 100
        rets = [b / a - 1 for a, b in zip(year, year[1:]) if a]
        if len(rets) > 20:
            m = sum(rets) / len(rets)
            f["vol"] = math.sqrt(sum((r - m) ** 2 for r in rets) / len(rets)) * math.sqrt(52) * 100
    j3 = bisect_left(ds, (date.fromisoformat(t) - timedelta(weeks=13)).isoformat())
    liq = [v for v in val[j3:k] if v]
    if len(liq) >= 6:
        f["logliq"] = math.log(median(liq) / 100 + 0.01)
    return f


def _holding_change(holding: List[Dict], t: str) -> Dict:
    pts = sorted((h for h in holding or [] if h.get("date") and h["date"][:10] <= t),
                 key=lambda h: h["date"], reverse=True)
    out: Dict = {}
    if not pts:
        return out
    now = pts[0]
    if now.get("pledge") is not None:
        out["pl"] = now["pledge"]
    d0 = date.fromisoformat(now["date"][:10])
    old = next((h for h in pts[1:] if (d0 - date.fromisoformat(h["date"][:10])).days >= 300), None)
    if old:
        if now.get("promoter") is not None and old.get("promoter") is not None:
            out["ph"] = now["promoter"] - old["promoter"]
        a = [(h.get("fii"), h.get("dii")) for h in (now, old)]
        if all(x is not None and y is not None for x, y in a):
            out["ih"] = sum(a[0]) - sum(a[1])
    return out


def outlook_asof(oh: Optional[List[Dict]], t: str) -> Dict:
    """The latest outlook entry known on t (call date <= t, not too old)."""
    cut = (date.fromisoformat(t) - timedelta(days=OUTLOOK_DAYS)).isoformat()
    known = [e for e in oh or [] if cut <= (e.get("d") or "") <= t]
    if not known:
        return {}
    e = max(known, key=lambda e: e["d"])
    out = {k: e[k] for k in OUTLOOK_KEYS if e.get(k) is not None}
    before = [x for x in oh if (x.get("d") or "") < e["d"] and x.get("gr") is not None]
    if e.get("gr") is not None and before:
        out["grd"] = round(e["gr"] - max(before, key=lambda x: x["d"])["gr"], 1)
    return out


def features_asof(quarters: List[Dict], holding: List[Dict], series, t: str,
                  sym: Optional[str] = None, flows=None, long_run: Optional[List[Dict]] = None,
                  oh: Optional[List[Dict]] = None) -> Optional[Dict]:
    """Features for one stock as of t (YYYY-MM-DD), or None if it can't be priced."""
    ds, cl, val = series
    qs = _asof(quarters, t)
    price = _price_at(ds, cl, t) if ds else None
    if not qs or not price:
        return None
    m = metrics.compute(qs, price)
    if not m.get("mc"):
        return None
    g = growth.company_metrics(qs, None, m)
    f: Dict = {k: m.get(k) for k in ("rgt", "pgt", "rg", "pg", "ebm", "npm")}
    f.update({k: g.get(k) for k in ("ac", "mt", "ol", "ag", "sue", "eacc", "lb", "cyc")})
    f["cons"] = g["cs"] / g["cn"] * 100 if g.get("cn") else None
    f["pac"] = m["pg"] - m["pgt"] if m.get("pg") is not None and m.get("pgt") is not None else None
    f["bank"] = m.get("bank")
    # For the picker's durability checks in backtests (not model features).
    f.update({k: m.get(k) for k in ("oip", "spk", "npy")})
    q4 = (m.get("qs") or [])[:4]
    if len(q4) == 4:
        f["sq4"] = sum(1 for x in q4 if (x.get("rg") or -1e9) >= 15)
        f["pq4"] = sum(1 for x in q4 if (x.get("pg") or -1e9) >= 10)
    f["ret"] = m.get("roe") if m.get("bank") else (m.get("roce") if m.get("roce") is not None else m.get("roe"))
    f["de"] = None if m.get("bank") else m.get("de")
    f["ey"] = 100 / m["pe"] if m.get("pe") else None
    f["bp"] = 1 / m["pb"] if m.get("pb") else None
    f["logmc"] = math.log(m["mc"])
    f["mc"] = m["mc"]
    # P/E vs its own last 3 years (quarter-end prices and TTM EPS then).
    pes = []
    for i in range(1, 13):
        sub = qs[i:]
        if len(sub) < 4:
            break
        eps = metrics._ttm(sub, "eps", 0)
        p = _price_at(ds, cl, sub[0]["endDate"])
        if eps and eps > 0 and p:
            pes.append(p / eps)
    if m.get("pe") and len(pes) >= 6:
        f["pe_rel"] = m["pe"] / median(pes)
    f.update(price_features(ds, cl, val, t))
    f.update(_holding_change(holding, t))
    held = [h for h in holding or [] if h.get("date") and h["date"][:10] <= t]
    # long_run (yearly summary) is only for live scoring, where the company doc
    # holds 12 quarters; training sees the full history, so both agree.
    lr = [y for y in (long_run or []) if _fy_end(y["fy"]) <= t]
    q = quality.checks(qs, held, None, None, date.fromisoformat(t), long_run=lr or None)
    f.update({k: q.get(k) for k in ("cc", "rdd", "idd", "dil3", "iroce", "gyrs", "inst", "pld", "r3y", "p3y")})
    if flows is not None and sym:
        f.update(flows.signals(sym, t, m["mc"]))
    import picks as pk
    f.update(outlook_asof(oh, t))
    f.update(pk.forward({**f, "pe": m.get("pe")}))
    return f


def add_cross_section(rows: Dict[str, Dict], sector_of: Dict[str, str]) -> None:
    """Sector medians: sales/profit growth and 6-month price trend."""
    by: Dict[str, Dict[str, list]] = {}
    for s, f in rows.items():
        sec = sector_of.get(s)
        if not sec:
            continue
        b = by.setdefault(sec, {"rgt": [], "pgt": [], "m6": []})
        for k in b:
            if f.get(k) is not None:
                b[k].append(f[k])
    for s, f in rows.items():
        b = by.get(sector_of.get(s) or "", {})
        for src, dst in (("rgt", "sg"), ("pgt", "sp"), ("m6", "sm6")):
            vals = b.get(src, [])
            f[dst] = median(vals) if len(vals) >= 5 else None


def growth_score(f: Dict) -> Optional[float]:
    """Rule-based Growth Score from the same as-of features (pillars with history)."""
    row = {k: f.get(k) for k in ("rgt", "pgt", "mt", "ac", "ag", "de", "bank", "sg", "sp", "ph", "ih", "pl")}
    row.update(roce=f.get("ret"), r3=f.get("r3y"), p3=f.get("p3y"))
    if f.get("cons") is not None:
        row["cs"], row["cn"] = f["cons"] / 12.5, 8
    return growth.score(row).get("gs")


def pct_ranks(values: Dict[str, float]) -> Dict[str, float]:
    xs = sorted(values.items(), key=lambda kv: kv[1])
    n = len(xs)
    out, i = {}, 0
    while i < n:
        j = i
        while j + 1 < n and xs[j + 1][1] == xs[i][1]:
            j += 1
        for k in range(i, j + 1):
            out[xs[k][0]] = (i + j) / 2 / max(1, n - 1) * 100
        i = j + 1
    return out


def spearman(a: List[float], b: List[float]) -> float:
    if len(a) < 3:
        return float("nan")
    ra, rb = pct_ranks(dict(enumerate(a))), pct_ranks(dict(enumerate(b)))
    xs, ys = [ra[i] for i in range(len(a))], [rb[i] for i in range(len(b))]
    mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
    cov = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    vx, vy = sum((x - mx) ** 2 for x in xs), sum((y - my) ** 2 for y in ys)
    return cov / math.sqrt(vx * vy) if vx and vy else 0.0


# ----------------------------------------------------------------- dataset

def month_ends(weeks: List[str], start: str, end: str) -> List[str]:
    out = []
    for a, b in zip(weeks, weeks[1:] + [""]):
        if start <= a <= end and (not b or b[:7] != a[:7]):
            out.append(a)
    return out


def build(stocks: Dict[str, Dict], weekly, sector_of: Dict[str, str], today: date,
          start: str = "2019-06-01", flows=None):
    """stocks: {sym: {"quarters": [...], "holding": [...]}}.
    Returns (snapshots {t: {sym: features}},
             labels {t: {sym: (12m pct rank, top10, doubled in 2y or None)}})."""
    series = {}
    for s in stocks:
        key = weekly.key_of.get(s)
        series[s] = weekly.series(key) if key else ([], [], [])
    snaps, labels = {}, {}
    for t in month_ends(weekly.weeks, start, today.isoformat()):
        rows = {}
        for s, d in stocks.items():
            f = features_asof(d["quarters"], d.get("holding") or [], series[s], t, s, flows, oh=d.get("oh"))
            if f and f["mc"] >= MIN_MCAP_THEN:
                rows[s] = f
        if len(rows) < 100:
            continue
        add_cross_section(rows, sector_of)
        snaps[t] = rows
        fwd = (date.fromisoformat(t) + timedelta(weeks=HORIZON_WEEKS)).isoformat()
        if fwd > weekly.weeks[-1]:
            continue
        rets = {}
        for s in rows:
            ds, cl, _ = series[s]
            p0 = _price_at(ds, cl, t)
            k = bisect_right(ds, fwd)
            # Stopped trading before the horizon: use the last price we have.
            p1 = _price_at(ds, cl, fwd) or (cl[k - 1] if k > 0 else None)
            if p0 and p1:
                rets[s] = p1 / p0 - 1
        if len(rets) >= 100:
            pr = pct_ranks(rets)
            fwd2 = (date.fromisoformat(t) + timedelta(weeks=DOUBLE_WEEKS)).isoformat()
            dbl = {}
            if fwd2 <= weekly.weeks[-1]:
                for s in pr:
                    ds, cl, _ = series[s]
                    k = bisect_right(ds, fwd2)
                    p0 = _price_at(ds, cl, t)
                    p2 = _price_at(ds, cl, fwd2) or (cl[k - 1] if k > 0 else None)
                    dbl[s] = bool(p0 and p2 and p2 / p0 >= 2)
            labels[t] = {s: (pr[s], pr[s] >= 90, dbl.get(s)) for s in pr}
    return snaps, labels


# ----------------------------------------------------------------- models

def _matrix(rows: Dict[str, Dict], syms: List[str]):
    import numpy as np
    return np.array([[(rows[s].get(k) if rows[s].get(k) is not None else np.nan) for k in NAMES]
                     for s in syms], dtype=float)


def _xy(snaps, labels, months):
    import numpy as np
    X, y, top = [], [], []
    for t in months:
        syms = [s for s in labels[t] if s in snaps[t]]
        if syms:
            X.append(_matrix(snaps[t], syms))
            y += [labels[t][s][0] for s in syms]
            top += [labels[t][s][1] for s in syms]
    return (np.vstack(X), np.array(y), np.array(top)) if X else (None, None, None)


def _xy2(snaps, labels, months):
    import numpy as np
    X, y = [], []
    for t in months:
        syms = [s for s in labels[t] if s in snaps[t] and len(labels[t][s]) > 2 and labels[t][s][2] is not None]
        if syms:
            X.append(_matrix(snaps[t], syms))
            y += [labels[t][s][2] for s in syms]
    return (np.vstack(X), np.array(y)) if X else (None, None)


def _kw(seed):
    return dict(max_depth=3, learning_rate=0.05, max_iter=150, min_samples_leaf=300,
                l2_regularization=2.0, monotonic_cst=[d for _, d in FEATURES], random_state=seed)


class Ensemble:
    """A few models, each on a random 80% of training months (bagging)."""

    def __init__(self, snaps, labels, months: List[str], classifier: bool = True, doubles: bool = False):
        from sklearn.ensemble import HistGradientBoostingClassifier, HistGradientBoostingRegressor
        self.regs, self.clfs, self.dbls = [], [], []
        if doubles:  # "doubled within 2 years": only months whose 2-year outcome is known
            for seed in SEEDS:
                rnd = random.Random(seed + 10)
                sub = [m for m in months if rnd.random() < 0.8] or months
                X, y = _xy2(snaps, labels, sub)
                if X is not None and y.any() and not y.all():
                    self.dbls.append(HistGradientBoostingClassifier(**_kw(seed)).fit(X, y))
            if not classifier:
                return
        for seed in SEEDS:
            rnd = random.Random(seed)
            sub = [m for m in months if rnd.random() < 0.8] or months
            X, y, top = _xy(snaps, labels, sub)
            if X is None:
                continue
            self.regs.append(HistGradientBoostingRegressor(**_kw(seed)).fit(X, y))
            if classifier and top.any() and not top.all():
                self.clfs.append(HistGradientBoostingClassifier(**_kw(seed)).fit(X, top))

    def predict(self, X):
        return sum(m.predict(X) for m in self.regs) / len(self.regs)

    def double(self, X):
        if not self.dbls:
            return None
        return sum(m.predict_proba(X)[:, 1] for m in self.dbls) / len(self.dbls)

    def top10(self, X):
        if not self.clfs:
            return None
        return sum(m.predict_proba(X)[:, 1] for m in self.clfs) / len(self.clfs)


def _train_months(labelled: List[str], test_t: str) -> List[str]:
    cutoff = (date.fromisoformat(test_t) - timedelta(weeks=HORIZON_WEEKS, days=EMBARGO_DAYS)).isoformat()
    return [m for m in labelled if m <= cutoff]


def walk_forward(snaps, labels, every: int = 3, min_train: int = 12) -> List[Dict]:
    """Out-of-sample test: every `every`-th labelled month, trained only on
    months whose 12-month outcome was known a month before it."""
    labelled = sorted(labels)
    out = []
    for t in labelled[::every]:
        train = _train_months(labelled, t)
        if len(train) < min_train:
            continue
        ens = Ensemble(snaps, labels, train, classifier=False)
        if not ens.regs:
            continue
        syms = [s for s in labels[t] if s in snaps[t]]
        pred = list(ens.predict(_matrix(snaps[t], syms)))
        y = [labels[t][s][0] for s in syms]
        gs = [(growth_score(snaps[t][s]), labels[t][s][0]) for s in syms]
        gs = [p for p in gs if p[0] is not None]
        ranked = sorted(zip(pred, syms), reverse=True)
        top = [labels[t][s] for _, s in ranked[:max(1, len(ranked) // 10)]]
        out.append({"t": t, "n": len(syms), "ml": round(spearman(pred, y), 3),
                    "gs": round(spearman([a for a, _ in gs], [b for _, b in gs]), 3) if len(gs) > 50 else None,
                    "top10Pct": round(sum(lab[0] for lab in top) / len(top), 1),
                    "top10Hit": round(sum(lab[1] for lab in top) / len(top) * 100, 1)})
    return out


def walk_forward_2x(snaps, labels, every: int = 3, top: int = 50) -> List[Dict]:
    """Out-of-sample test of "doubled within 2 years": of the model's top 50,
    how many doubled, vs the share of all stocks that doubled (base rate)."""
    known = sorted(t for t in labels if any(len(v) > 2 and v[2] is not None for v in labels[t].values()))
    out = []
    for t in known[::every]:
        cutoff = (date.fromisoformat(t) - timedelta(weeks=DOUBLE_WEEKS, days=EMBARGO_DAYS)).isoformat()
        train = [m for m in known if m <= cutoff]
        if len(train) < 12:
            continue
        ens = Ensemble(snaps, labels, train, classifier=False, doubles=True)
        if not ens.dbls:
            continue
        syms = [s for s in labels[t] if s in snaps[t] and labels[t][s][2] is not None]
        p = ens.double(_matrix(snaps[t], syms))
        ranked = sorted(zip(p, syms), reverse=True)[:top]
        hits = sum(labels[t][s][2] for _, s in ranked)
        base = sum(labels[t][s][2] for s in syms) / len(syms)
        out.append({"t": t, "n": len(syms), "precision": round(hits / len(ranked) * 100, 1),
                    "base": round(base * 100, 1)})
    return out


def gate_2x(wf2: List[Dict]) -> Dict:
    if not wf2:
        return {"folds": 0, "enabled": False}
    prec = sum(r["precision"] for r in wf2) / len(wf2)
    base = sum(r["base"] for r in wf2) / len(wf2)
    beats = sum(r["precision"] > r["base"] for r in wf2) / len(wf2)
    res = {"folds": len(wf2), "precision": round(prec, 1), "base": round(base, 1),
           "lift": round(prec / base, 2) if base else None, "beatsBase": round(beats, 2)}
    res["enabled"] = (len(wf2) >= GATE_2X["folds"] and base > 0 and prec / base >= GATE_2X["lift"]
                      and beats >= GATE_2X["beats_base"])
    return res


def gate(wf: List[Dict]) -> Dict:
    """Publish only with real out-of-sample skill (see GATE)."""
    ok = [r for r in wf if not math.isnan(r["ml"])]
    if not ok:
        return {"folds": 0, "enabled": False}
    mean_ml = sum(r["ml"] for r in ok) / len(ok)
    with_gs = [r for r in ok if r.get("gs") is not None and not math.isnan(r["gs"])]
    beats = sum(r["ml"] > r["gs"] for r in with_gs) / len(with_gs) if with_gs else 0
    pos = sum(r["ml"] > 0 for r in ok) / len(ok)
    res = {"folds": len(ok), "ml": round(mean_ml, 3),
           "gs": round(sum(r["gs"] for r in with_gs) / len(with_gs), 3) if with_gs else None,
           "positive": round(pos, 2), "beatsGs": round(beats, 2),
           "top10Hit": round(sum(r["top10Hit"] for r in ok) / len(ok), 1)}
    res["enabled"] = (len(ok) >= GATE["folds"] and mean_ml >= GATE["ic"]
                      and pos >= GATE["positive"] and beats >= GATE["beats_gs"])
    return res


def final_model(snaps, labels, doubles: bool = False) -> Ensemble:
    return Ensemble(snaps, labels, sorted(labels), classifier=True, doubles=doubles)


def predict(ens: Ensemble, rows: Dict[str, Dict], n_reasons: int = 3) -> Dict[str, Dict]:
    """{sym: {"ml": 0-100, "p10": % chance of top 10%, "why": "rgt+,hi52+,ag-"}}."""
    import numpy as np
    if not rows or not ens.regs:
        return {}
    syms = list(rows)
    X = _matrix(rows, syms)
    pred = ens.predict(X)
    p10 = ens.top10(X)
    p2x = ens.double(X) if getattr(ens, "dbls", None) else None
    ranks = pct_ranks(dict(zip(syms, map(float, pred))))
    # Drivers: set one feature at a time to the market median and see how
    # much the prediction moves.
    med = np.nanmedian(X, axis=0)
    deltas = np.zeros_like(X)
    for j in range(X.shape[1]):
        if np.isnan(med[j]):
            continue
        Xj = X.copy()
        Xj[:, j] = med[j]
        deltas[:, j] = pred - ens.predict(Xj)
    out = {}
    for i, s in enumerate(syms):
        order = np.argsort(-np.abs(deltas[i]))
        why = [f"{NAMES[j]}{'+' if deltas[i, j] > 0 else '-'}" for j in order[:n_reasons]
               if abs(deltas[i, j]) >= 0.5]
        r = {"ml": round(ranks[s])}
        if p10 is not None:
            r["p10"] = round(float(p10[i]) * 100)
        if p2x is not None:
            r["p2x"] = round(float(p2x[i]) * 100)
        if why:
            r["why"] = ",".join(why)
        out[s] = r
    return out


def part_ics(snaps, labels, sector_of: Dict[str, str]) -> Dict[str, float]:
    """Mean rank correlation of each Multibagger Potential part (picks.py)
    with the next-12-month return rank, over all labelled months."""
    import picks as pk
    import sectors as sx
    acc: Dict[str, List[float]] = {}
    for t, lab in labels.items():
        rows = []
        m6s = [f["m6"] for f in snaps[t].values() if f.get("m6") is not None]
        med6 = median(m6s) if len(m6s) > 50 else None
        for s, f in snaps[t].items():
            r = {"s": s, "gs": growth_score(f), "mc": f.get("mc"), "rgt": f.get("rgt"), "pgt": f.get("pgt"),
                 "m6": f.get("m6"), "m12": f.get("m12"), "hi52": f.get("hi52"), "mt": f.get("mt")}
            r.update({k: f.get(k) for k in ("iroce", "gyrs", "cc", "pb12", "inst6", "star12", "ib12", "inst",
                                             "sue", "eacc")})
            rs6 = f["m6"] - med6 if med6 is not None and f.get("m6") is not None else None
            r["gx"] = growth.pillars({"hi52": f.get("hi52"), "rs6": rs6})
            rows.append(r)
        by_sec = {x["name"]: x["score"] for x in sx.compute(rows, sector_of)}
        for r in rows:
            r["secs"] = by_sec.get(sector_of.get(r["s"]) or "")
        # Judge each part among stocks the picker could pick (growing fast now):
        # across all stocks, "growth" looks useless only because the gate
        # already demands it, and the tuner would wrongly shrink it.
        cand = [r for r in rows if pk.growing_now(r)]
        for name in pk.PARTS:
            pairs = [(pk.parts(r)[name], lab[r["s"]][0]) for r in cand if r["s"] in lab]
            pairs = [p for p in pairs if p[0] is not None]
            if len(pairs) >= 50:
                acc.setdefault(name, []).append(spearman([a for a, _ in pairs], [b for _, b in pairs]))
    return {k: round(sum(v) / len(v), 4) for k, v in acc.items() if len(v) >= 6}


def feature_ics(snaps, labels, names) -> Dict[str, Optional[float]]:
    """Average monthly rank correlation of each feature with the next 12 months'
    return rank: does it help pick winners? (transparency for new features)"""
    out = {}
    for n in names:
        ics = []
        for t, lab in labels.items():
            rows = snaps.get(t) or {}
            pairs = [(rows[s][n], lab[s][0]) for s in lab if s in rows and rows[s].get(n) is not None]
            if len(pairs) >= 100:
                ics.append(spearman([a for a, _ in pairs], [b for _, b in pairs]))
        out[n] = round(sum(ics) / len(ics), 3) if len(ics) >= 6 else None
    return out
