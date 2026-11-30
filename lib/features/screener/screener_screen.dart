import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

typedef Range = (double?, double?);

/// One-tap screens. Each sets a group of min/max filters.
class _Preset {
  const _Preset(this.label, this.icon, this.filters, {this.sort = 'mc'});
  final String label;
  final IconData icon;
  final Map<String, Range> filters;
  final String sort;
}

const _presets = [
  _Preset('High quality', Icons.workspace_premium, {
    'roe': (20, null),
    'roce': (20, null),
    'de': (null, 0.5),
  }, sort: 'roe'),
  _Preset('Value', Icons.sell_outlined, {
    'pe': (0, 15),
    'roe': (12, null),
  }, sort: 'pe'),
  _Preset('Strong growth signals', Icons.auto_graph, {
    'gs': (75, null),
  }, sort: 'gs'),
  _Preset('Small caps, strong signals', Icons.rocket_launch, {
    'gs': (60, null),
    'mc': (null, 2000),
  }, sort: 'gs'),
  _Preset('Strong growth near 52W high', Icons.north_east, {
    'gs': (65, null),
    'hi52': (-10, null),
  }, sort: 'gs'),
  _Preset('Big order book', Icons.inventory_2_outlined, {
    'ob': (2, null),
  }, sort: 'ob'),
  _Preset('Growth at fair price', Icons.balance, {
    'gs': (65, null),
    'peg': (0, 1.5),
  }, sort: 'gs'),
  _Preset('Consistent compounders', Icons.stairs_outlined, {
    'r3': (15, null),
    'p3': (18, null),
    'cs': (75, null),
  }, sort: 'p3'),
  _Preset('Fast growth', Icons.trending_up, {
    'rg': (20, null),
    'pg': (20, null),
  }, sort: 'pg'),
  _Preset('PEG under 1', Icons.speed, {'peg': (0, 1)}, sort: 'peg'),
  _Preset('Debt-free', Icons.shield_outlined, {'de': (null, 0.05)}),
  _Preset('Large caps', Icons.account_balance, {'mc': (50000, null)}),
  _Preset('Profit jump', Icons.rocket_launch_outlined, {
    'pg': (50, null),
  }, sort: 'pg'),
  _Preset('High margins', Icons.percent, {'npm': (20, null)}, sort: 'npm'),
  _Preset('Guidance raised', Icons.north_east, {'gd': (1, null)}, sort: 'gr'),
  _Preset('Guides 20%+ growth', Icons.flag_outlined, {
    'gr': (20, null),
  }, sort: 'gr'),
  _Preset('Positive concall', Icons.sentiment_satisfied_alt, {
    'tn': (1, null),
    'lc': (null, 120),
  }, sort: 'lc'),
  _Preset('Delivers on guidance', Icons.verified_outlined, {
    'cr': (75, null),
  }, sort: 'cr'),
  _Preset('Guidance cut', Icons.south_east, {'gd': (null, -1)}, sort: 'lc'),
];

/// Metrics offered as filters in the sheet.
const _filterKeys = [
  'mc',
  'pe',
  'peg',
  'pb',
  'ev',
  'roe',
  'roce',
  'de',
  'rg',
  'pg',
  'rq',
  'pq',
  'qem',
  'qnm',
  'qr',
  'qp',
  'rgt',
  'ebm',
  'npm',
  'dy',
];

/// Growth-signal filters (min/max boxes), Growth Score first.
const _growthKeys = [
  'gs',
  'ml',
  'm6',
  'm12',
  'rs12',
  'hi52',
  'liq',
  'ob',
  'ce',
  'tg',
  'r3',
  'p3',
  'cs',
  'ac',
  'mt',
  'ol',
  'ag',
  'fpeg',
  'sg',
  'ph',
  'ih',
  'pl',
];

/// Concall & management-guidance filters (min/max boxes).
const _guidanceKeys = ['gr', 'gp', 'gm', 'cr', 'lc'];

