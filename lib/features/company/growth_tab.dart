import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'charts.dart';
import 'insights.dart';

import '../../core/format.dart';
import '../../core/theme.dart';
import '../../data/providers.dart';
import '../../models/models.dart';
import '../../widgets/common.dart';

/// Growth Score label for a 0-100 score.
String growthLabel(double s) => s >= 80
    ? 'Strong growth signals'
    : s >= 60
    ? 'Good growth signals'
    : s >= 40
    ? 'Mixed signals'
    : 'Weak growth signals';

Color growthColor(double s, ColorScheme scheme) => s >= 60
    ? gainColor
    : s >= 40
    ? Colors.amber.shade700
    : lossColor;

/// Company page "Growth" tab: Growth Score, its six pillars with plain
/// reasons, and every growth signal with its value.
class GrowthTab extends ConsumerWidget {
  const GrowthTab({super.key, required this.symbol, required this.sector});
  final String symbol;
  final String sector;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final m = ref.watch(metricsProvider(symbol));
    if (m == null) {
      return const EmptyState(
        icon: Icons.hourglass_top,
        message: 'Growth signals are still loading.',
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final px = m.growthPillars;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        _Card(
          child: m.growthScore == null
              ? Text(
                  'Not enough data for a Growth Score yet. It needs at least '
                  'a year of results plus a few other signals (concall '
                  'guidance, shareholding, sector). It fills in automatically.',
                  style: text.bodyMedium,
                )
              : Row(
                  children: [
                    SizedBox(
                      width: 84,
                      height: 84,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox.expand(
                            child: CircularProgressIndicator(
                              value: m.growthScore! / 100,
                              strokeWidth: 8,
                              backgroundColor: scheme.surfaceContainerHighest,
                              color: growthColor(m.growthScore!, scheme),
                            ),
                          ),
                          Text(
                            '${m.growthScore!.round()}',
                            style: text.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Growth Score', style: text.labelLarge),
                          Text(
                            growthLabel(m.growthScore!),
                            style: text.titleMedium?.copyWith(
                              color: growthColor(m.growthScore!, scheme),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Combines results, concalls, guidance, sector and '
                            'shareholding. Not a prediction or advice.',
                            style: text.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
        _StatusCard(m, sector),
        _OutlookCard(symbol, m),
        PickerChecksCard(m),
        if (m.mlOutlook != null) _MlCard(m),
        MoreDetails(
          children: [
            ExplainButton(symbol),
            if (m.multibagger != null) _MbCard(m),
            _EntryCard(m),
            EarningsPreviewCard(symbol),
            _ThesisCard(symbol),
            _HistoryCard(symbol),
            _PeersCard(symbol, sector),
            _ChecksCard(m),
            if (px.length >= 6)
              _Card(
                title: 'What drives the score',
                child: Column(
                  children: [
                    for (final (i, p) in _pillars.indexed)
                      if (i < px.length)
                        _PillarRow(
                          name: p.$1,
                          weight: p.$2,
                          score: px[i],
                          reasons: _reasons(i, m, sector),
                        ),
                  ],
                ),
              ),
            _Card(
              title: 'Growth signals',
              child: Column(
                children: [
                  for (final k in _signalKeys)
                    if (metricDef(k).get(m) != null)
                      _SignalRow(metricDef(k), m),
                ],
              ),
            ),
            const _Card(
              title: 'How to read this',
              child: Text(
                'Steady sales and profit growth, improving margins and a growing '
                'sector mattered most when we tested this on NSE stocks: '
                'companies scoring 60+ did better over the next year than those '
                'under 40, most clearly among small and mid caps. Assets growing '
                'much faster than profits was a warning sign. It is a tilt in '
                'the odds, not a forecast: many high scorers still fall, and '
                'price matters too, so compare with P/E and PEG.\n\n'
                'Each part is scored 0-100 from simple bands (for example sales '
                'growth of 25%+ a year scores full marks), and parts without data '
                'are left out. Updated daily.',
                style: TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Text(disclaimerText, style: TextStyle(fontSize: 11)),
        ),
      ],
    );
  }
}

// Weights from a backtest on NSE stocks (see backend/growth.py).
const _pillars = [
  ('Business momentum', 35),
  ('Quality', 10),
  ('Management outlook', 15),
  ('Guidance track record', 10),
  ('Sector tailwind', 20),
  ('Ownership trend', 10),
  // Shown for context; not in the score (no tested edge yet).
  ('Price strength', 0),
  ('Visibility', 0),
];

const _signalKeys = [
  'mb',
  'sue',
  'obg',
  'p2x',
  'ml',
  'rf',
  'iroce',
  'cc',
  'pb12',
  'star12',
  'inst',
  'ob',
  'ce',
  'cx',
  'tg',
  'm3',
  'm6',
  'm12',
  'rs12',
  'hi52',
  'lo52',
  'vol',
  'liq',
  'r3',
  'p3',
  'rgt',
  'pgt',
  'cs',
  'ac',
  'mt',
  'ol',
  'ag',
  'roce',
  'roe',
  'de',
  'gr',
  'gp',
  'gd',
  'tn',
  'cr',
  'sg',
  'ph',
  'ih',
  'pl',
  'peg',
  'fpeg',
];

String _pct(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(0)}%';
String _pp(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(1)} pts';

/// Plain-English reasons for pillar [i], built from the stored values.
List<String> _reasons(int i, StockMetrics m, String sector) {
  final out = <String>[];
  switch (i) {
    case 0:
      if (m.revCagr != null) {
        out.add(
          'Sales ${_pct(m.revCagr!)} a year over ${m.cagrYears?.round() ?? 3} years',
        );
      }
      if (m.profitCagr != null) {
        out.add('Profit ${_pct(m.profitCagr!)} a year');
      } else if (m.profitGrowthTtm != null) {
        out.add('Profit ${_pct(m.profitGrowthTtm!)} in the last 12 months');
      }
      if (m.checkedQuarters != null && m.growthQuarters != null) {
        out.add(
          'Profit grew in ${m.growthQuarters!.round()} of the last '
          '${m.checkedQuarters!.round()} quarters',
        );
      }
      if (m.salesAccel != null && m.salesAccel!.abs() >= 3) {
        out.add(
          m.salesAccel! > 0
              ? 'Sales growth is speeding up'
              : 'Sales growth is slowing down',
        );
      }
    case 1:
      final ret = m.isBank ? m.roe : (m.roce ?? m.roe);
      if (ret != null) {
        out.add(
          '${m.isBank || m.roce == null ? 'ROE' : 'ROCE'} ${ret.toStringAsFixed(0)}%',
        );
      }
      if (m.marginTrend != null && m.marginTrend!.abs() >= 0.5) {
        out.add(
          'EBITDA margin ${m.marginTrend! > 0 ? 'up' : 'down'} '
          '${m.marginTrend!.abs().toStringAsFixed(1)} pts in a year',
        );
      }
      if (!m.isBank && m.debtEquity != null) {
        out.add(
          m.debtEquity! < 0.1
              ? 'Almost debt-free'
              : 'Debt/equity ${m.debtEquity!.toStringAsFixed(2)}',
        );
      }
      if (m.assetsVsEbitda != null && m.assetsVsEbitda! >= 10) {
        out.add(
          'Assets grew ${m.assetsVsEbitda!.toStringAsFixed(0)} pts faster '
          'than EBITDA: spending not yet earning',
        );
      }
      if ((m.pledge ?? 0) > 0) {
        out.add('${m.pledge!.toStringAsFixed(0)}% of promoter shares pledged');
      }
    case 2:
      if (m.daysSinceCall == null || m.daysSinceCall! > 200) {
        out.add('No recent concall summarised');
        break;
      }
      final g = [m.guidedRevGrowth, m.guidedPatGrowth]
          .whereType<double>()
          .fold<double?>(null, (a, b) => a == null || b > a ? b : a);
      if (g != null) out.add('Management guides ${_pct(g)} growth');
      if (m.guidanceDir != null) {
        out.add(
          m.guidanceDir! > 0
              ? 'Guidance raised vs the previous call'
              : m.guidanceDir! < 0
              ? 'Guidance cut vs the previous call'
              : 'Guidance maintained',
        );
      }
      if (m.callTone != null) {
        out.add(
          'Concall tone: ${metricValue(m.callTone, 'tone').toLowerCase()}',
        );
      }
    case 3:
      if (m.credibility != null) {
        out.add('Met ${m.credibility!.round()}% of past guidance targets');
      } else {
        out.add('Not enough past guidance checked yet');
      }
    case 4:
      final where = sector.isEmpty ? 'The sector' : sector;
      if (m.sectorRevGrowth != null) {
        out.add('$where: median sales ${_pct(m.sectorRevGrowth!)} in a year');
      }
      if (m.sectorProfitGrowth != null) {
        out.add('Median profit ${_pct(m.sectorProfitGrowth!)}');
      }
    case 5:
      if (m.promoterChange != null) {
        out.add('Promoter holding ${_pp(m.promoterChange!)} in a year');
      }
      if (m.instChange != null) {
        out.add('FII + DII holding ${_pp(m.instChange!)} in a year');
      }
    case 6:
      if (m.ret12m != null) {
        out.add('Share price ${_pct(m.ret12m!)} in a year');
      }
      if (m.relStrength12m != null) {
        out.add(
          m.relStrength12m! >= 0
              ? 'Beat the median stock by ${m.relStrength12m!.toStringAsFixed(0)} pts'
              : 'Lagged the median stock by ${(-m.relStrength12m!).toStringAsFixed(0)} pts',
        );
      }
      if (m.from52wHigh != null) {
        out.add(
          m.from52wHigh! > -5
              ? 'Near its 52-week high'
              : '${(-m.from52wHigh!).toStringAsFixed(0)}% below its 52-week high',
        );
      }
      if (m.liquidity != null && m.liquidity! < 1) {
        out.add('Thinly traded: under ₹1 Cr a day');
      }
    case 7:
      if (m.orderBookCover != null) {
        out.add(
          'Order book ${m.orderBookCover!.toStringAsFixed(1)}x yearly revenue',
        );
      }
      if (m.capacityAdd != null && m.capacityAdd! > 0) {
        out.add('Adding ${m.capacityAdd!.toStringAsFixed(0)}% capacity');
      }
      if (m.targetGrowth != null) {
        out.add('Management target implies ${_pct(m.targetGrowth!)} a year');
      }
      if (out.isEmpty) {
        out.add('No order book or expansion numbers in the latest concall');
      }
  }
  return out;
}

/// Plain words for the ML model's reason codes (backend/ml.py FEATURES).
const mlReasonLabels = {
  'rgt': 'sales growth',
  'pgt': 'profit growth',
  'rg': 'latest-quarter sales growth',
  'pg': 'latest-quarter profit growth',
  'cons': 'steady profit growth',
  'ac': 'sales speeding up',
  'pac': 'profit surprise vs trend',
  'mt': 'margin trend',
  'ol': 'operating leverage',
  'ag': 'assets vs profit growth',
  'r3y': '3-year sales growth',
  'p3y': '3-year profit growth',
  'ret': 'return on capital',
  'de': 'debt level',
  'ebm': 'EBITDA margin',
  'npm': 'net margin',
  'ey': 'valuation (earnings)',
  'bp': 'valuation (book value)',
  'pe_rel': 'P/E vs its own history',
  'logmc': 'company size',
  'm1': 'last month\'s move',
  'm3': '3-month move',
  'm6': '6-month trend',
  'm12': '1-year trend',
  'hi52': 'distance from 52-week high',
  'lo52': 'distance from 52-week low',
  'vol': 'volatility',
  'logliq': 'trading liquidity',
  'sg': 'sector sales growth',
  'sp': 'sector profit growth',
  'sm6': 'sector price trend',
  'ph': 'promoter holding change',
  'ih': 'institutional holding change',
  'pl': 'promoter pledge',
  'sq4': 'quarters of 15%+ sales growth (last 4)',
  'pq4': 'quarters of 10%+ profit growth (last 4)',
  'gr': 'growth guided by management',
  'grd': 'guidance raised vs the call before',
  'gd': 'guidance raised / cut',
  'tn': 'management tone on the concall',
  'gup': 'guidance raised call after call',
  'calls12': 'concalls & analyst meets a year',
  'ob': 'order book',
  'cx': 'capex plan',
  'ce': 'capacity being added',
  'tg': 'growth target',
  'fg': 'expected next-year growth',
};

class _MlCard extends StatelessWidget {
  const _MlCard(this.m);
  final StockMetrics m;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final score = m.mlOutlook!;
    final why = [
      for (final code in (m.mlWhy ?? '').split(','))
        if (code.length > 1 &&
            mlReasonLabels.containsKey(code.substring(0, code.length - 1)))
          (
            mlReasonLabels[code.substring(0, code.length - 1)]!,
            code.endsWith('+'),
          ),
    ];
    return _Card(
      title: 'ML outlook (12 months)',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${score.round()}',
                style: text.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: growthColor(score, scheme),
                ),
              ),
              Text(' / 100', style: text.bodyMedium),
              const SizedBox(width: 12),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: score / 100,
                    minHeight: 8,
                    backgroundColor: scheme.surfaceContainerHighest,
                    color: growthColor(score, scheme),
                  ),
                ),
              ),
            ],
          ),
          if (m.mlDoubleChance != null) ...[
            const SizedBox(height: 6),
            Text(
              'Chance of doubling within 2 years: ${m.mlDoubleChance!.round()}%',
              style: text.bodyMedium,
            ),
          ],
          if (m.mlTop10Chance != null) ...[
            const SizedBox(height: 6),
            Text(
              'Chance of a top-10% year: ${m.mlTop10Chance!.round()}% '
              '(1 in 10 stocks gets there)',
              style: text.bodyMedium,
            ),
          ],
          if (why.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Main reasons', style: text.labelLarge),
            for (final (label, up) in why)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Row(
                  children: [
                    Icon(
                      up ? Icons.arrow_upward : Icons.arrow_downward,
                      size: 14,
                      color: up ? gainColor : lossColor,
                    ),
                    const SizedBox(width: 6),
                    Expanded(child: Text(label, style: text.bodySmall)),
                  ],
                ),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            'A machine-learning model trained on up to 8 years of NSE results, '
            'prices and shareholding ranks this stock above ${score.round()}% '
            'of stocks on expected 12-month return. It is shown only because it '
            'beat the Growth Score on years it had not seen. It learns '
            'patterns, not the future: treat it as one input.',
            style: text.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({this.title, required this.child});
  final String? title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(title!, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 10),
            ],
            child,
          ],
        ),
      ),
    );
  }
}

