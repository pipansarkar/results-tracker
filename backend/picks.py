"""Multibagger Potential score, health status, and a live, self-correcting
track record of picks.

mb (0-100) blends seven parts for stocks that pass the safety gates:
  growth · compounding engine · smart money · under-discovered · price
  strength · management · sector potential
Starting weights are below; every week tune() re-weights them toward the
parts that actually predicted winners (8-year backtest), in small, bounded
steps, so the picker learns from its mistakes without lurching.
Gates: no serious event flags, at most one red flag, no cyclical-peak flag,
not in a Headwind sector, Growth Score >= 55, market cap <= ₹20,000 Cr,
traded value >= ₹0.3 Cr a day. A rules-based shortlist, not advice.

Each month's top 20 is saved with prices and each pick's score breakdown;
picks/summary tracks every list against the median stock and, once a list
is 6 months old, records lessons: what the winners and losers looked like.
"""
from __future__ import annotations

from datetime import date
from statistics import median
from typing import Dict, List, Optional

from growth import _avg, _band

PARTS = ("growth", "compound", "smart", "undiscovered", "price", "mgmt", "sector", "visibility", "surprise")
# Concall / analyst / investor-meet signals (management 14 + visibility 6) are
# 20% of the score: forward-looking but self-reported, and not yet testable on
# history. The weight can rise once a year of calls lets the weekly check test it.
WEIGHTS = {"growth": 28, "compound": 13, "smart": 10, "undiscovered": 3, "price": 9, "mgmt": 14, "sector": 11,
           "visibility": 6, "surprise": 6}
MIN_W, MAX_W = 3, 45
N_PICKS = 20
ML_SHARE = 0.5  # once the ML model passes its test, half of the score
# Bump when the picking rules change: the current month's list is then remade.
RULES = "2026-12-03 v11 2 per sector, concalls 20%"
LESSON_DAYS = 180
PART_LABELS = {"growth": "growth", "compound": "compounding", "smart": "smart-money buying",
               "undiscovered": "under-discovered", "price": "price strength", "mgmt": "management",
               "sector": "sector potential", "visibility": "order book / expansion visibility",
               "surprise": "results surprise"}


def management_part(r: Dict) -> Optional[int]:
    """What management says and whether it delivers: confidence, how much
    growth it guides, guidance raised/cut, tone and its trend, demand and
    margin outlook, track record on past guidance and promises."""
    g = r.get
    guided = max((x for x in (g("gny"), g("gmy"), g("gr"), g("gp"), g("tg")) if x is not None), default=None)
    return _avg([
        _band(g("conf"), 40, 85),
        _band(guided, 10, 30),
        {1: 100, 0: 55, -1: 0}.get(g("gd")),
        {1: 100, 0: 55, -1: 10}.get(g("tn")),
        _band(g("toneTrend"), -1, 1),
        {1: 100, 0: 55, -1: 0}.get(g("dem")),
        {1: 100, 0: 55, -1: 10}.get(g("mgo")),
        _band(g("cr"), 30, 90),          # met past guidance?
        _band(g("promise"), 30, 90),     # kept past promises?
        _band(g("qad"), 30, 80),         # answered analysts directly?
        talk_vs_delivery(r),             # confident words backed by results?
    ])


def talk_vs_delivery(r: Dict) -> Optional[float]:
    """100 when confidence is matched by a record of meeting guidance; falls
    as confidence runs ahead of delivery (optimistic talk, weak results)."""
    conf, cr = r.get("conf"), r.get("cr")
    if conf is None or cr is None:
        return None
    return max(0.0, 100 - max(0.0, conf - cr) * 2)


def management_negative(r: Dict) -> bool:
    """Management itself is signalling trouble: cautious and cutting guidance,
    very low confidence, or weak demand with shrinking margins."""
    g = r.get
    return ((g("tn") == -1 and g("gd") == -1) or (g("conf") is not None and g("conf") < 35)
            or (g("dem") == -1 and g("mgo") == -1))


