import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:results_tracker/app.dart';
import 'package:results_tracker/features/holdings/holdings_screen.dart';
import 'package:results_tracker/data/media_news.dart';
import 'package:results_tracker/data/providers.dart';
import 'package:results_tracker/data/seed_repository.dart';
import 'package:results_tracker/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Open a tool from the More tab.
Future<void> openMore(WidgetTester tester, String item) async {
  await tester.tap(find.text('More').last);
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text(item).first);
  await tester.pumpAndSettle();
  await tester.tap(find.text(item).first);
  await tester.pumpAndSettle();
}

Future<void> pumpApp(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        repositoryProvider.overrideWithValue(SeedRepository()),
        mediaNewsServiceProvider.overrideWithValue(_FakeMedia()),
      ],
      child: const ResultsTrackerApp(),
    ),
  );
  await tester.pumpAndSettle();
}

class _FakeMedia extends MediaNews {
  @override
  Future<List<NewsItem>> forCompany(String name, String symbol) async => [
    NewsItem(
      date: DateTime.now().subtract(const Duration(hours: 3)),
      title: '$name shares rise after quarterly results',
      url: 'https://example.com/a',
      source: 'Example Times',
    ),
  ];
}

const _rss = """<?xml version="1.0"?><rss><channel>
<item><title>TCS Q2 profit up 9% - Business Daily</title>
<link>https://news.example/1</link><pubDate>Sat, 21 Nov 2026 10:30:00 GMT</pubDate>
<source url="https://bd.example">Business Daily</source></item>
<item><title>TCS wins large deal - Market Wire</title>
<link>https://news.example/2</link><pubDate>Sun, 22 Nov 2026 04:00:00 GMT</pubDate>
<source url="https://mw.example">Market Wire</source></item>
</channel></rss>""";

