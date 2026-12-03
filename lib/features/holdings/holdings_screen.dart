import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// My Holdings: the user's own portfolio (kept on the phone), checked daily
/// with the same signals as the Multibagger picker.
class HoldingsScreen extends ConsumerWidget {
  const HoldingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final holdings = ref.watch(holdingsProvider);
    final lite = {
      for (final c
          in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c,
    };
    final rows = [
      for (final h in holdings)
        (h, ref.watch(metricsProvider(h.symbol)), lite[h.symbol]),
    ];
    double valueOf((Holding, StockMetrics?, CompanyLite?) r) =>
        r.$1.quantity * (r.$2?.price ?? r.$1.avgPrice);
    final total = rows.fold<double>(0, (a, r) => a + valueOf(r));
    final invested = rows.fold<double>(0, (a, r) => a + r.$1.invested);
    final bySector = <String, double>{};
    for (final r in rows) {
      final sec = (r.$3?.sector ?? '').isEmpty ? 'Other' : r.$3!.sector;
      bySector[sec] = (bySector[sec] ?? 0) + valueOf(r);
    }
    final verdicts = {
      for (final r in rows)
        r.$1.symbol: holdingVerdict(
          r.$2,
          weightPct: total > 0 ? valueOf(r) / total * 100 : 0,
          sectorPct: total > 0
              ? (bySector[(r.$3?.sector ?? '').isEmpty
                            ? 'Other'
                            : r.$3!.sector] ??
                        0) /
                    total *
                    100
              : 0,
        ),
    };
    // Most urgent first: exit, review, add more, hold.
    rows.sort(
      (a, b) =>
          verdicts[a.$1.symbol]!.action.index ==
              verdicts[b.$1.symbol]!.action.index
          ? valueOf(b).compareTo(valueOf(a))
          : _order(
              verdicts[a.$1.symbol]!.action,
            ).compareTo(_order(verdicts[b.$1.symbol]!.action)),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('My holdings'),
        actions: [
          IconButton(
            tooltip: 'Add a holding',
            icon: const Icon(Icons.add),
            onPressed: () => _edit(context, ref, null),
          ),
        ],
      ),
      body: holdings.isEmpty
          ? EmptyState(
              icon: Icons.account_balance_wallet_outlined,
              message:
                  'Add the stocks you own. Each one is checked every day with '
                  'the Multibagger picker\'s signals: add more, hold, review or '
                  'consider exiting, with the reasons. Saved only on this phone.',
              action: FilledButton.icon(
                onPressed: () => _edit(context, ref, null),
                icon: const Icon(Icons.add),
                label: const Text('Add a holding'),
              ),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                _Summary(
                  total: total,
                  invested: invested,
                  verdicts: verdicts.values.toList(),
                ),
                _SectorMix(
                  bySector: bySector,
                  total: total,
                  rows: rows,
                  valueOf: valueOf,
                ),
                for (final r in rows)
                  _HoldingTile(
                    holding: r.$1,
                    m: r.$2,
                    name: r.$3?.name,
                    weightPct: total > 0 ? valueOf(r) / total * 100 : 0,
                    verdict: verdicts[r.$1.symbol]!,
                    onEdit: () => _edit(context, ref, r.$1),
                  ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Text(
                    'Signals come from the app\'s rules (growth, red flags, '
                    'management, sector, Multibagger Potential) and are '
                    'information, not investment advice. Decide for yourself; '
                    'consider taxes and costs before selling.',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
    );
  }

  static int _order(HoldingAction a) => switch (a) {
    HoldingAction.exit => 0,
    HoldingAction.review => 1,
    HoldingAction.addMore => 2,
    HoldingAction.hold => 3,
  };

  Future<void> _edit(BuildContext context, WidgetRef ref, Holding? h) async {
    final result = await showDialog<Holding?>(
      context: context,
      builder: (_) => _HoldingDialog(initial: h),
    );
    if (result != null) {
      await ref.read(holdingsProvider.notifier).upsert(result);
    }
  }
}

(String, Color, IconData) actionStyle(HoldingAction a) => switch (a) {
  HoldingAction.addMore => (
    'Add more',
    const Color(0xFF16A34A),
    Icons.add_circle_outline,
  ),
  HoldingAction.hold => (
    'Hold',
    const Color(0xFF64748B),
    Icons.pause_circle_outline,
  ),
  HoldingAction.review => (
    'Review',
    const Color(0xFFF59E0B),
    Icons.visibility_outlined,
  ),
  HoldingAction.exit => (
    'Consider exiting',
    const Color(0xFFDC2626),
    Icons.logout,
  ),
};

class _ActionChip extends StatelessWidget {
  const _ActionChip(this.action);
  final HoldingAction action;

  @override
  Widget build(BuildContext context) {
    final (label, color, icon) = actionStyle(action);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

String _pct(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)}%';

String _rupees(double v) => v.abs() >= 1e5
    ? '₹${(v / 1e5).toStringAsFixed(2)} L'
    : '₹${v.toStringAsFixed(0)}';

class _Summary extends StatelessWidget {
  const _Summary({
    required this.total,
    required this.invested,
    required this.verdicts,
  });
  final double total, invested;
  final List<HoldingVerdict> verdicts;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final pl = total - invested;
    int count(HoldingAction a) => verdicts.where((v) => v.action == a).length;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Portfolio', style: text.labelLarge),
            Text(
              _rupees(total),
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              '${pl >= 0 ? '+' : '−'}${_rupees(pl.abs())} '
              '(${invested > 0 ? _pct(pl / invested * 100) : '—'}) on ${_rupees(invested)} invested',
              style: TextStyle(
                color: pl >= 0 ? gainColor : lossColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final a in HoldingAction.values)
                  if (count(a) > 0)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ActionChip(a),
                        Text(' ×${count(a)}', style: text.bodySmall),
                      ],
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SectorMix extends StatelessWidget {
  const _SectorMix({
    required this.bySector,
    required this.total,
    required this.rows,
    required this.valueOf,
  });
  final Map<String, double> bySector;
  final double total;
  final List<(Holding, StockMetrics?, CompanyLite?)> rows;
  final double Function((Holding, StockMetrics?, CompanyLite?)) valueOf;

  @override
  Widget build(BuildContext context) {
    if (total <= 0) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final items = bySector.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final warnings = <String>[
      for (final e in items)
        if (e.value / total * 100 >= 35)
          '${(e.value / total * 100).round()}% in ${e.key}: consider spreading across sectors',
      for (final r in rows)
        if (valueOf(r) / total * 100 >= 20)
          '${r.$1.symbol} is ${(valueOf(r) / total * 100).round()}% of the portfolio',
      if (rows.length >= 5 && items.length < 4)
        'Only ${items.length} sectors: low diversification',
    ];
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Sector mix', style: text.titleMedium),
            const SizedBox(height: 6),
            for (final e in items)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 130,
                      child: Text(
                        e.key,
                        style: text.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: e.value / total,
                          minHeight: 6,
                          color: e.value / total >= 0.35 ? lossColor : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${(e.value / total * 100).round()}%',
                      style: text.bodySmall,
                    ),
                  ],
                ),
              ),
            for (final w in warnings)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '⚠ $w',
                  style: text.bodySmall?.copyWith(color: lossColor),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HoldingTile extends StatelessWidget {
  const _HoldingTile({
    required this.holding,
    required this.m,
    required this.name,
    required this.weightPct,
    required this.verdict,
    required this.onEdit,
  });
  final Holding holding;
  final StockMetrics? m;
  final String? name;
  final double weightPct;
  final HoldingVerdict verdict;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final price = m?.price;
    final ret = price != null && holding.avgPrice > 0
        ? (price / holding.avgPrice - 1) * 100
        : null;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: InkWell(
        onTap: () =>
            context.push('/company/${Uri.encodeComponent(holding.symbol)}'),
        onLongPress: onEdit,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      name ?? holding.symbol,
                      style: text.titleSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  _ActionChip(verdict.action),
                  IconButton(
                    tooltip: 'Edit ${holding.symbol}',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: onEdit,
                  ),
                ],
              ),
              Text(
                '${holding.quantity.toStringAsFixed(holding.quantity % 1 == 0 ? 0 : 2)} @ ₹${holding.avgPrice.toStringAsFixed(2)}'
                '${price != null ? ' · now ₹${price.toStringAsFixed(2)}' : ''}'
                ' · ${weightPct.toStringAsFixed(1)}% of portfolio',
                style: text.bodySmall,
              ),
              if (ret != null)
                Text(
                  _pct(ret),
                  style: TextStyle(
                    color: ret >= 0 ? gainColor : lossColor,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              const SizedBox(height: 4),
              for (final r in verdict.reasons.take(3))
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('• $r', style: text.bodySmall),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HoldingDialog extends ConsumerStatefulWidget {
  const _HoldingDialog({this.initial});
  final Holding? initial;

  @override
  ConsumerState<_HoldingDialog> createState() => _HoldingDialogState();
}

class _HoldingDialogState extends ConsumerState<_HoldingDialog> {
  late String? _symbol = widget.initial?.symbol;
  late final _qty = TextEditingController(
    text: widget.initial == null ? '' : widget.initial!.quantity.toString(),
  );
  late final _price = TextEditingController(
    text: widget.initial == null ? '' : widget.initial!.avgPrice.toString(),
  );

  @override
  void dispose() {
    _qty.dispose();
    _price.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final companies =
        ref.watch(companiesProvider).value ?? const <CompanyLite>[];
    final qty = double.tryParse(_qty.text.trim());
    final price = double.tryParse(_price.text.trim());
    final valid =
        _symbol != null && qty != null && qty > 0 && price != null && price > 0;
    return AlertDialog(
      title: Text(
        widget.initial == null
            ? 'Add a holding'
            : 'Edit ${widget.initial!.symbol}',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.initial == null)
            Autocomplete<CompanyLite>(
              displayStringForOption: (c) => '${c.name} (${c.symbol})',
              optionsBuilder: (v) {
                final q = v.text.trim().toLowerCase();
                if (q.isEmpty) return const Iterable<CompanyLite>.empty();
                return companies
                    .where(
                      (c) =>
                          c.symbol.toLowerCase().contains(q) ||
                          c.name.toLowerCase().contains(q),
                    )
                    .take(8);
              },
              onSelected: (c) => setState(() => _symbol = c.symbol),
              fieldViewBuilder: (context, controller, focus, _) => TextField(
                controller: controller,
                focusNode: focus,
                decoration: const InputDecoration(labelText: 'Stock'),
              ),
            ),
          TextField(
            controller: _qty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Quantity'),
            onChanged: (_) => setState(() {}),
          ),
          TextField(
            controller: _price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Average buy price (₹)',
            ),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        if (widget.initial != null)
          TextButton(
            onPressed: () async {
              await ref
                  .read(holdingsProvider.notifier)
                  .remove(widget.initial!.symbol);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Remove'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: valid
              ? () => Navigator.pop(context, Holding(_symbol!, qty, price))
              : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
