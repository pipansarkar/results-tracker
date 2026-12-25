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

import math

from datetime import date
from statistics import median
from typing import Dict, List, Optional

from growth import _avg, _band

PARTS = ("growth", "compound", "smart", "undiscovered", "price", "mgmt", "sector", "visibility", "surprise",
         "value", "margin")
# Where the company is going matters more than where it has been: a recent
# concall / analyst / investor meet is required (see forward_ok) and its
# signals (management 18 + visibility 7) are a quarter of the score.
# Results surprise, compounding, under-discovered and smart money are not
# scored (your choice, 2026-12-09): growth and management's outlook lead.
# Value (PE / PEG) and price trend aren't scored either (your call,
# 2026-12-10: fast growers carry high PEs); PEG is still shown.
REMOVED = ("compound", "smart", "undiscovered", "surprise", "value", "price")
# Your call (2026-12-10): future growth, PEG / PE, EBITDA margin, capex and
# order book matter most. "growth" now blends past growth with the forward
# growth estimate (forward()); "value" is PEG on that estimate plus PE;
# "visibility" is order book, capex / new capacity and targets.
WEIGHTS = {"growth": 35, "compound": 0, "smart": 0, "undiscovered": 0, "price": 0, "mgmt": 17, "sector": 8,
           "visibility": 25, "surprise": 0, "value": 0, "margin": 15}
MIN_W, MAX_W = 3, 60
# Never tuned below these.
FLOORS = {"growth": 30.0, "visibility": 20.0, "margin": 12.0, "mgmt": 12.0}
N_PICKS = 25
# Bump when the picking rules change: the current month's list is then remade.
RULES = "2026-12-25 v45 rules picker: must double sales and profit in ~3 years (25%+ a year each)"
LESSON_DAYS = 180
PART_LABELS = {"growth": "growth", "compound": "compounding", "smart": "smart-money buying",
               "undiscovered": "under-discovered", "price": "price strength", "mgmt": "management",
               "sector": "sector potential", "visibility": "order book / expansion visibility",
               "surprise": "results surprise", "value": "PEG / PE", "margin": "EBITDA margin"}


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
        news_part(r),                    # what management says in the news
        _band(g("gup"), 0, 3),           # raised guidance call after call?
        _band(g("gdel"), -10, 5),        # delivering what it guided this quarter?
    ])


def news_part(r: Dict) -> Optional[int]:
    """Management's statements in recent news headlines: a lighter signal than a
    concall (short, sometimes spun), so it moves the score less."""
    if r.get("nt") is None or (r.get("nd") or 0) > 45:
        return None
    base = {1: 80, 0: 55, -1: 15}[r["nt"]]
    if r.get("ngg") is not None:
        base = round((base + _band(r["ngg"], 10, 30)) / 2)
    return base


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


def forward(r: Dict) -> Dict:
    """Next-year sales growth estimate and PEG on it.
    Management's yearly guidance (or multi-year target) weighs 60%, the last
    12 months' growth 40% (fading: capped at 60%); a 2+ year order book or
    big new capacity adds a little. {'fg': %, 'peg': PE / fg}."""
    g = r.get
    past = g("rgt") if g("rgt") is not None else g("rg")
    guided = g("gr") if g("gr") is not None else g("tg")
    if past is None and guided is None:
        return {}
    past_c = None if past is None else max(-20.0, min(past, 60.0))
    if guided is not None and past_c is not None:
        fg = 0.6 * guided + 0.4 * past_c
    elif guided is not None:
        fg = guided
    else:
        fg = 0.75 * past_c  # no guidance: assume growth fades
    if g("gd") == -1:
        fg -= 5              # guidance cut
    if (g("ob") or 0) >= 2:
        fg += 3              # 2+ years of sales already in the order book
    if max(g("ce") or 0, g("cx") or 0) >= 30:
        fg += 2              # big new capacity coming
    fg = round(max(-20.0, min(fg, 60.0)), 1)
    out = {"fg": fg}
    pe = g("pe")
    if pe is not None and pe > 0 and fg >= 5:
        out["peg"] = round(pe / fg, 2)
    return out


# Your aim (2026-12-25): companies that can double sales AND profit in 2-3
# years, i.e. ~25%+ a year for both (1.25^3 = 1.95x).
DOUBLE_BAR = 25.0
MIN_GUIDED_FOR_DOUBLE = 20.0  # stated guidance below this: management doesn't see it


