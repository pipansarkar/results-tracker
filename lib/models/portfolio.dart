import 'dart:math' as math;

import 'models.dart';

// ---------------------------------------------------------------------------
// Portfolio calculations: sales (first in, first out), realised gains and tax
// by financial year, dividends, split / bonus adjustment, performance vs an
// index with the same money at the same times, and risk & mix.
// India's equity tax (FY25 onwards, unchanged for FY27): listed shares held
// over 12 months are long-term (12.5% above ₹1.25 lakh a year), otherwise
// short-term (20%). Estimates, not tax advice.
// ---------------------------------------------------------------------------

const stcgRate = 0.20, ltcgRate = 0.125, ltcgExemption = 125000.0;

/// One sale matched against the purchase it closes (first in, first out).
class RealisedSale {
  final String symbol;
  final double quantity, buyPrice, sellPrice;
  final DateTime? buyDate;
  final DateTime sellDate;
  const RealisedSale({
    required this.symbol,
    required this.quantity,
    required this.buyPrice,
    required this.sellPrice,
    required this.sellDate,
    this.buyDate,
  });
  double get gain => (sellPrice - buyPrice) * quantity;
  bool get longTerm =>
      buyDate != null && sellDate.difference(buyDate!).inDays > 365;

  /// Indian financial year of the sale, e.g. "FY27" (Apr 2026 - Mar 2027).
  String get fy => fyOf(sellDate);
}

String fyOf(DateTime d) {
  final end = d.month >= 4 ? d.year + 1 : d.year;
  return 'FY${(end % 100).toString().padLeft(2, '0')}';
}

/// Purchases still held and sales matched to purchases, oldest first.
(List<Lot> open, List<RealisedSale> realised) fifo(Holding h) {
  int byDate(Lot a, Lot b) =>
      (a.date ?? DateTime(1900)).compareTo(b.date ?? DateTime(1900));
  final open = [
    for (final l in [...h.lots]..sort(byDate)) [l.quantity, l],
  ];
  final realised = <RealisedSale>[];
  for (final s in [...h.sales]..sort(byDate)) {
    var left = s.quantity;
    for (final o in open) {
      if (left <= 1e-9) break;
      final have = o[0] as double;
      if (have <= 1e-9) continue;
      final lot = o[1] as Lot;
      final take = math.min(have, left);
      realised.add(
        RealisedSale(
          symbol: h.symbol,
          quantity: take,
          buyPrice: lot.price,
          sellPrice: s.price,
          buyDate: lot.date,
          sellDate: s.date ?? DateTime.now(),
        ),
      );
      o[0] = have - take;
      left -= take;
    }
  }
  return (
    [
      for (final o in open)
        if ((o[0] as double) > 1e-9)
          Lot(o[0] as double, (o[1] as Lot).price, (o[1] as Lot).date),
    ],
    realised,
  );
}

/// One financial year's realised gains and the tax on them.
class FyGains {
  final String fy;
  final double stcg, ltcg, dividends;
  const FyGains(this.fy, this.stcg, this.ltcg, [this.dividends = 0]);

  /// Short-term losses offset any gains; long-term losses only long-term gains.
  double get tax {
    var st = stcg, lt = ltcg;
    if (st < 0 && lt > 0) {
      lt = math.max(0, lt + st);
      st = 0;
    }
    return math.max(0.0, st) * stcgRate +
        math.max(0.0, lt - ltcgExemption) * ltcgRate;
  }
}

List<FyGains> gainsByYear(
  List<Holding> holdings, [
  Map<String, double> dividendsByFy = const {},
]) {
  final st = <String, double>{}, lt = <String, double>{};
  for (final h in holdings) {
    for (final r in fifo(h).$2) {
      final m = r.longTerm ? lt : st;
      m[r.fy] = (m[r.fy] ?? 0) + r.gain;
    }
  }
  final years = {...st.keys, ...lt.keys, ...dividendsByFy.keys}.toList()
    ..sort((a, b) => b.compareTo(a));
  return [
    for (final y in years)
      FyGains(y, st[y] ?? 0, lt[y] ?? 0, dividendsByFy[y] ?? 0),
  ];
}

