import sys
from datetime import date, datetime, timedelta
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).parents[1]))

import announcements as ann  # noqa: E402
import guidance as gd  # noqa: E402
from notify import Notifier, topic_for  # noqa: E402
from store import LocalStore  # noqa: E402
from xbrl import Quarter, merge_quarters, parse_xbrl, pct_change, quarter_label  # noqa: E402

FIX = Path(__file__).parent / "fixtures"


# ------------------------------------------------------------------- xbrl


# A good business, growing every quarter, with a recent upbeat concall:
# the picker's quality / durable-growth / management checks all pass.
QUAL = {"roce": 22, "ebm": 15, "npm": 9, "lc": 30, "tn": 1, "gd": 0, "conf": 75,
        "qs": [{"rg": 20, "pg": 15}] * 4, "oip": 5, "spk": 26, "npy": 8,
        "yrs": 6, "gyrs": 4, "r3y": 20, "pdy": 0, "mdd": 1, "qrec": 8, "liq": 5,
        "gr": 30}  # management guides 30%: on course to double sales in ~3 years

def test_parse_xbrl_picks_quarter_contexts_and_converts_to_crore():
    qs = parse_xbrl((FIX / "sample_results.xml").read_bytes())
    assert [q.period for q in qs] == ["Q2FY27", "Q2FY26"]
    cur, ago = qs
    assert cur.consolidated is True
    assert cur.revenue == 1200.0
    # EBITDA = PBT + finance + D&A - other income = 200 + 10 + 30 - 20
    assert cur.ebitda == 220.0
    assert cur.otherIncome == 20.0 and cur.financeCost == 10.0 and cur.pbt == 200.0
    assert cur.pat == 145.0  # attributable to owners, not total PAT
    assert cur.eps == 12.35 or cur.eps == 12.34  # float rounding
    assert ago.revenue == 1000.0
    assert pct_change(cur.revenue, ago.revenue) == 20.0


@pytest.mark.parametrize("d,label", [
    (date(2026, 6, 30), "Q1FY27"), (date(2026, 9, 30), "Q2FY27"),
    (date(2026, 12, 31), "Q3FY27"), (date(2027, 3, 31), "Q4FY27"),
])
def test_quarter_label(d, label):
    assert quarter_label(d) == label


def test_merge_keeps_consolidated_over_standalone():
    existing = [{"period": "Q2FY27", "endDate": "2026-09-30", "revenue": 100, "consolidated": True}]
    new = [Quarter("Q2FY27", "2026-09-30", 90, None, None, None, consolidated=False),
           Quarter("Q1FY27", "2026-06-30", 80, None, None, None, consolidated=False)]
    out = merge_quarters(existing, new)
    assert [q["period"] for q in out] == ["Q2FY27", "Q1FY27"]
    assert out[0]["revenue"] == 100


def test_pct_change_edge_cases():
    assert pct_change(None, 1) is None
    assert pct_change(1, 0) is None
    assert pct_change(-50, -100) == 50.0


# -------------------------------------------------------------- guidance

def _quarters():
    # FY26 and FY27 quarters: FY27 revenue 20% higher, margin 20%.
    qs = []
    for fy, rev in ((26, 100.0), (27, 120.0)):
        for qn, end in ((1, "06-30"), (2, "09-30"), (3, "12-31"), (4, "03-31")):
            year = 2000 + fy if qn == 4 else 2000 + fy - 1
            qs.append({"period": f"Q{qn}FY{fy}", "endDate": f"{year}-{end}",
                       "revenue": rev, "ebitda": rev * 0.2, "pat": rev * 0.1})
    return sorted(qs, key=lambda q: q["endDate"], reverse=True)


def test_guidance_quarter_and_full_year():
    qs = _quarters()
    assert gd.evaluate({"metric": "revenue_growth_yoy", "low": 18, "targetPeriod": "Q2FY27"}, qs) == ("met", 20.0)
    assert gd.evaluate({"metric": "revenue_growth_yoy", "low": 25, "high": 28, "targetPeriod": "FY27"}, qs) == ("missed", 20.0)
    assert gd.evaluate({"metric": "ebitda_margin", "low": 20.3, "targetPeriod": "FY27"}, qs)[0] == "met"  # tolerance
    assert gd.evaluate({"metric": "ebitda_margin", "low": 20, "targetPeriod": "Q1FY28"}, qs) == ("pending", None)
    assert gd.evaluate({"metric": "other", "targetPeriod": "FY27"}, qs) == ("pending", None)


def test_credibility_and_target_format():
    items = [{"status": "met"}, {"status": "met"}, {"status": "missed"}, {"status": "pending"}]
    assert gd.credibility(items) == {"score": 67, "met": 2, "missed": 1, "pending": 1}
    assert gd.format_target({"metric": "ebitda_margin", "low": 15, "high": 18}) == "15–18%"
    assert gd.format_target({"metric": "revenue_growth_yoy", "low": 20, "high": None}) == "≥ 20%"


# --------------------------------------------------------- announcements

def test_classify_announcements():
    desc = "Analysts/Institutional Investor Meet/Con. Call Updates"
    assert ann.is_transcript(desc, "Transcript of the earnings conference call held on Nov 12, 2026")
    assert not ann.is_concall_intimation(desc, "Transcript of the earnings conference call")
    assert ann.is_concall_intimation(desc, "Intimation of earnings call scheduled on 25th November, 2026 at 4:00 PM IST")
    assert not ann.is_concall_intimation(desc, "Audio recording of the earnings call")


@pytest.mark.parametrize("text,expected", [
    ("call scheduled on 25th November, 2026 at 4:00 PM", date(2026, 11, 25)),
    ("call on November 25, 2026", date(2026, 11, 25)),
    ("meeting on 25-11-2026", date(2026, 11, 25)),
    ("letter dated 1st Nov 2026; call on 3rd December 2026", date(2026, 12, 3)),
    ("call on 29th October, 2826", None),
])
def test_find_date(text, expected):
    assert ann.find_date(text, not_before=date(2026, 11, 21)) == expected


@pytest.mark.parametrize("text,expected", [
    ("at 4:00 PM IST", "16:00"), ("at 11.30 a.m.", "11:30"), ("at 16:30 hrs", "16:30"), ("at 4.00", "16:00"),
])
def test_find_time(text, expected):
    assert ann.find_time(text) == expected


def test_latest_quarter_end_before():
    assert ann.latest_quarter_end_before(date(2026, 11, 21)) == date(2026, 9, 30)
    assert ann.latest_quarter_end_before(date(2027, 1, 20)) == date(2026, 12, 31)


# ----------------------------------------------------------- misc / store

def test_topic_matches_flutter():
    assert topic_for("M&M") == "stock_M_M"
    assert topic_for("BAJAJ-AUTO") == "stock_BAJAJ-AUTO"


def test_local_store_roundtrip(tmp_path):
    s = LocalStore(str(tmp_path))
    s.set("companies/M&M", {"a": 1})
    s.set("companies/M&M", {"b": 2}, merge=True)
    assert s.get("companies/M&M") == {"a": 1, "b": 2}
    s.set("companies/TCS/guidance/x", {"status": "met"})
    assert s.list("companies/TCS/guidance") == [("x", {"status": "met"})]


def test_pipeline_results_flow_with_fake_nse(tmp_path):
    import run

    xml = (FIX / "sample_results.xml").read_bytes()
    now = run.now_ist()
    today = now.date()
    past = today - timedelta(days=10)
    future = today + timedelta(days=5)
    desc = "Analysts/Institutional Investor Meet/Con. Call Updates"

    class FakeNse:
        def financial_results(self, *a, **k):
            return [{"symbol": "TEST", "xbrl": "https://x/test.xml", "consolidated": True,
                     "quarterEnd": "30-Sep-2026", "filingDate": now.strftime("%d-%b-%Y %H:%M")}]

        def download(self, url):
            return xml

        def board_meetings(self, *a):
            return [{"bm_symbol": "TEST", "bm_purpose": "Financial Results",
                     "bm_date": future.strftime("%d-%b-%Y")}]

        def announcements(self, *a, **k):
            return [
                {"symbol": "TEST", "desc": desc, "seq_id": "1", "attchmntFile": "",
                 "an_dt": past.strftime("%d-%b-%Y 10:00:00"),
                 "attchmntText": "Intimation: Earnings conference call to discuss results scheduled on "
                                 + (past + timedelta(days=2)).strftime("%d %B %Y") + " at 4:00 PM"},
                {"symbol": "TEST", "desc": desc, "seq_id": "2", "attchmntFile": "",
                 "an_dt": now.strftime("%d-%b-%Y 10:00:00"),
                 "attchmntText": "Intimation of schedule: will participate in Investor Conference on "
                                 + future.strftime("%d %B %Y") + " at 11:00 AM"},
            ]

    store = LocalStore(str(tmp_path))
    store.set("companies/TEST/guidance/g1",
              {"metric": "revenue_growth_yoy", "low": 15, "targetPeriod": "Q2FY27", "status": "pending"})
    notifier = Notifier(dry_run=True)
    uni = {"TEST": {"symbol": "TEST", "name": "Test Ltd", "sector": "X", "n500": "1"}}
    pipe = run.Pipeline(store, FakeNse(), notifier, dict(uni), 0)
    pipe.process_results(days=1)
    pipe.backfill()  # same filing again: already processed, must be a no-op
    pipe.process_board_meetings()
    pipe.process_announcements(days=2)
    pipe.flush_calendar()
    pipe.flush_news()
    pipe.save_state()

    news = store.get("news/TEST")["items"]
    assert len(news) == 2 and news[0]["title"].startswith("Analysts")
    doc = store.get("companies/TEST")
    assert doc["quarters"][0]["period"] == "Q2FY27"
    assert doc["credibility"]["met"] == 1
    assert store.get("companies/TEST/guidance/g1")["status"] == "met"
    assert store.get("feed/today")["items"][0]["revenueYoY"] == 20.0
    assert notifier.sent and notifier.sent[0][0] == "stock_TEST"
    assert "TEST" in run.unpack_state(store.get("pipeline_state/main"))["backfilled"]

    def events(d):
        wk = store.get(f"calendar/{run.week_id(d)}") or {"events": []}
        return {(e["type"], e["date"]) for e in wk["events"]}

    assert ("results", today.isoformat()) in events(today)              # reported today
    assert ("results", future.isoformat()) in events(future)            # upcoming board meeting
    assert ("investor_meet", future.isoformat()) in events(future)      # investor conference
    call = past + timedelta(days=2)
    assert ("concall", call.isoformat()) in events(call)                # past concall

    # Second run is idempotent: no duplicate push, no duplicate events.
    pipe2 = run.Pipeline(store, FakeNse(), Notifier(dry_run=True), dict(uni), 0)
    pipe2.process_results(days=1)
    pipe2.process_board_meetings()
    pipe2.flush_calendar()
    assert pipe2.notify.sent == []
    wk = store.get(f"calendar/{run.week_id(future)}")["events"]
    assert len([e for e in wk if e["type"] == "results" and e["date"] == future.isoformat()]) == 1


def test_one_per_quarter_prefers_consolidated():
    import run
    fs = [
        {"symbol": "A", "xbrl": "s.xml", "consolidated": False, "quarterEnd": "30-Sep-2026", "filingDate": "08-Oct-2026 10:00"},
        {"symbol": "A", "xbrl": "c.xml", "consolidated": True, "quarterEnd": "30-Sep-2026", "filingDate": "08-Oct-2026 09:00"},
        {"symbol": "A", "xbrl": "-", "consolidated": True, "quarterEnd": "30-Jun-2026", "filingDate": "08-Jul-2026 09:00"},
    ]
    assert [f["xbrl"] for f in run.Pipeline._one_per_quarter(fs)] == ["c.xml"]


def test_week_id_is_monday():
    import run
    assert run.week_id(date(2026, 11, 21)) == "2026-11-16"
    assert run.week_id(date(2026, 11, 16)) == "2026-11-16"


@pytest.mark.parametrize("body,expected", [
    ("we will host an Earnings Conference Call on November 27, 2026 at 4:00 PM to discuss results", True),
    ("Conference Call to discuss the financial results for the quarter ended September 30, 2026", True),
    ("will be participating in the below scheduled Investor Conference", False),
    ("interacting with Institutional Investors as per details below: One on One meeting", False),
])
def test_is_earnings_call_text(body, expected):
    assert ann.is_earnings_call_text(body) is expected


def test_pick_model_prefers_newest_stable_flash():
    import summarize

    class M:
        def __init__(self, name, actions=("generateContent",)):
            self.name, self.supported_actions = "models/" + name, list(actions)

    class Client:
        class models:
            @staticmethod
            def list():
                return [M("gemini-2.5-flash"), M("gemini-3.8-flash"), M("gemini-3.8-flash-lite"),
                        M("gemini-4.0-flash-preview"), M("gemini-3.8-pro"),
                        M("text-embedding-004", ("embedContent",)), M("gemini-3.10-flash-tts")]

    assert summarize.pick_model(Client) == "gemini-3.8-flash"
    assert summarize.pick_model(Client, lite=True) == "gemini-3.8-flash-lite"


def test_zero_owners_profit_falls_back_to_total():
    xml = (FIX / "sample_results.xml").read_text().replace(
        '<in-capmkt:ProfitOrLossAttributableToOwnersOfParent contextRef="OneD" unitRef="INR" decimals="-5">1450000000',
        '<in-capmkt:ProfitOrLossAttributableToOwnersOfParent contextRef="OneD" unitRef="INR" decimals="-5">0')
    cur = parse_xbrl(xml.encode())[0]
    assert cur.pat == 150.0  # total profit, not 0


def test_metrics_ratios():
    import metrics
    qs = []
    # 8 quarters, newest first; EPS 10/qtr now vs 8/qtr a year earlier.
    ends = ["2026-09-30", "2026-06-30", "2026-03-31", "2025-12-31",
            "2025-09-30", "2025-06-30", "2025-03-31", "2024-12-31"]
    labels = ["Q2FY27", "Q1FY27", "Q4FY26", "Q3FY26", "Q2FY26", "Q1FY26", "Q4FY25", "Q3FY25"]
    for i, (e, l) in enumerate(zip(ends, labels)):
        new = i < 4
        qs.append({"period": l, "endDate": e, "revenue": 1000 if new else 800,
                   "ebitda": 200 if new else 150, "pat": 100 if new else 80,
                   "eps": 10 if new else 8, "pbt": 130 if new else 100, "financeCost": 10,
                   **({"equity": 2000, "debt": 500, "cash": 100, "shares": 10, "isBank": False} if i == 0 else {})})
    m = metrics.compute(qs, price=800)
    assert m["eps"] == 40 and m["pe"] == 20.0          # 800 / 40
    assert m["peg"] == 0.8                              # 20 / 25% EPS growth
    assert m["mc"] == 8000 and m["pb"] == 4.0           # 800 * 10 Cr shares; 8000/2000
    assert m["roe"] == 20.0                              # 400 / 2000
    assert m["roce"] == 22.4                             # (520 + 40) / 2500
    assert m["de"] == 0.25 and m["bv"] == 200.0
    assert m["ev"] == 10.5                               # (8000 + 500 - 100) / 800
    assert m["rg"] == 25.0 and m["rgt"] == 25.0 and m["ebm"] == 20.0
    # Loss-making: no P/E or PEG
    loss = [dict(q, eps=-1) for q in qs]
    m2 = metrics.compute(loss, price=800)
    assert "pe" not in m2 and "peg" not in m2


