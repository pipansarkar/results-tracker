import 'dart:math';

import '../models/models.dart';
import '../models/portfolio.dart';
import 'repository.dart';

/// Offline SAMPLE data so the app runs before Firebase is configured.
/// Numbers are generated, NOT real company figures. The UI shows a
/// "Sample data" banner whenever this repository is active.
class SeedRepository implements Repository {
  SeedRepository({DateTime? now}) : _now = now ?? DateTime.now() {
    _build();
  }

  final DateTime _now;
  final Map<String, Company> _companies = {};
  final List<FeedItem> _feed = [];
  final List<CalendarEvent> _events = [];
  final Map<String, List<Concall>> _concalls = {};
  final Map<String, List<GuidanceItem>> _guidance = {};

  // symbol, name, sector, base quarterly revenue (₹ Cr), yearly growth, EBITDA margin
  static const _universe = <(String, String, String, double, double, double)>[
    ('TCS', 'Tata Consultancy Services', 'IT Services', 52000, 0.07, 0.27),
    ('INFY', 'Infosys', 'IT Services', 34000, 0.06, 0.24),
    ('HCLTECH', 'HCL Technologies', 'IT Services', 24000, 0.08, 0.22),
    ('WIPRO', 'Wipro', 'IT Services', 22000, 0.02, 0.19),
    (
      'RELIANCE',
      'Reliance Industries',
      'Oil & Gas / Conglomerate',
      210000,
      0.08,
      0.17,
    ),
    ('HDFCBANK', 'HDFC Bank', 'Banking', 82000, 0.12, 0.30),
    ('ICICIBANK', 'ICICI Bank', 'Banking', 48000, 0.14, 0.32),
    ('SBIN', 'State Bank of India', 'Banking', 115000, 0.10, 0.22),
    ('BHARTIARTL', 'Bharti Airtel', 'Telecom', 41000, 0.15, 0.52),
    ('ITC', 'ITC', 'FMCG', 19000, 0.07, 0.36),
    ('LT', 'Larsen & Toubro', 'Capital Goods', 58000, 0.13, 0.11),
    ('MARUTI', 'Maruti Suzuki India', 'Automobiles', 36000, 0.09, 0.12),
    ('M&M', 'Mahindra & Mahindra', 'Automobiles', 30000, 0.16, 0.14),
    ('SUNPHARMA', 'Sun Pharmaceutical', 'Pharma', 13000, 0.10, 0.28),
    ('BEL', 'Bharat Electronics', 'Defence', 5200, 0.18, 0.25),
    ('SUZLON', 'Suzlon Energy', 'Renewable Energy', 2900, 0.45, 0.17),
    ('ASIANPAINT', 'Asian Paints', 'Paints', 8600, 0.01, 0.19),
    ('BAJFINANCE', 'Bajaj Finance', 'NBFC', 17000, 0.24, 0.62),
    ('TITAN', 'Titan Company', 'Consumer Durables', 14000, 0.20, 0.11),
    ('HAL', 'Hindustan Aeronautics', 'Defence', 6500, 0.12, 0.27),
  ];

  @override
  bool get isSample => true;

  static String quarterLabel(DateTime end) {
    final q = switch (end.month) {
      6 => 1,
      9 => 2,
      12 => 3,
      _ => 4,
    };
    final fy = end.month == 3 ? end.year : end.year + 1;
    return 'Q${q}FY${(fy % 100).toString().padLeft(2, '0')}';
  }

  /// Latest quarter end that is at least 30 days in the past.
  DateTime _latestQuarterEnd() {
    var d = DateTime(_now.year, _now.month - 1, 1);
    while (!const [3, 6, 9, 12].contains(d.month)) {
      d = DateTime(d.year, d.month - 1, 1);
    }
    return DateTime(d.year, d.month + 1, 0); // last day of that month
  }

