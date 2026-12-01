import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// Sector Potential: which sectors are in a tailwind or a headwind, and why.
class SectorsScreen extends ConsumerWidget {
  const SectorsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sectors = ref.watch(sectorsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Sectors')),
      body: sectors.when(
        loading: () => loading,
        error: asyncError,
        data: (list) => list.isEmpty
            ? const EmptyState(
                icon: Icons.hourglass_top,
                message: 'Sector scores appear after the next daily update.',
              )
            : ListView(
                padding: const EdgeInsets.only(bottom: 24),
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      'Good results don\'t lift a sector when macro, policy or '
                      'global conditions are against it. Each sector is scored '
                      'daily on its companies\' growth, how its stocks move vs '
                      'the market (which prices macro in first), what '
                      'managements say in concalls, margin trend and '
                      'smart-money buying.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                  for (final s in list) _SectorTile(s),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Text(disclaimerText, style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
      ),
    );
  }
}

class _SectorTile extends StatelessWidget {
  const _SectorTile(this.s);
  final SectorInfo s;

  @override
  Widget build(BuildContext context) {
    final color = sectorColor(s.label);
    final text = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: ExpansionTile(
        shape: const Border(),
        title: Text(s.name),
        subtitle: Text('${s.companies} companies', style: text.bodySmall),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${s.score.round()}',
              style: text.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                s.label,
                style: TextStyle(
                  fontSize: 12,
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final r in s.reasons)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('• $r', style: text.bodySmall),
            ),
        ],
      ),
    );
  }
}
