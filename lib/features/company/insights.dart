import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';

// ------------------------------------------------------- earnings preview

/// What the next quarter "should" look like if recent trends continue, and
/// how the latest quarter compared with the same trend-based expectation.
class EarningsView {
  /// Next quarter: expected revenue / profit (₹ Cr) from the year-ago quarter
  /// grown at the recent YoY pace (and management's guidance, if any).
  final String? nextPeriod;
  final double? expRevenue, expProfit, guidedRevenue;

  /// Latest quarter vs the expectation built from the quarters before it.
  final String? lastPeriod;
  final double? lastRevVsExp,
      lastPatVsExp; // % above (+) / below (-) expectation
  const EarningsView({
    this.nextPeriod,
    this.expRevenue,
    this.expProfit,
    this.guidedRevenue,
    this.lastPeriod,
    this.lastRevVsExp,
    this.lastPatVsExp,
  });

  static String verdict(double? v) => v == null
      ? '—'
      : v >= 5
      ? 'Beat'
      : v <= -5
      ? 'Missed'
      : 'In line';
}

double? _yoy(List<QuarterResult> q, int i, double? Function(QuarterResult) f) {
  if (i + 4 >= q.length) return null;
  final a = f(q[i]), b = f(q[i + 4]);
  return a != null && b != null && b > 0 ? a / b - 1 : null;
}

double? _avg(List<double?> xs) {
  final v = xs.whereType<double>().toList();
  return v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;
}

String _nextLabel(String period) {
  // "Q2FY27" -> "Q3FY27"; "Q4FY27" -> "Q1FY28"
  final m = RegExp(r'Q(\d)\s*FY(\d{2})').firstMatch(period);
  if (m == null) return 'next quarter';
  var q = int.parse(m[1]!) + 1, fy = int.parse(m[2]!);
  if (q > 4) {
    q = 1;
    fy += 1;
  }
  return 'Q${q}FY${fy.toString().padLeft(2, '0')}';
}

EarningsView earningsView(Company c, StockMetrics? m) {
  final q = c.quarters; // newest first
  if (q.length < 6) return const EarningsView();
  // Next quarter: year-ago quarter (q[3]) grown at the average of the last 2 YoY rates.
  final g = _avg([_yoy(q, 0, (x) => x.revenue), _yoy(q, 1, (x) => x.revenue)]);
  final gp = _avg([_yoy(q, 0, (x) => x.pat), _yoy(q, 1, (x) => x.pat)]);
  final base = q[3];
  final guided = m?.guidedRevGrowth ?? c.outlook?.guidedNextYear;
  // Latest quarter vs what the 2 quarters before it implied.
  final g1 = _avg([_yoy(q, 1, (x) => x.revenue), _yoy(q, 2, (x) => x.revenue)]);
  final gp1 = _avg([_yoy(q, 1, (x) => x.pat), _yoy(q, 2, (x) => x.pat)]);
  final ago = q[4];
  double? vs(double? actual, double? agoV, double? growth) {
    if (actual == null || agoV == null || growth == null || agoV <= 0)
      return null;
    final exp = agoV * (1 + growth);
    return exp > 0 ? (actual / exp - 1) * 100 : null;
  }

  return EarningsView(
    nextPeriod: _nextLabel(q[0].period),
    expRevenue: g != null && base.revenue != null
        ? base.revenue! * (1 + g)
        : null,
    expProfit: gp != null && base.pat != null && base.pat! > 0
        ? base.pat! * (1 + gp)
        : null,
    guidedRevenue: guided != null && base.revenue != null
        ? base.revenue! * (1 + guided / 100)
        : null,
    lastPeriod: q[0].period,
    lastRevVsExp: vs(q[0].revenue, ago.revenue, g1),
    lastPatVsExp: vs(q[0].pat, ago.pat, gp1),
  );
}