def doubling(r: Dict) -> Dict:
    """Expected growth a year over the next 2-3 years and years to double.
    Sales: forward() (guidance 60%, recent growth 40%, order book / capacity).
    Profit: half the sales path, half recent profit growth (capped at 60%, as a
    jump off a low base doesn't repeat), +2 if margins are rising, -3 if
    falling. {'dsc', 'dpc': % a year, 'd2s', 'd2p': years to 2x (left out if slow)}."""
    g = r.get
    sc = forward(r).get("fg")
    past_p = g("pgt") if g("pgt") is not None else g("pg")
    if sc is None or past_p is None:
        return {}
    mt = g("mt") or 0
    pc = 0.5 * sc + 0.5 * max(-20.0, min(past_p, 60.0)) + (2 if mt >= 1 else -3 if mt <= -1 else 0)

    def years(c):
        return round(math.log(2) / math.log(1 + c / 100), 1) if c > 12 else None

    out = {"dsc": round(sc, 1), "dpc": round(pc, 1), "d2s": years(sc), "d2p": years(pc)}
    return {k: v for k, v in out.items() if v is not None}


def doubles(r: Dict) -> bool:
    """On course to double sales and profit in ~3 years. Loss-making companies
    that are scaling up are judged on sales (profit % means nothing yet)."""
    g = r.get
    gr = g("gr")
    if gr is not None and gr < MIN_GUIDED_FOR_DOUBLE:
        return False
    d = doubling(r)
    if scaling_up(r) and ((g("npm") or 0) <= 0 or (g("pgt") is None and g("pg") is None)):
        sc = d.get("dsc") if d else forward(r).get("fg")
        return sc is not None and sc >= DOUBLE_BAR
    return bool(d) and d["dsc"] >= DOUBLE_BAR and d["dpc"] >= DOUBLE_BAR


def parts(r: Dict) -> Dict[str, Optional[int]]:
    g = r.get
    fwd = forward(r)
    fg, peg, pe = fwd.get("fg"), fwd.get("peg"), g("pe")
    dbl = doubling(r)
    path = min(dbl["dsc"], dbl["dpc"]) if dbl else fg
    gx = g("gx") or []
    smart_bits = [_band(g("pb12"), 0, 0.5), _band(g("inst6"), 0, 1), _band(g("star12"), 0, 0.5)]
    if g("nstar"):
        smart_bits.append(100)
    if g("ib12") is not None:
        smart_bits.append(_band(g("ib12"), -2, 3))
    return {
        # Profit jumping >100% on modest sales growth is mostly a recovery or
        # one-off, not growth that repeats: cap its credit.
        # Past growth (Growth Score) and the forward growth estimate, equally.
        # Past growth (Growth Score) and how fast sales AND profit can double (the slower of the two).
        "growth": _avg([(min(g("gs"), 70) if g("gs") is not None and (g("pg") or 0) > 100 and (g("rg") or 0) < 40
                         else g("gs")), _band(path, 15, 45), _band(path, 15, 45)]),
        "compound": _avg([_band(g("iroce"), 10, 35), _band(g("gyrs"), 1, 6), _band(g("cc"), 0.5, 1.0),
                          _band(g("r5"), 5, 25)]),
        "smart": _avg(smart_bits),
        "undiscovered": _avg([_band(g("inst"), 30, 3), _band(g("calls12"), 6, 0), _band(g("mc"), 20000, 500)]),
        "price": gx[6] if len(gx) > 6 else None,
        "mgmt": management_part(r),
        "sector": g("secs"),
        # Forward visibility from the latest concall (order book, expansion, targets).
        "visibility": _avg([_band(g("ob"), 0.5, 3), _band(g("obg"), 0, 30), _band(g("ce"), 0, 50),
                            _band(g("cx"), 0, 50), _band(g("tg"), 10, 30)]),
        # Results surprise and earnings acceleration (post-results drift).
        "surprise": _avg([_band(g("sue"), 0, 2), _band(g("eacc"), 0, 2), _band(g("rx"), -3, 8)]),
        # PEG counts double; PE alone guards against paying any price.
        # Loss-making (no PE) or very slow growth (no PEG): low.
        "value": (_avg([_band(peg, 2.5, 0.7), _band(peg, 2.5, 0.7), _band(pe, 90, 20)]) if peg is not None
                  else _avg([_band(pe, 90, 20), 20]) if pe is not None and pe > 0
                  else 10 if (pe is not None or (g("eps") is not None and g("eps") <= 0)) else None),
        # EBITDA margin level and direction (lenders: net margin).
        "margin": (_avg([_band(g("npm"), 5, 25), _band(g("mt"), -3, 3)]) if g("bank")
                   else _avg([_band(g("ebm"), 6, 28), _band(g("mt"), -3, 3)])),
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
    # wood panels and soft commodities
    "plywood", "laminate", "timber", "mdf", "particle board", "veneer", "cocoa", "zinc",
)


