import 'dart:math' as math;

export 'tracker.dart';
// Data models. Field names match the Firestore documents written by the
// Python pipeline in backend/ (see backend/firestore_io.py).
// All money values are in ₹ crore.

double? _d(dynamic v) => v == null ? null : (v as num).toDouble();
Map<String, double> _numMap(dynamic v) => v == null
    ? const {}
    : {
        for (final e in (v as Map).entries)
          if (e.value is num) e.key as String: (e.value as num).toDouble(),
      };

List<String> _strings(dynamic v) =>
    v == null ? const [] : List<String>.from(v as List);

/// FCM topic names only allow [a-zA-Z0-9-_.~%]. Symbols like "M&M" need
/// sanitising. Must match `topic_for()` in backend/notify.py.
String topicForSymbol(String symbol) =>
    'stock_${symbol.replaceAll(RegExp(r'[^a-zA-Z0-9\-_.~]'), '_')}';

/// Market-cap bucket by rank (SEBI/AMFI style): 1-100 large, 101-250 mid,
/// 251-500 small, 501+ micro.
const capLabels = {
  'large': 'Large cap',
  'mid': 'Mid cap',
  'small': 'Small cap',
  'micro': 'Micro cap',
};

class CompanyLite {
  final String symbol;
  final String name;
  final String sector;
  final bool nifty500;

  /// large | mid | small | micro
  final String? cap;
  const CompanyLite({
    required this.symbol,
    required this.name,
    required this.sector,
    this.nifty500 = false,
    this.cap,
  });

  String? get capLabel => capLabels[cap];

  factory CompanyLite.fromMap(Map<String, dynamic> m) => CompanyLite(
    symbol: m['symbol'] as String,
    name: m['name'] as String? ?? m['symbol'] as String,
    sector: m['sector'] as String? ?? '',
    nifty500: m['n500'] as bool? ?? false,
    cap: m['cap'] as String?,
  );
}

class Segment {
  final String name;
  final double revenue;
  const Segment(this.name, this.revenue);
}

class QuarterResult {
  /// e.g. "Q2FY27"
  final String period;
  final DateTime endDate;
  final double? revenue;
  final double? ebitda;
  final double? pat;
  final double? eps;
  final bool consolidated;

  // Detailed P&L (₹ crore); null when the filing doesn't report the line.
  final double? otherIncome;
  final double? totalIncome;
  final double? materialCost;
  final double? employeeCost;
  final double? otherExpenses;
  final double? totalExpenses;
  final double? depreciation;
  final double? financeCost;
  final double? exceptional;
  final double? pbt;
  final double? tax;

  /// Profit incl. minority interest (pat is attributable to shareholders).
  final double? netProfit;
  final double? dilutedEps;
  final List<Segment> segments;

  /// When the result was filed, and the share price move it triggered (%).
  final DateTime? filedAt;
  final double? reaction;

  /// Balance sheet lines (₹ Cr) and year-to-date cash flow (₹ Cr; 'months'
  /// = 6 or 12). Filed with half-year and full-year results only.
  final Map<String, double> bs;
  final Map<String, double> cf;

  const QuarterResult({
    required this.period,
    required this.endDate,
    this.revenue,
    this.ebitda,
    this.pat,
    this.eps,
    this.consolidated = true,
    this.otherIncome,
    this.totalIncome,
    this.materialCost,
    this.employeeCost,
    this.otherExpenses,
    this.totalExpenses,
    this.depreciation,
    this.financeCost,
    this.exceptional,
    this.pbt,
    this.tax,
    this.netProfit,
    this.dilutedEps,
    this.segments = const [],
    this.filedAt,
    this.reaction,
    this.bs = const {},
    this.cf = const {},
  });

  double? _ofRevenue(double? v) =>
      (v != null && revenue != null && revenue! > 0)
      ? v / revenue! * 100
      : null;

  double? get ebitdaMargin => _ofRevenue(ebitda);
  double? get patMargin => _ofRevenue(pat);
  double? get pbtMargin => _ofRevenue(pbt);
  double? get taxRate =>
      (tax != null && pbt != null && pbt! > 0) ? tax! / pbt! * 100 : null;

  factory QuarterResult.fromMap(Map<String, dynamic> m) => QuarterResult(
    period: m['period'] as String,
    endDate: DateTime.parse(m['endDate'] as String),
    revenue: _d(m['revenue']),
    ebitda: _d(m['ebitda']),
    pat: _d(m['pat']),
    eps: _d(m['eps']),
    consolidated: m['consolidated'] as bool? ?? true,
    otherIncome: _d(m['otherIncome']),
    totalIncome: _d(m['totalIncome']),
    materialCost: _d(m['materialCost']),
    employeeCost: _d(m['employeeCost']),
    otherExpenses: _d(m['otherExpenses']),
    totalExpenses: _d(m['totalExpenses']),
    depreciation: _d(m['depreciation']),
    financeCost: _d(m['financeCost']),
    exceptional: _d(m['exceptional']),
    pbt: _d(m['pbt']),
    tax: _d(m['tax']),
    netProfit: _d(m['netProfit']),
    dilutedEps: _d(m['dilutedEps']),
    filedAt: m['filedAt'] == null
        ? null
        : DateTime.tryParse(m['filedAt'] as String),
    reaction: _d(m['reaction']),
    bs: _numMap(m['bs']),
    cf: _numMap(m['cf']),
    segments: [
      for (final e in (m['segments'] as List? ?? []))
        if ((e as Map)['revenue'] != null)
          Segment(e['name'] as String? ?? '', (e['revenue'] as num).toDouble()),
    ],
  );
}

class Credibility {
  final int score; // 0-100
  final int met;
  final int missed;
  final int pending;
  const Credibility({
    this.score = 0,
    this.met = 0,
    this.missed = 0,
    this.pending = 0,
  });

  factory Credibility.fromMap(Map<String, dynamic>? m) => m == null
      ? const Credibility()
      : Credibility(
          score: (m['score'] as num?)?.toInt() ?? 0,
          met: (m['met'] as num?)?.toInt() ?? 0,
          missed: (m['missed'] as num?)?.toInt() ?? 0,
          pending: (m['pending'] as num?)?.toInt() ?? 0,
        );
}

/// AI-written overview: what the company does and where growth may come from.
class CompanyProfile {
  final String about, potential, risk, industry;

  /// 'concall' when based on the latest summarised call, else 'general'.
  final String basis;
  final bool known;
  const CompanyProfile({
    required this.about,
    this.potential = '',
    this.risk = '',
    this.industry = '',
    this.basis = 'general',
    this.known = true,
  });

  static CompanyProfile? fromMap(Map<String, dynamic>? m) {
    if (m == null || (m['about'] as String? ?? '').isEmpty) return null;
    return CompanyProfile(
      about: m['about'] as String,
      potential: m['potential'] as String? ?? '',
      risk: m['risk'] as String? ?? '',
      industry: m['industry'] as String? ?? '',
      basis: m['basis'] as String? ?? 'general',
      known: m['known'] as bool? ?? true,
    );
  }
}

class Company {
  final String symbol;
  final String name;
  final String sector;

  /// Newest first.
  final List<QuarterResult> quarters;
  final Credibility credibility;

  /// Shareholding pattern by quarter, newest first.
  final List<HoldingPoint> holding;

  /// Dividends (newest first) and other corporate actions, last ~3 years.
  final List<Dividend> dividends;
  final List<CorpAction> corpActions;
  final CompanyProfile? profile;

  /// Management outlook from the latest concall / analyst meet.
  final ManagementOutlook? outlook;

  /// AI write-up: bull case, bear case, what to watch (top candidates only).
  final String? bull, bear, watch;

  /// Weekly history: (date, Growth Score, Multibagger, confidence, price).
  final List<(String, double?, double?, double?, double?)> scoreHist;

  /// What management is saying in recent news headlines.
  final NewsView? news;

  const Company({
    required this.symbol,
    required this.name,
    required this.sector,
    required this.quarters,
    this.credibility = const Credibility(),
    this.holding = const [],
    this.dividends = const [],
    this.corpActions = const [],
    this.profile,
    this.outlook,
    this.bull,
    this.bear,
    this.watch,
    this.scoreHist = const [],
    this.news,
  });

  QuarterResult? get latest => quarters.isEmpty ? null : quarters.first;
  QuarterResult? get previousQuarter =>
      quarters.length > 1 ? quarters[1] : null;
  QuarterResult? get yearAgoQuarter => quarters.length > 4 ? quarters[4] : null;

  factory Company.fromMap(Map<String, dynamic> m) {
    final qs =
        (m['quarters'] as List? ?? [])
            .map(
              (e) => QuarterResult.fromMap(Map<String, dynamic>.from(e as Map)),
            )
            .toList()
          ..sort((a, b) => b.endDate.compareTo(a.endDate));
    return Company(
      symbol: m['symbol'] as String,
      name: m['name'] as String? ?? m['symbol'] as String,
      sector: m['sector'] as String? ?? '',
      quarters: qs,
      dividends: [
        for (final d in (m['dividends'] as List? ?? []))
          Dividend.fromMap(Map<String, dynamic>.from(d as Map)),
      ],
      corpActions: [
        for (final d in (m['corpActions'] as List? ?? []))
          CorpAction(
            DateTime.parse((d as Map)['exDate'] as String),
            d['subject'] as String? ?? '',
          ),
      ],
      holding: [
        for (final h in (m['holding'] as List? ?? []))
          HoldingPoint.fromMap(Map<String, dynamic>.from(h as Map)),
      ],
      credibility: Credibility.fromMap(
        (m['credibility'] as Map?)?.cast<String, dynamic>(),
      ),
      profile: CompanyProfile.fromMap(
        (m['profile'] as Map?)?.cast<String, dynamic>(),
      ),
      outlook: ManagementOutlook.fromMap(
        (m['callNumbers'] as Map?)?.cast<String, dynamic>(),
      ),
      news: NewsView.fromMap((m['newsView'] as Map?)?.cast<String, dynamic>()),
      bull: (m['thesis'] as Map?)?['bull'] as String?,
      bear: (m['thesis'] as Map?)?['bear'] as String?,
      watch: (m['thesis'] as Map?)?['watch'] as String?,
      scoreHist: [
        for (final e in (m['scoreHist'] as List? ?? const []))
          if (e is List && e.isNotEmpty)
            (
              e[0] as String,
              e.length > 1 ? _d(e[1]) : null,
              e.length > 2 ? _d(e[2]) : null,
              e.length > 3 ? _d(e[3]) : null,
              e.length > 4 ? _d(e[4]) : null,
            ),
      ],
    );
  }
}

/// Picker checks, in order, with a plain label for pass / fail.
const pickerChecks = <String, (String, String)>{
  'growth': (
    'Growing fast now (sales 25%+ a year)',
    'Sales growth below 25% a year or slowing',
  ),
  'lasting': (
    'Growth repeats, not one-offs',
    'One-off quarter, other income or a low base',
  ),
  'quality': (
    'Good business (returns, margins)',
    'Thin margins or low return on capital',
  ),
  'mgmt': (
    'Management positive, guides 15%+ growth',
    'Management cautious, cut guidance or guides under 15%',
  ),
  'cyclical': (
    'Not cyclical or seasonal',
    'Cyclical, seasonal or a chemicals business',
  ),
  'threat': (
    'No big threat to its industry',
    'Industry under threat (big new entrant or price war)',
  ),
  'record': ('Proven track record', 'Too short or uneven a track record'),
  'safety': (
    'No serious red flags',
    'Red flags, holding company or sector headwind',
  ),
  'size': ('Room to grow and tradable', 'Too big or too thinly traded'),
};

/// Management statements in recent news headlines (weekly, for stocks near
/// the picker list). Headlines and links only.
class NewsView {
  final DateTime checked;
  final int? tone; // 1 positive, 0 neutral, -1 negative
  final List<String> said;
  final double? guidedGrowth;
  final List<({String title, String source, String url, DateTime date})> items;
  const NewsView({
    required this.checked,
    this.tone,
    this.said = const [],
    this.guidedGrowth,
    this.items = const [],
  });

  static NewsView? fromMap(Map<String, dynamic>? m) {
    final d = DateTime.tryParse(m?['date'] as String? ?? '');
    if (m == null || d == null) return null;
    return NewsView(
      checked: d,
      tone: (m['tone'] as num?)?.toInt(),
      said: [for (final s in (m['said'] as List? ?? const [])) s.toString()],
      guidedGrowth: _d(m['gg']),
      items: [
        for (final i in (m['items'] as List? ?? const []))
          if (i is Map && DateTime.tryParse(i['d'] as String? ?? '') != null)
            (
              title: i['t'] as String? ?? '',
              source: i['src'] as String? ?? '',
              url: i['url'] as String? ?? '',
              date: DateTime.parse(i['d'] as String),
            ),
      ],
    );
  }
}

/// How management sees the next 1-3 years (latest concall / analyst meet).
class ManagementOutlook {
  final String? period, date, demand, marginOutlook, revenueTargetFY;
  final double? confidence, guidedNextYear, guidedMultiYear, revenueTargetCr;
  final double? orderBookCr, capacityAddPct, capexCr, qaDirectness;
  final List<String> positives, concerns;
  const ManagementOutlook({
    this.period,
    this.date,
    this.demand,
    this.marginOutlook,
    this.revenueTargetFY,
    this.confidence,
    this.guidedNextYear,
    this.guidedMultiYear,
    this.revenueTargetCr,
    this.orderBookCr,
    this.capacityAddPct,
    this.capexCr,
    this.qaDirectness,
    this.positives = const [],
    this.concerns = const [],
  });