def parts(r: Dict) -> Dict[str, Optional[int]]:
    g = r.get
    gx = g("gx") or []
    smart_bits = [_band(g("pb12"), 0, 0.5), _band(g("inst6"), 0, 1), _band(g("star12"), 0, 0.5)]
    if g("nstar"):
        smart_bits.append(100)
    if g("ib12") is not None:
        smart_bits.append(_band(g("ib12"), -2, 3))
    return {
        "growth": g("gs"),
        "compound": _avg([_band(g("iroce"), 10, 35), _band(g("gyrs"), 1, 6), _band(g("cc"), 0.5, 1.0),
                          _band(g("r5"), 5, 25)]),
        "smart": _avg(smart_bits),
        "undiscovered": _avg([_band(g("inst"), 30, 3), _band(g("calls12"), 6, 0), _band(g("mc"), 20000, 500)]),
        "price": gx[6] if len(gx) > 6 else None,
        "mgmt": management_part(r),
        "sector": g("secs"),
        # Forward visibility from the latest concall (order book, expansion, targets).
        "visibility": _avg([_band(g("ob"), 0.5, 3), _band(g("obg"), 0, 30), _band(g("ce"), 0, 50),
                            _band(g("tg"), 10, 30)]),
        # Results surprise and earnings acceleration (post-results drift).
        "surprise": _avg([_band(g("sue"), 0, 2), _band(g("eacc"), 0, 2), _band(g("rx"), -3, 8)]),
    }


CYCLICAL_SECTORS = ("Metals & Mining", "Oil Gas & Consumable Fuels", "Construction Materials", "Realty")
CYCLICAL_WORDS = (
    # metals, mining, energy
    "steel", "iron", "metal", "alumin", "copper", "zinc", "mining", "coal", "crude", "refin", "petrochem",
    "oil and gas", "oil & gas", "lng", "graphite electrode", "offshore", "oilfield", "drilling",
    # cement, building commodities, real estate
    "cement", "real estate", "realty",
    # agri commodities
    "sugar", "ethanol", "distiller", "edible oil", "vanaspati", "solvent extraction", "oilseed", "rice",
    "grain", "cashew", "tea plantation", "agro commodit", "poultry", "seafood", "shrimp",
    "agricultural product", "basmati",
    # textiles (yarn / fabric / fibre makers; apparel brands are not matched)
    "textile", "yarn", "spinning", "weaving", "fabric", "denim", "cotton", "viscose", "polyester", "fibre", "fiber",
    # commodity chemicals, fertilisers, paper
    "fertili", "paper", "pulp", "caustic", "chlor", "soda ash", "pvc", "methanol", "commodity",
    # other capacity-cycle businesses
    "ferro", "shipping",
)


def is_cyclical(sector: str, industry: str) -> bool:
    """Commodity- or cycle-driven business (prices it doesn't control): their
    profits swing with the cycle, so a strong year says little about the next."""
    import re
    ind = (industry or "").lower()
    # Words must start at a word boundary ("iron" must not match "environmental").
    return (sector or "") in CYCLICAL_SECTORS or any(re.search(r"\b" + re.escape(w), ind) for w in CYCLICAL_WORDS)


# A multibagger has to be growing strongly *now*; nothing else (cheapness,
# price trend, the ML model) may stand in for that.
MIN_SALES_TTM, MIN_PROFIT_TTM = 15.0, 15.0     # % growth over the last 12 months
MIN_SALES_QTR, MIN_PROFIT_QTR = 10.0, 0.0      # latest quarter vs a year ago
MAX_MARGIN_DROP = 3.0                          # EBITDA margin points over a year
HOLDING_WORDS = ("investment company", "investment holding", "holding company", "holdco")


def growing_now(r: Dict) -> bool:
    g = r.get
    return (g("rgt") is not None and g("rgt") >= MIN_SALES_TTM
            and g("pgt") is not None and g("pgt") >= MIN_PROFIT_TTM
            and g("rg") is not None and g("rg") >= MIN_SALES_QTR
            and g("pg") is not None and g("pg") >= MIN_PROFIT_QTR
            and (g("mt") is None or g("mt") > -MAX_MARGIN_DROP))


def is_holding(industry: str) -> bool:
    ind = (industry or "").lower()
    return any(w in ind for w in HOLDING_WORDS)


def eligible(r: Dict) -> bool:
    g = r.get
    return (g("gs") is not None and g("gs") >= 55 and (g("evf") or 0) == 0 and (g("rf") or 0) <= 1
            and growing_now(r) and not is_holding(g("ind") or "") and not management_negative(r)
            and not g("cyc") and not g("cyl") and g("secl") != "Headwind"
            and g("mc") is not None and g("mc") <= 20000 and (g("liq") is None or g("liq") >= 0.3))


def regime_weights(weights: Dict[str, float], regime: Optional[str]) -> Dict[str, float]:
    """In a falling market momentum tends to crash: lean on quality instead."""
    if regime != "down":
        return weights
    w = dict(weights)
    w["price"] = w.get("price", 0) * 0.5
    w["compound"] = w.get("compound", 0) * 1.5
    return w