class _PillarRow extends StatelessWidget {
  const _PillarRow({
    required this.name,
    required this.weight,
    required this.score,
    required this.reasons,
  });
  final String name;
  final int weight;
  final int? score;
  final List<String> reasons;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  weight == 0 ? '$name · info only' : '$name · $weight%',
                  style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                score == null ? 'No data' : '$score',
                style: text.bodyMedium?.copyWith(
                  color: score == null
                      ? scheme.onSurfaceVariant
                      : growthColor(score!.toDouble(), scheme),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (score ?? 0) / 100,
              minHeight: 6,
              backgroundColor: scheme.surfaceContainerHighest,
              color: score == null
                  ? scheme.outline
                  : growthColor(score!.toDouble(), scheme),
            ),
          ),
          for (final r in reasons)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('• $r', style: text.bodySmall),
            ),
        ],
      ),
    );
  }
}

class _SignalRow extends StatelessWidget {
  const _SignalRow(this.d, this.m);
  final MetricDef d;
  final StockMetrics m;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: d.help.isEmpty
          ? null
          : () => showDialog<void>(
              context: context,
              builder: (_) => AlertDialog(
                title: Text(d.label),
                content: Text(d.help),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('OK'),
                  ),
                ],
              ),
            ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            Expanded(child: Text(d.label, style: text.bodyMedium)),
            if (d.help.isNotEmpty)
              const Padding(
                padding: EdgeInsets.only(right: 8),
                child: Icon(Icons.info_outline, size: 14),
              ),
            Text(
              metricValue(d.get(m), d.unit),
              style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

const _mbParts = [
  'Growth Score',
  'Compounding engine',
  'Smart money',
  'Under-discovered',
  'Price strength',
  'Management',
  'Sector',
  'Visibility',
  'Results surprise',
  'Value (PEG, PE)',
  'EBITDA margin',
];

class _MbCard extends StatelessWidget {
  const _MbCard(this.m);
  final StockMetrics m;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final mb = m.multibagger!;
    return _Card(
      title: 'Multibagger Potential',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                '${mb.round()}',
                style: text.headlineSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: growthColor(mb, scheme),
                ),
              ),
              Text(' / 100', style: text.bodyMedium),
            ],
          ),
          const SizedBox(height: 6),
          for (final (i, name) in _mbParts.indexed)
            if (i < m.multibaggerParts.length && m.multibaggerParts[i] != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 150,
                      child: Text(name, style: text.bodySmall),
                    ),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: m.multibaggerParts[i]! / 100,
                          minHeight: 6,
                          backgroundColor: scheme.surfaceContainerHighest,
                          color: growthColor(
                            m.multibaggerParts[i]!.toDouble(),
                            scheme,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${m.multibaggerParts[i]}', style: text.bodySmall),
                  ],
                ),
              ),
          const SizedBox(height: 8),
          Text(
            'Rules-based shortlist score, only for stocks passing the safety '
            'checks below. See the Picks screen for the monthly top 20 and how '
            'past lists have done.',
            style: text.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Plain words for red-flag codes (backend/quality.py + redflags.py).
const _flagWords = {
  'cash': 'Profits not turning into cash',
  'receivables': 'Customers paying much slower',
  'inventory': 'Inventory piling up',
  'dilution': 'Heavy share dilution (3 years)',
  'pledge': 'Promoter pledge rising',
  'auditor_exit': 'Auditor resigned',
  'kmp_exit': 'Top management exit',
  'rating_down': 'Credit rating downgrade',
  'default': 'Default / delayed payment',
  'fraud': 'Fraud / forensic audit',
};

class _ChecksCard extends StatelessWidget {
  const _ChecksCard(this.m);
  final StockMetrics m;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final flags = [
      for (final c in (m.redFlagCodes ?? '').split(','))
        if (c.isNotEmpty) _flagWords[c] ?? c,
    ];
    final good = <String>[
      if ((m.incrementalRoce ?? 0) >= 20)
        'New investments earn well: incremental ROCE ${m.incrementalRoce!.toStringAsFixed(0)}%',
      if ((m.growthYears ?? 0) >= 3)
        'Sales grew ${m.growthYears!.round()} years in a row',
      if ((m.cashConversion ?? 0) >= 0.8)
        'Profits turn into cash (${m.cashConversion!.toStringAsFixed(1)}x)',
      if ((m.promoterBuying ?? 0) > 0) 'Promoters bought shares in the market',
      if ((m.sue ?? 0) >= 2) 'Big earnings beat in the latest quarter',
      if ((m.earningsAccel ?? 0) >= 2)
        'Profit growth speeding up 2 quarters in a row',
      if ((m.orderBookGrowth ?? 0) >= 15)
        'Order book up ${m.orderBookGrowth!.toStringAsFixed(0)}% since the last call',
      if ((m.starBuyers ?? 0) > 0)
        'Well-known investor${m.starBuyers! > 1 ? 's' : ''} bought via bulk/block deals',
      if ((m.institutionBuying ?? 0) > 0) 'Funds bought via bulk/block deals',
      if (m.institutional != null && m.institutional! < 10)
        'Under-discovered: institutions own only ${m.institutional!.toStringAsFixed(1)}%',
      if ((m.promiseKept ?? 0) >= 75)
        'Management kept ${m.promiseKept!.round()}% of its promises',
    ];
    if (flags.isEmpty && good.isEmpty && m.redFlagCount == null) {
      return const SizedBox.shrink();
    }
    Widget line(String t, IconData icon, Color color) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: text.bodySmall)),
        ],
      ),
    );
    return _Card(
      title: 'Safety, compounding & smart money',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (flags.isEmpty && m.redFlagCount != null)
            line('No red flags found', Icons.verified_outlined, gainColor),
          for (final f in flags)
            line(f, Icons.warning_amber_rounded, lossColor),
          for (final g in good) line(g, Icons.check_circle_outline, gainColor),
        ],
      ),
    );
  }
}

