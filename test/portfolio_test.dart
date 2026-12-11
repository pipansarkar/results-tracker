import 'package:flutter_test/flutter_test.dart';
import 'package:results_tracker/models/models.dart';
import 'package:results_tracker/models/portfolio.dart';

void main() {
  final d = DateTime.parse;

  test('sales match the oldest shares first; open position and tax by year', () {
    final h = Holding(
      'ABC',
      [Lot(10, 100, d('2024-01-10')), Lot(10, 200, d('2025-06-01'))],
      sales: [Lot(15, 300, d('2025-08-01'))],
    );
    final (open, sold) = fifo(h);
    expect(open.single.quantity, 5); // 5 left of the second lot
    expect(open.single.price, 200);
    expect(h.quantity, 5);
    expect(h.invested, 1000);
    expect(sold.length, 2);
    expect(sold[0].gain, 2000); // 10 x (300-100), held > 12 months
    expect(sold[0].longTerm, isTrue);
    expect(sold[1].gain, 500); // 5 x (300-200), 2 months
    expect(sold[1].longTerm, isFalse);
    final y = gainsByYear([h]).single;
    expect(y.fy, 'FY26');
    expect(y.ltcg, 2000);
    expect(y.stcg, 500);
    expect(y.tax, 100); // 20% of 500; long-term under the ₹1.25 lakh exemption
    expect(fyOf(d('2026-03-31')), 'FY26');
    expect(fyOf(d('2026-04-01')), 'FY27');
  });

  test('a short-term loss offsets long-term gains', () {
    expect(const FyGains('FY27', -50000, 300000).tax, closeTo(15625, 0.01));
  });

  test('dividends count only shares held on the ex-date', () {
    final h = Holding(
      'ABC',
      [Lot(10, 100, d('2025-01-01')), Lot(10, 100, d('2025-09-01'))],
      sales: [Lot(5, 120, d('2026-02-01'))],
    );
    final v = dividendView([h], {
      'ABC': [
        Dividend(d('2025-07-01'), 2, 'final'), // 10 held
        Dividend(d('2026-03-01'), 1, 'interim'), // 15 held
        Dividend(d('2027-01-10'), 3, 'interim'), // upcoming
      ],
    }, d('2026-12-11'));
    expect(v.received, 35);
    expect(v.byFy['FY26'], 35);
    expect(v.upcoming.single.$4, 45); // 15 x ₹3
  });

  test('splits and bonuses restate older lots in today\'s shares', () {
    expect(
      splitFactor(
        'Face Value Split (Sub-Division) - From Rs 10/- Per Share To Rs 2/- Per Share',
      ),
      5,
    );
    expect(splitFactor('Bonus 1:1'), 2);
    expect(splitFactor('Bonus issue 2:1'), 3);
    expect(splitFactor('Dividend - Rs 5 Per Share'), 1);
    final h = adjustForSplits(
      Holding('ABC', [Lot(10, 500, d('2024-01-01')), Lot(4, 120, d('2025-06-01'))]),
      [CorpAction(d('2025-01-15'), 'Stock Split From Rs.10/- to Rs.2/-')],
    );
    expect(h.lots[0].quantity, 50);
    expect(h.lots[0].price, 100);
    expect(h.lots[1].quantity, 4); // bought after the split
  });

  test('performance vs an index with the same money at the same times', () {
    final weeks = [for (var i = 0; i < 4; i++) d('2026-01-02').add(Duration(days: 7 * i))];
    final px = PriceHistory(
      weeks,
      {
        'ABC': [100, 110, 121, 121],
      },
      {
        'n50': [1000, 1000, 1100, 1100],
      },
    );
    final h = Holding('ABC', [Lot(10, 100, d('2026-01-01'))]);
    final p = performance([h], px);
    expect(p.value.last, 1210);
    expect(p.bench['n50']!.last, closeTo(1100, 0.01)); // ₹1000 into the index
    expect(p.twr, closeTo(21, 0.01));
    expect(p.benchTwr['n50'], closeTo(10, 0.01));
  });

  test('risk: concentration, size buckets, weighted growth and P/E', () {
    final hs = [
      Holding('BIG', [Lot(10, 100)]),
      Holding('TINY', [Lot(10, 100)]),
    ];
    final r = riskView(hs, {
      'BIG': const StockMetrics(
        symbol: 'BIG',
        price: 300,
        marketCap: 200000,
        pe: 30,
        revGrowthTtm: 20,
      ),
      'TINY': const StockMetrics(
        symbol: 'TINY',
        price: 100,
        marketCap: 800,
        pe: 10,
        revGrowthTtm: 40,
      ),
    }, rulesPicks: {'TINY'});
    expect(r.top1, 75);
    expect(r.caps['Large'], 75);
    expect(r.caps['Micro'], 25);
    expect(r.salesGrowth, 25); // 75% x 20 + 25% x 40
    expect(r.pe, closeTo(20, 0.01)); // ₹4000 value / ₹200 earnings
    expect(r.inRulesPicks, ['TINY']);
    expect(r.warnings.any((w) => w.contains('BIG is 75%')), isTrue);
  });
}
