import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/providers.dart';
import '../../widgets/common.dart';

const _concallExplainer =
    'A concall (conference call) is a call where a company\'s management '
    'explains its results or business to analysts and investors, then answers '
    'their questions. Earnings calls follow quarterly results; analyst and '
    'investor calls happen in between. Listed companies in India must file the '
    'audio and transcript with NSE/BSE.';

/// Every tool in one place, so the main screens stay simple.
const _tools = [
  (
    'Ideas',
    [
      (
        Icons.auto_awesome,
        'Multibagger Picks',
        'This month\'s list and its track record',
        '/picks',
      ),
      (
        Icons.wb_sunny_outlined,
        'Daily briefing',
        'Your stocks today and the market mood',
        '/briefing',
      ),
      (
        Icons.pie_chart_outline,
        'Sectors',
        'Tailwinds and headwinds',
        '/sectors',
      ),
      (
        Icons.compare_arrows,
        'Compare stocks',
        'Side by side',
        '/compare',
      ),
    ],
  ),
  (
    'Market',
    [
      (
        Icons.calendar_month_outlined,
        'Calendar',
        'Upcoming results and concalls',
        '/calendar',
      ),
      (
        Icons.leaderboard_outlined,
        'Results season',
        'Who beat and who missed',
        '/season',
      ),
      (
        Icons.assignment_turned_in_outlined,
        'Order wins',
        'New orders by size',
        '/orders',
      ),
      (Icons.rocket_launch_outlined, 'IPOs', 'Open and upcoming', '/ipos'),
      (
        Icons.handshake_outlined,
        'Big deals',
        'Bulk and block deals',
        '/deals',
      ),
      (
        Icons.star_outline,
        'Well-known investors',
        'What they bought and sold',
        '/superstars',
      ),
    ],
  ),
];

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(repositoryProvider);
    final push = ref.watch(firebaseEnabledProvider);
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          for (final (title, items) in _tools) ...[
            SectionHeader(title),
            Card(
              child: Column(
                children: [
                  for (final (icon, name, sub, path) in items)
                    ListTile(
                      leading: Icon(icon),
                      title: Text(name),
                      subtitle: Text(sub, style: text.bodySmall),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => context.push(path),
                    ),
                ],
              ),
            ),
          ],
          const SectionHeader('About'),
          Card(
            child: Column(
              children: [
                const ExpansionTile(
                  shape: Border(),
                  leading: Icon(Icons.help_outline),
                  title: Text('What is a concall?'),
                  childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  children: [Text(_concallExplainer)],
                ),
                ListTile(
                  leading: const Icon(Icons.storage),
                  title: Text(
                    repo.isSample ? 'Sample data (offline)' : 'Live data',
                  ),
                  subtitle: const Text(
                    'Results from NSE XBRL filings; concall summaries are '
                    'AI-generated from the transcripts.',
                  ),
                ),
                ListTile(
                  leading: Icon(
                    push ? Icons.notifications_active : Icons.notifications_off,
                  ),
                  title: Text(
                    push ? 'Push alerts on' : 'Push alerts unavailable',
                  ),
                  subtitle: const Text('Star a stock to get alerts for it.'),
                ),
                const ExpansionTile(
                  shape: Border(),
                  leading: Icon(Icons.info_outline),
                  title: Text('Disclaimer'),
                  childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                  children: [Text(disclaimerText)],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