/// Shares of `h` held at the start of day `d` (bought before, not yet sold).
double heldOn(Holding h, DateTime d) {
  double q = 0;
  for (final l in h.lots) {
    if (l.date == null || l.date!.isBefore(d)) q += l.quantity;
  }
  for (final s in h.sales) {
    if (s.date != null && s.date!.isBefore(d)) q -= s.quantity;
  }
  return math.max(0, q);
}

/// Dividends: received (ex-date passed while you held) and announced ahead.
class DividendView {
  final double received;
  final Map<String, double> byFy;
  final List<(String symbol, DateTime exDate, double perShare, double total)>
  upcoming,
  past;
  const DividendView({
    this.received = 0,
    this.byFy = const {},
    this.upcoming = const [],
    this.past = const [],
  });
}

DividendView dividendView(
  List<Holding> holdings,
  Map<String, List<Dividend>> divs,
  DateTime today,
) {
  double got = 0;
  final byFy = <String, double>{};
  final up = <(String, DateTime, double, double)>[];
  final past = <(String, DateTime, double, double)>[];
  for (final h in holdings) {
    for (final d in divs[h.symbol] ?? const <Dividend>[]) {
      if (d.amount <= 0) continue;
      if (d.exDate.isAfter(today)) {
        final q = h.quantity;
        if (q > 0) up.add((h.symbol, d.exDate, d.amount, q * d.amount));
        continue;
      }
      final q = heldOn(h, d.exDate);
      if (q <= 0) continue;
      got += q * d.amount;
      byFy[fyOf(d.exDate)] = (byFy[fyOf(d.exDate)] ?? 0) + q * d.amount;
      past.add((h.symbol, d.exDate, d.amount, q * d.amount));
    }
  }
  up.sort((a, b) => a.$2.compareTo(b.$2));
  past.sort((a, b) => b.$2.compareTo(a.$2));
  return DividendView(received: got, byFy: byFy, upcoming: up, past: past);
}

/// Share-count factor of a split / bonus announcement (1 if not one), e.g.
/// "Face Value Split (Sub-Division) - From Rs 10/- Per Share To Rs 2/-" = 5,
/// "Bonus 1:1" = 2, "Bonus 2:1" = 3 (2 new for every 1 held).
double splitFactor(String subject) {
  final s = subject.toLowerCase();
  if (s.contains('split') || s.contains('sub-division')) {
    final m = RegExp(
      r'(?:rs\.?|re\.?|₹)\s*(\d+(?:\.\d+)?)[^\d]+?(?:rs\.?|re\.?|₹)\s*(\d+(?:\.\d+)?)',
    ).firstMatch(s);
    if (m != null) {
      final a = double.parse(m.group(1)!), b = double.parse(m.group(2)!);
      if (a > 0 && b > 0 && a > b) return a / b;
    }
  }
  if (s.contains('bonus')) {
    final m = RegExp(r'(\d+)\s*:\s*(\d+)').firstMatch(s);
    if (m != null) {
      final a = double.parse(m.group(1)!), b = double.parse(m.group(2)!);
      if (b > 0) return (a + b) / b;
    }
  }
  return 1;
}

/// Lots and sales restated in today's shares after splits / bonuses that
/// happened after them (quantity x factor, price / factor), so they match
/// today's price and the split-adjusted price history.
Holding adjustForSplits(Holding h, List<CorpAction> actions) {
  final events = [
    for (final a in actions)
      if (splitFactor(a.subject) != 1) (a.exDate, splitFactor(a.subject)),
  ];
  if (events.isEmpty) return h;
  Lot adj(Lot l) {
    var f = 1.0;
    for (final (d, k) in events) {
      if (l.date != null && l.date!.isBefore(d)) f *= k;
    }
    return f == 1 ? l : Lot(l.quantity * f, l.price / f, l.date);
  }

  return h.copyWith(
    lots: [for (final l in h.lots) adj(l)],
    sales: [for (final s in h.sales) adj(s)],
  );
}

// ------------------------------------------------------------- performance

