import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/app_tab_bar.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/features/home/home_screen.dart';
import 'package:evyahe/features/home/news_widgets.dart';
import 'package:evyahe/features/home/search_screen.dart';
import 'package:evyahe/features/profile/profile_screen.dart';
import 'package:evyahe/features/profile/profile_settings_screens.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

Widget _app(Widget home, {bool reduced = false}) => MaterialApp(
  builder: (context, navigator) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: navigator!,
  ),
  home: home,
);

Future<AppState> _openShell(
  WidgetTester tester, {
  PlatformRole role = PlatformRole.member,
  bool reduced = false,
}) async {
  final AppState state;
  if (role == PlatformRole.admin) {
    state = AppState.remote(
      FakeStore()
        ..isSignedIn = true
        ..role = role,
    );
    await state.restoreSession();
  } else {
    state = AppState();
    state.signIn(state.demoAccounts.firstWhere((user) => user.role == role));
  }
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => state,
      child: _app(const AppShell(), reduced: reduced),
    ),
  );
  await tester.pumpAndSettle();
  return state;
}

Future<void> _closeShell(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
}

Finder _tab(String label) => find.descendant(
  of: find.byType(AppTabBar),
  matching: find.bySemanticsLabel(label),
);

String _selected(WidgetTester tester) {
  final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
  return bar.tabs[bar.index].label;
}