class EarningsPreviewCard extends ConsumerWidget {
  const EarningsPreviewCard(this.symbol, {super.key});
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(companyProvider(symbol)).value;
    if (c == null) return const SizedBox.shrink();
    final e = earningsView(c, ref.watch(metricsProvider(symbol)));
    if (e.expRevenue == null && e.lastRevVsExp == null)
      return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    Color? col(double? v) =>
        v == null ? null : (v >= 5 ? gainColor : (v <= -5 ? lossColor : null));
    String pct(double? v) =>
        v == null ? '—' : '${v >= 0 ? '+' : ''}${v.toStringAsFixed(0)}%';
    Widget row(String a, String b, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          Expanded(child: Text(a, style: text.bodySmall)),
          Text(
            b,
            style: text.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Earnings preview', style: text.titleMedium),
            if (e.expRevenue != null) ...[
              const SizedBox(height: 4),
              Text(
                '${e.nextPeriod}: what the recent trend implies',
                style: text.labelLarge,
              ),
              row('Revenue', crore(e.expRevenue!)),
              if (e.expProfit != null) row('Net profit', crore(e.expProfit!)),
              if (e.guidedRevenue != null)
                row(
                  'Revenue at management\'s guided growth',
                  crore(e.guidedRevenue!),
                ),
            ],
            if (e.lastRevVsExp != null) ...[
              const SizedBox(height: 8),
              Text(
                '${e.lastPeriod} vs what its trend implied',
                style: text.labelLarge,
              ),
              row(
                'Revenue',
                '${EarningsView.verdict(e.lastRevVsExp)} (${pct(e.lastRevVsExp)})',
                color: col(e.lastRevVsExp),
              ),
              if (e.lastPatVsExp != null)
                row(
                  'Net profit',
                  '${EarningsView.verdict(e.lastPatVsExp)} (${pct(e.lastPatVsExp)})',
                  color: col(e.lastPatVsExp),
                ),
            ],
            const SizedBox(height: 4),
            Text(
              'Trend-based estimates (no analyst consensus is available for free). '
              'Seasonal businesses can differ.',
              style: text.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------- explain this stock

/// Common questions answered from the app's own data (no AI, no cost).
class ExplainButton extends ConsumerWidget {
  const ExplainButton(this.symbol, {super.key});
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(46),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => _ExplainSheet(symbol),
        ),
        icon: const Icon(Icons.help_outline),
        label: const Text('Explain this stock'),
      ),
    );
  }
}

class _ExplainSheet extends ConsumerStatefulWidget {
  const _ExplainSheet(this.symbol);
  final String symbol;

  @override
  ConsumerState<_ExplainSheet> createState() => _ExplainSheetState();
}

class _ExplainSheetState extends ConsumerState<_ExplainSheet> {
  int _q = 0;

  static const _questions = [
    'Why this score?',
    'Why did it change?',
    'Is it expensive?',
    'What is management saying?',
    'What could go wrong?',
    'Is it growing?',
  ];

  @override
  Widget build(BuildContext context) {
    final m = ref.watch(metricsProvider(widget.symbol));
    final c = ref.watch(companyProvider(widget.symbol)).value;
    final text = Theme.of(context).textTheme;
    final answer = m == null
        ? ['No data for this stock yet.']
        : explain(_q, m, c);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      maxChildSize: 0.92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          Text('Explain ${c?.name ?? widget.symbol}', style: text.titleLarge),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, q) in _questions.indexed)
                ChoiceChip(
                  label: Text(q),
                  selected: _q == i,
                  onSelected: (_) => setState(() => _q = i),
                ),
            ],
          ),
          const SizedBox(height: 14),
          for (final a in answer)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(a, style: text.bodyMedium),
            ),
          const SizedBox(height: 6),
          Text(
            'Answers are built from the app\'s data; information, not advice.',
            style: text.bodySmall,
          ),
        ],
      ),
    );
  }
}

String _p(double? v, [int d = 0]) =>
    v == null ? '—' : '${v >= 0 ? '+' : ''}${v.toStringAsFixed(d)}%';

