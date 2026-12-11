import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/format.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../models/portfolio.dart';

String _qty(double q) => q.toStringAsFixed(q % 1 == 0 ? 0 : 2);
String _day(DateTime d) => DateFormatShort.format(d);

/// "11 Dec 2026".
class DateFormatShort {
  static const _m = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  static String format(DateTime d) => '${d.day} ${_m[d.month - 1]} ${d.year}';
}

Future<DateTime?> _pickDate(BuildContext context, DateTime initial) =>
    showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );

/// A labelled section card used by both pages.
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children, this.sub});
  final String title;
  final String? sub;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: text.titleSmall),
            if (sub != null) ...[
              const SizedBox(height: 2),
              Text(sub!, style: text.bodySmall),
            ],
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// Quantity and price side by side, plus a date button.
class _LotFields extends StatelessWidget {
  const _LotFields({
    required this.qty,
    required this.price,
    required this.date,
    required this.onDate,
    required this.onChanged,
    this.priceLabel = 'Price (₹)',
  });
  final TextEditingController qty, price;
  final DateTime date;
  final ValueChanged<DateTime> onDate;
  final VoidCallback onChanged;
  final String priceLabel;

  @override
  Widget build(BuildContext context) {
    const num = TextInputType.numberWithOptions(decimal: true);
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: qty,
                keyboardType: num,
                decoration: const InputDecoration(labelText: 'Quantity'),
                onChanged: (_) => onChanged(),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: price,
                keyboardType: num,
                decoration: InputDecoration(labelText: priceLabel),
                onChanged: (_) => onChanged(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            ),
            icon: const Icon(Icons.event_outlined, size: 20),
            label: Text('Date: ${_day(date)}'),
            onPressed: () async {
              final d = await _pickDate(context, date);
              if (d != null) onDate(d);
            },
          ),
        ),
      ],
    );
  }
}

// ================================================================ Add buy

/// Add a purchase: a new holding, or more shares of one you own.
/// Returns (symbol, lot) or null.
class AddPurchasePage extends ConsumerStatefulWidget {
  const AddPurchasePage({super.key, this.symbol});

  /// Pre-selected stock (adding to a holding you already have).
  final String? symbol;

  @override
  ConsumerState<AddPurchasePage> createState() => _AddPurchasePageState();
}