/// Weekly prices (split-adjusted) for some stocks and the indices.
class PriceHistory {
  final List<DateTime> weeks;
  final Map<String, List<double?>> stocks;
  final Map<String, List<double?>> indices; // n50, sc250, mc250, n500
  const PriceHistory(this.weeks, this.stocks, this.indices);
  static const empty = PriceHistory([], {}, {});
}

/// Value of your portfolio each week, and of the same money put into an
/// index on the same days (sales take the same share out of the index pot).
class PerformanceView {
  final List<DateTime> weeks;
  final List<double> value, invested;
  final Map<String, List<double>> bench;
  final double? twr; // time-weighted return %, since the first purchase
  final Map<String, double?> benchTwr;
  const PerformanceView({
    this.weeks = const [],
    this.value = const [],
    this.invested = const [],
    this.bench = const {},
    this.twr,
    this.benchTwr = const {},
  });
  bool get isEmpty => weeks.length < 2;
}

double? _priceAt(List<double?> s, int i) {
  for (var j = i; j >= 0; j--) {
    if (s[j] != null && s[j]! > 0) return s[j];
  }
  return null;
}

PerformanceView performance(List<Holding> holdings, PriceHistory px) {
  final dated = [
    for (final h in holdings)
      for (final l in h.lots)
        if (l.date != null) l.date!,
  ];
  if (px.weeks.length < 2 || dated.isEmpty) return const PerformanceView();
  final first = dated.reduce((a, b) => a.isBefore(b) ? a : b);
  var i0 = px.weeks.indexWhere((w) => !w.isBefore(first));
  if (i0 < 0) return const PerformanceView();
  i0 = math.max(0, i0 - 1);
  final weeks = px.weeks.sublist(i0);
  final value = <double>[], invested = <double>[];
  final units = {for (final k in px.indices.keys) k: 0.0};
  final bench = {for (final k in px.indices.keys) k: <double>[]};
  var growth = 1.0;
  final benchGrowth = {for (final k in px.indices.keys) k: 1.0};
  double prevValue = 0;
  final prevBench = {for (final k in px.indices.keys) k: 0.0};
  var prevWeek = DateTime(1900);
  for (var i = i0; i < px.weeks.length; i++) {
    final w = px.weeks[i];
    double v = 0, inv = 0, flow = 0;
    for (final h in holdings) {
      final s = px.stocks[h.symbol];
      final p = s == null ? null : _priceAt(s, i);
      final q = heldOn(h, w.add(const Duration(days: 1)));
      if (p != null) v += q * p;
      for (final l in h.lots) {
        if (l.date != null && !l.date!.isAfter(w)) {
          inv += l.quantity * l.price;
          if (l.date!.isAfter(prevWeek)) flow += l.quantity * l.price;
        }
      }
      for (final x in h.sales) {
        if (x.date != null && !x.date!.isAfter(w)) {
          inv -= x.quantity * x.price;
          if (x.date!.isAfter(prevWeek)) flow -= x.quantity * x.price;
        }
      }
    }
    // Time-weighted: growth of the pot this week, money added or taken out
    // this week excluded.
    if (prevValue > 0) growth *= (v - flow) / prevValue;
    for (final k in px.indices.keys) {
      final ix = _priceAt(px.indices[k]!, i);
      if (ix == null) {
        bench[k]!.add(bench[k]!.isEmpty ? 0 : bench[k]!.last);
        continue;
      }
      final before = units[k]! * ix;
      if (flow >= 0) {
        units[k] = units[k]! + flow / ix;
      } else if (before > 0) {
        units[k] = units[k]! * math.max(0, 1 + flow / before);
      }
      final bv = units[k]! * ix;
      if (prevBench[k]! > 0)
        benchGrowth[k] = benchGrowth[k]! * before / prevBench[k]!;
      prevBench[k] = bv;
      bench[k]!.add(bv);
    }
    value.add(v);
    invested.add(inv);
    prevValue = v;
    prevWeek = w;
  }
  return PerformanceView(
    weeks: weeks,
    value: value,
    invested: invested,
    bench: bench,
    twr: (growth - 1) * 100,
    benchTwr: {
      for (final k in benchGrowth.keys) k: (benchGrowth[k]! - 1) * 100,
    },
  );
}

