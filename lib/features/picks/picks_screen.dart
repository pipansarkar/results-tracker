import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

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
          'automatically each month: strong steady growth, a compounding '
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
                    for (final h in ['List', 'Picks', 'Median stock', '2x'])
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
                          '${m.month}${m.kind == 'ml' ? ' (ML)' : ''}',
                        ),
                      ),
                      Text(_pct(m.avg), style: color(m.avg)),
                      Text(_pct(m.bench), style: color(m.bench)),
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
      if (pick.marketCap != null) crore(pick.marketCap!),
      if (m?.revCagr != null) 'Sales ${_pct(m!.revCagr)}/yr',
      if (m?.incrementalRoce != null)
        'Incr. ROCE ${m!.incrementalRoce!.toStringAsFixed(0)}%',
      if ((m?.starBuyers ?? 0) > 0) 'Well-known investor bought',
      if ((m?.promoterBuying ?? 0) > 0) 'Promoter buying',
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