class _AddPurchasePageState extends ConsumerState<AddPurchasePage> {
  late String? _symbol = widget.symbol;
  String _q = '';
  DateTime _date = DateTime.now();
  bool _byAmount = false;
  final _search = TextEditingController();
  final _qtyC = TextEditingController();
  final _priceC = TextEditingController();
  final _amountC = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    _qtyC.dispose();
    _priceC.dispose();
    _amountC.dispose();
    super.dispose();
  }

  void _choose(String sym) {
    final p = ref.read(metricsProvider(sym))?.price;
    setState(() {
      _symbol = sym;
      _q = '';
      _search.clear();
      if (p != null && _priceC.text.isEmpty)
        _priceC.text = p.toStringAsFixed(2);
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final companies =
        ref.watch(companiesProvider).value ?? const <CompanyLite>[];
    final bySym = {for (final c in companies) c.symbol: c};
    final chosen = bySym[_symbol];
    final m = _symbol == null ? null : ref.watch(metricsProvider(_symbol!));
    final p = double.tryParse(_priceC.text.trim());
    final amount = double.tryParse(_amountC.text.trim());
    final q = _byAmount
        ? (amount != null && p != null && p > 0
              ? (amount / p).floorToDouble()
              : null)
        : double.tryParse(_qtyC.text.trim());
    final valid = _symbol != null && q != null && q > 0 && p != null && p > 0;
    final matches = _q.isEmpty
        ? const <CompanyLite>[]
        : companies
              .where(
                (c) =>
                    c.symbol.toLowerCase().contains(_q) ||
                    c.name.toLowerCase().contains(_q),
              )
              .take(8)
              .toList();
    // One-tap suggestions: your watchlist, then this month's picks.
    final owned = {for (final h in ref.watch(holdingsProvider)) h.symbol};
    final board = ref.watch(picksProvider).value;
    final suggest = <String>[
      ...ref.watch(watchlistProvider).where((s) => !owned.contains(s)),
      ...?board?.current.map((x) => x.symbol).where((s) => !owned.contains(s)),
    ].toSet().take(10).toList();
    final existing = ref
        .watch(holdingsProvider)
        .where((h) => h.symbol == _symbol)
        .firstOrNull;
    Widget chip(String label, bool on, VoidCallback tap) => ChoiceChip(
      label: Text(label),
      selected: on,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => tap(),
    );
    final today = DateTime.now();
    bool sameDay(DateTime a, DateTime b) =>
        a.year == b.year && a.month == b.month && a.day == b.day;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.symbol == null ? 'Add a stock' : 'Add a purchase'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          _Section(
            title: 'Stock',
            children: [
              if (_symbol == null) ...[
                TextField(
                  controller: _search,
                  autofocus: suggest.isEmpty,
                  decoration: const InputDecoration(
                    hintText: 'Search by name or symbol',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
                ),
                for (final c in matches)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text(c.name, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [c.symbol, if (c.sector.isNotEmpty) c.sector].join(' · '),
                    ),
                    trailing: const Icon(Icons.add_circle_outline),
                    onTap: () => _choose(c.symbol),
                  ),
                if (_q.isNotEmpty && matches.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('No match', style: text.bodySmall),
                  ),
                if (_q.isEmpty && suggest.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    'From your watchlist & this month\'s picks',
                    style: text.labelMedium,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final sym in suggest)
                        ActionChip(
                          label: Text(
                            bySym[sym]?.name ?? sym,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onPressed: () => _choose(sym),
                        ),
                    ],
                  ),
                ],
              ] else ...[
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 20,
                        backgroundColor: scheme.primary,
                        child: Text(
                          (chosen?.name ?? _symbol!).substring(0, 1),
                          style: TextStyle(
                            color: scheme.onPrimary,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              chosen?.name ?? _symbol!,
                              style: text.titleSmall,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              [
                                _symbol!,
                                if (chosen?.capLabel != null) chosen!.capLabel!,
                                if ((chosen?.sector ?? '').isNotEmpty)
                                  chosen!.sector,
                              ].join(' · '),
                              style: text.bodySmall,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (widget.symbol == null)
                        TextButton(
                          onPressed: () => setState(() => _symbol = null),
                          child: const Text('Change'),
                        ),
                    ],
                  ),
                ),
                if (m != null) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _Mini('Price', m.price == null ? '—' : rupees(m.price!)),
                      _Mini('Sales 12m', pct(m.revGrowthTtm)),
                      _Mini(
                        'Growth Score',
                        m.growthScore == null
                            ? '—'
                            : '${m.growthScore!.round()}',
                      ),
                      _Mini(
                        'P/E',
                        m.pe == null ? '—' : m.pe!.toStringAsFixed(0),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        m.failedChecks.isEmpty
                            ? Icons.verified_outlined
                            : Icons.info_outline,
                        size: 18,
                        color: m.failedChecks.isEmpty
                            ? const Color(0xFF16A34A)
                            : const Color(0xFFD97706),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          m.failedChecks.isEmpty
                              ? 'Passes every picker check'
                              : 'Misses: ${m.failedChecks.map((c) => pickerChecks[c]?.$2 ?? c).take(2).join('; ')}',
                          style: text.bodySmall,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
          _Section(
            title: 'Purchase',
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('By quantity')),
                  ButtonSegment(value: true, label: Text('By amount ₹')),
                ],
                selected: {_byAmount},
                onSelectionChanged: (v) => setState(() => _byAmount = v.first),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _byAmount ? _amountC : _qtyC,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: InputDecoration(
                        labelText: _byAmount ? 'Amount (₹)' : 'Quantity',
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _priceC,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(labelText: 'Price (₹)'),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              if (m?.price != null) ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    icon: const Icon(Icons.bolt, size: 18),
                    label: Text('Use today\'s price ${rupees(m!.price!)}'),
                    onPressed: () => setState(
                      () => _priceC.text = m.price!.toStringAsFixed(2),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 4),
              Text('Bought on', style: text.labelMedium),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                children: [
                  chip(
                    'Today',
                    sameDay(_date, today),
                    () => setState(() => _date = today),
                  ),
                  chip(
                    'Yesterday',
                    sameDay(_date, today.subtract(const Duration(days: 1))),
                    () => setState(
                      () => _date = today.subtract(const Duration(days: 1)),
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.event_outlined, size: 18),
                    label: Text(
                      sameDay(_date, today) ||
                              sameDay(
                                _date,
                                today.subtract(const Duration(days: 1)),
                              )
                          ? 'Pick a date'
                          : _day(_date),
                    ),
                    onPressed: () async {
                      final d = await _pickDate(context, _date);
                      if (d != null) setState(() => _date = d);
                    },
                  ),
                ],
              ),
            ],
          ),
          if (valid)
            _Section(
              title: 'Summary',
              children: [
                _kv(context, 'Shares', _qty(q)),
                _kv(context, 'Total cost', rupees(q * p)),
                if (m?.price != null)
                  _kv(
                    context,
                    'Worth today',
                    '${rupees(q * m!.price!)} (${pct((m.price! / p - 1) * 100)})',
                  ),
                if (existing != null && existing.quantity > 0) ...[
                  const Divider(height: 20),
                  _kv(
                    context,
                    'You already hold',
                    '${_qty(existing.quantity)} @ ${rupees(existing.avgPrice)}',
                  ),
                  _kv(
                    context,
                    'New average',
                    '${_qty(existing.quantity + q)} @ ${rupees((existing.invested + q * p) / (existing.quantity + q))}',
                  ),
                ],
              ],
            ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            icon: const Icon(Icons.add),
            onPressed: valid
                ? () => Navigator.pop(context, (_symbol!, Lot(q, p, _date)))
                : null,
            label: Text(
              valid
                  ? 'Add ${_qty(q)} shares · ${rupees(q * p)}'
                  : 'Add to portfolio',
            ),
          ),
        ),
      ),
    );
  }
}