// ------------------------------------------------------------- risk & mix

class RiskView {
  final double total;
  final List<(String symbol, double pct)> top;
  final double top1, top5;
  final Map<String, double> caps; // Large / Mid / Small / Micro / SME -> %
  final double? salesGrowth, profitGrowth, pe, peg, roce;
  final List<String> inRulesPicks, inMlPicks;
  final List<String> warnings;
  const RiskView({
    this.total = 0,
    this.top = const [],
    this.top1 = 0,
    this.top5 = 0,
    this.caps = const {},
    this.salesGrowth,
    this.profitGrowth,
    this.pe,
    this.peg,
    this.roce,
    this.inRulesPicks = const [],
    this.inMlPicks = const [],
    this.warnings = const [],
  });
}

String capBucket(double? mcCr, {bool sme = false}) {
  if (sme) return 'SME';
  if (mcCr == null) return 'Unknown';
  if (mcCr >= 100000) return 'Large';
  if (mcCr >= 30000) return 'Mid';
  if (mcCr >= 5000) return 'Small';
  return 'Micro';
}

RiskView riskView(
  List<Holding> holdings,
  Map<String, StockMetrics?> metrics, {
  Set<String> rulesPicks = const {},
  Set<String> mlPicks = const {},
}) {
  final val = <String, double>{};
  for (final h in holdings) {
    final p = metrics[h.symbol]?.price;
    final v = h.quantity * (p ?? h.avgPrice);
    if (v > 0) val[h.symbol] = v;
  }
  final total = val.values.fold(0.0, (a, b) => a + b);
  if (total <= 0) return const RiskView();
  final sorted = val.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top = [for (final e in sorted) (e.key, e.value / total * 100)];
  final caps = <String, double>{};
  double? wavg(double? Function(StockMetrics m) f, {bool positive = false}) {
    double s = 0, w = 0;
    for (final e in val.entries) {
      final m = metrics[e.key];
      final x = m == null ? null : f(m);
      if (x == null || (positive && x <= 0)) continue;
      s += x * e.value;
      w += e.value;
    }
    return w > 0 ? s / w : null;
  }

  for (final e in val.entries) {
    final m = metrics[e.key];
    final b = capBucket(m?.marketCap, sme: m?.sme ?? false);
    caps[b] = (caps[b] ?? 0) + e.value / total * 100;
  }
  // Portfolio P/E: total value / total earnings (harmonic), loss-makers out.
  double earn = 0, earnVal = 0;
  for (final e in val.entries) {
    final pe = metrics[e.key]?.pe;
    if (pe != null && pe > 0) {
      earn += e.value / pe;
      earnVal += e.value;
    }
  }
  final pe = earn > 0 ? earnVal / earn : null;
  final growth = wavg((m) => m.revGrowthTtm);
  final peg = pe != null && growth != null && growth >= 5 ? pe / growth : null;
  final warnings = <String>[
    if (top.first.$2 > 25)
      '${top.first.$1} is ${top.first.$2.round()}% of your portfolio: one bad result would hurt a lot',
    if (top.length >= 5 &&
        top.take(5).fold(0.0, (a, x) => a + x.$2) > 80 &&
        top.length > 5)
      'Your top 5 stocks are over 80% of the portfolio',
    if ((caps['Micro'] ?? 0) + (caps['SME'] ?? 0) > 50)
      'Over half is in micro and SME caps: bigger swings, harder to sell in a fall',
    if (val.length < 5) 'Only ${val.length} stocks: little spread of risk',
  ];
  return RiskView(
    total: total,
    top: top,
    top1: top.first.$2,
    top5: top.take(5).fold(0.0, (a, x) => a + x.$2),
    caps: caps,
    salesGrowth: growth,
    profitGrowth: wavg((m) => m.profitGrowthTtm),
    pe: pe,
    peg: peg,
    roce: wavg((m) => m.roce),
    inRulesPicks: [
      for (final s in val.keys)
        if (rulesPicks.contains(s)) s,
    ],
    inMlPicks: [
      for (final s in val.keys)
        if (mlPicks.contains(s)) s,
    ],
    warnings: warnings,
  );
}
