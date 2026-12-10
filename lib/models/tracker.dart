// Sector Tracker (meta/tracker, written by backend/tracker.py): per sector,
// a few peers with the numbers that drive that sector, guidance vs delivery
// and this quarter's winners.

double? _n(dynamic v) => v == null ? null : (v as num).toDouble();
String? _s(dynamic v) => v?.toString();

class TrackerKpi {
  final String key, label;
  const TrackerKpi(this.key, this.label);
}

class TrackerRow {
  final String symbol, name;
  final double? marketCap, salesGrowth, ebitdaMargin, netMargin;
  final double? guidedGrowth, guidedMargin, credibility;
  final Map<String, String> kpis;
  final String? revGuide, marginGuide, delivered, remark, period;

  /// Why it won this quarter (null when it didn't).
  final String? winReason;

  /// Shown first (leaders, fastest growers, winners); the rest under "Show all".
  final bool top;

  /// Listed on the NSE SME platform (half-yearly results).
  final bool sme;

  /// "Guidance delivered?" worked out from results vs guidance (the concall
  /// didn't say, or isn't read yet).
  final bool calculated;

  /// Sales growth: as management said it on the concall (new listing, no
  /// year-ago quarter on file), or on a half-year basis (ex-SME company).
  final bool growthFromCall, growthHalfYear;

  /// No results on NSE (filed on BSE only): filled in by hand.
  final bool bseOnly;

  const TrackerRow({
    required this.symbol,
    required this.name,
    this.marketCap,
    this.salesGrowth,
    this.ebitdaMargin,
    this.netMargin,
    this.guidedGrowth,
    this.guidedMargin,
    this.credibility,
    this.kpis = const {},
    this.revGuide,
    this.marginGuide,
    this.delivered,
    this.remark,
    this.period,
    this.winReason,
    this.top = true,
    this.calculated = false,
    this.sme = false,
    this.growthFromCall = false,
    this.growthHalfYear = false,
    this.bseOnly = false,
  });

  bool get isWinner => winReason != null;

  factory TrackerRow.fromMap(Map<String, dynamic> m) => TrackerRow(
    symbol: m['s'] as String,
    name: (m['n'] as String?) ?? m['s'] as String,
    marketCap: _n(m['mc']),
    salesGrowth: _n(m['rg']) ?? _n(m['rgt']),
    ebitdaMargin: _n(m['ebm']),
    netMargin: _n(m['npm']),
    guidedGrowth: _n(m['gr']),
    guidedMargin: _n(m['gm']),
    credibility: _n(m['cr']),
    kpis: {
      for (final e in ((m['k'] as Map?) ?? const {}).entries)
        e.key.toString(): e.value.toString(),
    },
    revGuide: _s(m['rev']),
    marginGuide: _s(m['mgn']),
    delivered: _s(m['del']),
    remark: _s(m['rem']),
    period: _s(m['period']),
    winReason: _s(m['win']),
    top: m['top'] == 1 || m['top'] == true,
    calculated: m['dc'] == 1 || m['dc'] == true,
    sme: m['sme'] == 1 || m['sme'] == true,
    growthFromCall: m['rgc'] == 1 || m['rgc'] == true,
    growthHalfYear: m['rgh'] == 1 || m['rgh'] == true,
    bseOnly: m['bse'] == 1 || m['bse'] == true,
  );

  /// Revenue guidance: the concall's words, else the guided % we track.
  String? get revenueGuidance =>
      revGuide ??
      (guidedGrowth == null ? null : '${guidedGrowth!.toStringAsFixed(0)}%');

  String? get marginGuidance =>
      marginGuide ??
      (guidedMargin == null ? null : '${guidedMargin!.toStringAsFixed(0)}%');
}

/// "Guidance delivered?" from the latest quarter's sales growth vs the
/// growth guided, and margin vs the margin guided (same rule as the backend).
String? deliveredFromNumbers(
  double? growth,
  double? guided,
  double? margin,
  double? guidedMargin,
) {
  if (growth == null || guided == null) return null;
  final gap = growth - guided;
  var out = gap >= 5
      ? 'Overachieved'
      : gap >= -2
      ? 'Yes'
      : gap >= -8
      ? 'Missed slightly'
      : 'Missed';
  if ((out == 'Overachieved' || out == 'Yes') &&
      margin != null &&
      guidedMargin != null &&
      margin < guidedMargin - 1.5) {
    out = 'Margin missed';
  }
  return out;
}

class TrackerTheme {
  final String id, name;

  /// e.g. "Strong headwind", "Cyclical business", "Ultra high risk".
  final String? tag;
  final bool lender, custom;
  final List<TrackerKpi> kpis;
  final List<TrackerRow> rows;
  final List<String> winners;

  /// One of your sectors (from your list), not an automatic one.
  final bool mine;

  /// Your winners for [yourQuarter] (symbols, or names of companies not in
  /// the app), with your note.
  final String? yourQuarter, yourNote;
  final List<String> yourWinners;

