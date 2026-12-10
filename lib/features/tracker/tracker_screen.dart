import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// Sector Tracker: follow sectors the way a growth investor does each
/// quarter: a few peers, the numbers that drive the sector, guidance vs
/// delivery, and who won the quarter.
class TrackerScreen extends ConsumerWidget {
  const TrackerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(trackerProvider);
    final mine = ref.watch(myTrackersProvider);
    final text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Sector Tracker')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _newTracker(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('My tracker'),
      ),
      body: board.when(
        loading: () => loading,
        error: asyncError,
        data: (b) => ListView(
          padding: const EdgeInsets.only(bottom: 96),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Your sectors, tracked every quarter from concalls and results.',
                style: text.bodySmall?.copyWith(fontSize: 13),
              ),
            ),
            MoreDetails(
              title: 'How it works',
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    'The numbers that drive each sector (stores, beds, AUM, '
                    'order book...), sales growth and margin guidance, whether '
                    'it was delivered, remarks, and who won the quarter. '
                    'Nothing is buy & hold: a winner this quarter can drop out '
                    'next quarter. Sales growth can\'t stay at 30-50% forever; '
                    'when it slows, growth investors move on.',
                    style: text.bodySmall,
                  ),
                ),
                if (b.model != null) _ModelCard(b.model!),
              ],
            ),
            if (mine.isNotEmpty) ...[
              const SectionHeader('My trackers'),
              for (final t in mine)
                _ThemeTile(
                  theme: _myTheme(t, b, ref),
                  onTap: () => context.push('/tracker/${t.id}'),
                ),
            ],
            const SectionHeader('My sectors'),
            if (b.themes.isEmpty)
              const EmptyState(
                icon: Icons.hourglass_top,
                message:
                    'The sector tables fill in after the next daily update.',
              ),
            for (final t in b.themes.where((t) => t.mine))
              _ThemeTile(
                theme: t,
                onTap: () => context.push('/tracker/${t.id}'),
              ),
            if (b.themes.any((t) => !t.mine))
              Card(
                margin: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: ListTile(
                  leading: const Icon(Icons.auto_awesome_outlined),
                  title: const Text('More sectors (automatic)'),
                  subtitle: const Text(
                    'Sectors not in your list, with peers picked by the app',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/tracker-auto'),
                ),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(disclaimerText, style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Automatic sectors (not in your list): a separate screen.
class AutoSectorsScreen extends ConsumerWidget {
  const AutoSectorsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(trackerProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('More sectors (automatic)')),
      body: board.when(
        loading: () => loading,
        error: asyncError,
        data: (b) => ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                'Sectors outside your list. The app picks the leaders and the '
                'fastest growers with a recent concall, and its own winner.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            for (final t in b.themes.where((t) => !t.mine))
              _ThemeTile(
                theme: t,
                onTap: () => context.push('/tracker/${t.id}'),
              ),
          ],
        ),
      ),
    );
  }
}

