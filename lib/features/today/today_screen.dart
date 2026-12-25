import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../data/repository.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';
import '../briefing/briefing_screen.dart';
import '../movers/movers_screen.dart';

enum _Filter { all, watchlist, profitUp, profitDown, movers }

const _filterLabels = {
  _Filter.all: 'All',
  _Filter.watchlist: 'Watchlist',
  _Filter.profitUp: 'Profit up',
  _Filter.profitDown: 'Profit down',
  _Filter.movers: 'Biggest movers',
};

class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key});

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  _Filter _filter = _Filter.all;

  List<FeedItem> _apply(List<FeedItem> items, Set<String> watch) {
    final list = switch (_filter) {
      _Filter.all => [...items],
      _Filter.watchlist =>
        items.where((i) => watch.contains(i.symbol)).toList(),
      _Filter.profitUp => items.where((i) => (i.patYoY ?? 0) > 0).toList(),
      _Filter.profitDown => items.where((i) => (i.patYoY ?? 0) < 0).toList(),
      _Filter.movers => items.where((i) => i.reaction != null).toList(),
    };
    switch (_filter) {
      case _Filter.profitUp:
        list.sort((a, b) => (b.patYoY ?? 0).compareTo(a.patYoY ?? 0));
      case _Filter.profitDown:
        list.sort((a, b) => (a.patYoY ?? 0).compareTo(b.patYoY ?? 0));
      case _Filter.movers:
        list.sort((a, b) => b.reaction!.abs().compareTo(a.reaction!.abs()));
      default:
        break;
    }
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final feed = ref.watch(todayFeedProvider);
    final calendar = ref.watch(calendarProvider);
    final watch = ref.watch(watchlistProvider).toSet();
    final now = DateTime.now();
    final todayId = dateId(now);
    final todayCalls = [
      for (final d in calendar.value ?? const <CalendarDay>[])
        if (dateId(d.date) == todayId)
          for (final e in d.events)
            if (e.type == EventType.concall) e,
    ];
    final items = feed.value ?? const <FeedItem>[];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text("Today's Results"),
            Text(
              '${_greeting(now)} · ${dayFormat.format(now)}',
              style: Theme.of(context).textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(todayFeedProvider);
          ref.invalidate(calendarProvider);
          ref.invalidate(seasonProvider);
          ref.invalidate(ordersProvider);
          ref.invalidate(iposProvider);
          ref.invalidate(moversProvider);
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            const SampleDataBanner(),
            const StockSearchBar(),
            const _AtAGlance(),
            _WatchlistToday(
              results: items.where((i) => watch.contains(i.symbol)).toList(),
              calls: todayCalls.where((e) => watch.contains(e.symbol)).toList(),
            ),
            const YourStocksTodayCard(),
            const TopMoversCard(),
            SectionHeader(
              'Results announced',
              trailing: items.isEmpty
                  ? null
                  : Text(
                      '${items.length} today',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
            ),
            if (items.isNotEmpty)
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 4,
                  ),
                  children: [
                    for (final f in _Filter.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(_filterLabels[f]!),
                          selected: _filter == f,
                          onSelected: (_) => setState(() => _filter = f),
                        ),
                      ),
                  ],
                ),
              ),
            ...feed.when(
              loading: () => [
                const Padding(padding: EdgeInsets.all(24), child: loading),
              ],
              error: (e, s) => [asyncError(e, s)],
              data: (all) {
                final list = _apply(all, watch);
                if (list.isEmpty) {
                  return [
                    EmptyState(
                      icon: Icons.hourglass_empty,
                      message: all.isEmpty
                          ? 'No results announced yet today.\n'
                                'They appear here within minutes of filing.'
                          : 'Nothing matches "${_filterLabels[_filter]}".',
                    ),
                  ];
                }
                return [for (final i in list) _FeedCard(i)];
              },
            ),
            SectionHeader(
              'Concalls today',
              trailing: TextButton(
                onPressed: () => context.push('/calendar'),
                child: const Text('Calendar'),
              ),
            ),
            if (todayCalls.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text('No concalls scheduled today.'),
              )
            else
              Card(
                child: Column(
                  children: [
                    for (final e in todayCalls)
                      ListTile(
                        leading: CircleAvatar(
                          radius: 18,
                          backgroundColor: Theme.of(
                            context,
                          ).colorScheme.tertiaryContainer,
                          child: const Icon(Icons.call, size: 18),
                        ),
                        title: Text(e.name),
                        subtitle: Text(e.note ?? 'Earnings call'),
                        trailing: Text(
                          e.time ?? '',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        onTap: () => context.push(
                          '/company/${Uri.encodeComponent(e.symbol)}',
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

  static String _greeting(DateTime t) => t.hour < 12
      ? 'Good morning'
      : t.hour < 17
      ? 'Good afternoon'
      : 'Good evening';
}

// --------------------------------------------------------------------- hero

// --------------------------------------------------------- watchlist today

class _WatchlistToday extends StatelessWidget {
  const _WatchlistToday({required this.results, required this.calls});
  final List<FeedItem> results;
  final List<CalendarEvent> calls;

  @override
  Widget build(BuildContext context) {
    if (results.isEmpty && calls.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.secondaryContainer.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.star, size: 18, color: Colors.amber),
                const SizedBox(width: 6),
                Text(
                  'Your watchlist today',
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ],
            ),
            for (final r in results)
              _line(
                context,
                Icons.receipt_long_outlined,
                '${r.symbol} ${r.period}: profit ${pct(r.patYoY)} YoY',
                r.symbol,
                color: r.patYoY == null
                    ? null
                    : (r.patYoY! >= 0 ? gainColor : lossColor),
              ),
            for (final c in calls)
              _line(
                context,
                Icons.call_outlined,
                '${c.symbol}: concall${c.time == null ? ' today' : ' at ${c.time}'}',
                c.symbol,
              ),
          ],
        ),
      ),
    );
  }

  Widget _line(
    BuildContext context,
    IconData icon,
    String text,
    String symbol, {
    Color? color,
  }) => InkWell(
    onTap: () => context.push('/company/${Uri.encodeComponent(symbol)}'),
    child: Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    ),
  );
}