  bool get hasOutlook =>
      confidence != null ||
      demand != null ||
      positives.isNotEmpty ||
      concerns.isNotEmpty;

  static ManagementOutlook? fromMap(Map<String, dynamic>? m) {
    if (m == null) return null;
    return ManagementOutlook(
      period: m['period'] as String?,
      date: m['date'] as String?,
      demand: m['demand'] as String?,
      marginOutlook: m['marginOutlook'] as String?,
      revenueTargetFY: m['revenueTargetFY'] as String?,
      confidence: _d(m['confidence']),
      guidedNextYear: _d(m['guidedGrowthNextYearPct']),
      guidedMultiYear: _d(m['guidedGrowthMultiYearPct']),
      revenueTargetCr: _d(m['revenueTargetCr']),
      orderBookCr: _d(m['orderBookCr']),
      capacityAddPct: _d(m['capacityAddPct']),
      capexCr: _d(m['capexCr']),
      qaDirectness: _d(m['qaDirectness']),
      positives: [
        for (final p in (m['positives'] as List? ?? const [])) p.toString(),
      ],
      concerns: [
        for (final c in (m['concerns'] as List? ?? const [])) c.toString(),
      ],
    );
  }
}

/// Percentage change, or null when not computable.
double? pctChange(double? now, double? before) {
  if (now == null || before == null || before == 0) return null;
  return (now - before) / before.abs() * 100;
}

class QaPair {
  final String q;
  final String a;
  final String? analyst;
  final String? firm;
  final String? topic;
  final String? answeredBy;
  const QaPair(
    this.q,
    this.a, [
    this.analyst,
    this.firm,
    this.topic,
    this.answeredBy,
  ]);

  /// "Name, Firm" (either part may be missing).
  String get askedBy =>
      [analyst, firm].whereType<String>().where((x) => x.isNotEmpty).join(', ');
}

class SegmentNote {
  final String name;
  final String commentary;
  const SegmentNote(this.name, this.commentary);
}

/// Detailed concall summary (English).
class SummaryLang {
  final String? overview;
  final List<String> highlights;
  final List<String> financials;
  final List<SegmentNote> segments;
  final List<String> outlook;
  final List<String> margins;
  final List<String> capex;
  final List<String> balanceSheet;
  final List<String> guidance;
  final List<QaPair> qa;
  final List<String> risks;
  final List<String> redFlags;
  final List<String> quotes;
  final OrderBook? orderBook;
  final List<Promise> promises;
  const SummaryLang({
    this.overview,
    this.highlights = const [],
    this.financials = const [],
    this.segments = const [],
    this.outlook = const [],
    this.margins = const [],
    this.capex = const [],
    this.balanceSheet = const [],
    this.guidance = const [],
    this.qa = const [],
    this.risks = const [],
    this.redFlags = const [],
    this.quotes = const [],
    this.orderBook,
    this.promises = const [],
  });

  bool get isEmpty =>
      (overview ?? '').isEmpty &&
      highlights.isEmpty &&
      guidance.isEmpty &&
      qa.isEmpty &&
      redFlags.isEmpty;

  factory SummaryLang.fromMap(Map<String, dynamic>? m) => m == null
      ? const SummaryLang()
      : SummaryLang(
          overview: m['overview'] as String?,
          highlights: _strings(m['highlights']),
          financials: _strings(m['financials']),
          segments: [
            for (final e in (m['segments'] as List? ?? []))
              SegmentNote(
                (e as Map)['name'] as String? ?? '',
                e['commentary'] as String? ?? '',
              ),
          ],
          outlook: _strings(m['outlook']),
          margins: _strings(m['margins']),
          capex: _strings(m['capex']),
          balanceSheet: _strings(m['balanceSheet']),
          guidance: _strings(m['guidance']),
          qa: (m['qa'] as List? ?? [])
              .map(
                (e) => QaPair(
                  (e as Map)['q'] as String? ?? '',
                  e['a'] as String? ?? '',
                  e['analyst'] as String?,
                  e['firm'] as String?,
                  e['topic'] as String?,
                  e['answeredBy'] as String?,
                ),
              )
              .toList(),
          risks: _strings(m['risks']),
          redFlags: _strings(m['redFlags']),
          quotes: _strings(m['quotes']),
          orderBook: m['orderBook'] == null
              ? null
              : OrderBook.fromMap(
                  Map<String, dynamic>.from(m['orderBook'] as Map),
                ),
          promises: [
            for (final p in (m['promises'] as List? ?? []))
              Promise.fromMap(Map<String, dynamic>.from(p as Map)),
          ],
        );
}

class Concall {
  /// Document id: "Q2FY27" for the earnings call, "Q2FY27-1223" for an
  /// analyst / investor call in that quarter.
  final String id;

  /// earnings | analyst
  final String kind;
  final String period;
  final DateTime? date;
  final String? transcriptUrl;

  /// positive | neutral | cautious
  final String tone;
  final String? toneChange;

  /// Keyed by language code: en, bn, hi
  final Map<String, SummaryLang> summary;

  /// What changed vs the previous call (AI) and the rule-based guidance diff.
  final ConcallChanges? changes;
  final List<GuidanceChange> guidanceDiff;
  final String? previousPeriod;

  /// earnings_call | analyst_meet | investor_call | investor_conference | agm | other
  final String? callType;

  String get _type =>
      callType ??
      switch (kind) {
        'earnings' => 'earnings_call',
        'presentation' => 'investor_presentation',
        'press_release' => 'press_release',
        'interview' => 'media_interview',
        _ => 'analyst_meet',
      };

  bool get isDocument =>
      kind == 'presentation' || kind == 'press_release' || kind == 'interview';

  bool get isEarnings => _type == 'earnings_call';

  /// Short side label for the call type.
  String get typeLabel => switch (_type) {
    'earnings_call' => 'Earnings call',
    'analyst_meet' => 'Analyst meet',
    'investor_call' => 'Investor call',
    'investor_conference' => 'Investor conference',
    'agm' => 'AGM',
    'investor_presentation' => 'Presentation',
    'press_release' => 'Press release',
    'media_interview' => 'Interview',
    _ => 'Company call',
  };

  String get title => '$period · $typeLabel';

  const Concall({
    String? id,
    this.kind = 'earnings',
    this.callType,
    required this.period,
    this.date,
    this.transcriptUrl,
    this.tone = 'neutral',
    this.toneChange,
    this.summary = const {},
    this.changes,
    this.guidanceDiff = const [],
    this.previousPeriod,
  }) : id = id ?? period;

  SummaryLang forLang(String lang) {
    final s = summary[lang];
    if (s != null && !s.isEmpty) return s;
    return summary['en'] ?? const SummaryLang();
  }

  factory Concall.fromMap(Map<String, dynamic> m) {
    final raw = (m['summary'] as Map?)?.cast<String, dynamic>() ?? {};
    return Concall(
      id: m['id'] as String? ?? m['period'] as String,
      kind: m['kind'] as String? ?? 'earnings',
      callType: m['callType'] as String?,
      period: m['period'] as String,
      date: m['date'] == null ? null : DateTime.tryParse(m['date'] as String),
      transcriptUrl: m['transcriptUrl'] as String?,
      tone: m['tone'] as String? ?? 'neutral',
      toneChange: m['toneChange'] as String?,
      changes: m['changes'] == null
          ? null
          : ConcallChanges.fromMap(
              Map<String, dynamic>.from(m['changes'] as Map),
            ),
      guidanceDiff: [
        for (final g in (m['guidanceDiff'] as List? ?? []))
          GuidanceChange.fromMap(Map<String, dynamic>.from(g as Map)),
      ],
      previousPeriod: m['previousPeriod'] as String?,
      summary: raw.map(
        (k, v) => MapEntry(
          k,
          SummaryLang.fromMap((v as Map?)?.cast<String, dynamic>()),
        ),
      ),
    );
  }
}

enum GuidanceStatus { pending, met, missed }

class GuidanceItem {
  final String statement;
  final String metric;
  final String target;
  final String targetPeriod;
  final String madeIn;
  final GuidanceStatus status;
  final String? actual;

  const GuidanceItem({
    required this.statement,
    required this.metric,
    required this.target,
    required this.targetPeriod,
    required this.madeIn,
    this.status = GuidanceStatus.pending,
    this.actual,
  });

  factory GuidanceItem.fromMap(Map<String, dynamic> m) {
    final statement = m['statement'] as String? ?? '';
    var target = m['target']?.toString() ?? '';
    // "1.2x-1.5x of industry growth" is a multiple, not a percentage (older
    // items were saved as "1.2–1.5%" and checked as if it were growth %).
    final multiple = isMultipleGuidance(
      m['unit'] as String?,
      statement,
      _d(m['low']),
      _d(m['high']),
    );
    if (multiple && target.endsWith('%')) {
      target = '${target.substring(0, target.length - 1)}x';
    }
    final status = GuidanceStatus.values.firstWhere(
      (s) => s.name == m['status'],
      orElse: () => GuidanceStatus.pending,
    );
    return GuidanceItem(
      statement: statement,
      metric: m['metric'] as String? ?? '',
      target: target,
      targetPeriod: m['targetPeriod'] as String? ?? '',
      madeIn: m['madeIn'] as String? ?? '',
      status: multiple ? GuidanceStatus.pending : status,
      actual: multiple ? null : m['actual']?.toString(),
    );
  }
}

final _multipleRe = RegExp(
  r'\d+(?:\.\d+)?\s*(?:x|×|times)(?![a-z])',
  caseSensitive: false,
);

/// Guidance stated as a multiple ("1.5x the industry", "2 times") rather than
/// a percentage. Mirrors backend/guidance.py is_multiple().
bool isMultipleGuidance(
  String? unit,
  String statement,
  double? low,
  double? high,
) {
  if (unit == 'x') return true;
  if (unit == '%' || unit == 'Cr') return false;
  final vals = [low, high].whereType<double>();
  return vals.isNotEmpty &&
      vals.reduce((a, b) => a > b ? a : b) <= 10 &&
      _multipleRe.hasMatch(statement);
}

enum EventType { results, concall, investorMeet, corpAction }

EventType _eventType(String? t) => switch (t) {
  'concall' => EventType.concall,
  'investor_meet' => EventType.investorMeet,
  'corp_action' => EventType.corpAction,
  _ => EventType.results,
};

class CalendarEvent {
  final DateTime date;
  final String symbol;
  final String name;
  final EventType type;

  /// "16:00" or null when not announced.
  final String? time;
  final String? note;

  /// Quarter label for reported results / summarised concalls.
  final String? period;

  /// Concall summary available in the app.
  final bool hasSummary;

  const CalendarEvent({
    required this.date,
    required this.symbol,
    required this.name,
    required this.type,
    this.time,
    this.note,
    this.period,
    this.hasSummary = false,
  });

  factory CalendarEvent.fromMap(Map<String, dynamic> m) => CalendarEvent(
    date: DateTime.parse(m['date'] as String),
    symbol: m['symbol'] as String,
    name: m['name'] as String? ?? m['symbol'] as String,
    type: _eventType(m['type'] as String?),
    time: m['time'] as String?,
    note: m['note'] as String?,
    period: m['period'] as String?,
    hasSummary: m['hasSummary'] as bool? ?? false,
  );
}

class CalendarDay {
  final DateTime date;
  final List<CalendarEvent> events;
  const CalendarDay(this.date, this.events);

  /// Groups events by day, sorted ascending.
  static List<CalendarDay> group(Iterable<CalendarEvent> events) {
    final byDay = <DateTime, List<CalendarEvent>>{};
    for (final e in events) {
      final d = DateTime(e.date.year, e.date.month, e.date.day);
      byDay.putIfAbsent(d, () => []).add(e);
    }
    final days = byDay.entries.map((e) {
      e.value.sort((a, b) => (a.time ?? '99').compareTo(b.time ?? '99'));
      return CalendarDay(e.key, e.value);
    }).toList()..sort((a, b) => a.date.compareTo(b.date));
    return days;
  }
}

class FeedItem {
  final String symbol;
  final String name;
  final String period;
  final double? revenue;
  final double? pat;
  final double? revenueYoY;
  final double? patYoY;
  final DateTime? announcedAt;
  final double? reaction;

  /// Badges like "Record revenue", "Margin up 140 bps".
  final List<String> story;

  /// Results vs management's guided sales growth, e.g. "Ahead of 20% guidance".
  final String? vsGuidance;

  const FeedItem({
    required this.symbol,
    required this.name,
    required this.period,
    this.revenue,
    this.pat,
    this.revenueYoY,
    this.patYoY,
    this.announcedAt,
    this.reaction,
    this.story = const [],
    this.vsGuidance,
  });

  factory FeedItem.fromMap(Map<String, dynamic> m) => FeedItem(
    symbol: m['symbol'] as String,
    name: m['name'] as String? ?? m['symbol'] as String,
    period: m['period'] as String? ?? '',
    revenue: _d(m['revenue']),
    pat: _d(m['pat']),
    revenueYoY: _d(m['revenueYoY']),
    patYoY: _d(m['patYoY']),
    reaction: _d(m['reaction']),
    story: [
      if (_vsGuidance(m['vsGuidance']) case final v?) v,
      ..._strings(m['story']),
    ],
    vsGuidance: _vsGuidance(m['vsGuidance']),
    announcedAt: m['announcedAt'] == null
        ? null
        : DateTime.tryParse(m['announcedAt'] as String),
  );
}

