"""Learn how you pick a sector's quarter winner (tracker_themes winners),
from the numbers the app has for every company: sales growth vs peers,
growth vs guidance, margin vs guidance, guidance raised / cut, management
tone, margin trend, profit growth and promise keeping.

Your winners are few (~45 across ~30 sectors in Q2 FY27), so the model is a
small regularised logistic regression on features measured *relative to the
sector* (a winner is the best of its peers, not good in absolute terms).
It's tested by leaving one sector out at a time and checking whether it
finds your winner there; it's used only if it does better than the
hand-made rule (tracker.win_score). Each new quarter of your winners adds
training data (snapshots kept per quarter).
"""
from __future__ import annotations

import math
from statistics import median
from typing import Dict, List, Optional, Tuple

# name: how to read it from a screener row
FEATURES = ("growth", "vs_guide", "margin_vs_guide", "raised", "cut", "tone", "margin_trend",
            "profit_growth", "credibility", "ttm_growth", "size", "target", "margin", "order_book", "capex")
MIN_SECTORS = 8  # with fewer labelled sectors, don't trust a model


def _g(r: Dict) -> Optional[float]:
    return r.get("rg") if r.get("rg") is not None else r.get("rgt")


def raw(r: Dict) -> Dict[str, Optional[float]]:
    g = _g(r)
    return {
        "growth": g,
        "vs_guide": (g - r["gr"]) if g is not None and r.get("gr") is not None else None,
        "margin_vs_guide": (r["ebm"] - r["gm"]) if r.get("ebm") is not None and r.get("gm") is not None else None,
        "raised": 1.0 if (r.get("gup") or 0) > 0 else 0.0,
        "cut": 1.0 if r.get("gd") == -1 else 0.0,
        "tone": float(r["tn"]) if r.get("tn") is not None else None,
        "margin_trend": float(r["mt"]) if r.get("mt") is not None else None,
        "profit_growth": r.get("pg") if r.get("pg") is not None else r.get("pgt"),
        "credibility": r.get("cr"),
        "ttm_growth": r.get("rgt"),
        "size": math.log10(r["mc"]) if r.get("mc") else None,
        "target": r.get("gr") if r.get("gr") is not None else r.get("tg"),
        "margin": r.get("ebm"),
        "order_book": r.get("ob"),
        "capex": max(r.get("cx") or 0, r.get("ce") or 0) or None,
    }


def _clip(v: float, lo: float = -60, hi: float = 60) -> float:
    return max(lo, min(hi, v))


def sector_matrix(rows: List[Dict]) -> List[List[float]]:
    """Features relative to the sector: value minus the sector median
    (missing = the median, i.e. 0), growth-like values clipped."""
    raws = [raw(r) for r in rows]
    out = [[0.0] * len(FEATURES) for _ in rows]
    for j, f in enumerate(FEATURES):
        vals = [x[f] for x in raws if x[f] is not None]
        mid = median(vals) if vals else 0.0
        for i, x in enumerate(raws):
            v = x[f]
            out[i][j] = 0.0 if v is None else _clip(v - mid)
    return out


def dataset(sectors: List[Tuple[str, List[Dict], List[str]]]):
    """sectors: [(id, rows, winner symbols)] -> X, y, group per row.
    Only sectors with at least one winner in the app and 2+ companies."""
    X, y, grp = [], [], []
    for sid, rows, win in sectors:
        rows = [r for r in rows if r.get("mc")]
        if len(rows) < 2 or not any(r["s"] in win for r in rows):
            continue
        for r, x in zip(rows, sector_matrix(rows)):
            X.append(x)
            y.append(1 if r["s"] in win else 0)
            grp.append(sid)
    return X, y, grp


def fit(X, y):
    import numpy as np
    from sklearn.linear_model import LogisticRegression
    from sklearn.preprocessing import StandardScaler

    sc = StandardScaler().fit(np.array(X))
    m = LogisticRegression(C=0.3, class_weight="balanced", max_iter=500).fit(sc.transform(np.array(X)), y)
    return sc, m


