import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/home_widget_sync.dart';
import 'core/theme.dart';
import 'data/providers.dart';
import 'features/movers/movers_screen.dart';
import 'features/briefing/briefing_screen.dart';
import 'features/calendar/calendar_screen.dart';
import 'features/company/company_screen.dart';
import 'features/compare/compare_screen.dart';
import 'features/concall/concall_screen.dart';
import 'features/deals/deals_screen.dart';
import 'features/ipo/ipo_screen.dart';
import 'features/orders/orders_screen.dart';
import 'features/holdings/holdings_screen.dart';
import 'features/picks/picks_screen.dart';
import 'features/sectors/sectors_screen.dart';
import 'features/superstars/superstars_screen.dart';
import 'features/weekly/weekly_screen.dart';
import 'features/screener/screener_screen.dart';
import 'features/search/search_screen.dart';
import 'features/season/season_screen.dart';
import 'features/settings/settings_screen.dart';
import 'features/today/today_screen.dart';
import 'features/tracker/tracker_screen.dart';
import 'features/portfolio/portfolio_screen.dart';

GoRouter buildRouter() => GoRouter(
  initialLocation: '/today',
  routes: [
    StatefulShellRoute.indexedStack(
      builder: (context, state, shell) => _Shell(shell),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(path: '/today', builder: (_, _) => const TodayScreen()),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(path: '/tracker', builder: (_, _) => const TrackerScreen()),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/screener',
              builder: (_, _) => const ScreenerScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/watchlist',
              builder: (_, _) => const PortfolioScreen(),
            ),
          ],
        ),
        StatefulShellBranch(
          routes: [
            GoRoute(path: '/more', builder: (_, _) => const SettingsScreen()),
          ],
        ),
      ],
    ),
    GoRoute(
      path: '/search',
      builder: (_, s) =>
          SearchScreen(pick: s.uri.queryParameters['pick'] == '1'),
    ),
    GoRoute(path: '/season', builder: (_, _) => const SeasonScreen()),
    GoRoute(path: '/deals', builder: (_, _) => const DealsScreen()),
    GoRoute(path: '/orders', builder: (_, _) => const OrdersScreen()),
    GoRoute(path: '/picks', builder: (_, _) => const PicksScreen()),
    GoRoute(path: '/briefing', builder: (_, _) => const BriefingScreen()),
    GoRoute(path: '/movers', builder: (_, _) => const MoversScreen()),
    GoRoute(path: '/holdings', builder: (_, _) => const HoldingsScreen()),
    GoRoute(path: '/sectors', builder: (_, _) => const SectorsScreen()),
    GoRoute(path: '/calendar', builder: (_, _) => const CalendarScreen()),
    GoRoute(
      path: '/tracker-auto',
      builder: (_, _) => const AutoSectorsScreen(),
    ),
    GoRoute(
      path: '/tracker/:id',
      builder: (_, s) => TrackerThemeScreen(id: s.pathParameters['id']!),
    ),
    GoRoute(path: '/superstars', builder: (_, _) => const SuperstarsScreen()),
    GoRoute(path: '/ipos', builder: (_, _) => const IpoScreen()),
    GoRoute(
      path: '/ipo/:symbol',
      builder: (_, s) => IpoDetailScreen(symbol: s.pathParameters['symbol']!),
    ),
    GoRoute(
      path: '/weekly',
      builder: (_, s) =>
          WeeklyScreen(list: s.uri.queryParameters['list'] ?? ''),
    ),
    GoRoute(
      path: '/compare',
      builder: (_, s) => CompareScreen(
        initial: (s.uri.queryParameters['s'] ?? '')
            .split(',')
            .where((x) => x.isNotEmpty)
            .toList(),
      ),
    ),
    GoRoute(
      path: '/company/:symbol',
      builder: (_, s) => CompanyScreen(symbol: s.pathParameters['symbol']!),
      routes: [
        GoRoute(
          path: 'concall/:period',
          builder: (_, s) => ConcallScreen(
            symbol: s.pathParameters['symbol']!,
            period: s.pathParameters['period']!,
          ),
        ),
      ],
    ),
  ],
);

class _Shell extends StatelessWidget {
  const _Shell(this.shell);
  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: shell,
    bottomNavigationBar: NavigationBar(
      selectedIndex: shell.currentIndex,
      onDestinationSelected: (i) =>
          shell.goBranch(i, initialLocation: i == shell.currentIndex),
      destinations: [
        NavigationDestination(
          icon: Icon(Icons.today_outlined),
          selectedIcon: Icon(Icons.today),
          label: 'Today',
        ),
        NavigationDestination(
          icon: Icon(Icons.table_chart_outlined),
          selectedIcon: Icon(Icons.table_chart),
          label: 'Tracker',
        ),
        NavigationDestination(
          icon: Icon(Icons.filter_alt_outlined),
          selectedIcon: Icon(Icons.filter_alt),
          label: 'Screener',
        ),
        NavigationDestination(
          icon: Icon(Icons.account_balance_wallet_outlined),
          selectedIcon: Icon(Icons.account_balance_wallet),
          label: 'Portfolio',
        ),
        NavigationDestination(icon: Icon(Icons.more_horiz), label: 'More'),
      ],
    ),
  );
}

class ResultsTrackerApp extends ConsumerStatefulWidget {
  const ResultsTrackerApp({super.key});

  @override
  ConsumerState<ResultsTrackerApp> createState() => _ResultsTrackerAppState();
}

class _ResultsTrackerAppState extends ConsumerState<ResultsTrackerApp> {
  late final _router = buildRouter();

  void _syncWidget() {
    syncHomeWidget(
      today: ref.read(todayFeedProvider).value ?? const [],
      calendar: ref.read(calendarProvider).value ?? const [],
      watchlist: ref.read(watchlistProvider),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Keep the Android home-screen widget fresh.
    ref.listen(todayFeedProvider, (_, _) => _syncWidget());
    ref.listen(calendarProvider, (_, _) => _syncWidget());
    ref.listen(watchlistProvider, (_, _) => _syncWidget());
    return MaterialApp.router(
      title: 'Quarterly Results & Concall Tracker',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      routerConfig: _router,
    );
  }
}
