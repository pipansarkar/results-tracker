"""Industry threat check: is competition in an industry about to hurt
everyone's margins (a big new entrant, a price war, overcapacity)?

Today's numbers can't show a threat that hasn't hit yet, e.g. UltraTech
(Birla) entering cables & wires, or price wars in diagnostics. Weekly, for
the industries of stocks near the picker list, this reads:
  - the concerns management raised in recent concalls across that industry,
  - recent news headlines about the industry (Google News RSS, headlines only),
and asks Gemini Flash-Lite to rate the threat low / rising / high with a short
reason. Stored at meta/threats; screener rows get thr (0/1/2) and thrw.
"""
from __future__ import annotations

import os
import re
import xml.etree.ElementTree as ET
from datetime import date
from email.utils import parsedate_to_datetime
from typing import Dict, List, Optional
from urllib.parse import quote_plus

from summarize import QuotaExceeded, generate_json

RSS = "https://news.google.com/rss/search?q={q}&hl=en-IN&gl=IN&ceid=IN:en"
DAYS = 120
BATCH = 8
REFRESH_DAYS = 7
LEVEL = {"low": 0, "rising": 1, "high": 2}
_THREAT = re.compile(
    r"\b(enters?|entry|foray|forays|new entrant|launch(es|ed)?|price war|price cut|pricing pressure|"
    r"competition|competitive|overcapacity|capacity addition|disrupt|undercut|aggressive pricing|"
    r"takes on|challenge|crowded)\b", re.I)


def query(industry: str) -> str:
    return f'"{industry}" India (enters OR entry OR foray OR "price war" OR competition OR "new entrant") when:{DAYS}d'


_GENERIC = {"and", "services", "service", "products", "product", "manufacturing", "manufacturer", "industry",
            "industries", "other", "of", "the", "india", "indian", "&", "-", "solutions", "equipment", "company"}


def industry_words(industry: str) -> List[str]:
    """Stems that a headline must mention to be about this industry
    ('Cables and Wires' -> ['cable', 'wire'])."""
    words = [w for w in re.split(r"[^a-z]+", industry.lower()) if w and w not in _GENERIC and len(w) > 2]
    return [w[:-1] if w.endswith("s") and len(w) > 4 else w for w in words][:4]


def parse(xml: str, today: date, industry: str = "") -> List[Dict]:
    """[{t, src, d}] headlines about this industry that talk about competition."""
    stems = industry_words(industry) if industry else []
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    out, seen = [], set()
    for it in root.iter("item"):
        title = (it.findtext("title") or "").strip()
        src = (it.findtext("source") or "").strip()
        if src and title.endswith(" - " + src):
            title = title[: -len(src) - 3].strip()
        try:
            d = parsedate_to_datetime(it.findtext("pubDate") or "").date()
        except (TypeError, ValueError):
            continue
        if (today - d).days > DAYS or not title or title.lower() in seen or not _THREAT.search(title):
            continue
        if stems and not any(s in title.lower() for s in stems):
            continue  # not about this industry
        seen.add(title.lower())
        out.append({"t": title[:180], "src": src[:50], "d": d.isoformat()})
    out.sort(key=lambda x: x["d"], reverse=True)
    return out[:8]


def fetch(industry: str, today: date, session=None) -> List[Dict]:
    import requests

    r = (session or requests).get(RSS.format(q=quote_plus(query(industry))),
                                  headers={"User-Agent": "Mozilla/5.0 (compatible; results-tracker/1.0)"},
                                  timeout=20)
    r.raise_for_status()
    return parse(r.text, today, industry)


PROMPT = """For each Indian industry below you get (a) concerns that listed
companies in it raised in recent earnings calls and (b) recent news headlines.
Judge the competitive threat to the profits of existing listed companies over
the next 1-2 years:
- "high": a big, well-funded new entrant building capacity now (e.g. a large
  conglomerate entering), an active price war, or clear overcapacity hitting
  margins.
- "rising": competition clearly increasing, new capacity coming, pricing
  pressure mentioned by several companies.
- "low": no specific threat beyond normal competition.
reason: one short sentence naming the threat (e.g. "UltraTech entering cables &
wires with a large plant"). entrants: names of big new entrants, if any.
Be conservative: "high" only with concrete evidence in the inputs.

INDUSTRIES:
{blocks}
"""

SCHEMA = {"type": "ARRAY", "items": {
    "type": "OBJECT",
    "properties": {
        "industry": {"type": "STRING"},
        "threat": {"type": "STRING", "enum": ["low", "rising", "high"]},
        "reason": {"type": "STRING"},
        "entrants": {"type": "ARRAY", "items": {"type": "STRING"}},
    },
    "required": ["industry", "threat"],
}}


def judge(items: List[Dict], api_key: Optional[str] = None) -> Dict[str, Dict]:
    """items: [{industry, concerns: [...], headlines: [...]}] -> {industry: {level, why, entrants}}."""
    key = api_key or os.environ.get("GEMINI_API_KEY")
    if not key:
        raise QuotaExceeded("GEMINI_API_KEY is not set")
    client = __import__("summarize").make_client(key)
    blocks = []
    for it in items:
        lines = [f"- {it['industry']}:"]
        lines += [f"  concern: {c}" for c in it["concerns"][:8]]
        lines += [f"  news [{h['d']}]: {h['t']} ({h['src']})" for h in it["headlines"][:8]]
        if len(lines) == 1:
            lines.append("  (nothing reported)")
        blocks.append("\n".join(lines))
    rows, _ = generate_json(client, PROMPT.format(blocks="\n\n".join(blocks)), SCHEMA, lite=True)
    wanted = {it["industry"].lower(): it["industry"] for it in items}
    out = {}
    for r in rows:
        name = wanted.get((r.get("industry") or "").lower())
        if name:
            out[name] = {"level": LEVEL.get(r.get("threat"), 0), "why": (r.get("reason") or "")[:160],
                         "entrants": [e[:40] for e in (r.get("entrants") or [])[:3]]}
    return out


# Broad labels cover many different businesses: one big entrant in one corner
# (e.g. a bank JV in consumer credit) doesn't threaten all of them, so these
# are at most "rising".
BROAD = {"financial services", "logistics", "retail", "it services", "capital goods", "consumer services",
         "healthcare", "industrials", "services", "manufacturing", "consumer durables", "fmcg",
         "fast moving consumer goods", "diversified", "trading", "media", "textiles", "chemicals"}


def effective_level(industry: str, item: Optional[Dict]) -> int:
    level = int((item or {}).get("level") or 0)
    return min(level, 1) if (industry or "").strip().lower() in BROAD else level


def concerns_for(industry: str, companies: Dict[str, Dict], industry_of: Dict[str, str]) -> List[str]:
    """Competition-related concerns from the latest concall outlook of every
    company in the industry."""
    out = []
    for s, ind in industry_of.items():
        if ind != industry:
            continue
        for c in ((companies.get(s) or {}).get("callNumbers") or {}).get("concerns") or []:
            if _THREAT.search(c) or re.search(r"pric|margin|capacity|import|china|dump", c, re.I):
                out.append(f"{s}: {c}"[:200])
    return out[:10]
