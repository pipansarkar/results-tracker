import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

final _day = DateFormat('d MMM');

/// What caused the move, as shown on the chip.
const moverTags = <String, (String, IconData)>{
  'results': ('Results', Icons.receipt_long_outlined),
  'concall': ('Concall', Icons.call_outlined),
  'order': ('Order / deal win', Icons.handshake_outlined),
  'deal': ('Bulk / block deal', Icons.swap_horiz),
  'filing': ('Filing', Icons.description_outlined),
  'news': ('News', Icons.newspaper_outlined),
  'corporate_action': ('Ex-date', Icons.event_outlined),
  'sector': ('Sector move', Icons.grid_view_outlined),
  'market': ('Market move', Icons.show_chart),
  'unclear': ('No clear reason', Icons.help_outline),
};

Color _changeColor(double ch) => ch >= 0 ? gainColor : lossColor;

/// Compact card on Today: the top 3 gainers or losers with their reasons.
class TopMoversCard extends ConsumerStatefulWidget {
  const TopMoversCard({super.key});

  @override
  ConsumerState<TopMoversCard> createState() => _TopMoversCardState();
}

class _TopMoversCardState extends ConsumerState<TopMoversCard> {
  bool _up = true;

  @override
  Widget build(BuildContext context) {
    final days = ref.watch(moversProvider).value ?? const <MoversDay>[];
    if (days.isEmpty) return const SizedBox.shrink();
    final d = days.first;
    final list = (_up ? d.up : d.down).take(3).toList();
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          'Top movers · ${_day.format(d.date)}',
          trailing: TextButton(
            onPressed: () => context.push('/movers'),
            child: const Text('See all'),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: true, label: Text('Gainers')),
              ButtonSegment(value: false, label: Text('Losers')),
            ],
            selected: {_up},
            onSelectionChanged: (s) => setState(() => _up = s.first),
          ),
        ),
        Card(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Column(
            children: [
              if (list.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _up ? 'No stock rose much.' : 'No stock fell much.',
                    style: t.bodySmall,
                  ),
                ),
              for (var i = 0; i < list.length; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 14, endIndent: 14),
                _MoverRow(list[i], compact: true),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Full page: gainers / losers for the last few trading days, all stocks or
/// large & mid caps, each with its reason and sources.
class MoversScreen extends ConsumerStatefulWidget {
  const MoversScreen({super.key, this.initialTab = 0});

  /// 0 gainers, 1 losers, 2 unusual activity.
  final int initialTab;

  @override
  ConsumerState<MoversScreen> createState() => _MoversScreenState();
}

class _MoversScreenState extends ConsumerState<MoversScreen> {
  int _dayIdx = 0;
  bool _big = false;
  bool _growthOnly = false;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(moversProvider);
    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTab.clamp(0, 2),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Top movers'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Gainers'),
              Tab(text: 'Losers'),
              Tab(text: 'Unusual'),
            ],
          ),
        ),
        body: async.when(
          loading: () => loading,
          error: asyncError,
          data: (days) {
            if (days.isEmpty) {
              return const EmptyState(
                icon: Icons.trending_up,
                message:
                    'Top movers appear after the market closes\n'
                    '(around 4:45 PM on trading days).',
              );
            }
            final d = days[_dayIdx.clamp(0, days.length - 1)];
            final up = _big ? d.bigUp : d.up;
            final down = _big ? d.bigDown : d.down;
            Widget header() => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 48,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    children: [
                      for (var i = 0; i < days.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(
                              i == 0
                                  ? 'Latest · ${_day.format(days[i].date)}'
                                  : _day.format(days[i].date),
                            ),
                            selected: i == _dayIdx,
                            onSelected: (_) => setState(() => _dayIdx = i),
                          ),
                        ),
                    ],
                  ),
                ),
                _MarketStrip(d),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                  child: SegmentedButton<bool>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: false, label: Text('All stocks')),
                      ButtonSegment(value: true, label: Text('Large & mid')),
                    ],
                    selected: {_big},
                    onSelectionChanged: (s) => setState(() => _big = s.first),
                  ),
                ),
              ],
            );
            Widget list(List<Mover> ms, bool rising) => ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                header(),
                if (ms.isEmpty)
                  EmptyState(
                    icon: rising ? Icons.trending_up : Icons.trending_down,
                    message: rising
                        ? 'No stock rose much that day.'
                        : 'No stock fell much that day.',
                  ),
                for (final m in ms)
                  Card(
                    margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: _MoverRow(m),
                  ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Text(
                    'Reasons are written by AI only from the company\'s filings, '
                    'results, deals, news headlines and its sector\'s move that day. '
                    'Stocks traded under ₹1 Cr are left out. $disclaimerText',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ],
            );
            Widget unusual() {
              final all = d.unusual;
              final shown = [
                for (final u in all)
                  if (!_growthOnly || u.growing) u,
              ];
              return ListView(
                padding: const EdgeInsets.only(bottom: 32),
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 48,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                          children: [
                            for (var i = 0; i < days.length; i++)
                              Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: ChoiceChip(
                                  label: Text(_day.format(days[i].date)),
                                  selected: i == _dayIdx,
                                  onSelected: (_) =>
                                      setState(() => _dayIdx = i),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Text(
                          'Trading 5x or more its usual value, or at a new '
                          '52-week high. Big buyers often show up here before '
                          'the news does.',
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: Wrap(
                          children: [
                            FilterChip(
                              label: const Text('Sales growing 20%+ only'),
                              selected: _growthOnly,
                              onSelected: (v) =>
                                  setState(() => _growthOnly = v),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (shown.isEmpty)
                    const EmptyState(
                      icon: Icons.bolt_outlined,
                      message: 'Nothing unusual that day.',
                    ),
                  for (final u in shown)
                    Card(
                      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                      child: _UnusualRow(u, d.reasonFor(u.symbol)),
                    ),
                ],
              );
            }

            return TabBarView(
              children: [list(up, true), list(down, false), unusual()],
            );
          },
        ),
      ),
    );
  }
}

