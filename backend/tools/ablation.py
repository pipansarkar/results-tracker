"""Test picker rule variants on history (the December backtest), without
changing anything live. Run on the server:  python tools/ablation.py
Reads ~5,000 Firestore documents; writes nothing."""
from __future__ import annotations

import sys
from bisect import bisect_right
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import ml  # noqa: E402
import picks as pk  # noqa: E402
import run  # noqa: E402
import weekly as wk  # noqa: E402
from store import FirestoreStore  # noqa: E402

BASE = {k: getattr(pk, k) for k in ("MIN_ROCE", "MIN_ROCE_FLEX", "MIN_ROE_LENDER", "MIN_NPM_LENDER", "MIN_EBM",
                                    "MIN_NPM", "MIN_SALES_TTM", "MIN_PROFIT_TTM", "MIN_SALES_QTR", "MIN_PROFIT_QTR",
                                    "MIN_GOOD_QTRS", "MAX_ONE_OFF_PCT", "MAX_SPIKE_PCT", "MIN_BASE_MARGIN")}
LOW_Q = dict(MIN_ROCE=10.0, MIN_ROCE_FLEX=8.0, MIN_ROE_LENDER=12.0, MIN_NPM_LENDER=6.0, MIN_EBM=6.0, MIN_NPM=3.0)
LOWER_Q = dict(MIN_ROCE=8.0, MIN_ROCE_FLEX=6.0, MIN_ROE_LENDER=10.0, MIN_NPM_LENDER=5.0, MIN_EBM=5.0, MIN_NPM=2.0)
GROWTH15 = dict(MIN_SALES_TTM=15.0, MIN_PROFIT_TTM=15.0, MIN_SALES_QTR=10.0, MIN_PROFIT_QTR=5.0)
VARIANTS = {
    "now (strict)": {},
    "ROCE/ROE lower (10/12)": LOW_Q,
    "ROCE/ROE much lower (8/10)": LOWER_Q,
    "growth bar 15%": GROWTH15,
    "2 of 4 good quarters": dict(MIN_GOOD_QTRS=2),
    "one-off 40%, spike 55%": dict(MAX_ONE_OFF_PCT=40.0, MAX_SPIKE_PCT=55.0),
    "lower quality + 2 of 4": {**LOW_Q, "MIN_GOOD_QTRS": 2},
    "lower quality + growth 15%": {**LOW_Q, **GROWTH15},
    "all a little lower": {**LOW_Q, **GROWTH15, "MIN_GOOD_QTRS": 2, "MAX_ONE_OFF_PCT": 40.0, "MAX_SPIKE_PCT": 55.0},
    "no quality gate": dict(MIN_ROCE=-1e9, MIN_ROCE_FLEX=-1e9, MIN_ROE_LENDER=-1e9, MIN_NPM_LENDER=-1e9,
                            MIN_EBM=-1e9, MIN_NPM=-1e9),
}


def main() -> None:
    store = FirestoreStore()
    universe = run.load_universe(store)
    companies = dict(store.list("companies"))
    hist = dict(store.list("history"))
    sector_of = {s: (u.get("sector") or (companies.get(s) or {}).get("sector") or "") for s, u in universe.items()}
    industry_of = {s: ((companies.get(s) or {}).get("profile") or {}).get("industry") or "" for s in universe}
    stocks = {}
    for s in universe:
        h = hist.get(s) or {}
        qs = ml.all_quarters(companies.get(s) or {}, h)
        if qs:
            stocks[s] = {"quarters": qs, "holding": h.get("holding") or (companies.get(s) or {}).get("holding")}
    w = wk.Weekly.load(store)
    import flows as fl
    snaps, labels = ml.build(stocks, w, sector_of, run.date.today(), flows=fl.Flows.load(store))
    ser = {}

    def price_of(sym, iso):
        if sym not in ser:
            key = w.key_of.get(sym)
            ser[sym] = w.series(key)[:2] if key else ([], [])
        ds, cl = ser[sym]
        if not ds:
            return None
        if iso == "now":
            return cl[-1]
        i = bisect_right(ds, iso) - 1
        return cl[i] if i >= 0 else None

    print(f"{'variant':30} " + "  ".join(f"{y:>22}" for y in ("Dec-20", "Dec-21", "Dec-22", "Dec-23", "Dec-24")) + "   total 2x")
    for name, over in VARIANTS.items():
        for k, v in {**BASE, **over}.items():
            setattr(pk, k, v)
        bt = {b["start"][:4]: b for b in pk.backtest(snaps, price_of, sector_of, industry_of,
                                                     years=(2020, 2021, 2022, 2023, 2024))}
        cells, x2 = [], 0
        for y in ("2020", "2021", "2022", "2023", "2024"):
            b = bt.get(y)
            if b:
                x2 += b["x2"]
                cells.append(f"{b['n']:>2}p {b['avg']:+6.1f}% vs {b['bench']:+6.1f} {b['x2']}x2")
            else:
                cells.append(f"{'—':>22}")
        print(f"{name:30} " + "  ".join(f"{c:>22}" for c in cells) + f"   {x2:>3}")


if __name__ == "__main__":
    main()