SEASONAL_WORDS = ("ice cream", "frozen dessert", "air cooler", "coolers", "air condition", "seeds", "educational publishing",
                  "school book", "textbook", "fireworks", "umbrella", "raincoat", "woollen", "winter wear")


def is_seasonal(r: Dict) -> bool:
    """Sales bunched in one season (ice cream, coolers, seeds, school books...):
    a good quarter says little, and one bad summer can sink a year."""
    import re
    ind = (r.get("ind") or "").lower()
    return bool(r.get("sea")) or any(re.search(r"\b" + re.escape(w), ind) for w in SEASONAL_WORDS)


def is_cyclical(sector: str, industry: str) -> bool:
    """Commodity- or cycle-driven business (prices it doesn't control): their
    profits swing with the cycle, so a strong year says little about the next.
    The whole chemicals sector is treated as cyclical (2022-24 showed even
    specialty chemicals swing), except paint and coatings brands."""
    import re
    ind = (industry or "").lower()
    if (sector or "") == "Chemicals" and not re.search(r"\b(paint|coating)", ind):
        return True
    # Words must start at a word boundary ("iron" must not match "environmental").
    return (sector or "") in CYCLICAL_SECTORS or any(re.search(r"\b" + re.escape(w), ind) for w in CYCLICAL_WORDS)


# A multibagger has to be growing strongly *now*; nothing else (cheapness,
# price trend, the ML model) may stand in for that.
MIN_SALES_TTM, MIN_PROFIT_TTM = 25.0, 10.0     # % growth over the last 12 months: sales must be fast,
MIN_SALES_QTR, MIN_PROFIT_QTR = 15.0, 0.0      # profit may lag a little (investing, margin dips)
MAX_MARGIN_DROP = 3.0                          # EBITDA margin points over a year
HOLDING_WORDS = ("investment company", "investment holding", "holding company", "holdco")


def growing_now(r: Dict) -> bool:
    g = r.get
    if scaling_up(r) and ((g("npm") or 0) <= 0 or g("pgt") is None):
        # Loss-making / just profitable: judge on sales growth (scaling_up already
        # requires 20%+ and an improving margin), not on % profit growth.
        return g("rg") is None or g("rg") >= MIN_SALES_QTR
    rgt = g("rgt") if g("rgt") is not None else (g("rg") if is_new(r) else None)
    pgt = g("pgt") if g("pgt") is not None else (g("pg") if is_new(r) else None)
    return (rgt is not None and rgt >= MIN_SALES_TTM
            and pgt is not None and pgt >= MIN_PROFIT_TTM
            and g("rg") is not None and g("rg") >= MIN_SALES_QTR
            and g("pg") is not None and g("pg") >= MIN_PROFIT_QTR
            and (g("mt") is None or g("mt") > -MAX_MARGIN_DROP))


# Growth must repeat, and come from the business, not one-offs.
MIN_GOOD_QTRS = 2          # of the last 4: sales +10% and profit +5% YoY
MAX_ONE_OFF_PCT = 40.0     # other income + one-off gains, % of pre-tax profit
MAX_SPIKE_PCT = 55.0       # latest quarter's share of the year's profit
MIN_BASE_MARGIN = 2.0      # last year's net margin (lower: % growth is a base effect)