/// Plain-English answers for question [q] (see _questions).
List<String> explain(int q, StockMetrics m, Company? c) {
  final out = <String>[];
  switch (q) {
    case 0:
      if (m.growthScore != null) {
        out.add(
          'Growth Score ${m.growthScore!.round()}/100: it blends business momentum, quality, '
          'management outlook, guidance track record, sector tailwind and ownership trend.',
        );
      }
      if (m.multibagger != null) {
        out.add(
          'Multibagger Potential ${m.multibagger!.round()}/100: a good business (healthy margins and '
          'return on capital), growing fast (sales 25%+ a year, and in at least 2 of the last 4 quarters) '
          'without one-off gains, with a recent concall or investor presentation that is not '
          'negative, no serious red flags, not cyclical.',
        );
      } else {
        out.add(
          'It has no Multibagger Potential score because it does not pass all the picker\'s '
          'checks: for example thin margins or low return on capital, growth below 20% or not '
          'repeating quarter after quarter, profit from one-offs, too short a track record, profits '
          'or margins that rise and fall with a cycle, no recent word from management, or a red flag.',
        );
      }
      out.addAll(m.healthWhy.map((w) => '• $w'));
    case 1:
      if (m.growthScoreChange != null) {
        out.add(
          'The Growth Score moved ${m.growthScoreChange! >= 0 ? 'up' : 'down'} '
          '${m.growthScoreChange!.abs().round()} points in about a month.',
        );
      }
      final h = c?.scoreHist ?? const [];
      if (h.length >= 2) {
        final a = h[h.length - 2], b = h.last;
        if (a.$2 != null && b.$2 != null) {
          out.add('Last week: ${a.$2!.round()} → ${b.$2!.round()}.');
        }
      }
      if (m.quarter != null) {
        out.add(
          'Latest quarter: sales ${_p(m.revGrowth)} and profit ${_p(m.profitGrowth)} vs a year ago '
          '(12 months: sales ${_p(m.revGrowthTtm)}, profit ${_p(m.profitGrowthTtm)}).',
        );
      }
      if (m.daysSinceCall != null && m.daysSinceCall! <= 45) {
        out.add(
          'A concall ${m.daysSinceCall!.round()} days ago updated the management signals.',
        );
      }
      if (out.isEmpty) out.add('No notable change recently.');
    case 2:
      if (m.pe != null) {
        out.add(
          'P/E ${m.pe!.toStringAsFixed(0)}${m.sectorPe != null ? ' vs a sector median of ${m.sectorPe!.toStringAsFixed(0)}' : ''}'
          '${m.peg != null ? '; PEG ${m.peg!.toStringAsFixed(1)} (below 1 is often seen as cheap for its growth)' : ''}.',
        );
      }
      if (m.above200 != null) {
        out.add(
          'Price is ${_p(m.above200)} vs its 200-day average'
          '${m.from52wHigh != null ? ' and ${m.from52wHigh!.abs().toStringAsFixed(0)}% below its 52-week high' : ''}.',
        );
      }
      final z = {
        'good': 'a good entry zone',
        'fair': 'fairly priced',
        'stretched': 'stretched (wait for a dip)',
        'below': 'below its trend (wait for it to recover)',
      }[m.entryZone];
      if (z != null) out.add('Overall the app rates the price as $z.');
      if (out.isEmpty) out.add('Not enough price data yet.');
    case 3:
      final o = c?.outlook;
      if (o?.confidence != null)
        out.add(
          'Management confidence ${o!.confidence!.round()}/100 in the latest call.',
        );
      if (m.guidanceDir != null) {
        out.add(
          'Guidance was ${metricValue(m.guidanceDir, 'dir').toLowerCase()} vs the previous call.',
        );
      }
      if (o?.guidedNextYear != null)
        out.add('Guided revenue growth next year: ${_p(o!.guidedNextYear)}.');
      if (o?.demand != null)
        out.add('Demand: ${o!.demand}. Margins: ${o.marginOutlook ?? '—'}.');
      for (final p in o?.positives ?? const <String>[]) {
        out.add('+ $p');
      }
      for (final p in o?.concerns ?? const <String>[]) {
        out.add('− $p');
      }
      if (m.credibility != null)
        out.add(
          'Track record: met ${m.credibility!.round()}% of past guidance.',
        );
      if (out.isEmpty) out.add('No concall summarised yet for this company.');
    case 4:
      if (c?.bear != null) out.add(c!.bear!);
      if (m.redFlagCodes != null)
        out.add('Red flags: ${m.redFlagCodes!.replaceAll(',', ', ')}.');
      for (final p in c?.outlook?.concerns ?? const <String>[]) {
        out.add('− $p');
      }
      if (m.volatility != null)
        out.add('Typical yearly price swing: ${m.volatility!.round()}%.');
      if (m.cyclePeak)
        out.add(
          'Margins are far above normal: earnings may be at a cycle peak.',
        );
      if (m.sectorLabel == 'Headwind') out.add('Its sector is in a headwind.');
      if (out.isEmpty)
        out.add(
          'No specific risks flagged in the data; every stock still carries market risk.',
        );
    case 5:
      out.add(
        'Sales: ${_p(m.revGrowthTtm)} over 12 months, ${_p(m.revGrowth)} in the latest quarter'
        '${m.revCagr != null ? ', ${_p(m.revCagr)} a year over ${m.cagrYears?.round() ?? 3} years' : ''}.',
      );
      out.add(
        'Profit: ${_p(m.profitGrowthTtm)} over 12 months, ${_p(m.profitGrowth)} in the latest quarter.',
      );
      if (m.growthConsistency != null) {
        out.add(
          'Profit grew year-on-year in ${m.growthConsistency!.round()}% of recent quarters.',
        );
      }
      if (m.marginTrend != null) {
        out.add(
          'EBITDA margin ${m.marginTrend! >= 0 ? 'up' : 'down'} ${m.marginTrend!.abs().toStringAsFixed(1)} points over a year.',
        );
      }
  }
  return out;
}

