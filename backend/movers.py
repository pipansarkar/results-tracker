"""Today's biggest gainers and losers, each with a clear reason.

The reason comes only from facts the pipeline already has or fetches for the
stock: results filed in the last couple of days, its concall, NSE filings,
bulk/block and insider deals, an ex-dividend / split date, news headlines
(Google News RSS, headlines only), how its sector and the market moved, and
how heavy the trading was. Gemini Flash-Lite turns those facts into one or
two plain sentences; it is told never to add anything that isn't in them,
and to say so when nothing explains the move. If Gemini is unavailable a
rule-based reason is used instead.

Stored at meta/movers = {"days": [day, ...]} (latest first, 5 trading days).
day = {"date", "mkt": {"n50", "sc250", "median"}, "up": [item], "down": [item],
       "bigUp": [...], "bigDown": [...]}
item = {"s", "n", "ch", "p", "tv" ₹ Cr traded, "vx" x usual trading, "mc",
        "sec", "secCh", "reason", "tag", "conf", "src": [{"t", "url"}]}
"""
from __future__ import annotations

import os
import re
import statistics
import xml.etree.ElementTree as ET
from datetime import date, datetime, timedelta
from email.utils import parsedate_to_datetime
from typing import Dict, List, Optional, Tuple
from urllib.parse import quote_plus

TOP = 10
MIN_TRADED_LAKH = 100  # ₹1 Cr traded today: drop a handful of shares moving a tiny stock
BIG_MCAP = 10000  # ₹ Cr: the "large & mid" list
KEEP_DAYS = 5
BATCH = 10
NEWS_DAYS = 2
TAGS = ["results", "concall", "order", "deal", "filing", "news", "corporate_action", "sector", "market", "unclear"]


# ------------------------------------------------------------------ choose

def changes(day: Dict[str, list], universe: Dict[str, Dict], mcap: Dict[str, float]) -> Dict[str, Dict]:
    """{sym: {ch, p, tv, mc}} for universe stocks with a previous close."""
    out = {}
    for sym, row in day.items():
        if sym not in universe or len(row) < 3:
            continue
        close, value, prev = row[0], row[1], row[2]
        if not prev or prev <= 0 or not close:
            continue
        if abs(close / prev - 1) >= 0.3 and _split_like(close / prev):
            continue  # a bonus / split the previous close wasn't adjusted for, not a real move
        out[sym] = {"ch": round((close / prev - 1) * 100, 2), "p": close, "tvl": value, "mc": mcap.get(sym)}
    return out


def _split_like(r: float) -> bool:
    import prices as px

    return px._clean_ratio(r) or px._clean_ratio(1 / r)


def top(ch: Dict[str, Dict], n: int = TOP, big: bool = False) -> Tuple[List[str], List[str]]:
    ok = [s for s, c in ch.items() if (c["tvl"] or 0) >= MIN_TRADED_LAKH
          and (not big or (c.get("mc") or 0) >= BIG_MCAP)]
    ok.sort(key=lambda s: ch[s]["ch"])
    down = [s for s in ok[:n] if ch[s]["ch"] < 0]
    up = [s for s in reversed(ok[-n:]) if ch[s]["ch"] > 0]
    return up, down


def sector_moves(ch: Dict[str, Dict], sector_of: Dict[str, str]) -> Dict[str, Tuple[float, int]]:
    """{sector: (median % change, stocks)} over liquid stocks."""
    by: Dict[str, List[float]] = {}
    for s, c in ch.items():
        if sector_of.get(s) and (c["tvl"] or 0) >= MIN_TRADED_LAKH / 4:
            by.setdefault(sector_of[s], []).append(c["ch"])
    return {k: (round(statistics.median(v), 2), len(v)) for k, v in by.items() if len(v) >= 4}


def volume_multiple(vals: List[float]) -> Optional[float]:
    """Today's traded value vs the median of the 20 trading days before it."""
    if len(vals) < 6 or not vals[-1]:
        return None
    base = [v for v in vals[-21:-1] if v]
    if not base:
        return None
    m = statistics.median(base)
    return round(vals[-1] / m, 1) if m else None


# ------------------------------------------------------------------ facts

def _yoy(quarters: List[Dict], key: str) -> Optional[float]:
    if not quarters:
        return None
    q = quarters[0]
    try:
        end = date.fromisoformat(q["endDate"])
    except (KeyError, TypeError, ValueError):
        return None
    for old in quarters[1:]:
        try:
            if abs((end - date.fromisoformat(old["endDate"])).days - 365) <= 20:
                a, b = q.get(key), old.get(key)
                if a is not None and b and b > 0:
                    return round((a / b - 1) * 100)
                return None
        except (KeyError, TypeError, ValueError):
            continue
    return None


