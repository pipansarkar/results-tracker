"""Smart-money flows: insider (PIT) trades and bulk/block deals, kept as
history for the screener and the ML model.

Sources (free NSE APIs):
- /api/corporates-pit: insider trades. Market-wide queries work for past
  years; recent weeks come back empty, so recent months are also pulled
  per company (rotating through the universe).
- /api/historicalOR/bulk-block-short-deals: bulk and block deals by day
  (at most ~70 rows per request, so one day per request).

Storage: flows/{YYYY-MM} = {"blob": base64(zlib(json([event, ...])))}
event = {"s": symbol, "d": "YYYY-MM-DD", "k": "ins"|"bulk"|"block",
         "w": who, "b": +1 buy / -1 sell, "v": ₹ Cr, "p": 1 if promoter,
         "m": 1 if an open-market trade (insider)}
"""
from __future__ import annotations

import base64
import json
import zlib
from datetime import date, timedelta
from typing import Dict, Iterable, List, Optional

from nse import nse_date, parse_nse_datetime

START = date(2018, 1, 1)

# Well-known individual investors whose bulk/block buys many investors track
# (public exchange disclosures). Matched as upper-case substrings.
WELL_KNOWN = ("ASHISH KACHOLIA", "VIJAY KEDIA", "KEDIA SECURITIES", "MUKUL AGRAWAL", "MUKUL MAHAVIR AGRAWAL",
              "DOLLY KHANNA", "RAJIV KHANNA", "PORINJU", "EQUITY INTELLIGENCE", "SUNIL SINGHANIA",
              "ABAKKUS", "RADHAKISHAN DAMANI", "DERIVE TRADING", "ASHISH DHAWAN", "MADHUSUDAN KELA",
              "RAKESH JHUNJHUNWALA", "REKHA JHUNJHUNWALA", "RARE ENTERPRISES", "NEMISH SHAH", "ENAM",
              "SATPAL KHATTAR", "MOHNISH PABRAI", "DALAL STREET INVESTMENT", "MANISH JAIN", "AKASH BHANSHALI")
INSTITUTION = ("FUND", "MUTUAL", "ASSET MANAGEMENT", "AMC", "INSURANCE", "LIFE", "CAPITAL", "INVESTMENT",
               "PARTNERS", "ADVISORS", "TRUST", "PENSION", "SECURITIES", "SOCIETE", "MORGAN", "GOLDMAN",
               "NOMURA", "CITIGROUP", "BNP", "UBS", "VANGUARD", "GOVERNMENT OF", "MONETARY")
MARKET_MODES = ("market purchase", "market sale", "open market", "on market")


def _f(v) -> Optional[float]:
    try:
        return float(str(v).replace(",", ""))
    except (TypeError, ValueError):
        return None


def _iso(s) -> Optional[str]:
    d = parse_nse_datetime(s or "")
    return d.date().isoformat() if d else None


def kind_of_party(who: str) -> str:
    """'star' (well-known investor), 'inst' (fund/institution) or 'other'."""
    w = (who or "").upper()
    if any(x in w for x in WELL_KNOWN):
        return "star"
    if any(x in w for x in INSTITUTION):
        return "inst"
    return "other"


def trade_side_value(r: Dict):
    """(+1 buy / -1 sell / 0 other, value ₹) of an NSE insider (PIT) row.
    NSE leaves buyValue/sellValue at 0; the real fields are
    tdpTransactionType (Buy/Sell/Pledge...) and secVal."""
    kind = (r.get("tdpTransactionType") or "").strip().lower()
    val = _f(r.get("secVal")) or 0
    buy_v, sell_v = _f(r.get("buyValue")) or 0, _f(r.get("sellValue")) or 0
    if kind.startswith("buy"):
        return 1, val or buy_v
    if kind.startswith("sell"):
        return -1, val or sell_v
    if not kind and (buy_v or sell_v):
        return (1, buy_v) if buy_v >= sell_v else (-1, sell_v)
    return 0, 0