/// Choice filters for guidance change and concall tone.
const _choiceFilters = {
  'gd': [
    ('Raised', (1.0, null)),
    ('Maintained', (0.0, 0.0)),
    ('Raised or maintained', (0.0, null)),
    ('Cut', (null, -1.0)),
  ],
  'tn': [
    ('Positive', (1.0, null)),
    ('Neutral', (0.0, 0.0)),
    ('Not cautious', (0.0, null)),
    ('Cautious', (null, -1.0)),
  ],
};

/// Metrics shown as pills on each row (plus the sort metric).
const _rowKeys = ['mc', 'pe', 'roe', 'rg'];

class ScreenerScreen extends ConsumerStatefulWidget {
  const ScreenerScreen({super.key});

  @override
  ConsumerState<ScreenerScreen> createState() => _ScreenerScreenState();
}

class _ScreenerScreenState extends ConsumerState<ScreenerScreen> {
  String _q = '';
  String? _sector;
  bool _n500 = false;
  final Set<String> _caps = {};
  Map<String, Range> _filters = {};
  String? _preset;
  String _sort = 'mc';
  bool _desc = true;

  /// Quarter the quarterly filters refer to; null = each stock's latest.
  String? _quarter;
  final Set<String> _picked = {};

  bool _pass(StockMetrics m, CompanyLite? c) {
    if (_n500 && !(c?.nifty500 ?? false)) return false;
    if (_caps.isNotEmpty && !_caps.contains(c?.cap)) return false;
    if (_sector != null && c?.sector != _sector) return false;
    if (_q.isNotEmpty) {
      final q = _q.toLowerCase();
      if (!m.symbol.toLowerCase().contains(q) &&
          !(c?.name.toLowerCase().contains(q) ?? false)) {
        return false;
      }
    }
    for (final f in _filters.entries) {
      final v = metricDef(f.key).get(m);
      if (v == null) return false;
      final (lo, hi) = f.value;
      if (lo != null && v < lo) return false;
      if (hi != null && v > hi) return false;
    }
    return true;
  }

  void _applyPreset(_Preset p) => setState(() {
    if (_preset == p.label) {
      _preset = null;
      _filters = {};
      _sort = 'mc';
      _desc = true;
    } else {
      _preset = p.label;
      _filters = Map.of(p.filters);
      _sort = p.sort;
      _desc = !['pe', 'peg', 'pb', 'ev', 'de', 'lc'].contains(p.sort);
    }
  });