def facts(sym: str, c: Dict, company: Dict, *, trade_date: str, since: str, news: List[Dict],
          deals: List[Dict], headlines: List[Dict], sector: str, sector_move: Optional[Tuple[float, int]],
          mkt: Dict, vx: Optional[float]) -> Tuple[List[str], List[Dict]]:
    """(fact lines, sources) about one stock's move today. `since` = the
    previous trading day: news from then on can explain today's move."""
    lines = [f"Price {c['ch']:+.1f}% today to ₹{c['p']:,}" +
             (f"; traded {vx:g}x its usual daily value" if vx else "")]
    src: List[Dict] = []
    qs = company.get("quarters") or []
    if qs and (qs[0].get("filedAt") or "")[:10] >= since:
        q = qs[0]
        bits = [f"Quarterly results ({q.get('period', '')}) filed {q['filedAt'][:10]}"]
        for key, label in (("revenue", "sales"), ("ebitda", "EBITDA"), ("netProfit", "net profit")):
            g = _yoy(qs, key)
            if g is not None:
                bits.append(f"{label} {g:+d}% YoY")
        if q.get("netProfit") is not None and q["netProfit"] < 0:
            bits.append("a net loss")
        if q.get("exceptional"):
            bits.append(f"exceptional item ₹{q['exceptional']:,.0f} Cr")
        lines.append(", ".join(bits))
    ci = company.get("callInfo") or {}
    if (ci.get("date") or "") >= since:
        tone = {1: "positive", 0: "neutral", -1: "negative"}.get(ci.get("tone"), "")
        lines.append(f"Concall / investor meet on {ci['date']}" + (f", management tone {tone}" if tone else ""))
        cn = company.get("callNumbers") or {}
        for k, label in (("orderBookCr", "order book ₹{:,.0f} Cr"), ("capexCr", "capex plan ₹{:,.0f} Cr"),
                         ("revenueTargetCr", "revenue target ₹{:,.0f} Cr")):
            if cn.get(k):
                lines.append("From the call: " + label.format(cn[k]))
    for a in company.get("corpActions") or []:
        if a.get("exDate") == trade_date:
            lines.append(f"Ex-date today: {a.get('subject', '')} (price adjusts down by the payout)")
    for i in news:
        if since <= (i.get("date") or "")[:10] <= trade_date:
            t = i.get("title") or ""
            body = (i.get("text") or "")[:220]
            lines.append(f"NSE filing {i['date'][:10]}: {t}" + (f" - {body}" if body else "") +
                         (f" [flag: {i['flag']}]" if i.get("flag") else ""))
            if i.get("url") and len(src) < 4:
                src.append({"t": t[:80], "url": i["url"]})
    for e in deals:
        if since <= e.get("d", "") <= trade_date:
            kind = {"bulk": "Bulk deal", "block": "Block deal", "ins": "Insider trade"}.get(e.get("k"), "Deal")
            side = "bought" if e.get("b", 0) > 0 else "sold"
            who = (e.get("w") or "").title()[:60]
            lines.append(f"{kind} {e['d']}: {who} {side}" + (f" ₹{e['v']:g} Cr" if e.get("v") else "") +
                         (" (promoter)" if e.get("p") else ""))
    for h in headlines:
        if h.get("d", "") > trade_date:
            continue
        lines.append(f"Headline {h['d']}: {h['t']} ({h.get('src', '')})")
        if h.get("url") and len(src) < 4:
            src.append({"t": h["t"][:80], "url": h["url"]})
    if sector and sector_move:
        lines.append(f"Sector {sector}: median stock {sector_move[0]:+.1f}% today ({sector_move[1]} stocks)")
    if mkt.get("n50") is not None:
        lines.append(f"Market: Nifty 50 {mkt['n50']:+.1f}%" +
                     (f", Smallcap 250 {mkt['sc250']:+.1f}%" if mkt.get("sc250") is not None else ""))
    return lines, src


# ------------------------------------------------------------------ headlines

RSS = "https://news.google.com/rss/search?q={q}&hl=en-IN&gl=IN&ceid=IN:en"
HEADERS = {"User-Agent": "Mozilla/5.0 (compatible; results-tracker/1.0)"}
_LISTS = re.compile(r"stocks? to (watch|buy)|top \d+|\d+ stocks|gainers|losers|buzzing|sensex|nifty (today|live)",
                    re.I)