  /// Your companies that aren't in the app (SME-exchange listings).
  final List<String> others;

  const TrackerTheme({
    required this.id,
    required this.name,
    this.tag,
    this.lender = false,
    this.custom = false,
    this.kpis = const [],
    this.rows = const [],
    this.winners = const [],
    this.mine = false,
    this.yourQuarter,
    this.yourNote,
    this.yourWinners = const [],
    this.others = const [],
  });

  factory TrackerTheme.fromMap(Map<String, dynamic> m) => TrackerTheme(
    id: m['id'] as String,
    name: m['name'] as String,
    tag: _s(m['tag']),
    lender: m['lender'] == true,
    kpis: [
      for (final k in (m['kpis'] as List? ?? const []))
        TrackerKpi((k as Map)['k'].toString(), k['l'].toString()),
    ],
    rows: [
      for (final r in (m['rows'] as List? ?? const []))
        TrackerRow.fromMap(Map<String, dynamic>.from(r as Map)),
    ],
    winners: [for (final w in (m['winners'] as List? ?? const [])) '$w'],
    mine: m['mine'] == 1 || m['mine'] == true,
    yourQuarter: _s(m['yq']),
    yourNote: _s(m['yn']),
    yourWinners: [for (final w in (m['yw'] as List? ?? const [])) '$w'],
    others: [for (final o in (m['others'] as List? ?? const [])) '$o'],
  );

  String _nameOf(String w) =>
      rows.where((r) => r.symbol == w).firstOrNull?.name ?? w;

  List<String> get yourWinnerNames => [for (final w in yourWinners) _nameOf(w)];

  /// "Q2 FY27" from "Q2FY27".
  String? get yourQuarterLabel {
    final q = yourQuarter;
    if (q == null || q.length < 4) return q;
    return '${q.substring(0, 2)} ${q.substring(2)}';
  }

  /// "Q2 FY27" from the peers' latest concalls (most common).
  String? get quarter {
    final count = <String, int>{};
    for (final r in rows) {
      final p = r.period;
      if (p != null && RegExp(r'^Q[1-4]FY\d\d$').hasMatch(p)) {
        count[p] = (count[p] ?? 0) + 1;
      }
    }
    if (count.isEmpty) return null;
    final p =
        (count.entries.toList()..sort((a, b) => b.value - a.value)).first.key;
    return '${p.substring(0, 2)} ${p.substring(2)}';
  }

  List<String> get winnerNames => [for (final w in winners) _nameOf(w)];
}

/// How well the app has learned your winner picks (leave-one-sector-out test).
class WinnerModelReport {
  final int sectors, winners, model, rule;
  final double chance;
  final bool used;
  final Map<String, double> weights;
  const WinnerModelReport({
    required this.sectors,
    required this.winners,
    required this.model,
    required this.rule,
    required this.chance,
    required this.used,
    this.weights = const {},
  });

  static WinnerModelReport? fromMap(dynamic v) {
    if (v is! Map) return null;
    int i(String k) => (v[k] as num?)?.toInt() ?? 0;
    return WinnerModelReport(
      sectors: i('sectors'),
      winners: i('winners'),
      model: i('model'),
      rule: i('rule'),
      chance: (v['chance'] as num?)?.toDouble() ?? 0,
      used: v['used'] == true,
      weights: {
        for (final e in ((v['weights'] as Map?) ?? const {}).entries)
          if (e.value is num) '${e.key}': (e.value as num).toDouble(),
      },
    );
  }
}

class TrackerBoard {
  final String? date;
  final List<TrackerTheme> themes;
  final WinnerModelReport? model;
  const TrackerBoard({this.date, this.themes = const [], this.model});

  factory TrackerBoard.fromMap(Map<String, dynamic>? m) => m == null
      ? const TrackerBoard()
      : TrackerBoard(
          date: m['date'] as String?,
          themes: [
            for (final t in (m['themes'] as List? ?? const []))
              TrackerTheme.fromMap(Map<String, dynamic>.from(t as Map)),
          ],
          model: WinnerModelReport.fromMap(m['model']),
        );

  /// The tracked row for a stock in any sector (for your own trackers).
  TrackerRow? rowFor(String symbol) {
    for (final t in themes) {
      for (final r in t.rows) {
        if (r.symbol == symbol) return r;
      }
    }
    return null;
  }
}

/// A tracker you make yourself: your own name and stocks (saved on the phone).
class MyTracker {
  final String id, name;
  final List<String> symbols;
  const MyTracker(this.id, this.name, this.symbols);

  factory MyTracker.fromMap(Map<String, dynamic> m) => MyTracker(
    m['id'] as String,
    m['name'] as String,
    [for (final s in (m['symbols'] as List? ?? const [])) '$s'],
  );

  Map<String, dynamic> toMap() => {'id': id, 'name': name, 'symbols': symbols};
}