class _MarketStrip extends StatelessWidget {
  const _MarketStrip(this.d);
  final MoversDay d;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget cell(String label, double? v) => Expanded(
      child: Column(
        children: [
          Text(label, style: t.labelSmall, overflow: TextOverflow.ellipsis),
          Text(
            pct(v),
            style: t.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: v == null ? null : _changeColor(v),
            ),
          ),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            cell('Nifty 50', d.nifty50),
            cell('Smallcap 250', d.smallcap250),
            cell('Typical stock', d.median),
          ],
        ),
      ),
    );
  }
}

class _MoverRow extends ConsumerStatefulWidget {
  const _MoverRow(this.m, {this.compact = false});
  final Mover m;
  final bool compact;

  @override
  ConsumerState<_MoverRow> createState() => _MoverRowState();
}

class _MoverRowState extends ConsumerState<_MoverRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final m = widget.m;
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final held = ref
        .watch(holdingsProvider)
        .any((h) => h.symbol == m.symbol && h.quantity > 1e-9);
    final watched = ref.watch(watchlistProvider).contains(m.symbol);
    final (tagLabel, tagIcon) = moverTags[m.tag] ?? moverTags['unclear']!;
    final color = _changeColor(m.change);
    final heavy = (m.volumeX ?? 0) >= 3;
    return InkWell(
      onTap: () => context.push('/company/${Uri.encodeComponent(m.symbol)}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        m.name,
                        style: t.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        '${m.symbol} · ${m.price < 100 ? '₹${m.price.toStringAsFixed(2)}' : rupees(m.price)}',
                        style: t.labelSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    pct(m.change),
                    style: t.titleSmall?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              m.reason,
              style: t.bodyMedium,
              maxLines: widget.compact ? 2 : null,
              overflow: widget.compact ? TextOverflow.ellipsis : null,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _Pill(
                  tagIcon,
                  tagLabel,
                  m.conf == 'high'
                      ? scheme.primary
                      : m.tag == 'unclear'
                      ? scheme.outline
                      : scheme.secondary,
                ),
                if (held)
                  _Pill(
                    Icons.account_balance_wallet_outlined,
                    'You own it',
                    scheme.tertiary,
                  )
                else if (watched)
                  _Pill(Icons.star_outline, 'Watchlist', scheme.tertiary),
                if (heavy && !widget.compact)
                  _Pill(
                    Icons.bar_chart,
                    '${m.volumeX!.toStringAsFixed(m.volumeX! >= 10 ? 0 : 1)}x usual trading',
                    scheme.outline,
                  ),
                if (!widget.compact &&
                    m.sector != null &&
                    m.sectorChange != null)
                  _Pill(
                    Icons.grid_view_outlined,
                    '${m.sector} ${pct(m.sectorChange)}',
                    scheme.outline,
                  ),
              ],
            ),
            if (!widget.compact && m.sources.isNotEmpty) ...[
              const SizedBox(height: 2),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                  ),
                  onPressed: () => setState(() => _open = !_open),
                  icon: Icon(_open ? Icons.expand_less : Icons.expand_more),
                  label: Text(
                    _open ? 'Hide sources' : 'Sources (${m.sources.length})',
                  ),
                ),
              ),
              if (_open)
                for (final (title, url) in m.sources)
                  InkWell(
                    onTap: () => launchUrl(
                      Uri.parse(url),
                      mode: LaunchMode.externalApplication,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Icon(
                            Icons.open_in_new,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              title,
                              style: t.bodySmall?.copyWith(
                                color: scheme.primary,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.icon, this.label, this.color);
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}

class _UnusualRow extends StatelessWidget {
  const _UnusualRow(this.u, this.why);
  final UnusualStock u;
  final MoveWhy? why;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final color = _changeColor(u.change);
    final g = u.salesGrowthTtm ?? u.salesGrowth;
    return InkWell(
      onTap: () => context.push('/move/${Uri.encodeComponent(u.symbol)}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    u.name,
                    style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Text(
                  pct(u.change),
                  style: t.titleSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if ((u.volumeX ?? 0) >= 5)
                  _Pill(
                    Icons.bar_chart,
                    '${u.volumeX!.toStringAsFixed(0)}x usual trading',
                    scheme.primary,
                  ),
                if (u.high52w)
                  _Pill(Icons.north_east, '52-week high', gainColor),
                if (g != null)
                  _Pill(
                    Icons.trending_up,
                    'Sales ${pct(g)}',
                    g >= 20 ? gainColor : scheme.outline,
                  ),
                if (u.tradedCr != null)
                  _Pill(
                    Icons.currency_rupee,
                    '${u.tradedCr!.toStringAsFixed(u.tradedCr! >= 10 ? 0 : 1)} Cr traded',
                    scheme.outline,
                  ),
              ],
            ),
            if (why != null) ...[
              const SizedBox(height: 6),
              Text(why!.reason, style: t.bodyMedium),
            ],
          ],
        ),
      ),
    );
  }
}

