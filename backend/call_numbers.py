"""Forward-looking numbers from a company's latest concall: order book,
planned capex, capacity being added and revenue / growth targets.

New summaries carry them directly (summary.orderBook, summary.growthPlan).
Older summaries get growthPlan from one Gemini Flash-Lite request per batch
of companies, reading only the summary text (small and already stored).
Stored at companies/{sym}.callNumbers.
"""
from __future__ import annotations

import os
from typing import Dict, List, Optional

from summarize import GROWTH_PLAN, QuotaExceeded, generate_json

BATCH = 10
_PLAN_KEYS = ("capexCr", "capexPeriod", "capacityAddPct", "capacityNote",
              "revenueTargetCr", "revenueTargetFY", "growthTargetPct",
              "confidence", "demand", "marginOutlook", "guidedGrowthNextYearPct",
              "guidedGrowthMultiYearPct", "positives", "concerns", "qaDirectness")
VERSION = 4  # 2: management outlook; 3: Q&A directness; 4: notes were empty (summary.en)

PROMPT = """From each company's concall notes below, pull out its forward plans
in numbers. Use only what the notes say; leave a field null when not stated.
- capexCr: planned capital expenditure in ₹ crore; capexPeriod e.g. "FY27-FY28".
- capacityAddPct: capacity being added as % of current capacity (e.g. doubling
  = 100); capacityNote: one line on what and when.
- revenueTargetCr + revenueTargetFY (e.g. 5000, "FY29") if a revenue target is
  given; growthTargetPct (% a year) if a multi-year growth target is given.
- Management outlook: confidence 0-100 (how confident and specific management
  sounds about growth; 50 neutral; lower if vague, defensive or cutting
  guidance); demand strong/stable/weak; marginOutlook expanding/stable/
  contracting; guidedGrowthNextYearPct and guidedGrowthMultiYearPct (revenue
  growth % a year guided, null if not stated; "1.5x industry growth" is a
  multiple, not a %: leave null unless a % is given); positives and concerns
  (up to 3 short points each, facts only).
- qaDirectness 0-100: how directly management answered the analysts' questions
  (QA lines) with specifics; low if evasive, vague or deflecting.

COMPANIES:
{companies}
"""

SCHEMA = {"type": "ARRAY", "items": {
    "type": "OBJECT",
    "properties": {"symbol": {"type": "STRING"}, **GROWTH_PLAN["properties"]},
    "required": ["symbol"],
}}


def summary_of(call: Dict) -> Dict:
    """The summary's fields: stored under summary.en (older docs: summary)."""
    s = call.get("summary") or {}
    return s.get("en") if isinstance(s.get("en"), dict) else s


def notes(call: Dict) -> str:
    """Compact text of the summary parts that carry forward plans."""
    s = summary_of(call)
    parts = []
    for key in ("guidance", "outlook", "capex", "highlights", "risks", "redFlags", "financials"):
        for line in s.get(key) or []:
            parts.append(f"{key}: {line}")
    for qa in (s.get("qa") or [])[:6]:
        parts.append(f"QA: Q: {qa.get('q', '')[:160]} A: {qa.get('a', '')[:220]}")
    tone = call.get("tone")
    if tone:
        parts.insert(0, f"tone: {tone}")
    return "\n".join(parts)[:3200]


def from_call(call: Dict) -> Dict:
    """callNumbers from one concall doc; 'needsAi' when growthPlan is missing."""
    s = summary_of(call)
    out: Dict = {"callId": call.get("id") or call.get("period"), "date": call.get("date"),
                 "period": call.get("period")}
    ob = s.get("orderBook") or {}
    if ob.get("valueCr"):
        out.update(orderBookCr=ob["valueCr"], orderBookAsOf=ob.get("asOf"),
                   bookToBill=ob.get("bookToBill"), inflowsCr=ob.get("inflowsCr"))
    plan = s.get("growthPlan")
    if plan is None or "confidence" not in plan or "qaDirectness" not in plan:
        out["needsAi"] = True  # older summary: extract plans + outlook from its text
    else:
        out.update({k: plan.get(k) for k in _PLAN_KEYS if plan.get(k) is not None})
    out["v"] = VERSION
    return {k: v for k, v in out.items() if v is not None}


def extract(companies: List[Dict], api_key: Optional[str] = None) -> Dict[str, Dict]:
    """companies: [{symbol, name, notes}] -> {symbol: growthPlan fields}."""
    from google import genai

    key = api_key or os.environ.get("GEMINI_API_KEY")
    if not key:
        raise QuotaExceeded("GEMINI_API_KEY is not set")
    client = __import__('summarize').make_client(key)
    blocks = [f"- {c['symbol']} ({c['name']}):\n{c['notes']}" for c in companies]
    rows, _ = generate_json(client, PROMPT.format(companies="\n\n".join(blocks)), SCHEMA, lite=True)
    wanted = {c["symbol"] for c in companies}
    return {r["symbol"]: {k: r.get(k) for k in _PLAN_KEYS if r.get(k) is not None}
            for r in rows if r.get("symbol") in wanted}


def fy_end_year(label: Optional[str]) -> Optional[int]:
    """'FY29' / 'FY2029' -> 2029."""
    if not label:
        return None
    digits = "".join(ch for ch in str(label).upper().split("FY")[-1] if ch.isdigit())
    if len(digits) == 2:
        return 2000 + int(digits)
    if len(digits) == 4:
        return int(digits)
    return None