def durable_growth(r: Dict, history: bool = False) -> bool:
    g = r.get
    if scaling_up(r) and (g("npm") or 0) <= 0:
        # Losses: count the quarters sales grew; profit % is meaningless.
        qs = [q for q in (g("qs") or [])[:4] if q.get("rg") is not None]
        return sum(q["rg"] >= MIN_SALES_QTR for q in qs) >= min(MIN_GOOD_QTRS, len(qs)) if qs else is_new(r)
    qs = (g("qs") or [])[:4]
    have = [q for q in qs if q.get("rg") is not None and q.get("pg") is not None]
    if is_new(r) and len(have) < 4:
        # Recently listed: every quarter we can compare must have grown (none yet: too new to judge).
        sales_ok = profit_ok = MIN_GOOD_QTRS if all(
            q["rg"] >= MIN_SALES_QTR and q["pg"] >= MIN_PROFIT_QTR for q in have) else 0
    elif len(qs) == 4:
        sales_ok = sum(1 for q in qs if (q.get("rg") is not None and q["rg"] >= MIN_SALES_QTR))
        profit_ok = sum(1 for q in qs if (q.get("pg") is not None and q["pg"] >= MIN_PROFIT_QTR))
    elif g("sq4") is not None and g("pq4") is not None:
        sales_ok, profit_ok = g("sq4"), g("pq4")
    elif history:  # older backtest snapshots don't have quarter detail
        sales_ok = profit_ok = MIN_GOOD_QTRS
    else:
        return False
    return (sales_ok >= MIN_GOOD_QTRS and profit_ok >= MIN_GOOD_QTRS
            and (g("oip") is None or g("oip") <= MAX_ONE_OFF_PCT)
            and (g("spk") is None or g("spk") <= MAX_SPIKE_PCT)
            and (g("npy") is None or g("npy") >= MIN_BASE_MARGIN or scaling_up(r)))


# Quality bars (also varied by tools/ablation.py to test them on history).
# Chosen by tools/ablation.py (Dec 2026): these "a little lower" bars found 19
# stocks that doubled in the 2021-24 backtests vs 7 for the stricter ones.
MIN_ROCE, MIN_ROCE_FLEX = 10.0, 8.0    # flex: new capital earns well / fresh money not yet invested
MIN_ROE_LENDER, MIN_NPM_LENDER = 12.0, 6.0
MIN_EBM, MIN_NPM = 6.0, 3.0


def scaling_up(r: Dict) -> bool:
    """New-age / early-stage growers: returns and margins are still low (even
    losses) because the business is scaling, or it sits on IPO cash. Fine if
    sales grow 25%+ and the EBITDA margin rose 1+ point in a year (losses
    narrowing / operating leverage)."""
    g = r.get
    sales = g("rgt") if g("rgt") is not None else g("rg")
    return (sales or 0) >= 25 and (g("mt") or 0) >= 1


def quality_ok(r: Dict, history: bool = False) -> bool:
    """A good business: earns well on its capital with healthy margins.
    Lenders are judged on return on equity and net margin. history: older
    filings often lack the balance sheet, so an unknown return isn't a fail."""
    g = r.get
    if scaling_up(r):
        return True
    if history and g("roce") is None and g("roe") is None:
        return (g("ebm") is None or g("ebm") >= MIN_EBM) and (g("npm") is None or g("npm") >= MIN_NPM)
    if g("bank") or (g("sec") or "") == "Financial Services":
        return (g("roe") or 0) >= MIN_ROE_LENDER and (g("npm") or 0) >= MIN_NPM_LENDER
    roce = g("roce")
    # Flex bar when new capital earns well, or when fresh money was just raised
    # (shares up 15%+) and margins are strong: it isn't invested yet (Yatharth).
    fresh_money = (g("dil3") or 0) >= 15 and (g("ebm") or 0) >= 15
    capital = ((roce >= MIN_ROCE or (roce >= MIN_ROCE_FLEX and ((g("iroce") or 0) >= 20 or fresh_money)))
               if roce is not None else (g("roe") or 0) >= MIN_ROCE)
    return capital and (g("ebm") or 0) >= MIN_EBM and (g("npm") or 0) >= MIN_NPM


MGMT_RECENT_DAYS = 200
NO_MGMT_SCORE = None       # no concall: management left out of the score (not punished; your call)


def exceptional(r: Dict) -> bool:
    """No concall, presentation or press release to tell us where the company
    is going: only let it in if the numbers are outstanding on every count."""
    g = r.get
    qs = (g("qs") or [])[:4]
    ret = g("roe") if g("bank") or (g("sec") or "") == "Financial Services" else (g("roce") or g("roe"))
    return (len(qs) == 4 and all((q.get("rg") is not None and q["rg"] >= MIN_SALES_QTR
                                  and q.get("pg") is not None and q["pg"] >= MIN_PROFIT_QTR) for q in qs)
            and (g("rgt") or 0) >= 25 and (g("pgt") or 0) >= 25 and (ret or 0) >= 20
            and (g("pb12") is None or g("pb12") >= 0))