/// Your tracker as a table: each stock's tracked row if it's in a sector,
/// else its latest numbers from the screener.
TrackerTheme _myTheme(MyTracker t, TrackerBoard b, WidgetRef ref) {
  final metrics = {
    for (final m in ref.watch(screenerProvider).value ?? const <StockMetrics>[])
      m.symbol: m,
  };
  final names = {
    for (final c in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
      c.symbol: c.name,
  };
  TrackerRow fallback(String s) {
    final m = metrics[s];
    return TrackerRow(
      symbol: s,
      name: names[s] ?? s,
      marketCap: m?.marketCap,
      salesGrowth: m?.revGrowth ?? m?.revGrowthTtm,
      ebitdaMargin: m?.ebitdaMargin,
      netMargin: m?.netMargin,
      guidedGrowth: m?.guidedRevGrowth,
      guidedMargin: m?.guidedMargin,
      credibility: m?.credibility,
      delivered: deliveredFromNumbers(
        m?.revGrowth ?? m?.revGrowthTtm,
        m?.guidedRevGrowth,
        m?.ebitdaMargin,
        m?.guidedMargin,
      ),
      calculated: true,
    );
  }

  return TrackerTheme(
    id: t.id,
    name: t.name,
    custom: true,
    rows: [for (final s in t.symbols) b.rowFor(s) ?? fallback(s)],
  );
}

Future<void> _newTracker(BuildContext context, WidgetRef ref) async {
  final name = await _askText(
    context,
    'New tracker',
    'Name (e.g. "Defence", "My smallcaps")',
  );
  if (name == null || name.isEmpty || !context.mounted) return;
  final id = await ref.read(myTrackersProvider.notifier).create(name, []);
  if (context.mounted) context.push('/tracker/$id');
}

Future<String?> _askText(
  BuildContext context,
  String title,
  String hint, {
  String initial = '',
}) {
  final c = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLines: null,
        decoration: InputDecoration(hintText: hint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, c.text.trim()),
          child: const Text('Save'),
        ),
      ],
    ),
  );
}

Color tagColor(String tag) {
  final t = tag.toLowerCase();
  if (t.contains('tailwind')) return gainColor;
  if (t.contains('headwind') ||
      t.contains('risk') ||
      t.contains('competitor')) {
    return lossColor;
  }
  return const Color(0xFFD97706); // cyclical: amber
}

class _TagChip extends StatelessWidget {
  const _TagChip(this.tag);
  final String tag;

