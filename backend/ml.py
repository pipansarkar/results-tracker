"""Machine-learning outlook: learns from the last two years which signals
went with stocks beating the market over the next 6 months.

Training rows are month-end snapshots. Each uses only results filed before
that date and prices up to that date; the label is the stock's percentile
rank of its next-6-month return among all stocks. Gradient-boosted trees
(scikit-learn) with heavy regularisation; missing values allowed.

Output: row key "ml" = percentile 0-100 of today's prediction (higher =
the model expects better relative returns). A statistical estimate, not
advice. walk_forward() reports out-of-sample skill vs the Growth Score.
"""
from __future__ import annotations

import logging
import math
from bisect import bisect_left, bisect_right
from datetime import date, timedelta
from statistics import median
from typing import Dict, List, Optional, Tuple

import growth
import metrics
import prices as px

log = logging.getLogger("pipeline")

HORIZON_DAYS = 182
FEATURES = ["rgt", "pgt", "rg", "pg", "cons", "ac", "mt", "ol", "ag", "ret", "de", "ebm", "npm",
            "ey", "bp", "logmc", "m1", "m3", "m6", "m12", "hi52", "lo52", "vol", "logliq", "sg", "sp"]


def _quarters_asof(quarters: List[Dict], t: str) -> List[Dict]:
    out = []
    for q in quarters or []:
        filed = (q.get("filedAt") or "")[:10]
        if not filed:  # assume ~45 days after the quarter ends
            try:
                filed = (date.fromisoformat(q["endDate"]) + timedelta(days=45)).isoformat()
            except (KeyError, ValueError):
                continue
        if filed <= t:
            out.append(q)
    return sorted(out, key=lambda q: q["endDate"], reverse=True)


def _price_at(ds: List[str], cl: List[float], t: str) -> Optional[float]:
    i = bisect_right(ds, t) - 1
    if i < 0 or (date.fromisoformat(t) - date.fromisoformat(ds[i])).days > 7:
        return None
    return cl[i]


def features_asof(doc: Dict, series: Tuple[List[str], List[float], List[float]], t: str) -> Optional[Dict]:
    """Feature dict for one company as of date t (YYYY-MM-DD), or None."""
    ds, cl, val = series
    qs = _quarters_asof(doc.get("quarters"), t)
    price = _price_at(ds, cl, t) if ds else None
    if not qs or not price:
        return None
    m = metrics.compute(qs, price)
    g = growth.company_metrics(qs, None, m)
    k = bisect_right(ds, t)
    sig = px.signals(ds[:k], cl[:k], val[:k], date.fromisoformat(t))
    f = {key: m.get(key) for key in ("rgt", "pgt", "rg", "pg", "de", "ebm", "npm")}
    f.update({key: g.get(key) for key in ("ac", "mt", "ol", "ag")})
    f.update({key: sig.get(key) for key in ("m1", "m3", "m6", "m12", "hi52", "lo52", "vol")})
    f["cons"] = g["cs"] / g["cn"] * 100 if g.get("cn") else None
    f["ret"] = m.get("roe") if m.get("bank") else (m.get("roce") if m.get("roce") is not None else m.get("roe"))
    f["ey"] = 100 / m["pe"] if m.get("pe") else None
    f["bp"] = 1 / m["pb"] if m.get("pb") else None
    f["logmc"] = math.log(m["mc"]) if m.get("mc") else None
    f["logliq"] = math.log(sig["liq"] + 0.01) if sig.get("liq") is not None else None
    f["bank"] = m.get("bank")
    return f


def add_sector(rows: Dict[str, Dict], sector_of: Dict[str, str]) -> None:
    by: Dict[str, Dict[str, list]] = {}
    for s, f in rows.items():
        sec = sector_of.get(s)
        if sec:
            b = by.setdefault(sec, {"rgt": [], "pgt": []})
            for k in ("rgt", "pgt"):
                if f.get(k) is not None:
                    b[k].append(f[k])
    for s, f in rows.items():
        b = by.get(sector_of.get(s) or "", {})
        f["sg"] = median(b["rgt"]) if len(b.get("rgt", [])) >= 5 else None
        f["sp"] = median(b["pgt"]) if len(b.get("pgt", [])) >= 5 else None


def growth_score(f: Dict) -> Optional[float]:
    """The rule-based Growth Score from the same as-of features (pillars with history)."""
    row = {"rgt": f.get("rgt"), "pgt": f.get("pgt"), "mt": f.get("mt"), "ac": f.get("ac"),
           "ag": f.get("ag"), "de": f.get("de"), "bank": f.get("bank"), "sg": f.get("sg"),
           "sp": f.get("sp"), "roce": f.get("ret")}
    if f.get("cons") is not None:
        row["cs"], row["cn"] = f["cons"] / 25, 4
    return growth.score(row).get("gs")