# Think like a growth investor (your course, Dec 2026): ride a company only
# while sales grow 25%+, follow what management guides, and check it
# delivered. A guided pace below this isn't a growth story; delivering far
# below guidance breaks it. The sector's winner ranks first.
MIN_GUIDED_GROWTH = 15.0   # % a year, when management states one
YOUR_WINNER_BONUS = 8      # your winner of the sector this quarter
APP_WINNER_BONUS = 4       # the app's pick of the sector (latest results)


def delivered_ok(r: Dict) -> bool:
    """Management's guided growth isn't slow (no delivery check: your choice)."""
    g = r.get
    if g("gr") is None:
        return True  # no growth guidance: judged on the numbers alone
    return g("gr") >= MIN_GUIDED_GROWTH or (g("gup") or 0) > 0


def forward_ok(r: Dict) -> bool:
    """We must know where the company is going: a concall / analyst meet (or,
    for companies that hold none, an investor presentation / results press
    release) in the last ~6 months, not negative, guidance not cut, and a
    decent management score. Companies that say nothing need exceptional numbers."""
    g = r.get
    if g("lc") is None or g("lc") > MGMT_RECENT_DAYS:
        return True  # no recent word: kept, but its management part counts as below average
    m = management_part(r)
    return g("tn") in (0, 1) and g("gd") != -1 and m is not None and m >= 50 and delivered_ok(r)


def cyclical_by_numbers(r: Dict) -> bool:
    """Profits that rise and fall with a cycle, whatever the industry name:
    profit fell in 3+ of the last 6 years, or EBIT margin lost 6+ points and
    over a third of its peak (Century Ply 15.9% -> 7.7%; not Tips 78% -> 60%),
    or both milder (2 profit falls and a quarter of the peak margin lost)."""
    pdy, mdd = r.get("pdy") or 0, r.get("mdd") or 0
    rel = r.get("mddr") if r.get("mddr") is not None else (100 if mdd >= 8 else 0)
    if (r.get("sec") or "") == "Chemicals":
        # Even specialty chemicals ran a hard cycle (2022-24 Chinese oversupply):
        # only steady ones pass - no recent profit fall, margin never lost a fifth.
        return pdy >= 1 or rel >= 20
    return pdy >= 3 or (mdd >= 6 and rel >= 35) or (pdy >= 2 and mdd >= 4 and rel >= 25)


MIN_YEARS = 3              # full years of results we hold
MIN_SALES_3Y = 12.0        # % a year over 3 years, when we have them
MIN_QTR_STREAK = 5         # short NSE history: quarters in a row of 10%+ sales growth


def proven_record(r: Dict, history: bool = False) -> bool:
    """Not a one-year wonder: 3+ full years of results with sales up in each of
    the last 2 years (and 12%+ a year over 3 years when known); or, for
    companies only recently on NSE's main board, 5+ quarters in a row of 10%+
    sales growth."""
    g = r.get
    if g("yrs") is None and g("qrec") is None:
        return history  # backtest snapshots don't carry it
    if (g("yrs") or 0) >= MIN_YEARS:
        return (g("gyrs") or 0) >= 2 and (g("r3y") is None or g("r3y") >= MIN_SALES_3Y)
    return (g("qrec") or 0) >= MIN_QTR_STREAK or is_new(r)


NEW_LISTING_PENALTY = 5
THREAT_PENALTY = 6


def is_new(r: Dict) -> bool:
    """Recently listed: too few quarters on NSE for the usual track record."""
    g = r.get
    if g("yrs") is None and g("qyy") is None:
        return False
    return (g("yrs") or 0) < MIN_YEARS and (g("qyy") or 0) < MIN_QTR_STREAK


def new_listing(r: Dict) -> bool:
    """A recent IPO: kept, judged on the quarters since listing, ranked a bit lower."""
    return is_new(r)


def is_holding(industry: str) -> bool:
    ind = (industry or "").lower()
    return any(w in ind for w in HOLDING_WORDS)


