import 'package:flutter_test/flutter_test.dart';
import 'package:results_tracker/models/models.dart';
import 'package:results_tracker/models/portfolio.dart';

void main() {
  final d = DateTime.parse;

  test(
    'sales match the oldest shares first; open position and tax by year',
    () {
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
      expect(
        y.tax,
        100,
      ); // 20% of 500; long-term under the ₹1.25 lakh exemption
      expect(fyOf(d('2026-03-31')), 'FY26');
      expect(fyOf(d('2026-04-01')), 'FY27');
    },
  );

  test('a short-term loss offsets long-term gains', () {
    expect(const FyGains('FY27', -50000, 300000).tax, closeTo(15625, 0.01));
  });

  test('dividends count only shares held on the ex-date', () {
    final h = Holding(
      'ABC',
      [Lot(10, 100, d('2025-01-01')), Lot(10, 100, d('2025-09-01'))],
      sales: [Lot(5, 120, d('2026-02-01'))],
    );
    final v = dividendView(
      [h],
      {
        'ABC': [
          Dividend(d('2025-07-01'), 2, 'final'), // 10 held
          Dividend(d('2026-03-01'), 1, 'interim'), // 15 held
          Dividend(d('2027-01-10'), 3, 'interim'), // upcoming
        ],
      },
      d('2026-12-11'),
    );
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
    final split = [
      CorpAction(d('2025-01-15'), 'Stock Split From Rs.10/- to Rs.2/-'),
    ];
    // Split-adjusted price in Jan 2024 was about ₹100 (₹500 before the split).
    double? priceAt(DateTime _) => 100;
    final h = adjustForSplits(
      Holding('ABC', [
        Lot(10, 500, d('2024-01-01')),
        Lot(4, 120, d('2025-06-01')),
      ]),
      split,
      priceAt: priceAt,
    );
    expect(h.lots[0].quantity, 50);
    expect(h.lots[0].price, 100);
    expect(h.lots[1].quantity, 4); // bought after the split
    // Broker already reported post-split shares: left alone.
    final broker = adjustForSplits(
      Holding('ABC', [Lot(50, 100, d('2024-01-01'))]),
      split,
      priceAt: priceAt,
    );
    expect(broker.lots[0].quantity, 50);
    // No price history: nothing changed.
    expect(
      adjustForSplits(
        Holding('ABC', [Lot(10, 500, d('2024-01-01'))]),
        split,
      ).lots[0].quantity,
      10,
    );
  });

  test('performance vs an index with the same money at the same times', () {
    final weeks = [
      for (var i = 0; i < 4; i++) d('2026-01-02').add(Duration(days: 7 * i)),
    ];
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
    final r = riskView(
      hs,
      {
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
      },
      rulesPicks: {'TINY'},
    );
    expect(r.top1, 75);
    expect(r.caps['Large'], 75);
    expect(r.caps['Micro'], 25);
    expect(r.salesGrowth, 25); // 75% x 20 + 25% x 40
    expect(r.pe, closeTo(20, 0.01)); // ₹4000 value / ₹200 earnings
    expect(r.inRulesPicks, ['TINY']);
    expect(r.warnings.any((w) => w.contains('BIG is 75%')), isTrue);
  });

  test('risk stats: drawdown, beta, Sharpe; correlated pairs; projection', () {
    final weeks = [
      for (var i = 0; i < 30; i++) d('2026-01-02').add(Duration(days: 7 * i)),
    ];
    // Index up 1% a week; portfolio moves twice as much, with one -10% week.
    final ix = <double?>[1000];
    final st = <double?>[100];
    for (var i = 1; i < 30; i++) {
      final r = i == 10 ? -0.05 : 0.01;
      ix.add(ix.last! * (1 + r));
      st.add(st.last! * (1 + 2 * r));
    }
    final px = PriceHistory(
      weeks,
      {
        'A': st,
        'B': [for (final v in st) v! * 3],
      },
      {'n50': ix},
    );
    final p = performance([
      Holding('A', [Lot(10, 100, d('2026-01-01'))]),
    ], px);
    final r = riskStats(p)!;
    expect(r.beta, closeTo(2, 0.01));
    expect(r.maxDrawdown, closeTo(-10, 0.01));
    expect(r.volatility, greaterThan(0));
    final pairs = correlatedPairs(['A', 'B'], px, weeks: 20);
    expect(pairs.single.$3, closeTo(1, 0.001));
    final pr = projection(p.returns, 1000, years: 1, paths: 200)!;
    expect(pr.$1 <= pr.$2 && pr.$2 <= pr.$3, isTrue);
  });

  test('sizing: trim over 12%, cut losers 8% down, add to growing winners', () {
    final hs = [
      Holding('BIG', [Lot(10, 100)]),
      Holding('DOWN', [Lot(10, 100)]),
      Holding('WIN', [Lot(1, 100)]),
      Holding('REST', [Lot(100, 100)]),
    ];
    final a = sizingAlerts(hs, {
      'BIG': const StockMetrics(symbol: 'BIG', price: 300),
      'DOWN': const StockMetrics(symbol: 'DOWN', price: 90),
      'WIN': const StockMetrics(symbol: 'WIN', price: 150, revGrowthTtm: 30),
      'REST': const StockMetrics(symbol: 'REST', price: 100),
    });
    expect(
      a.map((x) => '${x.symbol}:${x.kind}'),
      containsAll(['REST:trim', 'BIG:trim', 'DOWN:loss', 'WIN:add']),
    );
  });

  test(
    'tax harvesting: losses to book, tax-free long-term gains, grandfathering',
    () {
      final today = d('2027-02-01');
      final hs = [
        Holding('GAIN', [Lot(100, 100, d('2025-01-01'))], sales: []),
        Holding('LOSS', [Lot(100, 500, d('2026-10-01'))]),
        Holding(
          'SOLD',
          [Lot(100, 100, d('2026-05-01'))],
          sales: [Lot(100, 600, d('2026-12-01'))],
        ),
        Holding('OLD', [Lot(10, 100, d('2017-06-01'))]),
      ];
      final plan = harvestPlan(
        hs,
        {'GAIN': 2100, 'LOSS': 300, 'OLD': 900},
        today,
        fmv2018: {'OLD': 700},
      );
      expect(plan.realisedSt, 50000); // SOLD: short-term gain this year
      expect(plan.losses.single.symbol, 'LOSS');
      expect(plan.losses.single.gain, -20000);
      expect(plan.taxSaved, closeTo(4000, 0.01)); // 20% of the ₹20k loss
      // OLD gains only from the 31 Jan 2018 price (₹700): ₹2,000, tax-free.
      final old = plan.gainsToBook.firstWhere((x) => x.symbol == 'OLD');
      expect(old.gain, 2000);
      expect(old.grandfathered, isTrue);
      expect(
        plan.gainsToBook.fold(0.0, (a, x) => a + x.gain),
        lessThanOrEqualTo(125000),
      );
      expect(plan.daysLeft, 58);
      expect(
        grandfatheredCost(100, 700, 500, d('2017-01-01')),
        500,
      ); // capped at the sale price
    },
  );

  test('buy dates: missing ones found, suggested from price history', () {
    final hs = [
      Holding('A', [Lot(10, 100), Lot(5, 150, d('2025-01-01'))]),
      Holding('B', [Lot(3, 999)]),
    ];
    final miss = undatedLots(hs);
    expect(miss.map((x) => '${x.$1}/${x.$2}'), ['A/0', 'B/0']);
    final weeks = [
      for (var i = 0; i < 4; i++) d('2026-01-02').add(Duration(days: 7 * i)),
    ];
    final px = PriceHistory(weeks, {
      'A': [101, 130, 99, 160],
      'B': [500, 510, 520, 530],
    }, const {});
    expect(
      suggestBuyDate(100, px, 'A')!.$1,
      weeks[2],
    ); // most recent close match
    expect(suggestBuyDate(999, px, 'B'), isNull); // never near: pick yourself
  });

  test('results season scorecard: beat / met / missed guidance, waiting', () {
    final hs = [
      Holding('A', [Lot(1, 100)]),
      Holding('B', [Lot(1, 100)]),
      Holding('C', [Lot(1, 100)]),
      Holding('D', [Lot(1, 100)]),
    ];
    final s = seasonScore(hs, {
      'A': const StockMetrics(
        symbol: 'A',
        period: 'Q3FY27',
        revGrowth: 30,
        profitGrowth: 40,
        guidedRevGrowth: 25,
      ),
      'B': const StockMetrics(
        symbol: 'B',
        period: 'Q3FY27',
        revGrowth: 12,
        guidedRevGrowth: 20,
      ),
      'C': const StockMetrics(
        symbol: 'C',
        period: 'Q3FY27',
        revGrowth: 24,
        profitGrowth: 10,
      ),
      'D': const StockMetrics(symbol: 'D', period: 'Q2FY27', revGrowth: 50),
    }, 'Q3FY27');
    expect(s.reported, 3);
    expect(s.counts, {'Missed': 1, 'Beat': 1, 'Strong': 1, 'Waiting': 1});
    expect(s.rows.first.$1, 'B'); // problems first
    expect(s.medianSales, 24);
  });
}