String? _vsGuidance(Object? v) {
  if (v is! Map || v['guided'] == null) return null;
  final label = switch (v['label']) {
    'ahead of' => 'Ahead of',
    'behind' => 'Behind',
    _ => 'In line with',
  };
  return '$label ${(v['guided'] as num).toStringAsFixed(0)}% guidance';
}

/// A company announcement filed on NSE, or a media headline.
class NewsItem {
  final DateTime date;
  final String title;
  final String? text;
  final String? url;

  /// "NSE" for exchange filings, otherwise the publisher.
  final String source;

  /// Red-flag label (e.g. "Auditor resigned") and severity, for filings.
  final String? flag;
  final String? severity;

  const NewsItem({
    required this.date,
    required this.title,
    this.text,
    this.url,
    required this.source,
    this.flag,
    this.severity,
  });

  factory NewsItem.fromMap(Map<String, dynamic> m) => NewsItem(
    date: DateTime.tryParse(m['date'] as String? ?? '') ?? DateTime(2000),
    title: m['title'] as String? ?? '',
    text: m['text'] as String?,
    url: m['url'] as String?,
    source: 'NSE',
    flag: m['flag'] as String?,
    severity: m['severity'] as String?,
  );
}

/// Valuation and quality ratios for one stock (screener/{n} docs).
/// TTM = trailing twelve months. Null when not meaningful (e.g. P/E for a
/// loss-making company, debt ratios for banks).
/// One quarter's figures in a screener row.
class QuarterStat {
  final String period;
  final double? revenue, profit, revYoy, profitYoy, revQoq, profitQoq;
  final double? ebitdaMargin, netMargin;
  const QuarterStat(
    this.period, {
    this.revenue,
    this.profit,
    this.revYoy,
    this.profitYoy,
    this.revQoq,
    this.profitQoq,
    this.ebitdaMargin,
    this.netMargin,
  });

  factory QuarterStat.fromMap(Map<String, dynamic> m) => QuarterStat(
    m['q'] as String,
    revenue: _d(m['r']),
    profit: _d(m['p']),
    revYoy: _d(m['rg']),
    profitYoy: _d(m['pg']),
    revQoq: _d(m['rq']),
    profitQoq: _d(m['pq']),
    ebitdaMargin: _d(m['em']),
    netMargin: _d(m['nm']),
  );
}

/// "Q2FY27" -> "Q2 FY27"
String periodLabel(String p) =>
    p.startsWith('Q') && p.length > 2 && !p.contains(' ')
    ? '${p.substring(0, 2)} ${p.substring(2)}'
    : p;

/// Sort key for "QnFYyy" labels (newest = largest).
int periodOrder(String p) {
  final m = RegExp(r'Q(\d)\s*FY(\d{2})').firstMatch(p);
  return m == null ? 0 : int.parse(m[2]!) * 10 + int.parse(m[1]!);
}

class StockMetrics {
  final String symbol;
  final String? period;

  /// Trading day of the closing price used (YYYY-MM-DD).
  final String? asOf;
  final double? price;
  final double? marketCap; // ₹ Cr
  final double? pe;
  final double? peg;
  final double? pb;
  final double? roe;
  final double? roce;
  final double? debtEquity;
  final double? evEbitda;
  final double? bookValue;
  final double? epsTtm;
  final double? revenueTtm;
  final double? profitTtm;
  final double? revGrowth; // latest quarter YoY %
  final double? profitGrowth;
  final double? revGrowthTtm;
  final double? profitGrowthTtm;
  final double? ebitdaMargin; // TTM %
  final double? netMargin;
  final double? dividendYield;
  final double? dividendPerShare;

  /// From the latest concall: guided revenue / profit growth and EBITDA
  /// margin (%), guidance change (1 raised, 0 maintained, -1 cut), tone
  /// (1 positive, 0 neutral, -1 cautious), guidance hit rate (%), and
  /// days since that call.
  final double? guidedRevGrowth, guidedPatGrowth, guidedMargin;
  final double? guidanceDir, callTone, credibility, daysSinceCall;

  /// Last 4 quarters (newest first) and the quarter the quarterly metrics
  /// below refer to (the latest unless the screener picked another).
  final List<QuarterStat> quarters;

  /// Full financial years (e.g. FY26), newest first.
  final List<QuarterStat> years;
  final QuarterStat? quarter;
  final bool isBank;

  /// Growth signals: sales / profit CAGR % over [cagrYears] years,
  /// quarters with YoY profit growth out of [checkedQuarters], sales growth
  /// acceleration (pp), EBITDA margin change (pp), operating leverage,
  /// 1-year promoter / FII+DII holding change (pp), promoter pledge %,
  /// P/E ÷ guided profit growth, and the sector's median TTM growth.
  final double? revCagr, profitCagr, cagrYears, growthQuarters, checkedQuarters;
  final double? salesAccel, marginTrend, opLeverage, assetsVsEbitda;
  final double? promoterChange, instChange, pledge, forwardPeg;
  final double? sectorRevGrowth, sectorProfitGrowth;

  /// Price signals (2 years of daily closes, split-adjusted): returns over
  /// 1/3/6/12 months (%), % below the 52-week high (≤ 0) and above the low,
  /// 6/12-month return vs the market median (pts), annual volatility (%),
  /// median daily traded value (₹ Cr).
  final double? ret1m, ret3m, ret6m, ret12m, from52wHigh, from52wLow;
  final double? relStrength6m, relStrength12m, volatility, liquidity;

  /// From the latest concall: order book ÷ yearly revenue, planned capex as
  /// % of fixed assets, capacity being added (%), and the growth a stated
  /// revenue / growth target implies (% a year).
  final double? orderBookCover, capexToAssets, capacityAdd, targetGrowth;

  /// Machine-learning outlook: percentile 0-100 of the model's expected
  /// 6-month relative return.
  final double? mlOutlook;

  /// Model's chance (%) that the stock lands in the top 10% over 12 months,
  /// and its top reasons as codes like "rgt+,hi52+,ag-".
  final double? mlTop10Chance;
  final String? mlWhy;

  /// Model's chance (%) of doubling within 2 years (only once that target
  /// passed its own out-of-sample test).
  final double? mlDoubleChance;

  /// Multibagger Potential 0-100 (rules: growth, compounding, smart money,
  /// under-discovered, price, management) for stocks passing safety gates;
  /// its six parts.
  final double? multibagger;

  /// Listed on the NSE SME platform.
  final bool sme;
  final List<int?> multibaggerParts;

  /// Red flags: cash conversion (x), change in receivable / inventory days,
  /// 3-year dilution %, pledge change (pts), high-severity events in 2
  /// years, flags tripped and their codes.
  final double? cashConversion, receivableDaysChange, inventoryDaysChange;
  final double? dilution3y, pledgeChange, eventFlags, redFlagCount;
  final String? redFlagCodes;

  /// Compounding engine: incremental ROCE %, capex / operating cash flow %,
  /// consecutive years of sales growth.
  final double? incrementalRoce, reinvestment, growthYears;

  /// Under-discovered: FII + DII holding %, analyst/earnings calls in 12 months.
  final double? institutional, calls12m;

  /// Management: % of last call's promises kept, tone vs previous calls.
  final double? promiseKept, toneTrend;

  /// Smart money (% of market cap unless noted): promoter open-market net
  /// buying (12m), other insiders' net buys (count), institutions' bulk/
  /// block net buying (6m), well-known investors' net buying (12m) and
  /// how many of them bought.
  final double? promoterBuying,
      insiderBuys,
      institutionBuying,
      starBuying,
      starBuyers;

  /// Sector Potential of this stock's sector (0-100) and its label
  /// (Tailwind / Neutral / Headwind).
  final double? sectorScore;
  final String? sectorLabel;

  /// Health status for stocks you follow: strong / improving / steady /
  /// weakening / redflag / broken, with short reasons; Growth Score change
  /// over about a month; profit jump from a tiny base; possible cycle peak.
  final String? health;
  final List<String> healthWhy;
  final double? growthScoreChange;
  final bool lowBase, cyclePeak;

  /// Commodity- or cycle-driven business (steel, sugar, cement, yarn...):
  /// kept out of Multibagger Picks.
  final bool cyclicalBusiness;

  /// Results surprise: standardised unexpected earnings, quarters of profit
  /// growth speeding up (0-2), price move on results day (%); order-book
  /// growth since the previous call (%).
  final double? sue, earningsAccel, resultsReaction, orderBookGrowth;

  /// Entry zone (good / fair / stretched / below), % above the 200-day
  /// average, sector median P/E; conviction (high / medium / speculative)
  /// with a suggested position size; months in the monthly picks and since.
  final String? entryZone, conviction, sizeHint, picksSince;
  final double? above200, sectorPe, picksMonths;

  /// Calls in a row that raised guidance; latest quarter's sales growth minus
  /// the growth management guided (points); P/E on next year's guided
  /// earnings; management score 0-100 (recent call only).
  final double? guidanceRaises, deliveryGap, forwardPe, managementScore;

  /// Picker checks this stock fails (empty: the picker would buy it today).
  final List<String> failedChecks;

  /// Growth Score 0-100 and its six pillars (momentum, quality, outlook,
  /// track record, sector, ownership); a pillar is null without data.
  final double? growthScore;
  final List<int?> growthPillars;

  /// Share of checked quarters with YoY profit growth (%).
  double? get growthConsistency =>
      checkedQuarters == null || checkedQuarters == 0 || growthQuarters == null
      ? null
      : growthQuarters! / checkedQuarters! * 100;

  double? get revGrowthQoq => quarter?.revQoq;
  double? get profitGrowthQoq => quarter?.profitQoq;
  double? get qtrEbitdaMargin => quarter?.ebitdaMargin;
  double? get qtrNetMargin => quarter?.netMargin;
  double? get qtrRevenue => quarter?.revenue;
  double? get qtrProfit => quarter?.profit;

  /// The same stock with quarterly metrics taken from [period], or null if
  /// that quarter isn't reported yet.
  StockMetrics? atQuarter(String period) {
    final q = [
      ...quarters,
      ...years,
    ].where((x) => x.period == period).firstOrNull;
    if (q == null) return null;
    return StockMetrics(
      symbol: symbol,
      period: q.period,
      asOf: asOf,
      price: price,
      marketCap: marketCap,
      pe: pe,
      peg: peg,
      pb: pb,
      roe: roe,
      roce: roce,
      debtEquity: debtEquity,
      evEbitda: evEbitda,
      bookValue: bookValue,
      epsTtm: epsTtm,
      revenueTtm: revenueTtm,
      profitTtm: profitTtm,
      revGrowth: q.revYoy,
      profitGrowth: q.profitYoy,
      revGrowthTtm: revGrowthTtm,
      profitGrowthTtm: profitGrowthTtm,
      ebitdaMargin: ebitdaMargin,
      netMargin: netMargin,
      dividendYield: dividendYield,
      dividendPerShare: dividendPerShare,
      guidedRevGrowth: guidedRevGrowth,
      guidedPatGrowth: guidedPatGrowth,
      guidedMargin: guidedMargin,
      guidanceDir: guidanceDir,
      callTone: callTone,
      credibility: credibility,
      daysSinceCall: daysSinceCall,
      quarters: quarters,
      years: years,
      quarter: q,
      isBank: isBank,
    );
  }

  const StockMetrics({
    required this.symbol,
    this.period,
    this.asOf,
    this.price,
    this.marketCap,
    this.pe,
    this.peg,
    this.pb,
    this.roe,
    this.roce,
    this.debtEquity,
    this.evEbitda,
    this.bookValue,
    this.epsTtm,
    this.revenueTtm,
    this.profitTtm,
    this.revGrowth,
    this.profitGrowth,
    this.revGrowthTtm,
    this.profitGrowthTtm,
    this.ebitdaMargin,
    this.netMargin,
    this.dividendYield,
    this.dividendPerShare,
    this.guidedRevGrowth,
    this.guidedPatGrowth,
    this.guidedMargin,
    this.guidanceDir,
    this.callTone,
    this.credibility,
    this.daysSinceCall,
    this.quarters = const [],
    this.years = const [],
    this.quarter,
    this.isBank = false,
    this.revCagr,
    this.profitCagr,
    this.cagrYears,
    this.growthQuarters,
    this.checkedQuarters,
    this.salesAccel,
    this.marginTrend,
    this.opLeverage,
    this.assetsVsEbitda,
    this.promoterChange,
    this.instChange,
    this.pledge,
    this.forwardPeg,
    this.sectorRevGrowth,
    this.sectorProfitGrowth,
    this.ret1m,
    this.ret3m,
    this.ret6m,
    this.ret12m,
    this.from52wHigh,
    this.from52wLow,
    this.relStrength6m,
    this.relStrength12m,
    this.volatility,
    this.liquidity,
    this.orderBookCover,
    this.capexToAssets,
    this.capacityAdd,
    this.targetGrowth,
    this.mlOutlook,
    this.mlTop10Chance,
    this.mlWhy,
    this.mlDoubleChance,
    this.multibagger,
    this.multibaggerParts = const [],
    this.sme = false,
    this.cashConversion,
    this.receivableDaysChange,
    this.inventoryDaysChange,
    this.dilution3y,
    this.pledgeChange,
    this.eventFlags,
    this.redFlagCount,
    this.redFlagCodes,
    this.incrementalRoce,
    this.reinvestment,
    this.growthYears,
    this.institutional,
    this.calls12m,
    this.promiseKept,
    this.toneTrend,
    this.promoterBuying,
    this.insiderBuys,
    this.institutionBuying,
    this.starBuying,
    this.starBuyers,
    this.sectorScore,
    this.sectorLabel,
    this.health,
    this.healthWhy = const [],
    this.growthScoreChange,
    this.lowBase = false,
    this.cyclePeak = false,
    this.cyclicalBusiness = false,
    this.sue,
    this.earningsAccel,
    this.resultsReaction,
    this.orderBookGrowth,
    this.entryZone,
    this.conviction,
    this.guidanceRaises,
    this.deliveryGap,
    this.forwardPe,
    this.managementScore,
    this.failedChecks = const [],
    this.sizeHint,
    this.picksSince,
    this.above200,
    this.sectorPe,
    this.picksMonths,
    this.growthScore,
    this.growthPillars = const [],
  });

