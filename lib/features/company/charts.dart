import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import '../../core/theme.dart';

Widget _bottomLabel(List<String> labels, double v) {
  final i = v.toInt();
  if (i < 0 || i >= labels.length || v != i.toDouble()) {
    return const SizedBox.shrink();
  }
  // "Q2FY27" -> "Q2'27" to fit.
  final l = labels[i].replaceFirst('FY', "'");
  return Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Text(l, style: const TextStyle(fontSize: 10)),
  );
}

FlTitlesData _titles(List<String> labels) => FlTitlesData(
  topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
  rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
  leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
  bottomTitles: AxisTitles(
    sideTitles: SideTitles(
      showTitles: true,
      reservedSize: 22,
      interval: 1,
      getTitlesWidget: (v, meta) => _bottomLabel(labels, v),
    ),
  ),
);

class QuarterBarChart extends StatelessWidget {
  const QuarterBarChart({
    super.key,
    required this.labels,
    required this.values,
    this.color,
    this.highlight,
    this.unit = '₹ Cr',
  });
  final List<String> labels;
  final List<double> values;
  final Color? color;

  /// Index of the bar to emphasise (others are drawn lighter).
  final int? highlight;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: 170,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: BarChart(
          BarChartData(
            gridData: const FlGridData(show: false),
            borderData: FlBorderData(show: false),
            titlesData: _titles(labels),
            barTouchData: BarTouchData(
              touchTooltipData: BarTouchTooltipData(
                getTooltipColor: (_) => const Color(0xEE1F2937),
                getTooltipItem: (group, _, rod, _) => BarTooltipItem(
                  unit == '₹ Cr'
                      ? '${labels[group.x]}\n₹${rod.toY.toStringAsFixed(0)} Cr'
                      : '${labels[group.x]}\n${rod.toY.toStringAsFixed(2)} $unit',
                  const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
            barGroups: [
              for (var i = 0; i < values.length; i++)
                BarChartGroupData(
                  x: i,
                  barRods: [
                    BarChartRodData(
                      toY: values[i],
                      color: (values[i] < 0 ? lossColor : c).withValues(
                        alpha: highlight == null || highlight == i ? 1 : 0.35,
                      ),
                      width: 18,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class MarginLineChart extends StatelessWidget {
  const MarginLineChart({
    super.key,
    required this.labels,
    required this.ebitda,
    required this.pat,
  });
  final List<String> labels;
  final List<double> ebitda;
  final List<double> pat;

  LineChartBarData _line(List<double> v, Color color) => LineChartBarData(
    spots: [for (var i = 0; i < v.length; i++) FlSpot(i.toDouble(), v[i])],
    isCurved: true,
    color: color,
    barWidth: 2.5,
    dotData: const FlDotData(show: true),
  );

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        SizedBox(
          height: 170,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 24, 0),
            child: LineChart(
              LineChartData(
                borderData: FlBorderData(show: false),
                titlesData: _titles(labels).copyWith(
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 36,
                      getTitlesWidget: (v, meta) => Text(
                        '${v.toStringAsFixed(0)}%',
                        style: const TextStyle(fontSize: 10),
                      ),
                    ),
                  ),
                ),
                gridData: const FlGridData(show: true, drawVerticalLine: false),
                lineTouchData: LineTouchData(
                  touchTooltipData: LineTouchTooltipData(
                    getTooltipColor: (_) => const Color(0xEE1F2937),
                    getTooltipItems: (spots) => [
                      for (final s in spots)
                        LineTooltipItem(
                          '${s.barIndex == 0 ? 'EBITDA' : 'Net'} ${s.y.toStringAsFixed(1)}%',
                          const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
                lineBarsData: [_line(ebitda, primary), _line(pat, gainColor)],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _Legend(primary, 'EBITDA margin'),
              const SizedBox(width: 16),
              const _Legend(gainColor, 'Net margin'),
            ],
          ),
        ),
      ],
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend(this.color, this.label);
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 10, height: 10, color: color),
      const SizedBox(width: 4),
      Text(label, style: const TextStyle(fontSize: 12)),
    ],
  );
}

/// Weekly Growth Score and Multibagger Potential over time.
class ScoreHistoryChart extends StatelessWidget {
  const ScoreHistoryChart({super.key, required this.points});

  /// (date, Growth Score, Multibagger) oldest first.
  final List<(String, double?, double?)> points;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    LineChartBarData line(int which, Color color) => LineChartBarData(
      spots: [
        for (var i = 0; i < points.length; i++)
          if ((which == 0 ? points[i].$2 : points[i].$3) != null)
            FlSpot(i.toDouble(), which == 0 ? points[i].$2! : points[i].$3!),
      ],
      isCurved: true,
      color: color,
      barWidth: 2.5,
      dotData: FlDotData(show: points.length < 12),
    );
    String label(int i) =>
        i >= 0 && i < points.length ? points[i].$1.substring(5) : '';
    return Column(
      children: [
        SizedBox(
          height: 160,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 20, 0),
            child: LineChart(
              LineChartData(
                minY: 0,
                maxY: 100,
                borderData: FlBorderData(show: false),
                gridData: const FlGridData(show: true, drawVerticalLine: false),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(),
                  rightTitles: const AxisTitles(),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 28,
                      interval: 25,
                      getTitlesWidget: (v, _) => Text(
                        '${v.round()}',
                        style: const TextStyle(fontSize: 10),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 22,
                      interval: (points.length / 4).clamp(1, 100).toDouble(),
                      getTitlesWidget: (v, _) => Text(
                        label(v.round()),
                        style: const TextStyle(fontSize: 10),
                      ),
                    ),
                  ),
                ),
                lineBarsData: [line(0, primary), line(1, gainColor)],
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          // Wrap, not Row: on narrow phones the two labels don't fit on one line.
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 16,
            runSpacing: 4,
            children: [
              _Legend(primary, 'Growth Score'),
              const _Legend(gainColor, 'Multibagger Potential'),
            ],
          ),
        ),
      ],
    );
  }
}