def pit_rows(rows: List[Dict]) -> List[Dict]:
    out = []
    for r in rows:
        side, val = trade_side_value(r)
        if not side or not val:
            continue
        d = _iso(r.get("acqfromDt") or r.get("date") or r.get("intimDt"))
        if not d or not r.get("symbol"):
            continue
        out.append({"s": r["symbol"], "d": d, "k": "ins", "w": (r.get("acqName") or "").strip()[:60],
                    "b": side, "v": round(val / 1e7, 3),
                    "p": 1 if "promoter" in (r.get("personCategory") or "").lower() else 0,
                    "m": 1 if any(m in (r.get("acqMode") or "").lower() for m in MARKET_MODES) else 0})
    return out


def fetch_pit(nse, start: date, end: date, symbol: Optional[str] = None) -> List[Dict]:
    params = {"index": "equities", "from_date": nse_date(start), "to_date": nse_date(end)}
    if symbol:
        params["symbol"] = symbol
    d = nse.get_json("/api/corporates-pit", params)
    return pit_rows(d.get("data", []) if isinstance(d, dict) else d or [])


def fetch_deals(nse, day: date) -> List[Dict]:
    out = []
    for opt, k in (("bulk_deals", "bulk"), ("block_deals", "block")):
        d = nse.get_json("/api/historicalOR/bulk-block-short-deals",
                         {"optionType": opt, "from": nse_date(day), "to": nse_date(day)})
        for r in (d.get("data", []) if isinstance(d, dict) else d or []):
            qty, px = _f(r.get("BD_QTY_TRD")), _f(r.get("BD_TP_WATP"))
            dd = _iso(r.get("BD_DT_DATE"))
            if not (qty and px and dd and r.get("BD_SYMBOL")):
                continue
            out.append({"s": r["BD_SYMBOL"], "d": dd, "k": k, "w": (r.get("BD_CLIENT_NAME") or "").strip()[:60],
                        "b": 1 if (r.get("BD_BUY_SELL") or "").upper().startswith("B") else -1,
                        "v": round(qty * px / 1e7, 3), "p": 0})
    return out


def pack(events: List[Dict]) -> Dict:
    raw = json.dumps(events, separators=(",", ":")).encode()
    return {"blob": base64.b64encode(zlib.compress(raw, 9)).decode(), "n": len(events)}


def unpack(doc: Optional[Dict]) -> List[Dict]:
    if not doc or not doc.get("blob"):
        return []
    return json.loads(zlib.decompress(base64.b64decode(doc["blob"])))


def _key(e: Dict) -> tuple:
    return (e["s"], e["d"], e["k"], e.get("w"), e["b"], e.get("v"))


def merge(existing: List[Dict], new: Iterable[Dict]) -> List[Dict]:
    seen = {_key(e) for e in existing}
    out = list(existing)
    for e in new:
        if _key(e) not in seen:
            seen.add(_key(e))
            out.append(e)
    return out


class Flows:
    """All stored events indexed by symbol, oldest first."""

    def __init__(self, events: Iterable[Dict]):
        self.by: Dict[str, List[Dict]] = {}
        for e in events:
            self.by.setdefault(e["s"], []).append(e)
        for v in self.by.values():
            v.sort(key=lambda e: e["d"])

    @classmethod
    def load(cls, store) -> "Flows":
        ev: List[Dict] = []
        for _, doc in store.list("flows"):
            ev += unpack(doc)
        return cls(ev)

    def signals(self, sym: str, t: str, mcap: Optional[float]) -> Dict:
        """As of t: pb12 promoter open-market net buying, 12 months, % of
        market cap; ib12 other insiders' net buys (count); inst6 / star12
        net bulk+block buying by institutions (6 months) / well-known
        investors (12 months), % of market cap; nstar = well-known buyers."""
        evs = self.by.get(sym)
        if not evs:
            return {}
        d0 = date.fromisoformat(t)
        y1, m6 = (d0 - timedelta(days=365)).isoformat(), (d0 - timedelta(days=182)).isoformat()
        pb = ib = inst = star = 0.0
        stars = set()
        for e in evs:
            if e["d"] > t or e["d"] < y1:
                continue
            if e["k"] == "ins" and e.get("m"):
                if e.get("p"):
                    pb += e["b"] * e["v"]
                else:
                    ib += e["b"]
            elif e["k"] in ("bulk", "block"):
                party = kind_of_party(e.get("w", ""))
                if party == "inst" and e["d"] >= m6:
                    inst += e["b"] * e["v"]
                elif party == "star":
                    star += e["b"] * e["v"]
                    if e["b"] > 0:
                        stars.add(e.get("w"))
        out: Dict = {"ib12": ib}
        if mcap and mcap > 0:
            out.update(pb12=round(pb / mcap * 100, 3), inst6=round(inst / mcap * 100, 3),
                       star12=round(star / mcap * 100, 3))
        if stars:
            out["nstar"] = len(stars)
        return {k: v for k, v in out.items() if v}