def test_guidance_diff():
    prev = [
        {"metric": "revenue_growth_yoy", "low": 12, "high": 14, "targetPeriod": "FY27", "status": "pending"},
        {"metric": "ebitda_margin", "low": 20, "high": None, "targetPeriod": "FY27", "status": "pending"},
        {"metric": "pat_growth_yoy", "low": 15, "high": None, "targetPeriod": "FY27", "status": "pending"},
        {"metric": "revenue", "low": 5000, "high": None, "targetPeriod": "Q1FY27", "status": "met"},
    ]
    cur = [
        {"metric": "revenue_growth_yoy", "low": 9, "high": 11, "targetPeriod": "FY27"},   # cut
        {"metric": "ebitda_margin", "low": 20, "high": None, "targetPeriod": "fy27"},     # reiterated
        {"metric": "ebitda_margin", "low": 22, "high": None, "targetPeriod": "FY28"},     # new
    ]
    d = {(e["metric"], e["targetPeriod"]): e["direction"] for e in gd.diff(cur, prev)}
    assert d[("revenue_growth_yoy", "FY27")] == "cut"
    assert d[("ebitda_margin", "FY27")] == "reiterated"
    assert d[("ebitda_margin", "FY28")] == "new"
    assert d[("pat_growth_yoy", "FY27")] == "dropped"       # live target no longer mentioned
    assert ("revenue", "Q1FY27") not in d                     # already resolved: not "dropped"
    first = gd.diff(cur, prev)[0]
    assert first["direction"] == "cut" and first["before"] == "12–14%" and first["now"] == "9–11%"


def test_shp_parse_and_changes(tmp_path):
    import ownership
    xml = """<x:xbrl xmlns:x="http://www.xbrl.org/2003/instance" xmlns:d="http://xbrl.org/2006/xbrldi" xmlns:c="http://example/c">
    <x:context id="P"><x:entity><x:segment><d:explicitMember dimension="c:A">c:ShareholdingOfPromoterAndPromoterGroupMember</d:explicitMember></x:segment></x:entity></x:context>
    <x:context id="F"><x:entity><x:segment><d:explicitMember dimension="c:A">c:InstitutionsForeignMember</d:explicitMember></x:segment></x:entity></x:context>
    <x:context id="D"><x:entity><x:segment><d:explicitMember dimension="c:A">c:InstitutionsDomesticMember</d:explicitMember></x:segment></x:entity></x:context>
    <x:context id="U"><x:entity><x:segment><d:explicitMember dimension="c:A">c:PublicShareholdingMember</d:explicitMember></x:segment></x:entity></x:context>
    <x:context id="N"><x:entity/></x:context>
    <c:ShareholdingAsAPercentageOfTotalNumberOfShares contextRef="P">0.55</c:ShareholdingAsAPercentageOfTotalNumberOfShares>
    <c:ShareholdingAsAPercentageOfTotalNumberOfShares contextRef="F">0.2</c:ShareholdingAsAPercentageOfTotalNumberOfShares>
    <c:ShareholdingAsAPercentageOfTotalNumberOfShares contextRef="D">0.1</c:ShareholdingAsAPercentageOfTotalNumberOfShares>
    <c:ShareholdingAsAPercentageOfTotalNumberOfShares contextRef="U">0.45</c:ShareholdingAsAPercentageOfTotalNumberOfShares>
    <c:WhetherAnySharesHeldByPromotersAreEncumberedUnderPledged contextRef="N">false</c:WhetherAnySharesHeldByPromotersAreEncumberedUnderPledged>
    </x:xbrl>"""
    r = ownership.parse_shp(xml.encode())
    assert r["promoter"] == 55.0 and r["fii"] == 20.0 and r["dii"] == 10.0 and r["pledge"] == 0.0
    ch = ownership.changes([dict(r, promoter=53.0, pledge=4.0), r])
    types = {c["type"] for c in ch}
    assert "promoter_down" in types and "pledge_up" in types


def test_redflags():
    import redflags
    assert redflags.classify("", "Resignation of Statutory Auditor")["type"] == "auditor_exit"
    assert redflags.classify("", "CRISIL downgraded the credit rating to BBB")["type"] == "rating_down"
    assert redflags.classify("Outcome of Board Meeting", "Approved results") is None


def test_shp_older_filings_store_percentages():
    import ownership
    xml = """<x:xbrl xmlns:x="http://www.xbrl.org/2003/instance" xmlns:d="http://xbrl.org/2006/xbrldi" xmlns:c="http://example/c">
    <x:context id="P"><x:entity><x:segment><d:explicitMember dimension="c:A">c:ShareholdingOfPromoterAndPromoterGroupMember</d:explicitMember></x:segment></x:entity></x:context>
    <c:ShareholdingAsAPercentageOfTotalNumberOfShares contextRef="P">75</c:ShareholdingAsAPercentageOfTotalNumberOfShares>
    </x:xbrl>"""
    assert ownership.parse_shp(xml.encode())["promoter"] == 75.0


def test_transcript_index_includes_analyst_calls(tmp_path):
    import run
    store = LocalStore(str(tmp_path))
    pipe = run.Pipeline(store, None, Notifier(dry_run=True),
                        {"X": {"symbol": "X", "name": "X", "mcap": 1000}}, 0)
    pipe.today = date(2026, 12, 30)
    found = [
        {"url": "q2.pdf", "filed": "2026-10-20"},       # Q2FY27 earnings call
        {"url": "q2b.pdf", "filed": "2026-10-28"},      # second call same window -> analyst
        {"url": "meet.pdf", "filed": "2026-12-23"},     # analyst / investor meet
        {"url": "q1.pdf", "filed": "2026-07-25"},
        {"url": "old.pdf", "filed": "2025-09-01"},      # older than ~400 days: skipped
    ]
    pipe._merge_transcripts("X", found)
    items = store.get("transcripts/X")["items"]
    assert [(i["id"], i["kind"]) for i in items] == [
        ("Q2FY27-1223", "analyst"), ("Q2FY27-1028", "analyst"),
        ("Q2FY27", "earnings"), ("Q1FY27", "earnings")]
    assert pipe.state["trPending"]["X"] == {"n": 4, "latest": True}


def test_story_badges():
    import run
    qs = [{"period": f"Q{(i % 4) + 1}FY{27 - i // 4}", "revenue": 100 - i * 5, "ebitda": (100 - i * 5) * (0.25 if i == 0 else 0.2),
           "pat": 10 - i} for i in range(8)]
    qs[0]["period"], qs[4]["period"] = "Q2FY27", "Q2FY26"
    b = run.Pipeline.story(qs)
    assert "Record revenue" in b and "Record profit" in b
    assert any(x.startswith("Margin up") for x in b) or len(b) == 3


def test_dividend_yield():
    import metrics
    from datetime import date as d
    qs = [{"period": "Q2FY27", "endDate": "2026-09-30", "revenue": 10, "pat": 1, "eps": 1, "shares": 1}]
    m = metrics.compute(qs, 100.0, [{"exDate": "2026-06-01", "amount": 3}, {"exDate": "2024-06-01", "amount": 9}], d(2026, 11, 22))
    assert m["dps"] == 3 and m["dy"] == 3.0


def test_saved_screen_alerts(tmp_path):
    import run
    store = LocalStore(str(tmp_path))
    uni = {s: {"symbol": s, "name": s, "sector": "IT"} for s in ("A", "B", "C")}
    notifier = Notifier(dry_run=True)
    pipe = run.Pipeline(store, None, notifier, uni, 0)
    store.set("screens/s1", {"name": "High ROE", "filters": {"roe": [20, None]}})
    pipe._saved_screens([{"s": "A", "roe": 25}, {"s": "B", "roe": 10}])
    assert store.get("screens/s1")["members"] == ["A"] and notifier.sent == []   # first run: no push
    pipe._saved_screens([{"s": "A", "roe": 25}, {"s": "B", "roe": 22}, {"s": "C"}])
    assert store.get("screens/s1")["members"] == ["A", "B"]
    assert notifier.sent and notifier.sent[0][0] == "screen_s1"


def test_call_info():
    import guidance as gd
    calls = [
        {"id": "Q1FY27", "kind": "earnings", "date": "2026-08-01", "tone": "neutral", "guidanceDiff": []},
        {"id": "Q2FY27", "kind": "earnings", "date": "2026-11-05", "tone": "positive", "callType": "earnings_call",
         "guidanceDiff": [{"direction": "reiterated"}, {"direction": "raised"}]},
        {"id": "P", "kind": "presentation", "date": "2026-11-20", "tone": "cautious"},
    ]
    items = [
        {"callId": "Q2FY27", "metric": "revenue_growth_yoy", "low": 18, "high": 20, "status": "pending"},
        {"callId": "Q2FY27", "metric": "ebitda_margin", "low": 22, "status": "pending"},
        {"callId": "Q1FY27", "metric": "revenue_growth_yoy", "low": 15, "status": "met"},
        {"callId": "Q0", "metric": "pat_growth_yoy", "low": 30, "status": "missed"},
        {"callId": "Q0", "metric": "revenue", "low": 1, "status": "met"},
    ]
    info = gd.call_info(calls, items)
    assert info["date"] == "2026-11-05" and info["tone"] == 1 and info["gDir"] == 1
    assert info["gRev"] == 19 and info["gMgn"] == 22 and "gPat" not in info
    assert info["cred"] == 67
    cut = gd.call_info([{**calls[1], "guidanceDiff": [{"direction": "raised"}, {"direction": "cut"}]}], [])
    assert cut["gDir"] == -1 and "cred" not in cut


def test_quarter_stats():
    import metrics
    qs = [
        {"period": "Q2FY27", "endDate": "2026-09-30", "revenue": 120, "pat": 12, "ebitda": 24},
        {"period": "Q1FY27", "endDate": "2026-06-30", "revenue": 110, "pat": 10},
        {"period": "Q4FY26", "endDate": "2026-03-31", "revenue": 105, "pat": 9},
        {"period": "Q3FY26", "endDate": "2025-12-31", "revenue": 102, "pat": 8},
        {"period": "Q2FY26", "endDate": "2025-09-30", "revenue": 100, "pat": 10},
    ]
    s = metrics.quarter_stats(qs)
    assert [x["q"] for x in s] == ["Q2FY27", "Q1FY27", "Q4FY26", "Q3FY26"]
    assert s[0]["rg"] == 20 and s[0]["pg"] == 20 and s[0]["em"] == 20 and s[0]["nm"] == 10
    assert round(s[0]["rq"], 1) == 9.1 and "rg" not in s[1]
    gap = metrics.quarter_stats([qs[0], qs[2]])
    assert "rq" not in gap[0]


def test_year_stats():
    import metrics
    qs = []
    for fy, base in ((27, None), (26, 120), (25, 100)):
        for qn in (4, 3, 2, 1):
            if fy == 27 and qn > 2:
                continue
            qs.append({"period": f"Q{qn}FY{fy}", "revenue": base or 50, "pat": (base or 50) / 10, "ebitda": 5})
    ys = metrics.year_stats(qs)
    assert [y["q"] for y in ys] == ["FY26", "FY25"]  # FY27 incomplete
    assert ys[0]["r"] == 480 and ys[0]["rg"] == 20 and ys[0]["nm"] == 10
    assert "rg" not in ys[1]


def test_company_profile_parsing(monkeypatch):
    import json as _json
    import company_profile as cp
    from google import genai

    class _Resp:
        text = _json.dumps([
            {"symbol": "abc", "about": " Makes pumps. ", "potential": "Exports.", "risk": "Steel prices.",
             "sector": "capital goods", "industry": "Pumps", "known": True},
            {"symbol": "XYZ", "about": "A company.", "potential": "Made up", "risk": "x",
             "sector": "Nonsense", "industry": "?", "known": False},
            {"symbol": "OTHER", "about": "not asked", "potential": "", "sector": "", "industry": "", "known": True},
        ])

    class _Models:
        def generate_content(self, **kw):
            assert "CONCALL NOTES: capacity doubling" in kw["contents"]
            return _Resp()

    class _Client:
        def __init__(self, **kw):
            self.models = _Models()

    monkeypatch.setattr(genai, "Client", _Client)
    import summarize as _sm
    monkeypatch.setattr(_sm, "_all_models", ["flash-lite"])
    out = cp.describe([{"symbol": "ABC", "name": "Abc Ltd", "notes": "capacity doubling"},
                       {"symbol": "XYZ", "name": "Xyz Ltd"}], ["Capital Goods", "FMCG"], api_key="k")
    assert set(out) == {"ABC", "XYZ"}
    assert out["ABC"]["about"] == "Makes pumps." and out["ABC"]["sector"] == "Capital Goods"
    assert out["XYZ"]["sector"] == "" and out["XYZ"]["potential"] == "" and not out["XYZ"]["known"]


def test_quota_budget(tmp_path):
    import run
    from store import LocalStore

    st = LocalStore(str(tmp_path))
    pipe = run.Pipeline(st, None, None, {}, 1)
    assert pipe.budget_ok("x")
    for i in range(5):
        st.set(f"t/{i}", {"a": i})
    assert pipe.used()[1] == 5
    assert not pipe.budget_ok("x", write_limit=5)
    pipe.save_state()
    pipe2 = run.Pipeline(st, None, None, {}, 1)
    assert pipe2.used()[1] >= 6  # carried over within the same quota day
    assert run._quota_error(Exception("429 Quota exceeded."))
    assert not run._quota_error(ValueError("bad xbrl"))


def test_full_qa_chunking_and_merge(monkeypatch, tmp_path):
    import json as _json
    import summarize as sm
    from google import genai
    from store import LocalStore

    intro = "Opening remarks. " * 400
    qa_part = "\n".join(f"Analyst {i}: question {i} about margins?\nCFO: answer {i}." for i in range(400))
    text = intro + "\nWe will now begin the question-and-answer session.\n" + qa_part
    chunks = sm.qa_chunks(text, size=5000)
    assert len(chunks) > 1 and "Opening remarks" not in chunks[0]
    assert sum(len(c) for c in chunks) >= len(qa_part)

    calls = []

    class _Models:
        def generate_content(self, **kw):
            calls.append(kw["contents"])
            n = len(calls)
            class R:
                text = _json.dumps([{"analyst": f"A{n}", "firm": "", "topic": "Margins",
                                     "q": f"Q{n}?", "a": "Ans.", "answeredBy": None},
                                    {"topic": "x", "q": "  ", "a": "skip"}])
            return R()

    class _Client:
        def __init__(self, **kw):
            self.models = _Models()

    monkeypatch.setattr(genai, "Client", _Client)
    monkeypatch.setattr(sm, "_all_models", ["flash-lite"])
    monkeypatch.setattr(sm, "qa_chunks", lambda t: ["c1", "c2", "c3"])
    qa = sm.full_qa("t", name="X", symbol="X", period="Q2FY27", api_key="k")
    assert [x["q"] for x in qa] == ["Q1?", "Q2?", "Q3?"] and qa[0]["firm"] is None
    assert "part 2 of 3" in calls[1]

    st = LocalStore(str(tmp_path))
    st.set("c/1", {"v": 3, "summary": {"en": {"overview": "o", "qa": [1]}}})
    st.set("c/1", {"summary": {"en": {"qa": [1, 2, 3]}}, "qaV": 1}, merge=True)
    d = st.get("c/1")
    assert d["summary"]["en"] == {"overview": "o", "qa": [1, 2, 3]} and d["v"] == 3



