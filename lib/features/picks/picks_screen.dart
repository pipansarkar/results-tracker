import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';
import '../company/growth_tab.dart' show mlReasonLabels;

/// Two separate pickers, each with its own monthly list and track record:
/// the rules picker (growth, management, visibility...) and the ML picker
/// (a model trained on 8 years of NSE history).
class PicksScreen extends ConsumerWidget {
  const PicksScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(picksProvider);
    final names = {
      for (final c
          in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c.name,
    };
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Multibagger Picks'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Rules picker'),
              Tab(text: 'ML picker'),
            ],
          ),
        ),
        body: board.when(
          loading: () => loading,
          error: asyncError,
          data: (b) => TabBarView(
            children: [
              _PickerTab(
                intro:
                    'Companies on course to double both sales and profit in '
                    'about 3 years (25%+ a year each, management guiding 20%+), '
                    'with growth that lasts, clean books and no cyclicals. '
                    'Fastest doublers rank highest. Estimates, not promises.',
                date: b.date,
                picks: b.current,
                months: [
                  for (final m in b.history)
                    if (m.kind != 'ml') m,
                ],
                names: names,
                more: [
                  if (b.weights.isNotEmpty) _Weights(b.weights),
                  if (b.backtest.isNotEmpty) _Backtest(b.backtest),
                  for (final m in b.history.where(
                    (m) =>
                        m.kind != 'ml' &&
                        (m.winners.isNotEmpty || m.losers.isNotEmpty),
                  ))
                    _Lessons(m),
                ],
              ),
              _PickerTab(
                intro:
                    'Chosen only by the ML model, trained on 8 years of NSE '
                    'history. It looks only at growth, how steady it was over the '
                    'last year, and what management says (guidance, concalls, '
                    'analyst meets, order book, capex), not at valuation, price, '
                    'ownership or sector. It ranks every stock by its odds of '
                    'beating the market over 12 months, among real growers only '
                    '(sales up 25%+ a year, profitable, no red flags, no cyclicals, '
                    'no SME for now), ML score 50+ (above average). Past patterns may not repeat, so it must also '
                    'beat the market live: if most of its lists trail the median '
                    'stock after 3 months, it pauses itself.',
                date: b.mlDate,
                picks: b.ml,
                months: [
                  for (final m in b.history)
                    if (m.kind == 'ml') m,
                ],
                names: names,
                ml: true,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickerTab extends StatelessWidget {
  const _PickerTab({
    required this.intro,
    required this.date,
    required this.picks,
    required this.months,
    required this.names,
    this.more = const [],
    this.ml = false,
  });
  final String intro;
  final String? date;
  final List<Pick> picks;
  final List<PickMonth> months;
  final Map<String, String> names;
  final List<Widget> more;
  final bool ml;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
          child: Text(intro, style: text.bodySmall),
        ),
        _SectionTitle(
          date == null
              ? 'This month\'s picks'
              : 'Picks of ${dayFormat.format(DateTime.parse(date!))}',
        ),
        if (picks.isEmpty)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              ml
                  ? 'The ML list is made on the next daily update once the '
                        'model has passed its test.'
                  : 'The first list is made on the next daily update. It '
                        'refreshes on the first trading day of every month.',
            ),
          ),
        for (final (i, p) in picks.indexed)
          _PickTile(rank: i + 1, pick: p, name: names[p.symbol], ml: ml),
        if (months.isNotEmpty || more.isNotEmpty)
          ExpansionTile(
            title: const Text('Track record & how it works'),
            children: [
              if (months.isNotEmpty) _TrackRecord(months),
              ...more,
              const SizedBox(height: 12),
            ],
          ),
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Text(disclaimerText, style: TextStyle(fontSize: 11)),
        ),
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

String _pct(double? v) =>
    v == null ? '—' : '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%';

class _TrackRecord extends StatelessWidget {
  const _TrackRecord(this.months);
  final List<PickMonth> months;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final rows = [...months]..sort((a, b) => b.month.compareTo(a.month));
    TextStyle color(double? v) => TextStyle(
      fontWeight: FontWeight.w600,
      color: v == null ? null : (v >= 0 ? gainColor : lossColor),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Track record (live)', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Average return of each month\'s list since it was published, '
              'vs the median stock over the same days.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 8),
            Table(
              columnWidths: const {0: FlexColumnWidth(1.3)},
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                TableRow(
                  children: [
                    for (final h in [
                      'List',
                      'Picks',
                      'Median stock',
                      'Beat',
                      '2x',
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(h, style: text.labelMedium),
                      ),
                  ],
                ),
                for (final m in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          '${m.month}${switch (m.kind) {
                            'ml' => ' (ML)',
                            'blend' => ' (rules+ML)',
                            _ => '',
                          }}',
                        ),
                      ),
                      Text(_pct(m.avg), style: color(m.avg)),
                      Text(_pct(m.bench), style: color(m.bench)),
                      Text('${m.beat}/${m.count}'),
                      Text('${m.doubled}/${m.count}'),
                    ],
                  ),
              ],
            ),
            if (rows.any((m) => m.bestSymbol != null)) ...[
              const SizedBox(height: 8),
              Text(
                'Best: ${rows.where((m) => m.bestSymbol != null).map((m) => '${m.bestSymbol} ${_pct(m.bestReturn)}').take(3).join(' · ')}',
                style: text.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PickTile extends ConsumerWidget {
  const _PickTile({
    required this.rank,
    required this.pick,
    this.name,
    this.ml = false,
  });
  final int rank;
  final Pick pick;
  final String? name;
  final bool ml;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(metricsProvider(pick.symbol));
    final scheme = Theme.of(context).colorScheme;
    final now = m?.price;
    final since = now != null && pick.price != null && pick.price! > 0
        ? (now / pick.price! - 1) * 100
        : null;
    final reasons = [
      for (final code in (pick.mlWhy ?? '').split(','))
        if (code.endsWith('+') &&
            mlReasonLabels.containsKey(code.substring(0, code.length - 1)))
          mlReasonLabels[code.substring(0, code.length - 1)]!,
    ];
    final bits = [
      if (ml && pick.sector != null && pick.sector!.isNotEmpty) pick.sector!,
      if (pick.marketCap != null) crore(pick.marketCap!),
      if (ml && reasons.isNotEmpty) reasons.take(2).join(', '),
      if (!ml && pick.yearsToDoubleSales != null)
        'Sales 2x ~${pick.yearsToDoubleSales!.toStringAsFixed(1)} yrs'
      else if (!ml && pick.forwardGrowth != null)
        'Next yr ~${pick.forwardGrowth!.round()}%',
      if (!ml && pick.yearsToDoubleProfit != null)
        'Profit 2x ~${pick.yearsToDoubleProfit!.toStringAsFixed(1)} yrs',
      if (!ml && pick.pe != null) 'PE ${pick.pe!.round()}',
      if (!ml && pick.peg != null) 'PEG ${pick.peg!.toStringAsFixed(1)}',
      if (!ml && pick.ebitdaMargin != null)
        'EBITDA ${pick.ebitdaMargin!.round()}%',
      if (pick.newListing) 'New listing',
    ];
    return ListTile(
      onTap: () => context.push('/company/${pick.symbol}'),
      leading: CircleAvatar(
        backgroundColor: scheme.primaryContainer,
        child: Text('$rank'),
      ),
      title: Text(name ?? pick.symbol, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        bits.isEmpty ? pick.symbol : '${pick.symbol} · ${bits.join(' · ')}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            pick.score == null ? '—' : '${pick.score!.round()}',
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          if (since != null)
            Text(
              _pct(since),
              style: TextStyle(
                fontSize: 12,
                color: since >= 0 ? gainColor : lossColor,
              ),
            ),
        ],
      ),
    );
  }
}

