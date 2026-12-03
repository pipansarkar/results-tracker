import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// What well-known investors bought and sold in bulk / block deals (2 years).
class SuperstarsScreen extends ConsumerWidget {
  const SuperstarsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stars = ref.watch(superstarsProvider);
    final names = {
      for (final c
          in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c.name,
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Well-known investors')),
      body: stars.when(
        loading: () => loading,
        error: asyncError,
        data: (list) => list.isEmpty
            ? const EmptyState(
                icon: Icons.hourglass_top,
                message: 'Their deals appear after the next daily update.',
              )
            : ListView(
                padding: const EdgeInsets.only(bottom: 24),
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      'Bulk and block deals by well-known investors in the last '
                      '2 years, from NSE disclosures. Only deals above the '
                      'disclosure limits appear, so this is not their full '
                      'portfolio. Net value is buys minus sells in ₹ Cr.',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                  for (final s in list) _StarCard(s, names),
                ],
              ),
      ),
    );
  }
}

class _StarCard extends StatelessWidget {
  const _StarCard(this.s, this.names);
  final Superstar s;
  final Map<String, String> names;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget deal(StarDeal d) => ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      onTap: () => context.push('/company/${Uri.encodeComponent(d.symbol)}'),
      title: Text(names[d.symbol] ?? d.symbol),
      subtitle: Text(
        '${d.symbol} · last deal ${d.last} · ${d.deals} deal${d.deals == 1 ? '' : 's'}',
      ),
      trailing: Text(
        '${d.net >= 0 ? '+' : '−'}₹${d.net.abs().toStringAsFixed(1)} Cr',
        style: TextStyle(
          color: d.net >= 0 ? gainColor : lossColor,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: ExpansionTile(
        shape: const Border(),
        title: Text(s.name, style: text.titleMedium),
        subtitle: Text(
          '${s.buys.length} bought · ${s.sells.length} sold'
          '${s.last != null ? ' · latest ${s.last}' : ''}',
          style: text.bodySmall,
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        children: [
          if (s.buys.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Text('Bought', style: text.labelLarge),
            ),
          for (final d in s.buys) deal(d),
          if (s.sells.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: Text('Sold', style: text.labelLarge),
            ),
          for (final d in s.sells) deal(d),
        ],
      ),
    );
  }
}