def test_generate_json_rotates_models(monkeypatch):
    import json as _json
    import summarize as sm

    seen = []

    class _Models:
        def generate_content(self, model, **kw):
            seen.append(model)
            if model == "gemini-9-flash":
                raise RuntimeError("429 RESOURCE_EXHAUSTED GenerateRequestsPerDayPerProjectPerModel")
            if model == "gemini-9-flash-lite":
                raise RuntimeError("503 UNAVAILABLE high demand")
            class R:
                text = _json.dumps({"ok": 1})
            return R()

    class _C:
        models = _Models()

    monkeypatch.setattr(sm, "_all_models", ["gemini-9-flash", "gemini-9-flash-lite", "gemini-8-flash"])
    monkeypatch.setattr(sm, "_dead", set())
    monkeypatch.setattr(sm, "_busy", {})
    monkeypatch.setattr(sm.time, "sleep", lambda s: None)
    data, model = sm.generate_json(_C(), "p", {"type": "OBJECT"})
    assert data == {"ok": 1} and model == "gemini-8-flash"
    assert "gemini-9-flash" in sm._dead
    # Lite preference; the dead model is skipped; a busy model goes to the back.
    assert sm.candidates(_C(), lite=True) == ["gemini-9-flash-lite", "gemini-8-flash"]
    sm._busy["gemini-9-flash-lite"] = sm.time.time()
    assert sm.candidates(_C(), lite=True) == ["gemini-8-flash", "gemini-9-flash-lite"]


def test_generate_json_waits_out_busy_models(monkeypatch):
    """All models briefly overloaded: wait and retry instead of ending the run."""
    import json as _json
    import pytest
    import summarize as sm

    calls, waits = [], []

    class _Models:
        def generate_content(self, model, **kw):
            calls.append(model)
            if len(calls) <= 4:  # first full round: both models answer 503 twice
                raise RuntimeError("503 UNAVAILABLE high demand")
            class R:
                text = _json.dumps({"ok": 1})
            return R()

    class _C:
        models = _Models()

    monkeypatch.setattr(sm, "_all_models", ["gemini-9-flash", "gemini-8-flash"])
    monkeypatch.setattr(sm, "_dead", set())
    monkeypatch.setattr(sm, "_busy", {})
    monkeypatch.setattr(sm.time, "sleep", waits.append)
    data, _ = sm.generate_json(_C(), "p", {"type": "OBJECT"})
    assert data == {"ok": 1} and 30 in waits

    # Every model out of today's allowance: give up at once, no waiting.
    class _Dead:
        def generate_content(self, model, **kw):
            raise RuntimeError("429 RESOURCE_EXHAUSTED GenerateRequestsPerDayPerProjectPerModel")

    class _D:
        models = _Dead()

    sm._dead.clear(); waits.clear()
    with pytest.raises(sm.QuotaExceeded):
        sm.generate_json(_D(), "p", {"type": "OBJECT"})
    assert 30 not in waits


def test_state_is_one_compressed_field():
    """Firestore indexes every field (40,000 per document): keep state packed."""
    import run
    big = {"trPending": {f"S{i}": {"latest": True, "n": i} for i in range(5000)},
           "profiled": {f"S{i}": "2026-11-25" for i in range(5000)}, "lastRun": "x"}
    packed = run.pack_state(big)
    assert set(packed) == {"format", "lastRun", "blob"}
    assert run.unpack_state(packed) == big
    assert run.unpack_state({"backfilled": ["A"]}) == {"backfilled": ["A"]}  # old format
    assert run.unpack_state(None) == {}


def test_only_four_newest_calls_are_summarised(tmp_path):
    import run
    from store import LocalStore
    st = LocalStore(tmp_path)
    pipe = run.Pipeline(st, None, None, {"X": {"name": "X"}}, 1)
    items = [{"id": f"c{m}", "period": "Q", "kind": "earnings", "filed": f"2026-{m:02d}-10", "done": m == 11}
             for m in range(3, 12)]
    items.append({"id": "pres", "period": "Q", "kind": "presentation", "filed": "2026-11-20", "done": False})
    wanted = pipe._wanted(items)
    assert [i["id"] for i in wanted] == ["c11", "c10", "c9", "c8"]  # no presentation, no older calls
    pipe._set_pending("X", items)
    assert pipe.state["trPending"]["X"] == {"n": 3, "latest": False}
    for i in items:
        i["done"] = i["id"] in {"c8", "c9", "c10", "c11"}
    pipe._set_pending("X", items)
    assert "X" not in pipe.state["trPending"]  # company finished once its 4 newest are done


def test_scanned_pdfs_do_not_block_other_companies(tmp_path, monkeypatch):
    """A company whose transcripts are all scanned images is skipped at once."""
    import run
    import summarize as sm
    from store import LocalStore
    st = LocalStore(tmp_path)

    class _Nse:
        def download(self, url):
            return url.encode()

    universe = {"BIG": {"name": "Big", "mcap": 9e5}, "SMALL": {"name": "Small", "mcap": 1e3}}
    pipe = run.Pipeline(st, _Nse(), None, universe, 1)
    pipe.state["callLimit"] = run.MAX_CALLS
    pipe.max_summaries = 20
    for sym in universe:
        items = [{"id": f"{sym}{m}", "period": "Q2FY27", "kind": "earnings", "filed": f"2026-{m:02d}-10",
                  "url": f"{sym}-{m}", "done": False} for m in range(5, 11)]
        st.set(f"transcripts/{sym}", {"items": items})
        pipe._set_pending(sym, items)
    monkeypatch.setattr(sm, "pdf_text", lambda b: "" if b.startswith(b"BIG") else "word " * 1000)
    monkeypatch.setattr(sm, "summarise", lambda *a, **k: {"tone": "positive", "summary": {}})
    pipe.process_transcripts()
    big = st.get("transcripts/BIG")["items"]
    assert all(i.get("unreadable") for i in pipe._wanted(big))
    assert "BIG" not in pipe.state["trPending"]
    assert st.get("companies/SMALL/concalls/SMALL10") is not None  # the next company still got done


def _qs(rev0, growth, n=16, margin=0.2, pm=0.1):
    """n consecutive quarters, newest first, revenue growing `growth` per quarter."""
    from datetime import date, timedelta
    out, end = [], date(2026, 9, 30)
    fy = {9: 2, 12: 3, 3: 4, 6: 1}
    for i in range(n):
        rev = rev0 / ((1 + growth) ** i)
        yr = end.year + (1 if end.month > 3 else 0)
        out.append({"period": f"Q{fy[end.month]}FY{yr % 100:02d}", "endDate": end.isoformat(),
                    "revenue": rev, "ebitda": rev * margin, "pat": rev * pm})
        end = (end.replace(day=1) - timedelta(days=1))
        end = (end.replace(day=1) - timedelta(days=1))
        end = (end.replace(day=1) - timedelta(days=1))
    return out


def test_growth_metrics_and_score():
    import growth
    import metrics
    fast = _qs(1000, 0.06)
    flat = _qs(1000, -0.01)
    rows = []
    for sym, qs in (("FAST", fast), ("FLAT", flat)):
        m = metrics.compute(qs, 100, None)
        m.update(s=sym, roce=25 if sym == "FAST" else 6, de=0.1 if sym == "FAST" else 1.5,
                 gr=25 if sym == "FAST" else None, gd=1 if sym == "FAST" else None,
                 tn=1 if sym == "FAST" else None, lc=40, cr=85 if sym == "FAST" else 40)
        rows.append(m)
    hold = [{"date": "2026-09-30", "promoter": 60, "fii": 10, "dii": 12, "pledge": 0},
            {"date": "2025-09-30", "promoter": 58, "fii": 8, "dii": 10}]
    companies = {"FAST": {"quarters": fast, "holding": hold}, "FLAT": {"quarters": flat}}
    growth.enrich(rows, companies, {"FAST": "IT", "FLAT": "IT"})
    f, s = rows
    assert f["cy"] == 3 and f["r3"] > 20 and f["cs"] == f["cn"] == 8
    assert f["ph"] == 2 and f["ih"] == 4 and abs(f["mt"]) < 0.1
    assert f["gs"] >= 75 and len(f["gx"]) == len(growth.PILLARS)
    assert "gs" in s and s["gs"] < 35  # shrinking business scores low
    assert "sg" not in f  # sector median needs at least 5 companies


def test_growth_score_needs_enough_data():
    import growth
    assert growth.score({"rgt": 30}) == {}  # one pillar only
    assert growth.score({"tn": 1, "cr": 90, "sg": 20}) == {}  # no business momentum
    out = growth.score({"rgt": 30, "pgt": 40, "roce": 30, "cr": 90})
    assert out["gs"] > 80 and out["gx"][2] is None  # no fresh concall: outlook skipped


def test_share_count_is_checked_against_profit_per_share():
    import metrics
    qs = [{"shares": 0.01, "pat": 500.0, "eps": 20.0}]  # face value in odd units
    assert metrics.shares_of(qs) == 25.0
    assert metrics.shares_of([{"shares": 24.0, "pat": 500.0, "eps": 20.0}]) == 24.0  # close enough: keep
    assert metrics.shares_of([{"shares": 24.0}]) == 24.0  # nothing to check against


def test_price_history_adjusts_splits_and_gives_signals(tmp_path):
    from datetime import date, timedelta
    import prices as px
    from store import LocalStore
    st = LocalStore(tmp_path)
    days, d, price = {}, date(2025, 11, 3), 100.0
    while d <= date(2026, 11, 27):
        if d.weekday() < 5:
            prev = price
            price *= 1.002
            row = [round(price, 2), 50, round(prev, 2)]
            if d == date(2026, 6, 1):  # 1:2 split: price halves, NSE's prev close too
                price /= 2
                row = [round(price, 2), 50, round(prev / 2, 2)]
            days[d.isoformat()] = {"ABC": row}
        d += timedelta(days=1)
    by_doc = {}
    for iso, v in days.items():
        by_doc.setdefault(px.doc_id(date.fromisoformat(iso)), {})[iso] = v
    for did, v in by_doc.items():
        st.set(f"prices/{did}", px.pack(v))
    hist = px.History.load(st, date(2026, 11, 27))
    ds, cl, _ = hist.series("ABC")
    assert all(b > a for a, b in zip(cl, cl[1:]))  # split adjusted away: steady rise
    sig = px.signals(ds, cl, [50] * len(cl), date(2026, 11, 27))
    assert 60 < sig["m12"] < 75  # ~0.2% a trading day
    assert sig["hi52"] == 0 and sig["lo52"] > 50 and sig["liq"] == 0.5


def test_missing_price_days_skip_weekends_and_known_holidays():
    from datetime import date
    import prices as px
    today = date(2026, 11, 27)  # Friday
    todo = px.missing_days({"2026-11-27"}, {"2026-11-20"}, today)
    assert todo[0] == date(2026, 11, 26)
    assert all(d.weekday() < 5 for d in todo)
    assert date(2026, 11, 20) not in todo
    assert date(2026, 11, 25) in todo


def test_concall_numbers_and_visibility():
    import call_numbers as cn
    import growth
    call = {"id": "Q2FY27", "date": "2026-11-10", "period": "Q2FY27", "summary": {
        "orderBook": {"valueCr": 3000, "asOf": "Sep 2026"},
        "growthPlan": {"capexCr": 500, "capacityAddPct": 60, "revenueTargetCr": 2000,
                       "revenueTargetFY": "FY29", "confidence": 80, "demand": "strong", "qaDirectness": 70}}}
    nums = cn.from_call(call)
    assert nums["orderBookCr"] == 3000 and "needsAi" not in nums
    assert cn.from_call({"summary": {"capex": ["x"]}})["needsAi"] is True  # older summary
    assert cn.fy_end_year("FY29") == 2029 and cn.fy_end_year("FY2030") == 2030
    qs = [{"endDate": "2026-09-30", "bs": {"fixedAssets": 1000}}]
    v = growth.visibility(nums, qs, {"rev": 1000})
    assert v["ob"] == 3.0 and v["cx"] == 50 and v["ce"] == 60
    assert 30 < v["tg"] < 35  # 1000 -> 2000 in 2.5 years


def test_ml_learns_a_real_signal_without_lookahead():
    import random
    import ml
    random.seed(0)
    months = [f"{y}-{m:02d}-28" for y in (2019, 2020, 2021, 2022, 2023) for m in range(1, 13)]
    snaps, labels = {}, {}
    for t in months:
        rows = {f"S{i}": {"rgt": random.uniform(-20, 40), "de": random.uniform(0, 2)} for i in range(300)}
        snaps[t] = rows
        rets = {s: f["rgt"] + random.gauss(0, 15) for s, f in rows.items()}  # returns follow sales growth
        pr = ml.pct_ranks(rets)
        # Same shape as ml.build: (12m rank, top 10%, doubled in 2y or None)
        labels[t] = {s: (pr[s], pr[s] >= 90, None) for s in pr}
    wf = ml.walk_forward(snaps, labels)
    assert wf
    for r in wf:  # every test month is at least 13 months after the first training month
        assert r["t"] >= "2020-02"
    ev = ml.gate(wf)
    assert ev["ml"] > 0.4 and ev["positive"] == 1.0  # (no Growth Score here, so the gate stays shut)
    ens = ml.final_model(snaps, labels)
    out = ml.predict(ens, {"A": {"rgt": 35.0, "de": 1.0}, "B": {"rgt": -15.0, "de": 1.0},
                           "C": {"rgt": 10.0, "de": 1.0}})
    assert out["A"]["ml"] > out["C"]["ml"] > out["B"]["ml"]
    assert out["A"]["why"].startswith("rgt+") and out["B"]["why"].startswith("rgt-")
    assert out["A"]["p10"] > out["B"]["p10"]


def test_ml_gate_stays_off_without_skill():
    import ml
    wf = [{"t": f"2022-{m:02d}-28", "ml": 0.01 if m % 2 else -0.02, "gs": 0.05, "top10Hit": 10.0}
          for m in range(1, 13)]
    assert ml.gate(wf)["enabled"] is False


def test_weekly_prices_adjust_splits_across_weeks():
    from datetime import date, timedelta
    import weekly as wk
    b = wk.WeekBuilder()
    doc = {"weeks": [], "names": {}, "data": {}}
    d, price = date(2025, 1, 6), 100.0
    for week in range(10):
        for i in range(5):
            day = d + timedelta(days=7 * week + i)
            prev = price
            price *= 1.01
            row = ("ABC", round(price, 2), 10.0, round(prev, 2))
            if week == 6 and i == 2:  # 1:5 split on a Wednesday
                price /= 5
                row = ("ABC", round(price, 2), 10.0, round(prev / 5, 2))
            b.add_day(day, {"INE000A01": row})
        wk.add_week(doc, *b.finish())
    w = wk.Weekly([doc])
    ds, cl, _ = w.series("INE000A01")
    assert len(ds) == 10 and all(y > x for x, y in zip(cl, cl[1:]))  # split adjusted away
    assert w.key_of["ABC"] == "INE000A01"
    assert wk.day_url(date(2016, 12, 1)).endswith("cm01DEC2016bhav.csv.zip")
    assert "BhavCopy_NSE_CM" in wk.day_url(date(2025, 1, 6))
    assert wk.doc_id(date(2025, 5, 2)) == "2025q2"
    # Only whole weeks: a Wednesday run stops at the previous Friday.
    days = wk.pending_days(date(2026, 11, 16), date(2026, 11, 25))
    assert days[0] == date(2026, 11, 16) and days[-1] == date(2026, 11, 20)



