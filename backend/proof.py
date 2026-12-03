"""Builds the public "proof" page data: the Multibagger picker's live track
record, backtest, ML test and current picks (a few Firestore reads a day).
Output: site/proof.json next to site/index.html (copied from site_template)."""
from __future__ import annotations

import json
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from store import FirestoreStore  # noqa: E402


def main(out_dir: str = "site") -> None:
    st = FirestoreStore()
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    summary = st.get("picks/summary") or {}
    months = sorted((m["m"] for m in summary.get("months", []) if m.get("kind", "rules") != "ml"), reverse=True)
    current = st.get(f"picks/{months[0]}") if months else None
    names = {i.get("symbol"): i.get("name") for i in (st.get("meta/companies") or {}).get("items", [])}
    ml = st.get("meta/ml") or {}
    data = {
        "updated": datetime.now(timezone.utc).isoformat(timespec="minutes"),
        "track": summary.get("months", []),
        "weights": summary.get("weights"),
        "backtest": (st.get("meta/backtest") or {}).get("years", []),
        "ml": {k: ml.get(k) for k in ("enabled", "folds", "ml", "gs", "beatsGs", "positive", "top10Hit")},
        "market": {k: (st.get("meta/market") or {}).get(k) for k in ("mood", "label", "regime")},
        "current": {
            "date": (current or {}).get("date"),
            "items": [{"s": i["s"], "name": names.get(i["s"], i["s"]), "mb": i.get("mb"),
                       "sec": i.get("sec"), "p": i.get("p")} for i in (current or {}).get("items", [])],
        },
    }
    (out / "proof.json").write_text(json.dumps(data, separators=(",", ":")))
    shutil.copy(Path(__file__).parent / "site_template" / "index.html", out / "index.html")
    print(f"proof page: {len(data['track'])} months tracked, {len(data['backtest'])} backtest years")


if __name__ == "__main__":
    main(*sys.argv[1:])
