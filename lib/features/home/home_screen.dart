import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/brand.dart';
import '../../data/group_chat.dart';
import '../../state/app_state.dart';
import 'news_widgets.dart';
import 'notifications_screen.dart';
import 'search_screen.dart';

/// The active story fills Home. The toolbar and shell stay in place on swipes.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onBack});
  final VoidCallback? onBack;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _region = 0;
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final hasWorld = state.news.any((n) => !n.philippines);
    if (!hasWorld && _region != 0) {
      _region = 0;
      _page = 0;
    }
    final region = _region;
    final articles = state.news
        .where((n) => !hasWorld || n.philippines == (region == 0))
        .toList();
    // Keep the photo lead without disturbing the rest of the publisher order.
    final lead = articles.indexWhere((a) => a.imageUrl != null);
    if (lead > 0) articles.insert(0, articles.removeAt(lead));

    // A refresh can shorten the feed or remove an entire region.
    _page = articles.isEmpty ? 0 : _page.clamp(0, articles.length - 1);
    final url = articles.elementAtOrNull(_page)?.url;
    final safe = MediaQuery.paddingOf(context);
    final size = MediaQuery.sizeOf(context);
    final wide = size.width - safe.horizontal >= 620;
    final filters = hasWorld
        ? PillRow(
            labels: const ['Philippines', 'World'],
            index: region,
            padding: EdgeInsets.zero,
            onChanged: (i) {
              if (i == region) return;
              setState(() {
                _region = i;
                _page = 0;
              });
            },
          )
        : null;
    final links = [
      if (url != null) ...[
        ArticleLinkButton(url: url),
        ArticleLinkButton(url: url, open: true),
      ],
    ];
    final secondRow = !wide && (hasWorld || articles.any((a) => a.url != null));
    final top = safe.top + 60 + (secondRow ? 48 : 0);
    final header = SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 16, 0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (widget.onBack != null)
                  IconSquare(icon: 'back', label: 'Back', onTap: widget.onBack),
                Flexible(
                  fit: wide ? FlexFit.loose : FlexFit.tight,
                  child: const Align(
                    widthFactor: 1,
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: BrandLogo(size: 24),
                    ),
                  ),
                ),
                if (wide) ...[
                  const SizedBox(width: 24),
                  Expanded(flex: 3, child: filters ?? const SizedBox.shrink()),
                  ...links,
                ],
                IconSquare(
                  icon: 'search',
                  label: 'Search',
                  onTap: () => pushScreen(context, const SearchScreen()),
                ),
                const SizedBox(width: 8),
                const NotificationBell(),
              ],
            ),
            if (secondRow)
              Row(
                children: [
                  Expanded(child: filters ?? const SizedBox.shrink()),
                  ...links,
                ],
              ),
          ],
        ),
      ),
    );
    const physics = AlwaysScrollableScrollPhysics();
    final feed = articles.isEmpty
        ? ListView(
            physics: physics,
            padding: EdgeInsets.fromLTRB(20, top + 32, 20, safe.bottom + 16),
            children: [
              EmptyState(
                icon: 'document',
                title: 'No articles yet',
                message: state.isRemote ? 'Pull down to refresh.' : null,
              ),
            ],
          )
        : PageView.builder(
            scrollDirection: Axis.vertical,
            physics: physics,
            allowImplicitScrolling: true,
            itemCount: articles.length,
            onPageChanged: (index) {
              if (region == _region && _page != index) {
                setState(() => _page = index);
              }
            },
            itemBuilder: (context, index) => NewsPage(
              key: ValueKey(articles[index].id),
              article: articles[index],
              topInset: top,
            ),
          );

    return Stack(
      fit: StackFit.expand,
      children: [
        AppValueTransition(
          value: region,
          child: state.isRemote
              ? RefreshIndicator(
                  color: AppColors.tealDeep,
                  edgeOffset: top,
                  onRefresh: state.refresh,
                  child: feed,
                )
              : feed,
        ),
        // The transparent edge is part of the swipe area.
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: top + 32,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0, 0.72, 1],
                  colors: [
                    AppColors.white,
                    AppColors.white.withValues(alpha: 0.94),
                    AppColors.white.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
        ),
        Align(alignment: Alignment.topCenter, child: header),
      ],
    );
  }
}

class NotificationBell extends StatelessWidget {
  const NotificationBell({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (state.unreadCount == 0 &&
        state.groupChats.alertsEnabled &&
        !state.loading &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true)) {
      return _ChatBell(key: ValueKey(state.me.id));
    }
    return _bell(context, state.unreadCount > 0);
  }
}

Widget _bell(BuildContext context, bool unread) => Semantics(
  value: unread ? 'Unread notifications' : null,
  child: IconSquare(
    icon: 'notifications',
    label: 'Notifications',
    dot: unread,
    onTap: () => pushScreen(context, const NotificationsScreen()),
  ),
);

/// Check counts once on returning to Home, without subscribing the entire
/// shell or loading conversation previews on a news swipe.
class _ChatBell extends StatefulWidget {
  const _ChatBell({super.key});

  @override
  State<_ChatBell> createState() => _ChatBellState();
}

class _ChatBellState extends State<_ChatBell> with WidgetsBindingObserver {
  late final _chats = context.read<AppState>().groupChats;
  Future<List<GroupChatAlert>>? _alerts;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle == null || lifecycle == AppLifecycleState.resumed) {
      _alerts = _chats.alerts();
    }
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final next = _chats.alerts();
      setState(() {
        _alerts = next;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _alerts,
    builder: (context, snapshot) =>
        _bell(context, snapshot.data?.any(_chats.canShowAlert) ?? false),
  );
}
