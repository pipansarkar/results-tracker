"""Sector Tracker: follow each sector the way a growth investor does every
quarter. For each theme (Hospitals, Jewellery retail, Housing finance ...):
  - a handful of peers (the leaders by size + the fastest growers),
  - the 2-4 numbers that drive that sector (beds & ARPOB for hospitals, store
    expansion & same-store growth for retailers, AUM & asset quality for
    lenders), read from the latest concall by Gemini Flash-Lite,
  - sales growth and EBITDA margin guidance, "guidance delivered?",
    a one-line remark on the plan,
  - actual sales growth and margin from the results,
  - this quarter's winner(s), chosen by a clear rule.

Everything comes from company concalls and results, never from anyone's
slides. Stored in one doc, meta/tracker (one read for the app). Per-company
extracted numbers live at companies/{sym}.tracker, redone only after a newer
concall.
"""
from __future__ import annotations

import os
import re
from statistics import median
from typing import Dict, Iterable, List, Optional, Tuple

from summarize import QuotaExceeded, generate_json

VERSION = 3  # 2: concall notes read from summary.en (were empty); 3: growth said on the call
BATCH = 8
PEERS = 6           # shown first per theme: leaders by size + fastest growers
MAX_PER_THEME = 25  # tracked per theme (the rest of the sector, by size)
MAX_CALL_AGE = 200  # days: older concalls don't describe the current plan

_ORDER = ("orderBook", "Order book (₹ Cr / years of sales)")
_CAPACITY = ("capacity", "Capacity expansion")
_CAPEX = ("capex", "Capex status")
_STORES = ("storeAdd", "Store expansion")
_SSSG = ("sssg", "Same-store sales growth")
_AUM = ("aum", "AUM / loan growth")
_ASSET = ("asset", "Asset quality trend")
_ROE = ("roe", "ROE / ROA trend")
_CREDIT = ("creditCost", "Credit cost")
_CLIENTS = ("clients", "New clients / orders")
_EXPORTS = ("exports", "Exports share / growth")