  void _build() {
    final rnd = Random(42);
    final latestEnd = _latestQuarterEnd();
    final today = DateTime(_now.year, _now.month, _now.day);

    for (var i = 0; i < _universe.length; i++) {
      final (symbol, name, sector, base, growth, margin) = _universe[i];
      final quarters = <QuarterResult>[];
      for (var k = 0; k < 12; k++) {
        final end = DateTime(latestEnd.year, latestEnd.month - 3 * k + 1, 0);
        final noise = 1 + (rnd.nextDouble() - 0.5) * 0.06;
        final revenue = base * pow(1 + growth, -k / 4) * noise;
        final m = margin * (1 + (rnd.nextDouble() - 0.5) * 0.12);
        final ebitda = revenue * m;
        // Consistent sample P&L: costs split, then D&A, interest, tax.
        final costs = revenue - ebitda;
        final otherIncome = revenue * 0.015;
        final dep = revenue * 0.03;
        final fin = revenue * 0.01;
        final pbt = ebitda + otherIncome - dep - fin;
        final tax = pbt * 0.25;
        final net = pbt - tax;
        final pat = net * 0.98;
        final eps = double.parse((pat / (base / 40)).toStringAsFixed(2));
        quarters.add(
          QuarterResult(
            period: quarterLabel(end),
            endDate: end,
            revenue: _round(revenue),
            ebitda: _round(ebitda),
            pat: _round(pat),
            eps: eps,
            otherIncome: _round(otherIncome),
            totalIncome: _round(revenue + otherIncome),
            materialCost: _round(costs * 0.45),
            employeeCost: _round(costs * 0.35),
            otherExpenses: _round(costs * 0.20),
            totalExpenses: _round(costs + dep + fin),
            depreciation: _round(dep),
            financeCost: _round(fin),
            exceptional: 0,
            pbt: _round(pbt),
            tax: _round(tax),
            netProfit: _round(net),
            dilutedEps: eps,
            filedAt: end.add(Duration(days: 20 + rnd.nextInt(20), hours: 16)),
            reaction: double.parse(
              ((rnd.nextDouble() - 0.4) * 12).toStringAsFixed(2),
            ),
            bs: end.month == 9 || end.month == 3
                ? {
                    'fixedAssets': _round(revenue * 1.2),
                    'cwip': _round(revenue * 0.1),
                    'investments': _round(revenue * 0.5),
                    'inventories': _round(revenue * 0.3),
                    'receivables': _round(revenue * 0.4),
                    'cash': _round(revenue * 0.2),
                    'totalAssets': _round(revenue * 3.2),
                    'equity': _round(revenue * 1.6),
                    'borrowingsLong': _round(revenue * 0.4),
                    'borrowingsShort': _round(revenue * 0.2),
                    'payables': _round(revenue * 0.35),
                  }
                : const {},
            cf: end.month == 9 || end.month == 3
                ? {
                    'months': end.month == 9 ? 6 : 12,
                    'cfo': _round(ebitda * (end.month == 9 ? 1.6 : 3.4)),
                    'cfi': _round(-revenue * 0.3),
                    'cff': _round(-revenue * 0.15),
                    'capex': _round(revenue * 0.25),
                    'fcf': _round(
                      ebitda * (end.month == 9 ? 1.6 : 3.4) - revenue * 0.25,
                    ),
                    'dividends': _round(pat * 0.5),
                  }
                : const {},
            segments: [
              Segment('Domestic', _round(revenue * 0.62)),
              Segment('International', _round(revenue * 0.31)),
              Segment('Others', _round(revenue * 0.07)),
            ],
          ),
        );
      }

      final met = 2 + rnd.nextInt(4);
      final missed = rnd.nextInt(3);
      _companies[symbol] = Company(
        symbol: symbol,
        name: name,
        sector: sector,
        quarters: quarters,
        profile: CompanyProfile(
          about:
              '[Sample] $name is a leading Indian $sector company serving '
              'customers across India and abroad.',
          potential:
              '[Sample] Capacity expansion and new products are expected to '
              'drive growth over the next two years.',
          risk: '[Sample] A slowdown in demand could delay the expansion.',
          industry: sector,
        ),
        outlook: const ManagementOutlook(
          period: 'Q2FY27',
          confidence: 78,
          demand: 'strong',
          marginOutlook: 'expanding',
          guidedNextYear: 18,
          positives: [
            '[Sample] New plant on track for Q4',
            '[Sample] Export orders up',
          ],
          concerns: ['[Sample] Raw material prices volatile'],
        ),
        bull:
            '[Sample] Capacity doubling and export orders support 20%+ growth.',
        bear:
            '[Sample] A raw-material spike could squeeze margins; valuation is above peers.',
        watch: '[Sample] Utilisation of the new plant next quarter.',
        scoreHist: const [
          ('2026-10-01', 62, 58, 70, 1400),
          ('2026-11-01', 68, 64, 74, 1500),
          ('2026-12-01', 74, 70, 78, 1580),
        ],
        dividends: [
          Dividend(
            today.subtract(const Duration(days: 60)),
            6.5 + i % 4,
            'interim',
          ),
          Dividend(
            today.subtract(const Duration(days: 240)),
            8.0 + i % 3,
            'final',
          ),
          Dividend(today.subtract(const Duration(days: 420)), 7.5, 'final'),
        ],
        holding: [
          for (var k = 0; k < 6; k++)
            HoldingPoint(
              date: DateTime(latestEnd.year, latestEnd.month - 3 * k + 1, 0),
              promoter: 50 + i % 20 - (k == 0 && i % 4 == 0 ? 1.2 : 0),
              fii: 18 + (i % 7) - k * 0.4,
              dii: 14 + (i % 5) + k * 0.3,
              mf: 6 + (i % 4) + k * 0.2,
              insurance: 4 + (i % 3) * 0.5,
              retail: 12 - (i % 6) * 0.5,
              others: 4,
              pledge: i % 9 == 0 ? 3.5 + k * 0.5 : 0,
            ),
        ],
        credibility: Credibility(
          score: (met / (met + missed) * 100).round(),
          met: met,
          missed: missed,
          pending: 2,
        ),
      );

      _concalls[symbol] = [
        Concall(
          id: '${quarters[0].period}-1210',
          kind: 'analyst',
          callType: 'analyst_meet',
          period: quarters[0].period,
          date: quarters[0].endDate.add(const Duration(days: 70)),
          tone: 'positive',
          summary: const {
            'en': SummaryLang(
              overview:
                  '[Sample] Analyst meet focused on capacity expansion and the new product pipeline.',
              highlights: ['[Sample] Capacity to double by FY28.'],
            ),
          },
        ),
        for (var k = 0; k < 3; k++)
          _sampleConcall(
            name,
            sector,
            quarters[k],
            k == 0 ? growth : growth * 0.9,
          ),
      ];
      _guidance[symbol] = _sampleGuidance(
        quarters,
        growth,
        margin,
        met,
        missed,
      );

      // Spread events over past and upcoming weeks:
      //  i < 6        reported today, concall tomorrow
      //  i even       reported 3–40 days ago, concall (with summary) 2 days later
      //  otherwise    board meeting in the next two weeks, concall the day after
      final latest = quarters.first;
      final yearAgo = quarters[4];
      final revYoY = pctChange(latest.revenue, yearAgo.revenue);
      final reported =
          'Reported ${latest.period} · Revenue ${revYoY! >= 0 ? '+' : ''}${revYoY.toStringAsFixed(1)}% YoY';
      if (i < 6) {
        _feed.add(
          FeedItem(
            symbol: symbol,
            name: name,
            period: latest.period,
            revenue: latest.revenue,
            pat: latest.pat,
            revenueYoY: revYoY,
            patYoY: pctChange(latest.pat, yearAgo.pat),
            announcedAt: today.add(Duration(hours: 13 + i, minutes: 7 * i)),
          ),
        );
        _addEvent(
          today,
          symbol,
          name,
          EventType.results,
          time: '${13 + i}:00',
          note: reported,
          period: latest.period,
        );
        _addEvent(
          today.add(const Duration(days: 1)),
          symbol,
          name,
          EventType.concall,
          time: '${10 + i % 6}:30',
          note: 'Earnings call for ${latest.period}',
        );
      } else if (i.isEven) {
        final day = today.subtract(Duration(days: 3 + (i * 3) % 38));
        _addEvent(
          day,
          symbol,
          name,
          EventType.results,
          time: '15:30',
          note: reported,
          period: latest.period,
        );
        _addEvent(
          day.add(const Duration(days: 2)),
          symbol,
          name,
          EventType.concall,
          time: '16:00',
          note: '${latest.period} earnings call · summary ready',
          period: latest.period,
          hasSummary: true,
        );
      } else {
        final day = today.add(Duration(days: 1 + (i - 6) % 13));
        _addEvent(
          day,
          symbol,
          name,
          EventType.results,
          note: 'Board meeting: financial results',
        );
        _addEvent(
          day.add(const Duration(days: 1)),
          symbol,
          name,
          EventType.concall,
          time: '16:00',
          note: 'Earnings call for ${latest.period}',
        );
      }
      // Investor conferences, past and upcoming.
      if (i % 3 == 0) {
        _addEvent(
          today.add(Duration(days: i % 2 == 0 ? 6 + i % 9 : -(5 + i % 20))),
          symbol,
          name,
          EventType.investorMeet,
          time: '11:00',
          note: 'Investor conference',
        );
      }
    }
  }