  factory StockMetrics.fromMap(Map<String, dynamic> m, {String? asOf}) {
    final qs = [
      for (final e in (m['qs'] as List? ?? const []))
        QuarterStat.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
    return StockMetrics(
      quarters: qs,
      years: [
        for (final e in (m['fy'] as List? ?? const []))
          QuarterStat.fromMap(Map<String, dynamic>.from(e as Map)),
      ],
      quarter: qs.firstOrNull,
      symbol: m['s'] as String,
      period: m['q'] as String?,
      asOf: asOf,
      price: _d(m['p']),
      marketCap: _d(m['mc']),
      pe: _d(m['pe']),
      peg: _d(m['peg']),
      pb: _d(m['pb']),
      roe: _d(m['roe']),
      roce: _d(m['roce']),
      debtEquity: _d(m['de']),
      evEbitda: _d(m['ev']),
      bookValue: _d(m['bv']),
      epsTtm: _d(m['eps']),
      revenueTtm: _d(m['rev']),
      profitTtm: _d(m['pat']),
      revGrowth: _d(m['rg']),
      profitGrowth: _d(m['pg']),
      revGrowthTtm: _d(m['rgt']),
      profitGrowthTtm: _d(m['pgt']),
      ebitdaMargin: _d(m['ebm']),
      netMargin: _d(m['npm']),
      dividendYield: _d(m['dy']),
      dividendPerShare: _d(m['dps']),
      guidedRevGrowth: _d(m['gr']),
      guidedPatGrowth: _d(m['gp']),
      guidedMargin: _d(m['gm']),
      guidanceDir: _d(m['gd']),
      callTone: _d(m['tn']),
      credibility: _d(m['cr']),
      daysSinceCall: _d(m['lc']),
      isBank: m['bank'] as bool? ?? false,
      revCagr: _d(m['r3']),
      profitCagr: _d(m['p3']),
      cagrYears: _d(m['cy']),
      growthQuarters: _d(m['cs']),
      checkedQuarters: _d(m['cn']),
      salesAccel: _d(m['ac']),
      marginTrend: _d(m['mt']),
      opLeverage: _d(m['ol']),
      assetsVsEbitda: _d(m['ag']),
      promoterChange: _d(m['ph']),
      instChange: _d(m['ih']),
      pledge: _d(m['pl']),
      forwardPeg: _d(m['fpeg']),
      sectorRevGrowth: _d(m['sg']),
      sectorProfitGrowth: _d(m['sp']),
      ret1m: _d(m['m1']),
      ret3m: _d(m['m3']),
      ret6m: _d(m['m6']),
      ret12m: _d(m['m12']),
      from52wHigh: _d(m['hi52']),
      from52wLow: _d(m['lo52']),
      relStrength6m: _d(m['rs6']),
      relStrength12m: _d(m['rs12']),
      volatility: _d(m['vol']),
      liquidity: _d(m['liq']),
      orderBookCover: _d(m['ob']),
      capexToAssets: _d(m['cx']),
      capacityAdd: _d(m['ce']),
      targetGrowth: _d(m['tg']),
      mlOutlook: _d(m['ml']),
      mlTop10Chance: _d(m['p10']),
      mlWhy: m['why'] as String?,
      mlDoubleChance: _d(m['p2x']),
      multibagger: _d(m['mb']),
      sme: m['sme'] == 1 || m['sme'] == true,
      multibaggerParts: [
        for (final v in (m['mbx'] as List? ?? const [])) (v as num?)?.round(),
      ],
      cashConversion: _d(m['cc']),
      receivableDaysChange: _d(m['rdd']),
      inventoryDaysChange: _d(m['idd']),
      dilution3y: _d(m['dil3']),
      pledgeChange: _d(m['pld']),
      eventFlags: _d(m['evf']),
      redFlagCount: _d(m['rf']),
      redFlagCodes: m['rfl'] as String?,
      incrementalRoce: _d(m['iroce']),
      reinvestment: _d(m['reinv']),
      growthYears: _d(m['gyrs']),
      institutional: _d(m['inst']),
      calls12m: _d(m['calls12']),
      promiseKept: _d(m['promise']),
      toneTrend: _d(m['toneTrend']),
      promoterBuying: _d(m['pb12']),
      insiderBuys: _d(m['ib12']),
      institutionBuying: _d(m['inst6']),
      starBuying: _d(m['star12']),
      starBuyers: _d(m['nstar']),
      sectorScore: _d(m['secs']),
      sectorLabel: m['secl'] as String?,
      health: m['hs'] as String?,
      healthWhy: [
        for (final w in (m['hsw'] as List? ?? const [])) w.toString(),
      ],
      growthScoreChange: _d(m['gsd']),
      lowBase: m['lb'] == 1,
      cyclePeak: m['cyc'] == 1,
      cyclicalBusiness: m['cyl'] == 1,
      sue: _d(m['sue']),
      earningsAccel: _d(m['eacc']),
      resultsReaction: _d(m['rx']),
      orderBookGrowth: _d(m['obg']),
      entryZone: m['ez'] as String?,
      conviction: m['cv'] as String?,
      guidanceRaises: _d(m['gup']),
      deliveryGap: _d(m['gdel']),
      forwardPe: _d(m['fpe']),
      managementScore: _d(m['mgp']),
      failedChecks: [
        for (final c in ((m['pcf'] as String?) ?? '').split(','))
          if (c.isNotEmpty) c,
      ],
      sizeHint: m['size'] as String?,
      picksSince: m['pkf'] as String?,
      above200: _d(m['ext200']),
      sectorPe: _d(m['spe']),
      picksMonths: _d(m['pkm']),
      growthScore: _d(m['gs']),
      growthPillars: [
        for (final v in (m['gx'] as List? ?? const [])) (v as num?)?.round(),
      ],
    );
  }
}

/// One metric that can be shown, filtered, sorted and compared.
class MetricDef {
  final String key;
  final String label;
  final String short;
  final double? Function(StockMetrics) get;

  /// '%', 'x', '₹', 'Cr', 'dir' (raised/maintained/cut), 'tone', 'days'
  final String unit;

  /// For "best" highlighting in Compare: true if higher is better.
  final bool higherIsBetter;
  final String help;