# id, name, tag shown on the sector (None = from data), industry words
# (lower-case regex on the company's industry), lender, KPIs.
THEMES: List[Dict] = [
    dict(id="jewellery-retail", name="Jewellery Retailing", words=r"jewel.*retail|retail.*jewel",
         kpis=[_STORES, _SSSG, ("hedge", "Gold hedging %"), ("stud", "Studded share")]),
    dict(id="jewellery-mfg", name="Jewellery Manufacturing", words=r"jewel.*(manufactur|export|design)|gems",
         kpis=[_CAPACITY, _EXPORTS, _CLIENTS]),
    dict(id="value-fashion", name="Value Fashion Retailing",
         words=r"value retail|fashion retail|apparel retail|value fashion|department store|hypermarket",
         kpis=[_STORES, _SSSG, ("area", "Retail area growth")]),
    dict(id="watch-retail", name="Watch & Lifestyle Retailing", words=r"watch|luxury retail|lifestyle retail",
         kpis=[_STORES, _SSSG]),
    dict(id="electronics-retail", name="Electronics Retailing", words=r"electronics retail|consumer durables retail",
         kpis=[_STORES, ("stores", "Current store count"), _SSSG]),
    dict(id="fmcg-brands", name="FMCG – Own Brands",
         words=r"packaged food|fmcg|personal care|beverage|snack|food products|consumer food|home care",
         kpis=[("volume", "Volume growth"), ("reach", "Distribution reach"), _CAPEX]),
    dict(id="fmcg-contract", name="FMCG – Contract Manufacturing & Exports",
         words=r"contract manufactur|private label|coffee|food export|agri.*export|food ingredient|feed ingredient",
         kpis=[_CAPACITY, _CAPEX, _CLIENTS]),
    dict(id="dairy", name="Dairy", words=r"dairy|milk", kpis=[("milk", "Milk procurement"), ("vap", "Value-added share")]),
    dict(id="hospitals", name="Hospitals", words=r"hospital(?!ity)|healthcare deliver|healthcare service",
         kpis=[("beds", "Bed capacity expansion"), ("arpob", "ARPOB growth"), ("occupancy", "Occupancy")]),
    dict(id="diagnostics", name="Diagnostics", words=r"diagnostic|patholog",
         kpis=[("volume", "Test / patient volume"), ("centres", "Centre expansion"), ("pricing", "Price per test")]),
    dict(id="paint", name="Paints", words=r"paint|coating",
         kpis=[("volume", "Volume growth"), _CAPACITY, ("pricing", "Price changes")]),
    dict(id="pharma", name="Pharma", words=r"pharma(?!cy)|formulation|api manufactur|\bapi\b|drug",
         kpis=[("us", "US / export growth"), ("launches", "New launches"), ("fda", "USFDA status")]),
    dict(id="wires-cables", name="Wires & Cables", words=r"^(?!.*(steel|broadband|dth|\btv\b|telecom|optic|fib)).*(cable|wire)",
         kpis=[_CAPACITY, ("b2c", "Retail (B2C) share"), _EXPORTS]),
    dict(id="data-centre", name="AI & Data Centre Ancillary", words=r"data cent|cooling|hvac|server|ups\b|power backup",
         kpis=[_ORDER, _CAPACITY, ("dc", "Data-centre share")]),
    dict(id="casting-forging", name="Casting & Forging", words=r"\bcastings?\b|forging|foundr",
         kpis=[_ORDER, _CAPACITY, _EXPORTS]),
    dict(id="cnc", name="CNC & Machine Tools", words=r"machine tool|cnc", kpis=[_ORDER, _CAPACITY]),
    dict(id="precision", name="Precision Engineering", words=r"precision|engineered component|aerospace component",
         kpis=[_ORDER, _CAPACITY, _CLIENTS]),
    dict(id="auto-components", name="Automobile Components", words=r"auto component|auto ancillar|automotive component",
         kpis=[("content", "New products / content per vehicle"), ("ev", "EV share"), _CAPACITY]),
    dict(id="ev", name="EV", words=r"electric vehicle|\bev\b|electric two|e-mobility",
         kpis=[("units", "Units sold / target"), _CAPACITY, ("share", "Market share")]),
    dict(id="power-ancillary", name="Transformers & Power Ancillary",
         words=r"transformer|switchgear|power equipment|electrical equipment|transmission|smart meter",
         kpis=[_ORDER, _CAPACITY, ("btb", "Book-to-bill")]),
    dict(id="ems", name="EMS (Electronics Manufacturing)", words=r"electronics manufactur|\bems\b|pcb",
         kpis=[_ORDER, _CAPACITY, _CLIENTS]),
    dict(id="it-services", name="IT Services", words=r"it services|software services|it consult|digital engineering",
         kpis=[("deals", "Deal wins (TCV)"), ("cc", "Dollar / constant-currency growth"), ("attrition", "Attrition")]),
    dict(id="saas", name="SaaS / IT Products", words=r"saas|software product|cloud software|it product",
         kpis=[("arr", "ARR growth"), ("nrr", "Net revenue retention"), _CLIENTS]),
    dict(id="capital-markets", name="Capital Markets – Broking, AMC, Wealth",
         words=r"broking|asset manag|wealth|capital market|stock exchange|depositor|registrar|mutual fund",
         kpis=[_AUM, ("share", "Market share"), ("clients", "Active clients")], tag="Cyclical business"),
    dict(id="banks", name="Banks", words=r"private bank|public sector bank|^bank|commercial bank", lender=True,
         kpis=[("loans", "Loan growth"), ("nim", "NIM trend"), _ASSET, _ROE]),
    dict(id="nbfc", name="Universal NBFC", words=r"^nbfc$|non.banking|consumer finance|vehicle finance|gold loan",
         lender=True, kpis=[_AUM, _ASSET, _ROE, _CREDIT]),
    dict(id="msme-lenders", name="MSME Lenders", words=r"msme|sme lend|business loan|loan against property",
         lender=True, kpis=[_AUM, _ASSET, _ROE, _CREDIT]),
    dict(id="housing-finance", name="Housing Finance", words=r"housing finance|home loan|mortgage",
         lender=True, kpis=[_AUM, _ASSET, _ROE, _CREDIT]),
    dict(id="microfinance", name="Microfinance", words=r"microfinance|micro.finance", lender=True,
         kpis=[_AUM, _ASSET, _CREDIT]),
    dict(id="sfb", name="Small Finance Banks", words=r"small finance bank", lender=True,
         kpis=[("loans", "Loan growth"), _ASSET, _ROE]),
    dict(id="new-age", name="New Age Tech / Consumer Tech",
         words=r"internet|e.commerce|online|platform|quick commerce|fintech|marketplace|food delivery",
         kpis=[("gmv", "GMV / orders growth"), ("profit", "Path to profit"), ("users", "Users / customers")]),
]
MICROCAP = dict(id="microcap", name="Microcaps (very high risk)", words=None, tag="Ultra high risk",
                kpis=[_ORDER, _CAPACITY, _CAPEX])