/// Health status of this stock and its sector's tailwind/headwind.
class _StatusCard extends ConsumerWidget {
  const _StatusCard(this.m, this.sector);
  final StockMetrics m;
  final String sector;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final sec = (ref.watch(sectorsProvider).value ?? const <SectorInfo>[])
        .where((s) => s.name == sector)
        .firstOrNull;
    if (m.health == null && sec == null) return const SizedBox.shrink();
    return _Card(
      title: 'Status',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (m.health != null) ...[
            Row(
              children: [
                HealthChip(m.health!),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'How the signals look now (not a buy/sell call)',
                    style: text.bodySmall,
                  ),
                ),
              ],
            ),
            for (final w in m.healthWhy)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('• $w', style: text.bodySmall),
              ),
          ],
          if (sec != null) ...[
            const SizedBox(height: 10),
            InkWell(
              onTap: () => context.push('/sectors'),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Sector: ${sec.name}',
                      style: text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${sec.label} · ${sec.score.round()}',
                    style: TextStyle(
                      color: sectorColor(sec.label),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 18),
                ],
              ),
            ),
            for (final r in sec.reasons.take(3))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('• $r', style: text.bodySmall),
              ),
          ],
          if (m.cyclePeak)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '⚠ Margins far above this company\'s normal: earnings may be at a '
                'cycle peak, so a low P/E can mislead.',
                style: text.bodySmall,
              ),
            ),
          if (m.cyclicalBusiness)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Cyclical business (commodity-linked): profits swing with the '
                'cycle, so it is kept out of Multibagger Picks.',
                style: text.bodySmall,
              ),
            ),
          if (m.lowBase)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Profit growth is from a very small base, so it counts less.',
                style: text.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

