import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/theme.dart';
import '../data/providers.dart';

/// Market mood meter: breadth and trend across all tracked stocks.
class MarketMoodCard extends ConsumerWidget {
  const MarketMoodCard({super.key});

  static Color colorFor(double mood) => mood < 25
      ? lossColor
      : mood < 45
      ? const Color(0xFFF97316)
      : mood < 55
      ? const Color(0xFF64748B)
      : mood < 75
      ? const Color(0xFF65A30D)
      : gainColor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(marketMoodProvider).value;
    if (m == null) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final color = colorFor(m.mood);
    String pct(double? v) => v == null ? '—' : '${v.round()}%';
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Market mood', style: text.titleSmall),
                const Spacer(),
                Text(
                  '${m.label} · ${m.mood.round()}',
                  style: text.titleSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: m.mood / 100,
                minHeight: 8,
                color: color,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${pct(m.above200)} of stocks above their 200-day average · '
              '${pct(m.nearHigh)} near a 52-week high · '
              '${m.tailwinds} sectors in a tailwind, ${m.headwinds} in a headwind',
              style: text.bodySmall,
            ),
            if (m.regime == 'down')
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Market in a downtrend: the picker leans on quality over price momentum.',
                  style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
