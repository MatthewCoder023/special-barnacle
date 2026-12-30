import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/brand.dart';
import '../../core/widgets/glass.dart';
import '../../data/seed_data.dart';
import '../../domain/charging_rules.dart';
import '../../state/app_state.dart';
import '../shared/shared_widgets.dart';
import 'auth_screen.dart';
import 'welcome_screen.dart';

/// First-run onboarding: three slides, each with something to try, then
/// straight into sign-up. The slides use illustrative sample content.
class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key, this.logoReveal, this.replay = false});

  /// A signed-in replay returns to the guide without opening authentication.
  final bool replay;

  final Animation<double>? logoReveal;

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  final _pages = PageController();
  int _page = 0;
  static const _count = 3;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  bool _opening = false;

  Future<void> _continue({bool signIn = false}) async {
    if (_opening) return;
    _opening = true;
    if (widget.replay) {
      Navigator.of(context).pop();
      return;
    }
    final remote = context.read<AppState>().isRemote;
    await pushScreen(
      context,
      remote ? AuthScreen(startWithSignIn: signIn) : const SignInScreen(),
    );
    _opening = false;
  }

  void _next() {
    if (_page == _count - 1) {
      _continue();
      return;
    }
    if (AppMotion.reduced(context)) {
      _pages.jumpToPage(_page + 1);
    } else {
      _pages.nextPage(duration: AppMotion.slow, curve: AppMotion.move);
    }
  }

  @override
  Widget build(BuildContext context) {
    final remote = context.read<AppState>().isRemote;
    final last = _page == _count - 1;
    final compact = MediaQuery.sizeOf(context).height < 540;
    return Scaffold(
      body: AppBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(24, compact ? 0 : 14, 16, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: BrandLogo(size: 21, reveal: widget.logoReveal),
                        ),
                      ),
                    ),
                    ExcludeFocus(
                      excluding: last,
                      child: ExcludeSemantics(
                        excluding: last,
                        child: AnimatedOpacity(
                          opacity: last ? 0 : 1,
                          duration: AppMotion.of(context, AppMotion.fast),
                          child: IgnorePointer(
                            ignoring: last,
                            child: AppButton(
                              label: widget.replay ? 'Close' : 'Skip',
                              kind: AppButtonKind.ghost,
                              small: true,
                              onTap: _continue,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: PageView(
                  controller: _pages,
                  onPageChanged: (i) => setState(() => _page = i),
                  children: [
                    _Slide(
                      controller: _pages,
                      index: 0,
                      demo: const _CommunityDemo(),
                      title: 'Find your',
                      accent: 'people.',
                      body: 'Try joining this sample group. In Community, find owners by model, location or interest.',
                    ),
                    _Slide(
                      controller: _pages,
                      index: 1,
                      demo: const _EventDemo(),
                      title: 'Drive',
                      accent: 'together.',
                      body: 'Tap RSVP to preview a group trip and see how much battery you might have on arrival.',
                    ),
                    _Slide(
                      controller: _pages,
                      index: 2,
                      demo: const _RangeDemo(),
                      title: 'Know before',
                      accent: 'you go.',
                      body: 'Drag the battery slider to see which round trips are in range for this sample EV.',
                    ),
                  ],
                ),
              ),
              Semantics(
                liveRegion: true,
                label: 'Demo ${_page + 1} of $_count',
                child: _PageIndicator(
                  controller: _pages,
                  page: _page,
                  count: _count,
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  24,
                  compact ? 8 : 20,
                  24,
                  compact ? 4 : 16,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: Column(
                    children: [
                      AppButton(
                        label: last
                            ? (widget.replay ? 'Done' : 'Get started')
                            : 'Next',
                        fitLabel: true,
                        icon: last ? null : 'arrow',
                        expand: true,
                        onTap: _next,
                      ),
                      if (!widget.replay) ...[
                        const SizedBox(height: 4),
                        AppButton(
                          label: remote ? 'Sign in' : 'Use a sample account',
                          fitLabel: true,
                          kind: AppButtonKind.ghost,
                          small: true,
                          onTap: () => _continue(signIn: true),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Use the same scroll position as the slides, including during a reversal.
/// The two neighboring dots share the extra width of the active pill.
class _PageIndicator extends StatelessWidget {
  const _PageIndicator({
    required this.controller,
    required this.page,
    required this.count,
  });

  final PageController controller;
  final int page;
  final int count;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) return _dots(page.toDouble());
    return ListenableBuilder(
      listenable: controller,
      builder: (_, _) {
        final position =
            controller.hasClients && controller.position.haveDimensions
            ? controller.page ?? page.toDouble()
            : page.toDouble();
        return _dots(position.clamp(0.0, count - 1.0));
      },
    );
  }

  Widget _dots(double position) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      for (var i = 0; i < count; i++)
        _dot(1 - (position - i).abs().clamp(0.0, 1.0)),
    ],
  );

  Widget _dot(double weight) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 3),
    width: 8 + 16 * weight,
    height: 8,
    decoration: BoxDecoration(
      color: Color.lerp(AppColors.cyan, AppColors.teal, weight),
      borderRadius: BorderRadius.circular(4),
    ),
  );
}

class _Slide extends StatelessWidget {
  const _Slide({
    required this.controller,
    required this.index,
    required this.demo,
    required this.title,
    required this.accent,
    required this.body,
  });

  final PageController controller;
  final int index;
  final Widget demo;
  final String title;
  final String accent;
  final String body;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final preview = AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final page = controller.hasClients && controller.position.haveDimensions
            ? controller.page ?? index.toDouble()
            : index.toDouble();
        final shift = AppMotion.reduced(context) ? 0.0 : (page - index) * 70;
        return Transform.translate(offset: Offset(shift, 0), child: child);
      },
      child: demo,
    );
    final copy = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            text: '$title ',
            children: [
              TextSpan(
                text: accent,
                style: const TextStyle(color: AppColors.tealDeep),
              ),
            ],
            style: text.headlineLarge?.copyWith(fontSize: 32),
          ),
        ),
        const SizedBox(height: 10),
        Text(body, style: text.bodyLarge?.copyWith(color: AppColors.inkSoft)),
      ],
    );
    // Let the whole slide scroll when content grows. Page swipes and the
    // battery slider still own their horizontal gestures.
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide = bounds.maxWidth >= 720 && bounds.maxHeight < 540;
        return SingleChildScrollView(
          key: PageStorageKey('demo-$index'),
          child: Center(
            child: Container(
              constraints: BoxConstraints(
                minHeight: bounds.maxHeight,
                maxWidth: wide ? 940 : 548,
              ),
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
              child: wide
                  ? Row(
                      children: [
                        Expanded(child: preview),
                        const SizedBox(width: 32),
                        Expanded(child: copy),
                      ],
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox.shrink(),
                        preview,
                        Padding(
                          padding: const EdgeInsets.only(top: 22),
                          child: copy,
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

/// Slide 1: a community card you can join.
class _CommunityDemo extends StatefulWidget {
  const _CommunityDemo();

  @override
  State<_CommunityDemo> createState() => _CommunityDemoState();
}

class _CommunityDemoState extends State<_CommunityDemo> {
  bool _joined = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FadeIn(
          child: Align(
            alignment: Alignment.centerRight,
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: glassCard(radius: 18),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon('flag', size: 16, color: AppColors.tealDeep),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Weekend Convoy Tribe',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        FadeIn(
          index: 2,
          child: AppCard(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.cyanSoft,
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const AppIcon(
                        'community',
                        color: AppColors.cyanDeep,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Metro EV Owners Circle',
                            style: text.titleMedium,
                          ),
                          AppValueTransition(
                            value: _joined,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '${_joined ? 129 : 128} members · 3 tribes',
                              style: text.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  runSpacing: 8,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (i, n) in const [
                          'RC',
                          'JD',
                          'CL',
                          'BT',
                        ].indexed)
                          Align(
                            widthFactor: 0.72,
                            child: Avatar(n, size: 34, accent: i.isOdd),
                          ),
                      ],
                    ),
                    AppButton(
                      label: _joined ? 'Joined' : 'Join',
                      icon: _joined ? 'check' : 'add',
                      kind: _joined
                          ? AppButtonKind.soft
                          : AppButtonKind.primary,
                      small: true,
                      onTap: () => setState(() => _joined = !_joined),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        FadeIn(
          index: 4,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              margin: const EdgeInsets.only(top: 12),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: glassCard(radius: 18),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon('vote', size: 16, color: AppColors.cyanDeep),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Poll: where to in December?',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Slide 2: an event you can RSVP to, which then shows the route check.
class _EventDemo extends StatefulWidget {
  const _EventDemo();

  @override
  State<_EventDemo> createState() => _EventDemoState();
}

class _EventDemoState extends State<_EventDemo> {
  bool _going = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return FadeIn(
      child: AppCard(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Tag('Convoy', tone: Tone.teal),
                Text('Sat · 6:00 AM', style: text.bodySmall),
              ],
            ),
            const SizedBox(height: 10),
            Text('Tagaytay Weekend Run', style: text.titleLarge),
            const SizedBox(height: 14),
            if (MediaQuery.textScalerOf(context).scale(14) > 19)
              Text(
                'BGC, Taguig to Tagaytay via Sta. Rosa',
                style: text.bodyMedium,
              )
            else
              const RouteStrip(
                from: 'BGC, Taguig',
                to: 'Tagaytay',
                via: 'Sta. Rosa',
              ),
            const SizedBox(height: 14),
            AppReveal(
              expanded: _going,
              builder: (_) => const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: NoticeBox(
                  'Route check: your vehicle can make the trip, with about 74% left on arrival.',
                  tone: Tone.success,
                  icon: 'check',
                ),
              ),
            ),
            AppButton(
              label: _going ? 'You are going' : 'RSVP',
              icon: _going ? 'check' : null,
              kind: _going ? AppButtonKind.soft : AppButtonKind.primary,
              expand: true,
              onTap: () => setState(() => _going = !_going),
            ),
          ],
        ),
      ),
    );
  }
}

/// Slide 3: drag the battery level and watch the range checks change. It
/// uses the app's real range rule on a sample vehicle.
class _RangeDemo extends StatefulWidget {
  const _RangeDemo();

  @override
  State<_RangeDemo> createState() => _RangeDemoState();
}

class _RangeDemoState extends State<_RangeDemo> {
  double _battery = 55;

  @override
  Widget build(BuildContext context) {
    final vehicle = SeedData.vehicles.first;
    const here = SeedData.userPlace;
    final range = ChargingRules.remainingRangeKm(vehicle, _battery);
    final trips = [SeedData.places[8], SeedData.places[10]];
    return FadeIn(
      child: AppCard(
        color: AppColors.cyanLight,
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(vehicle.name, style: const TextStyle(fontSize: 13)),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '${_battery.round()}%',
                    style: const TextStyle(
                      fontSize: 40,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  TextSpan(
                    text: '   about ${range.round()} km',
                    style: const TextStyle(fontSize: 15),
                  ),
                ],
              ),
            ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                activeTrackColor: AppColors.ink,
                inactiveTrackColor: AppColors.white.withValues(alpha: 0.6),
              ),
              child: Slider(
                value: _battery,
                min: 5,
                max: 100,
                semanticFormatterCallback: (v) =>
                    '${v.round()} percent battery',
                onChanged: (v) => setState(() => _battery = v),
              ),
            ),
            for (final place in trips)
              Builder(
                builder: (context) {
                  final check = ChargingRules.roundTrip(
                    vehicle: vehicle,
                    batteryPct: _battery,
                    lat: here.lat,
                    lng: here.lng,
                    destLat: place.lat,
                    destLng: place.lng,
                  );
                  return Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.white.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${place.name.split(',').first}\n${km(check.roadKm * 2)} round trip',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: AppValueTransition(
                              value: check.passes,
                              duration: AppMotion.fast,
                              alignment: Alignment.centerRight,
                              child: Tag(
                                check.passes ? 'In range' : 'Needs a charge',
                                tone: check.passes ? Tone.success : Tone.danger,
                                icon: check.passes ? 'check' : 'charging',
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
