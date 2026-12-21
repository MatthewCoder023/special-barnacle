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

    // The featured story occupies the first entrance slot.
    final leading = rest.length.clamp(0, AppMotion.entranceRows - 1);
    Widget story(int index) {
      final article = rest[index];
      return Column(
        key: ValueKey(article.id),
        children: [
          if (index > 0) const Divider(),
          if (index < leading)
            FadeIn.list(
              index: index + 1,
              child: ArticleRow(article: article),
            )
          else
            ArticleRow(article: article),
        ],
      );
    }

    final list = AppSectionList(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(20, 14, 20, tabBarClearance),
      header: [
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
        AppValueTransition(
          value: _region,
          alignment: Alignment.topCenter,
          child: Column(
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
                FadeIn(
                  key: ValueKey(featured.id),
                  child: FeaturedArticleCard(article: featured),
                ),
              for (var i = 0; i < leading; i++) story(i),
            ],
          ),
        ),
      ],
      rows: SliverChildBuilderDelegate(
        (_, i) => story(leading + i),
        childCount: rest.length - leading,
      ),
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
