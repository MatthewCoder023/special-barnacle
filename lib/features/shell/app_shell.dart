import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/app_tab_bar.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../admin/admin_screen.dart';
import '../charging/services_screen.dart';
import '../community/communities_screen.dart';
import '../home/home_screen.dart';
import '../profile/profile_screen.dart';
import '../provider/provider_home_screen.dart';
import '../route/route_screen.dart';

/// Bottom-tab shell. Home is always the middle tab and the one shown first.
/// The other tabs depend on the signed-in role:
///
/// - Member, leader, guest: Community, Route, Home, Services, Profile
/// - Service provider: Listings, Route, Home, Services, Profile
/// - Platform administrator: Admin, Community, Home, Route, Profile
///
/// Events have no tab of their own: they live inside Community.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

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
  static const _homeIndex = 2;
  int _index = _homeIndex;

  /// Asks the Community tab to show one of its views.
  final _communityView = ValueNotifier<String?>(null);

  static const _community = AppTab('community', 'Community');
  static const _route = AppTab('route', 'Route');
  static const _home = AppTab('home', 'Home', prominent: true);
  static const _services = AppTab('wrench', 'Services');
  static const _profile = AppTab('profile', 'Profile');

  late final _communityScreen = CommunitiesScreen(viewRequest: _communityView);

  List<(AppTab, Widget)> _tabs(PlatformRole role) => switch (role) {
    PlatformRole.provider => const [
      (AppTab('store', 'Listings'), ProviderHomeScreen()),
      (_route, RouteScreen()),
      (_home, HomeScreen()),
      (_services, ServicesScreen()),
      (_profile, ProfileScreen()),
    ],
    PlatformRole.admin => [
      const (AppTab('shield', 'Admin'), AdminScreen()),
      (_community, _communityScreen),
      const (_home, HomeScreen()),
      const (_route, RouteScreen()),
      const (_profile, ProfileScreen()),
    ],
    _ => [
      (_community, _communityScreen),
      const (_route, RouteScreen()),
      const (_home, HomeScreen()),
      const (_services, ServicesScreen()),
      const (_profile, ProfileScreen()),
    ],
  };

  void _goTo(String label, String? communityView) {
    final role = context.read<AppState>().me.role;
    final i = _tabs(role).indexWhere((t) => t.$1.label == label);
    if (i < 0) return;
    if (communityView != null) _communityView.value = communityView;
    _select(i);
  }

  void _select(int index) {
    if (index == _index) return;
    setState(() => _index = index);
  }

  @override
  void dispose() {
    _communityView.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final role = context.select<AppState, PlatformRole>((s) => s.me.role);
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
    final tabs = _tabs(role);
    // Another screen asked for a route ("Route here"): show the Route tab,
    // which plans it.
    final routeRequest = context.select<AppState, Place?>(
      (s) => s.routeRequest,
    );
    final routeTab = tabs.indexWhere((t) => t.$1.label == _route.label);
    if (routeRequest != null && routeTab >= 0 && _index != routeTab) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _select(routeTab);
      });
    }
    return Scaffold(
      extendBody: true,
      body: AppBackdrop(
        child: Stack(
          children: [
            // Keep scroll positions and the live map mounted. Only the
            // selected tab can take focus, handle taps or start a Hero flight.
            for (var i = 0; i < tabs.length; i++)
              IgnorePointer(
                key: ValueKey(tabs[i].$1.label),
                ignoring: i != _index,
                child: _TabFade(
                  selected: i == _index,
                  child: ExcludeSemantics(
                    excluding: i != _index,
                    child: ExcludeFocus(
                      excluding: i != _index,
                      child: HeroMode(
                        enabled: i == _index,
                        child: TickerMode(
                          enabled: i == _index,
                          child: tabs[i].$2,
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
        index: _index,
        onChanged: _select,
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
