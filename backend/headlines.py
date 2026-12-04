"""What management is saying in the news: recent headlines (Google News RSS,
a public feed) about a company, filtered to management statements and read
by Gemini Flash-Lite into a short view. Headlines and links only, never
article text. A lighter signal than a concall: headlines are short and
sometimes spun. Stored at companies/{sym}.newsView.
"""
from __future__ import annotations

import os
import re
import xml.etree.ElementTree as ET
from datetime import date, datetime, timedelta
from email.utils import parsedate_to_datetime
from typing import Dict, List, Optional
from urllib.parse import quote_plus

from summarize import QuotaExceeded, generate_json

RSS = "https://news.google.com/rss/search?q={q}&hl=en-IN&gl=IN&ceid=IN:en"
HEADERS = {"User-Agent": "Mozilla/5.0 (compatible; results-tracker/1.0)"}
DAYS = 45
BATCH = 10
MAX_ITEMS = 6
REFRESH_DAYS = 7

# Headlines that carry management's own words or plans.
_MGMT = re.compile(
    r"\b(ceo|md|cfo|coo|chairman|chairperson|founder|promoters?|managing director|management|"
    r"interview|says|said|expects?|sees|eyes|aims?|plans?|guidance|outlook|guides?|"
    r"targets? \d|to invest|capex|expansion|new plant|capacity)\b", re.I)
# Not management speaking: price moves, lists, broker and analyst views.
_NOISE = re.compile(
    r"stocks? to (watch|buy)|share price|stock price|shares? (jump|surge|rise|fall|slump|gain|rall)|"
    r"stock analysis|broker|\bbuy\b|\bsell\b|target price|price target|multibagger|top \d|"
    r"\d+ stocks|technical|\bcagr in\b|winners|losers|\brating\b|upgrade|downgrade", re.I)
_SUFFIX = re.compile(r"\b(limited|ltd\.?|india|industries|company|co\.?|corporation|corp\.?)\b", re.I)


def short_name(name: str) -> str:
    """'Lumax Auto Technologies Ltd' -> 'Lumax Auto Technologies' for the search."""
    s = _SUFFIX.sub(" ", name or "")
    return " ".join(s.split()) or name


_GENERIC = {"indian", "india", "national", "shree", "shri", "sri", "bharat", "hindustan", "global", "united",
            "new", "the", "great", "first", "general", "standard", "southern", "western", "eastern", "northern"}


def name_matcher(name: str):
    """Regex a headline must match to be about this company. Short names
    (e.g. 'MPS') must match in capitals; generic first words ('Indian ...')
    need the second word too."""
    words = short_name(name).split()
    if not words:
        return None
    key = " ".join(words[:2]) if words[0].lower() in _GENERIC and len(words) > 1 else words[0]
    if len(key) <= 4:
        return re.compile(r"\b" + re.escape(key.upper()) + r"\b")
    return re.compile(r"\b" + re.escape(key), re.I)


def parse_rss(xml: str, today: date, name: str) -> List[Dict]:
    """[{t, src, url, d}] newest first: management-related headlines that name the company."""
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    match = name_matcher(name)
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
        if (today - d).days > DAYS or not title or title.lower() in seen:
            continue
        if match and not match.search(title):
            continue  # about someone else
        if not _MGMT.search(title) or _NOISE.search(title):
            continue
        seen.add(title.lower())
        out.append({"t": title[:200], "src": src[:60], "url": it.findtext("link") or "", "d": d.isoformat()})
    out.sort(key=lambda x: x["d"], reverse=True)
    return out[:MAX_ITEMS]


def fetch(name: str, today: date, session=None) -> List[Dict]:
    import requests

    q = f'"{short_name(name)}" when:{DAYS}d'
    r = (session or requests).get(RSS.format(q=quote_plus(q)), headers=HEADERS, timeout=20)
    r.raise_for_status()
    return parse_rss(r.text, today, name)


PROMPT = """Below are recent news headlines about Indian listed companies. For each
company, judge only what its management (CEO, MD, CFO, chairman, promoters)
is saying about the business's future, as reported in the headlines:
- tone: "positive" (confident growth, expansion, strong demand, raised targets),
  "negative" (caution, slowdown, cuts, problems) or "neutral" (mixed, or no
  management view in the headlines).
- said: up to 3 short points (max 15 words each) restating management's
  claims in your own words, e.g. "Targets 25% revenue growth in FY27".
  Leave empty if the headlines carry no management view.
- guidedGrowthPct: a revenue growth % a year management targets, if a headline
  states one; else null. A multiple ("2x in 3 years") is not a %: null.
Ignore share-price moves, analyst / broker views and market commentary.

COMPANIES:
{companies}
"""

SCHEMA = {"type": "ARRAY", "items": {
    "type": "OBJECT",
    "properties": {
        "symbol": {"type": "STRING"},
        "tone": {"type": "STRING", "enum": ["positive", "neutral", "negative"]},
        "said": {"type": "ARRAY", "items": {"type": "STRING"}},
        "guidedGrowthPct": {"type": "NUMBER", "nullable": True},
    },
    "required": ["symbol", "tone"],
}}
TONE = {"positive": 1, "neutral": 0, "negative": -1}


def read(companies: List[Dict], api_key: Optional[str] = None) -> Dict[str, Dict]:
    """companies: [{symbol, name, items}] -> {symbol: {tone, said, gg}}."""
    key = api_key or os.environ.get("GEMINI_API_KEY")
    if not key:
        raise QuotaExceeded("GEMINI_API_KEY is not set")
    client = __import__("summarize").make_client(key)
    blocks = [f"- {c['symbol']} ({c['name']}):\n" + "\n".join(f"  [{i['d']}] {i['t']} ({i['src']})" for i in c["items"])
              for c in companies]
    rows, _ = generate_json(client, PROMPT.format(companies="\n\n".join(blocks)), SCHEMA, lite=True)
    wanted = {c["symbol"] for c in companies}
    out = {}
    for r in rows:
        if r.get("symbol") in wanted:
            out[r["symbol"]] = {"tone": TONE.get(r.get("tone"), 0),
                                "said": [s[:120] for s in (r.get("said") or [])[:3]],
                                "gg": r.get("guidedGrowthPct")}
    return out


def view(items: List[Dict], judged: Optional[Dict], today: date) -> Dict:
    """What we store at companies/{sym}.newsView."""
    v = {"date": today.isoformat(), "items": items}
    if judged:
        v.update(judged)
    elif not items:
        v["tone"] = None
    return v