def test_old_xbrl_without_main_contexts_still_parses():
    """Pre-2022 filings omit the OneD context; dates come from period facts."""
    from xbrl import parse_xbrl
    xml = b"""<?xml version="1.0"?>
<xbrli:xbrl xmlns:xbrli="http://www.xbrl.org/2003/instance" xmlns:f="http://www.bseindia.com/xbrl/fin">
  <f:DateOfStartOfReportingPeriod contextRef="OneD">2019-07-01</f:DateOfStartOfReportingPeriod>
  <f:DateOfEndOfReportingPeriod contextRef="OneD">2019-09-30</f:DateOfEndOfReportingPeriod>
  <f:NatureOfReportStandaloneConsolidated contextRef="OneD">Consolidated</f:NatureOfReportStandaloneConsolidated>
  <f:RevenueFromOperations contextRef="OneD" unitRef="INR" decimals="-7">389770000000</f:RevenueFromOperations>
  <f:ProfitLossForPeriod contextRef="OneD" unitRef="INR" decimals="-7">80420000000</f:ProfitLossForPeriod>
</xbrli:xbrl>"""
    q = parse_xbrl(xml)
    assert q and q[0].period == "Q2FY20" and q[0].revenue == 38977.0


def test_quality_red_flags_and_compounding():
    from datetime import date
    import quality
    qs = _qs(1000, 0.05, n=16)  # growing, 4 years of quarters
    for i, q in enumerate(qs):
        q.update(pbt=q["revenue"] * 0.15, financeCost=5, shares=10.0 if i < 12 else 7.0, eps=1.0,
                 equity=2000 - i * 60, debt=200)
    qs[0]["bs"] = {"receivables": 600, "inventories": 100}
    qs[4]["bs"] = {"receivables": 150, "inventories": 100}
    qs[0]["cf"] = {"months": 12, "cfo": 50, "capex": -40}
    hold = [{"date": "2026-09-30", "fii": 3, "dii": 2, "pledge": 12},
            {"date": "2025-09-30", "fii": 3, "dii": 2, "pledge": 2}]
    flags = [["2026-03-01", "auditor_exit", "high"], ["2021-01-01", "default", "high"]]
    older = [{"fy": f"FY{y}", "r": 1500 + (y - 18) * 100, "p": 100, "e": 150 + (y - 18) * 10, "c": 1000 + (y - 18) * 50}
             for y in range(18, 24)]
    q = quality.checks(qs, hold, flags, {"calls12": 1}, date(2026, 11, 30), long_run=older)
    assert q["cc"] < 0.5 and q["rdd"] > 30 and q["dil3"] > 25 and q["pld"] == 10
    assert q["evf"] == 1 and q["inst"] == 5 and q["calls12"] == 1 and q["gyrs"] >= 2 and "r5" in q
    assert set(q["rfl"].split(",")) == {"cash", "receivables", "dilution", "pledge", "auditor_exit"}
    assert q["iroce"] > 0


def test_flows_signals_and_party_kinds():
    import flows as fl
    assert fl.kind_of_party("ASHISH KACHOLIA") == "star"
    assert fl.kind_of_party("SBI MUTUAL FUND") == "inst"
    rows = fl.pit_rows([{"symbol": "ABC", "acqfromDt": "10-Jun-2026", "acqName": "Mr Promoter",
                         "personCategory": "Promoter Group", "acqMode": "Market Purchase",
                         "tdpTransactionType": "Buy", "secVal": "50000000", "buyValue": "0", "sellValue": "0"}])
    deals = [{"s": "ABC", "d": "2026-08-01", "k": "bulk", "w": "ASHISH KACHOLIA", "b": 1, "v": 4.0, "p": 0},
             {"s": "ABC", "d": "2026-09-01", "k": "block", "w": "XYZ MUTUAL FUND", "b": 1, "v": 10.0, "p": 0},
             {"s": "ABC", "d": "2024-01-01", "k": "bulk", "w": "ASHISH KACHOLIA", "b": 1, "v": 99.0, "p": 0}]
    f = fl.Flows(fl.merge(rows, deals + deals))  # duplicates merged away
    sig = f.signals("ABC", "2026-11-30", 1000)
    assert sig["pb12"] == 0.5 and sig["star12"] == 0.4 and sig["inst6"] == 1.0 and sig["nstar"] == 1
    assert fl.unpack(fl.pack(rows)) == rows


def test_multibagger_score_gates_and_track_record():
    from datetime import date
    import picks as pk
    good = {**QUAL, "s": "A", "gs": 80, "gx": [80, 70, None, None, 60, None, 70, None], "mc": 2000, "liq": 2, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, 
            "iroce": 30, "gyrs": 5, "cc": 1.0, "pb12": 0.3, "inst": 4, "calls12": 1, "promise": 90}
    assert 50 < pk.score(good)["mb"] <= 100
    assert pk.score({**good, "evf": 1}) == {}       # auditor exit etc.
    assert pk.score({**good, "mc": 60000}) == {}     # too big to multiply easily
    assert pk.score({**good, "mc": 60000, "yw": 1})["mb"] > 0   # your sector winner may miss one soft rule
    assert pk.score({**good, "liq": 0.1}) == {}      # too illiquid
    rows = [{**good, "s": f"S{i}", "mb": i, "p": 100} for i in range(30)]
    top = pk.choose(rows)
    assert len(top) == pk.N_PICKS and top[0]["s"] == "S29"
    prices = {("S29", "2026-01-02"): 100, ("S29", "2026-11-30"): 250}
    out = pk.track({"2026-01": {"date": "2026-01-02", "items": top[:1]}},
                   lambda s, d: prices.get((s, d)), lambda d: 0.05, date(2026, 11, 30))
    m = out["months"][0]
    assert m["avg"] == 150.0 and m["doubled"] == 1 and m["bench"] == 5.0


def test_ml_doubling_target_is_tested_out_of_sample():
    import random
    import ml
    random.seed(1)
    months = [f"{y}-{m:02d}-28" for y in range(2019, 2025) for m in range(1, 13)]
    snaps, labels = {}, {}
    for t in months:
        rows = {f"S{i}": {"rgt": random.uniform(-20, 60)} for i in range(400)}
        snaps[t] = rows
        pr = ml.pct_ranks({s: f["rgt"] + random.gauss(0, 10) for s, f in rows.items()})
        labels[t] = {s: (pr[s], pr[s] >= 90, rows[s]["rgt"] + random.gauss(0, 10) > 50) for s in rows}
    wf2 = ml.walk_forward_2x(snaps, labels)
    assert wf2 and all(r["t"] >= "2021-02" for r in wf2)  # 2 years + embargo before the first test
    g = ml.gate_2x(wf2)
    assert g["lift"] > 2 and g["enabled"]


def test_sector_potential_tailwind_vs_headwind():
    import sectors as sx
    rows, sector_of = [], {}
    for i in range(8):
        rows.append({"s": f"UP{i}", "rgt": 25, "pgt": 30, "gs": 75, "m6": 30, "m12": 60, "hi52": -3, "tn": 1,
                     "gd": 1, "mt": 2, "inst6": 0.5})
        rows.append({"s": f"DN{i}", "rgt": -5, "pgt": -20, "gs": 35, "m6": -25, "m12": -30, "hi52": -40, "tn": -1,
                     "gd": -1, "mt": -2})
        sector_of[f"UP{i}"], sector_of[f"DN{i}"] = "Defence", "Textiles"
    out = {x["name"]: x for x in sx.compute(rows, sector_of)}
    assert out["Defence"]["label"] == "Tailwind" and out["Textiles"]["label"] == "Headwind"
    assert any("beat the market" in r for r in out["Defence"]["reasons"])


def test_spike_guard_health_lessons_and_weight_learning():
    import growth
    import picks as pk
    # Profit jump from a tiny base + margins far above normal -> flagged.
    qs = _qs(1000, 0.0, n=12, margin=0.10, pm=0.005)
    for q in qs[:4]:
        q["ebitda"], q["pat"] = q["revenue"] * 0.30, q["revenue"] * 0.15
    m = growth.company_metrics(qs, None, {"pgt": 2900.0, "rgt": 0.0})
    assert m.get("lb") == 1 and m.get("cyc") == 1
    row = {"s": "X", "gs": 80, "mc": 1000, "cyc": 1}
    assert pk.score(row) == {}  # cycle peak: not a pick
    assert pk.score({"s": "Y", "gs": 80, "mc": 1000, "secl": "Headwind"}) == {}
    assert pk.health({"gs": 30, "gsd": -20})["hs"] == "weakening"
    assert pk.health({"gs": 80, "gsd": 1})["hs"] == "strong"
    assert pk.health({"gs": 80, "evf": 1})["hs"] == "redflag"
    items = [{"s": f"S{i}", "gs": 70, "mbx": [80, 30, 50, 50, 50, 50, 50], "secl": "Neutral"} for i in range(8)]
    les = pk.lessons(items, {f"S{i}": i / 10 - 0.3 for i in range(8)}, {"S0": {"secl": "Headwind", "gs": 40}})
    assert les["losers"][0]["s"] == "S0" and "sector turned to headwind" in les["losers"][0]["why"]
    w = pk.tune(pk.WEIGHTS, {"growth": 0.08, "compound": 0.0, "smart": 0.04, "undiscovered": -0.05,
                             "price": 0.06, "sector": 0.05})
    assert abs(sum(w.values()) - 100) < 0.5
    assert w["growth"] >= pk.FLOORS["growth"] and w["undiscovered"] <= pk.WEIGHTS["undiscovered"]
    assert all(pk.MIN_W - 0.5 <= v <= pk.MAX_W + 0.5 for k, v in w.items() if k not in pk.REMOVED)
    assert all(w[k] == 0 for k in pk.REMOVED)          # not scored at all


def test_cyclical_businesses_are_not_picked():
    import picks as pk
    assert pk.is_cyclical("Fast Moving Consumer Goods", "Sugar and Agro-Processing")
    assert pk.is_cyclical("Metals & Mining", "")
    assert pk.is_cyclical("Textiles", "Yarn Manufacturing")
    assert pk.is_cyclical("Fast Moving Consumer Goods", "Edible Oil Processing")
    assert pk.is_cyclical("Textiles", "Textiles and apparel")
    assert pk.is_cyclical("Chemicals", "Chlor-Alkali")
    assert pk.is_cyclical("Fast Moving Consumer Goods", "Agricultural Products")
    assert pk.is_cyclical("Services", "Offshore Support Services")
    assert pk.is_cyclical("Chemicals", "Agro-Chemicals")          # the chemicals sector is out
    assert pk.is_cyclical("Chemicals", "Specialty Chemicals")
    assert not pk.is_cyclical("Chemicals", "Paints and coatings")  # paint brands kept
    assert not pk.is_cyclical("Textiles", "Innerwear brand")
    assert not pk.is_cyclical("Healthcare", "Diagnostic Services")
    assert not pk.is_cyclical("Services", "Environmental Services")
    assert not pk.is_cyclical("Services", "Price comparison platform")
    assert not pk.is_cyclical("Information Technology", "IT Services")
    assert pk.score({"s": "A", "gs": 80, "mc": 1000, "cyl": 1, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, }) == {}
    assert pk.score({**QUAL, "s": "B", "gs": 80, "mc": 1000, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, })["mb"] > 0


def test_surprise_and_visibility_parts():
    import growth
    import picks as pk
    qs = _qs(1000, 0.03, n=12)
    for i, q in enumerate(qs):
        q["eps"] = 10 + (12 - i) * 0.2  # steady EPS growth...
    qs[0]["eps"] = 16.0                 # ...then a big beat this quarter
    qs[0]["reaction"] = 6.5
    s = growth.surprise(qs)
    assert s["sue"] > 2 and s["rx"] == 6.5 and "eacc" in s
    v = growth.visibility({"orderBookCr": 3000, "prevOrderBookCr": 2000, "capacityAddPct": 40},
                          [{"endDate": "2026-09-30"}], {"rev": 1000})
    assert v["ob"] == 3.0 and v["obg"] == 50.0 and v["ce"] == 40
    p = pk.parts({"gs": 70, **s, **v})
    assert p["surprise"] >= 70 and p["visibility"] >= 80
    assert len(pk.score({**QUAL, "s": "A", "gs": 70, "mc": 1000, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, **s, **v})["mbx"]) == len(pk.PARTS)


def test_picks_are_diversified_across_sectors_and_industries():
    import picks as pk
    rows = [{"s": f"AUTO{i}", "mb": 90 - i, "sec": "Auto", "ind": "Auto Components"} for i in range(10)]
    rows += [{"s": f"CHEM{i}", "mb": 80 - i, "sec": "Chemicals", "ind": f"Chem {i % 2}"} for i in range(10)]
    rows += [{"s": f"IT{i}", "mb": 60 - i, "sec": "IT", "ind": f"Software {i}"} for i in range(10)]
    out = pk.choose(rows, n=6)
    secs = [r["sec"] for r in out]
    assert secs.count("Auto") == 2 and secs.count("Chemicals") == 2 and secs.count("IT") == 2
    assert out[0]["s"] == "AUTO0"  # still best-first


def test_news_is_not_reread_when_nothing_is_new(tmp_path):
    """The same 2-3 day announcement window is fetched every run; repeats must
    not cost a Firestore read (that was ~25k reads a day)."""
    import run
    from store import LocalStore
    st = LocalStore(tmp_path)
    calls = {"n": 0}
    orig = st.get

    def get(path):
        calls["n"] += 1
        return orig(path)
    p = run.Pipeline(st, None, None, {"A": {"name": "A"}}, 1)
    st.get = get
    day = p.today.isoformat()  # recent: older news drops out of the 5-day window
    item = {"date": day + "T10:00:00", "title": "Board meeting", "text": "x"}
    p._news = {"A": [dict(item)]}
    p.flush_news()
    p._news = {"A": [dict(item)]}
    before = calls["n"]
    p.flush_news()
    assert calls["n"] == before
    p._news = {"A": [dict(item), {"date": day + "T12:00:00", "title": "New order", "text": "y"}]}
    p.flush_news()
    assert len(orig("news/A")["items"]) == 2


