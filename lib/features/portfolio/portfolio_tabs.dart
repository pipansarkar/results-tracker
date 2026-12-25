import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../models/portfolio.dart';
import '../../widgets/common.dart';
import '../holdings/holding_pages.dart' show MissingDatesBanner;

const _growthBar = 25.0; // the picker's sales-growth bar
const _indexNames = {
  'n50': 'Nifty 50',
  'sc250': 'Smallcap 250',
  'mc250': 'Microcap 250',
  'n500': 'Nifty 500',
};

String _pct(double? v, {bool sign = true}) => v == null
    ? '—'
    : '${sign && v > 0 ? '+' : ''}${v.toStringAsFixed(v.abs() < 10 ? 1 : 0)}%';

String _inr(double v) => rupees(v);

Color? _signColor(double? v) =>
    v == null || v.abs() < 0.5 ? null : (v > 0 ? gainColor : lossColor);

Widget _empty(String msg) =>
    EmptyState(icon: Icons.account_balance_wallet_outlined, message: msg);

class _Card extends StatelessWidget {
  const _Card({
    required this.title,
    required this.child,
    this.sub,
    this.folded = false,
  });
  final String title;
  final String? sub;
  final Widget child;

  /// Secondary cards: one tappable line until opened (keeps tabs short).
  final bool folded;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    if (folded) {
      return Card(
        margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: ExpansionTile(
          shape: const Border(),
          title: Text(title, style: text.titleSmall),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (sub != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(sub!, style: text.bodySmall),
              ),
            child,
          ],
        ),
      );
    }
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: text.titleMedium),
            if (sub != null) ...[
              const SizedBox(height: 2),
              Text(sub!, style: text.bodySmall),
            ],
            const SizedBox(height: 10),
            child,
          ],
        ),
      ),
    );
  }
}

