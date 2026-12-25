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
/// today's price and the split-adjusted price history. Brokers usually
/// report holdings already adjusted, so a purchase is restated only when its
/// price clearly matches the pre-split price then ([priceAt]: split-adjusted
/// price on a date); without price history nothing is changed.
Holding adjustForSplits(
  Holding h,
  List<CorpAction> actions, {
  double? Function(DateTime d)? priceAt,
}) {
  final events = [
    for (final a in actions)
      if (splitFactor(a.subject) != 1) (a.exDate, splitFactor(a.subject)),
  ];
  if (events.isEmpty || priceAt == null) return h;
  Lot adj(Lot l) {
    if (l.date == null) return l;
    var f = 1.0;
    for (final (d, k) in events) {
      if (l.date!.isBefore(d)) f *= k;
    }
    if (f == 1) return l;
    final then = priceAt(l.date!);
    // Entered at the pre-split price (about f x the adjusted price then)?
    if (then == null || l.price / then < math.sqrt(f)) return l;
    return Lot(l.quantity * f, l.price / f, l.date);
  }

  return h.copyWith(
    lots: [for (final l in h.lots) adj(l)],
    sales: [for (final s in h.sales) adj(s)],
  );
}

/// Split-adjusted price of a stock on or before a date, from weekly history.
double? Function(DateTime) priceLookup(PriceHistory px, String symbol) {
  final s = px.stocks[symbol];
  return (DateTime d) {
    if (s == null) return null;
    double? v;
    for (var i = 0; i < px.weeks.length && i < s.length; i++) {
      if (px.weeks[i].isAfter(d.add(const Duration(days: 6)))) break;
      if (s[i] != null) v = s[i];
    }
    return v;
  };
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

  /// Weekly returns of your portfolio (money added / taken out excluded)
  /// and of each index, aligned.
  final List<double> returns;
  final Map<String, List<double>> benchReturns;
  const PerformanceView({
    this.returns = const [],
    this.benchReturns = const {},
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
  final rets = <double>[];
  final bRets = {for (final k in px.indices.keys) k: <double>[]};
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
    if (prevValue > 0) {
      growth *= (v - flow) / prevValue;
      rets.add((v - flow) / prevValue - 1);
      for (final k in px.indices.keys) {
        final a = _priceAt(px.indices[k]!, i),
            b = _priceAt(px.indices[k]!, i - 1);
        bRets[k]!.add(a != null && b != null && b > 0 ? a / b - 1 : 0);
      }
    }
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
    returns: rets,
    benchReturns: bRets,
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

// ------------------------------------------------------------ risk stats

/// Risk of your portfolio from its weekly returns (annualised).
class RiskStats {
  final double volatility, maxDrawdown, sharpe, sortino;
  final double? beta;
  final DateTime? worstFrom, worstTo;
  final int weeks;
  const RiskStats({
    required this.volatility,
    required this.maxDrawdown,
    required this.sharpe,
    required this.sortino,
    required this.weeks,
    this.beta,
    this.worstFrom,
    this.worstTo,
  });
}

const riskFreeRate = 0.065; // about India's 1-year T-bill

double _mean(List<double> x) =>
    x.isEmpty ? 0 : x.reduce((a, b) => a + b) / x.length;

RiskStats? riskStats(PerformanceView p, {String bench = 'n50'}) {
  final r = p.returns;
  if (r.length < 12) return null;
  final m = _mean(r);
  final sd = math.sqrt(_mean([for (final x in r) (x - m) * (x - m)]));
  final down = [
    for (final x in r)
      if (x < 0) x * x,
  ];
  final dd = math.sqrt(
    down.isEmpty ? 0 : down.reduce((a, b) => a + b) / r.length,
  );
  final annRet = math.pow(1 + m, 52) - 1;
  final vol = sd * math.sqrt(52);
  // Max drawdown on the time-weighted growth line (week i of returns ends
  // at weeks[i + 1]).
  var g = 1.0, peak = 1.0, worst = 0.0;
  var iPeak = 0, wFrom = 0, wTo = 0;
  for (var i = 0; i < r.length; i++) {
    g *= 1 + r[i];
    if (g > peak) {
      peak = g;
      iPeak = i + 1;
    }
    final d = g / peak - 1;
    if (d < worst) {
      worst = d;
      wFrom = iPeak;
      wTo = i + 1;
    }
  }
  double? beta;
  final b = p.benchReturns[bench];
  if (b != null && b.length == r.length) {
    final mb = _mean(b);
    final varB = _mean([for (final x in b) (x - mb) * (x - mb)]);
    if (varB > 0) {
      beta =
          _mean([for (var i = 0; i < r.length; i++) (r[i] - m) * (b[i] - mb)]) /
          varB;
    }
  }
  final w = p.weeks;
  return RiskStats(
    volatility: vol * 100,
    maxDrawdown: worst * 100,
    sharpe: vol > 0 ? (annRet - riskFreeRate) / vol : 0,
    sortino: dd > 0 ? (annRet - riskFreeRate) / (dd * math.sqrt(52)) : 0,
    beta: beta,
    weeks: r.length,
    worstFrom: worst < 0 && wFrom < w.length ? w[wFrom] : null,
    worstTo: worst < 0 && wTo < w.length ? w[wTo] : null,
  );
}

/// Pairs of holdings whose weekly moves were closely linked over the last
/// year (correlation >= [min]): together they are more like one bet.
List<(String, String, double)> correlatedPairs(
  List<String> symbols,
  PriceHistory px, {
  double min = 0.7,
  int weeks = 52,
}) {
  List<double>? rets(String s) {
    final c = px.stocks[s];
    if (c == null || c.length < weeks + 1) return null;
    final t = c.sublist(c.length - weeks - 1);
    if (t.any((v) => v == null || v <= 0)) return null;
    return [for (var i = 1; i < t.length; i++) t[i]! / t[i - 1]! - 1];
  }

  final r = {for (final s in symbols) s: rets(s)};
  final out = <(String, String, double)>[];
  for (var i = 0; i < symbols.length; i++) {
    for (var j = i + 1; j < symbols.length; j++) {
      final a = r[symbols[i]], b = r[symbols[j]];
      if (a == null || b == null) continue;
      final ma = _mean(a), mb = _mean(b);
      double cov = 0, va = 0, vb = 0;
      for (var k = 0; k < a.length; k++) {
        cov += (a[k] - ma) * (b[k] - mb);
        va += (a[k] - ma) * (a[k] - ma);
        vb += (b[k] - mb) * (b[k] - mb);
      }
      if (va > 0 && vb > 0) {
        final c = cov / math.sqrt(va * vb);
        if (c >= min) out.add((symbols[i], symbols[j], c));
      }
    }
  }
  out.sort((x, y) => y.$3.compareTo(x.$3));
  return out;
}

/// A range for your portfolio's value in [years] years, by replaying your
/// own past weekly returns in random order (bootstrap). Not a forecast: it
/// assumes the future swings like your past did.
(double p10, double p50, double p90)? projection(
  List<double> weekly,
  double start, {
  int years = 5,
  int paths = 2000,
  int seed = 1,
}) {
  if (weekly.length < 26 || start <= 0) return null;
  final rnd = math.Random(seed);
  final ends = <double>[];
  for (var p = 0; p < paths; p++) {
    var v = start;
    for (var w = 0; w < 52 * years; w++) {
      v *= 1 + weekly[rnd.nextInt(weekly.length)];
    }
    ends.add(v);
  }
  ends.sort();
  double q(double f) => ends[(f * (ends.length - 1)).round()];
  return (q(0.10), q(0.50), q(0.90));
}

// ----------------------------------------------- sizing & sell discipline

/// Growth-investor position rules: trim a stock over 12% back toward 8%;
/// review one 8%+ below your average cost (O'Neil's loss limit); consider
/// adding to a winner that's still small and still growing 25%+.
class SizingAlert {
  final String symbol, kind, text; // kind: trim | loss | add
  const SizingAlert(this.symbol, this.kind, this.text);
}

const maxWeight = 12.0, trimTo = 8.0, lossLimit = 8.0;

List<SizingAlert> sizingAlerts(
  List<Holding> holdings,
  Map<String, StockMetrics?> metrics,
) {
  final val = <String, double>{};
  for (final h in holdings) {
    final p = metrics[h.symbol]?.price;
    if (p != null && h.quantity > 0) val[h.symbol] = h.quantity * p;
  }
  final total = val.values.fold(0.0, (a, b) => a + b);
  if (total <= 0) return const [];
  final out = <SizingAlert>[];
  for (final h in holdings) {
    final v = val[h.symbol];
    final m = metrics[h.symbol];
    if (v == null || m?.price == null || h.avgPrice <= 0) continue;
    final w = v / total * 100;
    final chg = (m!.price! / h.avgPrice - 1) * 100;
    if (w > maxWeight && val.length > 1) {
      final sell = (w - trimTo) / 100 * total;
      out.add(
        SizingAlert(
          h.symbol,
          'trim',
          '${w.round()}% of your portfolio: trimming about ₹${sell.round()} brings it back to ${trimTo.round()}%',
        ),
      );
    }
    if (chg <= -lossLimit) {
      out.add(
        SizingAlert(
          h.symbol,
          'loss',
          '${chg.round()}% below your average cost: growth investors cut losers at about 8% unless the story is intact',
        ),
      );
    }
    final g = m.revGrowthTtm ?? m.revGrowth;
    if (chg >= 20 &&
        w < trimTo &&
        g != null &&
        g >= 25 &&
        m.guidanceDir != -1) {
      out.add(
        SizingAlert(
          h.symbol,
          'add',
          'Up ${chg.round()}%, still growing ${g.round()}% and only ${w.toStringAsFixed(1)}% of the portfolio: a winner you could add to',
        ),
      );
    }
  }
  const order = {'loss': 0, 'trim': 1, 'add': 2};
  out.sort((a, b) => order[a.kind]!.compareTo(order[b.kind]!));
  return out;
}

// --------------------------------------------------- tax-loss harvesting

/// Before 31 March: losses you could book to cancel this year's gains, and
/// long-term gains you could book tax-free within the ₹1.25 lakh exemption
/// (sell and buy back: your cost resets higher). Shares bought before
/// 31 Jan 2018 count long-term gains from the higher of your cost and that
/// day's price (grandfathering, capped at the sale price).
class HarvestItem {
  final String symbol;
  final double quantity, gain;
  final bool longTerm, grandfathered;
  const HarvestItem(
    this.symbol,
    this.quantity,
    this.gain,
    this.longTerm, [
    this.grandfathered = false,
  ]);
}

class HarvestPlan {
  final List<HarvestItem> losses, gainsToBook;
  final double realisedSt, realisedLt, taxSaved, exemptionLeft;
  final int daysLeft;
  const HarvestPlan({
    this.losses = const [],
    this.gainsToBook = const [],
    this.realisedSt = 0,
    this.realisedLt = 0,
    this.taxSaved = 0,
    this.exemptionLeft = ltcgExemption,
    this.daysLeft = 0,
  });
}

final _grandfatherDate = DateTime(2018, 1, 31);

/// Long-term cost per share under grandfathering.
double grandfatheredCost(
  double cost,
  double? fmv2018,
  double sale,
  DateTime? bought,
) {
  if (bought == null || !bought.isBefore(_grandfatherDate) || fmv2018 == null) {
    return cost;
  }
  return math.max(cost, math.min(fmv2018, sale));
}

HarvestPlan harvestPlan(
  List<Holding> holdings,
  Map<String, double?> prices,
  DateTime today, {
  Map<String, double> fmv2018 = const {},
}) {
  final fy = fyOf(today);
  final done =
      gainsByYear(holdings).where((y) => y.fy == fy).firstOrNull ??
      FyGains(fy, 0, 0);
  final losses = <HarvestItem>[], gains = <HarvestItem>[];
  for (final h in holdings) {
    final p = prices[h.symbol];
    if (p == null) continue;
    for (final l in h.openLots) {
      final long = l.date != null && today.difference(l.date!).inDays > 365;
      final cost = long
          ? grandfatheredCost(l.price, fmv2018[h.symbol], p, l.date)
          : l.price;
      final g = (p - cost) * l.quantity;
      final gf = cost != l.price;
      if (g < -1000) {
        losses.add(HarvestItem(h.symbol, l.quantity, g, long, gf));
      } else if (g > 0 && long) {
        gains.add(HarvestItem(h.symbol, l.quantity, g, true, gf));
      }
    }
  }
  losses.sort((a, b) => a.gain.compareTo(b.gain));
  // Tax saved by booking the losses against this year's gains (long-term
  // losses only offset long-term gains).
  final stLoss = losses
      .where((x) => !x.longTerm)
      .fold(0.0, (a, x) => a + x.gain);
  final ltLoss = losses
      .where((x) => x.longTerm)
      .fold(0.0, (a, x) => a + x.gain);
  final after = FyGains(
    fy,
    done.stcg + stLoss,
    done.ltcg > 0 ? math.max(0.0, done.ltcg + ltLoss) : done.ltcg,
  );
  final saved = math.max(0.0, done.tax - after.tax);
  // Long-term gains that fit in what's left of the exemption.
  final left = math.max(0.0, ltcgExemption - math.max(0.0, done.ltcg));
  gains.sort((a, b) => a.gain.compareTo(b.gain));
  final book = <HarvestItem>[];
  var room = left;
  for (final x in gains) {
    if (room <= 0) break;
    if (x.gain <= room) {
      book.add(x);
      room -= x.gain;
    } else {
      final part = (x.quantity * room / x.gain).floorToDouble();
      if (part >= 1) {
        book.add(
          HarvestItem(
            x.symbol,
            part,
            x.gain / x.quantity * part,
            true,
            x.grandfathered,
          ),
        );
      }
      room = 0;
    }
  }
  final end = DateTime(today.month >= 4 ? today.year + 1 : today.year, 3, 31);
  return HarvestPlan(
    losses: losses,
    gainsToBook: book,
    realisedSt: done.stcg,
    realisedLt: done.ltcg,
    taxSaved: saved,
    exemptionLeft: left,
    daysLeft: end.difference(today).inDays,
  );
}

// ------------------------------------------------------------- buy dates

/// A likely buy date for a purchase with no date: the most recent week the
/// (split-adjusted) price was within [tolerance] of what you paid. Null if
/// the price never came that close in the history (then pick it yourself).
(DateTime, double)? suggestBuyDate(
  double paid,
  PriceHistory px,
  String symbol, {
  double tolerance = 0.03,
}) {
  final s = px.stocks[symbol];
  if (s == null || paid <= 0) return null;
  for (var i = math.min(s.length, px.weeks.length) - 1; i >= 0; i--) {
    final v = s[i];
    if (v != null && v > 0 && (v / paid - 1).abs() <= tolerance) {
      return (px.weeks[i], v);
    }
  }
  return null;
}

/// Purchases without a buy date: (symbol, index in lots, lot).
List<(String, int, Lot)> undatedLots(List<Holding> holdings) => [
  for (final h in holdings)
    for (final (i, l) in h.lots.indexed)
      if (l.date == null) (h.symbol, i, l),
];

// ------------------------------------------------------ results scorecard

/// How one holding's latest results compare: 'Beat' / 'Met' / 'Missed' its
/// yearly sales guidance (±3 points), or without guidance 'Strong' (sales
/// 20%+ and profit up), 'Weak' (sales under 10% or profit down), 'Steady';
/// 'Waiting' if it hasn't reported this season yet.
String resultVerdict(StockMetrics? m, String? season) {
  if (m == null || season == null || m.period != season) return 'Waiting';
  final rev = m.revGrowth, pat = m.profitGrowth, g = m.guidedRevGrowth;
  if (rev == null) return 'Steady';
  if (g != null) {
    if (rev >= g + 3) return 'Beat';
    if (rev >= g - 3) return 'Met';
    return 'Missed';
  }
  if (rev >= 20 && (pat ?? 0) >= 0) return 'Strong';
  if (rev < 10 || (pat != null && pat < 0)) return 'Weak';
  return 'Steady';
}

class SeasonScore {
  final String season;
  final int total;
  final Map<String, int> counts;
  final double? medianSales, medianProfit;
  final List<(String, String, StockMetrics?)> rows; // symbol, verdict, metrics
  const SeasonScore(
    this.season,
    this.total,
    this.counts,
    this.medianSales,
    this.medianProfit,
    this.rows,
  );
  int get reported => total - (counts['Waiting'] ?? 0);
}

double? _median(List<double> v) {
  if (v.isEmpty) return null;
  final s = [...v]..sort();
  return s.length.isOdd
      ? s[s.length ~/ 2]
      : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
}

SeasonScore seasonScore(
  List<Holding> holdings,
  Map<String, StockMetrics?> metrics,
  String season,
) {
  const order = [
    'Missed',
    'Weak',
    'Met',
    'Steady',
    'Beat',
    'Strong',
    'Waiting',
  ];
  final rows = [
    for (final h in holdings)
      (h.symbol, resultVerdict(metrics[h.symbol], season), metrics[h.symbol]),
  ]..sort((a, b) => order.indexOf(a.$2).compareTo(order.indexOf(b.$2)));
  final counts = <String, int>{};
  for (final r in rows) {
    counts[r.$2] = (counts[r.$2] ?? 0) + 1;
  }
  final done = [
    for (final r in rows)
      if (r.$2 != 'Waiting') r.$3,
  ];
  return SeasonScore(
    season,
    rows.length,
    counts,
    _median([
      for (final m in done)
        if (m?.revGrowth != null) m!.revGrowth!,
    ]),
    _median([
      for (final m in done)
        if (m?.profitGrowth != null) m!.profitGrowth!,
    ]),
    rows,
  );
}