Widget _kv(BuildContext context, String k, String v) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 3),
  child: Row(
    children: [
      Expanded(child: Text(k, style: Theme.of(context).textTheme.bodyMedium)),
      Text(v, style: const TextStyle(fontWeight: FontWeight.w700)),
    ],
  ),
);

class _Mini extends StatelessWidget {
  const _Mini(this.label, this.value);
  final String label, value;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: text.labelSmall),
          Text(
            value,
            style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

// ================================================================== Edit

/// Edit a holding: purchases, sales, target and thesis, alerts.
class EditHoldingPage extends ConsumerStatefulWidget {
  const EditHoldingPage(this.holding, {super.key});
  final Holding holding;

  @override
  ConsumerState<EditHoldingPage> createState() => _EditHoldingPageState();
}

class _EditHoldingPageState extends ConsumerState<EditHoldingPage> {
  late List<Lot> _lots = [...widget.holding.lots];
  late List<Lot> _sales = [...widget.holding.sales];
  late final _note = TextEditingController(text: widget.holding.note ?? '');
  late final _target = TextEditingController(
    text: widget.holding.targetPct?.toStringAsFixed(0) ?? '',
  );
  final _sellQty = TextEditingController();
  final _sellPrice = TextEditingController();
  DateTime _sellDate = DateTime.now();
  String? _sellError;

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

  @override
  void dispose() {
    _note.dispose();
    _target.dispose();
    _sellQty.dispose();
    _sellPrice.dispose();
    for (final c in _val.values) {
      c.dispose();
    }
    super.dispose();
  }

  double get _held =>
      _lots.fold<double>(0, (a, l) => a + l.quantity) -
      _sales.fold<double>(0, (a, l) => a + l.quantity);

  void _addSale() {
    final q = double.tryParse(_sellQty.text.trim());
    final p = double.tryParse(_sellPrice.text.trim());
    setState(() {
      if (q == null || q <= 0 || p == null || p <= 0) {
        _sellError = 'Enter the quantity and price sold';
      } else if (q > _held + 1e-9) {
        _sellError = 'You hold only ${_qty(_held)} shares';
      } else {
        _sales = [..._sales, Lot(q, p, _sellDate)];
        _sellQty.clear();
        _sellPrice.clear();
        _sellError = null;
      }
    });
  }

  Future<void> _save() async {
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
                    double.tryParse(_val[k]!.text.trim()) ?? _defaults[k]!,
                  ),
            ],
          ),
        );
    if (mounted) Navigator.pop(context);
  }

  Future<void> _remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove ${widget.holding.symbol}?'),
        content: const Text(
          'Its purchases and sales are deleted from this phone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(holdingsProvider.notifier).remove(widget.holding.symbol);
    if (mounted) Navigator.pop(context);
  }

  Widget _lotRow(
    Lot l, {
    required bool sale,
    VoidCallback? onRemove,
    VoidCallback? onDate,
  }) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Icon(
            sale ? Icons.north_east : Icons.south_west,
            size: 18,
            color: sale ? const Color(0xFFDC2626) : const Color(0xFF16A34A),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${sale ? 'Sold' : 'Bought'} ${_qty(l.quantity)} @ ${rupees(l.price)}',
                  style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                Text(
                  l.date == null ? 'No date' : _day(l.date!),
                  style: text.bodySmall,
                ),
              ],
            ),
          ),
          if (!sale && onDate != null)
            IconButton(
              tooltip: l.date == null ? 'Add buy date' : 'Change date',
              icon: Icon(
                l.date == null
                    ? Icons.event_busy
                    : Icons.edit_calendar_outlined,
                size: 20,
                color: l.date == null ? const Color(0xFFD97706) : null,
              ),
              onPressed: onDate,
            ),
          Text(rupees(l.quantity * l.price), style: text.bodyMedium),
          IconButton(
            tooltip: sale ? 'Remove this sale' : 'Remove this purchase',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: onRemove,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final h = widget.holding;
    final name = ref
        .watch(companiesProvider)
        .value
        ?.where((c) => c.symbol == h.symbol)
        .firstOrNull
        ?.name;
    final cur = h.copyWith(lots: _lots, sales: _sales);
    return Scaffold(
      appBar: AppBar(
        title: Text(name ?? h.symbol, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: 'Remove holding',
            icon: const Icon(Icons.delete_outline),
            onPressed: _remove,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
            child: Text(
              '${_qty(cur.quantity)} shares · average ${rupees(cur.avgPrice)} · '
              'invested ${rupees(cur.invested)}',
              style: text.bodyMedium,
            ),
          ),
          _Section(
            title: 'Purchases',
            children: [
              for (final (i, l) in _lots.indexed)
                _lotRow(
                  l,
                  sale: false,
                  onDate: () async {
                    final d = await _pickDate(
                      context,
                      l.date ?? DateTime.now(),
                    );
                    if (d != null) {
                      setState(() {
                        _lots = [..._lots]..[i] = Lot(l.quantity, l.price, d);
                      });
                    }
                  },
                  onRemove: _lots.length > 1
                      ? () => setState(() => _lots = [..._lots]..removeAt(i))
                      : null,
                ),
              const SizedBox(height: 4),
              TextButton.icon(
                icon: const Icon(Icons.add),
                label: const Text('Add a purchase'),
                onPressed: () async {
                  final r = await Navigator.push<(String, Lot)?>(
                    context,
                    MaterialPageRoute(
                      fullscreenDialog: true,
                      builder: (_) => AddPurchasePage(symbol: h.symbol),
                    ),
                  );
                  if (r != null) setState(() => _lots = [..._lots, r.$2]);
                },
              ),
            ],
          ),
          _Section(
            title: 'Sales',
            sub: 'Matched to your oldest shares first, as tax rules count it.',
            children: [
              for (final (i, l) in _sales.indexed)
                _lotRow(
                  l,
                  sale: true,
                  onRemove: () =>
                      setState(() => _sales = [..._sales]..removeAt(i)),
                ),
              if (_sales.isNotEmpty) const Divider(height: 24),
              _LotFields(
                qty: _sellQty,
                price: _sellPrice,
                date: _sellDate,
                priceLabel: 'Sale price (₹)',
                onDate: (d) => setState(() => _sellDate = d),
                onChanged: () => setState(() => _sellError = null),
              ),
              if (_sellError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _sellError!,
                    style: text.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton(
                  onPressed: _addSale,
                  child: const Text('Record sale'),
                ),
              ),
            ],
          ),
          _Section(
            title: 'Target & thesis',
            children: [
              TextField(
                controller: _target,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Target % of portfolio (optional)',
                  helperText: 'Used to suggest trimming or topping up',
                  suffixText: '%',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _note,
                maxLines: 3,
                minLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Why you bought it (optional)',
                ),
              ),
            ],
          ),
          _Section(
            title: 'Alert me if this stops being true',
            sub: 'The holding turns to "Review" when a condition breaks.',
            children: [
              for (final k in _defaults.keys)
                Row(
                  children: [
                    Expanded(
                      child: SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: Text(ThesisRule.labels[k]!),
                        value: _on[k] ?? false,
                        onChanged: (v) => setState(() => _on[k] = v),
                      ),
                    ),
                    if (k != 'margin' && k != 'flags') ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 76,
                        child: TextField(
                          controller: _val[k],
                          enabled: _on[k],
                          textAlign: TextAlign.center,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            isDense: true,
                            suffixText: k == 'gs' ? null : '%',
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            onPressed: _save,
            child: const Text('Save'),
          ),
        ),
      ),
    );
  }
}

