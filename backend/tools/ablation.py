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
                                    "MIN_GOOD_QTRS", "MAX_ONE_OFF_PCT", "MAX_SPIKE_PCT", "MIN_BASE_MARGIN",
                                    "MAX_PER_SECTOR", "WEIGHTS")}
SCALING = pk.scaling_up
OLD_W = {"growth": 25, "compound": 14, "smart": 9, "undiscovered": 3, "price": 8, "mgmt": 18, "sector": 9,
         "visibility": 7, "surprise": 7}
YEARS = (2021, 2022, 2023, 2024, 2025)
VARIANTS = {
    "yesterday (growth 25%, 3/sector)": dict(WEIGHTS=OLD_W, MAX_PER_SECTOR=3, _noscale=True),
    "new (growth 32%, 2/sector, new-age)": {},
    "new without new-age path": dict(_noscale=True),
    "new with 3 per sector": dict(MAX_PER_SECTOR=3),
    "new with growth weight 25%": dict(WEIGHTS=OLD_W),
    "new, growth weight 40%": dict(WEIGHTS={**OLD_W, "growth": 40, "smart": 6, "price": 5, "sector": 6,
                                            "compound": 11, "visibility": 5, "surprise": 5}),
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

    print(f"{'variant':36} " + "  ".join(f"{'Dec-' + str(y)[2:]:>22}" for y in YEARS) + "   total 2x")
    for name, over in VARIANTS.items():
        for k, v in {**BASE, **over}.items():
            if not k.startswith("_"):
                setattr(pk, k, v)
        pk.scaling_up = (lambda r: False) if over.get("_noscale") else SCALING
        bt = {b["start"][:4]: b for b in pk.backtest(snaps, price_of, sector_of, industry_of, years=YEARS)}
        cells, x2 = [], 0
        for y in map(str, YEARS):
            b = bt.get(y)
            if b:
                x2 += b["x2"]
                cells.append(f"{b['n']:>2}p {b['avg']:+6.1f}% vs {b['bench']:+6.1f} {b['x2']}x2")
            else:
                cells.append(f"{'—':>22}")
        print(f"{name:36} " + "  ".join(f"{c:>22}" for c in cells) + f"   {x2:>3}")


if __name__ == "__main__":
    main()