  void _addEvent(
    DateTime day,
    String symbol,
    String name,
    EventType type, {
    String? time,
    String? note,
    String? period,
    bool hasSummary = false,
  }) => _events.add(
    CalendarEvent(
      date: day,
      symbol: symbol,
      name: name,
      type: type,
      time: time,
      note: note,
      period: period,
      hasSummary: hasSummary,
    ),
  );

  static double _round(double v) => double.parse(v.toStringAsFixed(1));

  Concall _sampleConcall(
    String name,
    String sector,
    QuarterResult q,
    double growth,
  ) {
    final g = (growth * 100).round();
    final tone = growth > 0.12
        ? 'positive'
        : (growth < 0.04 ? 'cautious' : 'neutral');
    return Concall(
      period: q.period,
      date: q.endDate.add(const Duration(days: 25)),
      transcriptUrl:
          'https://www.nseindia.com/companies-listing/corporate-filings-announcements',
      tone: tone,
      toneChange: tone == 'cautious'
          ? 'More cautious than last quarter'
          : 'Similar to last quarter',
      previousPeriod: 'previous quarter',
      changes: ConcallChanges(
        summary:
            '[Sample] Growth guidance trimmed; management more focused on margins than last call.',
        newTopics: const [
          '[Sample] Pricing pressure in export markets',
          '[Sample] New capacity in the west',
        ],
        droppedTopics: const [
          '[Sample] Large order pipeline (stressed last call, not mentioned now)',
        ],
        guidanceShifts: [
          '[Sample] FY revenue growth cut from ${g + 3}% to ~$g%',
          '[Sample] Margin band reiterated',
        ],
        toneShift: tone == 'cautious' ? 'More cautious' : 'Unchanged',
        bn: '[নমুনা] বৃদ্ধির পূর্বাভাস কমানো হয়েছে; মার্জিনে বেশি জোর।',
        hi: '[नमूना] ग्रोथ गाइडेंस घटाया गया; मार्जिन पर ज़्यादा ध्यान।',
      ),
      guidanceDiff: [
        GuidanceChange(
          label: 'Revenue growth',
          targetPeriod: 'FY27',
          direction: 'cut',
          before: '${g + 3}%',
          now: '$g%',
        ),
        const GuidanceChange(
          label: 'EBITDA margin',
          targetPeriod: 'FY27',
          direction: 'reiterated',
          before: '≥ 18%',
          now: '≥ 18%',
        ),
        const GuidanceChange(
          label: 'EBITDA margin',
          targetPeriod: 'FY28',
          direction: 'new',
          now: '≥ 19%',
        ),
      ],
      summary: {
        'en': SummaryLang(
          overview:
              '[Sample] $name delivered a steady ${q.period} with revenue of ₹${q.revenue!.toStringAsFixed(0)} Cr. '
              'Management pointed to resilient demand in core markets, better pricing and cost control, '
              'while flagging softness in exports and higher wage costs next quarter.',
          financials: [
            '[Sample] Revenue ₹${q.revenue!.toStringAsFixed(0)} Cr; EBITDA ₹${q.ebitda!.toStringAsFixed(0)} Cr.',
            '[Sample] EBITDA margin ${q.ebitdaMargin!.toStringAsFixed(1)}%; PAT ₹${q.pat!.toStringAsFixed(0)} Cr.',
          ],
          segments: const [
            SegmentNote(
              '[Sample] Domestic',
              'Volumes up high single digits; pricing held despite competition.',
            ),
            SegmentNote(
              '[Sample] International',
              'Europe soft; US steady; new client wins in the Middle East.',
            ),
          ],
          outlook: const [
            '[Sample] Demand expected to stay steady through the festive season.',
          ],
          margins: const [
            '[Sample] Input costs eased 3% QoQ; wage hikes due in Q3.',
          ],
          capex: const [
            '[Sample] ₹800 Cr capex planned for FY27; new plant commissioning in Q4.',
          ],
          balanceSheet: const [
            '[Sample] Net cash position; receivable days down to 62.',
          ],
          risks: const ['[Sample] Export slowdown and currency volatility.'],
          quotes: const [
            '[Sample] "We remain confident of double-digit growth over the medium term."',
          ],
          orderBook: OrderBook(
            valueCr: _round(q.revenue! * 9),
            bookToBill: 2.3,
            inflowsCr: _round(q.revenue! * 1.4),
            executionYears: 2.5,
            asOf: '30 Sep',
            commentary: const [
              '[Sample] 60% of the book is from government clients; execution over 24-30 months.',
            ],
          ),
          promises: const [
            Promise(
              item: '[Sample] New plant in Gujarat',
              target: 'Q4FY27',
              status: 'on_track',
            ),
            Promise(
              item: '[Sample] Net-debt free',
              target: 'FY27',
              status: 'completed',
            ),
            Promise(
              item: '[Sample] Export capacity expansion',
              target: 'Q2FY27',
              status: 'delayed',
              note: 'Now Q1FY28',
            ),
            Promise(
              item: '[Sample] Entry into US market',
              target: 'FY26',
              status: 'dropped',
            ),
          ],
          highlights: [
            '[Sample] $name reported revenue of ₹${q.revenue!.toStringAsFixed(0)} Cr for ${q.period}.',
            '[Sample] EBITDA margin at ${q.ebitdaMargin!.toStringAsFixed(1)}%; management cited operating leverage.',
            '[Sample] Demand in the $sector segment described as "steady" with pockets of strength.',
          ],
          guidance: [
            '[Sample] Revenue growth of ~$g% expected for the full year.',
            '[Sample] EBITDA margin to stay in a ${(q.ebitdaMargin! - 1).toStringAsFixed(0)}–${(q.ebitdaMargin! + 1).toStringAsFixed(0)}% band.',
          ],
          qa: const [
            QaPair(
              '[Sample] What is driving the margin change?',
              'Better pricing and lower input costs, partly offset by wage hikes.',
            ),
            QaPair(
              '[Sample] Any update on capex plans?',
              'Capex guidance unchanged; new capacity expected to go live next year.',
            ),
          ],
          redFlags: tone == 'cautious'
              ? const [
                  '[Sample] Receivables up faster than revenue.',
                  '[Sample] Guidance language softer than last quarter.',
                ]
              : const [],
        ),
        'bn': SummaryLang(
          highlights: [
            '[নমুনা] $name ${q.period}-এ ₹${q.revenue!.toStringAsFixed(0)} কোটি আয় করেছে।',
            '[নমুনা] EBITDA মার্জিন ${q.ebitdaMargin!.toStringAsFixed(1)}%।',
          ],
          guidance: ['[নমুনা] পুরো বছরে প্রায় $g% আয় বৃদ্ধির আশা।'],
          qa: const [
            QaPair(
              '[নমুনা] মার্জিন বদলের কারণ কী?',
              'ভালো দাম এবং কম কাঁচামালের খরচ।',
            ),
          ],
        ),
        'hi': SummaryLang(
          highlights: [
            '[नमूना] $name ने ${q.period} में ₹${q.revenue!.toStringAsFixed(0)} करोड़ का राजस्व दर्ज किया।',
            '[नमूना] EBITDA मार्जिन ${q.ebitdaMargin!.toStringAsFixed(1)}% रहा।',
          ],
          guidance: ['[नमूना] पूरे साल में लगभग $g% राजस्व वृद्धि की उम्मीद।'],
          qa: const [
            QaPair(
              '[नमूना] मार्जिन में बदलाव का कारण?',
              'बेहतर कीमतें और कम कच्चे माल की लागत।',
            ),
          ],
        ),
      },
    );
  }