def score(r: Dict, weights: Optional[Dict[str, float]] = None) -> Dict:
    """{'mb': 0-100, 'mbx': [parts in PARTS order]} for eligible stocks, else {}."""
    if not eligible(r):
        return {}
    w = weights or WEIGHTS
    p = parts(r)
    have = [(v, w.get(k, 0)) for k, v in p.items() if v is not None and w.get(k, 0) > 0]
    if not have:
        return {}
    return {"mb": round(sum(v * x for v, x in have) / sum(x for _, x in have)), "mbx": [p[k] for k in PARTS]}


def health(r: Dict) -> Dict:
    """Status of a stock you follow: strong / improving / steady / weakening /
    redflag / broken, with short reasons. Information, not a sell signal."""
    g = r.get
    why: List[str] = []
    gs, d = g("gs"), g("gsd")
    if (g("evf") or 0) > 0:
        status = "redflag"
        why.append("Serious event in 2 years (e.g. auditor exit, default)")
    elif (g("pgt") is not None and g("pgt") < -25 and (g("rgt") or 0) < 0) and ((g("rf") or 0) >= 1 or (gs or 100) < 40):
        status = "broken"
        why.append("Sales and profit falling, with warning signs")
    elif (g("rf") or 0) >= 2:
        status = "redflag"
    elif d is not None and d <= -10 or (gs is not None and gs < 40):
        status = "weakening"
    elif d is not None and d >= 8:
        status = "improving"
    elif gs is not None and gs >= 70:
        status = "strong"
    else:
        status = "steady"
    if d is not None and abs(d) >= 5:
        why.append(f"Growth Score {'up' if d > 0 else 'down'} {abs(d):.0f} in a month (now {gs:.0f})")
    if g("rfl"):
        why.append("Red flags: " + g("rfl").replace(",", ", ").replace("_", " "))
    if management_negative(r):
        why.append("Management sounded negative in the latest call")
    elif g("conf") is not None and g("cr") is not None and g("conf") - g("cr") >= 30:
        why.append("Confident talk, but often misses its guidance")
    elif g("qad") is not None and g("qad") < 35:
        why.append("Evasive answers to analysts")
    elif (g("conf") or 0) >= 75 and (g("gd") or 0) >= 0:
        why.append("Management confident in the latest call")
    if g("cyc"):
        why.append("Margins far above normal: possible cycle peak")
    if g("secl") == "Headwind":
        why.append("Sector in a headwind")
    elif g("secl") == "Tailwind":
        why.append("Sector in a tailwind")
    return {"hs": status, "hsw": why[:3]}


MAX_PER_SECTOR = 2
MAX_PER_INDUSTRY = 2


def choose(rows: List[Dict], key: str = "mb", n: int = N_PICKS,
           max_sector: int = MAX_PER_SECTOR, max_industry: int = MAX_PER_INDUSTRY) -> List[Dict]:
    """Best first, but diversified: at most `max_sector` per sector and
    `max_industry` per industry, so one theme can't dominate the list."""
    ranked = sorted((r for r in rows if r.get(key) is not None), key=lambda r: -r[key])
    keep = ("p", "gs", "mc", "pe", "mbx", "secl", "rfl", "pgt", "rgt", "sec", "ind")
    per_sec: Dict[str, int] = {}
    per_ind: Dict[str, int] = {}
    out = []
    for r in ranked:
        sec, ind = (r.get("sec") or "").strip(), (r.get("ind") or "").strip().lower()
        if sec and per_sec.get(sec, 0) >= max_sector:
            continue
        if ind and per_ind.get(ind, 0) >= max_industry:
            continue
        if sec:
            per_sec[sec] = per_sec.get(sec, 0) + 1
        if ind:
            per_ind[ind] = per_ind.get(ind, 0) + 1
        out.append({"s": r["s"], key: r[key], **{k: r[k] for k in keep if r.get(k) is not None}})
        if len(out) == n:
            break
    return out


