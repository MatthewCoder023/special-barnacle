import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/brand.dart';
import 'package:evyahe/features/auth/onboarding_screen.dart';
import 'package:evyahe/features/shell/app_shell.dart';
import 'package:evyahe/main.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _Session extends AppState {
  void restoring(bool value) {
    loading = value;
    notifyListeners();
  }
}

Widget _app(_Session state, {bool reduced = false}) =>
    ChangeNotifierProvider<AppState>.value(
      value: state,
      child: MaterialApp(
        builder: (context, navigator) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: navigator!,
        ),
        home: const AppRoot(),
      ),
    );

_Session _setup(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(540, 1060);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final state = _Session();
  addTearDown(state.dispose);
  return state;
}

BrandLogo _logo(WidgetTester tester) => tester.widget(find.byType(BrandLogo));

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets('the bolt stays anchored and Skip works during the entrance', (
    tester,
  ) async {
    final state = _setup(tester);
    await tester.pumpWidget(_app(state));
    final bolt = tester.getRect(find.byType(BrandBolt));
    final logo = tester.getRect(find.byType(BrandLogo));
    final reveal = _logo(tester).reveal!;
    expect(reveal.value, 0);
    expect(find.semantics.byLabel('EVyahe'), findsOneWidget);
    await tester.pump(AppMotion.slow ~/ 3);
    expect(reveal.value, inExclusiveRange(0, 1));
    expect(tester.getRect(find.byType(BrandBolt)), bolt);
    expect(tester.getRect(find.byType(BrandLogo)), logo);
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(find.text('Choose an account'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Back'));
    await tester.pumpAndSettle();
    expect(_logo(tester).reveal, same(reveal));
    expect(reveal.value, 1);
    expect(tester.getRect(find.byType(BrandLogo)), logo);
  }, variant: mobile);

  testWidgets('restoration and welcome share one uninterrupted entrance', (
    tester,
  ) async {
    final state = _setup(tester)..restoring(true);
    await tester.pumpWidget(_app(state));
    expect(find.byType(WelcomeScreen), findsNothing);
    final initial = _logo(tester).reveal!;
    await tester.pump(AppMotion.slow ~/ 3);
    final progress = initial.value;
    state.restoring(false);
    await tester.pump();
    final welcomeLogo = tester.widget<BrandLogo>(
      find.descendant(
        of: find.byType(WelcomeScreen),
        matching: find.byType(BrandLogo),
      ),
    );
    expect(welcomeLogo.reveal, same(initial));
    expect(initial.value, progress);
    await tester.pump(const Duration(milliseconds: 25));
    expect(find.semantics.byLabel('Loading your communities'), findsNothing);
    expect(find.semantics.byLabel('EVyahe'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(_logo(tester).reveal!.value, 1);
  });

  testWidgets('a restored account goes directly to the static Home logo', (
    tester,
  ) async {
    final state = _setup(tester)..restoring(true);
    await tester.pumpWidget(_app(state));
    await tester.pump(const Duration(milliseconds: 35));
    state.signIn(state.demoAccounts.first);
    await tester.pump();
    expect(find.byType(AppShell), findsOneWidget);
    expect(find.byType(WelcomeScreen), findsNothing);
    await tester.pumpAndSettle();
    expect(_logo(tester).reveal, isNull);
    state.restoring(false);
    state.signOut();
    await tester.pumpAndSettle();
    expect(_logo(tester).reveal!.value, 1);
    expect(find.byType(AppShell), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('enabling reduced motion finishes the intro without replay', (
    tester,
  ) async {
    final state = _setup(tester)..restoring(true);
    await tester.pumpWidget(_app(state));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_logo(tester).reveal!.value, inExclusiveRange(0, 1));
    await tester.pumpWidget(_app(state, reduced: true));
    expect(_logo(tester).reveal!.value, 1);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Loading your communities'), findsOneWidget);
    state.restoring(false);
    await tester.pump();
    expect(find.text('Loading your communities'), findsNothing);
    expect(find.text('Skip').hitTestable(), findsOneWidget);
    await tester.pumpWidget(_app(state));
    expect(_logo(tester).reveal!.value, 1);
  });

  testWidgets('an interrupted crossfade keeps the active page fully visible', (
    tester,
  ) async {
    final state = _setup(tester)..restoring(true);
    await tester.pumpWidget(_app(state));
    state.restoring(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    final welcome = find.byType(WelcomeScreen);
    final original = tester.state(welcome);
    final fade = find
        .ancestor(of: welcome, matching: find.byType(FadeTransition))
        .first;
    double opacity() => tester.widget<FadeTransition>(fade).opacity.value;
    expect(opacity(), inExclusiveRange(0, 1));
    await tester.pumpWidget(_app(state, reduced: true));
    expect(opacity(), 1);
    await tester.pumpWidget(_app(state));
    expect(opacity(), 1);
    expect(tester.state(welcome), same(original));
    expect(find.text('Loading your communities'), findsNothing);
    await tester.pumpAndSettle();
    state.restoring(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    expect(opacity(), inExclusiveRange(0, 1));
    expect(find.text('Skip').hitTestable(), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('indicator widths track the finger in both directions', (
    tester,
  ) async {
    final state = _setup(tester);
    await tester.pumpWidget(_app(state));
    await tester.pumpAndSettle();
    final page = tester.widget<PageView>(find.byType(PageView)).controller!;
    final dots = find.byWidgetPredicate(
      (w) =>
          w is Container &&
          w.margin == const EdgeInsets.symmetric(horizontal: 3) &&
          w.constraints?.maxHeight == 8,
    );
    void checkWidths() {
      final widths = tester
          .widgetList<Container>(dots)
          .map((c) => c.constraints!.maxWidth)
          .toList();
      expect(widths, hasLength(3));
      expect(widths[0], closeTo(24 - page.page! * 16, 0.01));
      expect(widths[1], closeTo(8 + page.page! * 16, 0.01));
      expect(widths[2], 8);
    }

    checkWidths();
    final drag = await tester.startGesture(const Offset(470, 300));
    await drag.moveBy(const Offset(-50, 0));
    await drag.moveBy(const Offset(-170, 0));
    await tester.pump();
    expect(page.page!, inExclusiveRange(0.2, 0.5));
    checkWidths();
    await drag.moveBy(const Offset(95, 0));
    await tester.pump();
    checkWidths();
    await drag.up();
    await tester.pumpAndSettle();
    expect(page.page, 0);
    checkWidths();
  }, variant: mobile);

  testWidgets('reduced motion keeps all three demos and sign-in accessible', (
    tester,
  ) async {
    final state = _setup(tester);
    await tester.pumpWidget(_app(state, reduced: true));
    expect(_logo(tester).reveal!.value, 1);
    await tester.tap(find.text('Join'));
    await tester.pump();
    expect(find.textContaining('129 members'), findsOneWidget);
    expect(find.textContaining('128 members'), findsNothing);
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.tap(find.text('RSVP'));
    await tester.pump();
    expect(find.textContaining('Route check:'), findsOneWidget);
    await tester.tap(find.text('You are going'));
    await tester.pump();
    expect(find.textContaining('Route check:'), findsNothing);
    await tester.tap(find.text('Next'));
    await tester.pump();
    expect(find.text('Skip').hitTestable(), findsNothing);
    expect(find.semantics.byLabel('Skip'), findsNothing);
    await tester.drag(find.byType(Slider), const Offset(-220, 0));
    await tester.pump();
    expect(tester.widget<Slider>(find.byType(Slider)).value, lessThan(55));
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();
    expect(find.text('Choose an account'), findsOneWidget);
    expect(state.currentUser, isNull);
  }, variant: mobile);
}