  const MetricDef(
    this.key,
    this.label,
    this.short,
    this.get,
    this.unit, {
    this.higherIsBetter = true,
    this.help = '',
  });
}

final List<MetricDef> metricDefs = [
  MetricDef(
    'gs',
    'Growth Score',
    'Growth',
    (m) => m.growthScore,
    'score',
    help:
        'Combines business momentum, quality, management outlook, guidance '
        'track record, sector growth and ownership trend into one 0-100 '
        'score. A summary of facts, not a prediction or advice.',
  ),
  MetricDef(
    'mc',
    'Market cap',
    'M.Cap',
    (m) => m.marketCap,
    'Cr',
    help: 'Share price × shares outstanding.',
  ),
  MetricDef(
    'p',
    'Price',
    'Price',
    (m) => m.price,
    '₹',
    help: 'Last NSE closing price.',
  ),
  MetricDef(
    'pe',
    'P/E',
    'P/E',
    (m) => m.pe,
    'x',
    higherIsBetter: false,
    help: 'Price ÷ earnings per share over the last 12 months.',
  ),
  MetricDef(
    'peg',
    'PEG',
    'PEG',
    (m) => m.peg,
    'x',
    higherIsBetter: false,
    help: 'P/E ÷ yearly EPS growth %. Below 1 can mean growth is cheap.',
  ),
  MetricDef(
    'pb',
    'P/B',
    'P/B',
    (m) => m.pb,
    'x',
    higherIsBetter: false,
    help: 'Market cap ÷ shareholders\' equity (book value).',
  ),
  MetricDef(
    'ev',
    'EV/EBITDA',
    'EV/EBITDA',
    (m) => m.evEbitda,
    'x',
    higherIsBetter: false,
    help: '(Market cap + debt − cash) ÷ EBITDA over 12 months.',
  ),
  MetricDef(
    'roe',
    'ROE',
    'ROE',
    (m) => m.roe,
    '%',
    help: 'Profit over 12 months ÷ shareholders\' equity.',
  ),
  MetricDef(
    'roce',
    'ROCE',
    'ROCE',
    (m) => m.roce,
    '%',
    help: 'Operating profit (EBIT) ÷ capital employed (equity + debt).',
  ),
  MetricDef(
    'de',
    'Debt / equity',
    'D/E',
    (m) => m.debtEquity,
    'x',
    higherIsBetter: false,
    help: 'Borrowings ÷ shareholders\' equity.',
  ),
  MetricDef(
    'rg',
    'Revenue growth (qtr YoY)',
    'Rev gr.',
    (m) => m.revGrowth,
    '%',
    help: 'Latest quarter revenue vs same quarter last year.',
  ),
  MetricDef(
    'pg',
    'Profit growth (qtr YoY)',
    'Profit gr.',
    (m) => m.profitGrowth,
    '%',
    help: 'Latest quarter profit vs same quarter last year.',
  ),
  MetricDef(
    'rq',
    'Revenue growth (QoQ)',
    'Rev QoQ',
    (m) => m.revGrowthQoq,
    '%',
    help: 'Quarter revenue vs the quarter just before.',
  ),
  MetricDef(
    'pq',
    'Profit growth (QoQ)',
    'Profit QoQ',
    (m) => m.profitGrowthQoq,
    '%',
    help: 'Quarter profit vs the quarter just before.',
  ),
  MetricDef(
    'qem',
    'EBITDA margin (quarter)',
    'Qtr EBITDA %',
    (m) => m.qtrEbitdaMargin,
    '%',
    help: 'EBITDA ÷ revenue for the quarter.',
  ),
  MetricDef(
    'qnm',
    'Net margin (quarter)',
    'Qtr net %',
    (m) => m.qtrNetMargin,
    '%',
    help: 'Profit ÷ revenue for the quarter.',
  ),
  MetricDef(
    'qr',
    'Revenue (quarter)',
    'Qtr revenue',
    (m) => m.qtrRevenue,
    'Cr',
    help: 'Revenue for the quarter.',
  ),
  MetricDef(
    'qp',
    'Net profit (quarter)',
    'Qtr profit',
    (m) => m.qtrProfit,
    'Cr',
    help: 'Profit to shareholders for the quarter.',
  ),
  MetricDef(
    'rgt',
    'Revenue growth (TTM)',
    'Rev gr. TTM',
    (m) => m.revGrowthTtm,
    '%',
    help: 'Last 12 months revenue vs the 12 months before.',
  ),
  MetricDef(
    'pgt',
    'Profit growth (TTM)',
    'Profit gr. TTM',
    (m) => m.profitGrowthTtm,
    '%',
    help: 'Last 12 months profit vs the 12 months before.',
  ),
  MetricDef(
    'ebm',
    'EBITDA margin (TTM)',
    'EBITDA %',
    (m) => m.ebitdaMargin,
    '%',
    help: 'EBITDA ÷ revenue over the last 12 months.',
  ),
  MetricDef(
    'npm',
    'Net margin (TTM)',
    'Net %',
    (m) => m.netMargin,
    '%',
    help: 'Profit ÷ revenue over the last 12 months.',
  ),
  MetricDef(
    'dy',
    'Dividend yield',
    'Div. yield',
    (m) => m.dividendYield,
    '%',
    help: 'Dividends per share paid in the last 12 months ÷ last close price.',
  ),
  MetricDef(
    'gr',
    'Guided revenue growth',
    'Guided rev gr.',
    (m) => m.guidedRevGrowth,
    '%',
    help: 'Revenue growth management guided for in the latest concall.',
  ),
  MetricDef(
    'gp',
    'Guided profit growth',
    'Guided profit gr.',
    (m) => m.guidedPatGrowth,
    '%',
    help: 'Profit growth management guided for in the latest concall.',
  ),
  MetricDef(
    'gm',
    'Guided EBITDA margin',
    'Guided margin',
    (m) => m.guidedMargin,
    '%',
    help: 'EBITDA margin management guided for in the latest concall.',
  ),
  MetricDef(
    'gd',
    'Guidance change',
    'Guidance',
    (m) => m.guidanceDir,
    'dir',
    help:
        'Did management raise, maintain or cut guidance vs the previous call?',
  ),
  MetricDef(
    'tn',
    'Concall tone',
    'Tone',
    (m) => m.callTone,
    'tone',
    help:
        'Management tone in the latest concall: positive, neutral or cautious.',
  ),
  MetricDef(
    'cr',
    'Guidance hit rate',
    'Hit rate',
    (m) => m.credibility,
    '%',
    help: 'Share of past guidance targets the company actually met.',
  ),
  MetricDef(
    'lc',
    'Days since last concall',
    'Last call',
    (m) => m.daysSinceCall,
    'days',
    higherIsBetter: false,
    help: 'How many days ago the latest earnings or analyst call happened.',
  ),
  MetricDef(
    'eps',
    'EPS (TTM)',
    'EPS',
    (m) => m.epsTtm,
    '₹',
    help: 'Earnings per share over the last 12 months.',
  ),
  MetricDef(
    'bv',
    'Book value / share',
    'BV',
    (m) => m.bookValue,
    '₹',
    help: 'Shareholders\' equity ÷ shares outstanding.',
  ),
  MetricDef(
    'rev',
    'Revenue (TTM)',
    'Revenue',
    (m) => m.revenueTtm,
    'Cr',
    help: 'Revenue over the last 12 months.',
  ),
  MetricDef(
    'pat',
    'Net profit (TTM)',
    'Profit',
    (m) => m.profitTtm,
    'Cr',
    help: 'Profit to shareholders over the last 12 months.',
  ),
  ..._growthDefs,
];

final List<MetricDef> _growthDefs = [
  MetricDef(
    'mb',
    'Multibagger Potential',
    'MB',
    (m) => m.multibagger,
    'score',
    help:
        '0-100 shortlist score led by what management says about the future '
        '(guidance, confidence, track record, order book) plus growth, '
        'price strength and sector; the sector\'s quarter winner ranks first. Only for good businesses (return on '
        'capital 10%+, healthy margins) growing fast (sales 25%+ and profit 10%+ a year, '
        'and in at least 2 of the last 4 quarters) without one-off gains. Silence from '
        'management ranks lower; a negative view excludes. Recent IPOs are judged on '
        'their quarters since listing. Not advice.',
  ),
  MetricDef(
    'p2x',
    'ML chance of doubling (2y)',
    '2x chance',
    (m) => m.mlDoubleChance,
    '%',
    help:
        'Model estimate of the chance the stock doubles within 2 years. '
        'Shown only after this target passed its own out-of-sample test.',
  ),
  MetricDef(
    'sue',
    'Earnings surprise (SUE)',
    'Surprise',
    (m) => m.sue,
    'x',
    help:
        'This quarter\'s EPS change vs a year ago, measured against how much '
        'it usually varies. Above 2 is a big beat; studies find such stocks '
        'often keep drifting up after results.',
  ),
  MetricDef(
    'obg',
    'Order book growth',
    'Order book Δ',
    (m) => m.orderBookGrowth,
    '%',
    help: 'Change in the order book since the previous concall.',
  ),
  MetricDef(
    'rf',
    'Red flags',
    'Red flags',
    (m) => m.redFlagCount,
    'x',
    higherIsBetter: false,
    help:
        'Warning signs tripped: weak cash conversion, customers paying '
        'slower, inventory piling up, heavy share dilution, rising pledge, '
        'or serious events (auditor exit, default, fraud) in 2 years.',
  ),
  MetricDef(
    'iroce',
    'Incremental ROCE (3y)',
    'Incr. ROCE',
    (m) => m.incrementalRoce,
    '%',
    help:
        'Extra operating profit earned on each extra rupee invested over ~3 '
        'years. High = new investments earn well (a compounding engine).',
  ),
  MetricDef(
    'cc',
    'Cash conversion',
    'Cash conv.',
    (m) => m.cashConversion,
    'x',
    help:
        'Operating cash flow ÷ net profit over 2 years. Below 0.5 means '
        'profits are not turning into cash.',
  ),
  MetricDef(
    'pb12',
    'Promoter buying (1y)',
    'Promoter buy',
    (m) => m.promoterBuying,
    '%',
    help:
        'Promoters\' net open-market buying over 12 months, as % of market cap.',
  ),
  MetricDef(
    'star12',
    'Well-known investor buying',
    'Star buys',
    (m) => m.starBuying,
    '%',
    help:
        'Net bulk/block-deal buying by well-known investors over 12 months, '
        'as % of market cap.',
  ),
  MetricDef(
    'inst',
    'FII + DII holding',
    'Institutions',
    (m) => m.institutional,
    '%',
    help: 'Foreign + domestic institutional holding. Low = less discovered.',
  ),
  MetricDef(
    'ml',
    'ML outlook',
    'ML',
    (m) => m.mlOutlook,
    'score',
    help:
        'A machine-learning model trained on up to 8 years of NSE results, '
        'prices and shareholding. 0-100: how this stock ranks on the '
        'model\'s expected 12-month return vs all others. Shown only after '
        'it beat the Growth Score in out-of-sample tests. A statistical '
        'estimate, often wrong for single stocks; not advice.',
  ),
  MetricDef(
    'm3',
    'Return (3 months)',
    '3M',
    (m) => m.ret3m,
    '%',
    help: 'Share price change over 3 months (adjusted for splits/bonuses).',
  ),
  MetricDef(
    'm6',
    'Return (6 months)',
    '6M',
    (m) => m.ret6m,
    '%',
    help: 'Share price change over 6 months (adjusted for splits/bonuses).',
  ),
  MetricDef(
    'm12',
    'Return (1 year)',
    '1Y',
    (m) => m.ret12m,
    '%',
    help: 'Share price change over 1 year (adjusted for splits/bonuses).',
  ),
  MetricDef(
    'rs12',
    'Relative strength (1 year)',
    'RS 1Y',
    (m) => m.relStrength12m,
    'pp',
    help: '1-year return minus the median stock\'s 1-year return.',
  ),
  MetricDef(
    'hi52',
    'From 52-week high',
    'vs 52W high',
    (m) => m.from52wHigh,
    '%',
    help: 'How far the price is below its 52-week high (0 = at the high).',
  ),
  MetricDef(
    'lo52',
    'Above 52-week low',
    'vs 52W low',
    (m) => m.from52wLow,
    '%',
    help: 'How far the price is above its 52-week low.',
  ),
  MetricDef(
    'vol',
    'Volatility',
    'Volatility',
    (m) => m.volatility,
    '%',
    higherIsBetter: false,
    help: 'Yearly swing of daily price moves. Higher = bumpier ride.',
  ),
  MetricDef(
    'liq',
    'Daily traded value',
    'Liquidity',
    (m) => m.liquidity,
    'Cr',
    help:
        'Median value traded per day over 3 months. Under ₹1 Cr can be hard '
        'to buy or sell without moving the price.',
  ),
  MetricDef(
    'ob',
    'Order book cover',
    'Order book',
    (m) => m.orderBookCover,
    'x',
    help: 'Order book ÷ last 12 months\' revenue: years of work in hand.',
  ),
  MetricDef(
    'ce',
    'Capacity being added',
    'Capacity +',
    (m) => m.capacityAdd,
    '%',
    help: 'Capacity expansion announced in the latest concall, % of current.',
  ),
  MetricDef(
    'cx',
    'Planned capex vs fixed assets',
    'Capex plan',
    (m) => m.capexToAssets,
    '%',
    help: 'Planned capex from the latest concall as % of current fixed assets.',
  ),
  MetricDef(
    'tg',
    'Management target growth',
    'Target growth',
    (m) => m.targetGrowth,
    '%',
    help:
        'Yearly growth implied by a revenue target or multi-year growth '
        'target given in the latest concall.',
  ),
  MetricDef(
    'r3',
    'Sales growth (CAGR)',
    'Sales CAGR',
    (m) => m.revCagr,
    '%',
    help:
        'Average yearly sales growth over the last 3 years (2 if less history).',
  ),
  MetricDef(
    'p3',
    'Profit growth (CAGR)',
    'Profit CAGR',
    (m) => m.profitCagr,
    '%',
    help:
        'Average yearly profit growth over the last 3 years (2 if less history).',
  ),
  MetricDef(
    'cs',
    'Growth consistency',
    'Consistency',
    (m) => m.growthConsistency,
    '%',
    help: 'Share of the last 8 quarters in which profit grew year on year.',
  ),
  MetricDef(
    'ac',
    'Sales growth acceleration',
    'Acceleration',
    (m) => m.salesAccel,
    'pp',
    help:
        'Latest quarter\'s sales growth minus the last 12 months\' growth. '
        'Positive means growth is speeding up.',
  ),
  MetricDef(
    'mt',
    'Margin trend',
    'Margin trend',
    (m) => m.marginTrend,
    'pp',
    help: 'Change in EBITDA margin over the last 12 months vs the year before.',
  ),
  MetricDef(
    'ol',
    'Operating leverage',
    'Op. leverage',
    (m) => m.opLeverage,
    'x',
    help:
        'Profit growth ÷ sales growth (last 12 months). Above 1 means profit '
        'is growing faster than sales.',
  ),
  MetricDef(
    'ag',
    'Assets vs EBITDA growth',
    'Assets vs EBITDA',
    (m) => m.assetsVsEbitda,
    'pp',
    higherIsBetter: false,
    help:
        'Total-asset growth minus EBITDA growth over a year. Well above 0 '
        'means money is being spent faster than it earns: a warning sign '
        'in studies of multibagger stocks.',
  ),
  MetricDef(
    'fpe',
    'Forward P/E (guided)',
    'Fwd P/E',
    (m) => m.forwardPe,
    'x',
    higherIsBetter: false,
    help:
        'Price ÷ next year\'s earnings if the company delivers the growth management guided. '
        'Lets a fast grower on a high P/E look as cheap or dear as it really is.',
  ),
  MetricDef(
    'fpeg',
    'PEG on guided growth',
    'Fwd PEG',
    (m) => m.forwardPeg,
    'x',
    higherIsBetter: false,
    help:
        'P/E ÷ profit growth management guided for. Below 1 is often seen as cheap for the growth.',
  ),
  MetricDef(
    'ph',
    'Promoter holding change (1y)',
    'Promoter Δ',
    (m) => m.promoterChange,
    'pp',
    help: 'Change in promoter holding over about a year, in percentage points.',
  ),
  MetricDef(
    'ih',
    'FII + DII holding change (1y)',
    'Institutions Δ',
    (m) => m.instChange,
    'pp',
    help:
        'Change in foreign + domestic institutional holding over about a year.',
  ),
  MetricDef(
    'pl',
    'Promoter pledge',
    'Pledge',
    (m) => m.pledge,
    '%',
    higherIsBetter: false,
    help: 'Share of promoter shares pledged. High pledging is a risk.',
  ),
  MetricDef(
    'sg',
    'Sector sales growth',
    'Sector growth',
    (m) => m.sectorRevGrowth,
    '%',
    help:
        'Median sales growth (last 12 months) of companies in the same sector.',
  ),
];

MetricDef metricDef(String key) => metricDefs.firstWhere((d) => d.key == key);

class HoldingPoint {
  final DateTime date;
  final double? promoter, fii, dii, mf, insurance, retail, others, pledge;
  const HoldingPoint({
    required this.date,
    this.promoter,
    this.fii,
    this.dii,
    this.mf,
    this.insurance,
    this.retail,
    this.others,
    this.pledge,
  });

  factory HoldingPoint.fromMap(Map<String, dynamic> m) {
    // Guard against percentages stored ×100 by an older pipeline version.
    final scale = (_d(m['promoter']) ?? 0) > 100 || (_d(m['public']) ?? 0) > 100
        ? 100.0
        : 1.0;
    double? p(String k) => _d(m[k]) == null ? null : _d(m[k])! / scale;
    return HoldingPoint(
      date: DateTime.parse(m['date'] as String),
      promoter: p('promoter'),
      fii: p('fii'),
      dii: p('dii'),
      mf: p('mf'),
      insurance: p('insurance'),
      retail: p('retail'),
      others: p('others'),
      pledge: _d(m['pledge']),
    );
  }

  String get label {
    const m = ['Mar', 'Jun', 'Sep', 'Dec'];
    final i = (date.month / 3).ceil() - 1;
    return "${m[i.clamp(0, 3)]} '${(date.year % 100).toString().padLeft(2, '0')}";
  }
}

/// A deal, stake change, ownership shift or red flag for one company.
class ActivityItem {
  final DateTime date;

  /// bulk | block | sast | insider | holding | flag
  final String kind;
  final String? who;
  final String? side; // buy | sell
  final double? qty, price, valueCr, holdingAfter;
  final bool promoter;
  final bool intraday;
  final String? text; // holding change / flag label
  final String? severity; // high | medium | low
  final String? detail;
  final String? url;

  /// Orders: value as % of trailing-12-month revenue. Ratings: outlook and
  /// previous rating.
  final double? pctRevenue;
  final String? outlook;
  final String? previous;

  const ActivityItem({
    required this.date,
    required this.kind,
    this.who,
    this.side,
    this.qty,
    this.price,
    this.valueCr,
    this.holdingAfter,
    this.promoter = false,
    this.intraday = false,
    this.text,
    this.severity,
    this.detail,
    this.url,
    this.pctRevenue,
    this.outlook,
    this.previous,
  });

