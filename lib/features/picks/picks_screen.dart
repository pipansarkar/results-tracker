import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';
import '../company/growth_tab.dart' show entryZoneText, convictionText;

/// Multibagger Picks: this month's top 20 by Multibagger Potential and a
/// live track record of every month's list since it was published.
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
    return Scaffold(
      appBar: AppBar(title: const Text('Multibagger Picks')),
      body: board.when(
        loading: () => loading,
        error: asyncError,
        data: (b) => ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const _Intro(),
            if (b.backtest.isNotEmpty) _Backtest(b.backtest),
            if (b.history.isNotEmpty) _TrackRecord(b.history),
            _SectionTitle(
              b.date == null
                  ? 'This month\'s picks'
                  : 'Picks of ${dayFormat.format(DateTime.parse(b.date!))}',
            ),
            if (b.current.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'The first list is made on the next daily update. It '
                  'refreshes on the first trading day of every month.',
                ),
              ),
            for (final (i, p) in b.current.indexed)
              _PickTile(rank: i + 1, pick: p, name: names[p.symbol]),
            if (b.newListings.isNotEmpty) ...[
              const _SectionTitle('New listings'),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Text(
                  'Recent IPOs that pass every check: growing in every quarter since '
                  'listing, return on capital 15%+, and a recent concall. Shorter '
                  'track record, so more risk.',
                ),
              ),
              for (final (i, p) in b.newListings.indexed)
                _PickTile(rank: i + 1, pick: p, name: names[p.symbol]),
            ],
            for (final m in b.history.where(
              (m) => m.winners.isNotEmpty || m.losers.isNotEmpty,
            ))
              _Lessons(m),
            if (b.weights.isNotEmpty) _Weights(b.weights),
            ListTile(
              leading: const Icon(Icons.pie_chart_outline),
              title: const Text('Sector tailwinds & headwinds'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/sectors'),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(disclaimerText, style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
      ),
    );
  }
}

class _Intro extends StatelessWidget {
  const _Intro();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      color: scheme.secondaryContainer,
      child: const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'The 20 stocks with the highest Multibagger Potential, chosen '
          'automatically each month and spread across sectors (at most 3 per '
          'sector, 2 per industry): strong steady growth, a compounding '
          'engine, smart-money buying, still under-discovered, and no '
          'serious red flags. Every list is kept and tracked below, so you '
          'can see how the picker really does. Most picks will not become '
          'multibaggers; this improves the odds, it does not promise them.',
          style: TextStyle(fontSize: 13),
        ),
      ),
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
  const _PickTile({required this.rank, required this.pick, this.name});
  final int rank;
  final Pick pick;
  final String? name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(metricsProvider(pick.symbol));
    final scheme = Theme.of(context).colorScheme;
    final now = m?.price;
    final since = now != null && pick.price != null && pick.price! > 0
        ? (now / pick.price! - 1) * 100
        : null;
    final bits = [
      if (pick.newListing) 'New listing (short record)',
      if (pick.sector != null && pick.sector!.isNotEmpty) pick.sector!,
      if (pick.marketCap != null) crore(pick.marketCap!),
      if (m?.revCagr != null) 'Sales ${_pct(m!.revCagr)}/yr',
      if (m?.incrementalRoce != null)
        'Incr. ROCE ${m!.incrementalRoce!.toStringAsFixed(0)}%',
      if ((m?.starBuyers ?? 0) > 0) 'Well-known investor bought',
      if ((m?.promoterBuying ?? 0) > 0) 'Promoter buying',
      if (m?.entryZone != null) entryZoneText[m!.entryZone]?.$1 ?? '',
      if (m?.conviction != null)
        '${convictionText[m!.conviction] ?? ''}${m.sizeHint != null ? ' (${m.sizeHint})' : ''}',
      if ((m?.picksMonths ?? 0) > 1)
        'In picks ${m!.picksMonths!.round()} months',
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
};

/// The score's current weights, re-learned weekly from what predicted winners.
class _Weights extends StatelessWidget {
  const _Weights(this.weights);
  final Map<String, double> weights;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final items = weights.entries.toList()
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
              'Weights are re-learned every week from 8 years of history: parts '
              'that predicted winners gain weight, the rest lose it, in small steps.',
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