/// What management said in the latest concall / analyst meet, and whether it
/// has delivered before.
class _OutlookCard extends ConsumerWidget {
  const _OutlookCard(this.symbol, this.m);
  final String symbol;
  final StockMetrics m;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = ref.watch(companyProvider(symbol)).value?.outlook;
    final text = Theme.of(context).textTheme;
    if (o == null && m.callTone == null && m.guidanceDir == null) {
      return const SizedBox.shrink();
    }
    String pct(double v) => '${v >= 0 ? '+' : ''}${v.toStringAsFixed(0)}%';
    Widget fact(String label, String value, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: text.bodySmall)),
          Text(
            value,
            style: text.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
    Color? good(bool? v) => v == null ? null : (v ? gainColor : lossColor);
    final conf = o?.confidence;
    return _Card(
      title: 'Management outlook',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'From the latest concall / analyst meet'
            '${o?.period != null ? ' (${o!.period})' : ''}. With the order book and '
            'expansion plans it is about a quarter of the Multibagger score.',
            style: text.bodySmall,
          ),
          if (conf != null)
            fact(
              'Management confidence',
              '${conf.round()}/100',
              color: conf >= 70 ? gainColor : (conf < 45 ? lossColor : null),
            ),
          if (m.callTone != null)
            fact(
              'Tone',
              metricValue(m.callTone, 'tone'),
              color: good(m.callTone! == 0 ? null : m.callTone! > 0),
            ),
          if (m.guidanceDir != null)
            fact(
              'Guidance vs previous call',
              metricValue(m.guidanceDir, 'dir'),
              color: good(m.guidanceDir! == 0 ? null : m.guidanceDir! > 0),
            ),
          if ((m.guidanceRaises ?? 0) >= 1)
            fact(
              'Raised guidance',
              '${m.guidanceRaises!.round()} call${m.guidanceRaises! >= 2 ? 's' : ''} in a row',
              color: gainColor,
            ),
          if (m.deliveryGap != null &&
              m.guidedRevGrowth != null &&
              m.revGrowth != null)
            fact(
              'Promise vs delivery (latest quarter)',
              'sales ${m.revGrowth! >= 0 ? '+' : ''}${m.revGrowth!.toStringAsFixed(0)}% vs '
                  '${m.guidedRevGrowth!.toStringAsFixed(0)}% guided',
              color: good(m.deliveryGap!.abs() < 3 ? null : m.deliveryGap! > 0),
            ),
          if (m.forwardPe != null)
            fact(
              'P/E on guided earnings next year',
              m.forwardPe!.toStringAsFixed(0),
            ),
          if (o?.demand != null)
            fact(
              'Demand',
              o!.demand!,
              color: good(o.demand == 'stable' ? null : o.demand == 'strong'),
            ),
          if (o?.marginOutlook != null)
            fact(
              'Margin outlook',
              o!.marginOutlook!,
              color: good(
                o.marginOutlook == 'stable'
                    ? null
                    : o.marginOutlook == 'expanding',
              ),
            ),
          if (o?.guidedNextYear != null)
            fact('Guided growth, next year', pct(o!.guidedNextYear!)),
          if (o?.guidedMultiYear != null)
            fact('Guided growth, 2-3 years (a year)', pct(o!.guidedMultiYear!)),
          if (o?.revenueTargetCr != null)
            fact(
              'Revenue target',
              '${crore(o!.revenueTargetCr!)}${o.revenueTargetFY != null ? ' by ${o.revenueTargetFY}' : ''}',
            ),
          if (o?.orderBookCr != null)
            fact('Order book', crore(o!.orderBookCr!)),
          if (o?.capacityAddPct != null)
            fact('Capacity being added', '${o!.capacityAddPct!.round()}%'),
          if (m.credibility != null)
            fact(
              'Met past guidance',
              '${m.credibility!.round()}%',
              color: m.credibility! >= 70
                  ? gainColor
                  : (m.credibility! < 40 ? lossColor : null),
            ),
          if (o?.qaDirectness != null)
            fact(
              'Answers to analysts',
              o!.qaDirectness! >= 70
                  ? 'Direct'
                  : (o.qaDirectness! < 40 ? 'Evasive' : 'Mixed'),
              color: o.qaDirectness! >= 70
                  ? gainColor
                  : (o.qaDirectness! < 40 ? lossColor : null),
            ),
          if (m.promiseKept != null)
            fact('Kept past promises', '${m.promiseKept!.round()}%'),
          if (o != null && o.positives.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Positives', style: text.labelLarge),
            for (final p in o.positives)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text('+ $p', style: text.bodySmall),
              ),
          ],
          if (o != null && o.concerns.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Concerns', style: text.labelLarge),
            for (final c in o.concerns)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text('− $c', style: text.bodySmall),
              ),
          ],
        ],
      ),
    );
  }
}

