import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/brand.dart';
import '../../state/app_state.dart';
import '../shell/app_shell.dart';
import 'news_widgets.dart';
import 'notifications_screen.dart';
import 'search_screen.dart';

/// Home: EV news, under the EVyahe logo with search and notifications.
/// Module shortcuts were removed to keep it uncluttered; the tab bar reaches
/// every module.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  /// 0 Philippines, 1 World.
  int _region = 0;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final text = Theme.of(context).textTheme;
    final hasWorld = state.news.any((n) => !n.philippines);
    final articles = state.news
        .where((n) => !hasWorld || n.philippines == (_region == 0))
        .toList();
    // Lead with a story that has an image when there is one.
    final featured =
        articles.where((a) => a.imageUrl != null).firstOrNull ??
        articles.firstOrNull;
    final rest = [
      for (final a in articles)
        if (a != featured) a,
    ];

    final list = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, tabBarClearance),
      children: [
        Row(
          children: [
            const Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: BrandLogo(size: 25),
              ),
            ),
            IconSquare(
              icon: 'search',
              label: 'Search',
              onTap: () => pushScreen(context, const SearchScreen()),
            ),
            const SizedBox(width: 8),
            IconSquare(
              icon: 'notifications',
              label: 'Notifications',
              dot: state.unreadCount > 0,
              onTap: () => pushScreen(context, const NotificationsScreen()),
            ),
          ],
        ),
        const SizedBox(height: 22),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: Text('EV news', style: text.headlineMedium)),
            Text('Refreshed daily', style: text.bodySmall),
          ],
        ),
        if (hasWorld) ...[
          const SizedBox(height: 12),
          PillRow(
            labels: const ['Philippines', 'World'],
            index: _region,
            padding: EdgeInsets.zero,
            onChanged: (i) => setState(() => _region = i),
          ),
        ],
        const SizedBox(height: 14),
        AnimatedSwitcher(
          duration: AppMotion.of(context, AppMotion.standard),
          switchInCurve: AppMotion.enter,
          switchOutCurve: AppMotion.leave,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [...previous, ?current],
          ),
          child: Column(
            key: ValueKey(_region),
            children: [
              if (featured == null)
                EmptyState(
                  icon: 'document',
                  title: 'No articles yet',
                  message: state.isRemote
                      ? 'EV news is collected once a day. Pull down to check again.'
                      : 'News appears here once it has been collected.',
                )
              else
                FadeIn(child: FeaturedArticleCard(article: featured)),
              for (final (i, a) in rest.indexed) ...[
                if (i > 0) const Divider(),
                FadeIn(
                  index: i + 1,
                  child: ArticleRow(article: a),
                ),
              ],
            ],
          ),
        ),
      ],
    );

    return SafeArea(
      bottom: false,
      child: state.isRemote
          ? RefreshIndicator(
              color: AppColors.tealDeep,
              onRefresh: state.refresh,
              child: list,
            )
          : list,
    );
  }
}