DELIVERED = ["Overachieved", "Yes", "On track", "Margin missed", "Missed slightly", "Missed", "NA"]


# Automatic sectors kept beside your own (sectors your list doesn't cover).
AUTO_IDS = ("diagnostics", "fmcg-brands", "pharma", "fmcg-contract", "microcap")


def my_themes() -> List[Dict]:
    """Your sectors (tracker_themes.SECTORS) in theme form."""
    import tracker_themes as tt
    return [{**t, "mine": True} for t in tt.SECTORS]


def auto_themes() -> List[Dict]:
    return [{**t, "id": "auto-" + t["id"]} for t in THEMES + [MICROCAP] if t["id"] in AUTO_IDS]


def all_themes() -> List[Dict]:
    return my_themes() + auto_themes()


def theme_of(industry: str) -> Optional[Dict]:
    ind = (industry or "").lower()
    if not ind:
        return None
    for t in THEMES:
        if re.search(t["words"], ind):
            return t
    return None


def members(rows: Iterable[Dict]) -> Dict[str, List[Dict]]:
    """{theme id: [rows]}. Your sectors: your companies, in your order.
    Automatic sectors: the leaders by market cap plus the fastest growers,
    among companies with a recent concall (their plan must be on record).
    Microcaps: under ₹1,000 Cr growing 30%+, with a recent call."""
    rows = list(rows)
    by_sym = {r["s"]: r for r in rows}
    out: Dict[str, List[Dict]] = {}
    mine = set()
    for t in my_themes():
        out[t["id"]] = [by_sym.get(s) or {"s": s} for s in t["symbols"]]
        mine.update(t["symbols"])
    auto = _auto_members([r for r in rows if r["s"] not in mine])
    out.update({"auto-" + k: v for k, v in auto.items() if k in AUTO_IDS})
    return out