Widget _stat(BuildContext context, String label, String value, {Color? color}) {
  final text = Theme.of(context).textTheme;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: text.bodySmall),
      Text(
        value,
        style: text.titleMedium?.copyWith(
          color: color,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

String _key(List<Holding> hs) =>
    ([for (final h in hs) h.symbol]..sort()).join(',');

/// Holdings with split / bonus adjustment (only purchases entered at the
/// pre-split price; needs the price history, loaded once per portfolio).
List<Holding> _adjusted(WidgetRef ref, List<Holding> hs) {
  final px = ref.watch(priceHistoryProvider(_key(hs))).value;
  return [
    for (final h in hs)
      adjustForSplits(
        h,
        ref.watch(companyProvider(h.symbol)).value?.corpActions ?? const [],
        priceAt: px == null ? null : priceLookup(px, h.symbol),
      ),
  ];
}

// =============================================================== Tracking

/// Each holding the way a growth investor tracks it: sales growth vs the
/// 25% bar and vs what management guided, tone, guidance raised / cut, and
/// the next results / concall date.
class TrackingTab extends ConsumerWidget {
  const TrackingTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hs = [
      for (final h in ref.watch(holdingsProvider))
        if (h.quantity > 1e-9) h,
    ];
    if (hs.isEmpty) return _empty('Add holdings to track them here.');
    final names = {
      for (final c
          in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c.name,
    };
    final now = DateTime.now();
    final next = <String, CalendarEvent>{};
    for (final d
        in ref.watch(calendarProvider).value ?? const <CalendarDay>[]) {
      if (d.date.isBefore(DateTime(now.year, now.month, now.day))) continue;
      for (final e in d.events) {
        if (hs.any((h) => h.symbol == e.symbol) &&
            (next[e.symbol] == null || e.date.isBefore(next[e.symbol]!.date))) {
          next[e.symbol] = e;
        }
      }
    }
    final rows = [
      for (final h in hs) (h, ref.watch(metricsProvider(h.symbol))),
    ];
    String status(StockMetrics? m) {
      if (m == null) return 'No data yet';
      if (m.guidanceDir == -1) return 'Guidance cut';
      final g = m.revGrowthTtm ?? m.revGrowth;
      if (g != null && g < _growthBar) return 'Growth under 25%';
      if (m.guidedRevGrowth != null &&
          m.revGrowth != null &&
          m.revGrowth! < m.guidedRevGrowth! - 8) {
        return 'Behind guidance';
      }
      return 'On track';
    }

    int rank(String s) => switch (s) {
      'Guidance cut' => 0,
      'Growth under 25%' => 1,
      'Behind guidance' => 2,
      'No data yet' => 4,
      _ => 3,
    };
    rows.sort((a, b) => rank(status(a.$2)).compareTo(rank(status(b.$2))));
    final flagged = rows.where((r) => rank(status(r.$2)) < 3).length;
    final dividends = dividendView(hs, {
      for (final h in hs)
        h.symbol:
            ref.watch(companyProvider(h.symbol)).value?.dividends ?? const [],
    }, now);
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Text(
            flagged == 0
                ? 'All ${rows.length} holdings on track. You get an alert if '
                      'sales growth drops below 25% or guidance is cut.'
                : '$flagged of ${rows.length} need a look. Alerts come when '
                      'sales growth drops below 25% or guidance is cut.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        _SeasonScoreCard(hs, names, next),
        _ReviewCard(hs),
        _FilingsCard(hs, names),
        for (final (h, m) in rows)
          _TrackTile(
            symbol: h.symbol,
            name: names[h.symbol],
            m: m,
            status: status(m),
            next: next[h.symbol],
          ),
        if (dividends.upcoming.isNotEmpty)
          _Card(
            folded: true,
            title: 'Dividends coming',
            child: Column(
              children: [
                for (final (s, d, per, tot) in dividends.upcoming)
                  _line(
                    context,
                    '${names[s] ?? s} · ex ${dayFormat.format(d)}',
                    '₹${per.toStringAsFixed(2)}/sh · ${_inr(tot)}',
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

Widget _line(BuildContext context, String a, String b, {Color? color}) =>
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(a, style: Theme.of(context).textTheme.bodyMedium),
          ),
          Text(
            b,
            style: TextStyle(fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );

class _TrackTile extends StatelessWidget {
  const _TrackTile({
    required this.symbol,
    required this.status,
    this.name,
    this.m,
    this.next,
  });
  final String symbol, status;
  final String? name;
  final StockMetrics? m;
  final CalendarEvent? next;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final color = switch (status) {
      'On track' => gainColor,
      'No data yet' => Colors.grey,
      'Behind guidance' => const Color(0xFFD97706),
      _ => lossColor,
    };
    final m = this.m;
    final bits = [
      if (m?.period != null) m!.period!,
      'Sales ${_pct(m?.revGrowth)} qtr · ${_pct(m?.revGrowthTtm)} 12m',
      if (m?.guidedRevGrowth != null)
        'Guided ${m!.guidedRevGrowth!.toStringAsFixed(0)}%',
      if (m?.callTone != null)
        'Tone ${m!.callTone! > 0
            ? 'positive'
            : m.callTone! < 0
            ? 'cautious'
            : 'neutral'}',
      if ((m?.guidanceRaises ?? 0) > 0) 'Guidance raised',
      if (next != null)
        '${next!.type == EventType.concall ? 'Concall' : 'Results'} ${dayFormat.format(next!.date)}',
    ];
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: ListTile(
        onTap: () => context.push('/company/$symbol'),
        title: Text(name ?? symbol, overflow: TextOverflow.ellipsis),
        subtitle: Text(bits.join(' · '), style: text.bodySmall),
        trailing: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            status,
            style: text.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================ Performance

class PerformanceTab extends ConsumerStatefulWidget {
  const PerformanceTab({super.key});

  @override
  ConsumerState<PerformanceTab> createState() => _PerformanceTabState();
}

class _PerformanceTabState extends ConsumerState<PerformanceTab> {
  String _bench = 'n50';

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(holdingsProvider);
    if (all.isEmpty) return _empty('Add holdings to see how they did.');
    final hs = _adjusted(ref, all);
    final px = ref.watch(priceHistoryProvider(_key(all)));
    return px.when(
      loading: () => loading,
      error: asyncError,
      data: (px) {
        final perf = performance(hs, px);
        if (perf.isEmpty) {
          return ListView(
            children: [
              _empty(
                'Add buy dates to your purchases to see performance over time.',
              ),
              const MissingDatesBanner(),
            ],
          );
        }
        final text = Theme.of(context).textTheme;
        final last = perf.value.last, inv = perf.invested.last;
        final b = perf.bench[_bench] ?? const <double>[];
        final benchLast = b.isEmpty ? null : b.last;
        // Per holding: gain since bought (today's price, split-adjusted).
        final per = <(String, double, double)>[];
        for (final h in hs) {
          if (h.quantity <= 1e-9) continue;
          final p = ref.watch(metricsProvider(h.symbol))?.price;
          if (p == null || h.invested <= 0) continue;
          per.add((
            h.symbol,
            h.quantity * p - h.invested,
            (p / h.avgPrice - 1) * 100,
          ));
        }
        per.sort((a, b) => b.$3.compareTo(a.$3));
        // Month by month (from the weekly values, money added excluded).
        final months = <String, (double, double)>{};
        for (var i = 1; i < perf.weeks.length; i++) {
          final k =
              '${perf.weeks[i].year}-${perf.weeks[i].month.toString().padLeft(2, '0')}';
          final flow = perf.invested[i] - perf.invested[i - 1];
          final g = perf.value[i] - perf.value[i - 1] - flow;
          final prev = months[k];
          months[k] = ((prev?.$1 ?? 0) + g, prev?.$2 ?? perf.value[i - 1]);
        }
        final monthRows = months.entries.toList().reversed.take(12).toList();
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            _Card(
              title: 'Your money vs the market',
              sub:
                  'Your portfolio each week vs the same money put into the index '
                  'on the same days.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 20,
                    runSpacing: 8,
                    children: [
                      _stat(context, 'Value', _inr(last)),
                      _stat(
                        context,
                        'Gain',
                        _inr(last - inv),
                        color: _signColor(last - inv),
                      ),
                      _stat(
                        context,
                        'Your return',
                        _pct(perf.twr),
                        color: _signColor(perf.twr),
                      ),
                      _stat(
                        context,
                        _indexNames[_bench]!,
                        _pct(perf.benchTwr[_bench]),
                        color: _signColor(perf.benchTwr[_bench]),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Wrap(
                      spacing: 6,
                      children: [
                        for (final k in _indexNames.keys)
                          if ((perf.bench[k] ?? const []).any((v) => v > 0))
                            ChoiceChip(
                              label: Text(_indexNames[k]!),
                              selected: _bench == k,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) => setState(() => _bench = k),
                            ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  _ValueChart(perf: perf, bench: _bench),
                  if (benchLast != null && benchLast > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        last >= benchLast
                            ? 'You are ${_inr(last - benchLast)} ahead of ${_indexNames[_bench]}.'
                            : 'You are ${_inr(benchLast - last)} behind ${_indexNames[_bench]}.',
                        style: text.bodySmall?.copyWith(
                          color: _signColor(last - benchLast),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Return is time-weighted: money you add or take out '
                      'doesn\'t count as gain. Dividends not included.',
                      style: text.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            if (per.isNotEmpty)
              _Card(
                folded: true,
                title: 'Best and worst',
                child: Column(
                  children: [
                    for (final (s, g, p) in [
                      ...per.take(3),
                      if (per.length > 3)
                        ...per.reversed.take(3).toList().reversed,
                    ])
                      _line(
                        context,
                        s,
                        '${_pct(p)} · ${_inr(g)}',
                        color: _signColor(p),
                      ),
                  ],
                ),
              ),
            if (projection(perf.returns, last) case final pr?)
              MoreDetails(
                title: 'Where could it be in 5 years?',
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _line(
                          context,
                          'Bad case (1 in 10 worse)',
                          _inr(pr.$1),
                          color: _signColor(pr.$1 - last),
                        ),
                        _line(
                          context,
                          'Middle',
                          _inr(pr.$2),
                          color: _signColor(pr.$2 - last),
                        ),
                        _line(
                          context,
                          'Good case (1 in 10 better)',
                          _inr(pr.$3),
                          color: _signColor(pr.$3 - last),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Replays your own past weekly ups and downs in random '
                          'order 2,000 times (no money added). Not a forecast: '
                          'the future won\'t swing exactly like your past.',
                          style: text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            if (monthRows.isNotEmpty)
              MoreDetails(
                title: 'Month by month',
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        for (final e in monthRows)
                          _line(
                            context,
                            e.key,
                            '${_inr(e.value.$1)}'
                            '${e.value.$2 > 0 ? ' · ${_pct(e.value.$1 / e.value.$2 * 100)}' : ''}',
                            color: _signColor(e.value.$1),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class _ValueChart extends StatelessWidget {
  const _ValueChart({required this.perf, required this.bench});
  final PerformanceView perf;
  final String bench;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    LineChartBarData line(List<double> ys, Color c, {bool dashed = false}) =>
        LineChartBarData(
          spots: [
            for (var i = 0; i < ys.length; i++)
              if (ys[i] > 0) FlSpot(i.toDouble(), ys[i] / 1e5),
          ],
          color: c,
          barWidth: dashed ? 1.5 : 2.5,
          dashArray: dashed ? [5, 4] : null,
          isCurved: true,
          preventCurveOverShooting: true,
          dotData: const FlDotData(show: false),
        );
    final b = perf.bench[bench] ?? const <double>[];
    return SizedBox(
      height: 200,
      child: LineChart(
        LineChartData(
          lineBarsData: [
            line(perf.value, scheme.primary),
            if (b.isNotEmpty) line(b, Colors.grey, dashed: true),
            line(
              perf.invested,
              scheme.outline.withValues(alpha: 0.6),
              dashed: true,
            ),
          ],
          gridData: const FlGridData(show: true, drawVerticalLine: false),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            rightTitles: const AxisTitles(
              sideTitles: SideTitles(showTitles: false),
            ),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 40,
                getTitlesWidget: (v, _) => Text(
                  '${v.toStringAsFixed(v < 10 ? 1 : 0)}L',
                  style: const TextStyle(fontSize: 10),
                ),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 22,
                interval: (perf.weeks.length / 4).ceilToDouble().clamp(1, 1e9),
                getTitlesWidget: (v, _) {
                  final i = v.toInt();
                  if (i < 0 || i >= perf.weeks.length) {
                    return const SizedBox.shrink();
                  }
                  final d = perf.weeks[i];
                  return Text(
                    "${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][d.month - 1]} '${d.year % 100}",
                    style: const TextStyle(fontSize: 10),
                  );
                },
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) => const Color(0xEE1F2937),
              getTooltipItems: (spots) => [
                for (final s in spots)
                  LineTooltipItem(
                    '${switch (s.barIndex) {
                      0 => 'You',
                      1 when b.isNotEmpty => _indexNames[bench]!,
                      _ => 'Invested',
                    }} ₹${s.y.toStringAsFixed(2)}L',
                    TextStyle(
                      color: Color.lerp(s.bar.color, Colors.white, 0.45),
                      fontWeight: FontWeight.w700,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ==================================================================== P&L

class PnlTab extends ConsumerWidget {
  const PnlTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(holdingsProvider);
    if (all.isEmpty) return _empty('Add holdings and record sales to see P&L.');
    final hs = _adjusted(ref, all);
    final now = DateTime.now();
    final div = dividendView(hs, {
      for (final h in hs)
        h.symbol:
            ref.watch(companyProvider(h.symbol)).value?.dividends ?? const [],
    }, now);
    final years = gainsByYear(hs, div.byFy);
    final sales = [for (final h in hs) ...fifo(h).$2]
      ..sort((a, b) => b.sellDate.compareTo(a.sellDate));
    double unreal = 0;
    for (final h in hs) {
      final p = ref.watch(metricsProvider(h.symbol))?.price;
      if (p != null) unreal += h.quantity * p - h.invested;
    }
    final realised = sales.fold<double>(0, (a, r) => a + r.gain);
    final thisFy = fyOf(now);
    final cur =
        years.where((y) => y.fy == thisFy).firstOrNull ?? FyGains(thisFy, 0, 0);
    final text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _Card(
          title: 'Profit & loss',
          child: Wrap(
            spacing: 20,
            runSpacing: 8,
            children: [
              _stat(
                context,
                'Booked (sold)',
                _inr(realised),
                color: _signColor(realised),
              ),
              _stat(
                context,
                'On paper (held)',
                _inr(unreal),
                color: _signColor(unreal),
              ),
              _stat(context, 'Dividends received', _inr(div.received)),
            ],
          ),
        ),
        _Card(
          title: 'Tax this year ($thisFy)',
          sub:
              'Short-term (held 12 months or less) 20%; long-term 12.5% above '
              '₹1.25 lakh a year. Estimate, not tax advice.',
          child: Column(
            children: [
              _line(
                context,
                'Short-term gains',
                _inr(cur.stcg),
                color: _signColor(cur.stcg),
              ),
              _line(
                context,
                'Long-term gains',
                _inr(cur.ltcg),
                color: _signColor(cur.ltcg),
              ),
              _line(
                context,
                'Long-term exemption left',
                _inr(
                  (ltcgExemption - (cur.ltcg > 0 ? cur.ltcg : 0)).clamp(
                    0,
                    ltcgExemption,
                  ),
                ),
              ),
              _line(context, 'Estimated tax', _inr(cur.tax)),
            ],
          ),
        ),
        _HarvestCard(hs),
        if (years.isNotEmpty)
          _Card(
            folded: true,
            title: 'By financial year',
            child: Column(
              children: [
                for (final y in years)
                  _line(
                    context,
                    '${y.fy} · ST ${_inr(y.stcg)} · LT ${_inr(y.ltcg)}'
                        '${y.dividends > 0 ? ' · Div ${_inr(y.dividends)}' : ''}',
                    'Tax ${_inr(y.tax)}',
                  ),
              ],
            ),
          ),
        if (sales.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Text(
              'No sales recorded. To record one, open a holding on the '
              'Holdings tab (Edit) and use "Record sale".',
              style: text.bodySmall,
            ),
          )
        else
          MoreDetails(
            title: 'All sales (${sales.length})',
            children: [
              for (final r in sales)
                ListTile(
                  dense: true,
                  title: Text(
                    '${r.symbol} · ${r.quantity.toStringAsFixed(0)} @ ₹${r.sellPrice.toStringAsFixed(2)}',
                  ),
                  subtitle: Text(
                    '${dayFormat.format(r.sellDate)} · bought ₹${r.buyPrice.toStringAsFixed(2)}'
                    '${r.buyDate != null ? ' on ${dayFormat.format(r.buyDate!)}' : ''} · '
                    '${r.longTerm ? 'long-term' : 'short-term'}',
                  ),
                  trailing: Text(
                    _inr(r.gain),
                    style: TextStyle(
                      color: _signColor(r.gain),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        if (div.past.isNotEmpty)
          MoreDetails(
            title: 'Dividends received (${div.past.length})',
            children: [
              for (final (s, d, per, tot) in div.past)
                ListTile(
                  dense: true,
                  title: Text('$s · ₹${per.toStringAsFixed(2)}/share'),
                  subtitle: Text('Ex-date ${dayFormat.format(d)}'),
                  trailing: Text(_inr(tot)),
                ),
            ],
          ),
      ],
    );
  }
}

// =================================================================== Risk

class RiskTab extends ConsumerWidget {
  const RiskTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hs = [
      for (final h in ref.watch(holdingsProvider))
        if (h.quantity > 1e-9) h,
    ];
    if (hs.isEmpty) return _empty('Add holdings to see their risk and mix.');
    final board = ref.watch(picksProvider).value;
    final r = riskView(
      hs,
      {for (final h in hs) h.symbol: ref.watch(metricsProvider(h.symbol))},
      rulesPicks: {for (final p in board?.current ?? const <Pick>[]) p.symbol},
      mlPicks: {for (final p in board?.ml ?? const <Pick>[]) p.symbol},
    );
    if (r.total <= 0) return _empty('Prices for your holdings are loading.');
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    Widget bar(String label, double pct) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(width: 96, child: Text(label, style: text.bodySmall)),
          Expanded(
            child: LinearProgressIndicator(
              value: (pct / 100).clamp(0, 1),
              minHeight: 8,
              borderRadius: BorderRadius.circular(4),
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              '${pct.round()}%',
              textAlign: TextAlign.right,
              style: text.bodySmall,
            ),
          ),
        ],
      ),
    );
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (r.warnings.isNotEmpty)
          Card(
            margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            color: const Color(0xFFD97706).withValues(alpha: 0.10),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final w in r.warnings)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text('⚠ $w', style: text.bodyMedium),
                    ),
                ],
              ),
            ),
          ),
        _RiskStatsCard(),
        _Card(
          title: 'Your portfolio, as one company',
          sub: 'Weighted by how much you hold of each.',
          child: Wrap(
            spacing: 20,
            runSpacing: 8,
            children: [
              _stat(
                context,
                'Sales growth (12m)',
                _pct(r.salesGrowth),
                color: (r.salesGrowth ?? 0) >= _growthBar ? gainColor : null,
              ),
              _stat(context, 'Profit growth (12m)', _pct(r.profitGrowth)),
              _stat(
                context,
                'P/E',
                r.pe == null ? '—' : r.pe!.toStringAsFixed(0),
              ),
              _stat(
                context,
                'PEG',
                r.peg == null ? '—' : r.peg!.toStringAsFixed(1),
              ),
              _stat(context, 'ROCE', _pct(r.roce, sign: false)),
            ],
          ),
        ),
        _Card(
          folded: true,
          title: 'Concentration',
          sub:
              'Biggest holding ${r.top1.round()}% · top 5 together ${r.top5.round()}%',
          child: Column(
            children: [for (final (s, p) in r.top.take(8)) bar(s, p)],
          ),
        ),
        _Card(
          folded: true,
          title: 'Company size',
          child: Column(
            children: [
              for (final k in const [
                'Large',
                'Mid',
                'Small',
                'Micro',
                'SME',
                'Unknown',
              ])
                if ((r.caps[k] ?? 0) > 0) bar(k, r.caps[k]!),
            ],
          ),
        ),
        _Card(
          folded: true,
          title: 'Overlap with the pickers',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                r.inRulesPicks.isEmpty
                    ? 'None of your stocks is in the Rules picker this month.'
                    : 'In the Rules picker: ${r.inRulesPicks.join(', ')}',
                style: text.bodyMedium,
              ),
              const SizedBox(height: 4),
              Text(
                r.inMlPicks.isEmpty
                    ? 'None is in the ML picker this month.'
                    : 'In the ML picker: ${r.inMlPicks.join(', ')}',
                style: text.bodyMedium,
              ),
              TextButton(
                onPressed: () => context.push('/picks'),
                child: const Text('See both lists'),
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(
            'Size: Large ₹1 lakh Cr+, Mid ₹30k-1 lakh Cr, Small ₹5k-30k Cr, '
            'Micro under ₹5k Cr. Information, not advice.',
            style: TextStyle(fontSize: 11),
          ),
        ),
      ],
    );
  }
}

// ======================================================== advanced cards

class _RiskStatsCard extends ConsumerWidget {
  const _RiskStatsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(holdingsProvider);
    final px = ref.watch(priceHistoryProvider(_key(all))).value;
    if (px == null) return const SizedBox.shrink();
    final open = [
      for (final h in all)
        if (h.quantity > 1e-9) h.symbol,
    ];
    final perf = performance(_adjusted(ref, all), px);
    final st = riskStats(perf);
    final pairs = correlatedPairs(open, px);
    final text = Theme.of(context).textTheme;
    if (st == null && pairs.isEmpty) {
      return const _Card(
        folded: true,
        title: 'Risk statistics',
        child: Text(
          'Needs about 3 months of history with buy dates on your purchases.',
        ),
      );
    }
    String f(double v, [int d = 1]) => v.toStringAsFixed(d);
    return _Card(
      folded: true,
      title: 'Risk statistics',
      sub: st == null
          ? null
          : 'From your last ${st.weeks} weeks, yearly figures.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (st != null) ...[
            Wrap(
              spacing: 20,
              runSpacing: 8,
              children: [
                _stat(
                  context,
                  'Swings (volatility)',
                  '${f(st.volatility, 0)}%',
                ),
                _stat(
                  context,
                  'Worst fall',
                  '${f(st.maxDrawdown, 0)}%',
                  color: lossColor,
                ),
                if (st.beta != null)
                  _stat(context, 'Beta vs Nifty 50', f(st.beta!, 2)),
                _stat(context, 'Sharpe', f(st.sharpe, 2)),
                _stat(context, 'Sortino', f(st.sortino, 2)),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              [
                if (st.worstFrom != null && st.worstTo != null)
                  'Worst fall: ${dayFormat.format(st.worstFrom!)} to ${dayFormat.format(st.worstTo!)}.',
                if (st.beta != null)
                  'Beta ${f(st.beta!, 1)}: when Nifty moves 1%, you move about ${f(st.beta!, 1)}%.',
                'Sharpe / Sortino: return above a 6.5% risk-free rate per unit of swings '
                    '(Sortino counts only falls); above 1 is good.',
              ].join(' '),
              style: text.bodySmall,
            ),
          ],
          if (pairs.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Move together (last year)', style: text.labelLarge),
            for (final (a, b, c) in pairs.take(5))
              _line(context, '$a + $b', 'correlation ${f(c, 2)}'),
            Text(
              'Closely linked stocks act like one bet: a fall in one usually '
              'comes with a fall in the other.',
              style: text.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

/// Holdings tab: position sizing & sell discipline.
class SizingAlertsCard extends ConsumerWidget {
  const SizingAlertsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hs = [
      for (final h in ref.watch(holdingsProvider))
        if (h.quantity > 1e-9) h,
    ];
    final alerts = sizingAlerts(hs, {
      for (final h in hs) h.symbol: ref.watch(metricsProvider(h.symbol)),
    });
    if (alerts.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    Widget row(SizingAlert a) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            switch (a.kind) {
              'loss' => Icons.trending_down,
              'trim' => Icons.content_cut,
              _ => Icons.add_circle_outline,
            },
            size: 18,
            color: switch (a.kind) {
              'loss' => lossColor,
              'trim' => const Color(0xFFD97706),
              _ => gainColor,
            },
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '${a.symbol}: ',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  TextSpan(text: a.text),
                ],
              ),
              style: text.bodySmall?.copyWith(fontSize: 13),
            ),
          ),
        ],
      ),
    );
    final urgent = alerts.where((a) => a.kind != 'add').length;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: ExpansionTile(
        shape: const Border(),
        leading: Icon(
          urgent > 0 ? Icons.warning_amber_rounded : Icons.lightbulb_outline,
          color: urgent > 0 ? const Color(0xFFD97706) : gainColor,
        ),
        title: Text(
          urgent > 0
              ? '$urgent to act on: sizing & losses'
              : '${alerts.length} winner${alerts.length > 1 ? 's' : ''} you could add to',
          style: text.titleSmall,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final a in alerts) row(a),
              Text(
                'Rules growth investors use: no stock over 12% (trim toward 8%), '
                'cut losers about 8% down unless the story is intact, add to '
                'winners that keep growing. Information, not advice.',
                style: text.bodySmall?.copyWith(fontSize: 11),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HarvestCard extends ConsumerWidget {
  const _HarvestCard(this.hs);
  final List<Holding> hs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = DateTime.now();
    final plan = harvestPlan(
      hs,
      {
        for (final h in hs)
          h.symbol: ref.watch(metricsProvider(h.symbol))?.price,
      },
      now,
      fmv2018: ref.watch(fmv2018Provider).value ?? const {},
    );
    if (plan.losses.isEmpty && plan.gainsToBook.isEmpty)
      return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final children = <Widget>[
      if (plan.losses.isNotEmpty) ...[
        Text('Losses you could book', style: text.labelLarge),
        for (final x in plan.losses.take(5))
          _line(
            context,
            '${x.symbol} · ${x.quantity.toStringAsFixed(0)} sh · ${x.longTerm ? 'long' : 'short'}-term',
            _inr(x.gain),
            color: lossColor,
          ),
        Text(
          plan.taxSaved > 0
              ? 'Booking these cancels gains already made this year: saves about ${_inr(plan.taxSaved)} in tax.'
              : 'No gains booked this year yet: booked losses carry forward for 8 years (file your return on time).',
          style: text.bodySmall,
        ),
        const SizedBox(height: 8),
      ],
      if (plan.gainsToBook.isNotEmpty) ...[
        Text('Long-term gains you could book tax-free', style: text.labelLarge),
        for (final x in plan.gainsToBook)
          _line(
            context,
            '${x.symbol} · ${x.quantity.toStringAsFixed(0)} sh${x.grandfathered ? ' · pre-2018 rule' : ''}',
            _inr(x.gain),
            color: gainColor,
          ),
        Text(
          '${_inr(plan.exemptionLeft)} of this year\'s ₹1.25 lakh exemption is unused. '
          'Selling and buying back raises your cost, so future tax is lower.',
          style: text.bodySmall,
        ),
      ],
      const SizedBox(height: 6),
      Text(
        'Shares bought before 31 Jan 2018 count gains from that day\'s price '
        '(grandfathering). Short-term losses offset any gains; long-term losses '
        'only long-term gains. Estimate, not tax advice.',
        style: text.bodySmall?.copyWith(fontSize: 11),
      ),
    ];
    final title = 'Tax harvesting · ${plan.daysLeft} days to 31 March';
    // Prominent from January (when it matters); folded the rest of the year.
    if (plan.daysLeft <= 90) {
      return _Card(
        title: title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );
    }
    return MoreDetails(
      title: title,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: children,
          ),
        ),
      ],
    );
  }
}

String _activityText(ActivityItem a) {
  final who = a.who ?? (a.promoter ? 'Promoter' : 'Someone');
  final side = a.side == 'sell' ? 'sold' : 'bought';
  final val = a.valueCr == null
      ? ''
      : ' ₹${a.valueCr!.toStringAsFixed(a.valueCr! < 10 ? 1 : 0)} Cr';
  return switch (a.kind) {
    'insider' ||
    'sast' => '${a.promoter ? 'Promoter' : 'Insider'} $who $side$val',
    'bulk' ||
    'block' => '${a.kind == 'block' ? 'Block' : 'Bulk'} deal: $who $side$val',
    'order' =>
      'Order win$val${a.pctRevenue != null ? ' (${a.pctRevenue!.toStringAsFixed(0)}% of yearly sales)' : ''}',
    'rating' =>
      'Credit rating: ${a.text ?? ''}${a.outlook != null ? ', outlook ${a.outlook}' : ''}',
    'holding' => a.text ?? 'Shareholding changed',
    'mgmt' => a.text ?? 'Management change',
    _ => a.text ?? a.kind,
  };
}

Color? _activityColor(ActivityItem a) {
  if (a.severity == 'high') return lossColor;
  if (a.side == 'sell' && (a.promoter || a.kind == 'insider')) return lossColor;
  if (a.side == 'buy' && (a.promoter || a.kind == 'insider')) return gainColor;
  if (a.kind == 'order') return gainColor;
  return null;
}

/// Filings & insider activity on your holdings, last 60 days, newest first.
class _FilingsCard extends ConsumerWidget {
  const _FilingsCard(this.hs, this.names);
  final List<Holding> hs;
  final Map<String, String> names;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final since = DateTime.now().subtract(const Duration(days: 60));
    final items = <(String, ActivityItem)>[
      for (final h in hs)
        for (final a
            in ref.watch(activityProvider(h.symbol)).value ??
                const <ActivityItem>[])
          if (a.date.isAfter(since) && !a.intraday) (h.symbol, a),
    ]..sort((a, b) => b.$2.date.compareTo(a.$2.date));
    if (items.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    Widget tile((String, ActivityItem) e) => ListTile(
      dense: true,
      onTap: () => context.push('/company/${e.$1}'),
      title: Text(
        _activityText(e.$2),
        style: TextStyle(
          color: _activityColor(e.$2),
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text('${names[e.$1] ?? e.$1} · ${dayFormat.format(e.$2.date)}'),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: ExpansionTile(
        shape: const Border(),
        title: Text(
          'Filings & insider activity (${items.length})',
          style: text.titleSmall,
        ),
        children: [for (final e in items.take(20)) tile(e)],
      ),
    );
  }
}

/// A short review of your portfolio, worked out on your phone from the
/// app's data (nothing is sent anywhere).
class _ReviewCard extends ConsumerWidget {
  const _ReviewCard(this.hs);
  final List<Holding> hs;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metrics = {
      for (final h in hs) h.symbol: ref.watch(metricsProvider(h.symbol)),
    };
    final cut = [
      for (final e in metrics.entries)
        if (e.value?.guidanceDir == -1) e.key,
    ];
    final slow = [
      for (final e in metrics.entries)
        if ((e.value?.revGrowthTtm ?? e.value?.revGrowth ?? 99) < _growthBar)
          e.key,
    ];
    final fast = [
      for (final e in metrics.entries)
        if ((e.value?.revGrowthTtm ?? 0) >= 40) e.key,
    ];
    final sizing = sizingAlerts(hs, metrics);
    final week = DateTime.now().subtract(const Duration(days: 7));
    final insiderSells = <String>{
      for (final h in hs)
        for (final a
            in ref.watch(activityProvider(h.symbol)).value ??
                const <ActivityItem>[])
          if (a.date.isAfter(week) &&
              a.side == 'sell' &&
              (a.promoter || a.kind == 'insider'))
            h.symbol,
    };
    final lines = <String>[
      if (fast.isNotEmpty) 'Growing 40%+ a year: ${fast.join(', ')}.',
      if (slow.isNotEmpty) 'Below the 25% growth bar: ${slow.join(', ')}.',
      if (cut.isNotEmpty) 'Guidance cut: ${cut.join(', ')}.',
      if (insiderSells.isNotEmpty)
        'Promoter / insider selling this week: ${insiderSells.join(', ')}.',
      if (sizing.any((a) => a.kind == 'trim'))
        'Too big: ${sizing.where((a) => a.kind == 'trim').map((a) => a.symbol).join(', ')}.',
      if (sizing.any((a) => a.kind == 'loss'))
        '8%+ below cost: ${sizing.where((a) => a.kind == 'loss').map((a) => a.symbol).join(', ')}.',
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      color: Theme.of(
        context,
      ).colorScheme.secondaryContainer.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Portfolio review', style: text.titleMedium),
            const SizedBox(height: 4),
            for (final l in lines.take(3))
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text('• $l', style: text.bodyMedium),
              ),
          ],
        ),
      ),
    );
  }
}

/// Results season for your holdings: who reported, beat / met / missed
/// guidance, and who is still to come.
class _SeasonScoreCard extends ConsumerWidget {
  const _SeasonScoreCard(this.hs, this.names, this.next);
  final List<Holding> hs;
  final Map<String, String> names;
  final Map<String, CalendarEvent> next;

  static const _colors = {
    'Beat': gainColor,
    'Strong': gainColor,
    'Met': Color(0xFF2563EB),
    'Steady': Color(0xFF64748B),
    'Missed': lossColor,
    'Weak': lossColor,
    'Waiting': Color(0xFF94A3B8),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final season = ref.watch(seasonProvider).value?.season;
    if (season == null || season.isEmpty) return const SizedBox.shrink();
    final s = seasonScore(hs, {
      for (final h in hs) h.symbol: ref.watch(metricsProvider(h.symbol)),
    }, season);
    final t = Theme.of(context).textTheme;
    Widget pill(String label, int n) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: _colors[label]!.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '$label $n',
        style: t.labelMedium?.copyWith(
          color: _colors[label],
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    return _Card(
      title: '$season results',
      sub: '${s.reported} of ${s.total} reported',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final k in const [
                'Beat',
                'Strong',
                'Met',
                'Steady',
                'Missed',
                'Weak',
                'Waiting',
              ])
                if ((s.counts[k] ?? 0) > 0) pill(k, s.counts[k]!),
            ],
          ),
          if (s.medianSales != null) ...[
            const SizedBox(height: 8),
            Text(
              'Typical holding: sales ${pct(s.medianSales)}'
              '${s.medianProfit != null ? ', profit ${pct(s.medianProfit)}' : ''} YoY',
              style: t.bodySmall,
            ),
          ],
          const SizedBox(height: 4),
          for (final (sym, v, m) in s.rows)
            InkWell(
              onTap: () => context.push('/company/${Uri.encodeComponent(sym)}'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            names[sym] ?? sym,
                            style: t.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            v == 'Waiting'
                                ? (next[sym] == null
                                      ? 'Not reported yet'
                                      : 'Due ${dayFormat.format(next[sym]!.date)}')
                                : [
                                    'Sales ${pct(m?.revGrowth)}',
                                    if (m?.profitGrowth != null)
                                      'profit ${pct(m!.profitGrowth)}',
                                    if (m?.guidedRevGrowth != null)
                                      'guided ${pct(m!.guidedRevGrowth)}',
                                  ].join(' · '),
                            style: t.bodySmall,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    Text(
                      v,
                      style: t.labelMedium?.copyWith(
                        color: _colors[v],
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Text(
            'Beat / Met / Missed compare quarterly sales growth with the yearly '
            'guidance from the latest concall (±3 points).',
            style: t.labelSmall,
          ),
        ],
      ),
    );
  }
}