def parse_headlines(xml: str, today: date, name: str, days: int = NEWS_DAYS) -> List[Dict]:
    """[{t, src, url, d}] naming the company in the last `days` days, newest first."""
    import headlines as hl

    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    match = hl.name_matcher(name)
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
        if not title or (today - d).days > days or title.lower() in seen:
            continue
        if (match and not match.search(title)) or _LISTS.search(title):
            continue  # someone else, or a market round-up
        seen.add(title.lower())
        out.append({"t": title[:200], "src": src[:60], "url": it.findtext("link") or "", "d": d.isoformat()})
    out.sort(key=lambda x: x["d"], reverse=True)
    return out[:6]


def fetch_headlines(name: str, today: date, session=None) -> List[Dict]:
    import headlines as hl
    import requests

    q = f'"{hl.short_name(name)}" when:{NEWS_DAYS + 1}d'
    r = (session or requests).get(RSS.format(q=quote_plus(q)), headers=HEADERS, timeout=20)
    r.raise_for_status()
    return parse_headlines(r.text, today, name)


# ------------------------------------------------------------------ reasons

PROMPT = """Explain why each Indian stock below moved sharply today, for a retail
investor. Use ONLY the facts listed under each stock; never add news, numbers
or causes that are not there, and never guess.
- reason: 1-2 short plain-English sentences (max 35 words) naming the cause and
  its key number, e.g. "Q3 profit rose 62% YoY on 28% higher sales; results
  came out yesterday evening." Do not just restate the price change.
- A headline that only says the shares rose or fell is not a cause; use the
  cause it names, if any. Never quote a price % from a headline (it is often
  intraday); the day's move is the "Price" fact.
- Routine filings are not causes: trading window closure, newspaper
  publication, intimation of a meeting / AGM / EGM / voting results,
  compliance certificates, change of address, loss of share certificates.
- If nothing company-specific explains it but its sector or the market moved
  the same way, say it moved with its sector / the market (give the %).
- Otherwise say plainly: "No clear reason in filings or news" and add what is
  known (e.g. unusually heavy trading).
- tag: the main cause: results, concall, order (order win / contract), deal
  (bulk/block/insider trade), filing (other NSE filing), news, corporate_action
  (ex-dividend / split / bonus), sector, market, unclear.
- confidence: high when a fact directly explains the move, medium when it is
  likely, low when unclear.

STOCKS:
{stocks}
"""

SCHEMA = {"type": "ARRAY", "items": {
    "type": "OBJECT",
    "properties": {
        "symbol": {"type": "STRING"},
        "reason": {"type": "STRING"},
        "tag": {"type": "STRING", "enum": TAGS},
        "confidence": {"type": "STRING", "enum": ["high", "medium", "low"]},
    },
    "required": ["symbol", "reason", "tag", "confidence"],
}}


def explain(stocks: List[Dict], api_key: Optional[str] = None) -> Dict[str, Dict]:
    """stocks: [{symbol, name, facts}] -> {symbol: {reason, tag, conf}}."""
    from summarize import QuotaExceeded, generate_json, make_client

    key = api_key or os.environ.get("GEMINI_API_KEY")
    if not key:
        raise QuotaExceeded("GEMINI_API_KEY is not set")
    blocks = [f"- {s['symbol']} ({s['name']}):\n" + "\n".join(f"  * {f}" for f in s["facts"]) for s in stocks]
    rows, _ = generate_json(make_client(key), PROMPT.format(stocks="\n\n".join(blocks)), SCHEMA, lite=True)
    wanted = {s["symbol"] for s in stocks}
    return {r["symbol"]: {"reason": (r.get("reason") or "").strip()[:300], "tag": r.get("tag", "unclear"),
                          "conf": r.get("confidence", "low")}
            for r in rows if r.get("symbol") in wanted and r.get("reason")}


def rule_reason(lines: List[str], ch: float) -> Dict:
    """Fallback when Gemini is unavailable: the strongest fact, as is."""
    def find(prefix):
        return next((l for l in lines if l.startswith(prefix)), None)

    for prefix, tag in (("Quarterly results", "results"), ("Ex-date today", "corporate_action"),
                        ("Concall", "concall"), ("Bulk deal", "deal"), ("Block deal", "deal"),
                        ("Insider trade", "deal"), ("NSE filing", "filing"), ("Headline", "news")):
        f = find(prefix)
        if f:
            return {"reason": f + ".", "tag": tag, "conf": "medium" if tag != "news" else "low"}
    sec = find("Sector ")
    if sec:
        m = re.search(r"([+-]\d+(?:\.\d+)?)%", sec)
        if m and float(m.group(1)) * ch > 0 and abs(float(m.group(1))) >= 1:
            return {"reason": f"No company news found; it moved with its sector ({sec.split(':')[0][7:]} "
                              f"{float(m.group(1)):+.1f}% today).", "tag": "sector", "conf": "low"}
    return {"reason": "No clear reason in filings or news today.", "tag": "unclear", "conf": "low"}