def _auto_members(rows: List[Dict]) -> Dict[str, List[Dict]]:
    by: Dict[str, List[Dict]] = {}
    micro = []
    for r in rows:
        if r.get("lc") is None or r["lc"] > MAX_CALL_AGE or not r.get("mc"):
            continue
        t = theme_of(r.get("ind") or "")
        if t:
            by.setdefault(t["id"], []).append(r)
        elif r["mc"] <= 1000 and (r.get("rgt") or r.get("rg") or 0) >= 30:
            micro.append(r)
    out = {}
    for tid, rs in by.items():
        by_size = sorted(rs, key=lambda r: -r["mc"])
        lead = by_size[: PEERS // 2]
        rest = [r for r in rs if r not in lead]
        fast = sorted(rest, key=lambda r: -(_growth(r) or -99))[: PEERS - len(lead)]
        others = [r for r in by_size if r not in lead and r not in fast]
        out[tid] = (lead + fast + others)[:MAX_PER_THEME]
    if micro:
        out[MICROCAP["id"]] = sorted(micro, key=lambda r: -(_growth(r) or -99))[:15]
    return out


def delivered_from_numbers(r: Dict) -> Optional[str]:
    """When the concall doesn't say: latest quarter's sales growth vs the
    growth guided, and margin vs the margin guided."""
    g, guided = _growth(r), r.get("gr")
    if g is None or guided is None:
        return None
    gap = g - guided
    out = "Overachieved" if gap >= 5 else "Yes" if gap >= -2 else "Missed slightly" if gap >= -8 else "Missed"
    if out in ("Overachieved", "Yes") and r.get("gm") is not None and r.get("ebm") is not None \
            and r["ebm"] < r["gm"] - 1.5:
        out = "Margin missed"
    return out


def remark_from_numbers(nums: Dict) -> Optional[str]:
    """A remark from the concall numbers we already have (no AI needed)."""
    for v in (nums.get("capacityNote"), *(nums.get("positives") or [])[:1]):
        if v:
            return str(v)[:200]
    if nums.get("capexCr"):
        return f"Capex ₹{nums['capexCr']:,.0f} Cr planned" + (f" ({nums['capexPeriod']})" if nums.get("capexPeriod") else "")
    return None


def _growth(r: Dict) -> Optional[float]:
    return r.get("rg") if r.get("rg") is not None else r.get("rgt")


PROMPT = """For each Indian listed company below you get notes from its latest
earnings call and the sector numbers to track. Use only the notes; write "NA"
when something isn't stated. Keep every value short (max 12 words), with the
number and the period, e.g. "24% (2,550 to 7,500 beds in 5 yrs)", "8-10%",
"30+ DPD slightly up".
- kpis: one value per requested key.
- revGuide: sales / revenue growth guidance (e.g. "30-40% FY27"); for lenders,
  AUM / loan growth guidance. "1.5x industry" stays a multiple, not a %.
- marginGuide: EBITDA margin guidance (lenders: ROA / ROE guidance).
- delivered: did the company deliver on what it guided before, per the notes:
  "Overachieved", "Yes", "On track", "Margin missed", "Missed slightly",
  "Missed", or "NA" if unclear.
- salesGrowth: the latest quarter's revenue growth vs a year ago, in %, as
  stated in the notes (a number only, e.g. 42; for lenders AUM growth); omit
  if not stated.
- remark: one line (max 25 words) on the key plan or issue: capacity, new
  plants, targets, one-offs, e.g. "3x beds in 5 years; 2 hospitals open in H2".

COMPANIES:
{companies}
"""

SCHEMA = {"type": "ARRAY", "items": {
    "type": "OBJECT",
    "properties": {
        "symbol": {"type": "STRING"},
        "kpis": {"type": "ARRAY", "items": {"type": "OBJECT", "properties": {
            "key": {"type": "STRING"}, "value": {"type": "STRING"}}, "required": ["key", "value"]}},
        "revGuide": {"type": "STRING"},
        "marginGuide": {"type": "STRING"},
        "delivered": {"type": "STRING", "enum": DELIVERED},
        "remark": {"type": "STRING"},
        "salesGrowth": {"type": "NUMBER"},
    },
    "required": ["symbol", "delivered"],
}}


def _clean(v) -> Optional[str]:
    v = (str(v) if v is not None else "").strip()
    return None if not v or v.upper() in ("NA", "N/A", "NULL", "NONE", "-") else v[:90]


def extract(asks: List[Dict], api_key: Optional[str] = None) -> Dict[str, Dict]:
    """asks: [{symbol, name, theme, kpis: [(key, label)], notes}] -> {symbol: tracker}."""
    key = api_key or os.environ.get("GEMINI_API_KEY")
    if not key:
        raise QuotaExceeded("GEMINI_API_KEY is not set")
    client = __import__("summarize").make_client(key)
    blocks = []
    for a in asks:
        wanted = "; ".join(f"{k} = {label}" for k, label in a["kpis"])
        blocks.append(f"- {a['symbol']} ({a['name']}, sector: {a['theme']})\n  track: {wanted}\n{a['notes']}")
    rows, _ = generate_json(client, PROMPT.format(companies="\n\n".join(blocks)), SCHEMA, lite=True)
    by = {a["symbol"]: a for a in asks}
    out = {}
    for r in rows:
        a = by.get(r.get("symbol"))
        if not a:
            continue
        keys = {k for k, _ in a["kpis"]}
        kp = {x["key"]: _clean(x.get("value")) for x in r.get("kpis") or [] if x.get("key") in keys}
        out[a["symbol"]] = {
            "k": {k: v for k, v in kp.items() if v},
            "rev": _clean(r.get("revGuide")), "mgn": _clean(r.get("marginGuide")),
            "del": r.get("delivered") if r.get("delivered") in DELIVERED else "NA",
            "rem": (_clean(r.get("remark")) or "")[:200] or None,
            "yg": _said_growth(r.get("salesGrowth")),
        }
    return out


def _said_growth(v) -> Optional[float]:
    try:
        v = float(v)
    except (TypeError, ValueError):
        return None
    return round(v, 1) if -90 < v < 1000 else None


def _med(rows: List[Dict], f) -> Optional[float]:
    vals = [v for v in (f(r) for r in rows) if v is not None]
    return median(vals) if vals else None


def _ttm_growth(r: Dict) -> Optional[float]:
    return r.get("rgt") if r.get("rgt") is not None else r.get("rg")


def _target(r: Dict) -> Optional[float]:
    """Yearly growth management targets: this year's guidance, else the
    multi-year revenue target's growth a year."""
    return r.get("gr") if r.get("gr") is not None else r.get("tg")


def _cap(v: float, lo: float, hi: float) -> float:
    return max(lo, min(hi, v))


_DEL_WIN = {"Overachieved": 2.0, "Yes": 1.5, "On track": 1.0, "NA": 0.5, "Margin missed": 0.0,
            "Missed slightly": -0.5, "Missed": -1.5}


MIN_WIN_GROWTH = 15.0  # % sales growth over 12 months to be a sector's winner


def win_score(row: Dict, peers: Dict[str, Optional[float]], lender: bool = False) -> float:
    """Who won the quarter, like a growth investor: 12-month sales growth
    and the yearly growth management targets first, then margin, capacity
    being added (capex) and order book, the latest quarter and whether
    guidance was delivered. peers: sector medians."""
    s = _DEL_WIN.get(row.get("del") or "NA", 0.5)
    g = _ttm_growth(row)
    if g is not None and peers.get("g") is not None:
        s += _cap((g - peers["g"]) / 10, -2, 3)
    q = row.get("rg")
    if q is not None and peers.get("q") is not None:
        s += _cap((q - peers["q"]) / 20, -1, 1.5)
    t = _target(row)
    if t is not None:
        s += _cap((t - 25) / 10, -1.5, 2)
    if (row.get("gup") or 0) > 0:
        s += 0.5
    if row.get("gd") == -1:
        s -= 2
    m = row.get("npm") if lender else row.get("ebm")
    pm = peers.get("m")
    if m is not None and pm is not None:
        s += _cap((m - pm) / 5, -1, 1.5)
    if not lender and row.get("ebm") is not None and row.get("gm") is not None and row["ebm"] < row["gm"] - 1.5:
        s -= 0.5
    if (row.get("cx") or 0) >= 20 or (row.get("ce") or 0) >= 20:
        s += 1  # capex / capacity for the next leg of growth
    ob = row.get("ob")
    if ob is not None:
        s += 1.5 if ob >= 2 else 1 if ob >= 1 else 0
    if row.get("tn") == 1:
        s += 0.5
    elif row.get("tn") == -1:
        s -= 1
    return round(s, 2)


def peer_stats(rows: List[Dict], lender: bool = False) -> Dict[str, Optional[float]]:
    return {"g": _med(rows, _ttm_growth), "q": _med(rows, lambda r: r.get("rg")),
            "m": _med(rows, lambda r: r.get("npm") if lender else r.get("ebm"))}


def winners(rows: List[Dict], lender: bool = False) -> Tuple[List[str], Dict[str, str]]:
    """Up to 2 winners per theme, each with the reasons; none if nobody stands out."""
    peers = peer_stats(rows, lender)
    if any(r.get("wp") is not None for r in rows):  # your-winner model passed its test
        scored = sorted(((8 * (r.get("wp") or 0), r) for r in rows), key=lambda x: -x[0])
        bar = 5.5
    else:
        scored = sorted(((win_score(r, peers, lender), r) for r in rows), key=lambda x: -x[0])
        bar = 0.0
    out, why = [], {}
    for sc, r in scored:
        g = _ttm_growth(r)
        if len(out) == 2 or sc < bar or r.get("gd") == -1 or g is None or g < MIN_WIN_GROWTH:
            continue  # guidance cut, no results yet or slow growth: can't be the winner
        if out and sc < scored[0][0] - 1.0:
            break
        out.append(r["s"])
        why[r["s"]] = reasons(r, peers, lender)
    return out, why


def reasons(r: Dict, peers: Dict[str, Optional[float]], lender: bool = False) -> str:
    bits = []
    g = _ttm_growth(r)
    if g is not None:
        vs = f" vs peers' {peers['g']:.0f}%" if peers.get("g") is not None else ""
        bits.append(f"12-month sales {'+' if g >= 0 else ''}{g:.0f}%{vs}")
    t = _target(r)
    if t is not None:
        bits.append(f"guides {t:.0f}% a year" + (" (raised)" if (r.get("gup") or 0) > 0 else ""))
    m = r.get("npm") if lender else r.get("ebm")
    if m is not None:
        bits.append(f"{'net' if lender else 'EBITDA'} margin {m:.0f}%"
                    + (f" vs peers' {peers['m']:.0f}%" if peers.get("m") is not None else ""))
    if r.get("ob") is not None and r["ob"] >= 1:
        bits.append(f"order book {r['ob']:.1f} years of sales")
    if (r.get("ce") or 0) >= 20:
        bits.append(f"adding {r['ce']:.0f}% capacity")
    elif (r.get("cx") or 0) >= 20:
        bits.append("big capex under way")
    d = {"Overachieved": "beat its guidance", "Yes": "delivered its guidance",
         "On track": "on track with guidance"}.get(r.get("del") or "")
    if d:
        bits.append(d)
    return ", ".join(bits)


def sector_tag(theme: Dict, rows: List[Dict]) -> Optional[str]:
    """'Strong headwind' / 'Competition rising' / theme's own tag from the data."""
    if theme.get("tag"):
        return theme["tag"]
    if any(r.get("thr") == 2 for r in rows):
        return "Big new competitor"
    labels = [r.get("secl") for r in rows if r.get("secl")]
    if labels and labels.count("Headwind") * 2 > len(labels):
        return "Strong headwind"
    if sum(1 for r in rows if r.get("cyl") or r.get("cyc")) * 2 > len(rows):
        return "Cyclical"  # most of the sector, not one company
    if labels and labels.count("Tailwind") * 2 > len(labels):
        return "Tailwind"
    return None


_ROW_KEYS = ("s", "mc", "rg", "rgt", "ebm", "npm", "gr", "gm", "cr", "gup", "gd", "tn", "mt", "lc", "pe", "gdel",
             "ob", "obg", "cx", "ce", "tg", "rgh")


def build(rows: List[Dict], companies: Dict[str, Dict], names: Dict[str, str], today: str,
          model=None, report: Optional[Dict] = None) -> Dict:
    """meta/tracker: every theme's table."""
    groups = members(rows)
    themes = []
    for t in all_themes():
        rs = groups.get(t["id"]) or []
        if not t.get("mine") and len(rs) < 2:
            continue
        table = []
        for i, r in enumerate(rs):
            doc = companies.get(r["s"]) or {}
            tr = doc.get("tracker") or {}
            row = {k: r[k] for k in _ROW_KEYS if r.get(k) is not None}
            import tracker_themes as tt
            row["n"] = names.get(r["s"]) or tt.NAMES.get(r["s"]) or r["s"]
            if r.get("sme"):
                row["sme"] = 1
            if t.get("mine") and not doc.get("quarters") and not tr:
                row["bse"] = 1  # no results on NSE (filed on BSE only): fill in by hand
            if i < PEERS or t.get("mine"):
                row["top"] = 1
            if tr.get("theme") == t["id"]:
                row.update({k: tr[k] for k in ("k", "rev", "mgn", "del", "rem", "period") if tr.get(k)})
                said_growth(row, tr.get("yg"))
            fill_gaps(row, r, doc)
            table.append(row)
        theme = {"id": t["id"], "name": t["name"], "tag": sector_tag(t, [r for r in rs if r.get("mc")]),
                 "lender": bool(t.get("lender")),
                 "kpis": [{"k": k, "l": label} for k, label in t["kpis"]], "rows": table}
        if t.get("mine"):
            import tracker_themes as tt
            theme.update(mine=1, yq=tt.YOUR_QUARTER, yw=list(t.get("winners") or []),
                         yn=t.get("note"), others=list(t.get("others") or []))
        if model is not None and t.get("mine"):
            import winner_model as wm
            data = [r for r in rs if r.get("mc")]
            for r, p in zip(data, wm.predict(model, data)):
                next(x for x in table if x["s"] == r["s"])["wp"] = round(p, 3)
        themes.append(pick_winners(theme))
    out = {"date": today, "v": VERSION, "themes": themes}
    if report:
        out["model"] = report
    return out


def said_growth(row: Dict, yg: Optional[float]) -> None:
    """New listings: no year-ago quarter on file, so use the growth
    management stated on the call (marked rgc)."""
    if yg is not None and row.get("rg") is None and row.get("rgt") is None:
        row["rg"], row["rgc"] = yg, 1


def fill_gaps(row: Dict, r: Dict, doc: Dict) -> None:
    """Before (or without) the AI read: delivered from the numbers, a remark
    from the concall numbers, the period of the latest call."""
    if row.get("del") in (None, "NA"):
        d = delivered_from_numbers(r)
        if d:
            row["del"], row["dc"] = d, 1  # dc: calculated from results vs guidance
    if not row.get("rem"):
        rem = remark_from_numbers(doc.get("callNumbers") or {})
        if rem:
            row["rem"] = rem
    if not row.get("period"):
        p = (doc.get("callNumbers") or {}).get("period")
        if p:
            row["period"] = p


def pick_winners(theme: Dict) -> Dict:
    for row in theme["rows"]:
        row.pop("win", None)
    win, why = winners(theme["rows"], bool(theme.get("lender")))
    for row in theme["rows"]:
        if row["s"] in why:
            row["win"] = why[row["s"]]
            row["top"] = 1  # winners always show
    theme["winners"] = win
    return theme


def merge(doc: Dict, sym: str, tid: str, data: Dict) -> bool:
    """Put freshly extracted numbers into meta/tracker without a full rebuild."""
    for theme in doc.get("themes") or []:
        if theme.get("id") != tid:
            continue
        for row in theme["rows"]:
            if row.get("s") == sym:
                for k in ("k", "rev", "mgn", "del", "dc"):
                    row.pop(k, None)
                for k in ("k", "rev", "mgn", "del", "rem", "period"):
                    if data.get(k):
                        row[k] = data[k]
                said_growth(row, data.get("yg"))
                fill_gaps(row, row, {})
                pick_winners(theme)
                return True
    return False


def queue(rows: List[Dict], companies: Dict[str, Dict], call_ids: Dict[str, str]) -> List[Tuple[str, str]]:
    """(symbol, theme id) whose tracker numbers are missing or from an older call."""
    out = []
    themes = {t["id"]: t for t in all_themes()}
    for tid, rs in members(rows).items():
        if tid not in themes:
            continue
        for r in rs:
            if not call_ids.get(r["s"]):
                continue  # no concall on record to read
            tr = (companies.get(r["s"]) or {}).get("tracker") or {}
            if tr.get("theme") != tid or tr.get("callId") != call_ids.get(r["s"]) or tr.get("v") != VERSION:
                out.append((r["s"], tid))
    return out


def theme_by_id(tid: str) -> Optional[Dict]:
    return next((t for t in all_themes() if t["id"] == tid), None)