def lessons(items: List[Dict], rets: Dict[str, float], now: Dict[str, Dict]) -> Dict:
    """What the best and worst picks of a matured list had in common."""
    done = sorted((it for it in items if it["s"] in rets), key=lambda it: rets[it["s"]])
    if len(done) < 6:
        return {}

    def why(it: Dict, good: bool) -> List[str]:
        out = []
        px = it.get("mbx") or []
        for name, v in zip(PARTS, px):
            if v is not None and ((good and v >= 75) or (not good and v < 40)):
                out.append(f"{'strong' if good else 'weak'} {PART_LABELS[name]} at pick")
        cur = now.get(it["s"], {})
        if not good:
            if cur.get("secl") == "Headwind" and it.get("secl") != "Headwind":
                out.append("sector turned to headwind")
            if cur.get("rfl") and cur.get("rfl") != it.get("rfl"):
                out.append("new red flag: " + cur["rfl"].replace(",", ", "))
            if cur.get("gs") is not None and it.get("gs") is not None and cur["gs"] <= it["gs"] - 15:
                out.append(f"growth faded (score {it['gs']:.0f} → {cur['gs']:.0f})")
            if it.get("pe") and it["pe"] < 10:
                out.append("looked cheap (P/E under 10)")
        return out[:3]

    return {"winners": [{"s": it["s"], "ret": round(rets[it["s"]] * 100, 1), "why": why(it, True)} for it in done[-3:][::-1]],
            "losers": [{"s": it["s"], "ret": round(rets[it["s"]] * 100, 1), "why": why(it, False)} for it in done[:3]]}


def track(picks_docs: Dict[str, Dict], price_on, bench_since, today: date,
          now: Optional[Dict[str, Dict]] = None) -> Dict:
    """Performance of every saved month. price_on(sym, iso_date) -> adjusted
    close on/before that date (one split-adjusted basis); bench_since(iso_date)
    -> median return of all tracked stocks since that date. now: today's rows."""
    months = []
    for m, doc in sorted(picks_docs.items()):
        if not doc.get("items") or not doc.get("date"):
            continue
        rets = {}
        for it in doc["items"]:
            p0, p1 = price_on(it["s"], doc["date"]), price_on(it["s"], today.isoformat())
            if p0 and p1:
                rets[it["s"]] = p1 / p0 - 1
        if not rets:
            continue
        bench = bench_since(doc["date"])
        vals = list(rets.values())
        best = max(rets.items(), key=lambda x: x[1])
        row = {"m": m, "date": doc["date"], "n": len(rets),
               "avg": round(sum(vals) / len(vals) * 100, 1), "median": round(median(vals) * 100, 1),
               "bench": None if bench is None else round(bench * 100, 1),
               "beat": sum(1 for x in vals if bench is not None and x > bench),
               "doubled": sum(1 for x in vals if x >= 1), "best": {"s": best[0], "ret": round(best[1] * 100, 1)},
               "kind": doc.get("kind", "rules")}
        if (today - date.fromisoformat(doc["date"])).days >= LESSON_DAYS:
            les = lessons(doc["items"], rets, now or {})
            if les:
                row["lessons"] = les
        months.append(row)
    return {"updated": today.isoformat(), "months": months}


def tune(prior: Dict[str, float], ics: Dict[str, float], step: float = 0.3) -> Dict[str, float]:
    """Move weights a step toward evidence: parts whose scores predicted
    12-month winners (mean rank correlation) gain weight; useless or harmful
    ones shrink. Bounded per part, renormalised to 100."""
    target = {k: max(ics.get(k, 0.0), 0.0) for k in PARTS}
    tot = sum(target.values())
    if tot <= 0:
        return dict(prior)
    out = {}
    for k in PARTS:
        # Parts with no testable history (management, visibility) keep their
        # starting weight rather than drifting with the others.
        if k not in ics:
            out[k] = max(prior.get(k, 0), WEIGHTS.get(k, 0))
            continue
        want = target[k] / tot * 100
        out[k] = min(MAX_W, max(MIN_W, (1 - step) * prior.get(k, 0) + step * want))
    s = sum(out.values())
    return {k: round(v / s * 100, 1) for k, v in out.items()}