/// What the winners and losers of a matured list had in common.
class _Lessons extends StatelessWidget {
  const _Lessons(this.m);
  final PickMonth m;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget row(PickLesson l) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '${l.symbol} ${_pct(l.ret)}',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: (l.ret ?? 0) >= 0 ? gainColor : lossColor,
              ),
            ),
            if (l.why.isNotEmpty) TextSpan(text: ' — ${l.why.join('; ')}'),
          ],
        ),
        style: text.bodySmall,
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Lessons from ${m.month}', style: text.titleMedium),
            if (m.winners.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('What worked', style: text.labelLarge),
              for (final l in m.winners) row(l),
            ],
            if (m.losers.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('What went wrong', style: text.labelLarge),
              for (final l in m.losers) row(l),
            ],
          ],
        ),
      ),
    );
  }
}

const _partNames = {
  'growth': 'Growth',
  'compound': 'Compounding',
  'smart': 'Smart money',
  'undiscovered': 'Under-discovered',
  'price': 'Price strength',
  'mgmt': 'Management (concalls)',
  'sector': 'Sector',
  'visibility': 'Visibility (concalls)',
  'surprise': 'Results surprise',
  'value': 'Value (PEG, PE)',
  'margin': 'EBITDA margin',
};

/// The score's current weights, re-learned weekly from what predicted winners.
class _Weights extends StatelessWidget {
  const _Weights(this.weights);
  final Map<String, double> weights;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final items = weights.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('How picks are scored now', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Fixed weights, set by you. They aren\'t re-tuned from past '
              'winners: what worked before needn\'t work again.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 6),
            for (final e in items)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  children: [
                    SizedBox(
                      width: 130,
                      child: Text(
                        _partNames[e.key] ?? e.key,
                        style: text.bodySmall,
                      ),
                    ),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: e.value / 50,
                        minHeight: 6,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${e.value.round()}%', style: text.bodySmall),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// "If the picker had run in December 20XX, how would its 20 picks have done
/// by today?" Uses only data known on that date.
class _Backtest extends StatelessWidget {
  const _Backtest(this.years);
  final List<BacktestYear> years;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    TextStyle color(double? v) => TextStyle(
      fontWeight: FontWeight.w600,
      color: v == null ? null : (v >= 0 ? gainColor : lossColor),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Backtest: picks from past Decembers',
              style: text.titleMedium,
            ),
            const SizedBox(height: 4),
            Text(
              'If the picker had run each December using only what was known '
              'then, how its 20 picks did until today, vs the median stock. '
              '2x = doubled or more (normal rate for all stocks in brackets).',
              style: text.bodySmall,
            ),
            const SizedBox(height: 8),
            Table(
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                TableRow(
                  children: [
                    for (final h in [
                      'Start',
                      'Picks',
                      'Median stock',
                      '2x',
                      '3x',
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(h, style: text.labelMedium),
                      ),
                  ],
                ),
                for (final y in years)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text('Dec ${y.start.substring(0, 4)}'),
                      ),
                      Text(_pct(y.avg), style: color(y.avg)),
                      Text(_pct(y.bench), style: color(y.bench)),
                      Text(
                        '${y.x2}/${y.count}'
                        '${y.baseX2 == null ? '' : ' (${y.baseX2!.round()}%)'}',
                      ),
                      Text('${y.x3}/${y.count}'),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: 8),
            for (final y in years.where((y) => y.best.isNotEmpty))
              Text(
                'Dec ${y.start.substring(0, 4)} best: '
                '${y.best.map((b) => '${b.symbol} ${_pct(b.ret)}').join(', ')}',
                style: text.bodySmall,
              ),
            const SizedBox(height: 6),
            Text(
              'Leaves out what can\'t be rebuilt for the past (management '
              'track record, concall order books, announcement red flags), and '
              'stocks that were delisted later. Past results don\'t guarantee '
              'future ones.',
              style: text.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