  bool get isDeal => const {'bulk', 'block', 'sast', 'insider'}.contains(kind);

  factory ActivityItem.fromMap(Map<String, dynamic> m) => ActivityItem(
    date: DateTime.tryParse(m['date'] as String? ?? '') ?? DateTime(2000),
    kind: m['kind'] as String? ?? 'flag',
    who: m['who'] as String?,
    side: m['side'] as String?,
    qty: _d(m['qty']),
    price: _d(m['price']),
    valueCr: _d(m['valueCr']),
    holdingAfter: _d(m['holdingAfter']),
    promoter: m['promoter'] as bool? ?? false,
    intraday: m['intraday'] as bool? ?? false,
    text: m['text'] as String?,
    severity: m['severity'] as String?,
    detail: m['detail'] as String?,
    url: m['url'] as String?,
    pctRevenue: _d(m['pctRevenue']),
    outlook: m['outlook'] as String?,
    previous: m['previous'] as String?,
  );
}

/// A market-wide deal (deals/latest).
class MarketDeal {
  final String symbol;
  final String name;
  final ActivityItem item;
  const MarketDeal(this.symbol, this.name, this.item);

  factory MarketDeal.fromMap(Map<String, dynamic> m) => MarketDeal(
    m['symbol'] as String,
    m['name'] as String? ?? m['symbol'] as String,
    ActivityItem.fromMap(m),
  );
}

class ConcallChanges {
  final String summary;
  final List<String> newTopics, droppedTopics, guidanceShifts;
  final String? toneShift, bn, hi;
  const ConcallChanges({
    required this.summary,
    this.newTopics = const [],
    this.droppedTopics = const [],
    this.guidanceShifts = const [],
    this.toneShift,
    this.bn,
    this.hi,
  });

  String summaryFor(String lang) =>
      (lang == 'bn' ? bn : (lang == 'hi' ? hi : null)) ?? summary;

  factory ConcallChanges.fromMap(Map<String, dynamic> m) => ConcallChanges(
    summary: m['summary'] as String? ?? '',
    newTopics: _strings(m['newTopics']),
    droppedTopics: _strings(m['droppedTopics']),
    guidanceShifts: _strings(m['guidanceShifts']),
    toneShift: m['toneShift'] as String?,
    bn: m['bn'] as String?,
    hi: m['hi'] as String?,
  );
}

class GuidanceChange {
  final String label, targetPeriod, direction;
  final String? before, now, statement;
  const GuidanceChange({
    required this.label,
    required this.targetPeriod,
    required this.direction,
    this.before,
    this.now,
    this.statement,
  });

  factory GuidanceChange.fromMap(Map<String, dynamic> m) => GuidanceChange(
    label: m['label'] as String? ?? '',
    targetPeriod: m['targetPeriod'] as String? ?? '',
    direction: m['direction'] as String? ?? 'reiterated',
    before: m['before'] as String?,
    now: m['now'] as String?,
    statement: m['statement'] as String?,
  );
}

/// Results-season scoreboard (meta/season).
class Season {
  final String season;
  final int reported, total;
  final double? revGrewPct, profitGrewPct, medianRevGrowth, medianProfitGrowth;
  final List<Map<String, dynamic>> sectors,
      topProfit,
      worstProfit,
      bestReaction,
      worstReaction;
  const Season({
    required this.season,
    required this.reported,
    required this.total,
    this.revGrewPct,
    this.profitGrewPct,
    this.medianRevGrowth,
    this.medianProfitGrowth,
    this.sectors = const [],
    this.topProfit = const [],
    this.worstProfit = const [],
    this.bestReaction = const [],
    this.worstReaction = const [],
  });

  static List<Map<String, dynamic>> _list(dynamic v) => [
    for (final e in (v as List? ?? [])) Map<String, dynamic>.from(e as Map),
  ];

  factory Season.fromMap(Map<String, dynamic> m) => Season(
    season: m['season'] as String? ?? '',
    reported: (m['reported'] as num?)?.toInt() ?? 0,
    total: (m['total'] as num?)?.toInt() ?? 0,
    revGrewPct: _d(m['revGrewPct']),
    profitGrewPct: _d(m['profitGrewPct']),
    medianRevGrowth: _d(m['medianRevGrowth']),
    medianProfitGrowth: _d(m['medianProfitGrowth']),
    sectors: _list(m['sectors']),
    topProfit: _list(m['topProfit']),
    worstProfit: _list(m['worstProfit']),
    bestReaction: _list(m['bestReaction']),
    worstReaction: _list(m['worstReaction']),
  );
}

class Dividend {
  final DateTime exDate;
  final double amount;
  final String kind; // interim | final | special
  const Dividend(this.exDate, this.amount, this.kind);
  factory Dividend.fromMap(Map<String, dynamic> m) => Dividend(
    DateTime.parse(m['exDate'] as String),
    _d(m['amount']) ?? 0,
    m['kind'] as String? ?? 'final',
  );
}

class CorpAction {
  final DateTime exDate;
  final String subject;
  const CorpAction(this.exDate, this.subject);
}

class OrderBook {
  final double? valueCr, bookToBill, inflowsCr, executionYears;
  final String? asOf;
  final List<String> commentary;
  const OrderBook({
    this.valueCr,
    this.bookToBill,
    this.inflowsCr,
    this.executionYears,
    this.asOf,
    this.commentary = const [],
  });
  bool get isEmpty =>
      valueCr == null &&
      bookToBill == null &&
      inflowsCr == null &&
      commentary.isEmpty;
  factory OrderBook.fromMap(Map<String, dynamic> m) => OrderBook(
    valueCr: _d(m['valueCr']),
    bookToBill: _d(m['bookToBill']),
    inflowsCr: _d(m['inflowsCr']),
    executionYears: _d(m['executionYears']),
    asOf: m['asOf'] as String?,
    commentary: _strings(m['commentary']),
  );
}

/// A management commitment tracked across calls.
class Promise {
  final String item;
  final String? target, note;

  /// new | on_track | delayed | completed | dropped
  final String status;
  const Promise({
    required this.item,
    required this.status,
    this.target,
    this.note,
  });
  factory Promise.fromMap(Map<String, dynamic> m) => Promise(
    item: m['item'] as String? ?? '',
    status: m['status'] as String? ?? 'new',
    target: m['target'] as String?,
    note: m['note'] as String?,
  );
}

/// An order win from the market-wide feed (orders/latest).
class OrderWin {
  final String symbol, name;
  final ActivityItem item;
  const OrderWin(this.symbol, this.name, this.item);
  factory OrderWin.fromMap(Map<String, dynamic> m) => OrderWin(
    m['symbol'] as String,
    m['name'] as String? ?? m['symbol'] as String,
    ActivityItem.fromMap(m),
  );
}

class IpoSub {
  final String category;
  final double? times;
  const IpoSub(this.category, this.times);
}

class Ipo {
  final String symbol, name, status; // open | upcoming | listed
  final bool sme;
  final DateTime? open, close, listingDate;
  final String? priceBand;
  final double? subscribedTimes,
      issuePrice,
      listingClose,
      listingGain,
      lastClose,
      gainSinceIssue;
  final List<(String, String)> info;
  final List<IpoSub> subscription;
  final String? subscriptionAsOf;
  const Ipo({
    required this.symbol,
    required this.name,
    required this.status,
    this.sme = false,
    this.open,
    this.close,
    this.listingDate,
    this.priceBand,
    this.subscribedTimes,
    this.issuePrice,
    this.listingClose,
    this.listingGain,
    this.lastClose,
    this.gainSinceIssue,
    this.info = const [],
    this.subscription = const [],
    this.subscriptionAsOf,
  });

  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v as String);

  factory Ipo.fromMap(Map<String, dynamic> m) => Ipo(
    symbol: m['symbol'] as String? ?? '',
    name: m['name'] as String? ?? '',
    status: m['status'] as String? ?? 'upcoming',
    sme: m['sme'] as bool? ?? false,
    open: _dt(m['open']),
    close: _dt(m['close']),
    listingDate: _dt(m['listingDate']),
    priceBand: m['priceBand'] as String?,
    subscribedTimes: _d(m['subscribedTimes']),
    issuePrice: _d(m['issuePrice']),
    listingClose: _d(m['listingClose']),
    listingGain: _d(m['listingGain']),
    lastClose: _d(m['lastClose']),
    gainSinceIssue: _d(m['gainSinceIssue']),
    info: [
      for (final r in (m['info'] as List? ?? []))
        ((r as Map)['t'] as String? ?? '', r['v'] as String? ?? ''),
    ],
    subscription: [
      for (final r in (m['subscription'] as List? ?? []))
        IpoSub((r as Map)['category'] as String? ?? '', _d(r['times'])),
    ],
    subscriptionAsOf: m['subscriptionAsOf'] as String?,
  );

  /// Overall subscription (the "Total" row if present).
  double? get totalTimes =>
      subscription
          .where((s) => s.category.toLowerCase().startsWith('total'))
          .firstOrNull
          ?.times ??
      subscribedTimes;

  /// Value of an issue-info row by title prefix, e.g. 'Bid Lot'.
  String? infoValue(String prefix) => info
      .where((r) => r.$1.toLowerCase().startsWith(prefix.toLowerCase()))
      .firstOrNull
      ?.$2;
}

class IpoBoard {
  final List<Ipo> open, upcoming, listed;
  final DateTime? updatedAt;
  const IpoBoard({
    this.open = const [],
    this.upcoming = const [],
    this.listed = const [],
    this.updatedAt,
  });
  factory IpoBoard.fromMap(Map<String, dynamic> m) {
    List<Ipo> l(String k) => [
      for (final e in (m[k] as List? ?? []))
        Ipo.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
    return IpoBoard(
      open: l('open'),
      upcoming: l('upcoming'),
      listed: l('listed'),
      updatedAt: m['updatedAt'] == null
          ? null
          : DateTime.tryParse(m['updatedAt'] as String),
    );
  }
}

/// "Story of the quarter": plain-English badges for quarters[i] (newest-first
/// list), e.g. "Record revenue", "Margin up 140 bps", "Back to profit".
List<String> quarterStory(List<QuarterResult> qs, [int i = 0]) {
  if (i >= qs.length) return const [];
  final q = qs[i];
  final hist = qs.skip(i).take(12).toList();
  final out = <String>[];
  for (final (get, label) in <(double? Function(QuarterResult), String)>[
    ((x) => x.revenue, 'revenue'),
    ((x) => x.pat, 'profit'),
  ]) {
    final vals = hist.map(get).whereType<double>().toList();
    final v = get(q);
    if (v != null && vals.length >= 6) {
      if (v >= vals.reduce((a, b) => a > b ? a : b)) {
        out.add('Record $label');
      } else if (v <= vals.reduce((a, b) => a < b ? a : b)) {
        out.add('Lowest $label in ${vals.length} quarters');
      }
    }
  }
  final ago = i + 4 < qs.length ? qs[i + 4] : null;
  if (ago != null && q.ebitdaMargin != null && ago.ebitdaMargin != null) {
    final d = ((q.ebitdaMargin! - ago.ebitdaMargin!) * 100).round();
    if (d.abs() >= 100)
      out.add('Margin ${d > 0 ? 'up' : 'down'} ${d.abs()} bps');
  }
  if (ago != null && q.pat != null && ago.pat != null) {
    if (q.pat! > 0 && ago.pat! <= 0) out.add('Back to profit');
    if (q.pat! < 0 && ago.pat! >= 0) out.add('Swung to loss');
  }
  final g = pctChange(q.revenue, ago?.revenue);
  if (g != null && g >= 25) out.add('Revenue up ${g.round()}% YoY');
  return out.take(4).toList();
}

/// One stock in a month's Multibagger Potential list.
class Pick {
  final String symbol;
  final double? price, score, growthScore, marketCap;
  final String? sector;

  /// Recently listed: judged on every quarter since listing, ranked a bit lower.
  final bool newListing;

  /// ML picks: the model's main reasons ("rgt+,hi52+") and % odds of being
  /// a top-10% stock over 12 months.
  final String? mlWhy;
  final double? topOdds;

  /// PE, forward sales growth estimate (%), PEG on it, EBITDA margin.
  final double? pe, forwardGrowth, peg, ebitdaMargin;

  /// Expected sales / profit growth a year (next 2-3 years) and years to double each.
  final double? doubleSalesGrowth,
      doubleProfitGrowth,
      yearsToDoubleSales,
      yearsToDoubleProfit;
  const Pick(
    this.symbol, {
    this.pe,
    this.forwardGrowth,
    this.doubleSalesGrowth,
    this.doubleProfitGrowth,
    this.yearsToDoubleSales,
    this.yearsToDoubleProfit,
    this.peg,
    this.ebitdaMargin,
    this.mlWhy,
    this.topOdds,
    this.price,
    this.score,
    this.growthScore,
    this.marketCap,
    this.sector,
    this.newListing = false,
  });