// ============================================================= Buy dates

/// Purchases with no buy date (often from broker imports), each with a
/// suggested date: the most recent week the price matched what you paid.
/// Dates are needed for returns (XIRR), the performance chart and tax.
class BuyDatesPage extends ConsumerWidget {
  const BuyDatesPage({super.key});

  Future<void> _set(WidgetRef ref, String sym, int i, DateTime d) async {
    final h = ref.read(holdingsProvider).firstWhere((x) => x.symbol == sym);
    final lots = [...h.lots];
    lots[i] = Lot(lots[i].quantity, lots[i].price, d);
    await ref.read(holdingsProvider.notifier).upsert(h.copyWith(lots: lots));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final holdings = ref.watch(holdingsProvider);
    final missing = undatedLots(holdings);
    final key = ([for (final h in holdings) h.symbol]..sort()).join(',');
    final px = ref.watch(priceHistoryProvider(key)).value;
    final names = {
      for (final c
          in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c.name,
    };
    final sugg = {
      for (final (s, i, l) in missing)
        '$s/$i': px == null ? null : suggestBuyDate(l.price, px, s),
    };
    final withSugg = [
      for (final (s, i, _) in missing)
        if (sugg['$s/$i'] != null) (s, i, sugg['$s/$i']!.$1),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Buy dates')),
      body: missing.isEmpty
          ? ListView(
              children: const [
                SizedBox(height: 80),
                Icon(Icons.event_available, size: 56, color: Color(0xFF16A34A)),
                SizedBox(height: 12),
                Center(child: Text('Every purchase has a date.')),
              ],
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Text(
                    '${missing.length} purchase${missing.length == 1 ? '' : 's'} '
                    'without a date. Dates are needed for your yearly return, '
                    'the performance chart and tax (short- or long-term). '
                    'Suggested = the most recent week the price was close to '
                    'what you paid; check it against your broker\'s contract note.',
                    style: text.bodySmall,
                  ),
                ),
                if (withSugg.length > 1)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.auto_fix_high),
                      label: Text('Use all ${withSugg.length} suggestions'),
                      onPressed: () async {
                        for (final (s, i, d) in withSugg) {
                          await _set(ref, s, i, d);
                        }
                      },
                    ),
                  ),
                for (final (s, i, l) in missing)
                  Card(
                    margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(names[s] ?? s, style: text.titleSmall),
                          Text(
                            '${_qty(l.quantity)} shares @ ${rupees(l.price)} · ${rupees(l.quantity * l.price)}',
                            style: text.bodySmall,
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  px == null
                                      ? 'Looking up price history…'
                                      : sugg['$s/$i'] == null
                                      ? 'No week in the last 3 years matched this price'
                                      : 'Suggested ${_day(sugg['$s/$i']!.$1)} (price ${rupees(sugg['$s/$i']!.$2)})',
                                  style: text.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (sugg['$s/$i'] != null)
                                TextButton(
                                  onPressed: () =>
                                      _set(ref, s, i, sugg['$s/$i']!.$1),
                                  child: const Text('Use'),
                                ),
                              OutlinedButton.icon(
                                icon: const Icon(
                                  Icons.event_outlined,
                                  size: 18,
                                ),
                                label: const Text('Pick'),
                                onPressed: () async {
                                  final d = await _pickDate(
                                    context,
                                    sugg['$s/$i']?.$1 ?? DateTime.now(),
                                  );
                                  if (d != null) await _set(ref, s, i, d);
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Holdings tab banner: purchases missing a buy date.
class MissingDatesBanner extends ConsumerWidget {
  const MissingDatesBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = undatedLots(ref.watch(holdingsProvider)).length;
    if (n == 0) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: ListTile(
        leading: const Icon(Icons.event_busy, color: Color(0xFFD97706)),
        title: Text('$n purchase${n == 1 ? '' : 's'} without a buy date'),
        subtitle: const Text('Needed for returns, the chart and tax'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(
          context,
          rootNavigator: true,
        ).push(MaterialPageRoute(builder: (_) => const BuyDatesPage())),
      ),
    );
  }
}