// ------------------------------------------------------- in the news

/// Management statements in recent news headlines (weekly, for stocks near
/// the picker list). Headlines link to the original article.
class NewsCard extends ConsumerWidget {
  const NewsCard(this.symbol, {super.key});
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(companyProvider(symbol)).value?.news;
    if (n == null || (n.items.isEmpty && n.said.isEmpty))
      return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final (label, color) = switch (n.tone) {
      1 => ('Upbeat', gainColor),
      -1 => ('Cautious', lossColor),
      _ => ('Mixed / no clear view', null),
    };
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('In the news', style: text.titleMedium)),
                Text(label, style: text.labelLarge?.copyWith(color: color)),
              ],
            ),
            if (n.said.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('What management is saying', style: text.labelLarge),
              for (final s in n.said)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text('• $s', style: text.bodyMedium),
                ),
            ],
            if (n.guidedGrowth != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Growth target in the news: ${n.guidedGrowth!.toStringAsFixed(0)}% a year',
                  style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 8),
            for (final i in n.items)
              InkWell(
                onTap: i.url.isEmpty
                    ? null
                    : () => launchUrl(
                        Uri.parse(i.url),
                        mode: LaunchMode.externalApplication,
                      ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(i.title, style: text.bodyMedium),
                      Text(
                        '${i.source} · ${dayFormat.format(i.date)}',
                        style: text.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            Text(
              'Headlines quoting management, read by AI. A lighter signal than a concall; '
              'checked weekly.',
              style: text.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------- picker checklist

/// Would the Multibagger picker buy this stock today? Each check, pass / fail.
class PickerChecksCard extends StatelessWidget {
  const PickerChecksCard(this.m, {super.key});
  final StockMetrics m;

  @override
  Widget build(BuildContext context) {
    if (m.growthScore == null) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final passAll = m.failedChecks.isEmpty;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Would the picker buy it?',
                    style: text.titleMedium,
                  ),
                ),
                Text(
                  passAll ? 'Yes' : 'Not yet',
                  style: text.labelLarge?.copyWith(
                    color: passAll ? gainColor : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final e in pickerChecks.entries)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      m.failedChecks.contains(e.key)
                          ? Icons.close_rounded
                          : Icons.check_rounded,
                      size: 18,
                      color: m.failedChecks.contains(e.key)
                          ? lossColor
                          : gainColor,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        m.failedChecks.contains(e.key)
                            ? e.value.$2
                            : e.value.$1,
                        style: text.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