  factory Pick.fromMap(Map<String, dynamic> m) => Pick(
    m['s'] as String,
    price: _d(m['p']),
    score: _d(m['mb'] ?? m['ml']),
    growthScore: _d(m['gs']),
    marketCap: _d(m['mc']),
    sector: m['sec'] as String?,
    newListing: m['nl'] == 1,
    mlWhy: m['why'] is String ? m['why'] as String : null,
    topOdds: _d(m['p10']),
    pe: _d(m['pe']),
    forwardGrowth: _d(m['fg']),
    doubleSalesGrowth: _d(m['dsc']),
    doubleProfitGrowth: _d(m['dpc']),
    yearsToDoubleSales: _d(m['d2s']),
    yearsToDoubleProfit: _d(m['d2p']),
    peg: _d(m['peg']),
    ebitdaMargin: _d(m['ebm']),
  );
}

/// One past pick in a lesson: its return and why it went right/wrong.
class PickLesson {
  final String symbol;
  final double? ret;
  final List<String> why;
  const PickLesson(this.symbol, {this.ret, this.why = const []});

  factory PickLesson.fromMap(Map<String, dynamic> m) => PickLesson(
    m['s'] as String,
    ret: _d(m['ret']),
    why: [for (final w in (m['why'] as List? ?? const [])) w.toString()],
  );
}

/// How one month's list has done since it was published.
class PickMonth {
  final String month, date, kind;
  final int count, doubled, beat;
  final List<PickLesson> winners, losers;
  final double? avg, median, bench, bestReturn;
  final String? bestSymbol;
  const PickMonth({
    required this.month,
    required this.date,
    this.kind = 'rules',
    this.count = 0,
    this.doubled = 0,
    this.beat = 0,
    this.winners = const [],
    this.losers = const [],
    this.avg,
    this.median,
    this.bench,
    this.bestReturn,
    this.bestSymbol,
  });

  factory PickMonth.fromMap(Map<String, dynamic> m) => PickMonth(
    month: (m['m'] as String).replaceAll('-ml', ''),
    date: m['date'] as String? ?? '',
    kind: m['kind'] as String? ?? 'rules',
    count: (m['n'] as num?)?.toInt() ?? 0,
    doubled: (m['doubled'] as num?)?.toInt() ?? 0,
    beat: (m['beat'] as num?)?.toInt() ?? 0,
    winners: [
      for (final e in ((m['lessons'] as Map?)?['winners'] as List? ?? const []))
        PickLesson.fromMap(Map<String, dynamic>.from(e as Map)),
    ],
    losers: [
      for (final e in ((m['lessons'] as Map?)?['losers'] as List? ?? const []))
        PickLesson.fromMap(Map<String, dynamic>.from(e as Map)),
    ],
    avg: _d(m['avg']),
    median: _d(m['median']),
    bench: _d(m['bench']),
    bestReturn: _d((m['best'] as Map?)?['ret']),
    bestSymbol: (m['best'] as Map?)?['s'] as String?,
  );
}

/// "What if the picker had run that December?" One backtest year.
class BacktestYear {
  final String start;
  final int count, x2, x3, x5, losers;
  final double? avg, median, bench, baseX2;
  final List<PickLesson> best;
  const BacktestYear({
    required this.start,
    this.count = 0,
    this.x2 = 0,
    this.x3 = 0,
    this.x5 = 0,
    this.losers = 0,
    this.avg,
    this.median,
    this.bench,
    this.baseX2,
    this.best = const [],
  });

  factory BacktestYear.fromMap(Map<String, dynamic> m) => BacktestYear(
    start: m['start'] as String,
    count: (m['n'] as num?)?.toInt() ?? 0,
    x2: (m['x2'] as num?)?.toInt() ?? 0,
    x3: (m['x3'] as num?)?.toInt() ?? 0,
    x5: (m['x5'] as num?)?.toInt() ?? 0,
    losers: (m['losers'] as num?)?.toInt() ?? 0,
    avg: _d(m['avg']),
    median: _d(m['median']),
    bench: _d(m['bench']),
    baseX2: _d(m['baseX2']),
    best: [
      for (final e in (m['best'] as List? ?? const []))
        PickLesson.fromMap(Map<String, dynamic>.from(e as Map)),
    ],
  );
}

/// This month's picks plus the live track record of every past month.
class PicksBoard {
  final String? date;
  final List<Pick> current;
  final List<PickMonth> history;

  /// The ML picker's own list (separate from the rules picker).
  final String? mlDate;
  final List<Pick> ml;

  /// Current weights of the score's parts (learned weekly from what worked).
  final Map<String, double> weights;

  /// Backtest: picks the rules would have made each past December.
  final List<BacktestYear> backtest;
  const PicksBoard({
    this.date,
    this.current = const [],
    this.history = const [],
    this.weights = const {},
    this.backtest = const [],
    this.mlDate,
    this.ml = const [],
  });
}

/// Sector Potential: tailwind or headwind, with reasons.
class SectorInfo {
  final String name, label;
  final double score;
  final int companies;
  final List<String> reasons;
  const SectorInfo({
    required this.name,
    required this.label,
    required this.score,
    this.companies = 0,
    this.reasons = const [],
  });

  factory SectorInfo.fromMap(Map<String, dynamic> m) => SectorInfo(
    name: m['name'] as String,
    label: m['label'] as String? ?? 'Neutral',
    score: _d(m['score']) ?? 50,
    companies: ((m['stats'] as Map?)?['n'] as num?)?.toInt() ?? 0,
    reasons: [
      for (final r in (m['reasons'] as List? ?? const [])) r.toString(),
    ],
  );
}

/// One purchase of a holding: quantity, price and (optional) buy date.
class Lot {
  final double quantity, price;
  final DateTime? date;
  const Lot(this.quantity, this.price, [this.date]);

  factory Lot.fromMap(Map<String, dynamic> m) => Lot(
    (m['q'] as num).toDouble(),
    (m['p'] as num).toDouble(),
    m['d'] == null ? null : DateTime.tryParse(m['d'] as String),
  );

  Map<String, dynamic> toMap() => {
    'q': quantity,
    'p': price,
    if (date != null) 'd': date!.toIso8601String().substring(0, 10),
  };
}

/// One stock the user owns (kept only on the device): its purchase lots and
/// an optional target share of the portfolio (%).
/// A condition from your buy thesis that the app re-checks every day.
class ThesisRule {
  /// sales | profit | gs | conf | margin | flags
  final String kind;
  final double value;
  const ThesisRule(this.kind, [this.value = 0]);

  static const labels = {
    'sales': 'Sales growth (12m) at least',
    'profit': 'Profit growth (12m) at least',
    'gs': 'Growth Score at least',
    'conf': 'Management confidence at least',
    'margin': 'Margins not falling',
    'flags': 'No red flags',
  };

  factory ThesisRule.fromMap(Map<String, dynamic> m) =>
      ThesisRule(m['k'] as String, (m['v'] as num?)?.toDouble() ?? 0);
  Map<String, dynamic> toMap() => {'k': kind, 'v': value};

  /// null if it can't be checked yet, else (passes, description).
  (bool, String)? check(StockMetrics m) => switch (kind) {
    'sales' =>
      m.revGrowthTtm == null
          ? null
          : (
              m.revGrowthTtm! >= value,
              'sales growth ${m.revGrowthTtm!.toStringAsFixed(0)}% (wanted ${value.toStringAsFixed(0)}%+)',
            ),
    'profit' =>
      m.profitGrowthTtm == null
          ? null
          : (
              m.profitGrowthTtm! >= value,
              'profit growth ${m.profitGrowthTtm!.toStringAsFixed(0)}% (wanted ${value.toStringAsFixed(0)}%+)',
            ),
    'gs' =>
      m.growthScore == null
          ? null
          : (
              m.growthScore! >= value,
              'Growth Score ${m.growthScore!.round()} (wanted ${value.round()}+)',
            ),
    'conf' => null, // checked against the company's outlook on its page
    'margin' =>
      m.marginTrend == null
          ? null
          : (
              m.marginTrend! > -1,
              'EBITDA margin ${m.marginTrend! >= 0 ? 'up' : 'down'} ${m.marginTrend!.abs().toStringAsFixed(1)} pts',
            ),
    'flags' =>
      m.redFlagCount == null
          ? null
          : (
              m.redFlagCount == 0 && (m.eventFlags ?? 0) == 0,
              m.redFlagCount == 0
                  ? 'no red flags'
                  : 'red flags: ${m.redFlagCodes ?? ''}',
            ),
    _ => null,
  };
}

class Holding {
  final String symbol;
  final List<Lot> lots;

  /// Shares sold (quantity, price, date); matched to purchases first in,
  /// first out, so the oldest shares go first (as India's tax rules count).
  final List<Lot> sales;
  final double? targetPct;

  /// Why you bought it, and the conditions that must stay true.
  final String? note;
  final List<ThesisRule> rules;
  const Holding(
    this.symbol,
    this.lots, {
    this.sales = const [],
    this.targetPct,
    this.note,
    this.rules = const [],
  });

  /// Your conditions that no longer hold (empty if all fine / unknown).
  List<String> brokenRules(StockMetrics? m) => m == null
      ? const []
      : [
          for (final r in rules)
            if (r.check(m) case (false, final why)) why,
        ];

  /// Purchases still held after sales (first in, first out).
  List<Lot> get openLots {
    if (sales.isEmpty) return lots;
    final sorted = [...lots]
      ..sort(
        (a, b) =>
            (a.date ?? DateTime(1900)).compareTo(b.date ?? DateTime(1900)),
      );
    var sold = sales.fold<double>(0, (a, s) => a + s.quantity);
    final out = <Lot>[];
    for (final l in sorted) {
      final take = math.min(l.quantity, sold);
      sold -= take;
      if (l.quantity - take > 1e-9) {
        out.add(Lot(l.quantity - take, l.price, l.date));
      }
    }
    return out;
  }

  double get quantity => openLots.fold(0, (a, l) => a + l.quantity);
  double get invested => openLots.fold(0, (a, l) => a + l.quantity * l.price);
  double get avgPrice => quantity > 0 ? invested / quantity : 0;

  Holding copyWith({
    List<Lot>? lots,
    List<Lot>? sales,
    double? targetPct,
    bool clearTarget = false,
    String? note,
    List<ThesisRule>? rules,
  }) => Holding(
    symbol,
    lots ?? this.lots,
    sales: sales ?? this.sales,
    targetPct: clearTarget ? null : (targetPct ?? this.targetPct),
    note: note ?? this.note,
    rules: rules ?? this.rules,
  );

  factory Holding.fromMap(Map<String, dynamic> m) => Holding(
    m['s'] as String,
    m['lots'] != null
        ? [
            for (final l in m['lots'] as List)
              Lot.fromMap(Map<String, dynamic>.from(l as Map)),
          ]
        : [
            Lot((m['q'] as num).toDouble(), (m['p'] as num).toDouble()),
          ], // older format
    sales: [
      for (final l in (m['sold'] as List? ?? const []))
        Lot.fromMap(Map<String, dynamic>.from(l as Map)),
    ],
    targetPct: (m['t'] as num?)?.toDouble(),
    note: m['n'] as String?,
    rules: [
      for (final r in (m['r'] as List? ?? const []))
        ThesisRule.fromMap(Map<String, dynamic>.from(r as Map)),
    ],
  );

  Map<String, dynamic> toMap() => {
    's': symbol,
    'lots': [for (final l in lots) l.toMap()],
    if (sales.isNotEmpty) 'sold': [for (final l in sales) l.toMap()],
    if (targetPct != null) 't': targetPct,
    if (note != null && note!.isNotEmpty) 'n': note,
    if (rules.isNotEmpty) 'r': [for (final r in rules) r.toMap()],
  };
}

/// Annualised return (XIRR) of cash flows; null if it can't be solved.
double? xirr(List<(DateTime, double)> flows) {
  if (flows.length < 2 ||
      !flows.any((f) => f.$2 < 0) ||
      !flows.any((f) => f.$2 > 0))
    return null;
  final t0 = flows.map((f) => f.$1).reduce((a, b) => a.isBefore(b) ? a : b);
  double npv(double r) => flows.fold(0, (s, f) {
    final years = f.$1.difference(t0).inDays / 365.0;
    return s + f.$2 / math.pow(1 + r, years);
  });
  double lo = -0.99, hi = 10;
  if (npv(lo) * npv(hi) > 0) return null;
  for (var i = 0; i < 200; i++) {
    final mid = (lo + hi) / 2;
    if (npv(lo) * npv(mid) <= 0) {
      hi = mid;
    } else {
      lo = mid;
    }
  }
  return (lo + hi) / 2 * 100;
}

/// Capital-gains view if everything were sold today (India, from FY25:
/// short-term 20%, long-term 12.5% above ₹1.25 lakh a year; listed shares
/// held > 12 months are long-term). An estimate, not tax advice.
class TaxView {
  final double stcg, ltcg, estTax, lossesAvailable, ltcgExemptionLeft;
  final List<String> tips;
  const TaxView({
    this.stcg = 0,
    this.ltcg = 0,
    this.estTax = 0,
    this.lossesAvailable = 0,
    this.ltcgExemptionLeft = 125000,
    this.tips = const [],
  });
}

TaxView taxView(
  List<Holding> holdings,
  Map<String, double?> prices,
  DateTime today,
) {
  double stcg = 0, ltcg = 0, loss = 0;
  var undated = 0;
  final tips = <String>[];
  for (final h in holdings) {
    final price = prices[h.symbol];
    if (price == null) continue;
    for (final l in h.openLots) {
      if (l.date == null) {
        undated++;
        continue;
      }
      final gain = (price - l.price) * l.quantity;
      final long = today.difference(l.date!).inDays > 365;
      if (gain < 0) {
        loss += -gain;
        if (-gain > 5000) {
          tips.add(
            '${h.symbol}: ${long ? 'long' : 'short'}-term loss of ₹${(-gain).round()} can offset gains if booked',
          );
        }
      } else if (long) {
        ltcg += gain;
      } else {
        stcg += gain;
        final days = 366 - today.difference(l.date!).inDays;
        if (days > 0 && days <= 60 && gain > 10000) {
          tips.add(
            '${h.symbol}: becomes long-term in $days days (12.5% instead of 20%)',
          );
        }
      }
    }
  }
  final taxableLtcg = math.max(0.0, ltcg - 125000);
  final est = stcg * 0.20 + taxableLtcg * 0.125;
  if (ltcg > 0 && ltcg < 125000) {
    tips.add(
      'Long-term gains of ₹${ltcg.round()} are within the ₹1.25 lakh yearly exemption: '
      'booking and re-buying them resets your cost tax-free',
    );
  }
  if (undated > 0)
    tips.add(
      '$undated purchase(s) have no buy date: add dates for an accurate view',
    );
  return TaxView(
    stcg: stcg,
    ltcg: ltcg,
    estTax: est,
    lossesAvailable: loss,
    ltcgExemptionLeft: math.max(0, 125000 - ltcg),
    tips: tips,
  );
}

/// Market mood (meta/market): breadth and trend across all tracked stocks.
class MarketMood {
  final double mood;
  final String label, regime;
  final double? above200, above50, nearHigh, advancing, m1, m6;
  final int tailwinds, headwinds;
  final List<(String, double)> history;
  const MarketMood({
    required this.mood,
    required this.label,
    required this.regime,
    this.above200,
    this.above50,
    this.nearHigh,
    this.advancing,
    this.m1,
    this.m6,
    this.tailwinds = 0,
    this.headwinds = 0,
    this.history = const [],
  });