void main() {
  test('Google News RSS parsing', () {
    final items = MediaNews.parseRss(_rss);
    expect(items.length, 2);
    expect(items.first.title, 'TCS wins large deal'); // newest first
    expect(items.first.source, 'Market Wire');
    expect(items.last.title, 'TCS Q2 profit up 9%');
  });

  group('models', () {
    test('pctChange', () {
      expect(pctChange(110, 100), closeTo(10, 1e-9));
      expect(pctChange(-50, -100), closeTo(50, 1e-9));
      expect(pctChange(1, 0), isNull);
      expect(pctChange(null, 5), isNull);
    });

    test('topicForSymbol sanitises symbols', () {
      expect(topicForSymbol('M&M'), 'stock_M_M');
      expect(topicForSymbol('BAJAJ-AUTO'), 'stock_BAJAJ-AUTO');
    });

    test('Indian fiscal quarter labels', () {
      expect(SeedRepository.quarterLabel(DateTime(2026, 9, 30)), 'Q2FY27');
      expect(SeedRepository.quarterLabel(DateTime(2026, 12, 31)), 'Q3FY27');
      expect(SeedRepository.quarterLabel(DateTime(2027, 3, 31)), 'Q4FY27');
      expect(SeedRepository.quarterLabel(DateTime(2026, 6, 30)), 'Q1FY27');
    });
  });

  testWidgets('Today screen lists announced results', (tester) async {
    await pumpApp(tester);
    expect(find.text("Today's Results"), findsOneWidget);
    expect(find.textContaining('Sample data'), findsOneWidget);
    expect(find.text('HDFC Bank'), findsOneWidget);
    expect(find.text('Screener'), findsWidgets); // quick actions
    await tester.scrollUntilVisible(
      find.text('Profit up'),
      200,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    await tester.tap(find.text('Profit up'));
    await tester.pumpAndSettle();
    expect(find.byType(Card), findsWidgets);
  });

  testWidgets('Top movers: why stocks rose or fell', (tester) async {
    await pumpApp(tester);
    final down = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .first;
    await tester.scrollUntilVisible(
      find.textContaining('Top movers'),
      200,
      scrollable: down,
    );
    expect(find.textContaining('₹9,000 crore'), findsOneWidget);
    await tester.tap(find.text('Losers').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('IT stocks fell'), findsOneWidget);
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    expect(find.text('Nifty 50'), findsOneWidget);
    expect(find.text('Order / deal win'), findsOneWidget);
    expect(find.text('Sources (1)'), findsOneWidget);
    await tester.tap(find.text('Losers'));
    await tester.pumpAndSettle();
    expect(find.text('Sector move'), findsOneWidget);
    await tester.tap(find.text('Large & mid'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No stock fell much'), findsOneWidget);
  });

  test('a tapped alert opens the screen it is about', () {
    expect(routeForPush({'type': 'move', 'symbol': 'TCS'}), '/move/TCS');
    expect(
      routeForPush({'type': 'concall', 'symbol': 'TCS', 'period': 'Q3FY27'}),
      '/company/TCS/concall/Q3FY27',
    );
    expect(
      routeForPush({'type': 'deal', 'symbol': 'TCS'}),
      '/company/TCS?tab=4',
    );
    expect(
      routeForPush({'type': 'flag', 'symbol': 'TCS'}),
      '/company/TCS?tab=5',
    );
    expect(routeForPush({'type': 'results', 'symbol': 'TCS'}), '/company/TCS');
    expect(routeForPush({'type': 'weekly'}), '/weekly');
  });

  testWidgets('Unusual activity and why one stock moved', (tester) async {
    await pumpApp(tester);
    final down = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('See all'),
      200,
      scrollable: down,
    );
    await tester.tap(find.text('See all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unusual'));
    await tester.pumpAndSettle();
    expect(find.text('6x usual trading'), findsOneWidget);
    expect(find.text('52-week high'), findsOneWidget);
    await tester.tap(find.text('Sales growing 20%+ only'));
    await tester.pumpAndSettle();
    expect(
      find.text('52-week high'),
      findsNothing,
    ); // Reliance: 8% sales growth
    await tester.tap(find.text('KPIT Technologies'));
    await tester.pumpAndSettle();
    expect(find.text('Why'), findsOneWidget);
    expect(find.textContaining('traded at 2.1x'), findsOneWidget);
    expect(find.text('Open company page'), findsOneWidget);
  });

  testWidgets('Company page, watchlist and concall summary', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('HDFC Bank'));
    await tester.pumpAndSettle();
    expect(find.text('Revenue'), findsWidgets);
    expect(find.text('Quarterly history'), findsNothing); // below the fold
    // Results tab extras at the top: key ratios and price reaction.
    expect(find.text('Key ratios'), findsOneWidget);
    expect(find.text('Share price reaction to these results'), findsOneWidget);
    expect(find.textContaining('at a glance'), findsOneWidget);
    // Secondary sections are folded under "More details".
    await tester.scrollUntilVisible(
      find.text('More details'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    await tester.tap(find.text('More details'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Quarterly history'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('Quarterly history'), findsOneWidget);

    // Add to watchlist from the app bar.
    await tester.tap(find.byTooltip('Add to watchlist').first);
    await tester.pump();
    expect(find.byTooltip('In My watchlist'), findsWidgets);

    Future<void> tapTab(String name) async {
      final tab = find.widgetWithText(Tab, name).first;
      await tester.ensureVisible(tab);
      await tester.pumpAndSettle();
      await tester.tap(tab);
      await tester.pumpAndSettle();
    }

    // Growth tab: score, status, management outlook, parts and signals.
    await tapTab('Growth');
    expect(find.text('Growth Score'), findsOneWidget);
    final growthList = find
        .byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        )
        .last;
    for (final f in [
      find.text('Status'),
      find.text('Management confidence'),
      find.text('ML outlook (12 months)'),
    ]) {
      await tester.scrollUntilVisible(f, 200, scrollable: growthList);
      expect(f, findsOneWidget);
    }
    await tester.scrollUntilVisible(
      find.text('More details'),
      200,
      scrollable: growthList,
    );
    await tester.tap(find.text('More details'));
    await tester.pumpAndSettle();
    for (final f in [
      find.text('Good entry zone'),
      find.text('Bull case vs bear case'),
      find.text('Score history (weekly)'),
      find.text('Peers'),
      find.text('Safety, compounding & smart money'),
      find.text('sales growth'),
      find.text('What drives the score'),
      find.textContaining('Business momentum'),
      find.textContaining('Price strength · info only'),
    ]) {
      await tester.scrollUntilVisible(f, 200, scrollable: growthList);
      expect(f, findsOneWidget);
    }

    // Financials tab: balance sheet + cash flow.
    await tapTab('Financials');
    expect(find.text('Balance sheet'), findsOneWidget);
    expect(find.text('Cash flow'), findsOneWidget);

    // Ownership tab: shareholding, pledge, deals & red flags.
    await tapTab('Ownership');
    expect(find.text('Who owns the company'), findsOneWidget);
    expect(find.text('Promoters'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Deals, stake changes & red flags'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.textContaining('Block deal'), findsWidgets);

    // Concalls tab, Guidance view: credibility + latest guidance changes (diff).
    await tapTab('Concalls');
    await tester.tap(find.text('Guidance'));
    await tester.pumpAndSettle();
    expect(find.text('Management credibility'), findsOneWidget);
    expect(find.text('Cut'), findsWidgets);

    // News tab: media headline + NSE filings.
    await tapTab('News');
    expect(
      find.textContaining('shares rise after quarterly results'),
      findsOneWidget,
    );
    expect(find.text('NSE filing'), findsWidgets);
    await tester.tap(find.text('NSE filings'));
    await tester.pumpAndSettle();
    expect(find.textContaining('shares rise'), findsNothing);

    // Concalls: earnings call + analyst meet, each labelled.
    await tapTab('Concalls');
    await tester.tap(find.text('Calls'));
    await tester.pumpAndSettle();
    expect(find.text('Earnings call'), findsWidgets);
    expect(find.text('Analyst meet'), findsOneWidget);
    await tester.tap(find.text('Earnings call').first);
    await tester.pumpAndSettle();
    // What changed (AI + guidance diff).
    expect(find.textContaining('Growth guidance trimmed'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Quietly dropped'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('Quietly dropped'), findsOneWidget);
    // Detailed sections.
    await tapTab('Overview');
    expect(find.textContaining('delivered a steady'), findsOneWidget);
    expect(find.text('Key takeaways'), findsOneWidget);
    await tapTab('Business');
    expect(find.text('Segments'), findsOneWidget);
    expect(find.text('Capex & expansion'), findsOneWidget);
    await tapTab('Risks');
    expect(find.text('Risks & headwinds'), findsOneWidget);
  });

  testWidgets('Season scoreboard and big deals', (tester) async {
    await pumpApp(tester);
    await openMore(tester, 'Results season');
    expect(find.textContaining('companies have reported'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Biggest profit growth'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('Biggest profit growth'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await openMore(tester, 'Big deals');
    expect(find.textContaining('Block deal'), findsWidgets);
  });

  testWidgets('Calendar shows upcoming and past events', (tester) async {
    await pumpApp(tester);
    await openMore(tester, 'Calendar');
    expect(find.text('Results Calendar'), findsOneWidget);
    expect(find.text('Upcoming'), findsOneWidget);
    expect(find.textContaining('Concall'), findsWidgets);

    // Past tab: already-reported results and summarised concalls.
    await tester.tap(find.text('Past'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Reported'), findsWidgets);
    expect(find.textContaining('summary ready'), findsWidgets);

    // Investor meets filter.
    await tester.ensureVisible(find.text('Investor meets'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Investor meets'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Investor conference'), findsWidgets);
    expect(find.textContaining('Reported'), findsNothing);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Portfolio').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(Tab, 'Watchlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'Watchlist'));
    await tester.pumpAndSettle();
    expect(find.text('Find a stock'), findsOneWidget);
  });

  testWidgets('Sector Tracker: table, winner, my tracker and notes', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('Tracker').last);
    await tester.pumpAndSettle();
    expect(find.text('Sector Tracker'), findsOneWidget);
    expect(find.text('Hospitals'), findsOneWidget);
    expect(
      find.textContaining('Q2 FY27 winner: Yatharth Hospital'),
      findsOneWidget,
    );
    await tester.tap(find.text('Hospitals'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Q2 FY27 winner: '), findsOneWidget);
    expect(find.textContaining("App's pick (Q2 FY27): "), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Some SME Hospital (SME)'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    await tester.tap(find.text('Some SME Hospital (SME)'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '50-60%');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Sales growth guidance: 50-60%'),
      findsOneWidget,
    );
    await tester.scrollUntilVisible(
      find.text('+ Add').first,
      -300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('Overachieved'), findsOneWidget);
    expect(find.text('Bed capacity expansion'), findsOneWidget);
    expect(find.text('24% a year'), findsOneWidget);
    // Your own note on a stock.
    await tester.ensureVisible(find.text('+ Add').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('+ Add').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Watch new beds in Q3');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Watch new beds in Q3'), findsOneWidget);
    // Your own tracker.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('My tracker'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Defence');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Defence'), findsOneWidget);
    expect(
      find.text('Add stocks with + to start tracking them.'),
      findsOneWidget,
    );
  });

  testWidgets('Multibagger Picks: list and live track record', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('Screener').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Multibagger Picks'));
    await tester.pumpAndSettle();
    expect(find.text('Multibagger Picks'), findsOneWidget);
    // Two separate pickers.
    expect(find.text('Rules picker'), findsOneWidget);
    expect(find.text('ML picker'), findsOneWidget);
    expect(find.textContaining('Picks of'), findsOneWidget);
    expect(find.byType(ListTile), findsWidgets);
    // Track record and the rest stay folded away.
    expect(find.text('Track record (live)'), findsNothing);
    final more = find.text('Track record & how it works');
    await tester.scrollUntilVisible(
      more,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('Track record (live)'), findsOneWidget);
    expect(find.text('+14.2%'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Lessons from 2026-09'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('What went wrong'), findsOneWidget);
    // The ML picker: its own list and track record.
    await tester.tap(find.text('ML picker'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Chosen only by the ML model'), findsOneWidget);
    await tester.tap(find.text('Track record & how it works').last);
    await tester.pumpAndSettle();
    expect(find.text('+6.1%'), findsOneWidget);
    expect(find.text('+14.2%'), findsNothing);
  });

  testWidgets('Market mood, well-known investors, holdings import', (
    tester,
  ) async {
    await pumpApp(tester);
    await openMore(tester, 'Daily briefing');
    await tester.scrollUntilVisible(
      find.text('Market mood'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Greed'), findsWidgets);
    // CSV import parsing (Zerodha-style export).
    final companies = [
      const CompanyLite(
        symbol: 'TCS',
        name: 'Tata Consultancy Services',
        sector: 'IT',
      ),
      const CompanyLite(symbol: 'INFY', name: 'Infosys', sector: 'IT'),
    ];
    final (lots, skipped) = parseBrokerCsv(
      'Instrument,Qty.,Avg. cost,LTP\nTCS,10,3500.5,4100\nINFY-EQ,5,1500,1600\nUNKNOWNCO,3,10,11',
      companies,
    );
    expect(lots.map((l) => l.$1), ['TCS', 'INFY']);
    expect(lots.first.$2.price, 3500.5);
    expect(skipped, ['UNKNOWNCO']);
    // XIRR: 10% a year for two years.
    final r = xirr([(DateTime(2024, 1, 1), -100), (DateTime(2026, 1, 1), 121)]);
    expect(r!.round(), 10);
    // Tax: a long-term lot above the exemption and a short-term lot.
    final t = taxView(
      [
        Holding('TCS', [
          Lot(100, 2000, DateTime(2024, 1, 1)),
          Lot(10, 3900, DateTime(2026, 10, 1)),
        ]),
      ],
      {'TCS': 4000},
      DateTime(2026, 12, 1),
    );
    expect(t.ltcg, 200000);
    expect(t.stcg, 1000);
    expect(t.estTax, closeTo(1000 * 0.2 + 75000 * 0.125, 0.01));
    // Results vs guidance; picker checklist; promise vs delivery fields.
    final fi = FeedItem.fromMap({
      'symbol': 'X',
      'period': 'Q2FY27',
      'vsGuidance': {'guided': 20, 'gap': -6.0, 'label': 'behind'},
      'story': ['Record revenue'],
    });
    expect(fi.vsGuidance, 'Behind 20% guidance');
    expect(fi.story.first, 'Behind 20% guidance');
    final sm = StockMetrics.fromMap({
      's': 'X',
      'pcf': 'quality,record',
      'gup': 3,
      'gdel': -4.5,
      'fpe': 22.0,
    });
    expect(sm.failedChecks, ['quality', 'record']);
    expect(sm.guidanceRaises, 3);
    expect(sm.forwardPe, 22.0);
    expect(StockMetrics.fromMap({'s': 'Y'}).failedChecks, isEmpty);
    // News view: management statements from headlines.
    final nv = NewsView.fromMap({
      'date': '2026-12-04',
      'tone': 1,
      'said': ['Raises FY27 growth outlook to 20-25%'],
      'gg': 22.5,
      'items': [
        {
          't': 'Lumax Auto raises FY27 outlook',
          'src': 'Autocar',
          'url': 'https://x',
          'd': '2026-11-05',
        },
      ],
    })!;
    expect(nv.tone, 1);
    expect(nv.items.single.source, 'Autocar');
    expect(nv.guidedGrowth, 22.5);
    expect(NewsView.fromMap(null), isNull);
    // Guidance multiples are shown as x, not %, and aren't marked met/missed.
    final g = GuidanceItem.fromMap({
      'statement': 'Revenue growth 1.2x-1.5x of the industry',
      'metric': 'revenue_growth_yoy',
      'target': '1.2–1.5%',
      'low': 1.2,
      'high': 1.5,
      'status': 'met',
    });
    expect(g.target, '1.2–1.5x');
    expect(g.status, GuidanceStatus.pending);
    final pctG = GuidanceItem.fromMap({
      'statement': 'EBITDA margin 29-30%',
      'target': '29–30%',
      'low': 29,
      'high': 30,
    });
    expect(pctG.target, '29–30%');
    // Thesis rules and trailing stop.
    const m = StockMetrics(
      symbol: 'X',
      price: 80,
      revGrowthTtm: 12,
      profitGrowthTtm: 30,
      from52wHigh: -20,
      volatility: 30,
      redFlagCount: 0,
    );
    final h = Holding(
      'X',
      const [Lot(10, 50)],
      rules: const [ThesisRule('sales', 20), ThesisRule('flags')],
    );
    expect(h.brokenRules(m).single, contains('sales growth 12%'));
    expect(
      trailingStop(m)!.round(),
      78,
    ); // high 100, minus 21.7% (2.5 months of 30% yearly swing)
    final v = holdingVerdict(
      m,
      weightPct: 5,
      sectorPct: 10,
      brokenThesis: h.brokenRules(m),
    );
    expect(v.action, HoldingAction.review);
    expect(v.reasons.first, startsWith('Your thesis broke'));
  });

  testWidgets('My holdings: add a stock, see its signal and sector mix', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('Portfolio').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'Holdings'));
    await tester.pumpAndSettle();
    expect(find.text('My holdings'), findsOneWidget);
    await tester.tap(find.byTooltip('Import from your broker'));
    await tester.pumpAndSettle();
    expect(find.text('Choose CSV file'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add a holding').last);
    await tester.pumpAndSettle();
    // Full-screen "Add a stock" page: search, pick, quantity, price.
    expect(find.text('Add a stock'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'HDFC');
    await tester.pumpAndSettle();
    await tester.tap(find.text('HDFC Bank').last);
    await tester.pumpAndSettle();
    expect(find.text('Growth Score'), findsOneWidget); // stock snapshot
    await tester.enterText(find.widgetWithText(TextField, 'Quantity'), '10');
    await tester.enterText(find.widgetWithText(TextField, 'Price (₹)'), '1500');
    await tester.pumpAndSettle();
    expect(find.text('Summary'), findsOneWidget);
    // By amount: ₹15,000 at ₹1,500 = 10 shares.
    await tester.tap(find.text('By amount ₹'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Amount (₹)'),
      '15000',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Add 10 shares'), findsOneWidget);
    await tester.tap(find.textContaining('Add 10 shares'));
    await tester.pumpAndSettle();
    expect(find.text('Portfolio'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('Portfolio analysis'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('Portfolio analysis'));
    await tester.pumpAndSettle();
    expect(find.text('Portfolio quality'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Sector mix'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Sector mix'), findsOneWidget);
    await tester.scrollUntilVisible(
      find
          .textContaining(RegExp(r'^(Add more|Hold|Review|Consider exiting)$'))
          .first,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(
      find.textContaining(RegExp(r'^(Add more|Hold|Review|Consider exiting)$')),
      findsWidgets,
    );

    // The new portfolio tabs.
    Future<void> tab(String name) async {
      final t = find.widgetWithText(Tab, name);
      await tester.ensureVisible(t);
      await tester.pumpAndSettle();
      await tester.tap(t);
      await tester.pumpAndSettle();
    }

    await tab('Tracking');
    expect(
      find.textContaining(RegExp(r'on track|need a look')),
      findsOneWidget,
    );
    await tab('Performance');
    expect(find.text('Your money vs the market'), findsOneWidget);
    expect(find.text('Nifty 50'), findsWidgets);
    await tab('P&L');
    expect(find.text('Profit & loss'), findsOneWidget);
    expect(find.textContaining('Tax this year'), findsOneWidget);
    await tab('Risk');
    expect(find.text('Concentration'), findsOneWidget);
    expect(find.text('Overlap with the pickers'), findsOneWidget);
  });

  testWidgets('Explain this stock, earnings preview, daily briefing', (
    tester,
  ) async {
    await pumpApp(tester);
    await tester.tap(find.text('HDFC Bank'));
    await tester.pumpAndSettle();
    final tab = find.widgetWithText(Tab, 'Growth').first;
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('More details'),
      200,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .last,
    );
    await tester.tap(find.text('More details'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Explain this stock'));
    await tester.pumpAndSettle();
    expect(find.text('Why this score?'), findsOneWidget);
    await tester.tap(find.text('Is it expensive?'));
    await tester.pumpAndSettle();
    expect(find.textContaining('P/E'), findsWidgets);
    await tester.tap(find.text('What is management saying?'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Management confidence 78'), findsOneWidget);
    // Add to watchlist so the briefing has something to follow.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add to watchlist').first);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    // Today's "at a glance" strip: Briefing tile opens the briefing.
    expect(find.text('Briefing'), findsOneWidget);
    await tester.tap(find.text('Briefing'));
    await tester.pumpAndSettle();
    expect(find.text('Your briefing'), findsWidgets);
  });

  testWidgets('Search bar finds a stock by name', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byType(SearchBar));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'infos');
    await tester.pumpAndSettle();
    expect(find.text('Infosys'), findsOneWidget);
    expect(find.text('Wipro'), findsNothing);
  });

  testWidgets('Screener presets, filters and compare', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('Screener').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('20 stocks'), findsOneWidget);

    // A preset narrows the list and changes the sort.
    await tester.tap(find.text('Value'));
    await tester.pumpAndSettle();
    final large = find.textContaining(RegExp(r'^\d+ stocks$'));
    expect(large, findsOneWidget);
    expect((tester.widget<Text>(large)).data, isNot('20 stocks'));
    expect(find.textContaining('ROE ≥'), findsOneWidget); // active chip
    expect(find.textContaining('Sorted by P/E ↑'), findsOneWidget);

    await tester.tap(find.text('Value')); // clear preset
    await tester.pumpAndSettle();

    // Quarter and financial-year choices come from the data (one chip, a menu).
    expect(find.text('Latest quarter ▾'), findsOneWidget);
    await tester.tap(find.text('Latest quarter ▾'));
    await tester.pumpAndSettle();
    final qItem = find.textContaining(RegExp(r'^Q\d FY\d\d$'));
    expect(qItem, findsWidgets);
    final qLabel = tester.widget<Text>(qItem.first).data!;
    await tester.tap(qItem.first);
    await tester.pumpAndSettle();
    expect(find.textContaining('$qLabel results'), findsOneWidget);
    await tester.tap(find.text('$qLabel ▾'));
    await tester.pumpAndSettle();
    final fyItem = find.textContaining(RegExp(r'^FY\d\d$'));
    expect(fyItem, findsWidgets);
    final fyLabel = tester.widget<Text>(fyItem.first).data!;
    await tester.tap(fyItem.first);
    await tester.pumpAndSettle();
    expect(find.textContaining('$fyLabel results'), findsOneWidget);
    await tester.tap(find.text('$fyLabel ▾'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Latest quarter').last); // back to latest
    await tester.pumpAndSettle();
    expect(find.textContaining('20 stocks'), findsOneWidget);

    // Pick two stocks -> Compare.
    await tester.pumpAndSettle();
    final boxes = find.byType(Checkbox);
    await tester.tap(boxes.at(0));
    await tester.tap(boxes.at(1));
    await tester.pumpAndSettle();
    expect(find.text('Compare 2'), findsOneWidget);
    await tester.tap(find.text('Compare 2'));
    await tester.pumpAndSettle();
    expect(find.text('Key numbers'), findsOneWidget);
    expect(find.text('VALUATION'), findsOneWidget);
    expect(find.text('ROE'), findsWidgets);
  });

  testWidgets('Company page shows key ratios', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('HDFC Bank'));
    await tester.pumpAndSettle();
    expect(find.text('Key ratios'), findsOneWidget);
    expect(find.text('P/E'), findsOneWidget);
    expect(find.text('ROE'), findsOneWidget);
    // Numbers first; "About the company" sits below the quarter snapshot.
    await tester.scrollUntilVisible(
      find.text('Future potential'),
      300,
      scrollable: find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first,
    );
    expect(find.text('About the company'), findsOneWidget);
    await tester.tap(find.text('Future potential'));
    await tester.pumpAndSettle();
    expect(find.text('Key risk'), findsOneWidget);
  });

  testWidgets('Events tab, IPOs, order wins and multiple watchlists', (
    tester,
  ) async {
    await pumpApp(tester);
    // Company: Events tab with order book, orders, ratings, dividends.
    await tester.tap(find.text('HDFC Bank'));
    await tester.pumpAndSettle();
    final events = find.widgetWithText(Tab, 'News');
    await tester.ensureVisible(events);
    await tester.tap(events);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Filings'));
    await tester.pumpAndSettle();
    expect(find.text('Order book'), findsWidgets);
    expect(find.text('Order wins'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // IPOs.
    await openMore(tester, 'IPOs');
    expect(find.textContaining('Bright Energy'), findsOneWidget);
    await tester.tap(find.textContaining('Bright Energy'));
    await tester.pumpAndSettle();
    expect(find.text('Subscription by category'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Order wins feed.
    await openMore(tester, 'Order wins');
    expect(find.textContaining('of annual revenue'), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Multiple watchlists: create a second list.
    await tester.tap(find.text('Portfolio').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.widgetWithText(Tab, 'Watchlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Tab, 'Watchlist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New list'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Defence');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Defence (0)'), findsOneWidget);
    expect(find.textContaining('My watchlist'), findsWidgets);
  });
}