  @override
  Widget build(BuildContext context) {
    final c = tagColor(tag);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        tag,
        style: TextStyle(color: c, fontSize: 11.5, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _ThemeTile extends StatelessWidget {
  const _ThemeTile({required this.theme, required this.onTap});
  final TrackerTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final q = theme.mine ? theme.yourQuarterLabel : theme.quarter;
    final win = theme.mine ? theme.yourWinnerNames : theme.winnerNames;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(theme.name, style: text.titleSmall),
                        if (theme.tag != null) _TagChip(theme.tag!),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      theme.custom
                          ? '${theme.rows.length} stocks'
                          : '${theme.rows.length + theme.others.length} '
                                'companies · '
                                '${theme.kpis.map((k) => k.label).join(' · ')}',
                      style: text.bodySmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (win.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          const Icon(
                            Icons.emoji_events,
                            size: 16,
                            color: Color(0xFFD4A017),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              '${q == null ? '' : '$q '}winner: ${win.join(', ')}',
                              style: text.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

/// One sector's table (or your own tracker).
class TrackerThemeScreen extends ConsumerWidget {
  const TrackerThemeScreen({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final board = ref.watch(trackerProvider);
    final mine = ref
        .watch(myTrackersProvider)
        .where((t) => t.id == id)
        .firstOrNull;
    return board.when(
      loading: () => Scaffold(appBar: AppBar(), body: loading),
      error: (e, s) => Scaffold(appBar: AppBar(), body: asyncError(e, s)),
      data: (b) {
        final theme = mine != null
            ? _myTheme(mine, b, ref)
            : b.themes.where((t) => t.id == id).firstOrNull;
        if (theme == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const EmptyState(
              icon: Icons.search_off,
              message: 'This tracker is no longer available.',
            ),
          );
        }
        return Scaffold(
          appBar: AppBar(
            title: Text(theme.name),
            actions: [
              if (mine != null) ...[
                IconButton(
                  tooltip: 'Add a stock',
                  icon: const Icon(Icons.add),
                  onPressed: () => _addStock(context, ref, mine),
                ),
                PopupMenuButton<String>(
                  onSelected: (v) async {
                    final n = ref.read(myTrackersProvider.notifier);
                    if (v == 'rename') {
                      final name = await _askText(
                        context,
                        'Rename tracker',
                        'Name',
                        initial: mine.name,
                      );
                      if (name != null && name.isNotEmpty) {
                        await n.update(MyTracker(mine.id, name, mine.symbols));
                      }
                    } else if (v == 'delete') {
                      await n.remove(mine.id);
                      if (context.mounted) context.pop();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'rename', child: Text('Rename')),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete tracker'),
                    ),
                  ],
                ),
              ],
            ],
          ),
          body: _ThemeBody(theme: theme, mine: mine),
        );
      },
    );
  }
}

Future<void> _addStock(BuildContext context, WidgetRef ref, MyTracker t) async {
  final list = await ref.read(companiesProvider.future);
  if (!context.mounted) return;
  final picked = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _StockPicker(list),
  );
  if (picked == null || t.symbols.contains(picked)) return;
  await ref
      .read(myTrackersProvider.notifier)
      .update(MyTracker(t.id, t.name, [...t.symbols, picked]));
}

class _StockPicker extends StatefulWidget {
  const _StockPicker(this.all);
  final List<CompanyLite> all;

  @override
  State<_StockPicker> createState() => _StockPickerState();
}

class _StockPickerState extends State<_StockPicker> {
  String q = '';

  @override
  Widget build(BuildContext context) {
    final ql = q.toLowerCase();
    final hits = q.isEmpty
        ? const <CompanyLite>[]
        : widget.all
              .where(
                (c) =>
                    c.symbol.toLowerCase().contains(ql) ||
                    c.name.toLowerCase().contains(ql),
              )
              .take(30)
              .toList();
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search),
                  hintText: 'Search a company',
                ),
                onChanged: (v) => setState(() => q = v.trim()),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final c in hits)
                    ListTile(
                      title: Text(c.name),
                      subtitle: Text(c.symbol),
                      onTap: () => Navigator.pop(context, c.symbol),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThemeBody extends ConsumerStatefulWidget {
  const _ThemeBody({required this.theme, this.mine});
  final TrackerTheme theme;
  final MyTracker? mine;

  @override
  ConsumerState<_ThemeBody> createState() => _ThemeBodyState();
}

class _ThemeBodyState extends ConsumerState<_ThemeBody> {
  bool all = false;

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final mine = widget.mine;
    final rows = theme.rows.where((r) => !r.bseOnly).toList();
    final byHand = [
      for (final r in theme.rows)
        if (r.bseOnly) r.name,
      ...theme.others,
    ];
    final tops = rows.where((r) => r.top).toList();
    final shown = all || theme.custom || tops.isEmpty ? rows : tops;
    final hidden = rows.length - shown.length;
    final text = Theme.of(context).textTheme;
    final notes = ref.watch(trackerNotesProvider);
    final q = theme.quarter;
    final winners = theme.rows.where((r) => r.isWinner).toList();
    if (theme.rows.isEmpty) {
      return const EmptyState(
        icon: Icons.playlist_add,
        message: 'Add stocks with + to start tracking them.',
      );
    }
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (theme.tag != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _TagChip(theme.tag!),
            ),
          ),
        Card(
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 4),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (theme.mine)
                  _WinnerLine(
                    label: '${theme.yourQuarterLabel ?? 'Your'} winner',
                    names: theme.yourWinners.isEmpty
                        ? 'None this quarter'
                        : theme.yourWinnerNames.join(', '),
                  ),
                if (winners.isNotEmpty)
                  _WinnerLine(
                    label: theme.mine
                        ? 'App\'s pick${q == null ? '' : ' ($q)'}'
                        : '${q ?? 'Quarter'} winner',
                    names: winners.map((w) => w.name).join(', '),
                  ),
                if (winners.isNotEmpty || theme.yourNote != null)
                  Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      dense: true,
                      title: Text('Why', style: text.labelLarge),
                      childrenPadding: const EdgeInsets.only(bottom: 4),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (theme.yourNote != null)
                          Text(
                            theme.yourNote!,
                            style: text.bodySmall?.copyWith(fontSize: 13),
                          ),
                        for (final w in winners)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: '${w.name}: ',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  TextSpan(text: w.winReason),
                                ],
                              ),
                              style: text.bodySmall?.copyWith(fontSize: 13),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        _Table(theme: theme, rows: shown, notes: notes, mine: mine),
        if (byHand.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
            child: Text('BSE / BSE SME companies', style: text.titleSmall),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              'Their results are filed on BSE, which doesn\'t allow automatic '
              'downloads, so fill these in from their results and concalls '
              '(tap a company). Saved on your phone.',
              style: text.bodySmall,
            ),
          ),
          for (final name in byHand) _ManualRow(name),
        ],
        if (hidden > 0 || all && !theme.custom)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: OutlinedButton.icon(
              onPressed: () => setState(() => all = !all),
              icon: Icon(all ? Icons.expand_less : Icons.expand_more),
              label: Text(
                all
                    ? 'Show top peers only'
                    : 'Show all ${theme.rows.length} companies in the sector',
              ),
            ),
          ),
        MoreDetails(
          title: 'Notes',
          children: [
            if (shown.any((r) => r.calculated))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  '* Worked out from the latest results vs the growth and '
                  'margin guided (the concall didn\'t say it directly, or it '
                  'isn\'t read yet).',
                  style: text.bodySmall,
                ),
              ),
            if (shown.any((r) => r.growthFromCall || r.growthHalfYear))
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  '† Growth as management said it on the concall (newly listed: '
                  'no year-ago quarter in the filings). (H) = half-year vs the '
                  'year-ago half (moved from SME to quarterly results).',
                  style: text.bodySmall,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Guidance and sector numbers come from each company\'s latest '
                'concall (NA = not said). Sales growth and margins are from the '
                'latest results. The app\'s pick weighs 12-month sales growth '
                'and the yearly growth management targets most, then EBITDA '
                'margin, capex / new capacity, order book, the latest quarter and '
                'guidance delivery. Guidance cut or under 15% growth can\'t win.',
                style: text.bodySmall,
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(disclaimerText, style: TextStyle(fontSize: 11)),
            ),
          ],
        ),
      ],
    );
  }
}