def test_picker_backtest_uses_only_past_data_and_counts_multibaggers():
    import picks as pk
    snaps, prices = {"2021-12-31": {}}, {}
    for i in range(60):
        good = i < 30
        snaps["2021-12-31"][f"S{i}"] = {
            "rgt": 30 if good else -5, "pgt": 35 if good else -10, "mt": 2 if good else -2, "cons": 100 if good else 25,
            "ret": 25 if good else 5, "de": 0.2, "mc": 1500, "m6": 20 if good else -10, "m12": 40, "hi52": -5,
            "rg": 25 if good else -5, "pg": 30 if good else -10,
            "iroce": 30 if good else 5, "gyrs": 4, "sg": 15, "sp": 20, "ebm": 15, "npm": 8}
        prices[(f"S{i}", "2021-12-31")] = 100
        prices[(f"S{i}", "now")] = 300 if good else 90
    sector_of = {f"S{i}": f"Sector{i % 10}" for i in range(60)}
    industry_of = {f"S{i}": ("Steel Products" if i == 0 else f"Industry{i % 15}") for i in range(60)}
    bt = pk.backtest(snaps, lambda s, t: prices.get((s, t)), sector_of, industry_of, years=(2021,))
    assert len(bt) == 1
    b = bt[0]
    assert b["start"] == "2021-12-31" and b["n"] == pk.N_PICKS
    assert "S0" not in b["picks"]        # steel: cyclical, excluded
    assert b["x2"] == pk.N_PICKS and b["avg"] == 200.0 and b["bench"] < b["avg"]
    assert b["baseX2"] == 50.0


def test_pipeline_stops_reading_at_its_daily_cap(tmp_path):
    """The app's users share the free 50k reads: the pipeline stops at READ_HARD."""
    import pytest
    import run
    from store import LocalStore
    p = run.Pipeline(LocalStore(tmp_path), None, None, {"A": {"name": "A"}}, 1)
    p.store.get("companies/A")  # fine below the cap
    p.state["quota"] = {"day": p.quota_day(), "reads": run.READ_HARD, "writes": 0}
    with pytest.raises(run.ReadCap):
        p.store.get("companies/A")


def test_processed_keys_trim_oldest_first_and_survive_reload():
    import run
    p = run.Processed(["res:old-1", "res:old-2"])
    for i in range(5):
        p.add(f"res:new-{i}")
    assert "res:new-4" in p and "res:old-1" in p
    kept = p.dump(3)
    q = run.Processed(kept)   # reload from saved fingerprints
    assert "res:new-4" in q and "res:new-2" in q and "res:old-1" not in q
    assert all(len(k) == 12 for k in kept)


def test_deep_history_fills_quarters_missing_from_a_short_company_doc(tmp_path):
    """A recent listing has < 12 quarters in companies/{sym}; history must not skip any."""
    import run
    from store import LocalStore

    class FakeNse:
        def financial_results(self, symbol=None, include_legacy=False):
            return [{"symbol": symbol, "xbrl": f"https://x/{q}.xml", "consolidated": True,
                     "quarterEnd": q, "filingDate": q} for q in
                    ("30-Sep-2026", "30-Jun-2026", "31-Mar-2026", "31-Dec-2025", "30-Sep-2025")]

        def download(self, url):
            return url.encode()

    st = LocalStore(tmp_path)
    st.set("companies/NEW", {"quarters": [{"period": "Q2FY27", "endDate": "2026-09-30"},
                                          {"period": "Q1FY27", "endDate": "2026-06-30"}]})
    p = run.Pipeline(st, FakeNse(), None, {"NEW": {"name": "New", "mcap": 500}}, 1)
    parsed = []

    def fake_parse(raw):
        from xbrl import Quarter
        url = raw.decode()
        parsed.append(url)
        return []
    run.parse_xbrl, orig = fake_parse, run.parse_xbrl
    try:
        p.process_deep_history(minutes=1)
    finally:
        run.parse_xbrl = orig
    # The two quarters in the company doc are skipped, the three older ones fetched.
    assert len(parsed) == 3


def test_split_in_a_thinly_traded_stock_is_adjusted_across_no_trade_days():
    from datetime import date
    import prices as px
    days = {}
    d0 = ["2026-06-01", "2026-06-02", "2026-06-03", "2026-06-04", "2026-06-05"]
    days[d0[0]] = {"ILLQ": [100.0, 1, 99.0]}
    days[d0[1]] = {"OTHER": [10.0, 1, 10.0]}          # ILLQ didn't trade
    days[d0[2]] = {"ILLQ": [51.0, 1, 50.0]}           # 1:2 split, prev close halved
    days[d0[3]] = {"OTHER": [10.0, 1, 10.0]}
    days[d0[4]] = {"ILLQ": [40.0, 1, 51.0]}           # a real 22% fall after a gap: not a split
    ds, cl, _ = px.History(days).series("ILLQ")
    assert round(cl[0], 1) == 50.0                    # split adjusted
    assert cl[2] == 40.0 and round(cl[1], 1) == 51.0  # the fall is kept
    assert px._clean_ratio(0.5) and px._clean_ratio(2 / 3) and not px._clean_ratio(0.78)


def test_picks_require_strong_growth_now_and_skip_holding_companies():
    import picks as pk
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, "mt": 0.5,
            "ind": "Auto Components"}
    assert pk.score(good)["mb"] > 0
    assert pk.score({**good, "pg": -86}) == {}                 # latest-quarter profit collapse (CEAT case)
    assert pk.score({**good, "pgt": -14.7, "mt": -17.9}) == {}  # profit + margins falling
    assert pk.score({**good, "pgt": 3.2}) == {}                # weak 12-month profit growth
    assert pk.score({**good, "rgt": 8.2}) == {}                # weak 12-month sales growth
    assert pk.score({**good, "ind": "Investment Company"}) == {}


def test_management_outlook_drives_the_score_and_can_veto_a_pick():
    import growth
    import picks as pk
    m = growth.management({"confidence": 85, "demand": "strong", "marginOutlook": "expanding",
                           "guidedGrowthNextYearPct": 25})
    assert m == {"conf": 85, "dem": 1, "mgo": 1, "gny": 25.0}
    base = {**QUAL, "s": "A", "gs": 75, "mc": 2000, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, "ind": "Pharma"}
    upbeat = pk.parts({**base, **m, "gd": 1, "tn": 1, "cr": 85})["mgmt"]
    gloomy = pk.parts({**base, "conf": 45, "dem": 0, "gd": 0, "tn": 0, "cr": 40, "gr": None})["mgmt"]
    assert upbeat >= 90 and gloomy < 50
    assert pk.score({**base, "tn": -1, "gd": -1}) == {}        # cautious + guidance cut
    assert pk.score({**base, "conf": 25}) == {}                # very low confidence
    assert pk.score({**base, "dem": -1, "mgo": -1}) == {}      # weak demand + shrinking margins
    assert pk.score({**base, **m})["mb"] > 0


def test_qa_directness_and_talk_vs_delivery():
    import growth
    import picks as pk
    assert growth.management({"qaDirectness": 20})["qad"] == 20
    base = {"conf": 85, "dem": 1, "gd": 1, "tn": 1, "qad": 80}
    delivers = pk.management_part({**base, "cr": 85})
    overpromises = pk.management_part({**base, "cr": 30, "qad": 25})
    assert delivers > overpromises + 20
    assert pk.talk_vs_delivery({"conf": 90, "cr": 40}) == 0
    assert "often misses" in " ".join(pk.health({"gs": 70, "conf": 90, "cr": 40})["hsw"])


def test_market_mood_and_down_regime_weights():
    import picks as pk
    import sectors as sx
    bull = [{"s": f"S{i}", "a200": 1, "a50": 1, "hi52": -2, "m1": 4, "m6": 15, "d1": 0.8} for i in range(60)]
    bear = [{"s": f"S{i}", "a200": 0, "a50": 0, "hi52": -35, "m1": -6, "m6": -18, "d1": -1.2} for i in range(60)]
    up, down = sx.market_mood(bull, []), sx.market_mood(bear, [])
    assert up["label"] in ("Greed", "Extreme greed") and up["regime"] == "up"
    assert down["label"] in ("Fear", "Extreme fear") and down["regime"] == "down"
    w = pk.regime_weights(pk.WEIGHTS, "down")
    assert w["price"] == pk.WEIGHTS["price"] * 0.5 and w["compound"] == pk.WEIGHTS["compound"] * 1.5
    assert pk.regime_weights(pk.WEIGHTS, "up") == pk.WEIGHTS


def test_signal_change_alerts_and_superstars(tmp_path):
    import flows as fl
    import run
    from store import LocalStore

    class N:
        sent = []

        def send(self, sym, title, body, data=None):
            self.sent.append((sym, title))
    n = N()
    p = run.Pipeline(LocalStore(tmp_path), None, n, {"A": {"name": "Alpha"}, "B": {"name": "Beta"}}, 1)
    p._signal_alerts([{"s": "A", "hs": "strong"}, {"s": "B", "hs": "steady"}])   # baseline: silent
    assert n.sent == []
    p._signal_alerts([{"s": "A", "hs": "weakening", "hsw": ["Growth Score down 12"]},
                      {"s": "B", "hs": "improving"}])
    assert n.sent == [("A", "Alpha: now Weakening")]   # steady -> improving isn't a recovery from trouble
    f = fl.Flows([{"s": "X", "d": "2026-06-01", "k": "bulk", "w": "ASHISH KACHOLIA", "b": 1, "v": 5.0},
                  {"s": "Y", "d": "2026-07-01", "k": "block", "w": "MUKUL MAHAVIR AGRAWAL", "b": -1, "v": 2.0}])
    st = {x["name"]: x for x in fl.superstars(f, "2025-01-01")}
    assert st["Ashish Kacholia"]["buys"][0]["s"] == "X" and st["Mukul Agrawal"]["sells"][0]["s"] == "Y"


def test_entry_zone_conviction_and_thesis_facts():
    import picks as pk
    import thesis as th
    assert pk.entry_zone({"ext200": 8, "a200": 1, "pe": 25, "hi52": -12}, 24) == "good"
    assert pk.entry_zone({"ext200": 60, "a200": 1, "pe": 30}, 25) == "stretched"
    assert pk.entry_zone({"ext200": 30, "a200": 1, "pe": 60}, 25) == "stretched"   # far above trend and rich
    assert pk.entry_zone({"ext200": -5, "a200": 0}, 25) == "below"
    assert pk.entry_zone({"ext200": 20, "a200": 1, "pe": 25, "hi52": -2}, 25) == "fair"
    hi = pk.conviction({"mb": 80, "mbx": [80, 70, 65, 60, 75, 70, 66, None, None], "liq": 5, "vol": 35, "mc": 3000})
    assert hi == {"cv": "high", "size": "5-7%"}
    assert pk.conviction({"mb": 80, "mbx": [], "liq": 0.5, "vol": 30, "mc": 3000})["cv"] == "speculative"
    assert pk.conviction({"mb": 65, "mbx": [70, 50], "liq": 3, "vol": 40, "mc": 5000})["cv"] == "medium"
    f = th.facts({"sec": "Auto", "mc": 2000, "rgt": 25, "pgt": 30, "rfl": "receivables"},
                 {"callNumbers": {"positives": ["New plant"], "concerns": ["Input costs"]}})
    assert "New plant" in f and "Input costs" in f and "receivables" in f


def test_guidance_multiples_are_not_percentages():
    import guidance as gd
    sjs = {"metric": "revenue_growth_yoy", "low": 1.2, "high": 1.5, "targetPeriod": "FY27",
           "statement": "Revenue growth outlook recalibrated to 1.2x-1.5x of the growth of the industry."}
    assert gd.is_multiple(sjs) and gd.format_target(sjs) == "1.2–1.5x"
    assert gd._mid(sjs) is None                      # not "1.35% guided growth"
    assert gd.evaluate(sjs, [])[0] == "pending"      # can't be checked against reported growth
    pct = {"metric": "ebitda_margin", "low": 29, "high": 30, "statement": "EBITDA margin 29%-30%"}
    assert not gd.is_multiple(pct) and gd.format_target(pct) == "29–30%"
    assert gd.credibility([{**sjs, "status": "met"}, {**pct, "status": "missed"}])["score"] == 0
    assert gd.is_multiple({"low": 2, "statement": "grow 2 times in 3 years"})
    assert not gd.is_multiple({"low": 15, "high": 18, "statement": "15-18% growth, 2x capacity"})


def test_guidance_repair_fixes_saved_multiples_for_every_company(tmp_path):
    import run
    from store import LocalStore
    st = LocalStore(tmp_path)
    st.set("companies/SJS", {"callInfo": {"gRev": 1.35}})
    st.set("companies/SJS/guidance/a", {"metric": "revenue_growth_yoy", "low": 1.2, "high": 1.5,
                                        "targetPeriod": "FY27", "target": "1.2–1.5%", "status": "met",
                                        "statement": "Outperform industry * 1.2x-1.5x"})
    st.set("companies/SJS/guidance/b", {"metric": "ebitda_margin", "low": 29, "high": 30, "target": "29–30%",
                                        "statement": "EBITDA margin 29%-30%", "status": "pending"})
    st.set("companies/SJS/concalls/Q2FY27", {"guidanceDiff": [
        {"label": "Revenue growth", "now": "1.2–1.5%", "direction": "new"},
        {"label": "EBITDA margin", "now": "29–30%", "direction": "new"}]})
    p = run.Pipeline(st, None, None, {"SJS": {"name": "SJS"}, "OTHER": {"name": "Other"}}, 1)
    p.state["gRepairFirst"] = ["SJS"]
    p.process_guidance_repair(per_day=1)          # SJS is fixed first, even with room for one company
    diffs = st.get("companies/SJS/concalls/Q2FY27")["guidanceDiff"]
    assert diffs[0]["now"] == "1.2–1.5x" and diffs[1]["now"] == "29–30%"
    p.state["gRepair"]["day"] = "x"               # next day: carry on with the rest
    p.process_guidance_repair()
    a, b = st.get("companies/SJS/guidance/a"), st.get("companies/SJS/guidance/b")
    assert a["unit"] == "x" and a["target"] == "1.2–1.5x" and a["status"] == "pending"
    assert b["target"] == "29–30%"                       # real percentages untouched
    assert (st.get("companies/SJS").get("callInfo") or {}).get("gRev") is None   # no fake 1.35% guided growth
    assert p.state["gRepair"]["finished"]