  @override
  Widget build(BuildContext context) {
    final screener = ref.watch(screenerProvider);
    final companies = ref.watch(companiesProvider).value ?? const [];
    final bySym = {for (final c in companies) c.symbol: c};
    final sortDef = metricDef(_sort);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Screener'),
        actions: [
          IconButton(
            tooltip: 'Multibagger Picks',
            icon: const Icon(Icons.auto_awesome),
            onPressed: () => context.push('/picks'),
          ),
          IconButton(
            tooltip: 'Save this screen & get alerts',
            icon: const Icon(Icons.bookmark_add_outlined),
            onPressed: _saveScreen,
          ),
          PopupMenuButton<String>(
            tooltip: 'Sort by',
            icon: const Icon(Icons.sort),
            onSelected: (k) => setState(() {
              if (k == _sort) {
                _desc = !_desc;
              } else {
                _sort = k;
                _desc = metricDef(k).higherIsBetter;
              }
            }),
            itemBuilder: (_) => [
              for (final d in metricDefs)
                CheckedPopupMenuItem(
                  value: d.key,
                  checked: d.key == _sort,
                  child: Text(d.label),
                ),
            ],
          ),
          IconButton(
            tooltip: 'Filters',
            icon: Badge(
              isLabelVisible: _filters.isNotEmpty || _sector != null || _n500,
              child: const Icon(Icons.tune),
            ),
            onPressed: () => _openFilters(companies),
          ),
        ],
      ),
      floatingActionButton: _picked.length >= 2
          ? FloatingActionButton.extended(
              onPressed: () => context.push(
                '/compare?s=${_picked.map(Uri.encodeComponent).join(',')}',
              ),
              icon: const Icon(Icons.compare_arrows),
              label: Text('Compare ${_picked.length}'),
            )
          : null,
      body: Column(
        children: [
          const SampleDataBanner(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: SearchBar(
              hintText: 'Filter by name or symbol',
              leading: const Icon(Icons.search),
              elevation: const WidgetStatePropertyAll(0),
              onChanged: (v) => setState(() => _q = v.trim()),
            ),
          ),
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                for (final p in _presets)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      avatar: Icon(p.icon, size: 16),
                      label: Text(p.label),
                      selected: _preset == p.label,
                      onSelected: (_) => _applyPreset(p),
                    ),
                  ),
              ],
            ),
          ),
          if (ref.watch(savedScreensProvider).isNotEmpty)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 4,
                ),
                children: [
                  for (final sc in ref.watch(savedScreensProvider))
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: GestureDetector(
                        onLongPress: () => _deleteScreen(sc),
                        child: ActionChip(
                          avatar: const Icon(Icons.bookmark, size: 16),
                          label: Text(sc.name),
                          onPressed: () => setState(() {
                            _filters = {
                              for (final e in sc.filters.entries)
                                e.key: (e.value[0], e.value[1]),
                            };
                            _sector = sc.sector;
                            _n500 = sc.n500;
                            _caps
                              ..clear()
                              ..addAll(sc.caps);
                            _preset = null;
                          }),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          _QuarterChips(
            periods: _recentPeriods(screener.value ?? const []),
            selected: _quarter,
            onSelected: (p) => setState(() => _quarter = p),
          ),
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              children: [
                for (final e in capLabels.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      label: Text(e.value),
                      selected: _caps.contains(e.key),
                      onSelected: (v) => setState(
                        () => v ? _caps.add(e.key) : _caps.remove(e.key),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_filters.isNotEmpty || _sector != null || _n500)
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  if (_n500)
                    _ActiveChip(
                      'Nifty 500',
                      () => setState(() => _n500 = false),
                    ),
                  if (_sector != null)
                    _ActiveChip(_sector!, () => setState(() => _sector = null)),
                  for (final f in _filters.entries)
                    _ActiveChip(
                      _rangeLabel(metricDef(f.key), f.value),
                      () => setState(() {
                        _filters = Map.of(_filters)..remove(f.key);
                        _preset = null;
                      }),
                    ),
                ],
              ),
            ),
          Expanded(
            child: screener.when(
              loading: () => loading,
              error: asyncError,
              data: (all) {
                final rows = [
                  for (final m in all)
                    if ((_quarter == null ? m : m.atQuarter(_quarter!))
                        case final mq?)
                      if (_pass(mq, bySym[m.symbol])) mq,
                ];
                rows.sort((a, b) {
                  final va = sortDef.get(a), vb = sortDef.get(b);
                  if (va == null && vb == null) return 0;
                  if (va == null) return 1; // missing values last
                  if (vb == null) return -1;
                  return _desc ? vb.compareTo(va) : va.compareTo(vb);
                });
                if (all.isEmpty) {
                  return const EmptyState(
                    icon: Icons.hourglass_top,
                    message:
                        'Ratios are being calculated. They appear after the '
                        'next pipeline run.',
                  );
                }
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${rows.length} stocks'
                              '${_quarter != null ? ' · ${periodLabel(_quarter!)} results' : ''}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Sorted by ${sortDef.short} ${_desc ? '↓' : '↑'}',
                              style: Theme.of(context).textTheme.bodySmall,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_picked.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          'Tick 2–4 stocks to compare (${_picked.length} picked)',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    Expanded(
                      child: rows.isEmpty
                          ? EmptyState(
                              icon: Icons.filter_alt_off,
                              message: 'No stocks match these filters.',
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.only(bottom: 88),
                              itemCount: rows.length.clamp(0, 300),
                              itemBuilder: (_, i) => _Row(
                                m: rows[i],
                                c: bySym[rows[i].symbol],
                                sortKey: _sort,
                                picked: _picked.contains(rows[i].symbol),
                                onPick: (v) => setState(() {
                                  if (v && _picked.length < 4) {
                                    _picked.add(rows[i].symbol);
                                  } else {
                                    _picked.remove(rows[i].symbol);
                                  }
                                }),
                              ),
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Quarters with results from a meaningful number of companies, newest
  /// first. Built from the data, so a new quarter shows up by itself as
  /// soon as companies start reporting it.
  static List<String> _recentPeriods(List<StockMetrics> all) {
    final count = <String, int>{};
    for (final m in all) {
      for (final q in m.quarters) {
        count[q.period] = (count[q.period] ?? 0) + 1;
      }
    }
    final min = all.length < 100 ? 1 : 10;
    final list =
        count.entries.where((e) => e.value >= min).map((e) => e.key).toList()
          ..sort((a, b) => periodOrder(b).compareTo(periodOrder(a)));
    final years = <String, int>{};
    for (final m in all) {
      for (final y in m.years) {
        years[y.period] = (years[y.period] ?? 0) + 1;
      }
    }
    final fy =
        years.entries.where((e) => e.value >= min).map((e) => e.key).toList()
          ..sort((a, b) => b.compareTo(a));
    return [...list.take(4), ...fy.take(3)];
  }

  Future<void> _saveScreen() async {
    if (_filters.isEmpty && _sector == null && !_n500 && _caps.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Pick a quick screen or set filters first.'),
        ),
      );
      return;
    }
    final name = await promptText(
      context,
      'Save screen',
      'e.g. Cheap quality midcaps',
      initial: _preset ?? '',
    );
    if (name == null || name.trim().isEmpty) return;
    await ref
        .read(savedScreensProvider.notifier)
        .save(
          name.trim(),
          {
            for (final e in _filters.entries) e.key: [e.value.$1, e.value.$2],
          },
          sector: _sector,
          n500: _n500,
          caps: _caps.toList(),
        );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Saved "${name.trim()}". You\'ll get an alert when a new stock qualifies.',
        ),
      ),
    );
  }

  Future<void> _deleteScreen(SavedScreen sc) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete "${sc.name}"?'),
        content: const Text('You will stop getting alerts for this screen.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await ref.read(savedScreensProvider.notifier).delete(sc.id);
  }

  static String _rangeLabel(MetricDef d, Range r) {
    final (lo, hi) = r;
    final choice = _choiceFilters[d.key]?.where((c) => c.$2 == r).firstOrNull;
    if (choice != null) return '${d.short}: ${choice.$1}';
    String f(double v) =>
        d.unit == 'days' ? '${v.round()} days' : metricValue(v, d.unit);
    if (lo != null && hi != null) return '${d.short} ${f(lo)}–${f(hi)}';
    if (lo != null) return '${d.short} ≥ ${f(lo)}';
    return '${d.short} ≤ ${f(hi!)}';
  }

  Future<void> _openFilters(List<CompanyLite> companies) async {
    final sectors =
        companies
            .map((c) => c.sector)
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final result = await showModalBottomSheet<_FilterResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _FilterSheet(
        sectors: sectors,
        sector: _sector,
        n500: _n500,
        filters: _filters,
      ),
    );
    if (result != null) {
      setState(() {
        _sector = result.sector;
        _n500 = result.n500;
        _filters = result.filters;
        _preset = null;
      });
    }
  }
}