def red_flags(r: Dict) -> int:
    """Red-flag count, ignoring cash conversion for lenders (a growing loan book
    always uses cash, so 'poor cash conversion' is no warning for them)."""
    rf = r.get("rf") or 0
    lender = r.get("bank") or (r.get("sec") or "") == "Financial Services"
    if lender and "cash" in (r.get("rfl") or "").split(","):
        rf -= 1
    return max(rf, 0)


MAX_MCAP = 50000  # ₹ Cr: bigger companies rarely multiply


def size_ok(r: Dict) -> bool:
    return r.get("mc") is not None and r["mc"] <= MAX_MCAP and (r.get("liq") is None or r["liq"] >= 1.0)


def mgmt_ok(r: Dict, history: bool = False) -> bool:
    return (history or forward_ok(r)) and not management_negative(r)


def eligible(r: Dict, history: bool = False) -> bool:
    """history: a past snapshot for the backtest, where concall data can't be
    reconstructed, so the management requirement is skipped (all else applies).
    Your sector winners may miss one soft rule (size or management). The
    3-year record isn't required: the current growth phase is what counts."""
    g = r.get
    hard = (not g("sme")  # SME: half-yearly results don't fit the quarterly checks
            and g("gs") is not None and g("gs") >= 55 and (g("evf") or 0) == 0 and red_flags(r) <= 1
            and growing_now(r) and durable_growth(r, history) and quality_ok(r, history)
            and (history or doubles(r))
            and not cyclical_by_numbers(r)
            and not is_holding(g("ind") or "")
            and not g("cyc") and not g("cyl") and not is_cyclical(g("sec") or "", g("ind") or "")
            and not is_seasonal(r) and (g("thr") or 0) < 2 and g("secl") != "Headwind")
    if not hard:
        return False
    soft_fails = (not size_ok(r)) + (not mgmt_ok(r, history))
    return soft_fails == 0 or (soft_fails == 1 and bool(g("yw")) and not history)


ML_MIN_SCORE = 50  # above the median stock in the model's view (your call 2026-12-11: was 70)
ML_MIN_GROWTH = 25.0  # % YoY sales growth (12 months), your choice 2026-12-11


def ml_grower(r: Dict) -> bool:
    """Real, current growth: sales up 25%+ over the last 12 months (your
    call, 2026-12-11: sales growth, not profit), the latest quarter still
    growing; safety only on profit: profitable and not collapsing."""
    g = r.get
    return ((g("rgt") if g("rgt") is not None else -99) >= ML_MIN_GROWTH
            and (g("rg") if g("rg") is not None else -99) >= 12 and (g("pg") if g("pg") is not None else -99) > -20
            and (g("npm") if g("npm") is not None else -1) > 0)


def ml_eligible(r: Dict) -> bool:
    """The ML picker chooses on its own score; only basic safety applies:
    no serious red flags, not a holding company, size cap. SME stocks
    included (your call), with a lower liquidity bar."""
    g = r.get
    liq_ok = g("liq") is None or g("liq") >= 1.0
    # No cyclicals (your call, 2026-12-11): same checks as the rules picker.
    cyclical = (g("cyc") or g("cyl") or cyclical_by_numbers(r)
                or is_cyclical(g("sec") or "", g("ind") or ""))
    # No SME for now (your call, 2026-12-11): the model has only 2 years of
    # SME prices and half-yearly results, so its SME scores are less reliable.
    return (g("ml") is not None and g("ml") >= ML_MIN_SCORE and ml_grower(r)
            and not g("sme") and not cyclical and (g("evf") or 0) == 0 and red_flags(r) <= 1
            and not is_holding(g("ind") or "") and g("mc") is not None and g("mc") <= MAX_MCAP and liq_ok)


def ml_live_ok(months: List[Dict], today: date, min_age: int = 90, min_lists: int = 3) -> bool:
    """Past patterns may not repeat, so the ML picker must also prove itself
    live: once 3+ of its monthly lists are 3+ months old, most of them must
    have beaten the median stock since they were published, or it stops."""
    ripe = [m for m in months if m.get("kind") == "ml" and m.get("bench") is not None and m.get("avg") is not None
            and (today - date.fromisoformat(m["date"])).days >= min_age]
    if len(ripe) < min_lists:
        return True  # too early to judge
    return sum(1 for m in ripe if m["avg"] > m["bench"]) * 2 > len(ripe)