  List<GuidanceItem> _sampleGuidance(
    List<QuarterResult> qs,
    double growth,
    double margin,
    int met,
    int missed,
  ) {
    final items = <GuidanceItem>[];
    for (var k = 0; k < met; k++) {
      items.add(
        GuidanceItem(
          statement:
              '[Sample] EBITDA margin of at least ${(margin * 100 - 2).toStringAsFixed(0)}%',
          metric: 'EBITDA margin',
          target: '≥ ${(margin * 100 - 2).toStringAsFixed(0)}%',
          targetPeriod: qs[k + 1].period,
          madeIn: qs[k + 3].period,
          status: GuidanceStatus.met,
          actual: '${qs[k + 1].ebitdaMargin!.toStringAsFixed(1)}%',
        ),
      );
    }
    for (var k = 0; k < missed; k++) {
      items.add(
        GuidanceItem(
          statement:
              '[Sample] Revenue growth of ${(growth * 100 + 5).round()}% YoY',
          metric: 'Revenue growth',
          target: '${(growth * 100 + 5).round()}%',
          targetPeriod: qs[k + 2].period,
          madeIn: qs[k + 5].period,
          status: GuidanceStatus.missed,
          actual: '${(growth * 100).round()}%',
        ),
      );
    }
    items.insertAll(0, [
      GuidanceItem(
        statement:
            '[Sample] Full-year revenue growth around ${(growth * 100).round()}%',
        metric: 'Revenue growth',
        target: '${(growth * 100).round()}%',
        targetPeriod: 'FY${qs.first.period.substring(4)}',
        madeIn: qs.first.period,
      ),
      GuidanceItem(
        statement: '[Sample] Margins to improve by 50–100 bps next quarter',
        metric: 'EBITDA margin',
        target: '+50–100 bps',
        targetPeriod: 'next quarter',
        madeIn: qs.first.period,
      ),
    ]);
    return items;
  }

  @override
  Future<List<CompanyLite>> allCompanies() async =>
      _companies.values
          .map(
            (c) => CompanyLite(
              symbol: c.symbol,
              name: c.name,
              sector: c.sector,
              cap: const [
                'large',
                'large',
                'large',
                'large',
                'large',
                'large',
                'mid',
                'mid',
                'mid',
                'mid',
                'small',
                'small',
                'small',
                'micro',
                'micro',
              ][_universe.indexWhere((u) => u.$1 == c.symbol) % 15],
            ),
          )
          .toList()
        ..sort((a, b) => a.name.compareTo(b.name));