Color? deliveredColor(String? d) => switch (d) {
  'Overachieved' || 'Yes' => gainColor,
  'On track' => const Color(0xFF2563EB),
  'Margin missed' || 'Missed slightly' => const Color(0xFFD97706),
  'Missed' => lossColor,
  _ => null,
};

String _pct(double? v, {bool sign = false}) => v == null
    ? 'NA'
    : '${sign && v > 0 ? '+' : ''}${v.toStringAsFixed(v.abs() < 10 ? 1 : 0)}%';

class _WinnerLine extends StatelessWidget {
  const _WinnerLine({required this.label, required this.names});
  final String label, names;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.emoji_events, size: 18, color: Color(0xFFD4A017)),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: '$label: ', style: text.bodySmall),
                  TextSpan(
                    text: names,
                    style: const TextStyle(fontWeight: FontWeight.w600),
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

class _Table extends ConsumerWidget {
  const _Table({
    required this.theme,
    required this.rows,
    required this.notes,
    this.mine,
  });
  final TrackerTheme theme;
  final List<TrackerRow> rows;
  final Map<String, String> notes;
  final MyTracker? mine;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    // Your own tracker: the sector numbers of each stock's own sector.
    final kpiCols = theme.custom ? const <TrackerKpi>[] : theme.kpis;
    // Your sectors: your winners get the trophy; others: the app's pick.
    bool won(TrackerRow r) =>
        theme.mine ? theme.yourWinners.contains(r.symbol) : r.isWinner;
    final head = text.labelSmall?.copyWith(
      fontWeight: FontWeight.w700,
      color: scheme.onSurfaceVariant,
    );
    DataColumn col(String label, {bool numeric = false}) => DataColumn(
      numeric: numeric,
      label: SizedBox(width: 92, child: Text(label, style: head, maxLines: 3)),
    );
    Widget cell(String? v, {double width = 92, Color? color, int lines = 3}) =>
        SizedBox(
          width: width,
          child: Text(
            v ?? 'NA',
            maxLines: lines,
            overflow: TextOverflow.ellipsis,
            style: text.bodySmall?.copyWith(
              color: v == null ? scheme.outline : color,
              fontWeight: color != null ? FontWeight.w600 : null,
            ),
          ),
        );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: DataTable(
        columnSpacing: 14,
        horizontalMargin: 8,
        headingRowHeight: 52,
        dataRowMinHeight: 56,
        dataRowMaxHeight: 92,
        columns: [
          DataColumn(
            label: SizedBox(width: 104, child: Text('Company', style: head)),
          ),
          col(theme.lender ? 'Growth guidance (AUM)' : 'Sales growth guidance'),
          col('Actual sales growth (latest qtr)'),
          if (!theme.lender) col('EBITDA margin guidance'),
          col(theme.lender ? 'Net margin (latest)' : 'Actual EBITDA margin'),
          col('Guidance delivered?'),
          for (final k in kpiCols) col(k.label),
          DataColumn(
            label: SizedBox(width: 170, child: Text('Remarks', style: head)),
          ),
          DataColumn(
            label: SizedBox(width: 130, child: Text('My note', style: head)),
          ),
          if (mine != null) const DataColumn(label: SizedBox(width: 24)),
        ],
        rows: [
          for (final r in rows)
            DataRow(
              color: won(r)
                  ? WidgetStatePropertyAll(
                      const Color(0xFFD4A017).withValues(alpha: 0.10),
                    )
                  : null,
              cells: [
                DataCell(
                  SizedBox(
                    width: 104,
                    child: Row(
                      children: [
                        if (won(r))
                          const Padding(
                            padding: EdgeInsets.only(right: 3),
                            child: Icon(
                              Icons.emoji_events,
                              size: 14,
                              color: Color(0xFFD4A017),
                            ),
                          ),
                        Expanded(
                          child: Text(
                            r.sme ? '${r.name} (SME)' : r.name,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  onTap: () => context.push('/company/${r.symbol}'),
                ),
                DataCell(cell(r.revenueGuidance)),
                DataCell(
                  cell(
                    _pct(r.salesGrowth, sign: true) +
                        (r.growthFromCall
                            ? ' †'
                            : r.growthHalfYear
                            ? ' (H)'
                            : ''),
                    color: r.salesGrowth == null
                        ? null
                        : (r.salesGrowth! >= 20
                              ? gainColor
                              : r.salesGrowth! < 0
                              ? lossColor
                              : null),
                  ),
                ),
                if (!theme.lender) DataCell(cell(r.marginGuidance)),
                DataCell(
                  cell(_pct(theme.lender ? r.netMargin : r.ebitdaMargin)),
                ),
                DataCell(
                  cell(
                    r.delivered == null
                        ? null
                        : '${r.delivered}${r.calculated ? ' *' : ''}',
                    color: deliveredColor(r.delivered),
                  ),
                ),
                for (final k in kpiCols) DataCell(cell(r.kpis[k.key])),
                DataCell(cell(r.remark, width: 170, lines: 5)),
                DataCell(
                  cell(notes[r.symbol] ?? '+ Add', width: 130, lines: 5),
                  onTap: () async {
                    final v = await _askText(
                      context,
                      'My note: ${r.name}',
                      'e.g. "Watch capex in Q3"',
                      initial: notes[r.symbol] ?? '',
                    );
                    if (v != null) {
                      await ref
                          .read(trackerNotesProvider.notifier)
                          .set(r.symbol, v);
                    }
                  },
                ),
                if (mine != null)
                  DataCell(
                    IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () => ref
                          .read(myTrackersProvider.notifier)
                          .update(
                            MyTracker(mine!.id, mine!.name, [
                              ...mine!.symbols.where((s) => s != r.symbol),
                            ]),
                          ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

const _featureNames = {
  'growth': 'sales growth vs peers',
  'vs_guide': 'growth vs guidance',
  'margin_vs_guide': 'margin vs guidance',
  'raised': 'guidance raised',
  'cut': 'guidance cut',
  'tone': 'confident management',
  'margin_trend': 'margin trend',
  'profit_growth': 'profit growth',
  'credibility': 'promises kept',
  'ttm_growth': '12-month sales growth',
  'size': 'company size',
  'target': 'yearly growth target',
  'margin': 'EBITDA margin',
  'order_book': 'order book',
  'capex': 'capex / new capacity',
};

/// What the app learned from your winner picks, and how well it does.
class _ModelCard extends StatelessWidget {
  const _ModelCard(this.r);
  final WinnerModelReport r;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final top = r.weights.entries.where((e) => e.value.abs() >= 0.15).toList()
      ..sort((a, b) => b.value.abs().compareTo(a.value.abs()));
    final likes = [
      for (final e in top.take(4))
        '${e.value > 0 ? '+' : '−'} ${_featureNames[e.key] ?? e.key}',
    ];
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.psychology_outlined),
                const SizedBox(width: 6),
                Expanded(
                  child: Text('Learning your picks', style: text.titleSmall),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Tested on ${r.sectors} sectors (one hidden at a time): it found '
              '${r.model} of your ${r.winners} winners. The simple rule finds '
              '${r.rule}, picking at random finds about '
              '${r.chance.toStringAsFixed(0)}. ',
              style: text.bodySmall?.copyWith(fontSize: 13),
            ),
            const SizedBox(height: 4),
            Text(
              r.used
                  ? 'It beats the rule, so it now chooses the app\'s pick.'
                  : 'Not better than chance yet, so the app\'s pick still uses '
                        'the rule. Each quarter of your winners teaches it more.',
              style: text.bodySmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (likes.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Your winners so far tend to have: ${likes.join(', ')}',
                style: text.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

const _manualFields = [
  ('rev', 'Sales growth guidance', 'e.g. 50-60%'),
  ('act', 'Actual sales growth', 'e.g. 42% in H1'),
  ('mgn', 'EBITDA margin guidance', 'e.g. 15%'),
  ('del', 'Guidance delivered?', 'Yes / Margin missed / Missed'),
  ('rem', 'Remarks', 'Capacity, new plant, targets...'),
];

/// A BSE / BSE SME company you track by hand.
class _ManualRow extends ConsumerWidget {
  const _ManualRow(this.name);
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final v = ref.watch(manualRowsProvider)[name] ?? const {};
    final filled = [
      for (final (k, label, _) in _manualFields)
        if ((v[k] ?? '').isNotEmpty) '$label: ${v[k]}',
    ];
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: ListTile(
        title: Text(name, style: text.titleSmall),
        subtitle: Text(
          filled.isEmpty ? 'Tap to add its numbers' : filled.join('\n'),
          style: text.bodySmall?.copyWith(
            color: deliveredColor(v['del']) ?? text.bodySmall?.color,
          ),
        ),
        trailing: const Icon(Icons.edit_outlined, size: 18),
        onTap: () => _editManual(context, ref, name, v),
      ),
    );
  }
}

Future<void> _editManual(
  BuildContext context,
  WidgetRef ref,
  String name,
  Map<String, String> v,
) async {
  final c = {
    for (final (k, _, _) in _manualFields)
      k: TextEditingController(text: v[k] ?? ''),
  };
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(name),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (k, label, hint) in _manualFields)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: TextField(
                  controller: c[k],
                  maxLines: k == 'rem' ? 3 : 1,
                  decoration: InputDecoration(labelText: label, hintText: hint),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (ok == true) {
    await ref.read(manualRowsProvider.notifier).set(name, {
      for (final e in c.entries) e.key: e.value.text.trim(),
    });
  }
}