CHECKS = ("growth", "lasting", "quality", "mgmt", "cyclical", "threat", "safety", "size")


def checklist(r: Dict) -> Dict[str, bool]:
    """Would the picker buy it today? Each check, pass (True) or fail."""
    g = r.get
    return {
        "growth": growing_now(r),
        "lasting": durable_growth(r),
        "quality": quality_ok(r),
        "mgmt": mgmt_ok(r),
        "cyclical": not (g("cyc") or g("cyl") or cyclical_by_numbers(r) or is_cyclical(g("sec") or "", g("ind") or "")
                         or is_seasonal(r)),
        "threat": (g("thr") or 0) < 2,
        "safety": (g("evf") or 0) == 0 and red_flags(r) <= 1 and not is_holding(g("ind") or "")
                  and g("secl") != "Headwind",
        "size": size_ok(r),
    }


def failed_checks(r: Dict) -> str:
    """Comma-separated names of the checks a stock fails ('' if it passes all)."""
    return ",".join(k for k, ok in checklist(r).items() if not ok)


def regime_weights(weights: Dict[str, float], regime: Optional[str]) -> Dict[str, float]:
    """In a falling market momentum tends to crash: lean on management's outlook instead."""
    if regime != "down":
        return weights
    w = dict(weights)
    w["price"] = w.get("price", 0) * 0.5
    w["mgmt"] = w.get("mgmt", 0) + w["price"]  # the half taken from price
    return w


def score(r: Dict, weights: Optional[Dict[str, float]] = None, history: bool = False) -> Dict:
    """{'mb': 0-100, 'mbx': [parts in PARTS order]} for eligible stocks, else {}."""
    if not eligible(r, history):
        return {}
    w = weights or WEIGHTS
    p = parts(r)
    if not history and (p["mgmt"] is None or r.get("lc") is None or r["lc"] > MGMT_RECENT_DAYS):
        # No recent call: not punished - management is left out and the other
        # parts decide; news headlines quoting management count if there are any.
        p["mgmt"] = news_part(r)
    have = [(v, w.get(k, 0)) for k, v in p.items() if v is not None and w.get(k, 0) > 0]
    if not have:
        return {}
    mb = round(sum(v * x for v, x in have) / sum(x for _, x in have))
    out = {"mb": mb, "mbx": [None if k in REMOVED else p[k] for k in PARTS]}
    if not history and new_listing(r):
        out.update(mb=max(0, mb - NEW_LISTING_PENALTY), nl=1)  # shorter record: rank a little lower
    if not history and (r.get("thr") or 0) == 1:
        out["mb"] = max(0, out["mb"] - THREAT_PENALTY)        # industry competition rising
    if not history and r.get("yw"):
        out["mb"] = min(100, out["mb"] + YOUR_WINNER_BONUS)   # your sector winner
    elif not history and r.get("aw"):
        out["mb"] = min(100, out["mb"] + APP_WINNER_BONUS)    # the app's sector pick
    return out


def thesis_breaks(r: Dict) -> List[str]:
    """Signs the story is weakening, for stocks you hold or watch."""
    g = r.get
    out = []
    if (g("thr") or 0) >= 1:
        lead = "Industry threat" if g("thr") == 2 else "Competition rising"
        out.append(f"{lead}: {g('thrw')}" if g("thrw") else lead)
    if g("gd") == -1:
        out.append("Management cut its guidance")
    if g("tn") == -1:
        out.append("Management turned cautious in the latest call")
    if g("rgt") is not None and g("rgt") < MIN_SALES_TTM:
        out.append(f"Sales growth slowed to {g('rgt'):.0f}% (below 25%): growth investors move on")
    if g("gdel") is not None and g("gdel") <= -10:
        out.append(f"Well behind guidance: sales {g('rg'):+.0f}% vs {g('gr'):.0f}% guided")
    if g("pb12") is not None and g("pb12") <= -2:
        out.append(f"Promoters sold {abs(g('pb12')):.1f}% of the company in a year")
    if (g("pld") or 0) >= 2:
        out.append("Promoter pledge rising")
    qs = g("qs") or []
    if len(qs) >= 3 and all(q.get("em") is not None for q in qs[:3]) and qs[0]["em"] < qs[1]["em"] - 1 < qs[2]["em"] - 2:
        out.append("EBITDA margin down two quarters in a row")
    return out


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
    breaks = thesis_breaks(r)
    if breaks and status in ("strong", "steady", "improving"):
        status = "weakening"
    why[:0] = breaks
    if g("cyc"):
        why.append("Margins far above normal: possible cycle peak")
    if g("secl") == "Headwind":
        why.append("Sector in a headwind")
    elif g("secl") == "Tailwind":
        why.append("Sector in a tailwind")
    return {"hs": status, "hsw": why[:3]}