/// Why one stock moved, opened from an alert or from "Your stocks today".
class MoveDetailScreen extends ConsumerWidget {
  const MoveDetailScreen({super.key, required this.symbol});
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(moversProvider);
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(symbol)),
      body: async.when(
        loading: () => loading,
        error: asyncError,
        data: (days) {
          final withMove = [
            for (final d in days)
              if (d.changes.containsKey(symbol) || d.reasonFor(symbol) != null)
                d,
          ];
          if (withMove.isEmpty) {
            return EmptyState(
              icon: Icons.trending_flat,
              message: 'No move recorded for $symbol in the last few days.',
              action: FilledButton(
                onPressed: () =>
                    context.push('/company/${Uri.encodeComponent(symbol)}'),
                child: const Text('Open company page'),
              ),
            );
          }
          final d = withMove.first;
          Mover? full;
          for (final m in [...d.up, ...d.down, ...d.bigUp, ...d.bigDown]) {
            if (m.symbol == symbol) full = m;
          }
          final why = d.reasonFor(symbol);
          final ch = full?.change ?? d.changes[symbol];
          final (tagLabel, tagIcon) =
              moverTags[why?.tag ?? 'unclear'] ?? moverTags['unclear']!;
          final scheme = Theme.of(context).colorScheme;
          return ListView(
            padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
            children: [
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 16),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        full?.name ?? symbol,
                        style: t.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text(
                            pct(ch),
                            style: t.headlineSmall?.copyWith(
                              color: ch == null ? null : _changeColor(ch),
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text('on ${_day.format(d.date)}', style: t.bodySmall),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text('Why', style: t.labelLarge),
                      const SizedBox(height: 4),
                      Text(
                        why?.reason ??
                            'It moved less than 3%, so no reason was looked up.',
                        style: t.bodyLarge,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          if (why != null)
                            _Pill(tagIcon, tagLabel, scheme.primary),
                          if ((why?.volumeX ?? 0) >= 3)
                            _Pill(
                              Icons.bar_chart,
                              '${why!.volumeX!.toStringAsFixed(1)}x usual trading',
                              scheme.outline,
                            ),
                          if (full?.sector != null &&
                              full?.sectorChange != null)
                            _Pill(
                              Icons.grid_view_outlined,
                              '${full!.sector} ${pct(full.sectorChange)}',
                              scheme.outline,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              _MarketStrip(d),
              if (full != null && full.sources.isNotEmpty) ...[
                const SectionHeader('Sources'),
                for (final (title, url) in full.sources)
                  ListTile(
                    dense: true,
                    leading: const Icon(Icons.open_in_new, size: 18),
                    title: Text(title),
                    onTap: () => launchUrl(
                      Uri.parse(url),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
              ],
              if (withMove.length > 1) ...[
                const SectionHeader('Earlier days'),
                for (final e in withMove.skip(1))
                  ListTile(
                    dense: true,
                    title: Text(_day.format(e.date)),
                    subtitle: e.reasonFor(symbol) == null
                        ? null
                        : Text(e.reasonFor(symbol)!.reason),
                    trailing: Text(
                      pct(e.changes[symbol]),
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: e.changes[symbol] == null
                            ? null
                            : _changeColor(e.changes[symbol]!),
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: FilledButton.icon(
                  onPressed: () =>
                      context.push('/company/${Uri.encodeComponent(symbol)}'),
                  icon: const Icon(Icons.business_outlined),
                  label: const Text('Open company page'),
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Reasons are written by AI only from the company\'s filings, results, '
                  'deals, news headlines and its sector\'s move. $disclaimerText',
                  style: t.bodySmall,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Today: how each stock you own or follow moved, with the reason for 3%+ moves.
class YourStocksTodayCard extends ConsumerWidget {
  const YourStocksTodayCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final days = ref.watch(moversProvider).value ?? const <MoversDay>[];
    if (days.isEmpty || days.first.changes.isEmpty) {
      return const SizedBox.shrink();
    }
    final d = days.first;
    final owned = {
      for (final h in ref.watch(holdingsProvider))
        if (h.quantity > 1e-9) h.symbol,
    };
    final mine =
        {
            ...owned,
            ...ref.watch(watchlistProvider),
          }.where(d.changes.containsKey).toList()
          ..sort((a, b) => d.changes[b]!.abs().compareTo(d.changes[a]!.abs()));
    if (mine.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    final up = mine.where((s) => d.changes[s]! > 0).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionHeader(
          'Your stocks · ${_day.format(d.date)}',
          trailing: Text(
            '$up up · ${mine.length - up} down',
            style: t.bodySmall,
          ),
        ),
        Card(
          margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Column(
            children: [
              for (var i = 0; i < mine.length && i < 8; i++) ...[
                if (i > 0) const Divider(height: 1, indent: 14, endIndent: 14),
                _YourRow(
                  mine[i],
                  d.changes[mine[i]]!,
                  d.reasonFor(mine[i]),
                  owned.contains(mine[i]),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _YourRow extends StatelessWidget {
  const _YourRow(this.symbol, this.change, this.why, this.owned);
  final String symbol;
  final double change;
  final MoveWhy? why;
  final bool owned;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final color = _changeColor(change);
    return InkWell(
      onTap: () => context.push('/move/${Uri.encodeComponent(symbol)}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              owned
                  ? Icons.account_balance_wallet_outlined
                  : Icons.star_outline,
              size: 16,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    symbol,
                    style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (why != null)
                    Text(
                      why!.reason,
                      style: t.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              pct(change),
              style: t.titleSmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
