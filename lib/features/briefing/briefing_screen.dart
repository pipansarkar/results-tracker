import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';
import '../../widgets/market_mood.dart';
import '../company/insights.dart';

/// One line in the briefing.
class BriefItem {
  final String symbol, title, detail;
  final IconData icon;
  final Color? color;
  const BriefItem(
    this.symbol,
    this.title,
    this.detail,
    this.icon, [
    this.color,
  ]);
}

/// Stocks you hold or watch.
final followedProvider = Provider<Set<String>>(
  (ref) => {
    ...ref.watch(watchlistProvider),
    for (final h in ref.watch(holdingsProvider)) h.symbol,
  },
);

/// Status of each followed stock when you last opened the briefing
/// (saved on the phone), to show what changed since.
Map<String, String> _lastSeen(WidgetRef ref) {
  final raw = ref.read(prefsProvider).getString('briefingSeen');
  if (raw == null) return const {};
  try {
    return Map<String, String>.from(jsonDecode(raw) as Map);
  } catch (_) {
    return const {};
  }
}

List<BriefItem> buildBriefing(
  WidgetRef ref, {
  Map<String, String> seen = const {},
}) {
  final followed = ref.watch(followedProvider);
  final names = {
    for (final c in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
      c.symbol: c.name,
  };
  final items = <BriefItem>[];
  String n(String s) => names[s] ?? s;
  // Results out today.
  for (final f in ref.watch(todayFeedProvider).value ?? const <FeedItem>[]) {
    if (!followed.contains(f.symbol)) continue;
    items.add(
      BriefItem(
        f.symbol,
        '${n(f.symbol)}: ${f.period} results out',
        'Revenue ${f.revenueYoY == null ? '—' : '${f.revenueYoY! >= 0 ? '+' : ''}${f.revenueYoY!.toStringAsFixed(1)}%'} · '
            'profit ${f.patYoY == null ? '—' : '${f.patYoY! >= 0 ? '+' : ''}${f.patYoY!.toStringAsFixed(1)}%'} vs a year ago'
            '${f.vsGuidance != null ? ' · ${f.vsGuidance}' : ''}',
        Icons.receipt_long,
        (f.patYoY ?? 0) >= 0 ? gainColor : lossColor,
      ),
    );
  }
  for (final s in followed) {
    final m = ref.watch(metricsProvider(s));
    if (m == null) continue;
    // Status changes since you last looked.
    final was = seen[s];
    if (m.health != null && was != null && was != m.health) {
      final (label, color, icon) = healthStyle(m.health!);
      items.add(
        BriefItem(
          s,
          '${n(s)}: now $label',
          'Was ${healthStyle(was).$1}. ${m.healthWhy.isEmpty ? '' : m.healthWhy.first}',
          icon,
          color,
        ),
      );
    }
    if ((m.growthScoreChange ?? 0).abs() >= 8) {
      items.add(
        BriefItem(
          s,
          '${n(s)}: Growth Score ${m.growthScoreChange! > 0 ? 'up' : 'down'} ${m.growthScoreChange!.abs().round()}',
          'Now ${m.growthScore?.round() ?? '—'} (about a month ago ${((m.growthScore ?? 0) - m.growthScoreChange!).round()})',
          m.growthScoreChange! > 0 ? Icons.trending_up : Icons.trending_down,
          m.growthScoreChange! > 0 ? gainColor : lossColor,
        ),
      );
    }
    if (m.daysSinceCall != null && m.daysSinceCall! <= 3) {
      items.add(
        BriefItem(
          s,
          '${n(s)}: new concall summary',
          '${m.callTone != null ? 'Tone ${metricValue(m.callTone, 'tone').toLowerCase()}. ' : ''}'
              '${m.guidanceDir != null ? 'Guidance ${metricValue(m.guidanceDir, 'dir').toLowerCase()}.' : ''}',
          Icons.record_voice_over_outlined,
        ),
      );
    }
    if ((m.eventFlags ?? 0) > 0) {
      items.add(
        BriefItem(
          s,
          '${n(s)}: serious red flag',
          m.redFlagCodes ?? 'see the company page',
          Icons.warning_amber_rounded,
          lossColor,
        ),
      );
    }
  }
  // Coming up this week, with a trend-based preview.
  final now = DateTime.now();
  for (final d in ref.watch(calendarProvider).value ?? const <CalendarDay>[]) {
    if (d.date.isBefore(DateTime(now.year, now.month, now.day)) ||
        d.date.isAfter(now.add(const Duration(days: 7))))
      continue;
    for (final e in d.events) {
      if (!followed.contains(e.symbol)) continue;
      final c = ref.watch(companyProvider(e.symbol)).value;
      final ev = c == null
          ? null
          : earningsView(c, ref.watch(metricsProvider(e.symbol)));
      items.add(
        BriefItem(
          e.symbol,
          '${n(e.symbol)}: ${e.type == EventType.results ? 'results' : 'concall'} on ${dayFormat.format(d.date)}',
          ev?.expRevenue != null
              ? 'Trend implies revenue ~${crore(ev!.expRevenue!)}${ev.expProfit != null ? ', profit ~${crore(ev.expProfit!)}' : ''}'
              : (e.note ?? ''),
          Icons.event_outlined,
        ),
      );
    }
  }
  return items;
}

class BriefingScreen extends ConsumerStatefulWidget {
  const BriefingScreen({super.key});

  @override
  ConsumerState<BriefingScreen> createState() => _BriefingScreenState();
}

class _BriefingScreenState extends ConsumerState<BriefingScreen> {
  late final Map<String, String> _seen = _lastSeen(ref);

  bool _saved = false;

  /// Remember today's statuses for the next briefing (once data has loaded).
  void _remember() {
    if (_saved || !ref.read(screenerProvider).hasValue) return;
    _saved = true;
    final now = {
      for (final s in ref.read(followedProvider))
        if (ref.read(metricsProvider(s))?.health case final h?) s: h,
    };
    ref.read(prefsProvider).setString('briefingSeen', jsonEncode(now));
  }

  @override
  Widget build(BuildContext context) {
    final items = buildBriefing(ref, seen: _seen);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _remember();
    });
    final followed = ref.watch(followedProvider);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Your briefing')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          const MarketMoodCard(),
          if (followed.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text(
                'Add stocks to your holdings or watchlist to get a daily briefing on them.',
              ),
            )
          else if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'Nothing new for your ${followed.length} stocks today. '
                'Status changes, results, concalls and red flags show up here.',
              ),
            )
          else
            for (final i in items)
              Card(
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: ListTile(
                  onTap: () =>
                      context.push('/company/${Uri.encodeComponent(i.symbol)}'),
                  leading: Icon(
                    i.icon,
                    color: i.color ?? Theme.of(context).colorScheme.primary,
                  ),
                  title: Text(i.title, style: text.titleSmall),
                  subtitle: i.detail.isEmpty ? null : Text(i.detail),
                ),
              ),
        ],
      ),
    );
  }
}

/// Compact "Your briefing" card for the Today screen.
class BriefingCard extends ConsumerWidget {
  const BriefingCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final followed = ref.watch(followedProvider);
    if (followed.isEmpty) return const SizedBox.shrink();
    final items = buildBriefing(ref, seen: _lastSeen(ref));
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      color: scheme.primaryContainer.withValues(alpha: 0.55),
      child: ListTile(
        onTap: () => context.push('/briefing'),
        leading: const Icon(Icons.wb_sunny_outlined),
        title: const Text('Your briefing'),
        subtitle: Text(
          items.isEmpty
              ? 'Nothing new for your ${followed.length} stocks'
              : '${items.length} update${items.length == 1 ? '' : 's'}: ${items.first.title}',
        ),
        trailing: const Icon(Icons.chevron_right),
      ),
    );
  }
}

/// Number of new briefing updates (for the Today "at a glance" strip).
int briefingCount(WidgetRef ref) =>
    buildBriefing(ref, seen: _lastSeen(ref)).length;
