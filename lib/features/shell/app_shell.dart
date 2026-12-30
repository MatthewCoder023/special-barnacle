import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/app_tab_bar.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../analytics/analytics_screen.dart';
import '../charging/services_screen.dart';
import '../community/communities_screen.dart';
import '../home/home_screen.dart';
import '../profile/profile_screen.dart';
import '../provider/provider_home_screen.dart';
import '../route/route_screen.dart';

/// Community is the starting point for every role. Keep secondary screens
/// mounted so returning from News or Profile preserves the selected view.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static bool hasHeaderShortcuts(BuildContext context) {
    final role = context.select<AppState, PlatformRole?>((s) => s.sessionRole);
    return (role == PlatformRole.member || role == PlatformRole.guest) &&
        context.findAncestorStateOfType<_AppShellState>() != null;
  }

  /// Switches to the tab with [label] from any screen below the shell.
  /// [communityView] also picks a view inside the Community tab, for
  /// example 'Events'.
  static void goTo(
    BuildContext context,
    String label, {
    String? communityView,
  }) => context.findAncestorStateOfType<_AppShellState>()?._goTo(
    label,
    communityView,
  );

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  String _selected = _hub.label;
  String? _detail;
  String get _visible => _detail ?? _selected;

  /// Asks the Community tab to show one of its views.
  final _communityView = ValueNotifier<String?>(null);

  static const _hub = AppTab('community', 'Community');
  static const _market = AppTab('store', 'Marketplace');
  static const _analytics = AppTab('chart', 'Analytics');
  static const _route = AppTab('route', 'Route');
  static const _home = AppTab('home', 'Home');
  static const _services = AppTab('wrench', 'Services');
  static const _profile = AppTab('profile', 'Profile');

  late final _communityScreen = CommunitiesScreen(viewRequest: _communityView);

  List<(AppTab, Widget)> _tabs(PlatformRole role) => switch (role) {
    PlatformRole.provider => [
      const (AppTab('store', 'Listings'), ProviderHomeScreen()),
      const (_route, RouteScreen()),
      (_hub, _communityScreen),
      const (_services, ServicesScreen()),
      const (_profile, ProfileScreen()),
    ],
    PlatformRole.admin => [
      const (_home, HomeScreen()),
      (_hub, _communityScreen),
      const (_route, RouteScreen()),
      const (_profile, ProfileScreen()),
    ],
    _ => [
      const (_route, RouteScreen()),
      const (_market, ServicesScreen(marketplace: true)),
      (_hub, _communityScreen),
      (_analytics, AnalyticsScreen(active: _visible == _analytics.label)),
    ],
  };

  void _goTo(String label, String? communityView) {
    final role = context.read<AppState>().sessionRole;
    if (role == null) return;
    // Older shortcuts can still open the inbox without a separate module.
    if (label == 'Chats') {
      if (role != PlatformRole.member) return;
      label = _hub.label;
      communityView = 'Chats';
    }
    final consumer = role == PlatformRole.member || role == PlatformRole.guest;
    if (label == 'News') label = _home.label;
    if ((label == _home.label && role != PlatformRole.admin) ||
        (label == _profile.label && consumer)) {
      FocusScope.of(context).unfocus();
      setState(() => _detail = label);
      return;
    }
    if (consumer && label == _services.label) label = _market.label;
    if (!_tabs(role).any((t) => t.$1.label == label)) return;
    if (communityView != null) _communityView.value = communityView;
    _select(label);
  }

  void _select(String label) {
    if (label == _selected && _detail == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _selected = label;
      _detail = null;
    });
  }

  void _back() => _select(_selected);

  @override
  void dispose() {
    _communityView.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final role = context.select<AppState, PlatformRole?>((s) => s.sessionRole);
    if (role == null) return const SizedBox.shrink();
    // A change the server rejected, or a failed reload: tell the user once.
    final error = context.select<AppState, String?>((s) => s.syncError);
    if (error != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final state = context.read<AppState>();
        final message = state.syncError;
        if (message == null) return;
        state.clearSyncError();
        showToast(context, message, success: false);
      });
    }
    final consumer = role == PlatformRole.member || role == PlatformRole.guest;
    if (role == PlatformRole.admin ||
        (!consumer && _detail == _profile.label)) {
      _detail = null;
    }
    final tabs = _tabs(role);
    // Preserve a shared module across a role refresh, even if its slot moves.
    if (!tabs.any((t) => t.$1.label == _selected)) _selected = _hub.label;
    final index = tabs.indexWhere((t) => t.$1.label == _selected);
    final pages = [
      ...tabs,
      if (role != PlatformRole.admin) (_home, HomeScreen(onBack: _back)),
      if (consumer) (_profile, ProfileScreen(onBack: _back)),
    ];
    // Another screen asked for a route ("Route here"): show the Route tab,
    // which plans it.
    final routeRequest = context.select<AppState, Place?>(
      (s) => s.routeRequest,
    );
    if (routeRequest != null && _visible != _route.label) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _select(_route.label);
      });
    }
    return PopScope(
      canPop: _detail == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _detail != null) _back();
      },
      child: Scaffold(
        extendBody: true,
        body: AppBackdrop(
          child: Stack(
            children: [
              // Keep scroll positions and the live map mounted. Only the
              // selected tab can take focus, handle taps or start a Hero flight.
              for (final (tab, page) in pages)
                IgnorePointer(
                  key: ValueKey(tab.label),
                  ignoring: tab.label != _visible,
                  child: _TabFade(
                    selected: tab.label == _visible,
                    child: ExcludeSemantics(
                      excluding: tab.label != _visible,
                      child: ExcludeFocus(
                        excluding: tab.label != _visible,
                        child: HeroMode(
                          enabled: tab.label == _visible,
                          child: TickerMode(
                            enabled: tab.label == _visible,
                            child: page,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        bottomNavigationBar: AppTabBar(
          tabs: [for (final t in tabs) t.$1],
          index: index,
          onChanged: (i) => _select(tabs[i].$1.label),
        ),
      ),
    );
  }
}

/// Keep the same opacity curve in both directions so a quick reversal
/// retraces the fade. The old screen clears before the indicator settles.
class _TabFade extends StatefulWidget {
  const _TabFade({required this.selected, required this.child});

  final bool selected;
  final Widget child;

  @override
  State<_TabFade> createState() => _TabFadeState();
}

class _TabFadeState extends State<_TabFade>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.selected ? 1 : 0,
    duration: AppMotion.standard,
    reverseDuration: AppMotion.fast,
  );
  late final _opacity = _controller.drive(CurveTween(curve: AppMotion.move));
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduced(context);
    if (_reduced) _controller.value = widget.selected ? 1 : 0;
  }

  @override
  void didUpdateWidget(_TabFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected) return;
    if (_reduced) {
      _controller.value = widget.selected ? 1 : 0;
    } else if (widget.selected) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}

/// Bottom padding for tab screens so content clears the floating tab bar.
const tabBarClearance = 120.0;