# Canonical names for the well-known investors (several spellings in filings).
STAR_NAMES = {
    "ASHISH KACHOLIA": "Ashish Kacholia", "VIJAY KEDIA": "Vijay Kedia", "KEDIA SECURITIES": "Vijay Kedia",
    "MUKUL MAHAVIR AGRAWAL": "Mukul Agrawal", "MUKUL AGRAWAL": "Mukul Agrawal",
    "DOLLY KHANNA": "Dolly Khanna", "RAJIV KHANNA": "Dolly Khanna", "PORINJU": "Porinju Veliyath",
    "EQUITY INTELLIGENCE": "Porinju Veliyath", "SUNIL SINGHANIA": "Sunil Singhania", "ABAKKUS": "Sunil Singhania",
    "RADHAKISHAN DAMANI": "Radhakishan Damani", "DERIVE TRADING": "Radhakishan Damani",
    "ASHISH DHAWAN": "Ashish Dhawan", "MADHUSUDAN KELA": "Madhusudan Kela", "RAKESH JHUNJHUNWALA": "Jhunjhunwala family",
    "REKHA JHUNJHUNWALA": "Jhunjhunwala family", "RARE ENTERPRISES": "Jhunjhunwala family", "NEMISH SHAH": "Nemish Shah",
    "ENAM": "Nemish Shah", "SATPAL KHATTAR": "Satpal Khattar", "MOHNISH PABRAI": "Mohnish Pabrai",
    "DALAL STREET INVESTMENT": "Mohnish Pabrai", "MANISH JAIN": "Manish Jain", "AKASH BHANSHALI": "Akash Bhanshali",
}


def star_name(who: str) -> Optional[str]:
    w = (who or "").upper()
    return next((v for k, v in STAR_NAMES.items() if k in w), None)


def superstars(fl: "Flows", since: str) -> List[Dict]:
    """Per well-known investor: stocks bought / sold through bulk and block
    deals since `since` (net ₹ Cr, last date), most active first."""
    per: Dict[str, Dict[str, Dict]] = {}
    for sym, evs in fl.by.items():
        for e in evs:
            if e["k"] not in ("bulk", "block") or e["d"] < since:
                continue
            name = star_name(e.get("w", ""))
            if not name:
                continue
            x = per.setdefault(name, {}).setdefault(sym, {"s": sym, "net": 0.0, "last": e["d"], "deals": 0})
            x["net"] += e["b"] * e["v"]
            x["deals"] += 1
            x["last"] = max(x["last"], e["d"])
    out = []
    for name, stocks in per.items():
        items = sorted(stocks.values(), key=lambda x: x["last"], reverse=True)
        for x in items:
            x["net"] = round(x["net"], 2)
        out.append({"name": name, "buys": [x for x in items if x["net"] > 0][:25],
                    "sells": [x for x in items if x["net"] < 0][:15],
                    "deals": sum(x["deals"] for x in items), "last": items[0]["last"] if items else None})
    return sorted(out, key=lambda x: (x["last"] or "", x["deals"]), reverse=True)