  @override
  Stream<List<FeedItem>> todayFeed() => Stream.value(
    [..._feed]..sort((a, b) => b.announcedAt!.compareTo(a.announcedAt!)),
  );

  @override
  Future<List<CalendarDay>> calendar(DateTime from, DateTime to) async {
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day, 23, 59);
    return CalendarDay.group(
      _events.where((e) => !e.date.isBefore(start) && !e.date.isAfter(end)),
    );
  }

  @override
  Stream<Company?> company(String symbol) => Stream.value(_companies[symbol]);

  @override
  Future<List<Concall>> concalls(String symbol) async =>
      _concalls[symbol] ?? [];

  @override
  Future<List<GuidanceItem>> guidance(String symbol) async =>
      _guidance[symbol] ?? [];

  @override
  Future<List<NewsItem>> filings(String symbol) async {
    final c = _companies[symbol];
    if (c == null) return [];
    final q = c.latest!;
    final d = q.endDate.add(const Duration(days: 20));
    return [
      NewsItem(
        date: d.add(const Duration(days: 3)),
        title: 'Analysts/Institutional Investor Meet/Con. Call Updates',
        text:
            '[Sample] Transcript of the ${q.period} earnings conference call.',
        source: 'NSE',
      ),
      NewsItem(
        date: d,
        title: 'Outcome of Board Meeting',
        text:
            '[Sample] Board approved unaudited financial results for ${q.period}.',
        source: 'NSE',
      ),
      NewsItem(
        date: d.subtract(const Duration(days: 9)),
        title: 'Board Meeting Intimation',
        text: '[Sample] Board meeting to consider ${q.period} results.',
        source: 'NSE',
      ),
    ];
  }

  @override
  Future<List<StockMetrics>> screener() async {
    final rnd = Random(7);
    final out = <StockMetrics>[];
    for (final c in _companies.values) {
      final q = c.quarters;
      double sum(double? Function(QuarterResult) f, int from) =>
          q.skip(from).take(4).fold(0.0, (a, r) => a + (f(r) ?? 0));
      final eps = sum((r) => r.eps, 0), epsPrev = sum((r) => r.eps, 4);
      final rev = sum((r) => r.revenue, 0), revPrev = sum((r) => r.revenue, 4);
      final pat = sum((r) => r.pat, 0), patPrev = sum((r) => r.pat, 4);
      final ebitda = sum((r) => r.ebitda, 0);
      final pe = 12 + rnd.nextDouble() * 50;
      final price = eps * pe;
      final shares = pat / eps; // crore shares
      final equity = pat / (0.12 + rnd.nextDouble() * 0.25);
      final debt = equity * rnd.nextDouble() * 0.8;
      final growth = (eps / epsPrev - 1) * 100;
      final bank = c.sector.contains('Bank') || c.sector == 'NBFC';
      final qs = <QuarterStat>[
        for (var i = 0; i < 4 && i + 1 < q.length; i++)
          QuarterStat(
            q[i].period,
            revenue: q[i].revenue,
            profit: q[i].pat,
            revYoy: i + 4 < q.length
                ? pctChange(q[i].revenue, q[i + 4].revenue)
                : null,
            profitYoy: i + 4 < q.length
                ? pctChange(q[i].pat, q[i + 4].pat)
                : null,
            revQoq: pctChange(q[i].revenue, q[i + 1].revenue),
            profitQoq: pctChange(q[i].pat, q[i + 1].pat),
            ebitdaMargin: q[i].ebitda != null && q[i].revenue != null
                ? q[i].ebitda! / q[i].revenue! * 100
                : null,
            netMargin: q[i].pat != null && q[i].revenue != null
                ? q[i].pat! / q[i].revenue! * 100
                : null,
          ),
      ];
      out.add(
        StockMetrics(
          symbol: c.symbol,
          period: q.first.period,
          price: price,
          marketCap: price * shares,
          pe: pe,
          peg: growth > 0 ? pe / growth : null,
          pb: price * shares / equity,
          roe: pat / equity * 100,
          roce: bank
              ? null
              : (sum((r) => r.pbt, 0) + sum((r) => r.financeCost, 0)) /
                    (equity + debt) *
                    100,
          debtEquity: bank ? null : debt / equity,
          evEbitda: bank ? null : (price * shares + debt) / ebitda,
          bookValue: equity / shares,
          epsTtm: eps,
          revenueTtm: rev,
          profitTtm: pat,
          revGrowth: pctChange(q[0].revenue, q[4].revenue),
          profitGrowth: pctChange(q[0].pat, q[4].pat),
          revGrowthTtm: (rev / revPrev - 1) * 100,
          profitGrowthTtm: (pat / patPrev - 1) * 100,
          ebitdaMargin: ebitda / rev * 100,
          netMargin: pat / rev * 100,
          quarters: qs,
          quarter: qs.firstOrNull,
          years: [
            for (final fy in {for (final r in q) r.period.substring(2)})
              if (q.where((r) => r.period.endsWith(fy)).length == 4)
                QuarterStat(
                  fy,
                  revenue: q
                      .where((r) => r.period.endsWith(fy))
                      .fold<double>(0, (a, r) => a + (r.revenue ?? 0)),
                  profit: q
                      .where((r) => r.period.endsWith(fy))
                      .fold<double>(0, (a, r) => a + (r.pat ?? 0)),
                ),
          ],
          isBank: bank,
          // Sample growth signals so the Growth tab has something to show.
          revCagr: (rev / revPrev - 1) * 100,
          checkedQuarters: 8,
          growthQuarters: (pat > patPrev ? 7 : 3).toDouble(),
          marginTrend: 0.8,
          sectorRevGrowth: 11,
          ret6m: (rev / revPrev - 1) * 60,
          ret12m: (rev / revPrev - 1) * 120,
          from52wHigh: -8,
          relStrength12m: (rev / revPrev - 1) * 80,
          liquidity: 45,
          orderBookCover: bank ? null : 1.8,
          mlOutlook: 72,
          mlTop10Chance: 18,
          mlWhy: 'rgt+,hi52+,ag-',
          multibagger: bank ? null : 68,
          sectorScore: 68,
          sectorLabel: 'Tailwind',
          health: bank ? 'steady' : 'strong',
          healthWhy: const [
            'Growth Score up 6 in a month (now 78)',
            'Sector in a tailwind',
          ],
          growthScoreChange: 6,
          entryZone: 'good',
          conviction: 'high',
          sizeHint: '5-7%',
          above200: 9,
          sectorPe: 28,
          picksMonths: 3,
          picksSince: '2026-09',
          multibaggerParts: bank ? const [] : const [75, 70, 60, 55, 60, 70],
          redFlagCount: bank ? 0 : 1,
          redFlagCodes: bank ? null : 'receivables',
          incrementalRoce: bank ? null : 28,
          growthYears: 4,
          promoterBuying: 0.2,
          institutional: 8,
          growthScore: ((rev / revPrev - 1) * 100 * 3 + 30)
              .clamp(5, 95)
              .roundToDouble(),
          growthPillars: [
            ((rev / revPrev - 1) * 400).clamp(0, 100).round(),
            70,
            null,
            null,
            55,
            null,
            60,
            bank ? null : 50,
          ],
        ),
      );
    }
    return out;
  }

  @override
  Future<List<ActivityItem>> activity(String symbol) async {
    final i = _universe.indexWhere((u) => u.$1 == symbol);
    if (i < 0) return [];
    final d = _now.subtract(Duration(days: 2 + i % 5));
    return [
      ActivityItem(
        date: d,
        kind: 'block',
        who: '[Sample] Large Fund Ltd',
        side: 'buy',
        qty: 2500000,
        price: 1200,
        valueCr: 300,
      ),
      ActivityItem(
        date: d.subtract(const Duration(days: 4)),
        kind: 'sast',
        who: '[Sample] Promoter Holdings Pvt Ltd',
        side: 'sell',
        holdingAfter: 48.6,
        promoter: true,
      ),
      if (i % 3 == 0)
        ActivityItem(
          date: d.subtract(const Duration(days: 9)),
          kind: 'flag',
          text: 'Top management exit',
          severity: 'high',
          detail: '[Sample] Resignation of Chief Financial Officer',
        ),
      ActivityItem(
        date: d.subtract(const Duration(days: 1)),
        kind: 'order',
        valueCr: 420 + i * 35.0,
        pctRevenue: 1.5 + i % 5,
        who: '[Sample] National Highways Authority',
        text: '[Sample] EPC contract for a 4-lane highway package',
        detail: '24 months',
      ),
      ActivityItem(
        date: d.subtract(const Duration(days: 12)),
        kind: 'rating',
        who: 'CRISIL',
        text: 'CRISIL AA+',
        side: i.isEven ? 'upgrade' : 'reaffirmed',
        outlook: 'Stable',
        previous: i.isEven ? 'CRISIL AA' : null,
        detail: 'Long-term bank facilities',
      ),
      ActivityItem(
        date: d.subtract(const Duration(days: 30)),
        kind: 'mgmt',
        side: 'appointment',
        text: 'Change in Directors/ Key Managerial Personnel',
        detail:
            '[Sample] Appointment of Mr. A. Kumar as Chief Financial Officer',
      ),
      ActivityItem(
        date: d.subtract(const Duration(days: 20)),
        kind: 'holding',
        text: '[Sample] FII holding up 1.20% to 19.40%',
        severity: 'low',
      ),
    ];
  }

  @override
  Future<List<MarketDeal>> marketDeals() async => [
    for (final u in _universe.take(8))
      MarketDeal(u.$1, u.$2, (await activity(u.$1)).first),
  ];

  @override
  Future<Season?> season() async {
    final metrics = await screener();
    final q = _companies.values.first.quarters.first.period;
    double share(Iterable<double?> v) {
      final l = v.whereType<double>().toList();
      return l.isEmpty ? 0 : l.where((x) => x > 0).length / l.length * 100;
    }

    final sorted = [...metrics]
      ..sort((a, b) => (b.profitGrowth ?? 0).compareTo(a.profitGrowth ?? 0));
    Map<String, dynamic> pick(StockMetrics m) => {
      's': m.symbol,
      'rg': m.revGrowth,
      'pg': m.profitGrowth,
      'mc': m.marketCap,
    };
    final bySector = <String, List<StockMetrics>>{};
    for (final m in metrics) {
      bySector.putIfAbsent(_companies[m.symbol]!.sector, () => []).add(m);
    }
    return Season(
      season: q,
      reported: metrics.length,
      total: metrics.length + 5,
      revGrewPct: share(metrics.map((m) => m.revGrowth)),
      profitGrewPct: share(metrics.map((m) => m.profitGrowth)),
      medianRevGrowth: 8.4,
      medianProfitGrowth: 11.2,
      sectors: [
        for (final e in bySector.entries)
          {
            'sector': e.key,
            'n': e.value.length,
            'rg': e.value.first.revGrowth,
            'pg': e.value.first.profitGrowth,
          },
      ],
      topProfit: sorted.take(5).map(pick).toList(),
      worstProfit: sorted.reversed.take(5).map(pick).toList(),
      bestReaction: [
        for (final m in sorted.take(3))
          {'s': m.symbol, 'r': 6.5, 'pg': m.profitGrowth},
      ],
      worstReaction: [
        for (final m in sorted.reversed.take(3))
          {'s': m.symbol, 'r': -4.1, 'pg': m.profitGrowth},
      ],
    );
  }

  @override
  Future<Map<String, double>> fmv2018() async => const {'TCS': 1400};

  @override
  Future<PriceHistory> priceHistory(Set<String> symbols) async {
    // Two years of made-up weekly prices: each stock drifts up with noise.
    final now = DateTime.now();
    final weeks = [
      for (var i = 104; i >= 0; i--) now.subtract(Duration(days: 7 * i)),
    ];
    final rnd = Random(7);
    List<double?> walk(double start, double drift) {
      var v = start;
      return [
        for (final _ in weeks) v *= 1 + drift + (rnd.nextDouble() - 0.5) * 0.06,
      ];
    }

    final metrics = {for (final m in await screener()) m.symbol: m};
    return PriceHistory(
      weeks,
      {
        for (final s in symbols)
          s: () {
            final p = metrics[s]?.price ?? 500;
            final w = walk(1, 0.004);
            return [for (final x in w) x! * p / w.last!];
          }(),
      },
      {
        'n50': walk(21000, 0.002),
        'sc250': walk(14000, 0.003),
        'mc250': walk(20000, 0.0035),
        'n500': walk(19000, 0.0025),
      },
    );
  }

  @override
  Future<PicksBoard> picks() async {
    final m = await screener();
    final top = [...m]
      ..sort((a, b) => (b.growthScore ?? 0).compareTo(a.growthScore ?? 0));
    return PicksBoard(
      backtest: const [
        BacktestYear(
          start: '2021-12-31',
          count: 20,
          x2: 7,
          x3: 3,
          x5: 1,
          losers: 2,
          avg: 142.5,
          median: 88.0,
          bench: 31.0,
          baseX2: 14.0,
          best: [PickLesson('KPITTECH', ret: 512)],
        ),
      ],
      weights: const {
        'growth': 35,
        'compound': 20,
        'smart': 15,
        'price': 10,
        'sector': 10,
        'undiscovered': 5,
        'mgmt': 5,
      },
      date: '2026-11-02',
      current: [
        for (final s in top.take(8))
          Pick(
            s.symbol,
            price: s.price,
            score: s.growthScore,
            growthScore: s.growthScore,
            marketCap: s.marketCap,
          ),
      ],
      mlDate: '2026-11-02',
      ml: [
        for (final s in top.reversed.take(5))
          Pick(
            s.symbol,
            price: s.price,
            score: 80,
            marketCap: s.marketCap,
            mlWhy: 'rgt+,hi52+',
            topOdds: 31,
          ),
      ],
      history: const [
        PickMonth(
          month: '2026-10',
          date: '2026-10-01',
          kind: 'ml',
          count: 25,
          avg: 6.1,
          bench: 3.0,
          beat: 15,
        ),
        PickMonth(
          month: '2026-09',
          date: '2026-09-01',
          count: 20,
          doubled: 1,
          avg: 14.2,
          median: 9.5,
          bench: 3.1,
          bestReturn: 108.0,
          bestSymbol: 'KPITTECH',
          beat: 13,
          winners: [
            PickLesson('KPITTECH', ret: 108, why: ['strong growth at pick']),
          ],
          losers: [
            PickLesson('WIPRO', ret: -22, why: ['sector turned to headwind']),
          ],
        ),
        PickMonth(
          month: '2026-10',
          date: '2026-10-01',
          count: 20,
          avg: 4.8,
          median: 3.9,
          bench: 1.2,
          bestReturn: 31.0,
          bestSymbol: 'TCS',
        ),
      ],
    );
  }

  @override
  Future<List<MoversDay>> movers() async => [
    MoversDay(
      date: DateTime(2026, 12, 24),
      nifty50: -0.96,
      smallcap250: -0.54,
      median: -0.44,
      up: const [
        Mover(
          symbol: 'TCS',
          name: 'Tata Consultancy Services',
          change: 6.2,
          price: 4120,
          reason:
              'Won a ₹9,000 crore multi-year deal from a European bank, its largest this year.',
          tag: 'order',
          conf: 'high',
          tradedCr: 1850,
          volumeX: 3.4,
          mcap: 1490000,
          sector: 'Information Technology',
          sectorChange: 0.8,
          sources: [('TCS wins large deal', 'https://www.nseindia.com')],
        ),
        Mover(
          symbol: 'KPITTECH',
          name: 'KPIT Technologies',
          change: 4.1,
          price: 1450,
          reason:
              'No clear reason in filings or news; traded at 2.1x its usual daily value.',
          volumeX: 2.1,
        ),
      ],
      changes: const {
        'TCS': 6.2,
        'KPITTECH': 4.1,
        'INFY': -3.8,
        'HDFCBANK': -0.6,
        'RELIANCE': 3.3,
      },
      why: const {
        'RELIANCE': (
          reason: 'Moved with the market after a strong day for energy stocks.',
          tag: 'sector',
          conf: 'medium',
          volumeX: 1.4,
        ),
      },
      unusual: const [
        UnusualStock(
          symbol: 'KPITTECH',
          name: 'KPIT Technologies',
          change: 4.1,
          price: 1450,
          volumeX: 6.3,
          tradedCr: 210,
          salesGrowthTtm: 22,
        ),
        UnusualStock(
          symbol: 'RELIANCE',
          name: 'Reliance Industries',
          change: 3.3,
          price: 1600,
          high52w: true,
          salesGrowthTtm: 8,
        ),
      ],
      down: const [
        Mover(
          symbol: 'INFY',
          name: 'Infosys',
          change: -3.8,
          price: 1820,
          reason: 'Moved with its sector: IT stocks fell 2.1% on the day.',
          tag: 'sector',
          conf: 'medium',
          sector: 'Information Technology',
          sectorChange: -2.1,
        ),
      ],
    ),
  ];

  @override
  Future<MarketMood?> marketMood() async => const MarketMood(
    mood: 62,
    label: 'Greed',
    regime: 'up',
    above200: 58,
    above50: 61,
    nearHigh: 14,
    advancing: 55,
    m1: 2.1,
    m6: 6.5,
    tailwinds: 7,
    headwinds: 3,
    history: [('2026-11-28', 55), ('2026-12-01', 59), ('2026-12-02', 62)],
  );

  @override
  Future<List<Superstar>> superstars() async => const [
    Superstar(
      'Ashish Kacholia',
      last: '2026-11-20',
      buys: [
        StarDeal('TCS', 12.5, '2026-11-20', 2),
        StarDeal('INFY', 4.0, '2026-10-02', 1),
      ],
    ),
    Superstar(
      'Vijay Kedia',
      last: '2026-09-14',
      sells: [StarDeal('WIPRO', -3.2, '2026-09-14', 1)],
    ),
  ];

  @override
  Future<TrackerBoard> tracker() async => TrackerBoard.fromMap({
    'date': '2026-12-09',
    'themes': [
      {
        'id': 'hospitals',
        'name': 'Hospitals',
        'tag': 'Tailwind',
        'mine': 1,
        'yq': 'Q2FY27',
        'yw': ['YATHARTH', 'Park Medi World'],
        'yn': 'Beds doubling in 3-5 years across the group.',
        'others': ['Some SME Hospital (SME)'],
        'kpis': [
          {'k': 'beds', 'l': 'Bed capacity expansion'},
          {'k': 'arpob', 'l': 'ARPOB growth'},
        ],
        'winners': ['YATHARTH'],
        'rows': [
          {
            's': 'YATHARTH',
            'n': 'Yatharth Hospital',
            'rg': 34,
            'ebm': 24,
            'k': {'beds': '24% a year', 'arpob': '8-10%'},
            'rev': '30-40%',
            'mgn': '23-24%',
            'del': 'Overachieved',
            'rem': '3x beds in 5 years',
            'period': 'Q2FY27',
            'win': "beat its guidance, sales +34% vs peers' 22%",
          },
          {
            's': 'MAXHEALTH',
            'n': 'Max Healthcare',
            'rg': 18,
            'ebm': 26,
            'k': {'beds': '13-15%', 'arpob': '4-5%'},
            'rev': '15-20%',
            'mgn': '26-27%',
            'del': 'On track',
            'rem': '65% more beds in 4 years',
            'period': 'Q2FY27',
          },
        ],
      },
    ],
  });

  @override
  Future<List<SectorInfo>> sectors() async => const [
    SectorInfo(
      name: 'Information Technology',
      label: 'Tailwind',
      score: 68,
      companies: 40,
      reasons: [
        'Median sales growth +12%, profit +15%',
        'Stocks beat the market by 9 pts over 6 months',
      ],
    ),
    SectorInfo(
      name: 'Financial Services',
      label: 'Neutral',
      score: 52,
      companies: 60,
      reasons: ['Median sales growth +16%, profit +11%'],
    ),
    SectorInfo(
      name: 'Construction',
      label: 'Headwind',
      score: 34,
      companies: 30,
      reasons: [
        'Stocks lagged the market by 14 pts over 6 months',
        'Guidance raised by 2, cut by 7 companies',
      ],
    ),
  ];

  @override
  Future<List<OrderWin>> orders() async => [
    for (final u in _universe.take(10))
      OrderWin(
        u.$1,
        u.$2,
        (await activity(u.$1)).firstWhere((a) => a.kind == 'order'),
      ),
  ];

  @override
  Future<IpoBoard> ipos() async {
    final t = DateTime(_now.year, _now.month, _now.day);
    return IpoBoard(
      open: [
        Ipo(
          symbol: 'SAMPLEIPO',
          name: '[Sample] Bright Energy Limited',
          status: 'open',
          open: t.subtract(const Duration(days: 1)),
          close: t.add(const Duration(days: 2)),
          priceBand: 'Rs.129 to Rs.136',
          info: const [
            ('Issue Type', 'Book Building'),
            ('Price Range', 'Rs. 129 to Rs. 136 per Equity Share'),
            ('Bid Lot', '110 Equity Shares and in multiples thereof'),
            ('Face Value', 'Rs. 2 per Equity Share'),
          ],
          subscription: const [
            IpoSub('Qualified Institutional Buyers(QIBs)', 1.37),
            IpoSub('Non Institutional Investors', 0.85),
            IpoSub('Retail Individual Investors(RIIs)', 2.4),
            IpoSub('Total', 1.6),
          ],
        ),
      ],
      upcoming: [
        Ipo(
          symbol: 'SAMPLESME',
          name: '[Sample] Green Agro Industries Limited',
          status: 'upcoming',
          sme: true,
          open: t.add(const Duration(days: 3)),
          close: t.add(const Duration(days: 5)),
          priceBand: 'Rs.130 to Rs.142',
        ),
      ],
      listed: [
        Ipo(
          symbol: 'SAMPLELIST',
          name: '[Sample] Metro Logistics Limited',
          status: 'listed',
          listingDate: t.subtract(const Duration(days: 6)),
          issuePrice: 94,
          listingClose: 118.5,
          listingGain: 26.06,
          lastClose: 112,
          gainSinceIssue: 19.15,
        ),
      ],
    );
  }

  @override
  Future<String?> saveScreen(
    String name,
    Map<String, List<double?>> filters, {
    String? sector,
    bool n500 = false,
    List<String> caps = const [],
  }) async => 'sample-${name.hashCode.abs()}';
}
