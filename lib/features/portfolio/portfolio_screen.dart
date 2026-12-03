import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../holdings/holdings_screen.dart';
import '../watchlist/watchlist_screen.dart';

/// Portfolio tab: the stocks you own (Holdings) and the ones you follow
/// (Watchlist), side by side.
class PortfolioScreen extends ConsumerWidget {
  const PortfolioScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Open on Holdings, unless you only use watchlists so far.
    final hasHoldings = ref.watch(holdingsProvider).isNotEmpty;
    final hasWatch = ref.watch(watchlistProvider).isNotEmpty;
    final scheme = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: 2,
      initialIndex: !hasHoldings && hasWatch ? 1 : 0,
      child: Scaffold(
        body: Column(
          children: [
            Material(
              color: scheme.surface,
              child: SafeArea(
                bottom: false,
                child: TabBar(
                  tabs: const [
                    Tab(
                      icon: Icon(Icons.account_balance_wallet_outlined),
                      text: 'Holdings',
                    ),
                    Tab(icon: Icon(Icons.star_outline), text: 'Watchlist'),
                  ],
                ),
              ),
            ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: const TabBarView(
                  children: [HoldingsScreen(), WatchlistScreen()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