def backtest(snaps: Dict[str, Dict], price_of, sector_of: Dict[str, str], industry_of: Dict[str, str],
             years=(2019, 2020, 2021, 2022, 2023, 2024)) -> List[Dict]:
    """What if the picker had run each December, using only what was known
    then? snaps: ml.build snapshots {month-end: {sym: features}};
    price_of(sym, iso) -> split-adjusted close on/before that date ('now' = latest).
    Parts that can't be rebuilt for the past (management, concall visibility,
    announcement flags) are left out; everything else uses the live rules."""
    import growth
    import sectors as sx
    from ml import growth_score
    out = []
    for year in years:
        ts = [t for t in snaps if t.startswith(f"{year}-12")]
        if not ts:
            continue
        t = max(ts)
        feats = snaps[t]
        m6s = [f["m6"] for f in feats.values() if f.get("m6") is not None]
        med6 = median(m6s) if len(m6s) > 50 else None
        rows = []
        for s, f in feats.items():
            r = {"s": s, "gs": growth_score(f), "mc": f.get("mc"), "rgt": f.get("rgt"), "pgt": f.get("pgt"),
                 "rg": f.get("rg"), "pg": f.get("pg"),
                 "m6": f.get("m6"), "m12": f.get("m12"), "hi52": f.get("hi52"), "mt": f.get("mt"),
                 "sec": sector_of.get(s, ""), "ind": industry_of.get(s, "")}
            r.update({k: f.get(k) for k in ("iroce", "gyrs", "cc", "pb12", "inst6", "star12", "ib12", "inst",
                                             "sue", "eacc", "lb", "cyc")})
            rs6 = f["m6"] - med6 if med6 is not None and f.get("m6") is not None else None
            r["gx"] = growth.pillars({"hi52": f.get("hi52"), "rs6": rs6})
            flags = [f.get("cc") is not None and f["cc"] < 0.5, (f.get("rdd") or 0) > 30, (f.get("idd") or 0) > 45,
                     (f.get("dil3") or 0) > 25, (f.get("pld") or 0) > 5]
            r["rf"] = sum(flags)
            if is_cyclical(r["sec"], r["ind"]):
                r["cyl"] = 1
            rows.append(r)
        by_sec = {x["name"]: x for x in sx.compute(rows, sector_of)}
        for r in rows:
            x = by_sec.get(r["sec"])
            if x:
                r["secs"], r["secl"] = x["score"], x["label"]
            r.update(score(r))
        chosen = choose(rows)
        rets = {}
        for it in chosen:
            p0, p1 = price_of(it["s"], t), price_of(it["s"], "now")
            if p0 and p1:
                rets[it["s"]] = p1 / p0 - 1
        allr = [price_of(s, "now") / price_of(s, t) - 1 for s in feats
                if price_of(s, t) and price_of(s, "now")]
        if not rets or not allr:
            continue
        vals = sorted(rets.values())
        top = sorted(rets.items(), key=lambda kv: -kv[1])
        out.append({
            "start": t, "n": len(rets),
            "avg": round(sum(vals) / len(vals) * 100, 1), "median": round(median(vals) * 100, 1),
            "bench": round(median(allr) * 100, 1),
            "x2": sum(v >= 1 for v in vals), "x3": sum(v >= 2 for v in vals), "x5": sum(v >= 4 for v in vals),
            "baseX2": round(sum(v >= 1 for v in allr) / len(allr) * 100, 1),
            "losers": sum(v <= -0.3 for v in vals),
            "best": [{"s": s, "ret": round(v * 100, 1)} for s, v in top[:3]],
            "worst": [{"s": s, "ret": round(v * 100, 1)} for s, v in top[-2:]],
            "picks": [it["s"] for it in chosen],
        })
    return out


def entry_zone(r: Dict, sector_pe: Optional[float] = None) -> Optional[str]:
    """Is the price reasonable now?  'below' (below its 200-day trend: wait),
    'stretched' (far above trend or rich vs sector), 'good' (near trend and
    not expensive), else 'fair'."""
    g = r.get
    ext, pe = g("ext200"), g("pe")
    if ext is None:
        return None
    if g("a200") == 0 or ext < 0:
        return "below"
    rich = pe is not None and sector_pe and pe > sector_pe * 1.6
    if ext > 45 or (ext > 25 and rich):
        return "stretched"
    if ext <= 15 and not rich and (g("hi52") is None or g("hi52") <= -5 or ext <= 8):
        return "good"
    return "fair"


def conviction(r: Dict) -> Optional[Dict]:
    """High / Medium / Speculative, with a suggested position size (% of a
    portfolio): how many score parts agree, liquidity, volatility, size."""
    g = r.get
    if g("mb") is None:
        return None
    strong_parts = sum(1 for v in (g("mbx") or []) if v is not None and v >= 60)
    speculative = (g("liq") is not None and g("liq") < 1) or (g("vol") or 0) > 60 or (g("mc") or 0) < 800
    if speculative:
        return {"cv": "speculative", "size": "1-2%"}
    if g("mb") >= 72 and strong_parts >= 5 and (g("vol") or 0) <= 45:
        return {"cv": "high", "size": "5-7%"}
    return {"cv": "medium", "size": "3-5%"}