def item(sym: str, c: Dict, name: str, sector: str, sector_move, vx, why: Dict, src: List[Dict]) -> Dict:
    out = {"s": sym, "n": name, "ch": c["ch"], "p": c["p"], "tv": round((c["tvl"] or 0) / 100, 1),
           "vx": vx, "mc": round(c["mc"]) if c.get("mc") else None, "sec": sector or None,
           "secCh": sector_move[0] if sector_move else None, **why, "src": src[:3]}
    return {k: v for k, v in out.items() if v is not None}


def add_day(doc: Dict, day: Dict) -> Dict:
    days = [d for d in (doc or {}).get("days", []) if d.get("date") != day["date"]]
    days = sorted([day] + days, key=lambda d: d["date"], reverse=True)[:KEEP_DAYS]
    return trim({"days": days})


# ------------------------------------------------------------------ more

EXPLAIN_MIN = 3.0  # % move: every such stock gets a reason (for "your stocks today")
EXPLAIN_MIN_LAKH = 25  # ₹25 lakh traded
PUSH_MIN = 5.0  # % move that triggers an alert to holders / followers
VOL_SPIKE = 5.0  # x usual traded value
KEEP_DETAIL = 2  # days that keep every stock's change and reason


def to_explain(ch: Dict[str, Dict], first: List[str], unusual_syms: List[str]) -> List[str]:
    """Stocks still to explain after the top lists, biggest moves first."""
    done = set(first)
    rest = [s for s, c in ch.items() if s not in done and abs(c["ch"]) >= EXPLAIN_MIN
            and (c["tvl"] or 0) >= EXPLAIN_MIN_LAKH]
    rest.sort(key=lambda s: -abs(ch[s]["ch"]))
    return list(dict.fromkeys([s for s in unusual_syms if s not in done] + rest))


def high_52w(closes: List[float]) -> bool:
    """Today's close is the highest of the past year (needs ~10 months of data)."""
    if len(closes) < 200:
        return False
    return closes[-1] >= max(closes[-251:-1]) * 0.999


def unusual(ch: Dict[str, Dict], vx: Dict[str, float], hi: set, rows: Dict[str, Dict],
            names: Dict[str, str]) -> List[Dict]:
    """Heavy trading (5x+ usual value, ₹1 Cr+) or a new 52-week high, with growth."""
    out = []
    for s, c in ch.items():
        v = vx.get(s)
        spike = v is not None and v >= VOL_SPIKE and (c["tvl"] or 0) >= MIN_TRADED_LAKH
        if not spike and s not in hi:
            continue
        r = rows.get(s) or {}
        it = {"s": s, "n": names.get(s, s), "ch": c["ch"], "p": c["p"], "tv": round((c["tvl"] or 0) / 100, 1),
              "vx": v, "hi": 1 if s in hi else None, "rg": r.get("rg"), "rgt": r.get("rgt"),
              "mc": round(c["mc"]) if c.get("mc") else None}
        out.append({k: x for k, x in it.items() if x is not None})
    out.sort(key=lambda x: (-(x.get("vx") or 0), -x["ch"]))
    return out[:60]


def short(why: Dict, vx: Optional[float]) -> Dict:
    out = {"reason": why.get("reason"), "tag": why.get("tag"), "conf": why.get("conf"), "vx": vx}
    return {k: v for k, v in out.items() if v is not None}


def trim(doc: Dict) -> Dict:
    """Only the latest days keep every stock's change and reason (doc size)."""
    for i, d in enumerate(doc.get("days", [])):
        if i >= KEEP_DETAIL:
            d.pop("chg", None)
            d.pop("all", None)
    return doc


def push_text(name: str, c: Dict, vx: Optional[float], reason: str) -> Optional[Tuple[str, str]]:
    """(title, body) of an alert for this move, or None if it isn't big enough."""
    if abs(c["ch"]) >= PUSH_MIN and (c["tvl"] or 0) >= EXPLAIN_MIN_LAKH:
        return f"{name} {'up' if c['ch'] > 0 else 'down'} {abs(c['ch']):.1f}% today", reason
    if vx and vx >= VOL_SPIKE and (c["tvl"] or 0) >= MIN_TRADED_LAKH:
        return f"{name}: heavy trading ({vx:.0f}x usual), {c['ch']:+.1f}%", reason
    return None