def test_picker_wants_good_businesses_with_durable_growth_and_a_clear_outlook():
    import metrics
    import picks as pk
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 25, "pgt": 30, "rg": 20, "pg": 15, "liq": 2}
    assert pk.score(good)["mb"] > 0
    # Landmark Cars case: thin-margin business, profit "growth" from a tiny base.
    assert pk.score({**good, "ebm": 5.3, "npm": 0.9, "roce": 12.8, "roe": 7.9}) == {}
    assert pk.score({**good, "npy": 0.4}) == {}                        # last year's margin ~0: base effect
    assert pk.score({**good, "roce": 9}) == {}                          # poor return on capital
    assert pk.score({**good, "roce": 13})["mb"] > 0                     # 12%+ is enough
    assert pk.score({**good, "roce": 11, "iroce": 25})["mb"] > 0        # ...or 10%+ if new capital earns well
    # One great quarter is not a trend; one-offs are not growth.
    assert pk.score({**good, "qs": [{"rg": 40, "pg": 300}] + [{"rg": 2, "pg": -10}] * 3}) == {}
    assert pk.score({**good, "oip": 45}) == {}                          # other income / one-off gains
    assert pk.score({**good, "spk": 60}) == {}                          # one quarter = most of the year
    # No recent word from management: kept, but ranked lower. A negative word excludes.
    silent = pk.score({**good, "lc": None})
    assert 0 < silent["mb"] and silent["mbx"][5] is None   # no concall: not punished
    assert pk.score({**good, "lc": 400})["mbx"][5] is None  # an old view counts as none
    # Fresh money raised, not yet invested (Yatharth): ROCE 10%+ is enough with strong margins.
    assert pk.score({**good, "roce": 9, "dil3": 25, "ebm": 23})["mb"] > 0   # flex bar 8%
    assert pk.score({**good, "roce": 9, "dil3": 2, "ebm": 23}) == {}       # normal bar 10%
    # Lenders: "poor cash conversion" is not a warning (loan growth uses cash).
    lender = {**good, "sec": "Financial Services", "roce": None, "roe": 18, "npm": 15}
    assert pk.score({**lender, "rf": 2, "rfl": "cash,dilution"})["mb"] > 0
    assert pk.score({**good, "rf": 2, "rfl": "cash,dilution"}) == {}
    # No slow growers.
    assert pk.score({**good, "rgt": 12}) == {} and pk.score({**good, "rg": 8}) == {}
    assert pk.score({**good, "gd": -1}) == {}                           # guidance cut
    # Lenders: return on equity and net margin.
    assert pk.score({**good, "sec": "Financial Services", "roce": None, "roe": 18, "npm": 15})["mb"] > 0
    assert pk.score({**good, "sec": "Financial Services", "roce": None, "roe": 9, "npm": 15}) == {}
    # Huge profit jump on modest sales growth gets limited growth credit.
    # one-off profit jump: past growth capped at 70 (then averaged with forward growth)
    assert pk.parts({**good, "gs": 95, "pg": 570, "rg": 25})["growth"] < pk.parts({**good, "gs": 95})["growth"]
    # Backtests can't see old concalls: everything else still applies.
    assert pk.score({**good, "lc": None}, history=True)["mb"] > 0
    # Metrics: one-off share, latest-quarter spike, year-ago margin.
    qs = _qs(100, 0.0, n=8)
    for q in qs:
        q.update(pbt=13.0, otherIncome=1.0, exceptional=0.0)
    m = metrics.compute(qs, None)
    assert m["oip"] == round(4 / 52 * 100, 1) and m["spk"] == 25.0 and m["npy"] == 10.0


def test_presentation_speaks_for_companies_without_concalls():
    import guidance as gd
    import run
    pres = {"kind": "presentation", "date": "2026-11-10", "id": "Q2FY27-pres-1110", "tone": "positive",
            "guidanceDiff": [{"direction": "new"}]}
    old_call = {"kind": "earnings", "date": "2025-11-01", "id": "Q2FY26", "tone": "cautious"}
    new_call = {"kind": "earnings", "date": "2026-08-10", "id": "Q1FY27", "tone": "cautious"}
    assert gd.call_info([old_call, pres], [])["id"] == "Q2FY27-pres-1110"   # no call for a year: slides speak
    assert gd.call_info([new_call, pres], [])["id"] == "Q1FY27"             # a recent call wins
    assert gd.call_info([pres], [])["tone"] == 1
    items = [{"kind": "presentation", "filed": "2026-11-10", "period": "Q2FY27", "id": "p"},
             {"kind": "earnings", "filed": "2025-11-01", "period": "Q2FY26", "id": "c"}]
    assert {i["id"] for i in run.Pipeline._wanted(items)} == {"p", "c"}
    items[1]["filed"] = "2026-08-10"
    assert {i["id"] for i in run.Pipeline._wanted(items)} == {"c"}


def test_filed_management_interviews_are_read_like_documents():
    import guidance as gd
    import run
    assert run._doc_kind("Updates", "regarding 'Interview of Mr. X, Executive Chairman with NDTV Profit'") == "interview"
    assert run._doc_kind("Updates", "Media Interaction of Mr. Y, Chairman and CEO with CNBC-TV18") == "interview"
    assert run._doc_kind("Updates", "participation of its MD & CEO in a podcast") == "interview"
    assert run._doc_kind("Investor Presentation", "Investor presentation Q2") == "presentation"
    assert run._doc_kind("Updates", "Appointment of Mr Z as CFO") is None
    talk = {"kind": "interview", "date": "2026-11-20", "id": "Q2FY27-int-1120", "tone": "positive"}
    assert gd.call_info([talk], [])["id"] == "Q2FY27-int-1120"


RSS_SAMPLE = """<rss><channel>
<item><title>Lumax Auto Tech MD says targets 25% revenue growth in FY27 - Moneycontrol</title>
<link>https://example.com/a</link><pubDate>Mon, 30 Nov 2026 08:00:00 GMT</pubDate><source>Moneycontrol</source></item>
<item><title>Lumax Auto Tech shares jump 5% - ET Markets</title>
<link>https://example.com/b</link><pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate><source>ET Markets</source></item>
<item><title>Minda Corp CEO plans new plant - BS</title>
<link>https://example.com/c</link><pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate><source>BS</source></item>
<item><title>Lumax Auto Tech chairman expects strong demand - Old News</title>
<link>https://example.com/d</link><pubDate>Mon, 01 Jun 2026 08:00:00 GMT</pubDate><source>Old News</source></item>
</channel></rss>"""


def test_news_headlines_quoting_management(tmp_path, monkeypatch):
    from datetime import date
    import headlines as hl
    import picks as pk
    import run
    from store import LocalStore
    today = date(2026, 12, 4)
    items = hl.parse_rss(RSS_SAMPLE, today, "Lumax Auto Technologies Ltd")
    # Management statement kept; price move, other company and stale item dropped.
    assert [i["url"] for i in items] == ["https://example.com/a"]
    assert items[0]["t"].endswith("FY27") and items[0]["src"] == "Moneycontrol"
    assert hl.short_name("Lumax Auto Technologies Ltd") == "Lumax Auto Technologies"
    # Score: lighter than a concall; no recent call -> blends with the silence score.
    assert pk.news_part({"nt": 1, "nd": 5}) == 80 and pk.news_part({"nt": 1, "nd": 90}) is None
    assert pk.news_part({"nt": -1, "nd": 5}) == 15
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 30, "pgt": 30, "rg": 20, "pg": 15, "lc": None}
    quiet, upbeat = pk.score(good), pk.score({**good, "nt": 1, "nd": 5})
    # No concall isn't punished: management is left out; upbeat news counts.
    assert upbeat["mbx"][5] == 80 and quiet["mbx"][5] is None and quiet["mb"] > 0
    # Pipeline step: fetch, judge, store; refreshed weekly.
    st = LocalStore(tmp_path)
    p = run.Pipeline(st, None, None, {"LUMAXTECH": {"name": "Lumax Auto Technologies Ltd"}}, 1)
    p.today = today
    p.state["newsQueue"] = ["LUMAXTECH"]
    monkeypatch.setattr(hl, "fetch", lambda name, d, s=None: hl.parse_rss(RSS_SAMPLE, d, name))
    monkeypatch.setattr(hl, "read", lambda cs: {c["symbol"]: {"tone": 1, "said": ["Targets 25% growth"], "gg": 25}
                                                 for c in cs})
    monkeypatch.setattr("time.sleep", lambda s: None)
    p.process_news_views()
    nv = st.get("companies/LUMAXTECH")["newsView"]
    assert nv["tone"] == 1 and nv["gg"] == 25 and nv["items"][0]["src"] == "Moneycontrol"
    calls = []
    monkeypatch.setattr(hl, "fetch", lambda *a, **k: calls.append(1) or [])
    p.process_news_views()
    assert not calls                       # done this week


def test_news_headlines_match_the_right_company():
    import headlines as hl
    assert not hl.name_matcher("MPS Limited").search("Rahul Gandhi targets MPs who backed the Bill")
    assert hl.name_matcher("MPS Limited").search("MPS CEO says digital learning demand is strong")
    assert not hl.name_matcher("Indian Hotels Company Ltd").search("Indian Railways plans new trains")
    assert hl.name_matcher("Indian Hotels Company Ltd").search("Indian Hotels MD sees strong demand")
    assert hl.name_matcher("Lumax Auto Technologies Ltd").search("Lumax Auto raises FY27 outlook")
    assert not hl.parse_rss(RSS_SAMPLE.replace("Lumax Auto Tech MD", "Lumax Auto Tech shares jump; MD"),
                            __import__("datetime").date(2026, 12, 4), "Lumax Auto Technologies Ltd")


def test_cyclicals_by_their_numbers_and_one_year_wonders_are_not_picked():
    import picks as pk
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 30, "pgt": 30, "rg": 20, "pg": 15}
    assert pk.score(good)["mb"] > 0
    assert pk.score({**good, "pdy": 4, "mdd": 22, "mddr": 75}) == {}   # IOL Chemicals: profit fell 4 of 7 years
    assert pk.score({**good, "pdy": 1, "mdd": 8.2, "mddr": 52}) == {}  # Century Ply: half its margin gone
    assert pk.score({**good, "pdy": 2, "mdd": 6, "mddr": 30}) == {}
    assert pk.score({**good, "pdy": 0, "mdd": 17.3, "mddr": 22})["mb"] > 0  # Tips: 78% -> 60% is no cycle
    assert pk.score({**good, "pdy": 1, "mdd": 3, "mddr": 20})["mb"] > 0     # a normal dip is fine
    assert pk.score({**good, "yrs": 6, "gyrs": 1})["mb"] > 0    # no 3-year record rule: the current phase counts
    assert pk.score({**good, "r3y": 8})["mb"] > 0
    # Short NSE history (moved from SME): judged on quarters.
    assert pk.score({**good, "yrs": 1, "gyrs": 0, "r3y": None, "qrec": 5})["mb"] > 0   # Vintage Coffee
    assert pk.score({**good, "yrs": 1, "gyrs": 0, "r3y": None, "qrec": 2, "qyy": 8})["mb"] > 0  # record not required
    assert pk.score({**good, "liq": 0.5}) == {}                 # hard to trade
    assert pk.is_cyclical("Consumer Durables", "Plywood and laminates")
    assert not pk.is_cyclical("Fast Moving Consumer Goods", "Coffee Processing")


def test_recent_listings_qualify_on_every_quarter_since_listing():
    import picks as pk
    ipo = {**QUAL, "s": "IPO", "gs": 80, "mc": 3000, "rgt": 30, "pgt": 30, "rg": 20, "pg": 15,
           "yrs": 1, "gyrs": 0, "r3y": None, "qyy": 4, "qrec": 4, "roce": 22}
    s = pk.score(ipo)
    assert s["nl"] == 1 and s["mb"] == pk.score({**ipo, "qyy": 9, "qrec": 9})["mb"] - pk.NEW_LISTING_PENALTY
    # Never removed for a short record: judged on the quarters since listing.
    weak = [{"rg": 20, "pg": 15}, {"rg": 5, "pg": -3}, {}, {}]
    assert pk.score({**ipo, "qs": weak}) == {}                                   # a quarter shrank
    assert pk.score({**ipo, "qs": [{"rg": 30, "pg": 25}, {}, {}, {}], "qyy": 1})["nl"] == 1
    assert pk.score({**ipo, "roce": 13})["mb"] > 0                             # normal 12% bar
    assert pk.score({**ipo, "lc": None})["mb"] > 0                             # silence: ranked lower
    assert pk.score({**ipo, "rgt": None, "pgt": None, "pg": 25, "rg": 26})["mb"] > 0   # no 12-month figures yet: latest quarter
    assert pk.score({**ipo, "rgt": None, "pgt": None, "pg": 6, "rg": 26}) == {}   # ...profit must still grow 10%+
    assert pk.score({**ipo, "rgt": None, "pgt": None, "pg": 25, "rg": 22}) == {}  # ...and sales 25%+


def test_new_listings_join_the_main_list_outside_the_sector_limit():
    import picks as pk
    rows = [{"s": f"H{i}", "mb": 90 - i, "sec": "Healthcare", "ind": f"I{i}"} for i in range(3)]
    rows += [{"s": f"N{i}", "mb": 70 - i, "sec": "Healthcare", "ind": f"J{i}", "nl": 1} for i in range(5)]
    top = [x["s"] for x in pk.choose(rows)]
    assert [x["s"] for x in pk.choose(rows, fill=False)] == ["H0", "H1"]   # 2 per sector, new listings included
    assert top == ["H0", "H1", "H2"]            # too few for 20: a 3rd per sector fills
    rows.append({"s": "NX", "mb": 95, "sec": "Tech", "ind": "Software", "nl": 1})
    assert pk.choose(rows)[0]["s"] == "NX" and pk.choose(rows)[0]["nl"] == 1


def test_promise_vs_delivery_streak_checklist_and_thesis_breaks():
    import guidance as gd
    import picks as pk
    calls = [{"kind": "earnings", "date": f"2026-{m:02d}-10", "id": f"c{m}", "tone": "positive",
              "guidanceDiff": [{"direction": d}]} for m, d in ((2, "new"), (5, "raised"), (8, "raised"), (11, "raised"))]
    assert gd.call_info(calls, [])["gUp"] == 3
    calls[-1]["guidanceDiff"] = [{"direction": "cut"}]
    assert gd.call_info(calls, [])["gUp"] == 0
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 30, "pgt": 30, "rg": 20, "pg": 15}
    assert pk.management_part({**good, "gup": 3, "gdel": 5}) > pk.management_part({**good, "gup": 0, "gdel": -10})
    assert pk.failed_checks(good) == ""
    assert pk.failed_checks({**good, "roce": 5}) == "quality"
    assert set(pk.failed_checks({**good, "pdy": 4, "mc": 60000}).split(",")) == {"cyclical", "size"}
    h = pk.health({**good, "gd": -1, "gdel": -12, "rg": 8, "gr": 20, "pb12": -3})
    assert h["hs"] == "weakening" and h["hsw"][0] == "Management cut its guidance"
    assert any("behind guidance" in w for w in h["hsw"])
    assert not pk.thesis_breaks(good)


def test_screener_does_not_shadow_the_price_history():
    """Regression: market-mood code reused `hist`, so the picks step received a
    dict instead of the price history and failed every rebuild."""
    import inspect
    import run
    src = inspect.getsource(run.Pipeline.process_screener)
    import re
    assert not re.search(r"(?<![\w])hist = self\.state", src) and "mood_hist" in src


def test_macro_features_use_sector_sensitivity_without_lookahead():
    import macro as mc
    import ml
    csv_txt = "observation_date,X\n2026-01-01,100\n2026-01-02,.\n2026-07-01,130\n"
    ds, vs = mc.parse_csv(csv_txt)
    assert ds == ["2026-01-01", "2026-07-01"] and vs == [100.0, 130.0]
    # Monthly crude: up 5% in even months, down 5% in odd months.
    months = [f"{2020 + i // 12}-{i % 12 + 1:02d}-28" for i in range(48)]
    crude, val = [], 100.0
    for i, m in enumerate(months):
        val *= 1.05 if i % 2 == 0 else 0.95
        crude.append((m, val))
    mac = mc.Macro({"crude": ([m for m, _ in crude], [v for _, v in crude]),
                    "inr": ([], []), "us10": ([], []), "in10": ([], [])})
    sector_of = {f"O{i}": "Oil" for i in range(6)} | {f"P{i}": "Paints" for i in range(6)}
    snaps = {}
    for i, m in enumerate(months):
        up = i % 2 == 0
        snaps[m] = {s: {"m1": (8 if up else -8) if s.startswith("O") else (-4 if up else 4), "m6": 0, "sm6": 0}
                    for s in sector_of}
    betas = mc.add_to_snapshots(snaps, sector_of, mac)
    assert betas["Oil"]["crude"] > 0 > betas["Paints"]["crude"]     # oil gains, paints lose when crude rises
    early = snaps[months[5]]["O0"]["xcrude"]
    assert early is None                                              # too little history yet: no look-ahead
    assert not any(n in ml.NAMES for n in mc.FEATURES)  # macro inputs left out of the model (your call)
    ics = ml.feature_ics({months[0]: {}}, {}, mc.FEATURES)
    assert ics == {n: None for n in mc.FEATURES}


