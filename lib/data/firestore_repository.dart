import 'dart:convert';
import 'dart:io' show zlib;

import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/models.dart';
import '../models/portfolio.dart';
import 'repository.dart';

class FirestoreRepository implements Repository {
  FirestoreRepository([FirebaseFirestore? db])
    : _db = db ?? FirebaseFirestore.instance;

  final FirebaseFirestore _db;

  @override
  bool get isSample => false;

  @override
  Future<List<CompanyLite>> allCompanies() async {
    final doc = await _db.collection('meta').doc('companies').get();
    final list = (doc.data()?['items'] as List?) ?? [];
    return list
        .map((e) => CompanyLite.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList()
      ..sort((a, b) => a.name.compareTo(b.name));
  }

  @override
  Stream<List<FeedItem>> todayFeed() =>
      _db.collection('feed').doc('today').snapshots().map((s) {
        final data = s.data();
        if (data == null) return <FeedItem>[];
        // The pipeline resets the doc each day; ignore a stale one.
        if (data['date'] != dateId(DateTime.now())) return <FeedItem>[];
        return ((data['items'] as List?) ?? [])
            .map((e) => FeedItem.fromMap(Map<String, dynamic>.from(e as Map)))
            .toList()
          ..sort(
            (a, b) => (b.announcedAt ?? DateTime(0)).compareTo(
              a.announcedAt ?? DateTime(0),
            ),
          );
      });

  @override
  Future<List<CalendarDay>> calendar(DateTime from, DateTime to) async {
    final snap = await _db
        .collection('calendar')
        .orderBy(FieldPath.documentId)
        .startAt([weekId(from)])
        .endAt([weekId(to)])
        .get();
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(to.year, to.month, to.day, 23, 59);
    final events = snap.docs
        .expand((d) => (d.data()['events'] as List? ?? []))
        .map((e) => CalendarEvent.fromMap(Map<String, dynamic>.from(e as Map)))
        .where((e) => !e.date.isBefore(start) && !e.date.isAfter(end));
    return CalendarDay.group(events);
  }

  @override
  Stream<Company?> company(String symbol) =>
      _db.collection('companies').doc(symbol).snapshots().map((s) {
        final data = s.data();
        return data == null ? null : Company.fromMap(data);
      });

  @override
  Future<List<Concall>> concalls(String symbol) async {
    final snap = await _db
        .collection('companies')
        .doc(symbol)
        .collection('concalls')
        .orderBy('date', descending: true)
        .limit(12)
        .get();
    return snap.docs.map((d) => Concall.fromMap(d.data())).toList();
  }

  @override
  Future<List<GuidanceItem>> guidance(String symbol) async {
    final snap = await _db
        .collection('companies')
        .doc(symbol)
        .collection('guidance')
        .limit(80)
        .get();
    return snap.docs
        .map((d) => d.data())
        .where((data) => data['status'] != 'superseded')
        .map(GuidanceItem.fromMap)
        .toList();
  }

  @override
  Future<List<NewsItem>> filings(String symbol) async {
    final doc = await _db.collection('news').doc(symbol).get();
    return ((doc.data()?['items'] as List?) ?? [])
        .map((e) => NewsItem.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }

  @override
  Future<List<StockMetrics>> screener() async {
    final snap = await _db.collection('screener').get();
    return [
      // Read each document once: data() copies the whole document.
      for (final data in snap.docs.map((d) => d.data()))
        for (final e in (data['items'] as List? ?? []))
          StockMetrics.fromMap(
            Map<String, dynamic>.from(e as Map),
            asOf: data['asOf'] as String?,
          ),
    ];
  }

  @override
  Future<List<ActivityItem>> activity(String symbol) async {
    final doc = await _db.collection('activity').doc(symbol).get();
    return [
      for (final e in (doc.data()?['items'] as List? ?? []))
        ActivityItem.fromMap(Map<String, dynamic>.from(e as Map)),
    ]..sort((a, b) => b.date.compareTo(a.date));
  }

  @override
  Future<List<MarketDeal>> marketDeals() async {
    final doc = await _db.collection('deals').doc('latest').get();
    return [
      for (final e in (doc.data()?['items'] as List? ?? []))
        MarketDeal.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
  }

  @override
  Future<Season?> season() async {
    final doc = await _db.collection('meta').doc('season').get();
    final data = doc.data();
    return data == null ? null : Season.fromMap(data);
  }

  @override
  Future<List<OrderWin>> orders() async {
    final doc = await _db.collection('orders').doc('latest').get();
    return [
      for (final e in (doc.data()?['items'] as List? ?? []))
        OrderWin.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
  }

  @override
  Future<PicksBoard> picks() async {
    final col = _db.collection('picks');
    final summary = (await col.doc('summary').get()).data();
    final history = [
      for (final e in (summary?['months'] as List? ?? []))
        PickMonth.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
    // This month's list, else last month's (before the first run of a month).
    final now = DateTime.now();
    Map<String, dynamic>? doc, ml;
    for (final d in [now, DateTime(now.year, now.month - 1)]) {
      final id = '${d.year}-${d.month.toString().padLeft(2, '0')}';
      doc ??= (await col.doc(id).get()).data();
      ml ??= (await col.doc('$id-ml').get()).data();
      if (doc != null && ml != null) break;
    }
    final bt = (await _db.collection('meta').doc('backtest').get()).data();
    return PicksBoard(
      backtest: [
        for (final e in (bt?['years'] as List? ?? []))
          BacktestYear.fromMap(Map<String, dynamic>.from(e as Map)),
      ],
      weights: {
        for (final e in ((summary?['weights'] as Map?) ?? const {}).entries)
          e.key.toString(): (e.value as num).toDouble(),
      },
      date: doc?['date'] as String?,
      current: [
        for (final e in (doc?['items'] as List? ?? []))
          Pick.fromMap(Map<String, dynamic>.from(e as Map)),
      ],
      history: history,
      mlDate: ml?['date'] as String?,
      ml: [
        for (final e in (ml?['items'] as List? ?? []))
          Pick.fromMap(Map<String, dynamic>.from(e as Map)),
      ],
    );
  }

  @override
  Future<PriceHistory> priceHistory(Set<String> symbols) async {
    final meta = _db.collection('meta');
    final ix = (await meta.doc('indices').get()).data();
    // Same rule as the pipeline (Pipeline.px_chunk): sum of char codes % 8.
    final chunks = {
      for (final s in symbols) s.codeUnits.fold(0, (a, c) => a + c) % 8,
    };
    final stocks = <String, List<double?>>{};
    List<DateTime> weeks = const [];
    for (final k in chunks) {
      final d = (await meta.doc('pxw$k').get()).data();
      if (d == null) continue;
      weeks = [for (final w in d['weeks'] as List) DateTime.parse(w as String)];
      final data =
          jsonDecode(
                utf8.decode(zlib.decode(base64Decode(d['blob'] as String))),
              )
              as Map<String, dynamic>;
      for (final s in symbols) {
        final col = data[s] as List?;
        if (col != null) {
          stocks[s] = [
            for (final v in col) (v as num) > 0 ? v.toDouble() : null,
          ];
        }
      }
    }
    if (weeks.isEmpty) return PriceHistory.empty;
    // Indices on the same weeks: last close on or before each week.
    final indices = <String, List<double?>>{};
    if (ix != null) {
      final iw = [
        for (final w in ix['weeks'] as List) DateTime.parse(w as String),
      ];
      for (final k in const ['n50', 'sc250', 'mc250', 'n500']) {
        final vals = ix[k] as List? ?? const [];
        indices[k] = [
          for (final w in weeks)
            () {
              double? v;
              for (var i = 0; i < iw.length && i < vals.length; i++) {
                if (iw[i].isAfter(w.add(const Duration(days: 3)))) break;
                if (vals[i] != null) v = (vals[i] as num).toDouble();
              }
              return v;
            }(),
        ];
      }
    }
    return PriceHistory(weeks, stocks, indices);
  }

  @override
  Future<Map<String, double>> fmv2018() async {
    final d = (await _db.collection('meta').doc('fmv2018').get()).data();
    return {
      for (final e in ((d?['high'] as Map?) ?? const {}).entries)
        e.key as String: (e.value as num).toDouble(),
    };
  }

  @override
  Future<List<MoversDay>> movers() async => MoversDay.listFrom(
    (await _db.collection('meta').doc('movers').get()).data(),
  );

  @override
  Future<MarketMood?> marketMood() async => MarketMood.fromMap(
    (await _db.collection('meta').doc('market').get()).data(),
  );

  @override
  Future<List<Superstar>> superstars() async {
    final doc = await _db.collection('meta').doc('superstars').get();
    return [
      for (final e in (doc.data()?['investors'] as List? ?? []))
        Superstar.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
  }

  @override
  Future<List<SectorInfo>> sectors() async {
    final doc = await _db.collection('meta').doc('sectors').get();
    return [
      for (final e in (doc.data()?['items'] as List? ?? []))
        SectorInfo.fromMap(Map<String, dynamic>.from(e as Map)),
    ];
  }

  @override
  Future<TrackerBoard> tracker() async {
    final doc = await _db.collection('meta').doc('tracker').get();
    return TrackerBoard.fromMap(doc.data());
  }

  @override
  Future<IpoBoard> ipos() async {
    final doc = await _db.collection('meta').doc('ipos').get();
    final data = doc.data();
    return data == null ? const IpoBoard() : IpoBoard.fromMap(data);
  }

  @override
  Future<String?> saveScreen(
    String name,
    Map<String, List<double?>> filters, {
    String? sector,
    bool n500 = false,
    List<String> caps = const [],
  }) async {
    final ref = await _db.collection('screens').add({
      'name': name,
      'filters': filters,
      'sector': sector,
      'n500': n500,
      'caps': caps,
      'createdAt': DateTime.now().toIso8601String(),
    });
    return ref.id;
  }
}