MAX_PER_SECTOR = 2
MAX_PER_INDUSTRY = 2
MAX_NEW_LISTINGS = None  # recent IPOs: outside the sector limit, no cap (industry limit still applies)


def choose(rows: List[Dict], key: str = "mb", n: int = N_PICKS,
           max_sector: int = MAX_PER_SECTOR, max_industry: int = MAX_PER_INDUSTRY, fill: bool = True) -> List[Dict]:
    """Best first, but diversified: at most `max_sector` per sector and
    `max_industry` per industry, so one theme can't dominate the list."""
    ranked = sorted((r for r in rows if r.get(key) is not None), key=lambda r: -r[key])
    keep = ("p", "gs", "mc", "pe", "mbx", "secl", "rfl", "pgt", "rgt", "sec", "ind", "nl", "why", "p10",
            "fg", "peg", "ebm", "dsc", "dpc", "d2s", "d2p")
    per_sec: Dict[str, int] = {}
    per_ind: Dict[str, int] = {}
    out, fresh = [], 0
    for r in ranked:
        sec, ind = (r.get("sec") or "").strip(), (r.get("ind") or "").strip().lower()
        new = bool(r.get("nl"))
        if new and MAX_NEW_LISTINGS is not None and fresh >= MAX_NEW_LISTINGS:
            continue
        if sec and per_sec.get(sec, 0) >= max_sector:
            continue
        if ind and per_ind.get(ind, 0) >= max_industry:
            continue
        fresh += new
        if sec:
            per_sec[sec] = per_sec.get(sec, 0) + 1
        if ind:
            per_ind[ind] = per_ind.get(ind, 0) + 1
        out.append({"s": r["s"], key: r[key], **{k: r[k] for k in keep if r.get(k) is not None}})
        if len(out) == n:
            break
    if len(out) < n and fill:
        # Too few sectors produced qualifiers: allow one more per sector to reach n.
        more = choose(rows, key, n, max_sector + 1, max_industry, fill=False)
        have = {x["s"] for x in out}
        out += [x for x in more if x["s"] not in have][:n - len(out)]
        out.sort(key=lambda x: -x[key])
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
    target = {k: (0.0 if k in REMOVED else max(ics.get(k, 0.0), 0.0)) for k in PARTS}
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
    return with_floors(out)


def with_floors(weights: Dict[str, float]) -> Dict[str, float]:
    """Normalise to 100 and hold the floors; other parts share the rest in proportion."""
    weights = {k: (0 if k in REMOVED else weights.get(k, 0)) for k in PARTS}
    s = sum(weights.values()) or 1
    out = {k: weights[k] / s * 100 for k in PARTS}
    fixed: Dict[str, float] = {}
    for _ in range(len(FLOORS) + 1):  # lifting one part can push another under its floor
        low = {k: f for k, f in FLOORS.items() if k not in fixed and out.get(k, 0) < f}
        if not low:
            break
        fixed.update(low)
        rest = {k: v for k, v in out.items() if k not in fixed and k not in REMOVED}
        room = 100 - sum(fixed.values())
        tot = sum(rest.values()) or 1
        out = {**{k: 0.0 for k in REMOVED}, **{k: v / tot * room for k, v in rest.items()}, **fixed}
    return {k: round(out[k], 1) for k in PARTS}


def backtest(snaps: Dict[str, Dict], price_of, sector_of: Dict[str, str], industry_of: Dict[str, str],
             years=(2021, 2022, 2023, 2024, 2025)) -> List[Dict]:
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
                                             "sue", "eacc", "lb", "cyc", "ebm", "npm", "bank", "oip", "spk",
                                             "npy", "sq4", "pq4")})
            r["roce" if not f.get("bank") else "roe"] = f.get("ret")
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
            r.update(score(r, history=True))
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
