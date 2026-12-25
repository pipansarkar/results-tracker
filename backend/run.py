"""Results & concall pipeline. Runs on GitHub Actions every 30 minutes and is
fully automatic. Every run:

  1. refreshes the list of all NSE stocks (weekly)
  2. picks up new quarterly results (last 2 days)
  3. backfills ~3 years of history for a batch of stocks not done yet
     (Nifty 500 first), so the whole market fills in over the first days
  4. updates the calendar: board meetings (past 60 / next 45 days), concall
     and investor-conference intimations, plus a slowly moving look-back that
     walks older announcements so past concalls fill in too
  5. summarises queued concall transcripts with Gemini (free tier)
  6. sends FCM topic pushes

Examples:
  python run.py --dry-run --symbols TCS,INFY     # writes JSON to ./out
  python run.py                                  # live: Firestore + push
  python run.py --morning                        # "today" alerts
"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
import logging
import os
import re
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Dict, List, Optional, Tuple

sys.path.insert(0, str(Path(__file__).parent))

import announcements as ann  # noqa: E402
import deals as dl  # noqa: E402
import extract  # noqa: E402
import ipo  # noqa: E402
import ownership  # noqa: E402
import redflags  # noqa: E402
import guidance as gd  # noqa: E402
from notify import Notifier  # noqa: E402
from nse import NseClient, parse_nse_datetime  # noqa: E402
from store import FirestoreStore, LocalStore, Store  # noqa: E402
from xbrl import merge_quarters, parse_xbrl, pct_change, quarter_label  # noqa: E402
from metrics import long_run as metrics_long_run  # noqa: E402

log = logging.getLogger("pipeline")
IST = timezone(timedelta(hours=5, minutes=30))
HERE = Path(__file__).parent
UNIVERSE_CSV = HERE / "companies.csv"
STATE = "pipeline_state/main"


def pack_state(state: Dict) -> Dict:
    """The state has thousands of keys; Firestore indexes every field (limit
    40,000 per document). Store it as one compressed, unindexed-in-effect blob."""
    import base64
    import zlib
    raw = json.dumps(state, separators=(",", ":"), default=str).encode()
    return {"format": 2, "lastRun": state.get("lastRun"),
            "blob": base64.b64encode(zlib.compress(raw, 9)).decode()}


def unpack_state(doc: Optional[Dict]) -> Dict:
    if not doc:
        return {}
    if doc.get("format") == 2 and doc.get("blob"):
        import base64
        import zlib
        return json.loads(zlib.decompress(base64.b64decode(doc["blob"])))
    return doc  # old format: plain fields
SCHEMA = 5  # bump to re-parse all filings (5 = + BS/cash-flow detail, filing time, price reaction, shareholding)
MAX_PROCESSED = 15000
STATE_MAX_BYTES = 900_000  # Firestore's limit is 1 MiB per document

CAL_PAST_DAYS = 60        # calendar keeps / back-fills this many past days
CAL_FUTURE_DAYS = 45
UNIVERSE_REFRESH_DAYS = 7
# Track every NSE company with market cap of at least MIN_MCAP ₹ crore
# (refreshed weekly). TOP_N > 0 additionally caps the count.
MIN_MCAP = float(os.environ.get("MIN_MCAP", "100"))
TOP_N = int(os.environ.get("TOP_N", "0"))
ML_EXTRA_MCAP = float(os.environ.get("ML_EXTRA_MCAP", "20"))
# Every scheduled run spends up to this long loading history for stocks that
# don't have it yet, until the whole market is done. Fully automatic.
BACKFILL_MINUTES = float(os.environ.get("BACKFILL_MINUTES", "12"))
HISTORY_DAYS_PER_RUN = int(os.environ.get("HISTORY_DAYS_PER_RUN", "2"))
# Concall summaries: time budget per run (backlog uses Flash-Lite) and how
# many past quarters of earnings calls to keep per company.
TRANSCRIPT_DAYS = int(os.environ.get("TRANSCRIPT_DAYS", "400"))   # ~last 4 quarters
MAX_CALLS = int(os.environ.get("MAX_CALLS", "4"))                   # latest concalls summarised per company
MAX_DOCS = 0          # investor presentations / press releases are not summarised...
DOC_FALLBACK = 1      # ...except the latest of each for companies with no recent concall
NO_CALL_DAYS = 200
SUMMARY_VERSION = 3
QA_VERSION = 1
# Firestore free plan: 20k writes / 50k reads a day. Catch-up work stops at
# the soft limits so live results, deals and alerts always have room.
WRITE_SOFT = int(os.environ.get("WRITE_SOFT", "12000"))
READ_SOFT = int(os.environ.get("READ_SOFT", "35000"))   # bump to regenerate all summaries in a new format
# Hard stop: the app's users share the 50,000 free reads a day, so the pipeline
# never goes past this; the rest is kept for people using the app.
READ_HARD = int(os.environ.get("READ_HARD", "42000"))
ENRICH_VERSION = 3    # bump to re-run per-company enrichment (calls, docs, dividends)
SUMMARY_MINUTES = float(os.environ.get("SUMMARY_MINUTES", "12"))


def _cap_class(rank: int) -> str:
    """SEBI/AMFI-style buckets by market-cap rank: 1-100 large, 101-250 mid,
    251-500 small, 501+ micro."""
    return "large" if rank <= 100 else "mid" if rank <= 250 else "small" if rank <= 500 else "micro"


DOC_KINDS = ("presentation", "press_release", "interview")
_INTERVIEW = re.compile(r"\binterview\b|\bpodcast\b|media interaction|interaction with (the )?media|fireside chat")


def _doc_kind(desc: str, text: str) -> Optional[str]:
    blob = f"{desc} {text}".lower()
    if _INTERVIEW.search(blob):
        return "interview"   # management on TV / in print / on a podcast, filed with NSE
    if "investor presentation" in blob:
        return "presentation"
    if desc.strip().lower() == "press release" or "press release" in (desc or "").lower():
        return "press_release"
    return None


def _pkey(label: str):
    """Sort key for quarter labels: Q2FY27 -> (27, 2)."""
    try:
        return (int(label[4:]), int(label[1]))
    except (ValueError, IndexError):
        return (0, 0)


def now_ist() -> datetime:
    return datetime.now(IST)


def week_id(d: date) -> str:
    """Calendar docs are one per week, keyed by the Monday: calendar/2026-11-16."""
    return (d - timedelta(days=d.weekday())).isoformat()


def load_csv_universe() -> Dict[str, Dict[str, str]]:
    with open(UNIVERSE_CSV, newline="", encoding="utf-8") as f:
        return {r["symbol"]: dict(r, n500="1") for r in csv.DictReader(f)}


def _hash(obj) -> str:
    return hashlib.sha1(json.dumps(obj, sort_keys=True, default=str).encode()).hexdigest()[:16]


class Pipeline:
    def __init__(self, store: Store, nse: NseClient, notifier: Notifier,
                 universe: Dict[str, Dict[str, str]], max_summaries: int):
        self.store = store
        self.read_by_step: Dict[str, int] = {}
        _profile_reads(store, self.read_by_step)
        self._guard_reads()
        self.nse = nse
        self.notify = notifier
        self.universe = universe
        self.max_summaries = max_summaries
        self.state = unpack_state(store.get(STATE))
        if self.state.get("schema") != SCHEMA:
            # New fields: reload history for every stock once.
            self.state["processed"] = [k for k in self.state.get("processed", []) if not k.startswith("res:")]
            self.state["backfilled"] = []
            self.state["schema"] = SCHEMA
        if self.state.get("trReset") != 1:
            # Transcripts dropped while the Gemini model was unavailable:
            # forget them so the announcement history walk queues them again
            # (existing summaries are skipped, so nothing is redone).
            self.state["processed"] = [k for k in self.state.get("processed", []) if not k.startswith("tr:")]
            self.state["historyCursor"] = None
            self.state["trReset"] = 1
        self.processed = Processed(self.state.get("processed", []))
        self.queue: List[Dict] = []  # legacy; transcripts now live in transcripts/{sym}
        self.backfilled = set(self.state.get("backfilled", []))
        self.today = now_ist().date()
        # Calendar events collected during this run, keyed by week id.
        self._cal: Dict[str, List[Dict]] = {}
        # Company announcements (news) collected during this run, by symbol.
        self._news: Dict[str, List[Dict]] = {}
        # Transcripts found this run, per symbol (merged into transcripts/{sym}).
        self._new_transcripts: Dict[str, List[Dict]] = {}
        self._orders: List[Dict] = []
        # Deals, ownership changes and red flags per symbol (activity/{sym}).
        self._activity: Dict[str, List[Dict]] = {}
        self._market_deals: List[Dict] = []
        # Daily NSE closing prices, cached per date for this run.
        self._bhav: Dict[str, Optional[Dict[str, float]]] = {}
        self._base = (store.reads, store.writes)
        self.counters = self.state.setdefault("counters", {}).setdefault(self.today.isoformat(), {})
        for d in [d for d in self.state["counters"] if d < (self.today - timedelta(days=3)).isoformat()]:
            del self.state["counters"][d]

    # ----------------------------------------------------------------- state

    # ------------------------------------------------------- daily quota

    @staticmethod
    def quota_day() -> str:
        """Firestore's daily quota resets at midnight US Pacific (~13:30 IST)."""
        return (datetime.now(timezone.utc) - timedelta(hours=8)).date().isoformat()

    def _usage(self) -> Dict[str, int]:
        u = self.state.setdefault("quota", {})
        if u.get("day") != self.quota_day():
            u.clear()
            u.update(day=self.quota_day(), reads=0, writes=0)
        return u

    def used(self) -> Tuple[int, int]:
        """(reads, writes) used today so far, including this run."""
        u = self._usage()
        return u["reads"] + self.store.reads - self._base[0], u["writes"] + self.store.writes - self._base[1]

    def _guard_reads(self) -> None:
        """Stop the run (cleanly, progress saved) once the day's reads reach
        READ_HARD, so the app's users always have reads left."""
        get, lst = self.store.get, self.store.list

        def check():
            if getattr(self, "_base", None) is not None and self.used()[0] >= READ_HARD:
                raise ReadCap(f"{READ_HARD} reads used today; stopping to keep reads for the app")

        def g(*a, **k):
            check()
            return get(*a, **k)

        def l(*a, **k):
            check()
            return lst(*a, **k)
        self.store.get, self.store.list = g, l

    def budget_ok(self, what: str, write_limit: int = WRITE_SOFT, read_limit: int = READ_SOFT) -> bool:
        """False once today's usage passes the soft limit: catch-up work
        (history, enrichment, profiles) waits; live updates keep running."""
        r, w = self.used()
        if w >= write_limit or r >= read_limit:
            log.info("skipping %s today: %d reads / %d writes used (free quota)", what, r, w)
            return False
        return True

    def save_state(self) -> None:
        r, w = self.used()
        u = self._usage()
        u["reads"], u["writes"] = r, w + 1
        self._base = (self.store.reads, self.store.writes + 1)
        self.state["processed"] = self.processed.dump(MAX_PROCESSED)

        self.state["backfilled"] = sorted(self.backfilled)
        self.state["lastRun"] = now_ist().isoformat()
        packed = pack_state(self.state)
        if len(packed["blob"]) > STATE_MAX_BYTES:
            # Never fail a save: drop the most expendable history first.
            log.warning("state is %d KB; trimming old entries", len(packed["blob"]) // 1024)
            snaps = self.state.get("gsHist", {})
            for d in sorted(snaps)[:-2]:
                del snaps[d]
            self.state["processed"] = self.processed.dump(MAX_PROCESSED // 2)
            self.state["newsSeen"] = {}
            packed = pack_state(self.state)
        log.info("state saved: %d KB compressed", len(packed["blob"]) // 1024)
        self.store.set(STATE, packed)

    # -------------------------------------------------------------- universe

    def refresh_universe(self, force: bool = False) -> None:
        """Weekly: every NSE company with market cap ≥ MIN_MCAP (₹100 Cr by
        default), with names, sectors and the Nifty 500 flag. Automatic."""
        last = self.state.get("universeRefreshed")
        fresh = last and date.fromisoformat(last) > self.today - timedelta(days=UNIVERSE_REFRESH_DAYS)
        rule = f"{MIN_MCAP}/{TOP_N}/cap1/ml{ML_EXTRA_MCAP}/sme"
        if not force and fresh and self.state.get("universeRule") == rule:
            return
        try:
            eq = {r["symbol"]: r for r in self.nse.all_equities()}
            n500 = {r["symbol"]: r for r in self.nse.nifty500()}
            caps = self.nse.market_caps()
        except Exception as e:
            log.warning("universe refresh failed, keeping current list: %s", e)
            return
        ranked = sorted((s for s in caps if s in eq and caps[s] >= MIN_MCAP), key=lambda s: -caps[s])
        # Smaller listed stocks: history only, so the ML model also sees
        # companies that fell below the universe minimum.
        self.state["mlExtra"] = sorted((s for s in caps if s in eq and ML_EXTRA_MCAP <= caps[s] < MIN_MCAP),
                                       key=lambda s: -caps[s])
        if TOP_N > 0:
            ranked = ranked[:TOP_N]
        if len(ranked) < 500:  # sanity check before replacing
            log.warning("universe refresh: only %d ranked stocks, keeping current list", len(ranked))
            return
        uni = {}
        for rank, s in enumerate(ranked, 1):
            extra = n500.get(s, {})
            uni[s] = {"symbol": s, "name": extra.get("name") or eq[s]["name"],
                      "sector": extra.get("sector") or self.state.get("aiSectors", {}).get(s, ""),
                      "n500": "1" if s in n500 else "",
                      "mcap": round(caps[s]), "cap": _cap_class(rank),
                      **({"sme": "1"} if eq[s].get("sme") else {})}
        self.universe = uni
        self.state["universeRefreshed"] = self.today.isoformat()
        self.state["universeRule"] = rule
        # Only the tracked universe matters for history loading.
        self.backfilled &= set(uni)
        log.info("universe: %d companies with market cap ≥ ₹%.0f Cr, %d in Nifty 500, %d on NSE SME",
                 len(uni), MIN_MCAP, sum(1 for s in uni if uni[s]["n500"]), sum(1 for s in uni if uni[s].get("sme")))

    def sync_company_list(self) -> None:
        items = [{"symbol": s, "name": r["name"], "sector": r.get("sector", ""),
                  **({"n500": True} if r.get("n500") else {}),
                  **({"mcap": r["mcap"]} if r.get("mcap") else {}),
                  **({"cap": r["cap"]} if r.get("cap") else {}),
                  **({"sme": True} if r.get("sme") else {})}
                 for s, r in sorted(self.universe.items())]
        h = _hash(items)
        if self.state.get("universeHash") != h:
            self.store.set("meta/companies", {"items": items, "updatedAt": now_ist().isoformat()})
            self.state["universeHash"] = h
            log.info("wrote meta/companies (%d companies)", len(items))

    # --------------------------------------------------------------- results

    def process_results(self, days: int) -> None:
        filings = self.nse.financial_results(self.today - timedelta(days=days), self.today)
        log.info("%d new result filings to check", len(filings))
        self._process_filings(filings, announce=True)
        # A company that just reported should never show a single quarter:
        # load its history right away if that hasn't happened yet.
        fresh = sorted({f.get("symbol") for f in filings
                        if f.get("symbol") in self.universe and f.get("symbol") not in self.backfilled})
        if fresh:
            self.backfill(fresh)

    def backfill(self, symbols: Optional[List[str]] = None, minutes: float = BACKFILL_MINUTES,
                 refresh_ratios_every: int = 0) -> None:
        """~3 years of results + shareholding history for stocks that don't
        have it yet, Nifty 500 first, for up to `minutes` per run."""
        import time as _t
        deadline = _t.time() + minutes * 60
        if symbols is None:
            todo = [s for s in self.universe if s not in self.backfilled]
            todo.sort(key=lambda s: -float(self.universe[s].get("mcap") or 0))
            symbols = todo
        done = 0
        for s in symbols:
            if _t.time() > deadline:
                break
            done += 1
            try:
                filings = self.nse.financial_results(symbol=s, include_legacy=True)
            except Exception as e:
                log.warning("history for %s failed: %s", s, e)
                continue
            self._process_filings(self._one_per_quarter(filings), announce=False)
            try:
                hist = ownership.history(self.nse, s)
                if hist:
                    self.store.set(f"companies/{s}", {"holding": hist}, merge=True)
            except Exception as e:
                log.warning("shareholding for %s failed: %s", s, e)
            self.enrich(s)
            self.backfilled.add(s)
            if len(self.backfilled) % 25 == 0:
                self.save_state()  # long backfills never lose progress
            if refresh_ratios_every and len(self.backfilled) % refresh_ratios_every == 0:
                try:
                    self.process_screener(force=True)
                except Exception as e:
                    log.warning("screener refresh failed: %s", e)
        if done:
            log.info("backfilled %d stocks (%d/%d done)", done, len(self.backfilled), len(self.universe))

    @staticmethod
    def _one_per_quarter(filings: List[Dict], keep: int = 12) -> List[Dict]:
        """Per quarter end keep one filing: consolidated preferred, latest filed."""
        best: Dict[date, Dict] = {}
        for f in filings:
            if not (f.get("xbrl") or "").lower().endswith(".xml"):
                continue
            qe = parse_nse_datetime(f.get("quarterEnd"))
            if not qe:
                continue
            key = qe.date()
            rank = (bool(f.get("consolidated")), parse_nse_datetime(f.get("filingDate")) or datetime.min)
            cur = best.get(key)
            if cur is None or rank > cur[0]:
                best[key] = (rank, f)
        chosen = sorted(best.items(), reverse=True)[:keep]
        return [f for _, (_, f) in chosen]

    def _process_filings(self, filings: List[Dict], announce: bool) -> None:
        # Oldest day first so revisions win; within a day consolidated first,
        # so the feed and push use consolidated numbers.
        def order(f):
            dt = parse_nse_datetime(f.get("filingDate")) or datetime.min
            return (dt.date(), not f.get("consolidated"), dt)

        for f in sorted(filings, key=order):
            sym = f.get("symbol")
            url = f.get("xbrl") or ""
            if sym not in self.universe or not url.lower().endswith(".xml"):
                continue
            key = "res:" + url
            if key in self.processed:
                continue
            try:
                quarters = parse_xbrl(self.nse.download(url))
            except Exception as e:
                log.warning("XBRL %s failed: %s", url, e)
                continue
            self.processed.add(key)
            if quarters:
                filed = parse_nse_datetime(f.get("filingDate"))
                if filed:
                    quarters[0].filedAt = filed.isoformat()
                    quarters[0].reaction = self.reaction(sym, filed)
                    if quarters[0].reaction is None and filed.date() >= self.today - timedelta(days=5):
                        pend = self.state.setdefault("reactionsPending", [])
                        if not any(p["symbol"] == sym and p["period"] == quarters[0].period for p in pend):
                            pend.append({"symbol": sym, "period": quarters[0].period, "filedAt": filed.isoformat()})
                self._update_company(sym, quarters, filed, announce)

    _HIST_KEYS = ("period", "endDate", "filedAt", "consolidated", "isBank", "revenue", "ebitda", "pat",
                  "eps", "pbt", "financeCost", "shares", "equity", "debt", "cash", "totalAssets")

    @classmethod
    def _slim(cls, q: Dict) -> Dict:
        """Only what the ML model reads (keeps history/{sym} small: free storage)."""
        out = {k: q[k] for k in cls._HIST_KEYS if q.get(k) is not None}
        bs = {k: v for k, v in (q.get("bs") or {}).items()
              if k in ("totalAssets", "fixedAssets", "receivables", "inventories")}
        cf = {k: v for k, v in (q.get("cf") or {}).items() if k in ("fcf", "cfo", "capex", "months")}
        if bs:
            out["bs"] = bs
        if cf:
            out["cf"] = cf
        return out

    def _add_history(self, sym: str, old: List[Dict]) -> None:
        h = self.store.get(f"history/{sym}") or {}
        by = {q["period"]: q for q in h.get("quarters", [])}
        for q in old:
            if not (by.get(q["period"], {}).get("consolidated") and not q.get("consolidated")):
                by[q["period"]] = self._slim(q)
        qs = sorted(by.values(), key=lambda q: q["endDate"], reverse=True)
        self.store.set(f"history/{sym}", {"quarters": qs}, merge=True)

    def process_deep_history(self, minutes: float = 20) -> None:
        """Results back to 2018-19 (as far as NSE has XBRL) and up to 8 years
        of shareholding for the ML model, stored in history/{sym} so the app's
        company pages stay small. Covers the tracked universe and stocks now
        between ₹20 Cr and the universe minimum (so the model also learns from
        stocks that fell). A few weeks of runs to finish; resumes each run."""
        import time as _t

        done = set(self.state.get("deepDone") or [])
        extra = [s for s in self.state.get("mlExtra", []) if s not in self.universe]
        # Companies loaded before the yearly summary existed: add it (2 reads each).
        lr_done = set(self.state.get("longRunDone") or [])
        import ml as _ml
        for sym in [s for s in done if s in self.universe and s not in lr_done][:60]:
            comp, h = self.store.get(f"companies/{sym}") or {}, self.store.get(f"history/{sym}") or {}
            lr = metrics_long_run(_ml.all_quarters(comp, h))
            if lr:
                self.store.set(f"companies/{sym}", {"longRun": lr}, merge=True)
            lr_done.add(sym)
        self.state["longRunDone"] = sorted(lr_done)
        todo = sorted((s for s in self.universe if s not in done),
                      key=lambda s: -float(self.universe[s].get("mcap") or 0))
        todo += [s for s in extra if s not in done]
        if not todo:
            return
        deadline = _t.time() + minutes * 60
        n = quarters_added = 0
        for sym in todo:
            if _t.time() > deadline:
                break
            try:
                filings = self._one_per_quarter(
                    [f for f in self.nse.financial_results(symbol=sym, include_legacy=True)
                     if f.get("symbol") in (sym, None)], keep=40)
            except Exception as e:
                log.warning("deep history for %s failed: %s", sym, e)
                break  # NSE trouble: stop, resume next run
            in_app = sym in self.universe
            h = self.store.get(f"history/{sym}") or {}
            comp = (self.store.get(f"companies/{sym}") or {}) if in_app else {}
            have = {q["endDate"] for q in h.get("quarters", [])}
            # Quarters already in companies/{sym} (usually the newest 12; fewer
            # for recent listings, so don't assume 12).
            have |= {q["endDate"] for q in comp.get("quarters", [])}
            for f in filings:
                qe = parse_nse_datetime(f.get("quarterEnd"))
                if not qe or qe.date().isoformat() in have or _t.time() > deadline:
                    continue
                try:
                    parsed = parse_xbrl(self.nse.download(f["xbrl"]))
                except Exception as e:
                    log.debug("XBRL %s failed: %s", f.get("xbrl"), e)
                    continue
                if parsed:
                    filed = parse_nse_datetime(f.get("filingDate"))
                    if filed:
                        parsed[0].filedAt = filed.isoformat()
                    h["quarters"] = [self._slim(q) for q in
                                     merge_quarters(h.get("quarters", []), parsed[:1], keep=200)]
                    have.add(qe.date().isoformat())
                    quarters_added += 1
            if _t.time() > deadline:  # unfinished company: save what we have, redo next run
                if h.get("quarters"):
                    self.store.set(f"history/{sym}", {"quarters": h["quarters"]}, merge=True)
                break
            try:
                h["holding"] = ownership.history(self.nse, sym, quarters=32)
            except Exception as e:
                log.debug("deep shareholding %s failed: %s", sym, e)
            self.store.set(f"history/{sym}", {k: v for k, v in h.items() if k in ("quarters", "holding")}, merge=True)
            # Small yearly summary in the company doc, so daily checks see ~8
            # years (compounding, growth streaks) without reading history.
            if in_app:
                lr = metrics_long_run(_ml.all_quarters(comp, h))
                if lr:
                    self.store.set(f"companies/{sym}", {"longRun": lr}, merge=True)
                lr_done.add(sym)
            done.add(sym)
            n += 1
        self.state["deepDone"] = sorted(done)
        self.state["longRunDone"] = sorted(lr_done)
        log.info("deep history: %d companies done (%d quarters added), %d/%d finished",
                 n, quarters_added, len(done), len(self.universe) + len(extra))

    def _update_company(self, sym: str, quarters, filed: Optional[datetime], announce: bool) -> None:
        info = self.universe[sym]
        path = f"companies/{sym}"
        doc = self.store.get(path) or {}
        before = {q["period"]: bool(q.get("consolidated")) for q in doc.get("quarters", [])}
        merged_all = merge_quarters(doc.get("quarters", []), quarters, keep=200)
        merged = merged_all[:12]
        if len(merged_all) > 12:  # older quarters live on in history/{sym} (ML model)
            self._add_history(sym, merged_all[12:])
        doc.update({"symbol": sym, "name": info["name"], "sector": info.get("sector", ""),
                    "quarters": merged, "updatedAt": now_ist().isoformat()})

        # Re-check pending guidance now that new numbers exist.
        items = self.store.list(f"{path}/guidance") if doc.get("credibility") is not None or announce else []
        for gid, item in items:
            if item.get("status", "pending") != "pending":
                continue
            status, actual = gd.evaluate(item, merged)
            if status != "pending":
                unit = " Cr" if item.get("metric") == "revenue" else "%"
                item.update(status=status, actual=f"{actual:g}{unit}")
                self.store.set(f"{path}/guidance/{gid}", item)
        if items:
            doc["credibility"] = gd.credibility([i for _, i in items])
        self.store.set(path, doc)

        # Results event on the calendar (past or present).
        filed_q = quarters[0]
        by_p = {q["period"]: q for q in merged}
        this_q = by_p.get(filed_q.period, filed_q.to_dict())
        ago = by_p.get(gd._prev_quarter_label(filed_q.period))
        rev_yoy = pct_change(this_q.get("revenue"), (ago or {}).get("revenue"))
        pat_yoy = pct_change(this_q.get("pat"), (ago or {}).get("pat"))
        if filed and filed.date() >= self.today - timedelta(days=CAL_PAST_DAYS):
            note = filed_q.period + (f" · Revenue {rev_yoy:+.1f}% YoY" if rev_yoy is not None else "")
            self.add_event(filed.date(), {"symbol": sym, "type": "results", "time": filed.strftime("%H:%M"),
                                          "note": note, "period": filed_q.period, "done": True})

        latest = merged[0]
        is_new = latest["period"] not in before
        upgraded = not is_new and latest.get("consolidated") and not before[latest["period"]]
        recent = filed is not None and filed.date() >= self.today - timedelta(days=1)
        if not (announce and recent and (is_new or upgraded) and latest["period"] == filed_q.period):
            return
        vsg = self._vs_guidance(sym, rev_yoy)
        self._add_to_feed(sym, info["name"], latest, rev_yoy, pat_yoy, filed, vsg)
        if not is_new:
            return  # already pushed for the standalone filing
        body = f"Revenue ₹{latest.get('revenue') or 0:,.0f} Cr"
        if rev_yoy is not None:
            body += f" ({rev_yoy:+.1f}% YoY)"
        if latest.get("pat") is not None:
            body += f", profit ₹{latest['pat']:,.0f} Cr"
            if pat_yoy is not None:
                body += f" ({pat_yoy:+.1f}%)"
        if vsg:
            body += f" · {vsg['label']} management's {vsg['guided']:.0f}% guidance"
        self.notify.send(sym, f"{info['name']} {latest['period']} results out", body, {"type": "results"})

    def _vs_guidance(self, sym: str, rev_yoy: Optional[float]) -> Optional[Dict]:
        """Results day: sales growth vs the growth management guided (not just
        vs the past trend). {guided, gap, label} or None."""
        if rev_yoy is None:
            return None
        ci = (self.store.get(f"companies/{sym}") or {}).get("callInfo") or {}
        guided = ci.get("gRev")
        if guided is None:
            return None
        gap = rev_yoy - guided
        label = "ahead of" if gap >= 3 else "behind" if gap <= -3 else "in line with"
        return {"guided": guided, "gap": round(gap, 1), "label": label}

    @staticmethod
    def story(quarters: List[Dict]) -> List[str]:
        """Plain-English badges for the latest quarter (newest first list)."""
        if not quarters:
            return []
        q, hist = quarters[0], quarters[:12]
        out = []
        for key, label in (("revenue", "revenue"), ("pat", "profit")):
            vals = [x.get(key) for x in hist if x.get(key) is not None]
            if q.get(key) is not None and len(vals) >= 6:
                if q[key] >= max(vals):
                    out.append(f"Record {label}")
                elif q[key] <= min(vals):
                    out.append(f"Lowest {label} in {len(vals)} quarters")
        def margin(x):
            return x["ebitda"] / x["revenue"] * 100 if x.get("ebitda") is not None and x.get("revenue") else None
        ago = next((x for x in quarters[1:] if x["period"][:2] == q["period"][:2]), None)
        if ago and margin(q) is not None and margin(ago) is not None:
            d = (margin(q) - margin(ago)) * 100
            if abs(d) >= 100:
                out.append(f"Margin {'up' if d > 0 else 'down'} {abs(d):.0f} bps")
        if q.get("pat") is not None and ago and ago.get("pat") is not None:
            if q["pat"] > 0 >= ago["pat"]:
                out.append("Back to profit")
            elif q["pat"] < 0 <= ago["pat"]:
                out.append("Swung to loss")
        return out[:3]

    def _add_to_feed(self, sym, name, q, rev_yoy, pat_yoy, filed: datetime, vsg: Optional[Dict] = None) -> None:
        today_id = self.today.isoformat()
        feed = self.store.get("feed/today") or {}
        if feed.get("date") != today_id:
            feed = {"date": today_id, "items": []}
        feed["items"] = [i for i in feed["items"] if i["symbol"] != sym]
        feed["items"].append({
            "symbol": sym, "name": name, "period": q["period"],
            "revenue": q.get("revenue"), "pat": q.get("pat"),
            "revenueYoY": rev_yoy, "patYoY": pat_yoy,
            "announcedAt": filed.isoformat(),
            **({"vsGuidance": vsg} if vsg else {}),
            "story": self.story((self.store.get(f"companies/{sym}") or {}).get("quarters", [])),
        })
        self.store.set("feed/today", feed)

    # ------------------------------------------------------ price reaction

    def _prices(self, d: date) -> Optional[Dict[str, float]]:
        import metrics
        k = d.isoformat()
        if k not in self._bhav:
            prices = None
            if d.weekday() < 5 and d <= self.today:
                try:
                    _, prices = metrics.latest_prices(self.nse, d, lookback=1)
                except Exception:
                    prices = None
            self._bhav[k] = prices or None
        return self._bhav[k]

    def reaction(self, sym: str, filed: datetime) -> Optional[float]:
        """% move of the stock on the first session that could react to the
        result: same day if filed before 15:30, else the next trading day,
        versus the previous trading day's close."""
        event = filed.date() if (filed.hour, filed.minute) < (15, 30) else filed.date() + timedelta(days=1)
        ev_day = None
        for i in range(7):
            d = event + timedelta(days=i)
            if d > self.today:
                return None
            p = self._prices(d)
            if p and sym in p:
                ev_day, ev_price = d, p[sym]
                break
        if ev_day is None:
            return None
        for i in range(1, 8):
            p = self._prices(ev_day - timedelta(days=i))
            if p and sym in p and p[sym]:
                return round((ev_price / p[sym] - 1) * 100, 2)
        return None

    def process_pending_reactions(self) -> None:
        pend = self.state.get("reactionsPending", [])
        keep = []
        for item in pend:
            filed = datetime.fromisoformat(item["filedAt"])
            r = self.reaction(item["symbol"], filed)
            if r is None:
                if filed.date() >= self.today - timedelta(days=10):
                    keep.append(item)
                continue
            path = f"companies/{item['symbol']}"
            doc = self.store.get(path) or {}
            for q in doc.get("quarters", []):
                if q["period"] == item["period"]:
                    q["reaction"] = r
            if doc:
                self.store.set(path, {"quarters": doc["quarters"]}, merge=True)
            feed = self.store.get("feed/today") or {}
            changed = False
            for f in feed.get("items", []):
                if f["symbol"] == item["symbol"] and f.get("period") == item["period"]:
                    f["reaction"] = r
                    changed = True
            if changed:
                self.store.set("feed/today", feed)
        self.state["reactionsPending"] = keep

    # -------------------------------------------------- orders / ratings / mgmt

    _MGMT = re.compile(r"change in (director|key managerial|management|auditor|senior management|kmp)"
                       r"|appointment of|re-?appointment|resignation of|cessation", re.I)
    _ROLE = re.compile(r"director|chief|ceo|cfo|coo|cto|managing|chairman|company secretary|"
                       r"auditor|key managerial|president|head", re.I)

    def _pdf(self, url: str, limit: int = 8000) -> str:
        if not url.lower().endswith(".pdf"):
            return ""
        try:
            from summarize import pdf_text
            return pdf_text(self.nse.download(url))[:limit]
        except Exception:
            return ""

    def _ttm_revenue(self, sym: str) -> Optional[float]:
        doc = self.store.get(f"companies/{sym}") or {}
        qs = doc.get("quarters", [])[:4]
        if len(qs) == 4 and all(q.get("revenue") for q in qs):
            return sum(q["revenue"] for q in qs)
        return None

    def _special_filing(self, sym: str, a: Dict, desc: str, text: str, url: str, filed: date) -> None:
        """Order wins, credit ratings and management changes."""
        key = "sp:" + (url or str(a.get("seq_id", "")) or _hash([sym, desc, text]))
        if key in self.processed:
            return
        low = f"{desc} {text}".lower()
        name = self.universe[sym]["name"]
        recent = filed >= self.today - timedelta(days=2)
        if "bagging" in low or "receiving of order" in low or "letter of award" in low or \
                re.search(r"\b(order|contract)s?\b.{0,40}\b(received|bagged|secured|won|awarded)", low):
            self.processed.add(key)
            info = extract.order(text + "\n" + self._pdf(url), name)
            rev = self._ttm_revenue(sym)
            pct = round(info["valueCr"] / rev * 100, 2) if info.get("valueCr") and rev else None
            item = {"kind": "order", "date": filed.isoformat(), "valueCr": info.get("valueCr"),
                    "pctRevenue": pct, "who": info.get("client"), "text": info.get("description"),
                    "detail": info.get("executionPeriod"), "url": url or None}
            self.add_activity(sym, item)
            self._orders.append({"symbol": sym, "name": name, **{k: v for k, v in item.items() if v is not None}})
            if recent and ((pct or 0) >= 2 or (info.get("valueCr") or 0) >= 250):
                v = f"₹{info['valueCr']:,.0f} Cr" if info.get("valueCr") else "New order"
                self.notify.send(sym, f"{name}: order win {v}",
                                 (f"{pct:.1f}% of annual revenue · " if pct else "") + (info.get("description") or ""),
                                 {"type": "order"})
            return
        if "credit rating" in low or re.search(r"\b(crisil|icra|care ratings|india ratings|acuite)\b", low):
            self.processed.add(key)
            info = extract.rating(text + "\n" + self._pdf(url), name)
            item = {"kind": "rating", "date": filed.isoformat(), "who": info.get("agency"),
                    "text": info.get("rating"), "detail": info.get("instrument"),
                    "side": info.get("action"), "outlook": info.get("outlook"),
                    "previous": info.get("previousRating"), "url": url or None}
            self.add_activity(sym, item)
            if recent and info.get("action") in ("upgrade", "downgrade"):
                self.notify.send(sym, f"{name}: credit rating {info['action']}",
                                 f"{info.get('agency') or ''} {info.get('rating') or ''} "
                                 f"{('(' + info['outlook'] + ')') if info.get('outlook') else ''}".strip(),
                                 {"type": "rating"})
            return
        if self._MGMT.search(low) and self._ROLE.search(low):
            self.processed.add(key)
            detail = " ".join(text.split())[:300] or desc
            pdf = self._pdf(url, 3000) if len(detail) < 120 else ""
            if pdf:
                detail = " ".join(pdf.split())[:400]
            change = "exit" if re.search(r"resign|cessation|step(s|ped)? down|retire", low) else "appointment"
            self.add_activity(sym, {"kind": "mgmt", "date": filed.isoformat(), "side": change,
                                    "text": desc.strip() or "Management change", "detail": detail,
                                    "url": url or None})

    def flush_orders(self) -> None:
        if not self._orders:
            return
        doc = self.store.get("orders/latest") or {}
        cutoff = (self.today - timedelta(days=30)).isoformat()
        seen = {(i["symbol"], i.get("date"), i.get("valueCr"), i.get("text")) for i in doc.get("items", [])}
        items = [i for i in doc.get("items", []) if (i.get("date") or "") >= cutoff]
        items += [i for i in self._orders if (i["symbol"], i.get("date"), i.get("valueCr"), i.get("text")) not in seen]
        items.sort(key=lambda i: (i.get("date") or "", i.get("valueCr") or 0), reverse=True)
        self.store.set("orders/latest", {"items": items[:400]})
        log.info("orders: %d new", len(self._orders))
        self._orders = []

    # ---------------------------------------------------------- dividends

    _DIV = re.compile(r"dividend[^0-9]*?(?:rs\.?|re\.?|₹|inr)\s*([\d.]+)", re.I)

    def dividends(self, sym: str) -> None:
        """3 years of dividends and corporate actions -> companies/{sym}."""
        from nse import nse_date
        try:
            rows = self.nse.get_json("/api/corporates-corporateActions", {
                "index": "equities", "symbol": sym,
                "from_date": nse_date(self.today - timedelta(days=3 * 365 + 30)),
                "to_date": nse_date(self.today + timedelta(days=60))})
        except Exception as e:
            log.warning("corporate actions for %s failed: %s", sym, e)
            return
        rows = rows if isinstance(rows, list) else rows.get("data", [])
        divs, actions = [], []
        for r in rows:
            ex = parse_nse_datetime(r.get("exDate"))
            subj = (r.get("subject") or "").strip()
            if not ex or not subj:
                continue
            actions.append({"exDate": ex.date().isoformat(), "subject": subj})
            for m in self._DIV.finditer(subj):
                try:
                    divs.append({"exDate": ex.date().isoformat(), "amount": float(m.group(1)),
                                 "kind": "interim" if "interim" in subj.lower() else
                                 "special" if "special" in subj.lower() else "final"})
                except ValueError:
                    pass
        divs.sort(key=lambda d: d["exDate"], reverse=True)
        actions.sort(key=lambda d: d["exDate"], reverse=True)
        self.store.set(f"companies/{sym}", {"dividends": divs, "corpActions": actions[:30]}, merge=True)

    def enrich(self, sym: str) -> None:
        """Per-company extras: calls & documents index, dividends."""
        self.index_transcripts(sym)
        self.dividends(sym)
        done = self.state.setdefault("enriched", {})
        done[sym] = ENRICH_VERSION

    def enrich_remaining(self, minutes: float) -> None:
        import time as _t
        deadline = _t.time() + minutes * 60
        done = self.state.setdefault("enriched", {})
        todo = sorted((s for s in self.universe if done.get(s) != ENRICH_VERSION),
                      key=lambda s: -float(self.universe[s].get("mcap") or 0))
        n = 0
        for s in todo:
            if _t.time() > deadline:
                break
            self.enrich(s)
            n += 1
        if n:
            log.info("enriched %d companies (%d/%d)", n,
                     sum(1 for s in self.universe if done.get(s) == ENRICH_VERSION), len(self.universe))

    # ----------------------------------------------------------------- IPOs

    def process_ipos(self) -> None:
        def price_on(sym: str, d: date) -> Optional[float]:
            for i in range(0, 5):
                p = self._prices(d - timedelta(days=i))
                if p and sym in p:
                    return p[sym]
            return None
        try:
            data = ipo.fetch(self.nse, self.today, price_on)
        except Exception as e:
            log.warning("IPOs failed: %s", e)
            return
        data["updatedAt"] = now_ist().isoformat()
        self.store.set("meta/ipos", data)
        log.info("ipos: %d open, %d upcoming, %d recently listed",
                 len(data["open"]), len(data["upcoming"]), len(data["listed"]))

    # ------------------------------------------------------- weekly report

    def process_weekly(self) -> None:
        now = now_ist()
        if now.weekday() != 6 or now.hour < 10 or self.state.get("weeklyDate") == self.today.isoformat():
            return
        self.state["weeklyDate"] = self.today.isoformat()
        self.notify.send_topic("digest", "Your weekly report is ready",
                               "Results, concalls, orders, deals and red flags for your watchlists this week.",
                               {"type": "weekly"})

    # ------------------------------------------------------------- activity

    def add_activity(self, sym: str, item: Dict) -> None:
        self._activity.setdefault(sym, []).append({k: v for k, v in item.items() if v is not None})

    def flush_activity(self, keep: int = 60) -> None:
        def key(i):
            return (i.get("kind"), i.get("date"), i.get("who"), i.get("side"), i.get("qty"),
                    i.get("text"), i.get("valueCr"))
        n = 0
        for sym, items in self._activity.items():
            doc = self.store.get(f"activity/{sym}") or {}
            existing = doc.get("items", [])
            seen = {key(i) for i in existing}
            new = [i for i in items if key(i) not in seen and not seen.add(key(i))]
            if not new:
                continue
            merged = sorted(existing + new, key=lambda i: i.get("date") or "", reverse=True)[:keep]
            if merged == existing:
                continue
            self.store.set(f"activity/{sym}", {"symbol": sym, "items": merged})
            n += 1
        if self._market_deals:
            doc = self.store.get("deals/latest") or {}
            cutoff = (self.today - timedelta(days=4)).isoformat()
            allk = {key(i) for i in doc.get("items", [])}
            merged = [i for i in doc.get("items", []) if (i.get("date") or "") >= cutoff]
            merged += [i for i in self._market_deals if key(i) not in allk]
            merged.sort(key=lambda i: (i.get("date") or "", i.get("valueCr") or 0), reverse=True)
            self.store.set("deals/latest", {"items": merged[:500]})
        log.info("activity: updated %d companies", n)
        self._activity, self._market_deals = {}, []

    def process_deals(self, days: int) -> None:
        items: List[Dict] = []
        for name, fn in (("bulk/block", lambda: dl.bulk_block(self.nse)),
                         ("sast", lambda: dl.sast(self.nse, self.today - timedelta(days=days), self.today)),
                         ("insider", lambda: dl.insider(self.nse, self.today - timedelta(days=days), self.today))):
            try:
                items += fn()
            except Exception as e:
                log.warning("%s deals failed: %s", name, e)
        # Same party buying AND selling the same stock on the same day is
        # intraday trading, not a stake change: keep it, but don't alert.
        sides: Dict[tuple, set] = {}
        for d in items:
            sides.setdefault((d.get("symbol"), d.get("who"), d.get("date")), set()).add(d.get("side"))
        n = 0
        for d in items:
            if len(sides.get((d.get("symbol"), d.get("who"), d.get("date")), ())) > 1:
                d["intraday"] = True
            sym = d.pop("symbol", None)
            if sym not in self.universe:
                continue
            k = "deal:" + _hash([sym, d.get("kind"), d.get("date"), d.get("who"), d.get("side"), d.get("qty")])
            if k in self.processed:
                continue
            self.processed.add(k)
            self.add_activity(sym, d)
            self._market_deals.append({"symbol": sym, "name": self.universe[sym]["name"], **d})
            n += 1
            if dl.is_alert_worthy(d) and not d.get("intraday") \
                    and (d.get("date") or "") >= (self.today - timedelta(days=2)).isoformat():
                self.notify.send(sym, f"{self.universe[sym]['name']}: {d['kind']} deal", dl.describe(d),
                                 {"type": "deal"})
        log.info("deals: %d new", n)

    def process_shareholding(self, days: int) -> None:
        try:
            rows = ownership.latest_filings(self.nse, self.today - timedelta(days=days + 1), self.today)
        except Exception as e:
            log.warning("shareholding feed failed: %s", e)
            return
        n = 0
        for r in rows:
            sym = r.get("symbol")
            k = "shp:" + str(r.get("recordId"))
            if sym not in self.universe or k in self.processed:
                continue
            self.processed.add(k)
            try:
                hist = ownership.history(self.nse, sym)
            except Exception as e:
                log.warning("shareholding %s failed: %s", sym, e)
                continue
            if not hist:
                continue
            self.store.set(f"companies/{sym}", {"holding": hist}, merge=True)
            n += 1
            for ch in ownership.changes(hist):
                self.add_activity(sym, {"kind": "holding", "date": self.today.isoformat(), **ch})
                if ch["severity"] in ("high", "medium"):
                    self.notify.send(sym, f"{self.universe[sym]['name']}: shareholding change", ch["text"],
                                     {"type": "holding"})
        log.info("shareholding: %d companies updated", n)

    def process_corporate_actions(self) -> None:
        """Dividends, bonus, splits, buybacks, rights (once a day)."""
        if self.state.get("corpActionsDate") == self.today.isoformat():
            return
        from nse import nse_date
        try:
            rows = self.nse.get_json("/api/corporates-corporateActions", {
                "index": "equities",
                "from_date": nse_date(self.today - timedelta(days=CAL_PAST_DAYS)),
                "to_date": nse_date(self.today + timedelta(days=CAL_FUTURE_DAYS))})
        except Exception as e:
            log.warning("corporate actions failed: %s", e)
            return
        rows = rows if isinstance(rows, list) else rows.get("data", [])
        n = 0
        for r in rows:
            sym = r.get("symbol")
            ex = parse_nse_datetime(r.get("exDate"))
            if sym not in self.universe or not ex or (r.get("series") or "EQ") not in ("EQ", "BE"):
                continue
            self.add_event(ex.date(), {"symbol": sym, "type": "corp_action",
                                       "note": (r.get("subject") or "Corporate action").strip()})
            n += 1
        self.state["corpActionsDate"] = self.today.isoformat()
        log.info("corporate actions: %d", n)

    def process_ai_config(self) -> None:
        """Once a day: publish the Gemini model names the app's Ask AI should
        use (meta/config), so the app never calls a retired model."""
        if self.state.get("aiConfigDate") == self.today.isoformat() or not os.environ.get("GEMINI_API_KEY"):
            return
        try:
            from google import genai
            import summarize
            client = __import__("summarize").make_client(os.environ["GEMINI_API_KEY"])
            cfg = {"aiModel": summarize.pick_model(client), "updatedAt": now_ist().isoformat()}
            try:
                cfg["aiModelLite"] = summarize.pick_model(client, lite=True)
            except Exception:
                pass
            self.store.set("meta/config", cfg, merge=True)
            self.state["aiConfigDate"] = self.today.isoformat()
            log.info("ai config: %s", cfg)
        except Exception as e:
            log.warning("ai config failed: %s", e)

    def process_digest(self) -> None:
        """Evening summary push to everyone (topic 'digest'), once a day."""
        now = now_ist()
        if (now.hour, now.minute) < (20, 30) or self.state.get("digestDate") == self.today.isoformat():
            return
        feed = self.store.get("feed/today") or {}
        items = feed.get("items", []) if feed.get("date") == self.today.isoformat() else []
        c = self.counters
        if not items and not c.get("summaries") and not c.get("flags"):
            self.state["digestDate"] = self.today.isoformat()
            return
        parts = []
        if items:
            parts.append(f"{len(items)} companies reported")
            best = max((i for i in items if i.get("patYoY") is not None), key=lambda i: i["patYoY"], default=None)
            if best:
                parts.append(f"top profit growth: {best['name']} {best['patYoY']:+.0f}%")
        if c.get("summaries"):
            parts.append(f"{c['summaries']} concall summaries")
        if c.get("flags"):
            parts.append(f"{c['flags']} red flags")
        self.notify.send_topic("digest", "Today in results", " · ".join(parts), {"type": "digest"})
        self.state["digestDate"] = self.today.isoformat()

    # -------------------------------------------------------------- calendar

    def add_event(self, d: date, e: Dict) -> None:
        if not (self.today - timedelta(days=CAL_PAST_DAYS) <= d <= self.today + timedelta(days=CAL_FUTURE_DAYS + 30)):
            return
        e = {k: v for k, v in e.items() if v is not None}
        e["date"] = d.isoformat()
        e.setdefault("name", self.universe.get(e["symbol"], {}).get("name", e["symbol"]))
        self._cal.setdefault(week_id(d), []).append(e)

    def flush_calendar(self) -> None:
        """Merge this run's events into the weekly docs; write only on change."""
        hashes = self.state.setdefault("calendarHashes", {})
        for wk, new in self._cal.items():
            doc = self.store.get(f"calendar/{wk}") or {}
            events = doc.get("events", [])
            index = {(x["symbol"], x["type"], x["date"]): x for x in events}
            for e in new:
                k = (e["symbol"], e["type"], e["date"])
                if k in index:
                    index[k].update(e)  # e.g. add period/summary flag later
                else:
                    # A concall found via its transcript may duplicate an intimation a day apart.
                    events.append(e)
                    index[k] = e
            events.sort(key=lambda x: (x["date"], x.get("time") or "99", x["symbol"]))
            h = _hash(events)
            if hashes.get(wk) != h:
                self.store.set(f"calendar/{wk}", {"week": wk, "events": events})
                hashes[wk] = h
        cutoff = week_id(self.today - timedelta(days=CAL_PAST_DAYS + 14))
        for wk in [w for w in hashes if w < cutoff]:
            del hashes[wk]
        log.info("calendar: updated %d week docs", len(self._cal))
        self._cal = {}

    def process_board_meetings(self) -> None:
        try:
            meetings = self.nse.board_meetings(self.today - timedelta(days=CAL_PAST_DAYS),
                                               self.today + timedelta(days=CAL_FUTURE_DAYS))
        except Exception as e:
            log.warning("board meetings failed: %s", e)
            return
        n = 0
        for m in meetings:
            sym = m.get("bm_symbol")
            if sym not in self.universe or not ann.is_results_meeting(
                    (m.get("bm_purpose") or "") + " " + (m.get("bm_desc") or "")):
                continue
            d = parse_nse_datetime(m.get("bm_date"))
            if d:
                past = d.date() < self.today
                self.add_event(d.date(), {"symbol": sym, "type": "results",
                                          "note": "Board meeting: financial results" if not past else None})
                n += 1
        log.info("board meetings: %d results meetings", n)

    def process_announcements(self, days: int, history: bool = True) -> None:
        """Recent window every run, plus HISTORY_DAYS_PER_RUN older days so the
        past 60 days of concalls / investor meets fill in automatically."""
        windows: List[Tuple[date, date]] = [(self.today - timedelta(days=days), self.today)]
        if history:
            cursor = date.fromisoformat(self.state.get("historyCursor") or (self.today - timedelta(days=days)).isoformat())
            oldest = self.today - timedelta(days=CAL_PAST_DAYS)
            if cursor > oldest:
                start = max(oldest, cursor - timedelta(days=HISTORY_DAYS_PER_RUN))
                windows.append((start, cursor - timedelta(days=1)))
                self.state["historyCursor"] = start.isoformat()
        for start, end in windows:
            if end < start:
                continue
            try:
                items = self.nse.announcements(start, end)
            except Exception as e:
                log.warning("announcements %s..%s failed: %s", start, end, e)
                continue
            self._handle_announcements(items)
            log.info("announcements %s..%s: %d items, %d transcripts queued", start, end, len(items), len(self.queue))

    def _handle_announcements(self, items: List[Dict]) -> None:
        from summarize import pdf_text

        for a in items:
            sym = a.get("symbol")
            if sym not in self.universe:
                continue
            desc, text, url = a.get("desc") or "", a.get("attchmntText") or "", a.get("attchmntFile") or ""
            filed_dt = parse_nse_datetime(a.get("an_dt") or a.get("sort_date")) or now_ist().replace(tzinfo=None)
            filed = filed_dt.date()
            flag = redflags.classify(desc, text)
            if desc or text:
                self._news.setdefault(sym, []).append({
                    "date": filed_dt.isoformat(), "title": desc.strip() or "Announcement",
                    "text": " ".join(text.split())[:300], "url": url or None,
                    **({"flag": flag["label"], "severity": flag["severity"]} if flag else {}),
                })
            if flag:
                fk = "flag:" + (url or str(a.get("seq_id", "")) or _hash([sym, desc, text]))
                if fk not in self.processed:
                    self.processed.add(fk)
                    fl_ = self.state.setdefault("flags", {}).setdefault(sym, [])
                    fl_.append([filed.isoformat(), flag["type"], flag["severity"]])
                    cut = (self.today - timedelta(days=730)).isoformat()
                    self.state["flags"][sym] = [f for f in fl_ if f[0] >= cut][-20:]
                    self.add_activity(sym, {"kind": "flag", "date": filed.isoformat(), "type": flag["type"],
                                            "severity": flag["severity"], "text": flag["label"],
                                            "detail": " ".join(text.split())[:240], "url": url or None})
                    if filed >= self.today - timedelta(days=2):
                        self.counters["flags"] = self.counters.get("flags", 0) + 1
                        if flag["severity"] == "high":
                            self.notify.send(sym, f"⚠ {self.universe[sym]['name']}: {flag['label']}",
                                             " ".join(text.split())[:150] or desc, {"type": "flag"})
            self._special_filing(sym, a, desc, text, url, filed)
            if ann.is_transcript(desc, text) and url.lower().endswith(".pdf") and _doc_kind(desc, text) != "interview":
                self._new_transcripts.setdefault(sym, []).append({"url": url, "filed": filed.isoformat()})
            elif url.lower().endswith(".pdf") and (dk := _doc_kind(desc, text)):
                self._new_transcripts.setdefault(sym, []).append(
                    {"url": url, "filed": filed.isoformat(), "doc": dk})
            elif ann.is_concall_intimation(desc, text):
                key = "int:" + (url or str(a.get("seq_id", "")))
                if key in self.processed:
                    continue
                body = text
                if url.lower().endswith(".pdf"):
                    try:
                        body = text + "\n" + pdf_text(self.nse.download(url))[:6000]
                    except Exception as e:
                        log.warning("intimation %s failed: %s", url, e)
                        continue
                self.processed.add(key)
                earnings = ann.is_earnings_call_text(body)
                d = ann.find_date(body, not_before=filed)
                if not d:
                    continue
                low = body.lower()
                tm = ann.find_time(body[low.find("time"):] if "time" in low else body)
                self.add_event(d, {
                    "symbol": sym,
                    "type": "concall" if earnings else "investor_meet",
                    "time": tm,
                    "note": "Earnings call" if earnings else ann.meet_kind(body),
                    "url": url or None,
                })

    def flush_news(self, keep: int = 40) -> None:
        """news/{symbol}: the company's latest NSE announcements (official news)."""
        n = 0
        # Announcements already saved in recent runs (the same 2-3 day window is
        # fetched every run): skip them without reading news/{sym} again.
        seen_recent = self.state.setdefault("newsSeen", {})
        cutoff = (self.today - timedelta(days=5)).isoformat()
        for k in [k for k, d in seen_recent.items() if d < cutoff]:
            del seen_recent[k]

        def nkey(sym, i):
            return _hash([sym, i["date"], i["title"]])[:12]

        for sym, items in self._news.items():
            items = [i for i in items if nkey(sym, i) not in seen_recent]
            if not items:
                continue
            doc = self.store.get(f"news/{sym}") or {}
            seen = {(i["date"], i["title"]) for i in doc.get("items", [])}
            new = []
            for i in items:
                k = (i["date"], i["title"])
                if k not in seen:
                    seen.add(k)
                    new.append(i)
            if not new:
                for i in items:
                    seen_recent[nkey(sym, i)] = (i["date"] or "")[:10] or self.today.isoformat()
                continue
            merged = sorted(doc.get("items", []) + new, key=lambda i: i["date"], reverse=True)[:keep]
            for i in items:
                seen_recent[nkey(sym, i)] = (i["date"] or "")[:10] or self.today.isoformat()
            if merged == doc.get("items"):
                continue  # only older items than the 40 kept: nothing changes
            self.store.set(f"news/{sym}", {"symbol": sym, "items": merged})
            n += 1
        log.info("news: updated %d companies", n)
        self._news = {}

    # -------------------------------------------------------------- screener

    def process_prices(self, minutes: float = 6) -> None:
        """Daily closes for every NSE stock, two years back (bhavcopy files).
        Newest days first; the backfill finishes over a few runs."""
        import prices as px
        import time as _t

        stored = set(self.state.get("priceDays") or [])
        no_file = set(self.state.get("priceNoFile") or [])
        todo = px.missing_days(stored, no_file, self.today)
        if not todo:
            return
        deadline = _t.time() + minutes * 60
        docs: Dict[str, Dict] = {}
        added = 0
        for d in todo:
            if _t.time() > deadline:
                break
            day = px.fetch_day(self.nse, d)
            if day is None:
                no_file.add(d.isoformat())
                continue
            did = px.doc_id(d)
            if did not in docs:
                docs[did] = px.unpack(self.store.get(f"prices/{did}"))
            docs[did][d.isoformat()] = day
            stored.add(d.isoformat())
            added += 1
        for did, days in docs.items():
            self.store.set(f"prices/{did}", px.pack(days))
        cutoff = (self.today - timedelta(days=px.HIST_DAYS + 20)).isoformat()
        self.state["priceDays"] = sorted(x for x in stored if x >= cutoff)
        self.state["priceNoFile"] = sorted(x for x in no_file if x >= cutoff)
        log.info("prices: %d days added, %d stored, %d still to load", added,
                 len(self.state["priceDays"]), len(px.missing_days(stored, no_file, self.today)))

    def process_flows(self, minutes: float = 5) -> None:
        """Insider trades and bulk/block deals back to 2018 (history fills over
        a few days), then daily; recent insider trades per company in rotation."""
        import flows as fl
        import time as _t

        st = self.state.setdefault("fl", {})
        deadline = _t.time() + minutes * 60
        months: Dict[str, List[Dict]] = {}
        new: List[Dict] = []
        yesterday = self.today - timedelta(days=1)

        def stop():
            return _t.time() > deadline

        try:
            # 1. Bulk/block deals, one day per request (NSE returns <= ~70 rows).
            d = date.fromisoformat(st.get("bulk") or fl.START.isoformat())
            while d <= yesterday and not stop():
                if d.weekday() < 5:
                    new += fl.fetch_deals(self.nse, d)
                d += timedelta(days=1)
                st["bulk"] = d.isoformat()
            # 2. Market-wide insider trades in 15-day windows.
            d = date.fromisoformat(st.get("pit") or fl.START.isoformat())
            while d <= yesterday and not stop():
                end = min(d + timedelta(days=14), yesterday)
                new += fl.fetch_pit(self.nse, d, end)
                d = end + timedelta(days=1)
                st["pit"] = d.isoformat()
            # 3. Per-company insider trades for the last ~13 months (the
            #    market-wide feed is empty for recent weeks).
            syms = sorted(self.universe)
            i = st.get("pitSym", 0)
            n = 0
            while syms and n < 60 and not stop():
                s = syms[i % len(syms)]
                new += fl.fetch_pit(self.nse, self.today - timedelta(days=400), self.today, symbol=s)
                i += 1
                n += 1
            st["pitSym"] = i % max(1, len(syms))
        except Exception as e:
            log.warning("flows: NSE error, resuming next run: %s", str(e)[:120])
        for e in new:
            months.setdefault(e["d"][:7], []).append(e)
        for m, evs in months.items():
            cur = fl.unpack(self.store.get(f"flows/{m}"))
            merged = fl.merge(cur, evs)
            if len(merged) != len(cur):
                self.store.set(f"flows/{m}", fl.pack(merged))
        log.info("flows: %d events fetched; deals up to %s, insider history up to %s",
                 len(new), st.get("bulk"), st.get("pit"))

    def process_weekly_prices(self, minutes: float = 8) -> None:
        """Ten years of weekly prices for the ML model, built oldest first
        from daily bhavcopy files (exact split/bonus factors). Resumes where
        the last run stopped; once caught up, adds each finished week."""
        import requests
        import time as _t
        import weekly as wk

        st = self.state.setdefault("pw", {})
        days = wk.pending_days(date.fromisoformat(st["next"]), self.today) if st.get("next") else []
        if not st.get("next") or (not days and not st.get("weeks")):
            # Fresh start (or a stale marker with nothing ever stored): 10 years back.
            if st.get("next"):
                log.warning("weekly prices: resetting stale progress marker %s", st["next"])
            start = self.today.replace(year=self.today.year - wk.YEARS)
            st.clear()
            st.update(next=(start - timedelta(days=start.weekday())).isoformat(), last={}, weeks=0)
            days = wk.pending_days(date.fromisoformat(st["next"]), self.today)
        if not days:
            log.info("weekly prices: up to date (%d weeks stored)", st.get("weeks", 0))
            return
        deadline = _t.time() + minutes * 60
        builder = wk.WeekBuilder(st.get("last"))
        docs: Dict[str, Dict] = {}
        weeks_done = 0
        i = 0
        while i < len(days) and _t.time() < deadline:
            monday = days[i]
            week = [d for d in days[i:i + 5] if d - monday < timedelta(days=5)]
            ok = True
            for d in week:
                try:
                    rows = wk.parse_day(self.nse.download(wk.day_url(d)))
                except requests.HTTPError as e:
                    if e.response is not None and e.response.status_code == 404:
                        continue  # market holiday: no file
                    ok = False
                    break
                except Exception:
                    ok = False
                    break
                builder.add_day(d, rows)
            if not ok:
                log.warning("weekly prices: NSE unreachable at %s, retrying next run", d)
                break
            done = builder.finish()
            if done:
                week_end, rows, names = done
                did = wk.doc_id(date.fromisoformat(week_end))
                if did not in docs:
                    docs[did] = wk.unpack(self.store.get(f"pricesWeekly/{did}"))
                wk.add_week(docs[did], week_end, rows, names)
                # Save each week before moving the marker, so a cut-off run never skips weeks.
                self.store.set(f"pricesWeekly/{did}", wk.pack(docs[did]))
                weeks_done += 1
                st["weeks"] = st.get("weeks", 0) + 1
            i += len(week)
            st["next"] = (monday + timedelta(days=7)).isoformat()
            st["last"] = dict(builder.last)
        log.info("weekly prices: %d weeks added (%d stored), next %s", weeks_done, st.get("weeks", 0), st["next"])

    def process_sme_weekly(self, minutes: float = 4, years: int = 2) -> None:
        """One-time: weekly prices of SME stocks (SM / ST series, left out of
        the 10-year build before) for the last 2 years, merged into the
        stored weeks, so the ML model can score SME stocks. New weeks
        include them already (weekly.SERIES)."""
        import requests
        import time as _t
        import weekly as wk

        st = self.state.setdefault("pwSme", {})
        if st.get("finished"):
            return
        main_next = (self.state.get("pw") or {}).get("next")
        if not main_next:
            return
        if not st.get("next"):
            start = self.today.replace(year=self.today.year - years)
            st.update(next=(start - timedelta(days=start.weekday())).isoformat(), last={})
        # Up to the week the main build had reached when SME series were added.
        days = [d for d in wk.pending_days(date.fromisoformat(st["next"]), self.today)
                if d.isoformat() < st.setdefault("until", main_next)]
        if not days:
            st["finished"] = True
            log.info("SME weekly prices: finished")
            return
        deadline = _t.time() + minutes * 60
        builder = wk.WeekBuilder(st.get("last"))
        docs: Dict[str, Dict] = {}
        i = added = 0
        while i < len(days) and _t.time() < deadline:
            monday = days[i]
            week = [d for d in days[i:i + 5] if d - monday < timedelta(days=5)]
            for d in week:
                try:
                    rows = wk.parse_day(self.nse.download(wk.day_url(d)), wk.SME_SERIES)
                except requests.HTTPError as e:
                    if e.response is not None and e.response.status_code == 404:
                        continue
                    log.warning("SME weekly prices: NSE unreachable at %s", d)
                    return
                except Exception:
                    log.warning("SME weekly prices: NSE unreachable at %s", d)
                    return
                builder.add_day(d, rows)
            done = builder.finish()
            if done:
                week_end, rows, names = done
                did = wk.doc_id(date.fromisoformat(week_end))
                if did not in docs:
                    docs[did] = wk.unpack(self.store.get(f"pricesWeekly/{did}"))
                if wk.merge_week(docs[did], week_end, rows, names):
                    self.store.set(f"pricesWeekly/{did}", wk.pack(docs[did]))
                    added += 1
            i += len(week)
            st["next"] = (monday + timedelta(days=7)).isoformat()
            st["last"] = dict(builder.last)
        log.info("SME weekly prices: %d weeks merged, next %s", added, st["next"])

    INDEX_URL = "https://nsearchives.nseindia.com/content/indices/ind_close_all_{d}.csv"
    INDEX_KEYS = {"Nifty 50": "n50", "Nifty Smallcap 250": "sc250", "Nifty Microcap 250": "mc250",
                  "Nifty 500": "n500"}
    INDEX_YEARS = 3

    def process_index_history(self, minutes: float = 3) -> None:
        """meta/indices: weekly closes (last trading day of each week) of
        Nifty 50, Smallcap 250, Microcap 250 and Nifty 500 for 3 years, from
        NSE's public daily index file. Backfills oldest first, then adds each
        finished week."""
        import csv
        import io
        import requests
        import time as _t
        import weekly as wk

        doc = self.store.get("meta/indices") or {"weeks": [], **{k: [] for k in self.INDEX_KEYS.values()}}
        start = self.today.replace(year=self.today.year - self.INDEX_YEARS)
        nxt = date.fromisoformat(doc["weeks"][-1]) + timedelta(days=1) if doc["weeks"] else \
            start - timedelta(days=start.weekday())
        days = wk.pending_days(nxt, self.today)
        if not days:
            return
        deadline = _t.time() + minutes * 60
        added, i = 0, 0
        while i < len(days) and _t.time() < deadline:
            monday = days[i]
            week = [d for d in days[i:i + 5] if d - monday < timedelta(days=5)]
            got = None
            for d in reversed(week):  # the week's last trading day
                try:
                    raw = self.nse.download(self.INDEX_URL.format(d=d.strftime("%d%m%Y")))
                except requests.HTTPError as e:
                    if e.response is not None and e.response.status_code == 404:
                        continue  # holiday
                    raise
                vals = {}
                for r in csv.DictReader(io.StringIO(raw.decode("utf-8", "replace"))):
                    k = self.INDEX_KEYS.get((r.get("Index Name") or "").strip())
                    try:
                        if k:
                            vals[k] = round(float(r["Closing Index Value"]), 2)
                    except (KeyError, ValueError):
                        pass
                if vals:
                    got = (d, vals)
                    break
            if got:
                doc["weeks"].append(got[0].isoformat())
                for k in self.INDEX_KEYS.values():
                    doc.setdefault(k, []).append(got[1].get(k))
                added += 1
            i += len(week)
        if added:
            self.store.set("meta/indices", doc)
        log.info("index history: %d weeks added (%d stored)", added, len(doc["weeks"]))

    def process_fmv_2018(self) -> None:
        """meta/fmv2018: each stock's highest price on 31 Jan 2018 (NSE
        bhavcopy), once. India's grandfathering rule: for shares bought
        before that date, long-term gains count from the higher of your cost
        and this price (capped at the sale price)."""
        import csv
        import io
        import zipfile
        if self.state.get("fmv2018"):
            return
        raw = self.nse.download("https://nsearchives.nseindia.com/content/historical/EQUITIES/2018/JAN/cm31JAN2018bhav.csv.zip")
        z = zipfile.ZipFile(io.BytesIO(raw))
        out = {}
        for r in csv.DictReader(io.StringIO(z.read(z.namelist()[0]).decode("utf-8", "replace"))):
            if (r.get("SERIES") or "").strip() in ("EQ", "BE", "BZ", "SM", "ST"):
                try:
                    out[r["SYMBOL"].strip()] = round(float(r["HIGH"]), 2)
                except (KeyError, ValueError):
                    pass
        # Restate in today's shares (splits / bonuses since): x adjusted / raw
        # weekly close of that week.
        import weekly as wk
        w = wk.Weekly.load(self.store)
        i = next((k for k, d in enumerate(w.weeks) if d >= "2018-01-31"), None)
        if i is not None:
            for sym in list(out):
                key = w.key_of.get(sym)
                col = w.data.get(key) if key else None
                if not col or i >= len(col) or not col[i]:
                    continue
                ds, cl, _ = w.series(key)
                j = ds.index(w.weeks[i]) if w.weeks[i] in ds else None
                if j is not None and col[i][0]:
                    out[sym] = round(out[sym] * cl[j] / col[i][0], 2)
        if len(out) > 500:
            self.store.set("meta/fmv2018", {"date": "2018-01-31", "high": out})
            self.state["fmv2018"] = len(out)
            log.info("grandfathering prices (31 Jan 2018): %d stocks", len(out))

    PX_CHUNKS = 8
    PX_WEEKS = 156

    @staticmethod
    def px_chunk(sym: str, n: int = 8) -> int:
        """Which meta/pxw doc holds a stock (the app uses the same rule)."""
        return sum(ord(c) for c in sym) % n

    def process_price_chunks(self) -> None:
        """meta/pxw/{0..7}: 3 years of weekly split-adjusted closes for every
        stock, compressed, so the app can chart your portfolio vs an index
        reading only the few docs that hold your stocks. Rebuilt weekly."""
        import base64
        import json
        import zlib
        import weekly as wk

        last = (self.state.get("pw") or {}).get("next")
        if not last or self.state.get("pxwBuilt") == last:
            return  # no new week since the last build
        w = wk.Weekly.load(self.store)
        if len(w.weeks) < 2:
            return
        weeks = w.weeks[-self.PX_WEEKS:]
        pos = {d: i for i, d in enumerate(weeks)}
        chunks: List[Dict[str, list]] = [{} for _ in range(self.PX_CHUNKS)]
        for sym in self.universe:
            key = w.key_of.get(sym)
            if not key:
                continue
            ds, cl, _ = w.series(key)
            col = [0] * len(weeks)
            for d, c in zip(ds, cl):
                if d in pos:
                    col[pos[d]] = round(c, 2)
            if any(col):
                chunks[self.px_chunk(sym, self.PX_CHUNKS)][sym] = col
        for k, data in enumerate(chunks):
            blob = base64.b64encode(zlib.compress(json.dumps(data, separators=(",", ":")).encode(), 9)).decode()
            self.store.set(f"meta/pxw{k}", {"weeks": weeks, "blob": blob})
        self.state["pxwBuilt"] = last
        log.info("portfolio price history: %d stocks, %d weeks, %d docs",
                 sum(len(c) for c in chunks), len(weeks), self.PX_CHUNKS)

    def _growth_alerts(self, rows: List[Dict], cap: int = 150) -> None:
        """Push to holders / watchers (stock topics) when a stock's 12-month
        sales growth drops below 25% or management cuts guidance. The first
        run only records a baseline."""
        import picks as pk
        prev = self.state.get("gaPrev")
        now = {r["s"]: [1 if (r.get("rgt") or 0) >= pk.MIN_SALES_TTM else 0, 1 if r.get("gd") == -1 else 0]
               for r in rows if r.get("rgt") is not None}
        self.state["gaPrev"] = now
        if not prev or self.notify is None:
            return
        sent = 0
        for r in rows:
            old, new = prev.get(r["s"]), now.get(r["s"])
            if not old or not new:
                continue
            name = (self.universe.get(r["s"]) or {}).get("name", r["s"])
            if old[0] == 1 and new[0] == 0:
                self.notify.send(r["s"], f"{name}: sales growth slowed to {r['rgt']:.0f}%",
                                 "Below 25% a year: the growth story may be fading", {"type": "growth"})
                sent += 1
            elif old[1] == 0 and new[1] == 1:
                self.notify.send(r["s"], f"{name}: management cut guidance",
                                 "Latest concall lowered the outlook", {"type": "guidance"})
                sent += 1
            if sent >= cap:
                break
        if sent:
            log.info("growth alerts: %d sent", sent)

    ML_CACHE = Path(__file__).resolve().parent / ".mlcache" / "ml.pkl"

    def _ml_train(self, companies: Dict[str, Dict], sector_of: Dict[str, str]):
        """Weekly: dataset from 10y weekly prices + history/{sym}, walk-forward
        test, final model. Saved to the Actions cache between runs."""
        import pickle
        import ml
        import weekly as wk

        want = set(self.universe) | set(self.state.get("mlExtra", []))
        deep = len(set(self.state.get("deepDone") or []) & want)
        if deep < 0.9 * len(want):  # judge the model only on (nearly) complete history
            log.info("ML: deep history %d/%d companies, waiting before training", deep, len(want))
            return None
        w = wk.Weekly.load(self.store)
        if len(w.weeks) < 260:  # need ~5 years of prices before it is worth testing
            log.info("ML: %d weeks of prices so far, waiting for more history", len(w.weeks))
            return None
        hist = dict(self.store.list("history"))
        syms = set(self.universe) | set(self.state.get("mlExtra", []))
        stocks = {}
        for s in syms:
            h = hist.get(s) or {}
            qs = ml.all_quarters(companies.get(s) or {}, h)
            if qs:
                stocks[s] = {"quarters": qs, "holding": h.get("holding") or (companies.get(s) or {}).get("holding"),
                             "oh": (companies.get(s) or {}).get("oh")}
        import flows as fl
        flows_ = fl.Flows.load(self.store)
        snaps, labels = ml.build(stocks, w, sector_of, self.today, flows=flows_)
        import macro as mc
        try:  # macro / global conditions (free FRED data); the model works without them
            mac = mc.Macro.fetch()
        except Exception as e:
            log.warning("macro data unavailable: %s", e)
            mac = None
        betas = mc.add_to_snapshots(snaps, sector_of, mac)
        wf = ml.walk_forward(snaps, labels)
        ev = ml.gate(wf)
        ev["x2"] = ml.gate_2x(ml.walk_forward_2x(snaps, labels))
        try:  # learn the Multibagger Potential weights from what predicted winners
            import picks as pk
            ics = ml.part_ics(snaps, labels, sector_of)
            self.state["mbWeights"] = pk.tune(self.state.get("mbWeights") or pk.WEIGHTS, ics)
            ev["partIc"], ev["mbWeights"] = ics, self.state["mbWeights"]
        except Exception as e:
            log.warning("weight tuning failed: %s", e)
        ev.update(date=self.today.isoformat(), months=len(snaps), labelled=len(labels),
                  rows=sum(len(v) for v in snaps.values()), weeks=len(w.weeks),
                  macro=mc.summary(mac, self.today.isoformat()), macroIc=ml.feature_ics(snaps, labels, mc.FEATURES))
        try:  # "what if the picker had run each December?" (published on the Picks screen)
            import picks as pk
            from bisect import bisect_right as _br
            ser = {}

            def price_of(sym, iso):
                if sym not in ser:
                    key = w.key_of.get(sym)
                    ser[sym] = w.series(key)[:2] if key else ([], [])
                ds, cl = ser[sym]
                if not ds:
                    return None
                if iso == "now":
                    return cl[-1]
                i = _br(ds, iso) - 1
                return cl[i] if i >= 0 else None

            industry_of = {s: ((companies.get(s) or {}).get("profile") or {}).get("industry") or "" for s in stocks}
            bt = pk.backtest(snaps, price_of, sector_of, industry_of)
            self.store.set("meta/backtest", {"date": self.today.isoformat(), "asOf": w.weeks[-1], "years": bt,
                                             "rules": pk.RULES})
            log.info("picker backtest: %s", [(b["start"][:7], b["avg"], b["bench"], b["x2"]) for b in bt])
        except Exception as e:
            log.warning("picker backtest failed: %s", e)
        ens = ml.final_model(snaps, labels, doubles=ev["x2"]["enabled"]) if ev["enabled"] else None
        self.ML_CACHE.parent.mkdir(exist_ok=True)
        with open(self.ML_CACHE, "wb") as fh:
            pickle.dump({"date": self.today.isoformat(), "eval": ev, "model": ens, "betas": betas,
                         "features": ml.NAMES}, fh)
        log.info("ML check: %s", ev)
        self.store.set("meta/ml", ev)  # transparency: how the model tested
        return {"eval": ev, "model": ens, "betas": betas, "features": ml.NAMES}

    def process_ml_training(self) -> None:
        """Weekly ML retrain + out-of-sample check, as its own step so it gets
        time and quota (not squeezed in at the end of a run)."""
        import pickle
        import ml
        try:
            with open(self.ML_CACHE, "rb") as fh:
                c = pickle.load(fh)
            if c["date"] > (self.today - timedelta(days=7)).isoformat() and c.get("features") == ml.NAMES:
                return  # trained this week, on the current features
        except Exception:
            pass
        want = set(self.universe) | set(self.state.get("mlExtra", []))
        deep = len(set(self.state.get("deepDone") or []) & want)
        if deep < 0.9 * len(want):
            log.info("ML: deep history %d/%d companies, waiting before training", deep, len(want))
            return
        if self.state.get("mlTried") == self.today.isoformat():
            return  # at most one attempt a day (~5,000 reads each)
        self.state["mlTried"] = self.today.isoformat()
        companies = dict(self.store.list("companies"))
        sector_of = {s: (u.get("sector") or (companies.get(s) or {}).get("sector") or "")
                     for s, u in self.universe.items()}
        res = self._ml_train(companies, sector_of)
        if res:
            self.state["mlEval"] = res["eval"]

    def ml_outlook(self, companies: Dict[str, Dict], sector_of: Dict[str, str]) -> Dict[str, Dict]:
        """{sym: {"ml", "p10", "why"}} once the model has proven itself out of
        sample (ml.GATE); empty until then."""
        import pickle
        import ml
        import weekly as wk

        cache = None
        try:
            with open(self.ML_CACHE, "rb") as fh:
                cache = pickle.load(fh)
        except Exception:
            cache = None
        stale = (not cache or cache["date"] <= (self.today - timedelta(days=7)).isoformat()
                 or cache.get("features") != ml.NAMES)  # new features: the old model can't score them
        if stale and getattr(self, "ml_train_ok", False):
            cache = self._ml_train(companies, sector_of)
        if cache and cache.get("features", ml.NAMES) != ml.NAMES:
            return {}  # old model, new features: wait for retraining
        if not cache:
            return {}
        self.state["mlEval"] = cache["eval"]
        if not cache["eval"].get("enabled") or cache.get("model") is None:
            return {}
        import flows as fl
        flows_ = fl.Flows.load(self.store)
        w = wk.Weekly.load(self.store)
        t = self.today.isoformat()
        rows = {}
        for s in self.universe:
            key = w.key_of.get(s)
            c = companies.get(s) or {}
            if not key or not c.get("quarters"):
                continue
            f = ml.features_asof(ml.all_quarters(c, {}), c.get("holding") or [], w.series(key), t, s, flows_,
                                 long_run=c.get("longRun"), oh=c.get("oh"))
            if f:
                rows[s] = f
        ml.add_cross_section(rows, sector_of)
        import macro as mc
        try:
            mac = mc.Macro.fetch()
        except Exception as e:
            log.warning("macro data unavailable: %s", e)
            mac = None
        mc.apply(rows, sector_of, cache.get("betas") or {}, mac, t)
        return ml.predict(cache["model"], rows)

    _HS_RANK = {"strong": 0, "improving": 0, "steady": 1, "weakening": 2, "redflag": 3, "broken": 4}
    _HS_LABEL = {"strong": "Strong", "improving": "Improving", "steady": "Steady", "weakening": "Weakening",
                 "redflag": "Red flag", "broken": "Thesis broken"}

    def _signal_alerts(self, rows: List[Dict], cap: int = 150) -> None:
        """Push to holders/watchers (stock topics) when a stock's status changes
        meaningfully: to weakening / red flag / thesis broken, or back to
        improving / strong. The first run only records a baseline."""
        prev = self.state.get("hsPrev")
        now = {r["s"]: r["hs"] for r in rows if r.get("hs")}
        self.state["hsPrev"] = now
        if not prev or self.notify is None:
            return
        sent = 0
        for r in rows:
            old, new = prev.get(r["s"]), r.get("hs")
            if not old or not new or old == new:
                continue
            ro, rn = self._HS_RANK.get(old, 1), self._HS_RANK.get(new, 1)
            if not ((rn >= 2 and rn > ro) or (rn == 0 and ro >= 2)):
                continue
            name = (self.universe.get(r["s"]) or {}).get("name", r["s"])
            reason = (r.get("hsw") or [""])[0]
            self.notify.send(r["s"], f"{name}: now {self._HS_LABEL.get(new, new)}",
                             reason or f"Was {self._HS_LABEL.get(old, old)}", {"type": "signal"})
            sent += 1
            if sent >= cap:
                break
        if sent:
            log.info("signal alerts: %d stocks changed status", sent)

    def _growth_score_change(self, rows: List[Dict]) -> None:
        """gsd = Growth Score now minus about a month ago (weekly snapshots kept ~100 days)."""
        snaps = self.state.setdefault("gsHist", {})
        t = self.today.isoformat()
        self._snap_taken = False
        if not snaps or max(snaps) <= (self.today - timedelta(days=7)).isoformat():
            snaps[t] = {r["s"]: r["gs"] for r in rows if r.get("gs") is not None}
            self._snap_taken = True
        cutoff = (self.today - timedelta(days=45)).isoformat()
        for d in [d for d in snaps if d < cutoff]:
            del snaps[d]
        old = [d for d in snaps if d <= (self.today - timedelta(days=21)).isoformat()]
        if not old:
            return
        ref = snaps[max(old)]
        for r in rows:
            if r.get("gs") is not None and r["s"] in ref:
                r["gsd"] = r["gs"] - ref[r["s"]]

    def ml_model_date(self) -> Optional[str]:
        """Date the saved ML model was trained (None if there is none)."""
        import pickle
        try:
            with open(self.ML_CACHE, "rb") as fh:
                return pickle.load(fh)["date"]
        except Exception:
            return None

    def process_picks(self, rows: List[Dict], hist) -> None:
        """Monthly top-20 Multibagger Potential list (and ML list once it is
        switched on), saved with entry prices; a live track record since."""
        import picks as pk
        from bisect import bisect_right
        from statistics import median as _median

        month = self.today.strftime("%Y-%m")
        model_date = self.ml_model_date()
        if self.state.get("picksMonth") != month or self.state.get("picksRules") != pk.RULES:
            # Two separate pickers: the rules (no ML in it) and the ML model alone.
            items = pk.choose(rows, "mb")
            if items:
                self.store.set(f"picks/{month}", {"date": self.today.isoformat(), "kind": "rules", "items": items})
            ml_items = pk.choose([r for r in rows if pk.ml_eligible(r)], "ml", fill=False)  # never padded
            live = pk.ml_live_ok((self.store.get("picks/summary") or {}).get("months") or [], self.today)
            if not live:
                log.info("ML picker paused: its live lists mostly trailed the median stock")
            self.state["mlLive"] = live
            if ml_items and live and (self.state.get("mlEval") or {}).get("enabled"):
                self.store.set(f"picks/{month}-ml", {"date": self.today.isoformat(), "kind": "ml", "items": ml_items})
            self.state["picksMonth"] = month
            self.state["picksRules"] = pk.RULES
            self.state["picksMlModel"] = model_date
        elif model_date and self.state.get("picksMlModel") != model_date:
            # The ML model was retrained: refresh only the ML list with its new scores.
            ml_items = pk.choose([r for r in rows if pk.ml_eligible(r)], "ml", fill=False)
            if ml_items and self.state.get("mlLive", True) and (self.state.get("mlEval") or {}).get("enabled"):
                self.store.set(f"picks/{month}-ml", {"date": self.today.isoformat(), "kind": "ml", "items": ml_items})
                log.info("ML list refreshed after retraining: %d stocks", len(ml_items))
            self.state["picksMlModel"] = model_date
        docs = {k: v for k, v in self.store.list("picks") if k != "summary"}
        if not docs:
            return
        # 11. How many monthly lists each stock has been in (and since when).
        listed: Dict[str, List[str]] = {}
        for m, d in docs.items():
            if d.get("kind") == "ml":
                continue
            for it in d.get("items", []):
                listed.setdefault(it["s"], []).append(m[:7])
        for r in rows:
            ms = sorted(set(listed.get(r["s"], [])))
            if ms:
                r["pkm"], r["pkf"] = len(ms), ms[0]
        cache: Dict[str, tuple] = {}

        def series(sym):
            if sym not in cache:
                ds, cl, _ = hist.series(sym)
                cache[sym] = (ds, cl)
            return cache[sym]

        def price_on(sym, iso):
            ds, cl = series(sym)
            i = bisect_right(ds, iso) - 1
            return cl[i] if i >= 0 else None

        t = self.today.isoformat()

        def bench_since(iso):
            rets = []
            for s in self.universe:
                p0, p1 = price_on(s, iso), price_on(s, t)
                if p0 and p1:
                    rets.append(p1 / p0 - 1)
            return _median(rets) if len(rets) > 100 else None

        summary = pk.track(docs, price_on, bench_since, self.today, now={r["s"]: r for r in rows})
        summary["weights"] = pk.with_floors(pk.WEIGHTS)
        self.store.set("picks/summary", summary)
        log.info("picks: %d months tracked", len(summary["months"]))

    def process_screener(self, force: bool = False, chunk: int = 400) -> None:
        """Ratios for every stock -> screener/{n} docs (compact keys, ~400
        stocks each, to stay under Firestore's 1 MB document limit).
        Runs once per new trading day, or when forced (after a full load)."""
        import metrics

        trade_date, prices = metrics.latest_prices(self.nse, self.today)
        # Only a newer trading day triggers a rebuild: a missing latest price file
        # must not flip the date back and forth (each rebuild ~3,600 reads).
        if not force and (not trade_date or trade_date <= (self.state.get("screenerPriceDate") or "")):
            return
        companies = dict(self.store.list("companies"))
        rows = []
        ci_day = self.state.setdefault("ciRefresh", {})
        if ci_day.get("day") != self.today.isoformat():
            ci_day.clear()
            ci_day.update(day=self.today.isoformat(), n=0)
        ci_budget = max(0, 150 - ci_day["n"])
        numbers_queue: List[str] = []
        numbers_call: Dict[str, str] = {}
        backfill_ci = 0
        for sym, info in sorted(self.universe.items()):
            doc = companies.get(sym) or {}
            m = metrics.compute(doc.get("quarters", []), prices.get(sym), doc.get("dividends"), self.today)
            if not m and sym not in prices:
                continue
            if sym in prices and "p" not in m:
                m["p"] = round(prices[sym], 2)
            ci = doc.get("callInfo")
            # Also an empty {} left by old code (full writes always have "id",
            # so a company really without calls isn't re-read every day).
            stale_ci = ci is not None and "id" not in ci and (ci.get("date") or "credibility" in doc) \
                or ci is not None and ci.get("date") and "calls12" not in ci
            # ~15 reads each, so at most 150 refreshes a day (free read quota).
            if (ci is None and "credibility" in doc or stale_ci) and backfill_ci < ci_budget:
                backfill_ci += 1  # summarised before callInfo (or its newer fields) existed
                try:
                    ci = self._update_call_info(sym)
                except Exception as e:
                    log.warning("callInfo %s failed: %s", sym, e)
            for src, key in (("gRev", "gr"), ("gPat", "gp"), ("gMgn", "gm"), ("gDir", "gd"),
                             ("tone", "tn"), ("cred", "cr"), ("promise", "promise"),
                             ("toneTrend", "toneTrend"), ("calls12", "calls12"), ("gUp", "gup")):
                if (ci or {}).get(src) is not None:
                    m[key] = ci[src]
            if (ci or {}).get("date"):
                try:
                    m["lc"] = (self.today - date.fromisoformat(ci["date"][:10])).days
                except ValueError:
                    pass
            # Promise vs delivery: latest quarter's sales growth minus the growth
            # management guided; forward P/E on the growth it guided.
            if m.get("rg") is not None and m.get("gr") is not None:
                m["gdel"] = round(m["rg"] - m["gr"], 1)
            guided_g = next((x for x in (m.get("gp"), m.get("gr")) if x is not None), None)
            if m.get("pe") and guided_g is not None and guided_g > -50:
                m["fpe"] = round(m["pe"] / (1 + guided_g / 100), 1)
            nv = doc.get("newsView") or {}
            if nv.get("date") and nv.get("tone") is not None:
                try:
                    m["nd"] = (self.today - date.fromisoformat(nv["date"][:10])).days
                    m["nt"] = nv["tone"]
                    if nv.get("gg") is not None:
                        m["ngg"] = nv["gg"]
                except ValueError:
                    pass
            if info.get("sme"):
                m["sme"] = 1  # NSE SME platform: half-yearly results
            rows.append({"s": sym, **m})
            nums = doc.get("callNumbers") or {}
            if (ci or {}).get("date") and (not nums or nums.get("needsAi") or nums.get("v", 1) < __import__("call_numbers").VERSION
                                           or (nums.get("date") or "") < ci["date"][:10]):
                numbers_queue.append(sym)
                if ci.get("id"):
                    numbers_call[sym] = ci["id"]
        ci_day["n"] += backfill_ci
        self.state["numbersQueue"] = numbers_queue
        self.state["numbersCall"] = numbers_call
        sector_of = {s: (u.get("sector") or (companies.get(s) or {}).get("sector") or "")
                     for s, u in self.universe.items()}
        hist = None
        try:
            import prices as px
            hist = px.History.load(self.store, self.today)
            price_sig = px.all_signals(hist, list(self.universe), self.today)
        except Exception as e:
            log.warning("price signals failed: %s", e)
            price_sig = {}
        try:  # growth metrics + Growth Score (same rows, no extra reads/writes)
            import growth
            growth.enrich(rows, companies, sector_of, prices=price_sig)
        except Exception as e:
            log.warning("growth score failed: %s", e)
        try:
            outlook = self.ml_outlook(companies, sector_of)
            for r in rows:
                r.update(outlook.get(r["s"], {}))
        except Exception as e:
            log.warning("ML outlook failed: %s", e)
        try:  # red flags, compounding, smart money, multibagger score
            import flows as fl
            import picks as pk
            import quality
            flows_ = fl.Flows.load(self.store)
            t = self.today.isoformat()
            import sectors as sx
            flags = self.state.get("flags", {})
            for r in rows:
                doc = companies.get(r["s"]) or {}
                r.update(quality.checks(doc.get("quarters", []), doc.get("holding"), flags.get(r["s"], []),
                                        doc.get("callInfo"), self.today, long_run=doc.get("longRun")))
                r.update(flows_.signals(r["s"], t, r.get("mc")))
            self._growth_score_change(rows)
            secs = sx.compute(rows, sector_of)
            self.store.set("meta/sectors", {"date": t, "items": secs})
            by_sec = {x["name"]: x for x in secs}
            mood = sx.market_mood(rows, secs)
            if mood:
                mood_hist = self.state.setdefault("moodHist", {})  # not `hist` (price history)
                mood_hist[t] = mood["mood"]
                for d in sorted(mood_hist)[:-60]:
                    del mood_hist[d]
                self.store.set("meta/market", {"date": t, **mood,
                                               "history": [[d, mood_hist[d]] for d in sorted(mood_hist)]})
            # Your weights as set (not re-tuned from past winners: what worked
            # before needn't work again). The history test is still logged.
            weights = pk.regime_weights(pk.with_floors(pk.WEIGHTS),
                                        (mood or {}).get("regime"))
            # Industry threat check (new entrants, price wars): weekly, meta/threats.
            import threats as thr_mod
            threat_items = (self.store.get("meta/threats") or {}).get("items") or {}
            # Sector winners (Sector Tracker): yours this quarter, and the
            # app's latest pick (yesterday's table, one read).
            try:
                import tracker_themes as tt
                your_win = {w for x in tt.SECTORS for w in x["winners"]}
                app_win = {w for x in (self.store.get("meta/tracker") or {}).get("themes") or []
                           for w in x.get("winners") or []}
            except Exception:
                your_win, app_win = set(), set()
            for r in rows:
                sec = by_sec.get(sector_of.get(r["s"]) or "")
                if sec:
                    r["secs"], r["secl"] = sec["score"], sec["label"]
                industry = ((companies.get(r["s"]) or {}).get("profile") or {}).get("industry") or ""
                r["sec"], r["ind"] = sector_of.get(r["s"]) or "", industry
                if r["s"] in your_win:
                    r["yw"] = 1
                elif r["s"] in app_win:
                    r["aw"] = 1
                tv = threat_items.get(industry)  # after the industry is known
                level = thr_mod.effective_level(industry, tv)
                if level:
                    r["thr"] = level
                    r["thrw"] = (tv or {}).get("why") or ""
                if pk.is_cyclical(sector_of.get(r["s"]) or "", industry):
                    r["cyl"] = 1  # cyclical business: kept out of picks
                r.update(pk.forward(r))  # forward growth estimate and PEG (shown for every stock)
                r.update(pk.doubling(r))  # years to double sales / profit
                r.update(pk.score(r, weights))
                r.update(pk.health(r))
                # Would the picker buy it today? (failed checks) and the management score.
                r["pcf"] = pk.failed_checks(r)
                mg = pk.management_part(r)
                if mg is not None and r.get("lc") is not None and r["lc"] <= pk.MGMT_RECENT_DAYS:
                    r["mgp"] = round(mg)
            sec_pe: Dict[str, List[float]] = {}
            for r in rows:
                if r.get("pe") and r.get("sec"):
                    sec_pe.setdefault(r["sec"], []).append(r["pe"])
            from statistics import median as _med
            for r in rows:
                pes = sec_pe.get(r.get("sec") or "", [])
                spe = _med(pes) if len(pes) >= 5 else None
                if spe:
                    r["spe"] = round(spe, 1)
                ez = pk.entry_zone(r, spe)
                if ez:
                    r["ez"] = ez
                r.update(pk.conviction(r) or {})
            self._signal_alerts(rows)
            try:
                self._growth_alerts(rows)
            except Exception as e:
                log.warning("growth alerts failed: %s", e)
            self.state["gRepairFirst"] = [r["s"] for r in rows
                                          if any(r.get(k) is not None and r[k] <= 3 for k in ("gr", "gp"))]
            # Weekly news check: stocks near the picker list, plus your
            # holdings' and watchlists' usual suspects (growing, not cyclical).
            near = [r for r in rows if (r.get("gs") or 0) >= 55 and pk.growing_now(r) and not r.get("cyl")
                    and not r.get("cyc") and (r.get("mc") or 1e9) <= pk.MAX_MCAP]
            near.sort(key=lambda r: (r.get("mb") is None, -(r.get("gs") or 0)))
            self.state["newsQueue"] = [r["s"] for r in near[:150]]
            self.state["threatQueue"] = list(dict.fromkeys(r["ind"] for r in near[:150] if r.get("ind")))
            try:  # Sector Tracker: peers, sector numbers, guidance delivered, winners
                import tracker as trk
                names = {s_: (u.get("name") or s_) for s_, u in self.universe.items()}
                call_ids = {s_: ((d.get("callInfo") or {}).get("id") or "") for s_, d in companies.items()}
                model, report = None, None
                try:  # learn how you pick winners (tracker_themes), test it
                    import tracker_themes as tt
                    import winner_model as wm
                    snaps = self.state.setdefault("winnerSnaps", {})
                    if tt.YOUR_QUARTER not in snaps:  # freeze the numbers you judged on
                        by_sym = {r["s"]: r for r in rows}
                        snaps[tt.YOUR_QUARTER] = wm.snapshot(
                            by_sym, {s_ for x in tt.SECTORS for s_ in x["symbols"]})
                    model, report = wm.train_and_test(wm.labelled_sectors(snaps, {tt.YOUR_QUARTER: tt.SECTORS}))
                    log.info("winner model: found %d of %d of your winners (rule %d, chance %.0f) in %d sectors; %s",
                             report["model"], report["winners"], report["rule"], report["chance"],
                             report["sectors"], "used" if report["used"] else "not used yet")
                except Exception as e:
                    log.warning("winner model failed: %s", e)
                self.store.set("meta/tracker", trk.build(rows, companies, names, t, model, report))
                self.state["trackerQueue"] = [[s_, tid, call_ids.get(s_, "")]
                                              for s_, tid in trk.queue(rows, companies, call_ids)]
            except Exception as e:
                log.warning("sector tracker failed: %s", e)
            try:  # outlook history for the ML model (one entry per concall)
                self._record_outlook(rows, companies)
            except Exception as e:
                log.warning("outlook history failed: %s", e)
            # 7. AI bull/bear write-ups: top candidates, refreshed monthly.
            import thesis as th
            cut = (self.today - timedelta(days=30)).isoformat()
            ranked = sorted((r for r in rows if r.get("mb") is not None), key=lambda r: -r["mb"])[:80]
            self.state["thesisQueue"] = [
                {"symbol": r["s"], "name": (self.universe.get(r["s"]) or {}).get("name", r["s"]),
                 "facts": th.facts(r, companies.get(r["s"]) or {})}
                for r in ranked
                if ((companies.get(r["s"]) or {}).get("thesis") or {}).get("date", "") < cut]
            # 2. Weekly score history in each company doc (charts in the app).
            if getattr(self, "_snap_taken", False):
                n_hist = 0
                for r in rows:
                    if r.get("gs") is None:
                        continue
                    old = (companies.get(r["s"]) or {}).get("scoreHist") or []
                    point = [t, r.get("gs"), r.get("mb"), r.get("conf"), r.get("p")]
                    self.store.set(f"companies/{r['s']}", {"scoreHist": (old + [point])[-104:]}, merge=True)
                    n_hist += 1
                log.info("score history: %d companies updated", n_hist)
            try:  # well-known investors' bulk/block deals, last 2 years
                since = (self.today - timedelta(days=730)).isoformat()
                self.store.set("meta/superstars", {"date": t, "investors": fl.superstars(flows_, since)})
            except Exception as e:
                log.warning("superstars failed: %s", e)
            if hist is not None:
                self.process_picks(rows, hist)
        except Exception as e:
            log.warning("multibagger signals failed: %s", e)
        old_chunks = self.state.get("screenerChunks", 0)
        n = 0
        for n, i in enumerate(range(0, len(rows), chunk)):
            self.store.set(f"screener/{n}", {"asOf": trade_date, "items": rows[i:i + chunk]})
        n_chunks = (len(rows) + chunk - 1) // chunk
        for extra in range(n_chunks, old_chunks):
            self.store.set(f"screener/{extra}", {"asOf": trade_date, "items": []})
        self.state["screenerChunks"] = n_chunks
        self.state["screenerPriceDate"] = trade_date
        log.info("screener: %d stocks, prices of %s, %d docs", len(rows), trade_date, n_chunks)
        try:
            self._season(rows, companies)
        except Exception as e:
            log.warning("season stats failed: %s", e)
        try:
            self._saved_screens(rows)
        except Exception as e:
            log.warning("saved screens failed: %s", e)
        try:  # today's biggest gainers / losers and why
            self.process_movers(trade_date, rows, companies, sector_of, hist)
        except Exception as e:
            log.warning("movers failed: %s", e)

    def process_movers(self, trade_date: str, rows: List[Dict], companies: Dict[str, Dict],
                       sector_of: Dict[str, str], hist, minutes: float = 4) -> None:
        """meta/movers: top gainers and losers of the trading day (all stocks
        and large & mid caps), each with a reason built only from its own
        facts (results, concall, filings, deals, ex-dates, headlines, sector
        and market move); every stock's change; unusual activity (heavy
        trading, 52-week highs). Stocks moving 3%+ beyond the top lists are
        explained over the next runs (process_movers_more), so "your stocks
        today" can show why. Once per trading day."""
        import csv
        import io
        import statistics

        import movers as mv
        import prices as px

        if not trade_date or self.state.get("moversDate") == trade_date:
            return
        td = date.fromisoformat(trade_date)
        day = (hist.days.get(trade_date) if hist is not None else None) or px.fetch_day(self.nse, td)
        if not day:
            return
        earlier = sorted(d for d in (hist.days if hist is not None else {}) if d < trade_date)
        since = earlier[-1] if earlier else (td - timedelta(days=3 if td.weekday() == 0 else 1)).isoformat()
        by_row = {r["s"]: r for r in rows}
        mcap = {s: r.get("mc") for s, r in by_row.items() if r.get("mc")}
        ch = mv.changes(day, self.universe, mcap)
        if len(ch) < 500:
            return
        mkt = {"median": round(statistics.median(c["ch"] for c in ch.values()), 2)}
        try:  # Nifty 50 / Smallcap 250 change from NSE's public daily index file
            raw = self.nse.download(self.INDEX_URL.format(d=td.strftime("%d%m%Y")))
            for r in csv.DictReader(io.StringIO(raw.decode("utf-8", "replace"))):
                k = self.INDEX_KEYS.get((r.get("Index Name") or "").strip())
                if k in ("n50", "sc250"):
                    try:
                        mkt[k] = round(float(r["Change(%)"]), 2)
                    except (KeyError, ValueError):
                        pass
        except Exception as e:
            log.info("movers: index file: %s", str(e)[:100])
        vx, hi = {}, set()
        if hist is not None:
            for s in ch:
                ds, cl, vals = hist.series(s)
                if ds and ds[-1] == trade_date:
                    v = mv.volume_multiple(vals)
                    if v is not None:
                        vx[s] = v
                    if mv.high_52w(cl):
                        hi.add(s)
        names = {s: (self.universe.get(s) or {}).get("name", s) for s in ch}
        unusual = mv.unusual(ch, vx, hi, by_row, names)
        up, down = mv.top(ch)
        big_up, big_down = mv.top(ch, big=True)
        first = list(dict.fromkeys(up + down + big_up + big_down))
        sec_moves = mv.sector_moves(ch, sector_of)
        ctx = {"date": trade_date, "since": since, "mkt": mkt, "sec": sec_moves}
        items = self._explain_moves(first, ch, vx, companies.get, sector_of, ctx, minutes, headlines=True)
        out = {"date": trade_date, "mkt": mkt,
               "up": [items[s] for s in up if s in items], "down": [items[s] for s in down if s in items],
               "bigUp": [items[s] for s in big_up if s in items],
               "bigDown": [items[s] for s in big_down if s in items],
               "unusual": unusual,
               "chg": {s: round(c["ch"], 1) for s, c in ch.items()},
               "all": {s: mv.short(it, vx.get(s)) for s, it in items.items()}}
        self.store.set("meta/movers", mv.add_day(self.store.get("meta/movers"), out))
        self.state["moversDate"] = trade_date
        todo = mv.to_explain(ch, first, [u["s"] for u in unusual])
        self.state["moversMore"] = {**ctx, "todo": todo, "ch": {s: ch[s] for s in todo},
                                    "vx": {s: vx[s] for s in todo if s in vx},
                                    "secOf": {s: sector_of.get(s) or "" for s in todo}}
        log.info("movers %s: top lists explained (%d stocks), %d more to explain, %d unusual",
                 trade_date, len(items), len(self.state["moversMore"]["todo"]), len(unusual))

    def process_movers_more(self, minutes: float = 3) -> None:
        """The rest of the day's 3%+ movers (and unusual activity), a few
        dozen per run, with alerts to holders / followers of 5%+ moves."""
        import movers as mv

        st = self.state.get("moversMore") or {}
        todo = st.get("todo") or []
        if not todo:
            return
        ch = st["ch"]
        sector_of = st.get("secOf") or {}

        def company(sym, _=None):
            return self.store.get(f"companies/{sym}") or {}

        n = min(len(todo), max(10, int(minutes * 20)))
        batch, rest = todo[:n], todo[n:]
        items = self._explain_moves(batch, ch, st.get("vx") or {}, company, sector_of, st, minutes,
                                    headlines=True)
        done = [s for s in batch if s in items]
        st["todo"] = [s for s in batch if s not in items] + rest
        if len(done) < len(batch) and not done:
            st["fails"] = st.get("fails", 0) + 1
            if st["fails"] >= 3:
                st["todo"] = []  # give up for today
        if items:
            doc = self.store.get("meta/movers") or {}
            for d in doc.get("days", []):
                if d.get("date") == st["date"]:
                    allm = d.setdefault("all", {})
                    for s, it in items.items():
                        allm[s] = mv.short(it, (st.get("vx") or {}).get(s))
            self.store.set("meta/movers", doc)
        self.state["moversMore"] = st if st["todo"] else {}
        log.info("movers: %d more explained, %d left", len(done), len(st["todo"]))

    def _explain_moves(self, syms: List[str], ch: Dict[str, Dict], vx: Dict[str, float], company_of,
                       sector_of: Dict[str, str], ctx: Dict, minutes: float, headlines: bool) -> Dict[str, Dict]:
        """{sym: item} for these stocks (Gemini reasons, rule-based if it's
        down), and push alerts for big moves to each stock's followers."""
        import time as _t

        import flows as fl
        import headlines as hl
        import movers as mv
        import requests
        from summarize import QuotaExceeded

        deadline = _t.time() + minutes * 60
        trade_date, since, mkt, sec_moves = ctx["date"], ctx["since"], ctx["mkt"], ctx["sec"]
        deals: Dict[str, List[Dict]] = {}
        for m in sorted({trade_date[:7], since[:7]}):
            for e in fl.unpack(self.store.get(f"flows/{m}")):
                if e.get("s") in syms and e.get("d", "") >= since:
                    deals.setdefault(e["s"], []).append(e)
        session = requests.Session()
        asks, facts = [], {}
        for sym in syms:
            if _t.time() > deadline - 45:
                break
            c, name = ch[sym], (self.universe.get(sym) or {}).get("name", sym)
            news = (self.store.get(f"news/{sym}") or {}).get("items", [])
            heads = []
            if headlines:
                try:
                    heads = mv.fetch_headlines(name, self.today, session)
                except Exception as e:
                    log.info("movers headlines %s: %s", sym, str(e)[:80])
                    if "429" in str(e):
                        headlines = False  # the feed asks us to slow down: filings only for now
                _t.sleep(1.5)  # gentle on the feed
            sec = sector_of.get(sym) or ""
            sm = sec_moves.get(sec)
            lines, src = mv.facts(sym, c, company_of(sym) or {}, trade_date=trade_date, since=since,
                                  news=news, deals=deals.get(sym, []), headlines=heads, sector=sec,
                                  sector_move=tuple(sm) if sm else None, mkt=mkt, vx=vx.get(sym))
            facts[sym] = (lines, src, sec, tuple(sm) if sm else None)
            asks.append({"symbol": sym, "name": name, "facts": lines})
        why: Dict[str, Dict] = {}
        gemini_ok = True
        for i in range(0, len(asks), mv.BATCH):
            try:
                why.update(mv.explain(asks[i:i + mv.BATCH]))
            except QuotaExceeded as e:
                log.warning("movers: Gemini unavailable, rule-based reasons: %s", str(e)[:100])
                gemini_ok = False
                break
            except Exception as e:
                log.warning("movers batch failed, rule-based reasons: %s", str(e)[:150])
        items: Dict[str, Dict] = {}
        pushed = self.state.setdefault("moversPushed", {})
        if pushed.get("date") != trade_date:
            pushed.clear()
            pushed.update(date=trade_date, s=[])
        for sym, (lines, src, sec, sm) in facts.items():
            w = why.get(sym) or mv.rule_reason(lines, ch[sym]["ch"])
            name = (self.universe.get(sym) or {}).get("name", sym)
            items[sym] = mv.item(sym, ch[sym], name, sec, sm, vx.get(sym), w, src)
            msg = mv.push_text(hl.short_name(name).rstrip(" ."), ch[sym], vx.get(sym), w["reason"])
            if msg and sym not in pushed["s"]:
                self.notify.send(sym, msg[0], msg[1], {"type": "move", "date": trade_date})
                pushed["s"].append(sym)
        if not gemini_ok:
            log.info("movers: %d explained by rules", len(items))
        return items

    OH_KEYS = ("gr", "ob", "cx", "ce", "tg", "gd", "tn", "gup", "calls12")  # = ml.OUTLOOK_KEYS

    def _record_outlook(self, rows: List[Dict], companies: Dict[str, Dict]) -> None:
        """companies/{sym}.oh: management's outlook per concall date (guided
        growth, order book, capex, capacity, target), so the ML model sees
        what was known on each past date. Written only when it changes."""
        n = 0
        for r in rows:
            doc = companies.get(r["s"]) or {}
            d = ((doc.get("callInfo") or {}).get("date") or "")[:10]
            entry = {k: r[k] for k in self.OH_KEYS if r.get(k) is not None}
            if not d or not entry:
                continue
            oh = list(doc.get("oh") or [])
            new = {"d": d, **entry}
            if oh and oh[-1].get("d") == d:
                if oh[-1] == new:
                    continue
                oh[-1] = new  # numbers for that call arrived later
            elif oh and oh[-1].get("d", "") > d:
                continue
            else:
                oh.append(new)
            self.store.set(f"companies/{r['s']}", {"oh": oh[-16:]}, merge=True)
            n += 1
        if n:
            log.info("outlook history: %d companies updated", n)

    def process_outlook_backfill(self, minutes: float = 2, per_day: int = 150) -> None:
        """One-time: outlook entries for older concalls (guided growth from the
        guidance items of each call; order book / capex / targets read from
        each call's notes by Flash-Lite), after the latest calls are done."""
        import call_numbers as cn
        import growth as gw
        import guidance as gd
        import metrics
        import time as _t
        from summarize import QuotaExceeded

        st = self.state.setdefault("ohFill2", {"done": []})  # 2: + tone, guidance raised / cut, calls a year
        if st.get("finished") or self.state.get("numbersQueue"):
            return  # latest calls first
        day = self.today.isoformat()
        if st.get("day") != day:
            st.update(day=day, n=0)
        done = set(st["done"])
        todo = [s for s in sorted(self.universe) if s not in done]
        if not todo:
            st["finished"] = True
            log.info("outlook backfill: finished")
            return
        deadline = _t.time() + minutes * 60
        while todo and _t.time() < deadline and st["n"] < per_day:
            batch, todo = todo[:cn.BATCH], todo[cn.BATCH:]
            asks, pending = [], {}
            for sym in batch:
                doc = self.store.get(f"companies/{sym}") or {}
                calls = [c for _, c in self.store.list(f"companies/{sym}/concalls")
                         if c.get("v", 1) >= 2 and c.get("date")]
                if not calls:
                    continue
                items = [x for _, x in self.store.list(f"companies/{sym}/guidance")]
                all_dates = [date.fromisoformat(x["date"][:10]) for x in calls]
                streak = 0
                for c in sorted(calls, key=lambda c: c["date"])[-8:]:
                    cid = c.get("id") or c.get("period")
                    # What that call said: tone, guidance raised / cut, raises in a row, calls a year.
                    dirs = {x.get("direction") for x in c.get("guidanceDiff") or []}
                    gdir = -1 if "cut" in dirs else 1 if "raised" in dirs else 0 if dirs & {"reiterated", "new"} else None
                    streak = streak + 1 if gdir == 1 else 0
                    cd = date.fromisoformat(c["date"][:10])
                    talk = {"tn": gd._TONE.get(c.get("tone")), "gd": gdir, "gup": streak or None,
                            "calls12": sum(1 for x in all_dates if 0 <= (cd - x).days <= 365)}
                    gv = [m for m in (gd._mid(i) for i in items if i.get("metric") == "revenue_growth_yoy"
                                      and (i.get("callId") or i.get("madeIn")) == cid) if m is not None]
                    key = f"{sym}|{cid}"
                    nums = cn.from_call(c)
                    pending[key] = (sym, c["date"][:10], max(gv) if gv else None, nums, doc, talk)
                    if nums.get("needsAi"):
                        asks.append({"symbol": key, "name": self.universe[sym]["name"], "notes": cn.notes(c)})
            plans: Dict[str, Dict] = {}
            for i in range(0, len(asks), cn.BATCH):
                try:
                    plans.update(cn.extract(asks[i:i + cn.BATCH]))
                except QuotaExceeded as e:
                    log.warning("outlook backfill paused (quota): %s", str(e)[:120])
                    return  # this batch isn't marked done: redone next time
                except Exception as e:  # e.g. a timeout: redo this batch next run (up to 3 tries)
                    tries = st.setdefault("fails", {})
                    tries[batch[0]] = tries.get(batch[0], 0) + 1
                    log.warning("outlook backfill batch failed (try %d): %s", tries[batch[0]], str(e)[:200])
                    if tries[batch[0]] < 3:
                        return
            by_sym: Dict[str, List[Dict]] = {}
            for key, (sym, d, gr, nums, doc, talk) in pending.items():
                nums = {**nums, **plans.get(key, {})}
                qs = [q for q in doc.get("quarters") or [] if q.get("endDate", "9") < d]
                rev = metrics._ttm(qs, "revenue", 0) if qs else None
                e = {"d": d, **({"gr": round(gr, 1)} if gr is not None else {}),
                     **gw.visibility(nums, qs, {"rev": rev}),
                     **{k: v for k, v in talk.items() if v is not None}}
                e = {k: v for k, v in e.items() if k == "d" or k in self.OH_KEYS}
                if len(e) > 1:
                    by_sym.setdefault(sym, []).append(e)
            for sym, es in by_sym.items():
                doc = pending[next(k for k in pending if k.startswith(sym + "|"))][4]
                merged = {e["d"]: e for e in (doc.get("oh") or [])}
                for e in es:  # older entries gain the concall facts; live ones keep their numbers
                    merged[e["d"]] = {**e, **merged.get(e["d"], {})}
                self.store.set(f"companies/{sym}", {"oh": [merged[d] for d in sorted(merged)][-16:]}, merge=True)
            st["done"] += batch
            st["n"] += len(batch)
        log.info("outlook backfill: %d/%d companies", len(st["done"]), len(self.universe))

    def _update_call_info(self, sym: str, items: Optional[List[Dict]] = None,
                          calls: Optional[List[Dict]] = None) -> Dict:
        """Refresh companies/{sym}.callInfo (latest call tone, guidance, credibility).
        Pass calls/items already in memory to save Firestore reads."""
        if calls is None:
            calls = [c for _, c in self.store.list(f"companies/{sym}/concalls") if c.get("v", 1) >= 2]
        if items is None:
            items = [x for _, x in self.store.list(f"companies/{sym}/guidance")]
        info = gd.call_info(calls, items)
        # Merge-writes keep nested keys that are no longer produced (e.g. a
        # wrong guided-growth value): write every known key, None if absent.
        full = {k: None for k in ("date", "id", "type", "tone", "gDir", "gRev", "gPat", "gMgn", "cred",
                                  "calls12", "promise", "toneTrend", "gUp")}
        full.update(info)
        self.store.set(f"companies/{sym}", {"callInfo": full}, merge=True)
        if info.get("date") and self.state.setdefault("profiled", {}).get(sym) != info["date"]:
            q = self.state.setdefault("profileQueue", [])
            if sym not in q:
                q.append(sym)  # rewrite "future potential" from the new call
        return info

    def process_industry_threats(self, minutes: float = 3) -> None:
        """Weekly: competitive threat per industry (new entrants, price wars),
        for industries of stocks near the picker list (queued by the screener)."""
        import time as _t

        import requests
        import threats as th
        from summarize import QuotaExceeded

        queue = self.state.get("threatQueue") or []
        if not queue:
            return
        store = self.store.get("meta/threats") or {"items": {}}
        items = store.get("items", {})
        cutoff = (self.today - timedelta(days=th.REFRESH_DAYS)).isoformat()
        todo = [i for i in queue if (items.get(i) or {}).get("date", "") < cutoff]
        if not todo:
            return
        companies = None
        deadline, n = _t.time() + minutes * 60, 0
        session = requests.Session()
        while todo and _t.time() < deadline:
            batch, todo = todo[:th.BATCH], todo[th.BATCH:]
            if companies is None:  # concall concerns across each industry (one pass)
                companies = {s: d for s, d in self.store.list("companies")}
                self._industry_of = {s: ((d.get("profile") or {}).get("industry") or "") for s, d in companies.items()}
            asks = []
            for ind in batch:
                try:
                    heads = th.fetch(ind, self.today, session)
                except Exception as e:
                    log.info("threat news %s: %s", ind, str(e)[:80])
                    heads = []
                _t.sleep(1.5)
                asks.append({"industry": ind, "headlines": heads,
                             "concerns": th.concerns_for(ind, companies, self._industry_of)})
            try:
                judged = th.judge(asks)
            except QuotaExceeded as e:
                log.warning("industry threats paused (quota): %s", str(e)[:100])
                break
            except Exception as e:
                log.warning("industry threats batch failed: %s", e)
                continue
            for a in asks:
                j = judged.get(a["industry"])
                if j is not None:
                    items[a["industry"]] = {**j, "date": self.today.isoformat(),
                                            "news": [h["t"] for h in a["headlines"][:3]]}
                    n += 1
        self.store.set("meta/threats", {"date": self.today.isoformat(), "items": items})
        high = [k for k, v in items.items() if v.get("level") == 2]
        log.info("industry threats: %d judged; high: %s", n, ", ".join(high) or "none")

    def process_news_views(self, minutes: float = 3) -> None:
        """Weekly: recent news headlines quoting management, for stocks near the
        picker list (queued by the screener). Headlines and links only."""
        import time as _t

        import headlines as hl
        import requests
        from summarize import QuotaExceeded

        done = self.state.setdefault("newsDone", {})
        cutoff = (self.today - timedelta(days=hl.REFRESH_DAYS)).isoformat()
        if not self.state.get("newsQueue"):  # before the first screener rebuild: use the saved one
            import picks as pk
            rows = [r for _, d in self.store.list("screener") for r in d.get("items", [])]
            near = [r for r in rows if (r.get("gs") or 0) >= 55 and pk.growing_now(r) and not r.get("cyl")
                    and not r.get("cyc") and (r.get("mc") or 1e9) <= pk.MAX_MCAP]
            near.sort(key=lambda r: (r.get("mb") is None, -(r.get("gs") or 0)))
            self.state["newsQueue"] = [r["s"] for r in near[:150]]
        queue = [s for s in self.state.get("newsQueue", []) if s in self.universe and done.get(s, "") < cutoff]
        if not queue:
            return
        deadline, n = _t.time() + minutes * 60, 0
        session = requests.Session()
        while queue and _t.time() < deadline:
            batch, queue = queue[:hl.BATCH], queue[hl.BATCH:]
            got = {}
            for sym in batch:
                try:
                    got[sym] = hl.fetch(self.universe[sym]["name"], self.today, session)
                except Exception as e:
                    log.info("news %s: %s", sym, str(e)[:100])
                    got[sym] = None
                _t.sleep(1.5)  # gentle on the feed
            ask = [{"symbol": s, "name": self.universe[s]["name"], "items": it} for s, it in got.items() if it]
            judged = {}
            if ask:
                try:
                    judged = hl.read(ask)
                except QuotaExceeded as e:
                    log.warning("news views paused (quota): %s", str(e)[:120])
                    break
                except Exception as e:
                    log.warning("news views batch failed: %s", e)
                    continue
            for sym, items in got.items():
                if items is None:
                    continue
                self.store.set(f"companies/{sym}", {"newsView": hl.view(items, judged.get(sym), self.today)},
                               merge=True)
                done[sym] = self.today.isoformat()
                n += 1
        self.state["newsDone"] = {s: d for s, d in done.items() if d >= (self.today - timedelta(days=60)).isoformat()}
        log.info("news views: %d companies updated, %d still queued", n, len(queue))

    def process_tracker(self, minutes: float = 3) -> None:
        """Sector Tracker numbers (beds, stores, AUM ...) from each peer's
        latest concall, queued by the screener build; merged into meta/tracker."""
        import call_numbers as cn
        import time as _t

        import tracker as trk
        from summarize import QuotaExceeded

        queue = self.state.get("trackerQueue") or []
        if not queue:
            return
        deadline, done = _t.time() + minutes * 60, 0
        doc = None
        while queue and _t.time() < deadline:
            batch, queue = queue[:trk.BATCH], queue[trk.BATCH:]
            asks, meta = [], {}
            for sym, tid, cid in batch:
                theme = trk.theme_by_id(tid)
                call = self.store.get(f"companies/{sym}/concalls/{cid}") if cid and theme else None
                if not call:
                    continue
                meta[sym] = (tid, cid, call.get("period"))
                asks.append({"symbol": sym, "name": (self.universe.get(sym) or {}).get("name", sym),
                             "theme": theme["name"], "kpis": theme["kpis"], "notes": cn.notes(call)})
            if not asks:
                continue
            try:
                got = trk.extract(asks)
            except QuotaExceeded as e:
                log.warning("sector tracker paused (quota): %s", str(e)[:100])
                queue = batch + queue
                break
            except Exception as e:  # e.g. a timeout: try this batch again next run (up to 3 tries)
                tries = self.state.setdefault("trackerFails", {})
                tries[batch[0][0]] = tries.get(batch[0][0], 0) + 1
                log.warning("sector tracker batch failed (try %d): %s", tries[batch[0][0]], str(e)[:200])
                if tries[batch[0][0]] < 3:
                    queue = batch + queue
                    break
                continue
            if doc is None:
                doc = self.store.get("meta/tracker") or {}
            for sym, data in got.items():
                tid, cid, period = meta[sym]
                data.update(theme=tid, callId=cid, period=period, v=trk.VERSION)
                self.store.set(f"companies/{sym}", {"tracker": data}, merge=True)
                trk.merge(doc, sym, tid, data)
                done += 1
        self.state["trackerQueue"] = queue
        if doc is not None and done:
            self.store.set("meta/tracker", doc)
        log.info("sector tracker: %d companies updated, %d queued", done, len(queue))

    def process_call_numbers(self, minutes: float = 2) -> None:
        """Order book, capex, capacity and targets from each company's latest
        concall summary (companies queued by the daily screener build)."""
        import call_numbers as cn
        import time as _t
        from summarize import QuotaExceeded

        queue = [s for s in self.state.get("numbersQueue", []) if s in self.universe]
        if not queue:
            return
        deadline = _t.time() + minutes * 60
        done = 0
        while queue and _t.time() < deadline:
            batch, queue = queue[:cn.BATCH], queue[cn.BATCH:]
            found, ask = {}, []
            known = self.state.get("numbersCall", {})
            for sym in batch:
                last = self.store.get(f"companies/{sym}/concalls/{known[sym]}") if known.get(sym) else None
                if last is None:  # older callInfo without the call id: list them (more reads)
                    calls = [c for _, c in self.store.list(f"companies/{sym}/concalls")
                             if c.get("v", 1) >= 2 and c.get("kind", "earnings") in ("earnings", "analyst")]
                    if not calls:
                        continue
                    last = max(calls, key=lambda c: c.get("date") or "")
                found[sym] = cn.from_call(last)
                if found[sym].get("needsAi"):
                    ask.append({"symbol": sym, "name": self.universe[sym]["name"], "notes": cn.notes(last)})
            if ask:
                try:
                    plans = cn.extract(ask)
                except QuotaExceeded as e:
                    log.warning("concall numbers paused (quota): %s", str(e)[:120])
                    self.state["numbersQueue"] = batch + queue
                    break
                except Exception as e:  # e.g. a timeout: try this batch again next run (up to 3 tries)
                    tries = self.state.setdefault("numbersFails", {})
                    tries[batch[0]] = tries.get(batch[0], 0) + 1
                    log.warning("concall numbers batch failed (try %d): %s", tries[batch[0]], str(e)[:200])
                    if tries[batch[0]] < 3:
                        self.state["numbersQueue"] = batch + queue
                        break
                    plans = {}
                for a in ask:
                    if a["symbol"] in plans:
                        found[a["symbol"]].update(plans[a["symbol"]])
                        found[a["symbol"]].pop("needsAi", None)
            for sym, nums in found.items():
                if not nums.get("needsAi"):
                    self.store.set(f"companies/{sym}", {"callNumbers": nums}, merge=True)
                    done += 1
            self.state["numbersQueue"] = queue
        log.info("concall numbers: %d companies done, %d queued", done, len(self.state.get("numbersQueue", [])))

    def process_guidance_repair(self, per_day: int = 300) -> None:
        """One-time fix across all companies: guidance stated as a multiple
        ("1.2x-1.5x of industry growth") was stored and checked as a %.
        Fix unit/target text, reset wrong met/missed, recompute callInfo."""
        st = self.state.setdefault("gRepair", {"done": []})
        if st.get("finished"):
            return
        day = self.today.isoformat()
        if st.get("day") != day:
            st.update(day=day, n=0)
        done = set(st["done"])
        # Companies showing a guided growth of 3% or less are likely multiples
        # mis-read as %: fix those first.
        if "gRepairFirst" not in self.state:  # first run: find them in the saved screener (~6 reads)
            sus = []
            for _, doc in self.store.list("screener"):
                sus += [r["s"] for r in doc.get("items", [])
                        if any(r.get(k) is not None and r[k] <= 3 for k in ("gr", "gp"))]
            self.state["gRepairFirst"] = sus
        first = [s for s in self.state.get("gRepairFirst", []) if s in self.universe and s not in done]
        todo = list(dict.fromkeys(first + [s for s in sorted(self.universe) if s not in done]))
        fixed = 0
        for sym in todo:
            if st["n"] >= per_day and sym not in first:  # likely-wrong ones: always fixed now
                break
            st["n"] += 1
            items = self.store.list(f"companies/{sym}/guidance")
            changed = False
            for gid, it in items:
                if gd.is_multiple(it) and (it.get("unit") != "x" or it.get("status") in ("met", "missed")
                                           or not (it.get("target") or "").endswith("x")):
                    it.update(unit="x", target=gd.format_target({**it, "unit": "x"}))
                    if it.get("status") in ("met", "missed"):
                        it["status"], it["actual"] = "pending", None
                    self.store.set(f"companies/{sym}/guidance/{gid}", it)
                    changed = True
                    fixed += 1
            if changed:
                self._update_call_info(sym, [it for _, it in items])
                # The concall summaries keep their own "guidance changes" lines:
                # rewrite the wrong "1.2–1.5%" strings to "1.2–1.5x" there too.
                wrong = {}
                for _, it in items:
                    if gd.is_multiple(it):
                        right = gd.format_target({**it, "unit": "x"})
                        wrong[right[:-1] + "%"] = right
                for cid, call in self.store.list(f"companies/{sym}/concalls"):
                    diffs = call.get("guidanceDiff") or []
                    new = [{**d, **{k: wrong.get(d.get(k), d.get(k)) for k in ("before", "now")}} for d in diffs]
                    if new != diffs:
                        self.store.set(f"companies/{sym}/concalls/{cid}", {"guidanceDiff": new}, merge=True)
            done.add(sym)
        st["done"] = sorted(done)
        if len(done) >= len(self.universe):
            st["finished"] = True
        log.info("guidance repair: %d items fixed today, %d/%d companies checked", fixed, len(done), len(self.universe))

    def process_theses(self, minutes: float = 3) -> None:
        """AI bull / bear / watch for the top Multibagger candidates."""
        import thesis as th
        import time as _t
        from summarize import QuotaExceeded

        queue = self.state.get("thesisQueue") or []
        if not queue or not os.environ.get("GEMINI_API_KEY"):
            return
        deadline = _t.time() + minutes * 60
        done = 0
        while queue and _t.time() < deadline:
            batch, queue = queue[:th.BATCH], queue[th.BATCH:]
            try:
                got = th.write(batch)
            except QuotaExceeded as e:
                log.warning("theses paused (quota): %s", str(e)[:120])
                queue = batch + queue
                break
            except Exception as e:
                log.warning("thesis batch failed: %s", e)
                continue
            for sym, t in got.items():
                self.store.set(f"companies/{sym}", {"thesis": {**t, "date": self.today.isoformat()}}, merge=True)
                done += 1
        self.state["thesisQueue"] = queue
        log.info("theses: %d written, %d queued", done, len(queue))

    def process_profiles(self, minutes: float = 4) -> None:
        """'About', 'future potential' and sector for every company (Gemini
        Flash-Lite, 8 companies per request). Biggest companies first; a
        company is redone when a newer concall has been summarised."""
        import company_profile as cp
        import time as _t
        from summarize import QuotaExceeded

        if not os.environ.get("GEMINI_API_KEY"):
            return
        done = self.state.setdefault("profiled", {})
        queue = [s for s in self.state.get("profileQueue", []) if s in self.universe]
        fresh = sorted((s for s in self.universe if s not in done and s not in queue),
                       key=lambda s: -(self.universe[s].get("mcap") or 0))
        sectors = sorted({u["sector"] for u in self.universe.values() if u.get("sector")}) or [
            "Financial Services", "Information Technology", "Healthcare", "FMCG", "Capital Goods",
            "Automobile and Auto Components", "Chemicals", "Construction", "Power", "Realty",
            "Metals & Mining", "Oil Gas & Consumable Fuels", "Consumer Durables", "Services",
            "Telecommunication", "Textiles", "Media Entertainment & Publication", "Consumer Services",
            "Construction Materials", "Diversified", "Forest Materials"]
        deadline = _t.time() + minutes * 60
        n = 0
        todo = queue + fresh
        while todo and _t.time() < deadline:
            batch, todo = todo[:cp.BATCH], todo[cp.BATCH:]
            items, call_dates = [], {}
            for sym in batch:
                u = self.universe[sym]
                notes = ""
                if sym in queue:
                    calls = [c for _, c in self.store.list(f"companies/{sym}/concalls")
                             if c.get("v", 1) >= 2 and c.get("kind", "earnings") in ("earnings", "analyst")]
                    if calls:
                        last = max(calls, key=lambda c: c.get("date") or "")
                        notes, call_dates[sym] = cp.concall_notes(last), last.get("date") or ""
                items.append({"symbol": sym, "name": u["name"], "sector": u.get("sector"), "notes": notes})
            try:
                got = cp.describe(items, sectors)
            except QuotaExceeded as e:
                log.warning("profiles paused (quota): %s", str(e)[:120])
                break
            except Exception as e:
                log.warning("profile batch failed: %s", e)
                continue
            for sym in batch:
                prof = got.get(sym)
                if not prof:
                    continue
                sector = self.universe[sym].get("sector") or prof["sector"]
                if not self.universe[sym].get("sector") and prof["sector"]:
                    self.universe[sym]["sector"] = prof["sector"]
                    self.state.setdefault("aiSectors", {})[sym] = prof["sector"]
                prof.update(v=cp.VERSION, at=self.today.isoformat(),
                            basis="concall" if call_dates.get(sym) else "general")
                self.store.set(f"companies/{sym}", {"profile": prof, "sector": sector}, merge=True)
                done[sym] = call_dates.get(sym, "")
                if sym in self.state.get("profileQueue", []):
                    self.state["profileQueue"].remove(sym)
                n += 1
        if n:
            log.info("profiles: %d written, %d still to do", n,
                     len([s for s in self.universe if s not in done]) + len(self.state.get("profileQueue", [])))

    def _saved_screens(self, rows: List[Dict]) -> None:
        """Users' saved screens (screens/{id}): push 'screen_{id}' when a
        stock newly qualifies. First evaluation only records members."""
        screens = self.store.list("screens")
        by_sym = {r["s"]: r for r in rows}
        pushes = 0
        for sid, sc in screens[:2000]:
            filters = sc.get("filters") or {}
            sector, n500, caps = sc.get("sector"), sc.get("n500"), set(sc.get("caps") or [])

            def ok(sym, r):
                info = self.universe.get(sym, {})
                if sector and info.get("sector") != sector:
                    return False
                if n500 and not info.get("n500"):
                    return False
                if caps and info.get("cap") not in caps:
                    return False
                for k, rng in filters.items():
                    v = r.get(k)
                    if v is None:
                        return False
                    lo, hi = (rng + [None, None])[:2] if isinstance(rng, list) else (None, None)
                    if lo is not None and v < lo or hi is not None and v > hi:
                        return False
                return True

            members = sorted(s for s, r in by_sym.items() if ok(s, r))
            before = sc.get("members")
            if before is not None:
                new = [s for s in members if s not in set(before)]
                if new:
                    names = ", ".join(self.universe.get(s, {}).get("name", s) for s in new[:3])
                    more = f" and {len(new) - 3} more" if len(new) > 3 else ""
                    self.notify.send_topic(f"screen_{sid}", f"New in your screen '{sc.get('name', '')}'",
                                           names + more, {"type": "screen", "screen": sid})
                    pushes += 1
            self.store.set(f"screens/{sid}", {"members": members[:500], "count": len(members),
                                              "checkedAt": now_ist().isoformat()}, merge=True)
        if screens:
            log.info("saved screens: %d checked, %d alerts", len(screens), pushes)

    def _season(self, rows: List[Dict], companies: Dict[str, Dict]) -> None:
        """Results-season scoreboard -> meta/season."""
        from statistics import median
        counts: Dict[str, int] = {}
        for r in rows:
            if r.get("q"):
                counts[r["q"]] = counts.get(r["q"], 0) + 1
        live = [q for q, n in counts.items() if n >= 50]
        if not live:
            return
        season = max(live, key=_pkey)
        cur = [r for r in rows if r.get("q") == season]

        def med(vals):
            vals = [v for v in vals if v is not None]
            return round(median(vals), 1) if vals else None

        def share(vals):
            vals = [v for v in vals if v is not None]
            return round(sum(1 for v in vals if v > 0) / len(vals) * 100) if vals else None

        sectors: Dict[str, List[Dict]] = {}
        for r in cur:
            sec = self.universe.get(r["s"], {}).get("sector") or ""
            if sec:
                sectors.setdefault(sec, []).append(r)
        sector_rows = sorted([
            {"sector": sec, "n": len(v), "rg": med(x.get("rg") for x in v),
             "pg": med(x.get("pg") for x in v), "ebm": med(x.get("ebm") for x in v)}
            for sec, v in sectors.items() if len(v) >= 3
        ], key=lambda x: -(x["pg"] if x["pg"] is not None else -999))

        def reaction(sym):
            for q in (companies.get(sym) or {}).get("quarters", [])[:1]:
                if q.get("period") == season:
                    return q.get("reaction")
            return None

        sizable = [r for r in cur if (r.get("mc") or 0) >= 1000 and r.get("pg") is not None]
        movers = [dict(s=r["s"], r=reaction(r["s"]), pg=r.get("pg")) for r in cur]
        movers = [m for m in movers if m["r"] is not None]
        pick = lambda r: {"s": r["s"], "rg": r.get("rg"), "pg": r.get("pg"), "mc": r.get("mc")}
        self.store.set("meta/season", {
            "season": season, "updatedAt": now_ist().isoformat(),
            "reported": len(cur), "total": len(self.universe),
            "revGrewPct": share(r.get("rg") for r in cur), "profitGrewPct": share(r.get("pg") for r in cur),
            "medianRevGrowth": med(r.get("rg") for r in cur), "medianProfitGrowth": med(r.get("pg") for r in cur),
            "sectors": sector_rows,
            "topProfit": [pick(r) for r in sorted(sizable, key=lambda r: -r["pg"])[:15]],
            "worstProfit": [pick(r) for r in sorted(sizable, key=lambda r: r["pg"])[:15]],
            "bestReaction": sorted(movers, key=lambda m: -m["r"])[:10],
            "worstReaction": sorted(movers, key=lambda m: m["r"])[:10],
        })
        log.info("season %s: %d reported", season, len(cur))

    # ----------------------------------------------------------- transcripts

    # Transcript index: transcripts/{sym} = {items: [{url, filed, period, done}]}
    # One earnings-call transcript per quarter, last TRANSCRIPT_QUARTERS
    # quarters. state["trPending"][sym] = {"n": pending, "latest": bool}.

    @staticmethod
    def _classify_call(filed: date) -> Tuple[str, str]:
        """(period, kind). The first transcript within ~75 days of a quarter end
        is that quarter's earnings call; others are analyst/investor calls."""
        qend = ann.latest_quarter_end_before(filed)
        kind = "earnings" if (filed - qend).days <= 75 else "analyst"
        return quarter_label(qend), kind

    def _merge_transcripts(self, sym: str, found: List[Dict]) -> None:
        path = f"transcripts/{sym}"
        doc = self.store.get(path) or {}
        by_url: Dict[str, Dict] = {i["url"]: i for i in doc.get("items", [])}
        # Investor presentations / press releases: keep the latest few.
        for f in [f for f in found if f.get("doc")]:
            if f["url"] in by_url:
                continue
            filed = date.fromisoformat(f["filed"][:10])
            period = quarter_label(ann.latest_quarter_end_before(filed))
            tag = {"presentation": "pres", "interview": "int"}.get(f["doc"], "pr")
            by_url[f["url"]] = {"id": f"{period}-{tag}-{filed.strftime('%m%d')}", "period": period,
                                "kind": f["doc"], "url": f["url"], "filed": f["filed"][:10], "done": False}
        found = [f for f in found if not f.get("doc")]
        earnings_periods = {i["period"] for i in by_url.values() if i.get("kind") == "earnings"}
        cutoff = (self.today - timedelta(days=TRANSCRIPT_DAYS)).isoformat()
        for f in sorted(found, key=lambda x: x["filed"]):
            if f["url"] in by_url or f["filed"][:10] < cutoff:
                continue
            filed = date.fromisoformat(f["filed"][:10])
            period, kind = self._classify_call(filed)
            if kind == "earnings" and period in earnings_periods:
                kind = "analyst"  # a second call in the same results window
            if kind == "earnings":
                earnings_periods.add(period)
            cid = period if kind == "earnings" else f"{period}-{filed.strftime('%m%d')}"
            by_url[f["url"]] = {"id": cid, "period": period, "kind": kind, "url": f["url"],
                                "filed": f["filed"][:10], "done": False}
        calls = sorted((i for i in by_url.values() if i.get("kind") in ("earnings", "analyst")),
                       key=lambda i: i["filed"], reverse=True)[:MAX_CALLS]
        # No concall / analyst meet lately: the latest investor presentation and
        # results press release are the only word from management, so read them.
        recent = (self.today - timedelta(days=NO_CALL_DAYS)).isoformat()
        n_docs = MAX_DOCS if any(c["filed"] >= recent for c in calls) else max(MAX_DOCS, DOC_FALLBACK)
        docs = []
        for kind in DOC_KINDS:
            docs += sorted((i for i in by_url.values() if i.get("kind") == kind),
                           key=lambda i: i["filed"], reverse=True)[:n_docs]
        items = sorted(calls + docs, key=lambda i: i["filed"], reverse=True)
        if items != doc.get("items"):
            self.store.set(path, {"symbol": sym, "items": items})
        self._set_pending(sym, items)

    @staticmethod
    def _wanted(items: List[Dict]) -> List[Dict]:
        """What we summarise: each company's MAX_CALLS newest concalls, plus any
        presentation / press release kept for companies without a recent call."""
        calls = [i for i in items if i.get("kind", "earnings") in ("earnings", "analyst")]
        docs = [i for i in items if i.get("kind") in DOC_KINDS]
        if docs:
            newest = max(d["filed"] for d in docs)
            since = (date.fromisoformat(newest[:10]) - timedelta(days=NO_CALL_DAYS)).isoformat()
            if any(c["filed"] >= since for c in calls):
                docs = []  # a recent concall says more than slides
        return sorted(calls, key=lambda i: i["filed"], reverse=True)[:MAX_CALLS] + docs

    def _set_pending(self, sym: str, items: List[Dict]) -> None:
        pend = self.state.setdefault("trPending", {})
        wanted = self._wanted(items)
        n = sum(1 for i in wanted if not i.get("done"))
        if n:
            pend[sym] = {"n": n, "latest": not wanted[0].get("done")}
        else:
            pend.pop(sym, None)

    def index_transcripts(self, sym: str) -> None:
        """Find a company's earnings-call transcripts for the last ~5 quarters."""
        try:
            items = self.nse.announcements(self.today - timedelta(days=480), self.today, symbol=sym)
        except Exception as e:
            log.warning("transcript history for %s failed: %s", sym, e)
            return
        found = []
        for a in items:
            desc, text, url = a.get("desc") or "", a.get("attchmntText") or "", a.get("attchmntFile") or ""
            filed = parse_nse_datetime(a.get("an_dt") or a.get("sort_date"))
            if not filed or not url.lower().endswith(".pdf"):
                continue
            if ann.is_transcript(desc, text) and _doc_kind(desc, text) != "interview":
                found.append({"url": url, "filed": filed.date().isoformat()})
            elif (dk := _doc_kind(desc, text)):
                found.append({"url": url, "filed": filed.date().isoformat(), "doc": dk})
        self._merge_transcripts(sym, found)
        self.state.setdefault("trIndexed", [])
        if sym not in self.state["trIndexed"]:
            self.state["trIndexed"].append(sym)

    def index_remaining_transcripts(self, minutes: float) -> None:
        """Companies whose results history loaded before transcript indexing
        existed: index them too (time-boxed, biggest first)."""
        import time as _t
        deadline = _t.time() + minutes * 60
        done = set(self.state.get("trIndexed", []))
        todo = sorted((s for s in self.universe if s not in done),
                      key=lambda s: -float(self.universe[s].get("mcap") or 0))
        n = 0
        for s in todo:
            if _t.time() > deadline:
                break
            self.index_transcripts(s)
            n += 1
        if n:
            log.info("transcripts indexed for %d more companies (%d/%d)", n,
                     len(self.state.get("trIndexed", [])), len(self.universe))

    def flush_transcripts(self) -> None:
        # One-time migration of the old flat queue into the per-company index.
        old = self.state.pop("transcriptQueue", None) or []
        for q in old:
            self._new_transcripts.setdefault(q["symbol"], []).append({"url": q["url"], "filed": q["filed"]})
        for sym, found in self._new_transcripts.items():
            if sym in self.universe:
                self._merge_transcripts(sym, found)
        self._new_transcripts = {}
        pend = self.state.get("trPending", {})
        for sym in [s for s in pend if s not in self.universe]:
            del pend[sym]

    # ---------------------------------------------------------- full Q&A

    def _queue_qa(self, sym: str, cid: str, url: str, filed: str) -> None:
        q = self.state.setdefault("qaQueue", [])
        if not any(x[0] == sym and x[1] == cid for x in q):
            q.append([sym, cid, url, filed])

    def process_qa(self, minutes: float = 6) -> None:
        """Every analyst question + answer of each summarised call (Flash-Lite).
        Newest calls of the biggest companies first. Existing summaries are
        queued once from the transcript index."""
        from summarize import QuotaExceeded, full_qa, pdf_text
        import time as _t

        if not os.environ.get("GEMINI_API_KEY"):
            return
        if not self.state.get("qaMigrated"):
            for sym, tdoc in self.store.list("transcripts"):
                for it in tdoc.get("items", []):
                    if it.get("done") and it.get("kind", "earnings") in ("earnings", "analyst"):
                        self._queue_qa(sym, it.get("id", it["period"]), it["url"], it["filed"])
            self.state["qaMigrated"] = True
            log.info("Q&A: queued %d existing calls", len(self.state.get("qaQueue", [])))
        q = self.state.get("qaQueue", [])
        q.sort(key=lambda x: (x[3] < (self.today - timedelta(days=120)).isoformat(),
                              -float(self.universe.get(x[0], {}).get("mcap") or 0), x[3]))
        deadline = _t.time() + minutes * 60
        n = 0
        while q and _t.time() < deadline:
            sym, cid, url, filed = q[0]
            path = f"companies/{sym}/concalls/{cid}"
            doc = self.store.get(path)
            if not doc or doc.get("v", 1) < 2 or doc.get("qaV") == QA_VERSION:
                q.pop(0)
                continue
            try:
                text = pdf_text(self.nse.download(url))
                qa = full_qa(text, name=self.universe.get(sym, {}).get("name", sym), symbol=sym,
                             period=doc.get("period") or cid)
            except QuotaExceeded as e:
                log.warning("Q&A paused (quota): %s", str(e)[:120])
                break
            except Exception as e:
                log.warning("Q&A %s %s failed: %s", sym, cid, e)
                tries = doc.get("qaTries", 0) + 1
                self.store.set(path, {"qaTries": tries}, merge=True)
                entry = q.pop(0)
                if tries < 3:
                    q.append(entry)  # retry later; give up after 3 tries
                continue
            if qa:  # nested merge: replaces only summary.en.qa
                self.store.set(path, {"summary": {"en": {"qa": qa}}, "qaV": QA_VERSION, "qaCount": len(qa)},
                               merge=True)
            q.pop(0)
            n += 1
        if n or q:
            log.info("Q&A: %d calls done this run, %d waiting", n, len(q))

    def process_transcripts(self) -> None:
        """Summarise pending transcripts: every company's latest call first
        (biggest companies first), then earlier quarters. Time-boxed."""
        from summarize import QuotaExceeded, pdf_text, summarise
        import time as _t

        self.flush_transcripts()
        if not self.state.get("liteRetry"):
            # Older calls failed on a Flash-Lite bug and were given up after 3
            # tries: put them back in the queue once.
            n = 0
            for sym, tdoc in self.store.list("transcripts"):
                items = tdoc.get("items", [])
                changed = False
                for it in items:
                    if it.get("done") and it.get("tries"):
                        it["done"], it["tries"] = False, 0
                        changed = True
                        n += 1
                if changed:
                    self.store.set(f"transcripts/{sym}", tdoc)
                    self._set_pending(sym, items)
            self.state["liteRetry"] = True
            log.info("re-queued %d calls that failed on the Flash-Lite bug", n)
        if self.state.get("callLimit") != MAX_CALLS:
            # Only the newest MAX_CALLS concalls per company are summarised:
            # recount the queue and drop older calls from the Q&A queue.
            pend = self.state["trPending"] = {}
            wanted_ids = set()
            for sym, tdoc in self.store.list("transcripts"):
                if sym not in self.universe:
                    continue
                items = tdoc.get("items", [])
                self._set_pending(sym, items)
                wanted_ids |= {(sym, i.get("id", i["period"])) for i in self._wanted(items)}
            qa = self.state.get("qaQueue", [])
            self.state["qaQueue"] = [x for x in qa if (x[0], x[1]) in wanted_ids]
            self.state["callLimit"] = MAX_CALLS
            log.info("call limit %d: %d companies pending, Q&A queue %d -> %d", MAX_CALLS,
                     len(pend), len(qa), len(self.state["qaQueue"]))
        deadline = _t.time() + SUMMARY_MINUTES * 60
        done = failures_in_a_row = 0
        pend = self.state.setdefault("trPending", {})

        def order():
            return sorted(pend, key=lambda s: (not pend[s].get("latest"),
                                               -float(self.universe.get(s, {}).get("mcap") or 0)))

        while pend and done < self.max_summaries and failures_in_a_row < 5 and _t.time() < deadline:
            sym = order()[0]
            tdoc = self.store.get(f"transcripts/{sym}") or {"items": []}
            items = tdoc.get("items", [])
            item = next((i for i in self._wanted(items) if not i.get("done")), None)  # newest pending first
            if item is None:
                pend.pop(sym, None)
                continue
            period, url = item["period"], item["url"]
            cid, kind = item.get("id", period), item.get("kind", "earnings")
            filed = date.fromisoformat(item["filed"])
            path = f"companies/{sym}/concalls/{cid}"
            existing = self.store.get(path)
            if existing and existing.get("v", 1) >= SUMMARY_VERSION:
                item["done"] = True
                self.store.set(f"transcripts/{sym}", tdoc)
                self._set_pending(sym, items)
                continue
            company = self.store.get(f"companies/{sym}") or {}
            all_docs = [c for _, c in self.store.list(f"companies/{sym}/concalls") if c.get("v", 1) >= 2]
            is_doc = kind in DOC_KINDS
            # Calls are compared with calls; documents with documents of the same kind.
            all_calls = [c for c in all_docs if (c.get("kind") == kind) if is_doc] if is_doc else \
                [c for c in all_docs if c.get("kind", "earnings") in ("earnings", "analyst")]
            earlier = [c for c in all_calls if (c.get("date") or "") < item["filed"]]
            prev = max(earlier, key=lambda c: c.get("date") or "") if earlier else None
            try:
                text = pdf_text(self.nse.download(url))
                if len(text) < 2000:
                    raise ScannedPdf("transcript text too short (scanned PDF?)")
                label = {"earnings": period, "analyst": f"{period} (analyst / investor call)",
                         "presentation": f"{period} investor presentation",
                         "press_release": f"{period} press release",
                         "interview": f"{period} management interview"}.get(kind, period)
                result = summarise(text, name=self.universe[sym]["name"], symbol=sym, period=label,
                                   doc="call" if not is_doc else kind,
                                   previous=prev, lite=filed < self.today - timedelta(days=3))
            except QuotaExceeded:
                log.warning("Gemini quota reached; %d companies still have pending transcripts", len(pend))
                break
            except Exception as e:
                log.warning("transcript %s failed: %s", url, e)
                item["tries"] = item.get("tries", 0) + 1
                if isinstance(e, ScannedPdf):
                    # Retrying never helps, and it says nothing about NSE or
                    # Gemini: skip it without stopping the other companies.
                    item["done"] = item["unreadable"] = True
                else:
                    failures_in_a_row += 1
                if item["tries"] >= 3:
                    item["done"] = True  # give up on unreadable transcripts
                self.store.set(f"transcripts/{sym}", tdoc)
                self._set_pending(sym, items)
                continue

            call_date = filed
            try:
                if result.get("callDate"):
                    cd = date.fromisoformat(result["callDate"][:10])
                    if filed - timedelta(days=20) <= cd <= filed:
                        call_date = cd
            except ValueError:
                pass
            for g in result.get("guidanceItems", []):
                g.update(madeIn=period, callId=cid, target=gd.format_target(g))
                if gd.is_multiple(g):
                    g["unit"] = "x"
            guidance_all = self.store.list(f"companies/{sym}/guidance")
            prev_id = (prev or {}).get("id") or (prev or {}).get("period")
            prev_guidance = [x for _, x in guidance_all
                             if prev and (x.get("callId") or x.get("madeIn")) == prev_id]
            gdiff = gd.diff(result.get("guidanceItems", []), prev_guidance) if prev else []
            doc = {
                "v": SUMMARY_VERSION, "id": cid, "kind": kind, "period": period,
                "callType": ("investor_presentation" if kind == "presentation" else
                             "press_release" if kind == "press_release" else
                             "media_interview" if kind == "interview" else
                             result.get("callType") or ("earnings_call" if kind == "earnings" else "analyst_meet")),
                "date": call_date.isoformat(), "filed": item["filed"], "transcriptUrl": url,
                "tone": result.get("tone", "neutral"), "toneChange": result.get("toneChange") or None,
                "summary": result.get("summary", {}), "model": _model_name(),
                "changes": result.get("changes") if prev else None,
                "previousPeriod": (prev.get("id") or prev.get("period")) if prev else None,
                "guidanceDiff": gdiff,
            }
            self.store.set(path, doc)
            if not is_doc:  # then capture every Q&A question in a separate pass
                self._queue_qa(sym, cid, url, item["filed"])
                wanted = self._wanted(items)
                if wanted and wanted[0] is item:  # the newest call: its forward numbers
                    import call_numbers as cn
                    nums = cn.from_call(doc)
                    prev = company.get("callNumbers") or {}
                    if prev.get("orderBookCr") and prev.get("callId") != nums.get("callId"):
                        nums["prevOrderBookCr"] = prev["orderBookCr"]
                    self.store.set(f"companies/{sym}", {"callNumbers": nums}, merge=True)
            for gid, gx in guidance_all:  # replace this call's guidance items
                if (gx.get("callId") or gx.get("madeIn")) == cid and gx.get("status") != "superseded":
                    self.store.set(f"companies/{sym}/guidance/{gid}", {"madeIn": period, "metric": "other",
                                                                     "statement": "", "status": "superseded"})
            for i, g in enumerate(result.get("guidanceItems", [])):
                status, actual = gd.evaluate(g, company.get("quarters", []))
                g["status"] = status
                if actual is not None:
                    g["actual"] = f"{actual:g}"
                self.store.set(f"companies/{sym}/guidance/{cid}-{i}", g)
            all_g = [x for _, x in self.store.list(f"companies/{sym}/guidance") if x.get("status") != "superseded"]
            if company:
                self.store.set(f"companies/{sym}", {"credibility": gd.credibility(all_g)}, merge=True)

            # An older call was added after a newer one: refresh the newer
            # call's "what changed" and guidance diff against this one.
            later = [c for c in all_calls if (c.get("date") or "") > doc["date"]]
            if later:
                nxt = min(later, key=lambda c: c.get("date") or "")
                prev_of_next = next((c for c in all_calls
                                     if (c.get("id") or c.get("period")) == nxt.get("previousPeriod")), None)
                if prev_of_next is None or (prev_of_next.get("date") or "") < doc["date"]:
                    self._recompare(sym, doc, nxt, all_g)
            if company:
                # all_docs was read before this summary: add it instead of re-reading.
                known = [c for c in all_docs if (c.get("id") or c.get("period")) != cid] + [doc]
                self._update_call_info(sym, all_g, calls=known)

            if filed >= self.today - timedelta(days=60):
                self.add_event(call_date, {"symbol": sym, "type": "concall", "period": cid,
                                           "hasSummary": True,
                                           "note": f"{period} {'earnings' if kind == 'earnings' else 'analyst / investor'} call · summary ready"})
            item["done"] = True
            self.store.set(f"transcripts/{sym}", tdoc)
            self._set_pending(sym, items)
            done += 1
            failures_in_a_row = 0
            n_flags = len(((result.get("summary") or {}).get("en") or {}).get("redFlags", []))
            cuts = [g for g in gdiff if g["direction"] in ("cut", "dropped")]
            if filed >= self.today - timedelta(days=2):
                self.counters["summaries"] = self.counters.get("summaries", 0) + 1
                tops = [h for h in (((result.get("summary") or {}).get("en") or {}).get("highlights") or [])[:2] if h]
                body = (" • ".join(t[:110] for t in tops) if tops else "Detailed summary, guidance and Q&A") \
                    + (f" · {n_flags} red flags" if n_flags else "")
                if cuts:
                    c0 = cuts[0]
                    body = (f"Guidance {c0['direction']}: {c0['label']} {c0['targetPeriod']} "
                            f"{c0.get('before', '')} → {c0.get('now', 'withdrawn')}. ") + body
                self.notify.send(sym, f"{self.universe[sym]['name']} {period} "
                                      f"{'concall' if kind == 'earnings' else 'analyst call'} summary ready",
                                 body, {"type": "concall", "period": cid})
            log.info("%s %s concall summarised", sym, cid)
        log.info("concalls: %d summarised this run; %d companies still pending", done, len(pend))

    def _recompare(self, sym: str, prev_doc: Dict, nxt: Dict, guidance: List[Dict]) -> None:
        from summarize import QuotaExceeded, compare
        pid, nid = prev_doc.get("id") or prev_doc["period"], nxt.get("id") or nxt["period"]
        prev_items = [g for g in guidance if (g.get("callId") or g.get("madeIn")) == pid]
        cur_items = [g for g in guidance if (g.get("callId") or g.get("madeIn")) == nid]
        update = {"previousPeriod": pid, "guidanceDiff": gd.diff(cur_items, prev_items)}
        try:
            ch = compare(prev_doc, nxt, name=self.universe[sym]["name"], symbol=sym)
            if ch:
                update["changes"] = ch
        except QuotaExceeded:
            pass
        self.store.set(f"companies/{sym}/concalls/{nid}", update, merge=True)

    # --------------------------------------------------------------- morning

    def morning_alerts(self) -> None:
        if self.state.get("morningDate") == self.today.isoformat():
            return
        self.state["morningDate"] = self.today.isoformat()
        doc = self.store.get(f"calendar/{week_id(self.today)}") or {}
        for e in doc.get("events", []):
            if e.get("date") != self.today.isoformat() or e.get("done") or e.get("symbol") not in self.universe:
                continue
            when = f" at {e['time']}" if e.get("time") else ""
            if e["type"] == "concall":
                self.notify.send(e["symbol"], f"{e['name']} concall today{when}",
                                 "Summary will appear in the app once the transcript is filed.",
                                 {"type": "concall_today"})
            elif e["type"] == "investor_meet":
                self.notify.send(e["symbol"], f"{e['name']} investor meet today{when}",
                                 e.get("note") or "Analyst / investor conference", {"type": "investor_meet"})
            else:
                self.notify.send(e["symbol"], f"{e['name']} results expected today",
                                 "Board meeting to approve quarterly results.", {"type": "results_today"})


def _model_name() -> str:
    import summarize
    return summarize._last_model or summarize._resolved or summarize.MODEL or "gemini"


def load_universe(store: Store) -> Dict[str, Dict[str, str]]:
    doc = store.get("meta/companies")
    if doc and doc.get("items"):
        return {i["symbol"]: {"symbol": i["symbol"], "name": i["name"], "sector": i.get("sector", ""),
                              "n500": "1" if i.get("n500") else "", "mcap": i.get("mcap"),
                              "cap": i.get("cap"), **({"sme": "1"} if i.get("sme") else {})}
                for i in doc["items"]}
    return load_csv_universe()


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true", help="write JSON to ./out, no push")
    p.add_argument("--out", default=str(HERE / "out"))
    p.add_argument("--symbols", help="comma-separated NSE symbols to limit the run")
    p.add_argument("--days", type=int, default=2, help="look-back window for new filings")
    p.add_argument("--backfill", action="store_true", help="backfill history for --symbols now")
    p.add_argument("--backfill-all", action="store_true",
                   help="one-off: load history for every remaining stock in this run")
    p.add_argument("--morning", action="store_true", help="send today's alerts")
    p.add_argument("--refresh-universe", action="store_true", help="force refresh of the NSE stock list")
    p.add_argument("--max-summaries", type=int, default=int(os.environ.get("MAX_SUMMARIES", "25")))
    p.add_argument("--skip-transcripts", action="store_true")
    p.add_argument("--no-history", action="store_true", help="skip the automatic backfill steps")
    args = p.parse_args()

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("pypdf").setLevel(logging.ERROR)  # font-encoding noise
    store: Store = LocalStore(args.out) if args.dry_run else FirestoreStore()
    nse = NseClient()
    try:
        universe = load_universe(store)
        symbols = [s.strip().upper() for s in args.symbols.split(",")] if args.symbols else None
        pipe = Pipeline(store, nse, Notifier(dry_run=args.dry_run), universe, args.max_summaries)
    except Exception as e:
        if _quota_error(e):  # free daily quota used up: wait quietly for the reset
            log.warning("Firestore free quota is used up; this run waits for the daily reset "
                        "(about 13:30 IST). (%s)", str(e)[:100])
            return
        raise
    reads_used, _ = pipe.used()
    if reads_used >= READ_HARD and not args.dry_run:
        log.warning("%d reads used today (limit kept at %d so the app keeps working); "
                    "skipping this run until the daily reset", reads_used, READ_HARD)
        return

    if args.morning:
        try:
            pipe.morning_alerts()
            pipe.save_state()
        except Exception as e:
            if not _quota_error(e):
                raise
            log.warning("Firestore free daily quota is used up; morning alerts skipped (%s)", str(e)[:120])
        return
    quota_hit = False
    import time as _t
    run_end = _t.time() + float(os.environ.get("RUN_MINUTES", "50")) * 60
    # Safety net: if any step hangs, stop with an error well before GitHub's
    # job limit so the finally-block below still saves the run's progress.
    import signal

    def _overtime(signum, frame):
        # Steps catch errors and carry on, so one alarm could be swallowed:
        # use up the time budget (every later step skips) and keep firing
        # each minute until the run reaches its final save.
        nonlocal run_end
        run_end = _t.time() - 1
        signal.alarm(60)
        raise TimeoutError("run exceeded its time budget (a step hung)")
    if hasattr(signal, "SIGALRM"):
        signal.signal(signal.SIGALRM, _overtime)
        signal.alarm(int((float(os.environ.get("RUN_MINUTES", "50")) + 12) * 60))

    def left() -> float:
        """Minutes left in this run's time budget (GitHub kills the job later)."""
        return (run_end - _t.time()) / 60

    try:
        if not symbols:
            pipe.refresh_universe(force=args.refresh_universe)
            pipe.sync_company_list()
        else:
            pipe.universe = {s: universe.get(s, {"symbol": s, "name": s, "sector": ""}) for s in symbols}
        _step('process_results', pipe.process_results, args.days)
        _step('process_deals', pipe.process_deals, args.days)
        _step('process_shareholding', pipe.process_shareholding, args.days)
        if args.backfill and symbols:
            pipe.backfill(symbols, minutes=600)
        elif args.backfill_all:
            pipe.backfill(minutes=330, refresh_ratios_every=400)
            pipe.save_state()
            pipe.process_screener(force=True)
        _step('process_board_meetings', pipe.process_board_meetings)
        _step("process_announcements", pipe.process_announcements, args.days,
              history=not args.no_history and not symbols
              and pipe.budget_ok("announcement history", write_limit=WRITE_SOFT - 3000))
        if not symbols:
            _step('process_corporate_actions', pipe.process_corporate_actions)
        pipe.flush_calendar()
        pipe.flush_news()
        pipe.flush_activity()
        pipe.flush_orders()
        if not symbols:
            _step('process_ipos', pipe.process_ipos)
        pipe.process_pending_reactions()
        if not args.skip_transcripts:
            pipe.process_transcripts()
            pipe.flush_calendar()
            pipe.save_state()  # checkpoint: never lose finished summaries
        # Small weekly AI jobs before the backlog work, which uses up the free
        # Gemini allowance most mornings.
        if not symbols and pipe.budget_ok("news views"):
            try:
                pipe.process_news_views(min(float(os.environ.get("NEWS_MINUTES", "3")), left() - 18))
            except Exception as e:
                log.warning("news views failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("industry threats", read_limit=READ_SOFT - 4000):
            try:
                pipe.process_industry_threats(min(float(os.environ.get("THREAT_MINUTES", "3")), left() - 18))
            except Exception as e:
                log.warning("industry threats failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("sector tracker"):
            try:
                pipe.process_tracker(min(float(os.environ.get("TRACKER_MINUTES", "3")), left() - 18))
            except Exception as e:
                log.warning("sector tracker failed: %s", e)
            pipe.save_state()
        if not args.skip_transcripts and not symbols and pipe.budget_ok("Q&A", write_limit=WRITE_SOFT + 4000):
            try:
                pipe.process_qa(min(float(os.environ.get("QA_MINUTES", "8")), left() - 20))
            except Exception as e:
                log.warning("Q&A failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("concall numbers"):
            try:
                pipe.process_call_numbers(min(float(os.environ.get("NUMBERS_MINUTES", "2")), left() - 18))
            except Exception as e:
                log.warning("concall numbers failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("outlook backfill", read_limit=READ_SOFT - 8000):
            try:  # one-time: older calls' outlook for the ML model
                pipe.process_outlook_backfill(min(2.0, left() - 18))
            except Exception as e:
                log.warning("outlook backfill failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("SME weekly prices"):
            try:  # one-time: 2 years of SME weekly prices for the ML picker
                pipe.process_sme_weekly(min(4.0, left() - 18))
            except Exception as e:
                log.warning("SME weekly prices failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("guidance repair", read_limit=READ_SOFT - 6000):
            try:  # one-time: multiples like "1.5x industry growth" were stored as %
                pipe.process_guidance_repair()
            except Exception as e:
                log.warning("guidance repair failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("theses"):
            try:  # bull / bear / watch for the top Multibagger candidates
                pipe.process_theses(min(float(os.environ.get("THESIS_MINUTES", "3")), left() - 18))
            except Exception as e:
                log.warning("theses failed: %s", e)
            pipe.save_state()
        if not symbols and pipe.budget_ok("profiles"):
            try:
                pipe.process_profiles(min(float(os.environ.get("PROFILE_MINUTES", "4")), left() - 18))
                pipe.sync_company_list()  # sectors filled in by profiles
            except Exception as e:
                log.warning("profiles failed: %s", e)
            pipe.save_state()
        if not symbols and left() > 30 and pipe.budget_ok("ML training", read_limit=READ_SOFT - 6000):
            try:  # weekly: retrain and re-test the ML model (it publishes only if it passes)
                pipe.process_ml_training()
            except Exception as e:
                import traceback
                log.warning("ML training failed: %s\n%s", e, traceback.format_exc(limit=6))
            pipe.save_state()
        if not symbols and left() > 12:
            try:  # daily closes, two years back (a few runs to fill)
                pipe.process_prices(minutes=min(float(os.environ.get("PRICE_MINUTES", "6")), left() - 10))
            except Exception as e:
                log.warning("prices failed: %s", e)
            pipe.save_state()
        if not symbols and left() > 10:
            try:  # 10 years of weekly prices for the ML model (fills over a few days)
                pipe.process_weekly_prices(minutes=min(float(os.environ.get("WEEKLY_MINUTES", "6")), left() - 8))
            except Exception as e:
                log.warning("weekly prices failed: %s", e)
            pipe.save_state()
        if not symbols and left() > 8:
            try:  # Portfolio > Performance: index history + compact weekly prices
                pipe.process_index_history(minutes=min(3.0, left() - 6))
                pipe.process_price_chunks()
                pipe.process_fmv_2018()
            except Exception as e:
                log.warning("portfolio price history failed: %s", e)
            pipe.save_state()
        if not symbols and left() > 10:
            try:  # insider trades + bulk/block deals since 2018 (fills over a few days)
                pipe.process_flows(minutes=min(float(os.environ.get("FLOWS_MINUTES", "4")), left() - 8))
            except Exception as e:
                log.warning("flows failed: %s", e)
            pipe.save_state()

        # Catch-up history last, with whatever time is left in this run.
        if not args.backfill_all and not args.backfill and not args.no_history and not symbols \
                and left() > 8 and pipe.budget_ok("history backfill"):
            before = len(pipe.backfilled)
            pipe.backfill(minutes=min(BACKFILL_MINUTES, (left() - 6) * 0.7))
            pipe.enrich_remaining(minutes=min(10, left() - 5))
            if len(pipe.backfilled) // 300 > before // 300:
                pipe.state["screenerPriceDate"] = None  # ratios refresh on the next run
            pipe.save_state()
        if not symbols and not args.backfill_all and left() > 10 and pipe.budget_ok("deep history") \
                and len(pipe.backfilled & set(pipe.universe)) >= len(pipe.universe) * 0.95:
            try:  # results back to 2018-19 for the ML model, once current history is loaded
                pipe.process_deep_history(minutes=min(float(os.environ.get("DEEP_MINUTES", "20")), left() - 8))
            except Exception as e:
                log.warning("deep history failed: %s", e)
            pipe.save_state()
        if not symbols:
            try:  # after summaries, so the day's concall/guidance filters are current
                import picks as _pk
                # Rebuild now (not only on a new trading day) when the screener
                # or the picking rules changed, so new picks appear right away.
                retrained = pipe.ml_model_date() not in (None, pipe.state.get("picksMlModel"))
                first = (pipe.state.get("screenerV") != 10 or pipe.state.get("picksRules") != _pk.RULES
                         or retrained) \
                    and pipe.budget_ok("screener rebuild", read_limit=READ_SOFT - 5000)
                pipe.process_screener(force=first)
                pipe.state["screenerV"] = 10  # 10: half-year / concall growth for ex-SME and new listings
            except Exception as e:  # ratios must never block results/summaries
                log.warning("screener failed: %s", e)
            if left() > 12 and pipe.budget_ok("movers"):
                try:  # why the day's other 3%+ movers moved (+ alerts)
                    pipe.process_movers_more(min(3.0, left() - 10))
                except Exception as e:
                    log.warning("movers (more) failed: %s", e)
                pipe.save_state()
        if not symbols:
            pipe.process_digest()
            pipe.process_weekly()
            now = now_ist()
            if (now.hour, now.minute) >= (7, 50):
                pipe.morning_alerts()  # once a day: concalls / results today
    except ReadCap as e:
        log.warning("stopping this run: %s (resumes after the daily reset)", e)
        return
    except Exception as e:
        if _quota_error(e):
            quota_hit = True
            log.warning("Firestore free daily quota is used up; stopping this run quietly. "
                        "It resets at about 13:30 IST and the next run continues. (%s)", str(e)[:120])
            return
        raise
    finally:
        if hasattr(signal, "SIGALRM"):
            signal.alarm(0)  # never interrupt the final save
        try:
            r, w = pipe.used()
            log.info("firestore usage today: %d reads, %d writes", r, w)
            top = sorted(pipe.read_by_step.items(), key=lambda kv: -kv[1])[:8]
            log.info("reads this run by step: %s", ", ".join(f"{k} {v}" for k, v in top))
            if not quota_hit:  # writes would only fail (slowly) until the reset
                pipe.save_state()
        except Exception as e:
            if not _quota_error(e):
                raise
            log.warning("could not save state (quota): %s", str(e)[:120])


class ScannedPdf(ValueError):
    """A transcript PDF with no text layer (a scanned image)."""


def _step(name, fn, *a, **k):
    """Run one NSE-fed step; a brief NSE outage must not stop summaries."""
    try:
        return fn(*a, **k)
    except Exception as e:
        if _quota_error(e):
            raise
        log.warning("%s skipped this run (NSE error, retried next run): %s", name, str(e)[:160])


class Processed:
    """Keys already handled (filings, deals, flags...), oldest first.

    Stored as 12-character fingerprints so many fit in the state doc, and
    trimmed from the oldest end (a plain set trimmed arbitrary entries, so
    recent filings could be processed, and alerted, twice)."""

    def __init__(self, items=()):
        self._d: Dict[str, None] = {}
        for k in items:
            self._d[self._fp(k)] = None

    @staticmethod
    def _fp(key: str) -> str:
        # Already a fingerprint (from a saved state) or a raw key.
        if len(key) == 12 and ":" not in key:
            return key
        return hashlib.sha1(key.encode()).hexdigest()[:12]

    def __contains__(self, key) -> bool:
        return self._fp(key) in self._d

    def add(self, key: str) -> None:
        fp = self._fp(key)
        self._d.pop(fp, None)
        self._d[fp] = None  # most recent at the end

    def __len__(self) -> int:
        return len(self._d)

    def dump(self, limit: int) -> List[str]:
        return list(self._d)[-limit:]


class ReadCap(Exception):
    """The pipeline's own daily read cap (READ_HARD) was reached."""


def _profile_reads(store, counts: Dict[str, int]) -> None:
    """Attribute every Firestore read to the pipeline step that made it
    (the nearest Pipeline method named process_*/flush_*/backfill/...)."""
    steps = ("process_", "flush_", "backfill", "enrich", "save_state", "refresh_universe",
             "sync_company_list", "morning_alerts", "_ml_train", "ml_outlook")

    def caller() -> str:
        f = sys._getframe(2)
        while f is not None:
            name = f.f_code.co_name
            if name.startswith(steps) or name in steps:
                return name
            f = f.f_back
        return "other"

    def wrap(fn, per_call):
        def inner(*a, **k):
            before = store.reads
            out = fn(*a, **k)
            step = caller()
            counts[step] = counts.get(step, 0) + (store.reads - before)
            return out
        return inner

    store.get = wrap(store.get, 1)
    store.list = wrap(store.list, None)


def _quota_error(e: BaseException) -> bool:
    msg = f"{type(e).__name__} {e}"
    return any(x in msg for x in ("RESOURCE_EXHAUSTED", "ResourceExhausted", "Quota exceeded",
                                  "ServiceUnavailable", "UNAVAILABLE", "DeadlineExceeded",
                                  "Deadline Exceeded"))


if __name__ == "__main__":
    main()