double _tabScale(WidgetTester tester, String label) => tester
    .widget<ScaleTransition>(
      find.descendant(of: _tab(label), matching: find.byType(ScaleTransition)),
    )
    .scale
    .value;

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets(
    'tab fades reverse continuously and finish immediately on reduced motion',
    (tester) async {
      final state = await _openShell(tester);
      double opacity(String tab) => tester
          .widget<FadeTransition>(
            find
                .descendant(
                  of: find.byKey(ValueKey(tab)),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      final map = tester.element(find.byType(RouteScreen));
      await tester.tap(_tab('Route'));
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      final home = opacity('Home');
      final route = opacity('Route');
      expect(home, inExclusiveRange(0, 0.3));
      expect(route, closeTo(0.5, 0.01));
      await tester.tap(_tab('Home'));
      await tester.pump();
      expect(opacity('Home'), closeTo(home, 0.001));
      expect(opacity('Route'), closeTo(route, 0.001));
      await tester.pump(const Duration(milliseconds: 30));
      expect(opacity('Home'), greaterThan(home));
      expect(opacity('Route'), lessThan(route));
      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => state,
          child: _app(const AppShell(), reduced: true),
        ),
      );
      expect(opacity('Home'), 1);
      expect(opacity('Route'), 0);
      expect(tester.element(find.byType(RouteScreen)), same(map));
      await _closeShell(tester);
    },
    variant: mobile,
  );

  testWidgets(
    'iOS Reduce Motion settles a tab fade without disabling gestures',
    (tester) async {
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await _openShell(tester);
      final route = tester.element(find.byType(RouteScreen));
      final opacity = tester
          .widget<FadeTransition>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('Route')),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity;
      await tester.tap(_tab('Route'));
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      expect(opacity.value, closeTo(0.5, 0.01));
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(reduceMotion: true);
      await tester.pump();
      expect(opacity.value, 1);
      await tester.tap(_tab('Home'));
      await tester.pump();
      expect(opacity.value, 0);
      expect(tester.element(find.byType(RouteScreen)), same(route));
      await _closeShell(tester);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'rapid switches keep the Home scroll position and mute hidden tabs',
    (tester) async {
      final state = await _openShell(tester);
      expect(_selected(tester), 'Home');
      final home = tester.element(find.byType(HomeScreen));
      final scroll = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byType(HomeScreen),
              matching: find.byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              ),
            )
            .first,
      );
      final pageHeight = scroll.position.viewportDimension;
      scroll.position.jumpTo(pageHeight);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, pageHeight);
      await tester.tap(_tab('Community'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      await tester.tap(_tab('Profile'));
      await tester.pump();
      expect(_selected(tester), 'Profile');
      expect(TickerMode.valuesOf(home).enabled, isFalse);
      expect(
        TickerMode.valuesOf(tester.element(find.byType(ProfileScreen))).enabled,
        isTrue,
      );
      expect(find.semantics.byLabel('EV news'), findsNothing);
      expect(state.locationAccess, isNull);
      await tester.tap(_tab('Home'));
      await tester.pumpAndSettle();
      expect(tester.element(find.byType(HomeScreen)), same(home));
      expect(scroll.position.pixels, pageHeight);
      expect(TickerMode.valuesOf(home).enabled, isTrue);
      await _closeShell(tester);
    },
    variant: mobile,
  );

  testWidgets('admin shortcuts and Route here select the role-specific slot', (
    tester,
  ) async {
    final state = await _openShell(tester, role: PlatformRole.admin);
    AppShell.goTo(
      tester.element(find.byType(HomeScreen)),
      'Community',
      communityView: 'Events',
    );
    await tester.pumpAndSettle();
    expect(_selected(tester), 'Community');
    expect(tester.widget<AppTabBar>(find.byType(AppTabBar)).index, 1);
    expect(state.locationAccess, isNull);
    state.requestRoute(const Place('Destination', 14.55, 121.04));
    await tester.pumpAndSettle();
    expect(_selected(tester), 'Route');
    expect(tester.widget<AppTabBar>(find.byType(AppTabBar)).index, 3);
    expect(state.routeRequest, isNull);
    expect(
      TickerMode.valuesOf(tester.element(find.byType(RouteScreen))).enabled,
      isTrue,
    );
    await _closeShell(tester);
  });

  testWidgets(
    'glass tabs expand and settle without shifting targets on rapid switches',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await _openShell(tester);
      final target = tester.getRect(_tab('Profile'));
      final idle = _tabScale(tester, 'Profile');
      final home = _tabScale(tester, 'Home');
      expect(target.height, AppTabBar.height);
      expect(target.width, greaterThanOrEqualTo(48));
      expect(home, greaterThan(idle));
      expect(
        find.descendant(
          of: find.byType(AppTabBar),
          matching: find.byType(BackdropFilter),
        ),
        findsOneWidget,
      );

      await tester.tap(_tab('Route'));
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      final growing = _tabScale(tester, 'Route');
      expect(growing, greaterThan(idle));
      expect(_tabScale(tester, 'Home'), lessThan(home));
      await tester.tap(_tab('Profile'));
      await tester.pump();
      expect(_tabScale(tester, 'Route'), closeTo(growing, 0.001));
      await tester.pump(AppMotion.standard);
      final peak = _tabScale(tester, 'Profile');
      expect(peak, greaterThan(growing));
      expect(_tabScale(tester, 'Route'), idle);
      expect(tester.getRect(_tab('Profile')), target);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(AppMotion.standard);
      final resting = _tabScale(tester, 'Profile');
      expect(resting, inExclusiveRange(idle, peak));
      expect(_selected(tester), 'Profile');

      await tester.tap(_tab('Profile'));
      await tester.pump();
      await tester.pump(AppMotion.standard);
      expect(_tabScale(tester, 'Profile'), peak);
      expect(tester.getRect(_tab('Profile')), target);
      await _closeShell(tester);
    },
    variant: mobile,
  );

  testWidgets(
    'glass tabs cancel a press and settle immediately with reduced motion',
    (tester) async {
      final dispatcher = tester.platformDispatcher;
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      await _openShell(tester);
      final idle = _tabScale(tester, 'Profile');
      final press = await tester.startGesture(
        tester.getCenter(_tab('Profile')),
      );
      await tester.pump(AppMotion.fast);
      await tester.pump(AppMotion.standard);
      expect(_tabScale(tester, 'Profile'), greaterThan(idle));
      await press.cancel();
      await tester.pumpAndSettle();
      expect(_selected(tester), 'Home');
      expect(_tabScale(tester, 'Profile'), idle);

      await tester.tap(_tab('Profile'));
      await tester.pump();
      await tester.pump(AppMotion.standard ~/ 2);
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(
            reduceMotion: true,
            highContrast: true,
          );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(AppTabBar),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );
      final selected = _tabScale(tester, 'Profile');
      expect(selected, greaterThan(idle));
      await tester.tap(_tab('Route'));
      await tester.pump();
      expect(_tabScale(tester, 'Profile'), idle);
      expect(_tabScale(tester, 'Route'), selected);
      await tester.pump(const Duration(seconds: 1));
      expect(_tabScale(tester, 'Route'), selected);
      await _closeShell(tester);
    },
    variant: mobile,
  );

  for (final role in PlatformRole.values) {
    testWidgets(
      'the ${role.name} shell keeps one active module after rotation',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await _openShell(tester, role: role);
        final order = switch (role) {
          PlatformRole.admin => [
            'Admin',
            'Community',
            'Home',
            'Route',
            'Profile',
          ],
          PlatformRole.provider => [
            'Listings',
            'Route',
            'Home',
            'Services',
            'Profile',
          ],
          _ => ['Community', 'Route', 'Home', 'Services', 'Profile'],
        };
        void checkTabs(String active) {
          final bar = tester.widget<AppTabBar>(find.byType(AppTabBar));
          expect(bar.tabs.map((tab) => tab.label), order);
          for (final label in order) {
            expect(_tab(label).hitTestable(), findsOneWidget);
            expect(
              tester.widget<Semantics>(_tab(label)).properties.selected,
              label == active,
            );
          }
        }

        checkTabs('Home');
        await tester.tap(_tab('Route'));
        await tester.pump();
        await tester.pump(AppMotion.standard ~/ 2);
        checkTabs('Route');
        tester.view.physicalSize = const Size(844, 390);
        await tester.pumpAndSettle();
        checkTabs('Route');
        await tester.tap(_tab('Home'));
        await tester.pumpAndSettle();
        checkTabs('Home');
        await _closeShell(tester);
      },
      variant: mobile,
    );
  }

  testWidgets(
    'selection highlight follows the last target and adapts to width and direction',
    (tester) async {
      Widget bar(
        int index, {
        bool reduced = false,
        bool rtl = false,
        double width = 400,
      }) => _app(
        Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: Directionality(
                textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
                child: AppTabBar(
                  tabs: const [
                    AppTab('route', 'Route'),
                    AppTab('home', 'Home', prominent: true),
                    AppTab('profile', 'Profile'),
                    AppTab('community', 'Community'),
                    AppTab('wrench', 'Services'),
                  ],
                  index: index,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
        reduced: reduced,
      );
      final highlight = find.descendant(
        of: find.byType(AnimatedSlide),
        matching: find.byType(AnimatedOpacity),
      );
      double center() => tester.getCenter(highlight).dx;
      void checkHighlight() {
        final size = tester.getSize(highlight);
        expect(size.width, greaterThan(size.height));
        expect(size.width, lessThan(tester.getSize(_tab('Route')).width));
        expect(tester.widget<AnimatedOpacity>(highlight).opacity, 1);
      }

      await tester.pumpWidget(bar(0));
      checkHighlight();
      // Active state is carried by the sliding highlight and semantics alone.
      expect(
        find.descendant(
          of: find.byType(AppTabBar),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.constraints?.maxWidth == 4 &&
                w.constraints?.maxHeight == 4,
          ),
        ),
        findsNothing,
      );
      final left = tester.getCenter(_tab('Route')).dx;
      final right = tester.getCenter(_tab('Profile')).dx;
      expect(center(), closeTo(left, 0.01));
      await tester.pumpWidget(bar(2));
      await tester.pump(AppMotion.standard ~/ 2);
      final midway = center();
      expect(midway, inExclusiveRange(left, right));
      await tester.pumpWidget(bar(0));
      expect(center(), closeTo(midway, 0.01));
      await tester.pump(AppMotion.standard);
      expect(center(), closeTo(left, 0.01));
      await tester.pumpWidget(bar(2, reduced: true, width: 320, rtl: true));
      checkHighlight();
      expect(center(), closeTo(tester.getCenter(_tab('Profile')).dx, 0.01));
      await tester.pumpWidget(bar(1, reduced: true, width: 320, rtl: true));
      expect(tester.widget<AnimatedOpacity>(highlight).opacity, 0);
      expect(
        tester.getSize(_tab('Profile')).shortestSide,
        greaterThanOrEqualTo(48),
      );
    },
  );

  testWidgets(
    'opening Search during a news filter reversal ignores old image tags',
    (tester) async {
      await _openShell(tester);
      await tester.tap(find.text('World'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 65));
      await tester.tap(find.text('Philippines'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 25));
      await tester.tap(find.text('World'));
      await tester.pump();
      // Repeated reversals should only paint one copy of each region.
      expect(find.byType(PageView), findsNWidgets(2));
      await tester.tap(find.bySemanticsLabel('Search'));
      await tester.pumpAndSettle();
      expect(find.byType(SearchScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(PageView), findsOneWidget);
      expect(
        tester
            .widget<NewsPage>(find.byType(NewsPage).first)
            .article
            .philippines,
        isFalse,
      );
      await _closeShell(tester);
    },
  );

  testWidgets('profile photo travels between the existing sizes and back', (
    tester,
  ) async {
    await _openShell(tester);
    await tester.tap(_tab('Profile'));
    await tester.pumpAndSettle();
    final photo = find.byType(ProfileAvatar);
    expect(tester.getSize(photo), const Size.square(70));
    await tester.tap(find.text('Edit profile'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    expect(find.byType(EditProfileScreen), findsOneWidget);
    final flying = find.byType(Avatar);
    expect(flying, findsOneWidget);
    expect(tester.getRect(flying).width, inExclusiveRange(70, 96));
    await tester.pumpAndSettle();
    expect(tester.getSize(photo), const Size.square(96));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.getSize(photo), const Size.square(70));
    expect(_selected(tester), 'Profile');
    await _closeShell(tester);
  }, variant: mobile);

  testWidgets(
    'reduced motion selects provider tabs and opens Edit without a photo flight',
    (tester) async {
      await _openShell(tester, role: PlatformRole.provider, reduced: true);
      await tester.tap(_tab('Listings'));
      await tester.pump();
      expect(find.text('My listings').hitTestable(), findsOneWidget);
      await tester.tap(_tab('Profile'));
      await tester.pump();
      expect(_selected(tester), 'Profile');
      await tester.tap(find.text('Edit profile'));
      await tester.pump();
      final editor = tester.element(find.byType(EditProfileScreen));
      expect(ModalRoute.of(editor)!.animation!.isCompleted, isTrue);
      expect(tester.getRect(find.byType(ProfileAvatar)).width, 96);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_selected(tester), 'Profile');
      await _closeShell(tester);
    },
    variant: mobile,
  );

  testWidgets('Android pop during a push returns its result without a jump', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const Scaffold(body: Text('Home'))));
    final result = pushScreen<int>(
      tester.element(find.text('Home')),
      const Scaffold(body: Text('Details')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    final details = find.text('Details');
    final y = tester.getTopLeft(details).dy;
    expect(y, greaterThan(0));
    Navigator.of(tester.element(details)).pop(7);
    await tester.pump();
    expect(tester.getTopLeft(details).dy, closeTo(y, 0.01));
    await tester.pumpAndSettle();
    expect(await result, 7);
    expect(details, findsNothing);
    expect(find.text('Home').hitTestable(), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final reduced in [false, true]) {
    testWidgets(
      'iOS back swipe can cancel and complete with reduced motion $reduced',
      (tester) async {
        await tester.pumpWidget(
          _app(const Scaffold(body: Text('Home')), reduced: reduced),
        );
        pushScreen<void>(
          tester.element(find.text('Home')),
          const Scaffold(body: Text('Details')),
        );
        await tester.pump();
        final details = find.text('Details');
        if (reduced) expect(tester.getTopLeft(details).dx, 0);
        await tester.pumpAndSettle();
        final gesture = await tester.startGesture(const Offset(1, 250));
        await gesture.moveBy(const Offset(35, 0));
        await gesture.moveBy(const Offset(110, 0));
        await tester.pump();
        expect(tester.getTopLeft(details).dx, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 250));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(details).dx, 0);
        await tester.dragFrom(const Offset(1, 250), const Offset(660, 0));
        await tester.pumpAndSettle();
        expect(details, findsNothing);
        expect(find.text('Home').hitTestable(), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