def test_weight_tuning_keeps_growth_and_management_floors():
    import picks as pk
    drifted = {"growth": 8.8, "compound": 7.9, "smart": 16.7, "undiscovered": 5.9, "price": 15.7, "mgmt": 16.1,
               "sector": 17.3, "visibility": 6.3, "surprise": 5.4}
    ics = {"smart": 0.06, "price": 0.05, "sector": 0.06, "surprise": 0.01, "growth": 0.004, "compound": 0.02,
           "undiscovered": 0.02}
    w = pk.tune(drifted, ics)
    assert w["growth"] >= pk.FLOORS["growth"] and w["mgmt"] >= pk.FLOORS["mgmt"]
    assert abs(sum(w.values()) - 100) < 0.5


def test_new_age_scaling_path_and_stricter_chemicals():
    import picks as pk
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 30, "pgt": 30, "rg": 20, "pg": 15}
    young = {**good, "roce": 5, "ebm": 4, "npm": 1, "npy": 0.5, "mt": 0}  # still scaling, thin base
    assert pk.score(young) == {}
    assert pk.score({**young, "rgt": 28, "mt": 1.5})["mb"] > 0          # 25%+ sales, margins expanding
    assert pk.score({**young, "rgt": 22, "mt": 1.5}) == {}              # 22% is not enough for the new-age path
    losing = {**young, "rgt": 30, "rg": 25, "mt": 3, "ebm": -2, "npm": -5, "pgt": None, "pg": None,
              "qs": [{"rg": 30, "pg": None}] * 4}
    assert pk.score(losing)["mb"] > 0                                   # loss-making but scaling, losses narrowing
    assert pk.score({**losing, "mt": -1}) == {}                         # margins getting worse: no
    assert pk.score({**good, "sec": "Chemicals", "ind": "Specialty Chemicals"}) == {}   # chemicals out
    assert pk.score({**good, "sec": "Chemicals", "ind": "Paints and coatings"})["mb"] > 0  # paint brands kept
    assert pk.score({**good, "pdy": 1, "mddr": 25})["mb"] > 0           # other sectors: normal test
    assert pk.with_floors(pk.WEIGHTS)["growth"] >= 30


def test_list_fills_to_20_with_a_third_per_sector_only_when_needed():
    import picks as pk
    rows = [{"s": f"{sec}{i}", "mb": 90 - i - j, "sec": sec, "ind": f"{sec}-{i}"} for j, sec in enumerate("ABCDEFG")
            for i in range(4)]
    out = pk.choose(rows)
    secs = [x["sec"] for x in out]
    assert len(out) == 21 and max(secs.count(s) for s in "ABCDEFG") == 3 and min(secs.count(s) for s in "ABCDEFG") >= 2
    many = [{"s": f"S{k}", "mb": 50 + k, "sec": f"Sec{k}", "ind": f"I{k}"} for k in range(25)]
    assert len(pk.choose(many)) == 25                                   # enough sectors: 2-per-sector holds


THREAT_RSS = """<rss><channel>
<item><title>UltraTech enters cables and wires business with Rs 1,800 crore plant - ET</title>
<link>https://e/1</link><pubDate>Mon, 30 Nov 2026 08:00:00 GMT</pubDate><source>ET</source></item>
<item><title>Cables and wires stocks rally on strong demand - BS</title>
<link>https://e/2</link><pubDate>Mon, 30 Nov 2026 08:00:00 GMT</pubDate><source>BS</source></item>
</channel></rss>"""


def test_seasonal_businesses_and_industry_threats(tmp_path, monkeypatch):
    from datetime import date
    import metrics
    import picks as pk
    import run
    import threats as th
    from store import LocalStore
    # Vadilal: the April-June quarter is the biggest in both years.
    revs = [463, 680, 416, 238, 341, 506, 274, 204]
    labels = ["Q2", "Q1", "Q4", "Q3", "Q2", "Q1", "Q4", "Q3"]
    qs = [{"period": f"{l}FY{27 - i // 4}", "revenue": v} for i, (l, v) in enumerate(zip(labels, revs))]
    assert metrics.seasonality(qs)["sea"] == 1
    grower = [{"period": f"{l}FY{27 - i // 4}", "revenue": 100 * 1.08 ** (8 - i)} for i, l in enumerate(labels)]
    assert "sea" not in metrics.seasonality(grower)          # biggest is just the latest: growth
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 30, "pgt": 30, "rg": 20, "pg": 15}
    assert pk.score({**good, "sea": 1}) == {}
    assert pk.score({**good, "ind": "Ice cream and dairy"}) == {}
    assert pk.score({**good, "rgt": 19}) == {}                  # CARE: 19% sales growth is below the 20% bar
    # Threats: high excludes, rising ranks lower, and it shows as a reason.
    assert pk.score({**good, "thr": 2}) == {}
    assert pk.score({**good, "thr": 1, "thrw": "x"})["mb"] == pk.score(good)["mb"] - pk.THREAT_PENALTY
    assert pk.thesis_breaks({**good, "thr": 2, "thrw": "UltraTech entering"})[0] == "Industry threat: UltraTech entering"
    heads = th.parse(THREAT_RSS, date(2026, 12, 6), "Cables and Wires")
    assert [h["t"][:9] for h in heads] == ["UltraTech"]          # only competition news
    assert th.industry_words("Cables and Wires") == ["cable", "wire"]
    noise = THREAT_RSS.replace("UltraTech enters cables and wires business", "Protest enters 14th day")
    assert th.parse(noise, date(2026, 12, 6), "Cables and Wires") == []   # not about the industry
    # Pipeline step: judge industries, store meta/threats.
    st = LocalStore(tmp_path)
    st.set("companies/FINCABLES", {"profile": {"industry": "Cables and Wires"},
                                   "callNumbers": {"concerns": ["New entrant may cause pricing pressure"]}})
    p = run.Pipeline(st, None, None, {"FINCABLES": {"name": "Finolex Cables"}}, 1)
    p.today = date(2026, 12, 6)
    p.state["threatQueue"] = ["Cables and Wires"]
    seen = {}
    monkeypatch.setattr(th, "fetch", lambda ind, d, s=None: th.parse(THREAT_RSS, d))
    def fake_judge(items):
        seen["items"] = items
        return {"Cables and Wires": {"level": 2, "why": "UltraTech entering", "entrants": ["UltraTech"]}}
    monkeypatch.setattr(th, "judge", fake_judge)
    monkeypatch.setattr("time.sleep", lambda s: None)
    p.process_industry_threats()
    assert st.get("meta/threats")["items"]["Cables and Wires"]["level"] == 2
    assert seen["items"][0]["concerns"] == ["FINCABLES: New entrant may cause pricing pressure"]


def test_threat_level_capped_for_broad_industries():
    import threats as th
    assert th.effective_level("Financial Services", {"level": 2}) == 1
    assert th.effective_level("Cables and Wires", {"level": 2}) == 2
    assert th.effective_level("Logistics", None) == 0


def test_sector_tracker_your_sectors_numbers_and_winners(tmp_path, monkeypatch):
    import run
    import tracker as trk
    import tracker_themes as tt
    from store import LocalStore
    assert trk.theme_of("Diagnostics")["id"] == "diagnostics"
    assert trk.theme_of("Hospitality") is None
    assert trk.theme_of("Broadcasting") is None
    assert trk.theme_of("Cables and Wires")["id"] == "wires-cables"
    assert trk.theme_of("Telecom Cables") is None             # Sterlite / HFCL: not wires & cables
    assert trk.theme_of("Steel Wires") is None
    # Your sectors: your companies in your order, even without data yet.
    h = lambda s, mc, rg: {"s": s, "ind": "Hospitals", "mc": mc, "rg": rg, "lc": 30}
    rows = [h("YATHARTH", 5000, 35), h("PARKHOSPS", 6000, 28), h("MEDANTA", 30000, 22), h("MAXHEALTH", 90000, 18),
            h("OTHERHOSP", 4000, 50),
            {"s": "LAB1", "ind": "Diagnostics", "mc": 3000, "rg": 20, "lc": 20},
            {"s": "LAB2", "ind": "Diagnostics", "mc": 2000, "rg": 30, "lc": 20},
            {"s": "TINY", "ind": "Widgets", "mc": 500, "rg": 60, "lc": 20}]
    groups = trk.members(rows)
    assert [r["s"] for r in groups["hospitals"]] == ["YATHARTH", "PARKHOSPS", "MEDANTA", "MAXHEALTH"]
    assert [r["s"] for r in groups["auto-diagnostics"]] == ["LAB1", "LAB2"]
    assert [r["s"] for r in groups["auto-microcap"]] == ["TINY"]
    assert "auto-hospitals" not in groups                     # your list covers hospitals
    assert groups["jewellery-retail"][0] == {"s": "TITAN"}    # no data yet: still listed
    # App's own winner: delivered guidance and grew fastest; a miss never wins.
    table = [{**r, "del": d} for r, d in zip(groups["hospitals"], ["Overachieved", "Missed", "On track", "Yes"])]
    win, why = trk.winners(table)
    assert win[0] == "YATHARTH" and "beat its guidance" in why["YATHARTH"]
    assert "PARKHOSPS" not in win
    # Pipeline: build, queue, extract, merge into meta/tracker.
    st = LocalStore(tmp_path)
    companies = {r["s"]: {"callInfo": {"id": "Q2FY27"}} for r in rows}
    for s in companies:
        st.set(f"companies/{s}/concalls/Q2FY27", {"period": "Q2FY27", "summary": {"guidance": ["30% growth"]}})
    doc = trk.build(rows, companies, {r["s"]: r["s"].title() for r in rows}, "2026-12-09")
    hosp = next(t for t in doc["themes"] if t["id"] == "hospitals")
    assert hosp["mine"] == 1 and hosp["yq"] == tt.YOUR_QUARTER
    assert hosp["yw"] == ["YATHARTH", "PARKHOSPS", "MEDANTA"]
    wires = next(t for t in doc["themes"] if t["id"] == "wires-cables")
    assert wires["tag"] == "Temporary headwinds" and wires["yw"] == ["VMARCIND"]
    assert next(r for r in wires["rows"] if r["s"] == "VMARCIND")["n"] == "V-Marc India"   # SME, no data yet
    st.set("meta/tracker", doc)
    p = run.Pipeline(st, None, None, {s: {"name": s} for s in companies}, 1)
    call_ids = {s: "Q2FY27" for s in companies}
    p.state["trackerQueue"] = [[s, tid, "Q2FY27"] for s, tid in trk.queue(rows, companies, call_ids)]
    assert ["YATHARTH", "hospitals", "Q2FY27"] in p.state["trackerQueue"]
    assert not any(q[0] == "TITAN" for q in p.state["trackerQueue"])   # no concall on record

    def fake_extract(asks):
        return {a["symbol"]: {"k": {a["kpis"][0][0]: "24%"} if a["kpis"] else {}, "rev": "30-40%",
                              "mgn": "23-24%", "del": "Overachieved" if a["symbol"] == "YATHARTH" else "Yes",
                              "rem": "3x beds"} for a in asks}
    monkeypatch.setattr(trk, "extract", fake_extract)
    for _ in range(5):
        p.process_tracker()
    doc = st.get("meta/tracker")
    hosp = next(t for t in doc["themes"] if t["id"] == "hospitals")
    y = next(r for r in hosp["rows"] if r["s"] == "YATHARTH")
    assert y["k"]["beds"] == "24%" and y["rev"] == "30-40%" and hosp["winners"][0] == "YATHARTH"
    assert st.get("companies/YATHARTH")["tracker"]["callId"] == "Q2FY27"
    assert p.state["trackerQueue"] == []
    companies = {s: {**c, "tracker": (st.get(f"companies/{s}") or {}).get("tracker")} for s, c in companies.items()}
    assert trk.queue(rows, companies, call_ids) == []


def test_sector_tracker_fills_gaps_without_ai():
    import tracker as trk
    assert trk.delivered_from_numbers({"rg": 40, "gr": 30}) == "Overachieved"
    assert trk.delivered_from_numbers({"rg": 29, "gr": 30}) == "Yes"
    assert trk.delivered_from_numbers({"rg": 25, "gr": 30}) == "Missed slightly"
    assert trk.delivered_from_numbers({"rg": 10, "gr": 30}) == "Missed"
    assert trk.delivered_from_numbers({"rg": 35, "gr": 30, "gm": 20, "ebm": 15}) == "Margin missed"
    assert trk.delivered_from_numbers({"rg": 35}) is None
    rows = [{"s": f"L{i}", "ind": "Diagnostics", "mc": 1000 * (i + 1), "rg": 40 - i, "gr": 30, "lc": 30}
            for i in range(30)]
    companies = {"L29": {"callNumbers": {"capacityNote": "Doubling labs by FY28", "period": "Q2FY27"}}}
    doc = trk.build(rows, companies, {}, "2026-12-09")
    d = next(t for t in doc["themes"] if t["id"] == "auto-diagnostics")
    assert len(d["rows"]) == trk.MAX_PER_THEME
    assert sum(1 for r in d["rows"] if r.get("top")) >= trk.PEERS
    l29 = next(r for r in d["rows"] if r["s"] == "L29")
    assert l29["rem"] == "Doubling labs by FY28" and l29["del"] == "Missed" and l29["dc"] == 1
    assert trk.merge(doc, "L29", "auto-diagnostics", {"del": "Yes", "rem": "New labs"})
    l29 = next(r for r in d["rows"] if r["s"] == "L29")
    assert l29["del"] == "Yes" and "dc" not in l29 and l29["rem"] == "New labs"
    trk.merge(doc, "L29", "auto-diagnostics", {"del": "NA"})
    assert next(r for r in d["rows"] if r["s"] == "L29")["dc"] == 1



def test_nse_sme_half_years():
    import metrics
    import picks as pk
    from datetime import date
    from xbrl import half_label, is_half
    assert half_label(date(2026, 9, 30)) == "H1FY27" and half_label(date(2027, 3, 31)) == "H2FY27"
    assert is_half("H1FY27") and not is_half("Q2FY27")
    halves = [{"period": "H1FY27", "endDate": "2026-09-30", "revenue": 150, "pat": 15, "ebitda": 24},
              {"period": "H2FY26", "endDate": "2026-03-31", "revenue": 130, "pat": 12, "ebitda": 20},
              {"period": "H1FY26", "endDate": "2025-09-30", "revenue": 100, "pat": 10, "ebitda": 16},
              {"period": "H2FY25", "endDate": "2025-03-31", "revenue": 90, "pat": 8, "ebitda": 14}]
    m = metrics.compute(halves, 100.0)
    assert m["rg"] == 50.0                       # H1FY27 vs H1FY26
    assert m["rev"] == 280 and m["rgt"] == round((280 / 190 - 1) * 100, 1)   # last 2 halves vs the 2 before
    assert pk.score({**QUAL, "s": "S", "gs": 90, "mc": 500, "rgt": 40, "pgt": 40, "rg": 40, "pg": 40,
                     "sme": 1}) == {}       # SME: not in the multibagger picker