  static MarketMood? fromMap(Map<String, dynamic>? m) {
    if (m == null || m['mood'] == null) return null;
    return MarketMood(
      mood: (m['mood'] as num).toDouble(),
      label: m['label'] as String? ?? '',
      regime: m['regime'] as String? ?? 'up',
      above200: _d(m['above200']),
      above50: _d(m['above50']),
      nearHigh: _d(m['nearHigh']),
      advancing: _d(m['advancing']),
      m1: _d(m['m1']),
      m6: _d(m['m6']),
      tailwinds: (m['tailwinds'] as num?)?.toInt() ?? 0,
      headwinds: (m['headwinds'] as num?)?.toInt() ?? 0,
      history: [
        for (final e in (m['history'] as List? ?? const []))
          ((e as List)[0] as String, (e[1] as num).toDouble()),
      ],
    );
  }
}

/// A well-known investor's bulk/block deals (meta/superstars).
class StarDeal {
  final String symbol, last;
  final double net;
  final int deals;
  const StarDeal(this.symbol, this.net, this.last, this.deals);

  factory StarDeal.fromMap(Map<String, dynamic> m) => StarDeal(
    m['s'] as String,
    _d(m['net']) ?? 0,
    m['last'] as String? ?? '',
    (m['deals'] as num?)?.toInt() ?? 0,
  );
}

class Superstar {
  final String name;
  final String? last;
  final List<StarDeal> buys, sells;
  const Superstar(
    this.name, {
    this.last,
    this.buys = const [],
    this.sells = const [],
  });

  factory Superstar.fromMap(Map<String, dynamic> m) => Superstar(
    m['name'] as String,
    last: m['last'] as String?,
    buys: [
      for (final e in (m['buys'] as List? ?? const []))
        StarDeal.fromMap(Map<String, dynamic>.from(e as Map)),
    ],
    sells: [
      for (final e in (m['sells'] as List? ?? const []))
        StarDeal.fromMap(Map<String, dynamic>.from(e as Map)),
    ],
  );
}

/// What the app's rules say about a holding. Not investment advice.
enum HoldingAction { addMore, hold, review, exit }

class HoldingVerdict {
  final HoldingAction action;
  final List<String> reasons;
  const HoldingVerdict(this.action, this.reasons);
}

/// Rules (same signals as the Multibagger picker, applied to your stock):
/// - Consider exiting: thesis broken (sales and profit falling with warning
///   signs) or a serious red flag (auditor exit, default, fraud...).
/// - Review: weakening Growth Score, weak growth, headwind sector, possible
///   cycle peak, or management sounding negative.
/// - Add more: passes the picker's checks (has a Multibagger Potential score
///   of 65+), healthy, and the position / sector isn't already too big.
/// - Hold: everything else.
/// Trailing stop: the 52-week high minus 2.5 months of typical movement
/// (from the stock's own volatility), kept between 8% and 35% below the high.
double? trailingStop(StockMetrics? m) {
  if (m == null ||
      m.price == null ||
      m.from52wHigh == null ||
      m.volatility == null)
    return null;
  final high = m.price! / (1 + m.from52wHigh! / 100);
  final drop = (2.5 * m.volatility! / math.sqrt(12)).clamp(8.0, 35.0);
  return high * (1 - drop / 100);
}

HoldingVerdict holdingVerdict(
  StockMetrics? m, {
  required double weightPct,
  required double sectorPct,
  List<String> brokenThesis = const [],
}) {
  if (m == null) {
    return const HoldingVerdict(HoldingAction.hold, [
      'No data for this stock yet',
    ]);
  }
  final why = <String>[...m.healthWhy];
  final h = m.health;
  if (h == 'broken' || (h == 'redflag' && (m.eventFlags ?? 0) > 0)) {
    return HoldingVerdict(
      HoldingAction.exit,
      why.isEmpty ? ['Thesis broken'] : why,
    );
  }
  final stop = trailingStop(m);
  final weak = <String>[
    for (final b in brokenThesis) 'Your thesis broke: $b',
    if (stop != null && m.price != null && m.price! < stop)
      'Below its trailing stop (₹${stop.toStringAsFixed(0)})',
    if (h == 'weakening') 'Growth Score falling',
    if (h == 'redflag') 'Red flags: ${m.redFlagCodes ?? ''}',
    if ((m.profitGrowthTtm ?? 0) < 0) 'Profit down over 12 months',
    if ((m.profitGrowth ?? 0) < -20) 'Latest-quarter profit down sharply',
    if (m.sectorLabel == 'Headwind') 'Sector in a headwind',
    if (m.cyclePeak) 'Margins far above normal: possible cycle peak',
    if (m.healthWhy.any((w) => w.contains('Management sounded negative')))
      'Management sounded negative',
  ];
  if (weak.isNotEmpty) {
    return HoldingVerdict(HoldingAction.review, {...weak, ...why}.toList());
  }
  final mb = m.multibagger;
  if (mb != null &&
      mb >= 65 &&
      (h == 'strong' || h == 'improving' || h == 'steady')) {
    if (weightPct >= 20) {
      return HoldingVerdict(HoldingAction.hold, [
        'Strong signals (Multibagger Potential ${mb.round()}), but already '
            '${weightPct.round()}% of your portfolio',
        ...why,
      ]);
    }
    if (sectorPct >= 35) {
      return HoldingVerdict(HoldingAction.hold, [
        'Strong signals, but ${sectorPct.round()}% of your portfolio is already in this sector',
        ...why,
      ]);
    }
    return HoldingVerdict(HoldingAction.addMore, [
      'Multibagger Potential ${mb.round()}: growing strongly, no serious red flags',
      ...why,
    ]);
  }
  return HoldingVerdict(
    HoldingAction.hold,
    why.isEmpty ? ['Nothing alarming; signals are mixed'] : why,
  );
}

// ------------------------------------------------------------------ movers

/// One stock among the day's biggest gainers / losers, with the reason the
/// pipeline found in its own facts (results, filings, deals, news, sector).
class Mover {
  final String symbol, name, reason, tag, conf;
  final double change, price;
  final double? tradedCr, volumeX, mcap, sectorChange;
  final String? sector;
  final List<(String, String)> sources;
  const Mover({
    required this.symbol,
    required this.name,
    required this.change,
    required this.price,
    required this.reason,
    this.tag = 'unclear',
    this.conf = 'low',
    this.tradedCr,
    this.volumeX,
    this.mcap,
    this.sector,
    this.sectorChange,
    this.sources = const [],
  });

  static double? _d(Object? v) => (v as num?)?.toDouble();

  factory Mover.fromMap(Map<String, dynamic> m) => Mover(
    symbol: m['s'] as String,
    name: m['n'] as String? ?? m['s'] as String,
    change: _d(m['ch']) ?? 0,
    price: _d(m['p']) ?? 0,
    reason: m['reason'] as String? ?? '',
    tag: m['tag'] as String? ?? 'unclear',
    conf: m['conf'] as String? ?? 'low',
    tradedCr: _d(m['tv']),
    volumeX: _d(m['vx']),
    mcap: _d(m['mc']),
    sector: m['sec'] as String?,
    sectorChange: _d(m['secCh']),
    sources: [
      for (final s in (m['src'] as List? ?? const []))
        if (s is Map && s['url'] != null)
          ((s['t'] as String?) ?? 'Source', s['url'] as String),
    ],
  );
}

/// A stock with unusual activity: 5x+ its usual trading, or a new 52-week high.
class UnusualStock {
  final String symbol, name;
  final double change, price;
  final double? volumeX, tradedCr, salesGrowth, salesGrowthTtm, mcap;
  final bool high52w;
  const UnusualStock({
    required this.symbol,
    required this.name,
    required this.change,
    required this.price,
    this.volumeX,
    this.tradedCr,
    this.salesGrowth,
    this.salesGrowthTtm,
    this.mcap,
    this.high52w = false,
  });

  /// Sales growing 20%+ (latest quarter or last 12 months).
  bool get growing => (salesGrowthTtm ?? salesGrowth ?? 0) >= 20;

  factory UnusualStock.fromMap(Map<String, dynamic> m) => UnusualStock(
    symbol: m['s'] as String,
    name: m['n'] as String? ?? m['s'] as String,
    change: Mover._d(m['ch']) ?? 0,
    price: Mover._d(m['p']) ?? 0,
    volumeX: Mover._d(m['vx']),
    tradedCr: Mover._d(m['tv']),
    salesGrowth: Mover._d(m['rg']),
    salesGrowthTtm: Mover._d(m['rgt']),
    mcap: Mover._d(m['mc']),
    high52w: m['hi'] == 1,
  );
}

/// Why one stock moved (for any 3%+ mover, not only the top lists).
typedef MoveWhy = ({String reason, String tag, String conf, double? volumeX});

class MoversDay {
  final DateTime date;
  final double? nifty50, smallcap250, median;
  final List<Mover> up, down, bigUp, bigDown;
  final List<UnusualStock> unusual;

  /// Every stock's % change that day, and the reason for each 3%+ mover.
  final Map<String, double> changes;
  final Map<String, MoveWhy> why;
  const MoversDay({
    required this.date,
    this.nifty50,
    this.smallcap250,
    this.median,
    this.up = const [],
    this.down = const [],
    this.bigUp = const [],
    this.bigDown = const [],
    this.unusual = const [],
    this.changes = const {},
    this.why = const {},
  });

  /// The full item for a top-list stock, else a reason from [why].
  MoveWhy? reasonFor(String symbol) {
    for (final m in [...up, ...down, ...bigUp, ...bigDown]) {
      if (m.symbol == symbol) {
        return (reason: m.reason, tag: m.tag, conf: m.conf, volumeX: m.volumeX);
      }
    }
    return why[symbol];
  }

  static List<Mover> _list(Object? v) => [
    for (final e in (v as List? ?? const []))
      Mover.fromMap(Map<String, dynamic>.from(e as Map)),
  ];

  factory MoversDay.fromMap(Map<String, dynamic> m) {
    final mkt = Map<String, dynamic>.from((m['mkt'] as Map?) ?? const {});
    return MoversDay(
      date: DateTime.parse(m['date'] as String),
      nifty50: Mover._d(mkt['n50']),
      smallcap250: Mover._d(mkt['sc250']),
      median: Mover._d(mkt['median']),
      up: _list(m['up']),
      down: _list(m['down']),
      bigUp: _list(m['bigUp']),
      bigDown: _list(m['bigDown']),
      unusual: [
        for (final e in (m['unusual'] as List? ?? const []))
          UnusualStock.fromMap(Map<String, dynamic>.from(e as Map)),
      ],
      changes: {
        for (final e in ((m['chg'] as Map?) ?? const {}).entries)
          e.key as String: (e.value as num).toDouble(),
      },
      why: {
        for (final e in ((m['all'] as Map?) ?? const {}).entries)
          if (e.value is Map && (e.value as Map)['reason'] != null)
            e.key as String: (
              reason: (e.value as Map)['reason'] as String,
              tag: (e.value as Map)['tag'] as String? ?? 'unclear',
              conf: (e.value as Map)['conf'] as String? ?? 'low',
              volumeX: ((e.value as Map)['vx'] as num?)?.toDouble(),
            ),
      },
    );
  }

  static List<MoversDay> listFrom(Map<String, dynamic>? doc) => [
    for (final d in (doc?['days'] as List? ?? const []))
      MoversDay.fromMap(Map<String, dynamic>.from(d as Map)),
  ];
}
