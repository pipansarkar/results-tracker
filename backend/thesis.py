"""Bull case, bear case and what to watch, for Multibagger candidates,
written by Gemini Flash-Lite (free tier) from data the app already holds:
growth, returns, valuation, management outlook (positives / concerns),
red flags and the company profile. Stored at companies/{sym}.thesis."""
from __future__ import annotations

import os
from typing import Dict, List

from summarize import QuotaExceeded, generate_json

BATCH = 8

PROMPT = """You are an equity analyst writing for Indian retail investors. For EACH
company below, using ONLY the facts given, write:
- bull: 2 sentences: why this could keep growing strongly (the main drivers).
- bear: 2 sentences: what could go wrong (the main risks, incl. valuation).
- watch: 1 short line: the single most important thing to check next quarter.
Plain English, specific, no buy/sell advice, no price targets, no hype.

COMPANIES:
{companies}
"""

SCHEMA = {"type": "ARRAY", "items": {
    "type": "OBJECT",
    "properties": {"symbol": {"type": "STRING"}, "bull": {"type": "STRING"},
                   "bear": {"type": "STRING"}, "watch": {"type": "STRING"}},
    "required": ["symbol", "bull", "bear", "watch"],
}}


def facts(r: Dict, company: Dict) -> str:
    """Compact fact sheet for one company (row = screener row)."""
    g = r.get
    prof = company.get("profile") or {}
    nums = company.get("callNumbers") or {}
    bits = [
        f"sector {g('sec') or '?'} / {g('ind') or prof.get('industry') or '?'}",
        f"market cap ₹{g('mc') or '?'} Cr",
        f"sales growth 12m {g('rgt')}%, latest quarter {g('rg')}%",
        f"profit growth 12m {g('pgt')}%, latest quarter {g('pg')}%",
        f"ROCE {g('roce')}%, ROE {g('roe')}%, debt/equity {g('de')}",
        f"P/E {g('pe')} (sector median {g('spe')})",
        f"3y sales CAGR {g('r3y') or g('r3')}%",
        f"Growth Score {g('gs')}, Multibagger Potential {g('mb')}",
    ]
    if g("rfl"):
        bits.append(f"red flags: {g('rfl')}")
    if nums.get("positives"):
        bits.append("management positives: " + "; ".join(nums["positives"][:3]))
    if nums.get("concerns"):
        bits.append("management concerns: " + "; ".join(nums["concerns"][:3]))
    if nums.get("guidedGrowthNextYearPct") is not None:
        bits.append(f"guided growth next year {nums['guidedGrowthNextYearPct']}%")
    if prof.get("potential"):
        bits.append("growth drivers: " + prof["potential"][:300])
    if prof.get("risk"):
        bits.append("key risk: " + prof["risk"][:200])
    return "; ".join(str(b) for b in bits)


def write(items: List[Dict], api_key: str = None) -> Dict[str, Dict]:
    """items: [{symbol, name, facts}] -> {symbol: {bull, bear, watch}}."""
    from summarize import make_client
    key = api_key or os.environ.get("GEMINI_API_KEY")
    if not key:
        raise QuotaExceeded("GEMINI_API_KEY is not set")
    client = make_client(key)
    blocks = [f"- {i['symbol']} ({i['name']}): {i['facts']}" for i in items]
    rows, _ = generate_json(client, PROMPT.format(companies="\n".join(blocks)), SCHEMA, lite=True)
    wanted = {i["symbol"] for i in items}
    return {r["symbol"]: {k: r[k] for k in ("bull", "bear", "watch")} for r in rows if r.get("symbol") in wanted}
