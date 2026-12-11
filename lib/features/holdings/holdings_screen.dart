import 'dart:convert';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';
import '../portfolio/portfolio_tabs.dart' show SizingAlertsCard;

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
    // Fully sold stocks leave the list (they stay in P&L).
    final rows = [
      for (final h in holdings)
        if (h.quantity > 1e-9)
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
          brokenThesis: r.$1.brokenRules(r.$2),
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
            tooltip: 'Import from your broker',
            icon: const Icon(Icons.upload_file_outlined),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => const _ImportDialog(),
            ),
          ),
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
                  xirrPct: xirr([
                    for (final h in holdings)
                      for (final l in h.lots)
                        if (l.date != null) (l.date!, -l.quantity * l.price),
                    for (final h in holdings)
                      for (final l in h.sales)
                        if (l.date != null) (l.date!, l.quantity * l.price),
                    (
                      DateTime.now(),
                      rows.fold<double>(
                        0,
                        (a, r) =>
                            a +
                            r.$1.openLots
                                .where((l) => l.date != null)
                                .fold<double>(
                                  0,
                                  (b, l) =>
                                      b + l.quantity * (r.$2?.price ?? l.price),
                                ),
                      ),
                    ),
                  ]),
                ),
                const SizingAlertsCard(),
                for (final r in rows)
                  _HoldingTile(
                    holding: r.$1,
                    m: r.$2,
                    name: r.$3?.name,
                    weightPct: total > 0 ? valueOf(r) / total * 100 : 0,
                    total: total,
                    verdict: verdicts[r.$1.symbol]!,
                    swap: _swapIdea(
                      ref,
                      r.$1.symbol,
                      r.$3?.sector,
                      verdicts[r.$1.symbol]!.action,
                      {for (final x in holdings) x.symbol},
                    ),
                    onEdit: () => _edit(context, ref, r.$1),
                  ),
                MoreDetails(
                  title: 'Portfolio analysis',
                  children: [
                    _HealthCard(rows: rows, valueOf: valueOf, total: total),
                    _QualityCard(rows: rows, valueOf: valueOf, total: total),
                    _TaxCard(
                      taxView(holdings, {
                        for (final r in rows) r.$1.symbol: r.$2?.price,
                      }, DateTime.now()),
                    ),
                    _SectorMix(
                      bySector: bySector,
                      total: total,
                      rows: rows,
                      valueOf: valueOf,
                    ),
                  ],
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

  /// For a weak holding: the strongest pick-quality stock in the same sector
  /// that you don't own.
  static String? _swapIdea(
    WidgetRef ref,
    String symbol,
    String? sector,
    HoldingAction a,
    Set<String> owned,
  ) {
    if (sector == null ||
        sector.isEmpty ||
        (a != HoldingAction.review && a != HoldingAction.exit))
      return null;
    final lite = {
      for (final c
          in ref.read(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c,
    };
    final best = (ref.read(screenerProvider).value ?? const <StockMetrics>[])
        .where(
          (m) =>
              m.multibagger != null &&
              !owned.contains(m.symbol) &&
              lite[m.symbol]?.sector == sector,
        )
        .fold<StockMetrics?>(
          null,
          (b, m) => b == null || m.multibagger! > b.multibagger! ? m : b,
        );
    if (best == null) return null;
    return '${lite[best.symbol]?.name ?? best.symbol} (Multibagger Potential ${best.multibagger!.round()})';
  }

  static int _order(HoldingAction a) => switch (a) {
    HoldingAction.exit => 0,
    HoldingAction.review => 1,
    HoldingAction.addMore => 2,
    HoldingAction.hold => 3,
  };

  Future<void> _edit(BuildContext context, WidgetRef ref, Holding? h) async {
    if (h != null) {
      await showDialog<void>(context: context, builder: (_) => _EditDialog(h));
      return;
    }
    final result = await showDialog<(String, Lot)?>(
      context: context,
      builder: (_) => const _AddLotDialog(),
    );
    if (result != null) {
      await ref.read(holdingsProvider.notifier).addLot(result.$1, result.$2);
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

String _rupees(double v) => rupees(v);

class _Summary extends StatelessWidget {
  const _Summary({
    required this.total,
    required this.invested,
    required this.verdicts,
    this.xirrPct,
  });
  final double total, invested;
  final List<HoldingVerdict> verdicts;
  final double? xirrPct;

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
            Text('Portfolio value', style: text.labelLarge),
            Text(
              _rupees(total),
              style: text.headlineMedium?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
              ),
            ),
            Text(
              '${pl >= 0 ? '+' : '−'}${_rupees(pl.abs())} '
              '(${invested > 0 ? _pct(pl / invested * 100) : '—'}) on ${_rupees(invested)} invested',
              style: TextStyle(
                color: pl >= 0 ? gainColor : lossColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              xirrPct == null
                  ? 'Add buy dates to see your yearly return (XIRR)'
                  : 'Yearly return (XIRR): ${_pct(xirrPct!)}',
              style: text.bodySmall,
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

/// Portfolio quality, risk, performance vs the market and dividend income.
class _HealthCard extends ConsumerWidget {
  const _HealthCard({
    required this.rows,
    required this.valueOf,
    required this.total,
  });
  final List<(Holding, StockMetrics?, CompanyLite?)> rows;
  final double Function((Holding, StockMetrics?, CompanyLite?)) valueOf;
  final double total;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (total <= 0) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    double? weighted(double? Function(StockMetrics) f) {
      var w = 0.0, sum = 0.0;
      for (final r in rows) {
        final v = r.$2 == null ? null : f(r.$2!);
        if (v == null) continue;
        w += valueOf(r);
        sum += v * valueOf(r);
      }
      return w > 0 ? sum / w : null;
    }

    final gs = weighted((m) => m.growthScore);
    final vol = weighted((m) => m.volatility);
    final dd = weighted((m) => m.from52wHigh);
    final m6 = weighted((m) => m.ret6m);
    final mkt = ref.watch(marketMoodProvider).value?.m6;
    final flagged = rows
        .where(
          (r) => (r.$2?.redFlagCount ?? 0) > 0 || (r.$2?.eventFlags ?? 0) > 0,
        )
        .length;
    final income = rows.fold<double>(
      0,
      (a, r) => a + (r.$2?.dividendPerShare ?? 0) * r.$1.quantity,
    );
    final invested = rows.fold<double>(0, (a, r) => a + r.$1.invested);
    Widget row(String a, String b, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          Expanded(child: Text(a, style: text.bodySmall)),
          Text(
            b,
            style: text.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Portfolio health', style: text.titleMedium),
            if (gs != null)
              row(
                'Average Growth Score (by value)',
                '${gs.round()}/100',
                color: gs >= 65 ? gainColor : (gs < 45 ? lossColor : null),
              ),
            row(
              'Holdings with red flags',
              '$flagged of ${rows.length}',
              color: flagged > 0 ? lossColor : gainColor,
            ),
            if (vol != null)
              row('Typical yearly swing (volatility)', '${vol.round()}%'),
            if (dd != null)
              row(
                'Average distance from 52-week highs',
                '${dd.toStringAsFixed(0)}%',
              ),
            if (m6 != null)
              row(
                '6-month return${mkt != null ? ' vs median stock ${mkt >= 0 ? '+' : ''}${mkt.toStringAsFixed(0)}%' : ''}',
                '${m6 >= 0 ? '+' : ''}${m6.toStringAsFixed(1)}%',
                color: mkt == null ? null : (m6 >= mkt ? gainColor : lossColor),
              ),
            if (income > 0)
              row(
                'Yearly dividend income',
                '${_rupees(income)}${invested > 0 ? ' (${(income / invested * 100).toStringAsFixed(1)}% on cost)' : ''}',
              ),
          ],
        ),
      ),
    );
  }
}

class _TaxCard extends StatelessWidget {
  const _TaxCard(this.t);
  final TaxView t;

  @override
  Widget build(BuildContext context) {
    if (t.stcg == 0 &&
        t.ltcg == 0 &&
        t.lossesAvailable == 0 &&
        t.tips.isEmpty) {
      return const SizedBox.shrink();
    }
    final text = Theme.of(context).textTheme;
    Widget row(String a, String b) => Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        children: [
          Expanded(child: Text(a, style: text.bodySmall)),
          Text(b, style: text.bodyMedium),
        ],
      ),
    );
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Tax if you sold everything today', style: text.titleMedium),
            row('Short-term gains (held ≤ 1 year, 20%)', _rupees(t.stcg)),
            row(
              'Long-term gains (held > 1 year, 12.5% above ₹1.25 L)',
              _rupees(t.ltcg),
            ),
            row('Losses you could book', _rupees(t.lossesAvailable)),
            row('Estimated tax', _rupees(t.estTax)),
            for (final tip in t.tips.take(4))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('💡 $tip', style: text.bodySmall),
              ),
            const SizedBox(height: 4),
            Text(
              'An estimate for listed shares, not tax advice.',
              style: text.bodySmall,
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

class _HoldingTile extends StatefulWidget {
  const _HoldingTile({
    required this.holding,
    required this.m,
    required this.name,
    required this.weightPct,
    required this.total,
    required this.verdict,
    required this.onEdit,
    this.swap,
  });
  final String? swap;
  final Holding holding;
  final StockMetrics? m;
  final String? name;
  final double weightPct, total;
  final HoldingVerdict verdict;
  final VoidCallback onEdit;

  @override
  State<_HoldingTile> createState() => _HoldingTileState();
}

/// One holding: the essentials in two lines; everything else on "Details".
class _HoldingTileState extends State<_HoldingTile> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final holding = widget.holding, m = widget.m;
    final weightPct = widget.weightPct, total = widget.total;
    final text = Theme.of(context).textTheme;
    final price = m?.price;
    final ret = price != null && holding.avgPrice > 0
        ? (price / holding.avgPrice - 1) * 100
        : null;
    final value = holding.quantity * (price ?? holding.avgPrice);
    final reasons = widget.verdict.reasons;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: InkWell(
        onTap: () =>
            context.push('/company/${Uri.encodeComponent(holding.symbol)}'),
        onLongPress: widget.onEdit,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 6, 8),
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
                          widget.name ?? holding.symbol,
                          style: text.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '${holding.quantity.toStringAsFixed(holding.quantity % 1 == 0 ? 0 : 2)} sh'
                          ' · avg ${_rupees(holding.avgPrice)}'
                          ' · ${weightPct.toStringAsFixed(0)}%',
                          style: text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _rupees(value),
                        style: text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (ret != null)
                        Text(
                          _pct(ret),
                          style: TextStyle(
                            color: ret >= 0 ? gainColor : lossColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ),
                  IconButton(
                    tooltip: 'Edit ${holding.symbol}',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: widget.onEdit,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _ActionChip(widget.verdict.action),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      reasons.isEmpty ? '' : reasons.first,
                      style: text.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => setState(() => _open = !_open),
                    child: Text(_open ? 'Less' : 'Details'),
                  ),
                ],
              ),
              if (_open)
                Padding(
                  padding: const EdgeInsets.only(right: 8, bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${holding.quantity.toStringAsFixed(holding.quantity % 1 == 0 ? 0 : 2)} @ ₹${holding.avgPrice.toStringAsFixed(2)}'
                        '${price != null ? ' · now ₹${price.toStringAsFixed(2)}' : ''}'
                        ' · ${weightPct.toStringAsFixed(1)}% of portfolio',
                        style: text.bodySmall,
                      ),
                      if (holding.targetPct != null &&
                          (weightPct - holding.targetPct!).abs() >= 2)
                        Text(
                          weightPct > holding.targetPct!
                              ? 'Above your ${holding.targetPct!.toStringAsFixed(0)}% target: trim about '
                                    '${_rupees((weightPct - holding.targetPct!) / 100 * total)}'
                              : 'Below your ${holding.targetPct!.toStringAsFixed(0)}% target: top up about '
                                    '${_rupees((holding.targetPct! - weightPct) / 100 * total)}',
                          style: text.bodySmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (trailingStop(m) != null)
                        Text(
                          'Trailing stop ₹${trailingStop(m)!.toStringAsFixed(0)}'
                          '${m?.price != null ? ' (${((trailingStop(m)! / m!.price! - 1) * 100).toStringAsFixed(0)}% from now)' : ''}',
                          style: text.bodySmall,
                        ),
                      if (holding.note != null && holding.note!.isNotEmpty)
                        Text(
                          'Your thesis: ${holding.note}',
                          style: text.bodySmall?.copyWith(
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      const SizedBox(height: 4),
                      for (final r in reasons.skip(1).take(3))
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text('• $r', style: text.bodySmall),
                        ),
                      if (m != null) ..._insights(context, m, weightPct),
                      _CallDigest(holding.symbol),
                      if (widget.swap != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'Swap idea in the same sector: ${widget.swap}',
                            style: text.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Add a purchase (a new holding, or another lot of one you already own).
class _AddLotDialog extends ConsumerStatefulWidget {
  const _AddLotDialog();

  @override
  ConsumerState<_AddLotDialog> createState() => _AddLotDialogState();
}

class _AddLotDialogState extends ConsumerState<_AddLotDialog> {
  String? _symbol;
  DateTime? _date;
  final _qty = TextEditingController();
  final _price = TextEditingController();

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
      title: const Text('Add a holding'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(labelText: 'Quantity'),
              onChanged: (_) => setState(() {}),
            ),
            TextField(
              controller: _price,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Average buy price (₹)',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _date == null
                        ? 'Buy date (for returns & tax)'
                        : 'Bought ${_date!.toIso8601String().substring(0, 10)}',
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                      initialDate: _date ?? DateTime.now(),
                    );
                    if (d != null) setState(() => _date = d);
                  },
                  child: const Text('Pick date'),
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: valid
              ? () => Navigator.pop(context, (_symbol!, Lot(qty, price, _date)))
              : null,
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Edit a holding: target %, its lots, or remove it.
class _EditDialog extends ConsumerStatefulWidget {
  const _EditDialog(this.holding);
  final Holding holding;

  @override
  ConsumerState<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends ConsumerState<_EditDialog> {
  late List<Lot> _lots = [...widget.holding.lots];
  late List<Lot> _sales = [...widget.holding.sales];
  final _sellQty = TextEditingController();
  final _sellPrice = TextEditingController();
  DateTime _sellDate = DateTime.now();
  String? _sellError;
  late final _note = TextEditingController(text: widget.holding.note ?? '');
  static const _defaults = {
    'sales': 15.0,
    'profit': 15.0,
    'gs': 60.0,
    'margin': 0.0,
    'flags': 0.0,
  };
  late final Map<String, bool> _on = {
    for (final k in _defaults.keys)
      k: widget.holding.rules.any((r) => r.kind == k),
  };
  late final Map<String, TextEditingController> _val = {
    for (final e in _defaults.entries)
      e.key: TextEditingController(
        text:
            (widget.holding.rules
                        .where((r) => r.kind == e.key)
                        .firstOrNull
                        ?.value ??
                    e.value)
                .toStringAsFixed(0),
      ),
  };
  late final _target = TextEditingController(
    text: widget.holding.targetPct?.toString() ?? '',
  );

  void _addSale() {
    final q = double.tryParse(_sellQty.text.trim());
    final p = double.tryParse(_sellPrice.text.trim());
    final held =
        _lots.fold<double>(0, (a, l) => a + l.quantity) -
        _sales.fold<double>(0, (a, l) => a + l.quantity);
    setState(() {
      if (q == null || q <= 0 || p == null || p <= 0) {
        _sellError = 'Enter the quantity and price sold';
      } else if (q > held + 1e-9) {
        _sellError = 'You hold only ${held.toStringAsFixed(0)} shares';
      } else {
        _sales = [..._sales, Lot(q, p, _sellDate)];
        _sellQty.clear();
        _sellPrice.clear();
        _sellError = null;
      }
    });
  }

  @override
  void dispose() {
    _sellQty.dispose();
    _sellPrice.dispose();
    _target.dispose();
    _note.dispose();
    for (final c in _val.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AlertDialog(
      title: Text('Edit ${widget.holding.symbol}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _target,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: 'Target % of portfolio (optional)',
                helperText: 'Used to suggest trimming or topping up',
              ),
            ),
            const SizedBox(height: 12),
            Text('Your thesis', style: text.labelLarge),
            TextField(
              controller: _note,
              maxLines: 2,
              decoration: const InputDecoration(
                hintText: 'Why you bought it (optional)',
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Alert me (Review) if this stops being true:',
              style: text.bodySmall,
            ),
            for (final k in _defaults.keys)
              Row(
                children: [
                  Checkbox(
                    value: _on[k],
                    onChanged: (v) => setState(() => _on[k] = v ?? false),
                  ),
                  Expanded(
                    child: Text(ThesisRule.labels[k]!, style: text.bodySmall),
                  ),
                  if (k != 'margin' && k != 'flags')
                    SizedBox(
                      width: 52,
                      child: TextField(
                        controller: _val[k],
                        enabled: _on[k],
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          isDense: true,
                          suffixText: k == 'gs' ? '' : '%',
                        ),
                      ),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            Text('Purchases', style: text.labelLarge),
            for (final (i, l) in _lots.indexed)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${l.quantity} @ ₹${l.price}${l.date != null ? ' on ${l.date!.toIso8601String().substring(0, 10)}' : ' (no date)'}',
                      style: text.bodySmall,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove this purchase',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: _lots.length > 1
                        ? () => setState(() => _lots = [..._lots]..removeAt(i))
                        : null,
                  ),
                ],
              ),
            const SizedBox(height: 12),
            Text('Sales', style: text.labelLarge),
            Text(
              'Matched to your oldest shares first, as tax rules count it.',
              style: text.bodySmall,
            ),
            for (final (i, l) in _sales.indexed)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Sold ${l.quantity} @ ₹${l.price}${l.date != null ? ' on ${l.date!.toIso8601String().substring(0, 10)}' : ''}',
                      style: text.bodySmall,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove this sale',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () =>
                        setState(() => _sales = [..._sales]..removeAt(i)),
                  ),
                ],
              ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _sellQty,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Qty sold',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _sellPrice,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      labelText: 'Price ₹',
                    ),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.event, size: 18),
                  label: Text(_sellDate.toIso8601String().substring(0, 10)),
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _sellDate,
                      firstDate: DateTime(2000),
                      lastDate: DateTime.now(),
                    );
                    if (d != null) setState(() => _sellDate = d);
                  },
                ),
                const Spacer(),
                OutlinedButton(
                  onPressed: _addSale,
                  child: const Text('Record sale'),
                ),
              ],
            ),
            if (_sellError != null)
              Text(
                _sellError!,
                style: text.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await ref
                .read(holdingsProvider.notifier)
                .remove(widget.holding.symbol);
            if (context.mounted) Navigator.pop(context);
          },
          child: const Text('Remove holding'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () async {
            final t = double.tryParse(_target.text.trim());
            await ref
                .read(holdingsProvider.notifier)
                .upsert(
                  widget.holding.copyWith(
                    lots: _lots,
                    sales: _sales,
                    targetPct: t,
                    clearTarget: t == null,
                    note: _note.text.trim(),
                    rules: [
                      for (final k in _defaults.keys)
                        if (_on[k] == true)
                          ThesisRule(
                            k,
                            double.tryParse(_val[k]!.text.trim()) ??
                                _defaults[k]!,
                          ),
                    ],
                  ),
                );
            if (context.mounted) Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

/// Paste a holdings file exported from a broker (Zerodha, Groww, Upstox...).
class _ImportDialog extends ConsumerStatefulWidget {
  const _ImportDialog();

  @override
  ConsumerState<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends ConsumerState<_ImportDialog> {
  final _text = TextEditingController();
  String? _result;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _import(String csv) async {
    final companies =
        ref.read(companiesProvider).value ?? const <CompanyLite>[];
    final (lots, skipped) = parseBrokerCsv(csv, companies);
    for (final (sym, lot) in lots) {
      await ref.read(holdingsProvider.notifier).addLot(sym, lot);
    }
    setState(
      () => _result = lots.isEmpty
          ? (skipped.isNotEmpty
                ? skipped.first
                : 'Nothing found to import. Is it a holdings CSV?')
          : 'Imported ${lots.length} holding(s).'
                '${skipped.isEmpty ? '' : ' Not matched: ${skipped.take(8).join(', ')}'}',
    );
  }

  Future<void> _pickFile() async {
    setState(() => _busy = true);
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['csv', 'txt'],
      );
      if (picked.isNotEmpty) {
        final bytes = await picked.first.readAsBytes();
        await _import(utf8.decode(bytes, allowMalformed: true));
      }
    } catch (e) {
      setState(() => _result = 'Could not read that file: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Import from your broker'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Download your holdings as a CSV file from your broker (Zerodha '
              'Console → Portfolio → Holdings → Download → CSV; Groww, Upstox '
              'and others have similar options), then choose it here. It needs '
              'columns for the stock (symbol or name), quantity and average price.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: _busy ? null : _pickFile,
              icon: const Icon(Icons.folder_open),
              label: Text(_busy ? 'Reading…' : 'Choose CSV file'),
            ),
            const SizedBox(height: 10),
            const Text(
              'Or paste the file\'s contents:',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _text,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'Paste CSV here',
              ),
            ),
            if (_result != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_result!, style: const TextStyle(fontSize: 12)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        TextButton(
          onPressed: () => _import(_text.text),
          child: const Text('Import pasted text'),
        ),
      ],
    );
  }
}

/// Parse a broker holdings CSV: returns (symbol, lot) pairs and unmatched rows.
(List<(String, Lot)>, List<String>) parseBrokerCsv(
  String csv,
  List<CompanyLite> companies,
) {
  final lines = csv
      .split(RegExp(r'\r?\n'))
      .where((l) => l.trim().isNotEmpty)
      .toList();
  if (lines.length < 2) return (const [], const []);
  List<String> cells(String l) => l
      .split(RegExp(r',(?=(?:[^"]*"[^"]*")*[^"]*$)'))
      .map((c) => c.replaceAll('"', '').trim())
      .toList();
  final head = cells(lines.first).map((h) => h.toLowerCase()).toList();
  int col(List<String> keys) => head.indexWhere((h) => keys.any(h.contains));
  final cSym = col([
    'symbol',
    'instrument',
    'scrip',
    'tradingsymbol',
    'stock',
    'name',
    'company',
  ]);
  final cQty = col(['qty', 'quantity', 'shares']);
  final cAvg = col([
    'avg',
    'average',
    'buy price',
    'cost price',
    'purchase price',
  ]);
  if (cSym < 0 || cQty < 0 || cAvg < 0)
    return (
      const [],
      ['Could not find stock / quantity / average price columns'],
    );
  final bySym = {for (final c in companies) c.symbol.toUpperCase(): c.symbol};
  final out = <(String, Lot)>[];
  final skipped = <String>[];
  for (final l in lines.skip(1)) {
    final c = cells(l);
    if (c.length <= [cSym, cQty, cAvg].reduce(math.max)) continue;
    final raw = c[cSym].replaceAll(RegExp(r'-(EQ|BE|BZ)$'), '').trim();
    final qty = double.tryParse(c[cQty].replaceAll(',', ''));
    final avg = double.tryParse(c[cAvg].replaceAll(',', ''));
    if (raw.isEmpty || qty == null || qty <= 0 || avg == null || avg <= 0)
      continue;
    var sym = bySym[raw.toUpperCase()];
    if (sym == null) {
      final low = raw.toLowerCase();
      final hit =
          companies.where((x) => x.name.toLowerCase() == low).firstOrNull ??
          companies
              .where(
                (x) =>
                    x.name.toLowerCase().startsWith(low) ||
                    low.startsWith(x.name.toLowerCase()),
              )
              .firstOrNull;
      sym = hit?.symbol;
    }
    if (sym == null) {
      skipped.add(raw);
    } else {
      out.add((sym, Lot(qty, avg)));
    }
  }
  return (out, skipped);
}

/// Per holding: would the picker buy it today, is management delivering what
/// it guided, and is the position sized for its conviction.
List<Widget> _insights(BuildContext context, StockMetrics m, double weightPct) {
  final text = Theme.of(context).textTheme;
  final out = <Widget>[];
  Widget line(String s, {Color? color, bool bold = false}) => Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Text(
      s,
      style: text.bodySmall?.copyWith(
        color: color,
        fontWeight: bold ? FontWeight.w600 : null,
      ),
    ),
  );
  if (m.failedChecks.isEmpty && m.growthScore != null) {
    out.add(
      line(
        '✓ Passes every picker check: the picker would buy it today',
        color: gainColor,
        bold: true,
      ),
    );
  } else if (m.failedChecks.isNotEmpty) {
    out.add(
      line(
        'Picker checks failed: ${m.failedChecks.map((c) => pickerChecks[c]?.$2 ?? c).join('; ')}',
        color: m.failedChecks.length >= 3 ? lossColor : null,
      ),
    );
  }
  if (m.deliveryGap != null &&
      m.guidedRevGrowth != null &&
      m.revGrowth != null) {
    final gap = m.deliveryGap!;
    final verdict = gap >= 3
        ? 'ahead of'
        : (gap <= -3 ? 'behind' : 'in line with');
    out.add(
      line(
        'Promise vs delivery: sales ${m.revGrowth! >= 0 ? '+' : ''}${m.revGrowth!.toStringAsFixed(0)}% '
        'vs ${m.guidedRevGrowth!.toStringAsFixed(0)}% guided ($verdict guidance)',
        color: gap >= 3 ? gainColor : (gap <= -3 ? lossColor : null),
      ),
    );
  }
  if ((m.guidanceRaises ?? 0) >= 2) {
    out.add(
      line(
        'Raised guidance ${m.guidanceRaises!.round()} calls in a row',
        color: gainColor,
      ),
    );
  }
  final size = RegExp(r'(\d+)\D+(\d+)').firstMatch(m.sizeHint ?? '');
  if (size != null) {
    final lo = double.parse(size[1]!), hi = double.parse(size[2]!);
    if (weightPct > hi + 2) {
      out.add(
        line(
          'Size guide ${lo.round()}–${hi.round()}% for its conviction: you hold ${weightPct.toStringAsFixed(1)}%, '
          'more than its risk suggests',
          bold: true,
        ),
      );
    } else if (weightPct < lo - 1 && m.failedChecks.isEmpty) {
      out.add(
        line(
          'Size guide ${lo.round()}–${hi.round()}%: room to add if you still like it',
        ),
      );
    }
  }
  return out;
}

/// What changed in the latest concall, in a few lines.
class _CallDigest extends ConsumerWidget {
  const _CallDigest(this.symbol);
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final calls =
        ref.watch(concallsProvider(symbol)).value ?? const <Concall>[];
    final last = calls
        .where((c) => !c.isDocument && c.changes != null)
        .firstOrNull;
    if (last == null ||
        last.date == null ||
        DateTime.now().difference(last.date!).inDays > 120) {
      return const SizedBox.shrink();
    }
    final text = Theme.of(context).textTheme;
    final ch = last.changes!;
    final bits = [
      ...last.guidanceDiff
          .where((g) => g.direction != 'reiterated')
          .take(2)
          .map(
            (g) =>
                '${g.label} ${g.direction}${g.now != null ? ' to ${g.now}' : ''}',
          ),
      ...ch.newTopics.take(1).map((t) => 'New: $t'),
      if (ch.toneShift != null && ch.toneShift!.isNotEmpty)
        'Tone: ${ch.toneShift}',
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Latest call (${last.period}): what changed',
            style: text.labelMedium,
          ),
          Text(
            ch.summary,
            style: text.bodySmall,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          for (final b in bits.take(3)) Text('• $b', style: text.bodySmall),
        ],
      ),
    );
  }
}

