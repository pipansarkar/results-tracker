import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../holdings/holdings_screen.dart';
import '../watchlist/watchlist_screen.dart';
import 'portfolio_tabs.dart';

/// Portfolio: your holdings, how they're tracking (growth vs guidance),
/// performance vs the index, P&L and tax, risk & mix, and your watchlists.
class PortfolioScreen extends ConsumerWidget {
  const PortfolioScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Open on Holdings, unless you only use watchlists so far.
    final hasHoldings = ref.watch(holdingsProvider).isNotEmpty;
    final hasWatch = ref.watch(watchlistProvider).isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: 6,
      initialIndex: !hasHoldings && hasWatch ? 5 : 0,
      child: Scaffold(
        body: Column(
          children: [
            Material(
              color: scheme.surface,
              child: SafeArea(
                bottom: false,
                child: const TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [
                    Tab(text: 'Holdings'),
                    Tab(text: 'Tracking'),
                    Tab(text: 'Performance'),
                    Tab(text: 'P&L'),
                    Tab(text: 'Risk'),
                    Tab(text: 'Watchlist'),
                  ],
                ),
              ),
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: const TabBarView(
                  children: [
                    HoldingsScreen(),
                    TrackingTab(),
                    PerformanceTab(),
                    PnlTab(),
                    RiskTab(),
                    WatchlistScreen(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