def month_ends(dates: List[str], start: str, end: str) -> List[str]:
    """Last stored trading day of each month between start and end."""
    out, last = [], None
    for d in dates:
        if d < start or d > end:
            continue
        if last and d[:7] != last[:7]:
            out.append(last)
        last = d
    if last and last[:7] != (out[-1][:7] if out else ""):
        out.append(last)
    return out


def _pct_ranks(values: Dict[str, float]) -> Dict[str, float]:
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


def build(companies: Dict[str, Dict], hist: "px.History", symbols, sector_of: Dict[str, str],
          today: date):
    """(snapshots {t: {sym: features}}, labels {t: {sym: percentile}}, series)."""
    series = {s: hist.series(s) for s in symbols}
    dates = hist.dates
    if not dates:
        return {}, {}, series
    start = (date.fromisoformat(dates[0]) + timedelta(days=30)).isoformat()
    snaps, labels = {}, {}
    for t in month_ends(dates, start, today.isoformat()):
        rows = {}
        for s in symbols:
            f = features_asof(companies.get(s) or {}, series[s], t)
            if f:
                rows[s] = f
        add_sector(rows, sector_of)
        snaps[t] = rows
        fwd = (date.fromisoformat(t) + timedelta(days=HORIZON_DAYS)).isoformat()
        if fwd <= dates[-1]:
            rets = {}
            for s in rows:
                ds, cl, _ = series[s]
                p0, p1 = _price_at(ds, cl, t), _price_at(ds, cl, fwd)
                if p0 and p1:
                    rets[s] = p1 / p0 - 1
            if len(rets) >= 200:
                labels[t] = _pct_ranks(rets)
    return snaps, labels, series


def _matrix(rows: Dict[str, Dict], syms: List[str]):
    import numpy as np
    return np.array([[(rows[s].get(k) if rows[s].get(k) is not None else np.nan) for k in FEATURES]
                     for s in syms], dtype=float)


def _model():
    from sklearn.ensemble import HistGradientBoostingRegressor
    return HistGradientBoostingRegressor(max_depth=3, learning_rate=0.05, max_iter=150,
                                         min_samples_leaf=200, l2_regularization=1.0, random_state=0)


def _fit(snaps, labels, train_ts):
    import numpy as np
    X, y = [], []
    for t in train_ts:
        syms = [s for s in labels[t] if s in snaps[t]]
        if syms:
            X.append(_matrix(snaps[t], syms))
            y.extend(labels[t][s] for s in syms)
    if not X:
        return None
    m = _model()
    m.fit(np.vstack(X), np.array(y))
    return m


def _spearman(a: List[float], b: List[float]) -> float:
    if len(a) < 3:
        return float("nan")
    ra, rb = _pct_ranks(dict(enumerate(a))), _pct_ranks(dict(enumerate(b)))
    xs, ys = [ra[i] for i in range(len(a))], [rb[i] for i in range(len(b))]
    mx, my = sum(xs) / len(xs), sum(ys) / len(ys)
    cov = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    vx = sum((x - mx) ** 2 for x in xs)
    vy = sum((y - my) ** 2 for y in ys)
    return cov / math.sqrt(vx * vy) if vx and vy else 0.0


def walk_forward(snaps, labels) -> List[Dict]:
    """Per test month: out-of-sample rank correlation of the model and of
    the Growth Score with the next-6-month return ranks."""
    out = []
    labelled = sorted(labels)
    for t in labelled:
        cutoff = (date.fromisoformat(t) - timedelta(days=HORIZON_DAYS)).isoformat()
        train = [x for x in labelled if x <= cutoff]  # labels known by t: no look-ahead
        if len(train) < 3:
            continue
        model = _fit(snaps, labels, train)
        syms = [s for s in labels[t] if s in snaps[t]]
        pred = list(model.predict(_matrix(snaps[t], syms)))
        y = [labels[t][s] for s in syms]
        gs_pairs = [(growth_score(snaps[t][s]), labels[t][s]) for s in syms]
        gs_pairs = [(a, b) for a, b in gs_pairs if a is not None]
        top = sorted(zip(pred, y), reverse=True)[:max(1, len(y) // 5)]
        out.append({"t": t, "n": len(syms), "ml": round(_spearman(pred, y), 3),
                    "gs": round(_spearman([a for a, _ in gs_pairs], [b for _, b in gs_pairs]), 3),
                    "mlTop20": round(sum(b for _, b in top) / len(top), 1)})
    return out


def predict_today(snaps, labels, rows_today: Dict[str, Dict]) -> Dict[str, float]:
    """Train on every labelled month, score today's rows -> {sym: percentile}."""
    model = _fit(snaps, labels, sorted(labels))
    if model is None or not rows_today:
        return {}
    syms = list(rows_today)
    pred = model.predict(_matrix(rows_today, syms))
    return {s: round(p) for s, p in _pct_ranks(dict(zip(syms, map(float, pred)))).items()}
