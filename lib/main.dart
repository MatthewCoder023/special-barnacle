import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart'
    show MapboxOptions;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'core/config/mapbox_config.dart';

import 'core/theme/app_colors.dart';
import 'core/widgets/basics.dart';
import 'core/widgets/brand.dart';
import 'core/theme/app_motion.dart';
import 'core/theme/app_theme.dart';
import 'data/battery_readings.dart';
import 'data/remote/supabase_store.dart';
import 'features/auth/getting_started_screen.dart';
import 'features/auth/onboarding_screen.dart';
import 'features/shell/app_shell.dart';
import 'state/app_state.dart';
import 'state/carplay_navigation.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // With a Mapbox token the Route tab shows Mapbox maps; without one it
  // draws a schematic map. See docs/mapbox-setup.md.
  if (MapboxConfig.isConfigured) {
    MapboxOptions.setAccessToken(MapboxConfig.accessToken);
  }

  // With Supabase settings the app uses the backend; without them it runs on
  // the bundled sample data. See README.md.
  final AppState state;
  final batteries = BatteryReadings.local(
    scope: SupabaseConfig.isConfigured ? SupabaseConfig.url : 'sample',
  );
  if (SupabaseConfig.isConfigured) {
    state = AppState.remote(
      await SupabaseStore.connect(),
      batteries: batteries,
    );
    state.restoreSession();
  } else {
    state = AppState(batteries: batteries);
  }

  runApp(
    ChangeNotifierProvider.value(
      value: state,
      child: const SessionScope(child: EvyaheApp()),
    ),
  );
}

/// A session owns the entire Navigator, including pushed screens, sheets and
/// overlays. Replacing only its home page would leave private drafts mounted.
/// Keep the native navigation bridge alive across these changes.
class SessionScope extends StatefulWidget {
  const SessionScope({super.key, required this.child});
  final Widget child;

  @override
  State<SessionScope> createState() => _SessionScopeState();
}

class _SessionScopeState extends State<SessionScope> {
  CarPlayNavigation? _carPlay;

  @override
  void initState() {
    super.initState();
    if (MapboxConfig.isConfigured &&
        defaultTargetPlatform == TargetPlatform.iOS) {
      _carPlay = CarPlayNavigation(context.read<AppState>())..attach();
    }
  }

  @override
  void dispose() {
    _carPlay?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final revision = context.select<AppState, int>((s) => s.sessionRevision);
    return KeyedSubtree(key: ValueKey(revision), child: widget.child);
  }
}

class EvyaheApp extends StatelessWidget {
  const EvyaheApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'EVyahe',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      home: const AppRoot(),
    );
  }
}

/// Shows the welcome flow when signed out and the app shell when signed in.
/// The two crossfade so there is never a blank frame between them.
class AppRoot extends StatefulWidget {
  const AppRoot({super.key});

  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> with SingleTickerProviderStateMixin {
  // Share a single entrance across session restoration and onboarding.
  // No screen waits for the wordmark to finish.
  late final _intro = AnimationController(
    vsync: this,
    duration: AppMotion.slow,
  );
  late final _reveal = _intro.drive(CurveTween(curve: AppMotion.enter));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _intro.value = 1;
    } else if (_intro.isDismissed) {
      _intro.forward();
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = context.select<AppState, String?>((s) => s.currentUser?.id);
    final gettingStarted = context.select<AppState, bool>(
      (s) => s.currentUser?.showGettingStarted ?? false,
    );
    // A saved session is being restored: wait instead of flashing the
    // welcome screen.
    final restoring = context.select<AppState, bool>(
      (s) => s.loading && s.currentUser == null,
    );
    return AppValueTransition(
      value: (user, restoring, gettingStarted),
      duration: AppMotion.slow,
      child: gettingStarted
          ? const GettingStartedScreen(firstRun: true)
          : user != null
          ? const AppShell()
          : restoring
          ? _Loading(logoReveal: _reveal)
          : WelcomeScreen(logoReveal: _reveal),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({required this.logoReveal});

  final Animation<double> logoReveal;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BrandLogo(size: 30, reveal: logoReveal),
            const SizedBox(height: 28),
            const AppLoadingIndicator(
              stacked: true,
              label: 'Loading your communities',
              textStyle: TextStyle(color: AppColors.inkSoft),
            ),
          ],
        ),
      ),
    );
  }
}