// --------------------------------------------------------------- feed card

class _FeedCard extends StatelessWidget {
  const _FeedCard(this.item);
  final FeedItem item;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final edge = item.patYoY == null
        ? Colors.grey
        : (item.patYoY! >= 0 ? gainColor : lossColor);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () =>
            context.push('/company/${Uri.encodeComponent(item.symbol)}'),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 4, color: edge),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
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
                                  item.name,
                                  style: t.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                Text(
                                  '${item.symbol} · ${periodLabel(item.period)}'
                                  '${item.announcedAt == null ? '' : ' · ${timeFormat.format(item.announcedAt!)}'}',
                                  style: t.bodySmall,
                                ),
                              ],
                            ),
                          ),
                          if (item.reaction != null) _Reaction(item.reaction!),
                          WatchButton(item.symbol),
                        ],
                      ),
                      if (item.story.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final b in item.story.take(2)) StoryBadge(b),
                          ],
                        ),
                      ],
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _MiniMetric(
                              'Sales',
                              crore(item.revenue),
                              item.revenueYoY,
                            ),
                          ),
                          Expanded(
                            child: _MiniMetric(
                              'Profit',
                              crore(item.pat),
                              item.patYoY,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Reaction extends StatelessWidget {
  const _Reaction(this.v);
  final double v;

  @override
  Widget build(BuildContext context) {
    final c = v >= 0 ? gainColor : lossColor;
    return Tooltip(
      message: 'Share price move after the results',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              v >= 0 ? Icons.arrow_upward : Icons.arrow_downward,
              size: 13,
              color: c,
            ),
            Text(
              pct(v.abs()).replaceAll('+', ''),
              style: TextStyle(
                color: c,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric(this.label, this.value, this.yoy);
  final String label, value;
  final double? yoy;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = yoy == null ? null : (yoy! >= 0 ? gainColor : lossColor);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: t.labelSmall),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: value,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (yoy != null)
                TextSpan(
                  text: '  ${pct(yoy)}',
                  style: TextStyle(color: c, fontWeight: FontWeight.w700),
                ),
            ],
          ),
          style: t.bodyMedium,
        ),
      ],
    );
  }
}

/// The most important things, one tap away: your portfolio, stocks that
/// need a look, and your briefing.
class _AtAGlance extends ConsumerWidget {
  const _AtAGlance();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final holdings = [
      for (final h in ref.watch(holdingsProvider))
        if (h.quantity > 1e-9) h,
    ];
    final followed = ref.watch(followedProvider);
    if (holdings.isEmpty && followed.isEmpty) return const SizedBox.shrink();
    double value = 0, invested = 0;
    var needLook = 0;
    for (final h in holdings) {
      final m = ref.watch(metricsProvider(h.symbol));
      value += h.quantity * (m?.price ?? h.avgPrice);
      invested += h.invested;
      final g = m?.revGrowthTtm ?? m?.revGrowth;
      if (m != null && (m.guidanceDir == -1 || (g != null && g < 25))) {
        needLook++;
      }
    }
    final updates = followed.isEmpty ? 0 : briefingCount(ref);
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    Widget tile(
      IconData icon,
      String label,
      String big,
      String? small,
      Color? smallColor,
      VoidCallback onTap,
    ) => Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 16, color: scheme.primary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      label,
                      style: t.labelSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                big,
                style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (small != null)
                Text(
                  small,
                  style: t.labelSmall?.copyWith(
                    color: smallColor,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        ),
      ),
    );
    final pl = value - invested;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            if (holdings.isNotEmpty)
              tile(
                Icons.account_balance_wallet_outlined,
                'Portfolio',
                rupees(value),
                invested > 0 ? pct(pl / invested * 100) : null,
                pl >= 0 ? gainColor : lossColor,
                () => context.go('/watchlist'),
              ),
            if (holdings.isNotEmpty)
              tile(
                Icons.flag_outlined,
                'Need a look',
                '$needLook',
                needLook == 0 ? 'all on track' : 'of ${holdings.length} stocks',
                needLook == 0 ? gainColor : lossColor,
                () => context.go('/watchlist'),
              ),
            tile(
              Icons.wb_sunny_outlined,
              'Briefing',
              updates == 0 ? 'Quiet' : '$updates new',
              'your stocks',
              null,
              () => context.push('/briefing'),
            ),
          ],
        ),
      ),
    );
  }
}