def test_winner_model_learns_your_picks_and_is_gated():
    import random
    import winner_model as wm
    random.seed(1)
    # 14 sectors where you always pick the fastest grower: the model should find them.
    sectors = []
    for k in range(14):
        rows = [{"s": f"S{k}_{i}", "mc": 1000 + 100 * i, "rg": random.uniform(0, 60), "gr": 25,
                 "tn": random.choice([0, 1]), "rgt": random.uniform(0, 40)} for i in range(5)]
        best = max(rows, key=lambda r: r["rg"])["s"]
        sectors.append((f"q:{k}", rows, {best}))
    model, rep = wm.train_and_test(sectors)
    assert rep["sectors"] == 14 and rep["model"] >= 10 and rep["model"] > rep["chance"]
    assert rep["weights"]["growth"] > 0
    # Too few sectors: never used, however well it scores.
    model, rep = wm.train_and_test(sectors[:5])
    assert model is None and not rep["used"]
    snaps = {"Q2FY27": wm.snapshot({"A": {"s": "A", "rg": 10, "x": 1}}, ["A", "B"])}
    assert snaps["Q2FY27"] == {"A": {"s": "A", "rg": 10}}



def test_picker_thinks_like_your_course():
    import picks as pk
    good = {**QUAL, "s": "G", "gs": 80, "mc": 2000, "rgt": 30, "pgt": 30, "rg": 30, "pg": 25, "lc": 30}
    base = pk.score(good)["mb"]
    assert pk.score({**good, "rgt": 22}) == {}                       # under 25% sales growth: not a growth story
    assert pk.score({**good, "gr": 12}) == {}                        # management guides only 12%
    assert pk.score({**good, "gr": 15}) == {}                        # under 20% guided: won't double in ~3 years
    assert pk.score({**good, "gr": 30, "rgt": 26, "pgt": 12, "pg": 10}) == {}  # sales yes, profit won't double
    assert pk.score({**good, "gr": 22})["mb"] > 0                    # 22% guided + 30% delivered: ~double
    assert pk.score({**good, "gr": 45, "gdel": -15})["mb"] > 0       # no delivery check
    assert pk.score({**good, "gr": 32, "gdel": -2})["mb"] > 0        # roughly delivered
    assert pk.score({**good, "yw": 1})["mb"] == min(100, base + pk.YOUR_WINNER_BONUS)
    assert pk.score({**good, "aw": 1})["mb"] == min(100, base + pk.APP_WINNER_BONUS)
    assert any("slowed" in b for b in pk.thesis_breaks({**good, "rgt": 18}))


def test_missing_growth_filled_from_halves_and_the_call():
    import metrics
    import tracker as trk
    # Moved from SME to quarterly: Q1+Q2 FY27 vs the year-ago half H1FY26.
    qs = [{"period": "Q2FY27", "endDate": "2026-09-30", "revenue": 80, "pat": 8},
          {"period": "Q1FY27", "endDate": "2026-06-30", "revenue": 70, "pat": 7},
          {"period": "H2FY26", "endDate": "2026-03-31", "revenue": 130, "pat": 12},
          {"period": "H1FY26", "endDate": "2025-09-30", "revenue": 100, "pat": 10},
          {"period": "H2FY25", "endDate": "2025-03-31", "revenue": 90, "pat": 8}]
    m = metrics.compute(qs, 100.0)
    assert m["rg"] == 50.0 and m["rgh"] == 1          # 150 vs 100
    assert m["rgt"] == round((280 - 190) / 190 * 100, 1)
    # Q1 alone doesn't close a half: no guess.
    assert metrics.compute(qs[1:], 100.0).get("rg") is None
    # Plain quarterly companies are untouched.
    plain = [{"period": "Q2FY27", "endDate": "2026-09-30", "revenue": 80},
             {"period": "Q2FY26", "endDate": "2025-09-30", "revenue": 40}]
    assert "rgh" not in metrics.compute(plain, 1.0) and metrics.compute(plain, 1.0)["rg"] == 100.0

    # New listing: no year-ago quarter, so the growth said on the call.
    row = {"s": "NEW"}
    trk.said_growth(row, 42.0)
    assert row["rg"] == 42.0 and row["rgc"] == 1
    row = {"s": "OLD", "rg": 10.0}
    trk.said_growth(row, 42.0)
    assert row["rg"] == 10.0 and "rgc" not in row
    assert trk._said_growth("abc") is None and trk._said_growth(5000) is None


def test_picker_values_forward_growth_peg_margin_capex_order_book():
    import picks as pk
    base = {"rgt": 30, "gr": 30, "pe": 30, "ebm": 20, "mt": 0}
    f = pk.forward(base)
    assert f["fg"] == 30.0 and f["peg"] == 1.0
    assert pk.forward({**base, "ob": 3, "ce": 40})["fg"] == 35.0     # order book + new capacity
    assert pk.forward({**base, "gd": -1})["fg"] == 25.0              # guidance cut
    assert pk.forward({"rgt": 40})["fg"] == 30.0                     # no guidance: growth fades
    cheap, dear = pk.parts({**base, "pe": 20}), pk.parts({**base, "pe": 80})
    assert cheap["value"] > dear["value"]                            # lower PEG / PE wins
    assert pk.parts({**base, "ebm": 28})["margin"] > pk.parts({**base, "ebm": 8})["margin"]
    assert pk.parts({**base, "ob": 3, "cx": 50})["visibility"] > pk.parts({**base, "ob": 0.5})["visibility"]
    assert pk.parts({"rgt": 30})["value"] is None                     # no PE on record: unknown
    w = pk.with_floors(pk.WEIGHTS)
    assert w["value"] == 0 and w["price"] == 0                       # fast growers carry high PEs: not scored
    assert w["visibility"] >= 20 and w["margin"] >= 12
    # The ML picker leaves out SME stocks for now, and illiquid ones.
    gro = {"rgt": 28, "pgt": 22, "rg": 18, "pg": 10, "npm": 8}
    assert not pk.ml_eligible({**gro, "rgt": 22, "ml": 90, "mc": 300, "liq": 2})    # under 25% sales growth
    assert pk.ml_eligible({**gro, "pgt": 5, "ml": 90, "mc": 300, "liq": 2})         # sales growth is what counts
    assert not pk.ml_eligible({**gro, "ml": 70, "sme": 1, "mc": 300, "liq": 5})
    assert not pk.ml_eligible({**gro, "ml": 70, "mc": 300, "liq": 0.3})
    assert pk.ml_eligible({**gro, "ml": 70, "mc": 300, "liq": 2})
    # Growers only, strong scores only.
    assert not pk.ml_eligible({**gro, "ml": 45, "mc": 300, "liq": 2})
    assert not pk.ml_eligible({**gro, "rgt": 1, "ml": 90, "mc": 300, "liq": 2})     # no growth (Concor)
    assert not pk.ml_eligible({**gro, "pg": -95, "ml": 90, "mc": 300, "liq": 2})    # profit collapse (Westlife)
    assert not pk.ml_eligible({**gro, "npm": -3, "ml": 90, "mc": 300, "liq": 2})    # loss-making
    # ...but no cyclicals.
    assert not pk.ml_eligible({**gro, "ml": 70, "mc": 3000, "liq": 5, "sec": "Metals & Mining"})
    assert not pk.ml_eligible({**gro, "ml": 70, "mc": 3000, "liq": 5, "ind": "Cement & Cement Products"})
    assert not pk.ml_eligible({**gro, "ml": 70, "mc": 3000, "liq": 5, "cyl": 1})
    assert pk.ml_eligible({**gro, "ml": 70, "mc": 3000, "liq": 5, "ind": "Hospital"})


def test_ml_sees_the_outlook_known_then_and_sme_weeks_merge():
    import ml
    import weekly as wk
    oh = [{"d": "2025-05-20", "gr": 25, "ob": 2.5}, {"d": "2025-08-14", "gr": 30, "cx": 40}]
    assert ml.outlook_asof(oh, "2025-07-31") == {"gr": 25, "ob": 2.5}   # only what was known then
    assert ml.outlook_asof(oh, "2025-09-30") == {"gr": 30, "cx": 40, "grd": 5}  # guidance raised 25 -> 30
    assert ml.outlook_asof(oh, "2026-06-30") == {}                       # too old
    assert {"gr", "grd", "gd", "tn", "calls12", "ob", "cx", "fg", "sq4"} <= set(ml.NAMES)
    # No valuation, price, ownership, sector or macro inputs; no profitability level.
    assert not {"peg", "ey", "bp", "pe_rel", "logmc", "m6", "m12", "hi52", "ph", "ib12", "inst", "sg", "sm6",
                "xcrude", "ret", "ebm", "npm", "iroce"} & set(ml.NAMES)
    tone = [{"d": "2025-05-20", "gr": 25, "tn": 1, "gd": 1, "calls12": 4}]
    assert ml.outlook_asof(tone, "2025-06-30") == {"gr": 25, "tn": 1, "gd": 1, "calls12": 4}
    doc = {"weeks": ["2025-01-03", "2025-01-10"], "names": {}, "data": {"A": [[10, 5], [11, 5]]}}
    assert wk.merge_week(doc, "2025-01-10", {"S": [50, 1]}, {"S": "SMESTK"})
    assert doc["data"]["S"] == [0, [50, 1]] and doc["names"]["S"] == "SMESTK"
    assert not wk.merge_week(doc, "2025-02-07", {"S": [50, 1]}, {})
    assert "SM" in wk.SERIES and "ST" in wk.SERIES


def test_ml_picker_must_also_beat_the_market_live():
    from datetime import date
    import picks as pk
    today = date(2027, 12, 1)
    m = lambda d, avg, bench: {"kind": "ml", "date": d, "avg": avg, "bench": bench}
    assert pk.ml_live_ok([m("2027-01-01", -5, 3)], today)                         # too early to judge
    losing = [m("2027-01-01", -5, 3), m("2027-02-01", 1, 4), m("2027-03-01", 9, 2)]
    assert not pk.ml_live_ok(losing, today)                                      # 1 of 3 beat: paused
    winning = [m("2027-01-01", 8, 3), m("2027-02-01", 6, 4), m("2027-03-01", 1, 2)]
    assert pk.ml_live_ok(winning, today)
    assert pk.ml_live_ok(losing + [{**x, "kind": "rules"} for x in losing], date(2027, 12, 1)) is False


def test_outlook_backfill_records_concall_facts(tmp_path, monkeypatch):
    import run
    import call_numbers as cn
    st = LocalStore(tmp_path)
    p = run.Pipeline(st, None, None, {"ABC": {"name": "Abc Ltd"}}, 1)
    p.today = date(2026, 12, 11)
    st.set("companies/ABC", {"quarters": [{"period": "Q2FY26", "endDate": "2025-09-30", "revenue": 100}],
                             "oh": [{"d": "2025-11-10", "ob": 2.0}]})
    st.set("companies/ABC/concalls/Q1FY26", {"v": 3, "id": "Q1FY26", "date": "2025-08-10", "tone": "neutral",
                                              "guidanceDiff": [{"direction": "reiterated"}]})
    st.set("companies/ABC/concalls/Q2FY26", {"v": 3, "id": "Q2FY26", "date": "2025-11-10", "tone": "positive",
                                              "guidanceDiff": [{"direction": "raised"}]})
    st.set("companies/ABC/guidance/Q2FY26-0", {"metric": "revenue_growth_yoy", "callId": "Q2FY26", "low": 25, "high": 30})
    monkeypatch.setattr(cn, "extract", lambda asks, api_key=None: {})
    p.process_outlook_backfill(minutes=1)
    oh = {e["d"]: e for e in st.get("companies/ABC")["oh"]}
    assert oh["2025-11-10"]["tn"] == 1 and oh["2025-11-10"]["gd"] == 1 and oh["2025-11-10"]["calls12"] == 2
    assert oh["2025-11-10"]["ob"] == 2.0                      # the live entry's numbers are kept
    assert oh["2025-08-10"]["tn"] == 0 and oh["2025-08-10"]["gd"] == 0
    assert oh["2025-11-10"].get("gr") == 27.5                  # guided 25-30%


def test_portfolio_index_history_price_chunks_and_growth_alerts(tmp_path):
    import base64, json, zlib
    import run
    import weekly as wk
    st = LocalStore(tmp_path)
    p = run.Pipeline(st, None, None, {"ABC": {"name": "Abc Ltd"}, "XYZ": {"name": "Xyz Ltd"}}, 1)
    p.today = date(2026, 12, 11)
    p.INDEX_YEARS = 0  # just this year's last few weeks

    class FakeNse:
        def download(self, url):
            d = url.rsplit("_", 1)[1][:8]
            if d.startswith("04"):  # a holiday Friday: no file
                import requests
                r = requests.Response(); r.status_code = 404
                raise requests.HTTPError(response=r)
            return ("Index Name,Index Date,Open Index Value,High Index Value,Low Index Value,Closing Index Value\n"
                    f"Nifty 50,{d},1,1,1,25719.45\nNifty Smallcap 250,{d},1,1,1,18130.7\nNifty Bank,{d},1,1,1,5\n").encode()
    p.nse = FakeNse()
    p.today = date(2026, 12, 11)
    st.set("meta/indices", {"weeks": ["2026-11-20"], "n50": [25000.0], "sc250": [18000.0], "mc250": [None], "n500": [None]})
    p.process_index_history(minutes=1)
    ix = st.get("meta/indices")
    assert ix["weeks"] == ["2026-11-20", "2026-11-27", "2026-12-03"]   # holiday Friday -> Thursday
    assert ix["n50"][-1] == 25719.45 and ix["sc250"][-1] == 18130.7 and ix["mc250"][-1] is None

    # Compact weekly prices: each stock in the chunk the app will look in.
    doc = {"weeks": [], "names": {}, "data": {}}
    wk.add_week(doc, "2026-11-27", {"K1": [100, 5], "K2": [50, 3]}, {"K1": "ABC", "K2": "XYZ"})
    wk.add_week(doc, "2026-12-04", {"K1": [110, 5]}, {"K1": "ABC"})
    st.set("pricesWeekly/2026q4", wk.pack(doc))
    p.state["pw"] = {"next": "2026-12-07"}
    p.process_price_chunks()
    k = run.Pipeline.px_chunk("ABC")
    c = st.get(f"meta/pxw{k}")
    data = json.loads(zlib.decompress(base64.b64decode(c["blob"])))
    assert c["weeks"] == ["2026-11-27", "2026-12-04"] and data["ABC"] == [100, 110]
    assert run.Pipeline.px_chunk("ABC") == sum(map(ord, "ABC")) % 8

    # Alerts: growth falls below 25%, guidance cut (baseline first).
    sent = []
    class N:
        def send(self, sym, title, body, data): sent.append((sym, title))
    p.notify = N()
    p._growth_alerts([{"s": "ABC", "rgt": 30, "gd": 0}, {"s": "XYZ", "rgt": 40, "gd": 0}])
    assert sent == []
    p._growth_alerts([{"s": "ABC", "rgt": 18, "gd": 0}, {"s": "XYZ", "rgt": 40, "gd": -1}])
    assert ("ABC", "Abc Ltd: sales growth slowed to 18%") in sent and ("XYZ", "Xyz Ltd: management cut guidance") in sent
