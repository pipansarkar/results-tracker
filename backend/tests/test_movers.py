from datetime import date

import movers as mv


def _day():
    day = {f"S{i}": [100 + i, 500, 100] for i in range(30)}  # all up i%
    day["BIG"] = [80, 5000, 100]  # -20%
    day["THIN"] = [150, 10, 100]  # +50% on ₹10 lakh: too thin
    return day


def test_top_gainers_losers_skip_thin_trades_and_split_by_size():
    uni = {s: {} for s in _day()}
    ch = mv.changes(_day(), uni, {"BIG": 50000, "S29": 20000})
    up, down = mv.top(ch, n=3)
    assert up == ["S29", "S28", "S27"]
    assert down == ["BIG"]
    assert "THIN" not in up
    big_up, big_down = mv.top(ch, n=3, big=True)
    assert big_up == ["S29"] and big_down == ["BIG"]


def test_facts_and_rule_reason_use_recent_results_first():
    company = {"quarters": [
        {"period": "Q3FY27", "endDate": "2026-12-31", "filedAt": "2027-01-20T17:00:00", "revenue": 130, "netProfit": 20},
        {"period": "Q3FY26", "endDate": "2025-12-31", "filedAt": "2026-01-20T17:00:00", "revenue": 100, "netProfit": 10},
    ], "corpActions": [{"exDate": "2027-01-21", "subject": "Dividend - Rs 2 Per Share"}]}
    c = {"ch": 12.0, "p": 250.0, "tvl": 900, "mc": 3000}
    lines, src = mv.facts("ABC", c, company, trade_date="2027-01-21", since="2027-01-20",
                          news=[{"date": "2027-01-15T10:00:00", "title": "Old news"}],
                          deals=[{"d": "2027-01-21", "k": "bulk", "w": "SOME FUND", "b": 1, "v": 12.5}],
                          headlines=[], sector="Chemicals", sector_move=(1.2, 20), mkt={"n50": 0.4}, vx=4.2)
    text = "\n".join(lines)
    assert "sales +30% YoY" in text and "net profit +100% YoY" in text
    assert "Old news" not in text  # before the previous trading day
    assert "Bulk deal 2027-01-21: Some Fund bought ₹12.5 Cr" in text
    assert "4.2x" in text and "Ex-date today" in text
    w = mv.rule_reason(lines, 12.0)
    assert w["tag"] == "results" and "Q3FY27" in w["reason"]


def test_rule_reason_sector_or_unclear():
    lines = ["Price -4.0% today", "Sector Metals: median stock -3.1% today (12 stocks)"]
    assert mv.rule_reason(lines, -4.0)["tag"] == "sector"
    assert mv.rule_reason(["Price -4.0% today"], -4.0)["tag"] == "unclear"


def test_headlines_name_the_company_and_skip_roundups():
    xml = """<rss><channel>
    <item><title>Acmetron Gears wins Rs 400 crore railway order - ET</title><source>ET</source>
      <pubDate>Wed, 20 Jan 2027 09:00:00 GMT</pubDate><link>https://x/1</link></item>
    <item><title>Top 10 stocks to watch today - Mint</title><source>Mint</source>
      <pubDate>Wed, 20 Jan 2027 09:00:00 GMT</pubDate><link>https://x/2</link></item>
    <item><title>Acmetron Gears old story - BS</title><source>BS</source>
      <pubDate>Wed, 06 Jan 2027 09:00:00 GMT</pubDate><link>https://x/3</link></item>
    </channel></rss>"""
    got = mv.parse_headlines(xml, date(2027, 1, 21), "Acmetron Gears Ltd")
    assert [h["t"] for h in got] == ["Acmetron Gears wins Rs 400 crore railway order"]


def test_keep_five_days_latest_first():
    doc = {}
    for d in range(1, 8):
        doc = mv.add_day(doc, {"date": f"2027-01-0{d}"})
    assert [d["date"] for d in doc["days"]] == ["2027-01-07", "2027-01-06", "2027-01-05", "2027-01-04", "2027-01-03"]


def test_unadjusted_bonus_is_not_a_move():
    ch = mv.changes({"BON": [33.4, 900, 100.0], "REAL": [60, 900, 100.0]}, {"BON": {}, "REAL": {}}, {})
    assert "BON" not in ch  # 2:1 bonus: price a third of the old close
    assert ch["REAL"]["ch"] == -40.0


def test_rest_of_movers_unusual_and_alerts():
    ch = {"A": {"ch": 7.0, "p": 10, "tvl": 300, "mc": 900}, "B": {"ch": -3.5, "p": 10, "tvl": 50, "mc": 900},
          "C": {"ch": 1.0, "p": 10, "tvl": 500, "mc": 900}, "D": {"ch": 2.0, "p": 10, "tvl": 10, "mc": 900}}
    assert mv.to_explain(ch, ["A"], ["C"]) == ["C", "B"]  # unusual first, then 3%+ moves; D too thin
    u = mv.unusual(ch, {"C": 6.2, "A": 2.0}, {"A"}, {"A": {"rgt": 31}}, {})
    assert [x["s"] for x in u] == ["C", "A"]
    assert u[1]["hi"] == 1 and u[1]["rgt"] == 31
    assert mv.push_text("Alpha", ch["A"], None, "Order win")[0] == "Alpha up 7.0% today"
    assert mv.push_text("Charlie", ch["C"], 6.2, "x")[0].startswith("Charlie: heavy trading (6x usual)")
    assert mv.push_text("Bravo", ch["B"], None, "x") is None  # under 5%
    assert mv.high_52w([100.0] * 220 + [101.0]) and not mv.high_52w([100.0] * 50 + [101.0])
    doc = {}
    for d in range(1, 4):
        doc = mv.add_day(doc, {"date": f"2027-01-0{d}", "chg": {"A": 1}, "all": {}})
    assert [("chg" in d) for d in doc["days"]] == [True, True, False]