class _QuarterChips extends StatelessWidget {
  const _QuarterChips({
    required this.periods,
    required this.selected,
    required this.onSelected,
  });
  final List<String> periods;
  final String? selected;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    if (periods.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              avatar: const Icon(Icons.event_note_outlined, size: 16),
              label: const Text('Latest quarter'),
              selected: selected == null,
              onSelected: (_) => onSelected(null),
            ),
          ),
          for (final p in periods)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(periodLabel(p)),
                selected: selected == p,
                onSelected: (_) => onSelected(selected == p ? null : p),
              ),
            ),
        ],
      ),
    );
  }
}

class _ActiveChip extends StatelessWidget {
  const _ActiveChip(this.label, this.onRemove);
  final String label;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 6),
    child: InputChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      onDeleted: onRemove,
      visualDensity: VisualDensity.compact,
    ),
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.m,
    required this.c,
    required this.sortKey,
    required this.picked,
    required this.onPick,
  });
  final StockMetrics m;
  final CompanyLite? c;
  final String sortKey;
  final bool picked;
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) {
    final keys = [..._rowKeys];
    if (!keys.contains(sortKey)) keys[keys.length - 1] = sortKey;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => context.push('/company/${Uri.encodeComponent(m.symbol)}'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(value: picked, onChanged: (v) => onPick(v ?? false)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            c?.name ?? m.symbol,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Text(
                          metricValue(m.price, '₹'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    Text(
                      [
                        m.symbol,
                        if (c?.capLabel != null) c!.capLabel!,
                        if ((c?.sector ?? '').isNotEmpty) c!.sector,
                      ].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final k in keys)
                          _Pill(
                            metricDef(k),
                            m,
                            highlight: k == sortKey,
                            scheme: scheme,
                          ),
                      ],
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

class _Pill extends StatelessWidget {
  const _Pill(this.d, this.m, {required this.highlight, required this.scheme});
  final MetricDef d;
  final StockMetrics m;
  final bool highlight;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    final v = d.get(m);
    final isGrowth =
        d.unit == '%' &&
        const {
          'rg',
          'pg',
          'rgt',
          'pgt',
          'rq',
          'pq',
          'r3',
          'p3',
          'sg',
        }.contains(d.key);
    final signed =
        isGrowth || d.unit == 'dir' || d.unit == 'tone' || d.unit == 'pp';
    final color = signed && v != null && (v != 0 || isGrowth)
        ? (v >= 0 ? gainColor : lossColor)
        : (highlight ? scheme.onPrimaryContainer : scheme.onSurface);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: highlight
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '${d.short} ',
              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
            ),
            TextSpan(
              text: isGrowth ? pct(v) : metricValue(v, d.unit),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// -------------------------------------------------------------- filter sheet

class _FilterResult {
  const _FilterResult(this.sector, this.n500, this.filters);
  final String? sector;
  final bool n500;
  final Map<String, Range> filters;
}

class _FilterSheet extends StatefulWidget {
  const _FilterSheet({
    required this.sectors,
    required this.sector,
    required this.n500,
    required this.filters,
  });
  final List<String> sectors;
  final String? sector;
  final bool n500;
  final Map<String, Range> filters;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late String? _sector = widget.sector;
  late bool _n500 = widget.n500;
  late final Map<String, Range?> _choice = {
    for (final k in _choiceFilters.keys) k: widget.filters[k],
  };
  late final Map<String, (TextEditingController, TextEditingController)> _c = {
    for (final k in [..._growthKeys, ..._filterKeys, ..._guidanceKeys])
      k: (
        TextEditingController(text: _fmt(widget.filters[k]?.$1)),
        TextEditingController(text: _fmt(widget.filters[k]?.$2)),
      ),
  };

  static String _fmt(double? v) =>
      v == null ? '' : (v == v.roundToDouble() ? v.toInt().toString() : '$v');

  @override
  void dispose() {
    for (final (a, b) in _c.values) {
      a.dispose();
      b.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (context, scroll) => Column(
          children: [
            Expanded(
              child: ListView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                children: [
                  Text(
                    'Filters',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  DropdownMenu<String?>(
                    initialSelection: _sector,
                    expandedInsets: EdgeInsets.zero,
                    label: Text('Sector'),
                    enableFilter: true,
                    requestFocusOnTap: true,
                    dropdownMenuEntries: [
                      DropdownMenuEntry(value: null, label: 'All sectors'),
                      for (final s in widget.sectors)
                        DropdownMenuEntry(value: s, label: s),
                    ],
                    onSelected: (v) => setState(() => _sector = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Nifty 500 only'),
                    value: _n500,
                    onChanged: (v) => setState(() => _n500 = v),
                  ),
                  const Divider(),
                  Text(
                    'Growth signals',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Shortlist by Growth Score (0-100) or the signals behind '
                    'it. Information only, not investment advice.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final min in const [60, 70, 80])
                        ChoiceChip(
                          label: Text('Score $min+'),
                          selected:
                              _c['gs']!.$1.text == '$min' &&
                              _c['gs']!.$2.text.isEmpty,
                          onSelected: (on) => setState(() {
                            _c['gs']!.$1.text = on ? '$min' : '';
                            _c['gs']!.$2.text = '';
                          }),
                        ),
                    ],
                  ),
                  for (final k in _growthKeys) _rangeRow(metricDef(k)),
                  const Divider(height: 28),
                  for (final k in _filterKeys) _rangeRow(metricDef(k)),
                  const Divider(height: 28),
                  Text(
                    'Concall & management guidance',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'From the latest earnings / analyst call. Only companies '
                    'whose call has been summarised are included.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  for (final e in _choiceFilters.entries) ...[
                    const SizedBox(height: 12),
                    Text(
                      metricDef(e.key).label,
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        ChoiceChip(
                          label: const Text('Any'),
                          selected: _choice[e.key] == null,
                          onSelected: (_) =>
                              setState(() => _choice[e.key] = null),
                        ),
                        for (final (label, range) in e.value)
                          ChoiceChip(
                            label: Text(label),
                            selected: _choice[e.key] == range,
                            onSelected: (_) =>
                                setState(() => _choice[e.key] = range),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  for (final k in _guidanceKeys) _rangeRow(metricDef(k)),
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(
                        context,
                        const _FilterResult(null, false, {}),
                      ),
                      child: Text('Reset all'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () {
                        final f = <String, Range>{};
                        for (final e in _c.entries) {
                          final lo = double.tryParse(e.value.$1.text.trim());
                          final hi = double.tryParse(e.value.$2.text.trim());
                          if (lo != null || hi != null) f[e.key] = (lo, hi);
                        }
                        for (final e in _choice.entries) {
                          if (e.value != null) f[e.key] = e.value!;
                        }
                        Navigator.pop(
                          context,
                          _FilterResult(_sector, _n500, f),
                        );
                      },
                      child: Text('Show results'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rangeRow(MetricDef d) {
    final (lo, hi) = _c[d.key]!;
    final unit = switch (d.unit) {
      'Cr' => '₹ Cr',
      '%' => '%',
      'x' => '×',
      'days' => 'days',
      'score' => '/100',
      'pp' => 'pts',
      _ => d.unit,
    };
    InputDecoration dec(String hint) => InputDecoration(
      hintText: hint,
      isDense: true,
      border: const OutlineInputBorder(),
      suffixText: unit,
    );
    const kb = TextInputType.numberWithOptions(decimal: true, signed: true);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: Tooltip(
              message: d.help,
              child: Text(d.label, style: const TextStyle(fontSize: 13)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: TextField(
              controller: lo,
              keyboardType: kb,
              decoration: dec('Min'),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 4,
            child: TextField(
              controller: hi,
              keyboardType: kb,
              decoration: dec('Max'),
            ),
          ),
        ],
      ),
    );
  }
}