/// Plain words for entry zones and conviction levels (backend picks.py).
const entryZoneText = {
  'good': (
    'Good entry zone',
    'Near its 200-day trend and not expensive vs its sector',
  ),
  'fair': ('Fair', 'Reasonably priced; not a bargain, not stretched'),
  'stretched': (
    'Stretched: wait for a dip',
    'Far above its trend or expensive vs its sector',
  ),
  'below': (
    'Below trend: wait',
    'Trading under its 200-day average; let it recover first',
  ),
};
const convictionText = {
  'high': 'High conviction',
  'medium': 'Medium conviction',
  'speculative': 'Speculative',
};

Color entryZoneColor(String z) => switch (z) {
  'good' => gainColor,
  'stretched' => const Color(0xFFF59E0B),
  'below' => lossColor,
  _ => const Color(0xFF64748B),
};

class _EntryCard extends StatelessWidget {
  const _EntryCard(this.m);
  final StockMetrics m;

  @override
  Widget build(BuildContext context) {
    if (m.entryZone == null && m.conviction == null && m.picksMonths == null) {
      return const SizedBox.shrink();
    }
    final text = Theme.of(context).textTheme;
    final z = entryZoneText[m.entryZone];
    return _Card(
      title: 'Entry & conviction',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (z != null) ...[
            Text(
              z.$1,
              style: text.titleSmall?.copyWith(
                color: entryZoneColor(m.entryZone!),
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              '${z.$2}'
              '${m.above200 != null ? ' · ${m.above200! >= 0 ? '+' : ''}${m.above200!.toStringAsFixed(0)}% vs 200-day average' : ''}'
              '${m.pe != null && m.sectorPe != null ? ' · P/E ${m.pe!.toStringAsFixed(0)} vs sector ${m.sectorPe!.toStringAsFixed(0)}' : ''}',
              style: text.bodySmall,
            ),
          ],
          if (m.conviction != null) ...[
            const SizedBox(height: 8),
            Text(
              '${convictionText[m.conviction] ?? m.conviction}'
              '${m.sizeHint != null ? ' · suggested size ${m.sizeHint} of a portfolio' : ''}',
              style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
            Text(
              'Based on how many score parts agree, trading liquidity, volatility and size. '
              'Riskier stocks get smaller amounts.',
              style: text.bodySmall,
            ),
          ],
          if (m.picksMonths != null) ...[
            const SizedBox(height: 8),
            Text(
              'In the monthly Multibagger Picks ${m.picksMonths!.round()} time${m.picksMonths == 1 ? '' : 's'}'
              '${m.picksSince != null ? ' since ${m.picksSince}' : ''}',
              style: text.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

class _ThesisCard extends ConsumerWidget {
  const _ThesisCard(this.symbol);
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(companyProvider(symbol)).value;
    if (c == null || (c.bull == null && c.bear == null))
      return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    Widget part(String title, String? body, IconData icon, Color color) =>
        body == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: text.labelLarge),
                      Text(body, style: text.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
          );
    return _Card(
      title: 'Bull case vs bear case',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          part('Bull case', c.bull, Icons.trending_up, gainColor),
          part('Bear case', c.bear, Icons.trending_down, lossColor),
          part(
            'Watch next quarter',
            c.watch,
            Icons.visibility_outlined,
            Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 6),
          Text(
            'Written by AI from the app\'s data; can be wrong.',
            style: text.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _HistoryCard extends ConsumerWidget {
  const _HistoryCard(this.symbol);
  final String symbol;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hist =
        ref.watch(companyProvider(symbol)).value?.scoreHist ?? const [];
    if (hist.length < 2) return const SizedBox.shrink();
    return _Card(
      title: 'Score history (weekly)',
      child: ScoreHistoryChart(
        points: [for (final h in hist) (h.$1, h.$2, h.$3)],
      ),
    );
  }
}

/// This stock against its closest peers (same sector, nearest in size).
class _PeersCard extends ConsumerWidget {
  const _PeersCard(this.symbol, this.sector);
  final String symbol, sector;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (sector.isEmpty) return const SizedBox.shrink();
    final all = ref.watch(screenerProvider).value ?? const <StockMetrics>[];
    final lite = {
      for (final c
          in ref.watch(companiesProvider).value ?? const <CompanyLite>[])
        c.symbol: c,
    };
    final me = all.where((m) => m.symbol == symbol).firstOrNull;
    if (me == null || me.marketCap == null) return const SizedBox.shrink();
    final peers =
        all
            .where(
              (m) =>
                  m.symbol != symbol &&
                  lite[m.symbol]?.sector == sector &&
                  m.marketCap != null,
            )
            .toList()
          ..sort(
            (a, b) => (a.marketCap! - me.marketCap!).abs().compareTo(
              (b.marketCap! - me.marketCap!).abs(),
            ),
          );
    final rows = [me, ...peers.take(4)];
    if (rows.length < 2) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    String f(double? v, [String suffix = '']) =>
        v == null ? '—' : '${v.toStringAsFixed(0)}$suffix';
    return _Card(
      title: 'Peers',
      child: Table(
        columnWidths: const {0: FlexColumnWidth(1.6)},
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(
            children: [
              for (final h in ['', 'Sales', 'Profit', 'ROCE', 'P/E', 'Score'])
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(h, style: text.labelSmall),
                ),
            ],
          ),
          for (final m in rows)
            TableRow(
              decoration: m.symbol == symbol
                  ? BoxDecoration(
                      color: Theme.of(
                        context,
                      ).colorScheme.primaryContainer.withValues(alpha: 0.4),
                    )
                  : null,
              children: [
                InkWell(
                  onTap: m.symbol == symbol
                      ? null
                      : () => context.push(
                          '/company/${Uri.encodeComponent(m.symbol)}',
                        ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      m.symbol,
                      style: text.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                Text(f(m.revGrowthTtm, '%'), style: text.bodySmall),
                Text(f(m.profitGrowthTtm, '%'), style: text.bodySmall),
                Text(f(m.roce ?? m.roe, '%'), style: text.bodySmall),
                Text(f(m.pe), style: text.bodySmall),
                Text(f(m.growthScore), style: text.bodySmall),
              ],
            ),
        ],
      ),
    );
  }
}