def predict(model, rows: List[Dict]) -> List[float]:
    import numpy as np
    sc, m = model
    if not rows:
        return []
    return [float(p) for p in m.predict_proba(sc.transform(np.array(sector_matrix(rows))))[:, 1]]


def _hits(sectors, score_fn) -> Tuple[int, int]:
    """For each sector: top-k by score (k = your number of winners in the
    app) - how many are your winners."""
    hit = tot = 0
    for sid, rows, win in sectors:
        rows = [r for r in rows if r.get("mc")]
        mine = [r for r in rows if r["s"] in win]
        if len(rows) < 2 or not mine:
            continue
        k = len(mine)
        if k == len(rows):
            continue  # everyone won: nothing to learn or test
        scores = score_fn(sid, rows)
        top = [r["s"] for _, r in sorted(zip(scores, rows), key=lambda x: -x[0])[:k]]
        hit += sum(1 for s in top if s in win)
        tot += k
    return hit, tot


def evaluate(sectors) -> Dict:
    """Leave one sector out: model vs the rule vs chance."""
    import tracker as trk

    usable = [(sid, rows, win) for sid, rows, win in sectors
              if len([r for r in rows if r.get("mc")]) >= 2
              and 0 < sum(1 for r in rows if r.get("mc") and r["s"] in win) < len([r for r in rows if r.get("mc")])]

    def model_scores(sid, rows):
        train = [s for s in usable if s[0] != sid]
        X, y, _ = dataset(train)
        if len(set(y)) < 2:
            return [0.0] * len(rows)
        return predict(fit(X, y), rows)

    def rule_scores(sid, rows):
        peers = trk.peer_stats(rows)
        return [trk.win_score({**r, "del": trk.delivered_from_numbers(r) or "NA"}, peers) for r in rows]

    m_hit, tot = _hits(usable, model_scores)
    r_hit, _ = _hits(usable, rule_scores)
    chance = sum(sum(1 for r in rows if r.get("mc") and r["s"] in win) ** 2 / len([r for r in rows if r.get("mc")])
                 for _, rows, win in usable)
    return {"sectors": len(usable), "winners": tot, "model": m_hit, "rule": r_hit, "chance": round(chance, 1)}


def weights(model) -> Dict[str, float]:
    """What the model learned (standardised coefficients), for the app."""
    _, m = model
    return {f: round(float(c), 2) for f, c in zip(FEATURES, m.coef_[0])}


SNAP_KEYS = ("s", "mc", "rg", "rgt", "gr", "ebm", "gm", "gup", "gd", "tn", "mt", "pg", "pgt", "cr",
             "npm", "ob", "obg", "cx", "ce", "tg")
MARGIN = 3  # extra winners found (over the rule, in the leave-one-out test) before the model is used


def snapshot(rows_by_sym: Dict[str, Dict], symbols) -> Dict[str, Dict]:
    """Freeze the numbers you judged on (kept per quarter of your winners)."""
    return {s: {k: rows_by_sym[s][k] for k in SNAP_KEYS if rows_by_sym[s].get(k) is not None}
            for s in symbols if s in rows_by_sym}


def labelled_sectors(snaps: Dict[str, Dict[str, Dict]], your: Dict[str, List[Dict]]):
    """[(quarter:sector, rows, winners)] from every quarter with your winners."""
    out = []
    for q, rows in snaps.items():
        for t in your.get(q, []):
            rs = [rows[s] for s in t["symbols"] if s in rows]
            out.append((f"{q}:{t['id']}", rs, set(t["winners"])))
    return out


def train_and_test(sectors) -> Tuple[Optional[object], Dict]:
    """Model (or None) and its test report for the app."""
    report = evaluate(sectors)
    X, y, _ = dataset(sectors)
    model = fit(X, y) if len(set(y)) == 2 else None
    use = (model is not None and report["sectors"] >= MIN_SECTORS
           and report["model"] >= report["rule"] + MARGIN and report["model"] > report["chance"] + MARGIN)
    report["used"] = bool(use)
    if model is not None:
        report["weights"] = weights(model)
    return (model if use else None), report