/// Portfolio quality: value-weighted return on capital, sales growth and
/// management score, and how much money sits in stocks the picker would not buy.
class _QualityCard extends StatelessWidget {
  const _QualityCard({
    required this.rows,
    required this.valueOf,
    required this.total,
  });
  final List<(Holding, StockMetrics?, CompanyLite?)> rows;
  final double Function((Holding, StockMetrics?, CompanyLite?)) valueOf;
  final double total;

  @override
  Widget build(BuildContext context) {
    if (total <= 0) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    double? weighted(double? Function(StockMetrics) f) {
      var w = 0.0, sum = 0.0;
      for (final r in rows) {
        final v = r.$2 == null ? null : f(r.$2!);
        if (v == null) continue;
        w += valueOf(r);
        sum += v * valueOf(r);
      }
      return w > 0 ? sum / w : null;
    }

    final roce = weighted((m) => m.roce ?? m.roe);
    final growth = weighted((m) => m.revGrowthTtm);
    final mgmt = weighted((m) => m.managementScore);
    final failing = rows
        .where((r) => (r.$2?.failedChecks.length ?? 0) >= 2)
        .fold<double>(0, (a, r) => a + valueOf(r));
    final passing = rows
        .where(
          (r) =>
              r.$2 != null &&
              r.$2!.failedChecks.isEmpty &&
              r.$2!.growthScore != null,
        )
        .length;
    Widget fact(String a, String b, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Expanded(child: Text(a, style: text.bodySmall)),
          Text(
            b,
            style: text.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
    final failPct = failing / total * 100;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Portfolio quality', style: text.titleMedium),
            if (roce != null)
              fact(
                'Return on capital (weighted)',
                '${roce.toStringAsFixed(0)}%',
                color: roce >= 15 ? gainColor : (roce < 10 ? lossColor : null),
              ),
            if (growth != null)
              fact(
                'Sales growth, 12 months (weighted)',
                '${growth.toStringAsFixed(0)}%',
                color: growth >= 20
                    ? gainColor
                    : (growth < 8 ? lossColor : null),
              ),
            if (mgmt != null)
              fact(
                'Management score (weighted)',
                '${mgmt.toStringAsFixed(0)}/100',
              ),
            fact(
              'Holdings the picker would buy today',
              '$passing of ${rows.length}',
            ),
            fact(
              'Money in stocks failing 2+ checks',
              '${failPct.toStringAsFixed(0)}%',
              color: failPct >= 40
                  ? lossColor
                  : (failPct <= 15 ? gainColor : null),
            ),
          ],
        ),
      ),
    );
  }
}
