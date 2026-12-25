import '../models/models.dart';
import '../models/portfolio.dart';

/// Read-only data source for the app. Two implementations:
/// [SeedRepository] (offline sample data) and [FirestoreRepository].
///
/// Methods are shaped so each screen costs ~1 Firestore read, to stay
/// inside the free Spark plan quota.
abstract class Repository {
  bool get isSample;

  /// All tracked companies (one doc: meta/companies).
  Future<List<CompanyLite>> allCompanies();

  /// Results announced today (one doc: feed/today).
  Stream<List<FeedItem>> todayFeed();

  /// Calendar days between [from] and [to] inclusive (one doc per week),
  /// covering both past and upcoming events.
  Future<List<CalendarDay>> calendar(DateTime from, DateTime to);

  /// Company with quarterly history (one doc).
  Stream<Company?> company(String symbol);

  /// Concall summaries, newest first.
  Future<List<Concall>> concalls(String symbol);

  /// Guidance statements tracked against actuals.
  Future<List<GuidanceItem>> guidance(String symbol);

  /// The company's latest NSE announcements, newest first (one doc).
  Future<List<NewsItem>> filings(String symbol);

  /// Ratios for every stock (a few screener/{n} docs).
  Future<List<StockMetrics>> screener();

  /// Deals, ownership changes and red flags for one company (one doc).
  Future<List<ActivityItem>> activity(String symbol);

  /// Market-wide deals of the last few days (one doc).
  Future<List<MarketDeal>> marketDeals();

  /// Results-season scoreboard (one doc), or null before the season starts.
  Future<Season?> season();

  /// Order wins across the market, last ~30 days (one doc).
  Future<List<OrderWin>> orders();

  /// IPOs: open, upcoming, recently listed (one doc).
  Future<IpoBoard> ipos();

  /// Multibagger Potential picks: this month's list + track record (2 docs).
  Future<PicksBoard> picks();

  /// Sector Potential for every sector (one doc).
  Future<List<SectorInfo>> sectors();

  /// Sector Tracker: peers, sector numbers, guidance vs delivery (one doc).
  Future<TrackerBoard> tracker();

  /// Weekly split-adjusted prices of [symbols] and index closes, 3 years
  /// (meta/indices + the few meta/pxw docs holding those stocks).
  Future<PriceHistory> priceHistory(Set<String> symbols);

  /// Each stock's highest price on 31 Jan 2018 in today's shares (one doc),
  /// for the tax grandfathering rule.
  Future<Map<String, double>> fmv2018();

  /// The last few trading days' biggest gainers and losers with reasons (one doc).
  Future<List<MoversDay>> movers();

  /// Market mood: breadth and trend across all stocks (one doc).
  Future<MarketMood?> marketMood();

  /// Well-known investors' bulk / block deals (one doc).
  Future<List<Superstar>> superstars();

  /// Saves a screen so the pipeline can alert on new qualifiers. Returns its id.
  Future<String?> saveScreen(
    String name,
    Map<String, List<double?>> filters, {
    String? sector,
    bool n500 = false,
    List<String> caps = const [],
  });
}

String dateId(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Calendar docs are one per week, keyed by that week's Monday.
String weekId(DateTime d) => dateId(
  DateTime(d.year, d.month, d.day).subtract(Duration(days: d.weekday - 1)),
);
