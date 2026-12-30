import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/core/widgets/glass.dart';
import 'package:evyahe/core/widgets/overlays.dart';
import 'package:evyahe/features/shared/shared_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _app(Widget child, {bool reduced = false}) {
  return MaterialApp(
    theme: ThemeData(
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
      ),
    ),
    builder: (context, navigator) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
      child: navigator!,
    ),
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  testWidgets(
    'disabled glass controls stay dimmed without a filter under opacity',
    (tester) async {
      var taps = 0;
      Widget button(bool enabled) => _app(
        IconSquare(
          icon: 'arrow',
          label: 'Send message',
          onTap: enabled ? () => taps++ : null,
        ),
      );
      final icon = find.byType(IconSquare);
      final blur = find.descendant(of: icon, matching: find.byType(BackdropFilter));
      final fade = find.descendant(of: icon, matching: find.byType(AnimatedOpacity));
      for (final enabled in [false, true, false]) {
        await tester.pumpWidget(button(enabled));
        await tester.pumpAndSettle();
        expect(tester.getSize(icon), const Size.square(44));
        expect(blur, enabled ? findsOneWidget : findsNothing);
        expect(tester.widget<AnimatedOpacity>(fade).opacity, enabled ? 1 : 0.5);
        final before = taps;
        await tester.tap(icon);
        await tester.pumpAndSettle();
        expect(taps, before + (enabled ? 1 : 0));
      }
    },
    variant: mobile,
  );

  testWidgets(
    'reducing motion mid-transition settles section tabs and analytics bars',
    (tester) async {
      Widget panel(int index, {bool reduced = false}) => _app(
        Column(
          children: [
            SegmentedTabs(
              labels: const ['One', 'Two'],
              index: index,
              onChanged: (_) {},
            ),
            PillRow(
              labels: const ['One', 'Two'],
              index: index,
              onChanged: (_) {},
            ),
            BarList(items: [('Working', index * 2), ('Unknown', 2)]),
          ],
        ),
        reduced: reduced,
      );
      final marker = find
          .descendant(
            of: find.byType(AnimatedAlign),
            matching: find.byType(FractionallySizedBox),
          )
          .first;
      final fill = find
          .descendant(
            of: find.byType(BarList),
            matching: find.byType(FractionallySizedBox),
          )
          .first;
      final line = find
          .descendant(
            of: find.byType(PillRow),
            matching: find.byType(AnimatedContainer),
          )
          .last;
      await tester.pumpWidget(panel(0));
      final start = tester.getCenter(marker).dx;
      await tester.pumpWidget(panel(1));
      await tester.pump(AppMotion.standard ~/ 2);
      expect(tester.getCenter(marker).dx, greaterThan(start));
      expect(tester.getSize(line).width, inExclusiveRange(0, 22));
      expect(
        tester.widget<FractionallySizedBox>(fill).widthFactor,
        inExclusiveRange(0, 1),
      );
      await tester.pumpWidget(panel(1, reduced: true));
      final end = tester.getCenter(marker).dx;
      expect(
        end,
        closeTo(
          tester.view.physicalSize.width / tester.view.devicePixelRatio - start,
          .01,
        ),
      );
      expect(tester.getSize(line).width, 22);
      expect(tester.widget<FractionallySizedBox>(fill).widthFactor, 1);
      await tester.pumpWidget(panel(0, reduced: true));
      expect(tester.getCenter(marker).dx, start);
      expect(tester.getSize(line).width, 0);
      expect(tester.widget<FractionallySizedBox>(fill).widthFactor, 0);
    },
    variant: mobile,
  );

  testWidgets('press resets on cancellation and disabling mid-gesture', (
    tester,
  ) async {
    var taps = 0;
    Widget button(bool enabled) => _app(
      Pressable(
        onTap: enabled ? () => taps++ : null,
        child: const Text('Save'),
      ),
    );
    double scale() =>
        tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale;
    await tester.pumpWidget(button(true));
    final target = tester.getCenter(find.text('Save'));
    final first = await tester.startGesture(target);
    await tester.pump(AppMotion.standard);
    expect(scale(), AppMotion.pressedScale);
    await first.cancel();
    await tester.pumpAndSettle();
    expect(scale(), 1);

    final second = await tester.startGesture(target);
    await tester.pump(AppMotion.standard);
    expect(scale(), AppMotion.pressedScale);
    await tester.pumpWidget(button(false));
    await second.up();
    await tester.pumpWidget(button(true));
    await tester.pumpAndSettle();
    expect(scale(), 1);
    expect(taps, 0);
    await tester.tapAt(target);
    expect(taps, 1);
  }, variant: mobile);

  testWidgets('reduced motion preserves taps without shrinking the control', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Pressable(onTap: () => taps++, child: const Text('Open')),
        reduced: true,
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Open')),
    );
    await tester.pump(AppMotion.standard);
    expect(tester.widget<AnimatedScale>(find.byType(AnimatedScale)).scale, 1);
    await gesture.up();
    expect(taps, 1);
  }, variant: mobile);

  testWidgets('stagger is bounded and invisible rows cannot be tapped', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        FadeIn(
          index: 50,
          child: GestureDetector(onTap: () => taps++, child: const Text('Row')),
        ),
      ),
    );
    final point = tester.getCenter(find.text('Row'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(point);
    expect(taps, 0);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tapAt(point);
    expect(taps, 1);
    await tester.pump(const Duration(milliseconds: 170));
    expect(tester.widget<AppFade>(find.byType(AppFade)).opacity.value, 1);
  });

  testWidgets(
    'enabling reduced motion finishes an entrance without replay or remount',
    (tester) async {
      const row = FadeIn(index: 3, child: Text('Row'));
      await tester.pumpWidget(_app(row));
      final original = tester.element(find.text('Row'));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.pumpWidget(_app(row, reduced: true));
      expect(tester.widget<AppFade>(find.byType(AppFade)).opacity.value, 1);
      await tester.pumpWidget(_app(row));
      expect(tester.element(find.text('Row')), same(original));
      expect(tester.widget<AppFade>(find.byType(AppFade)).opacity.value, 1);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets('removing a delayed row leaves no pending animation', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const FadeIn(index: 3, child: Text('Row'))));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('only the current panel accepts input and exposes semantics', (
    tester,
  ) async {
    final oldFocus = FocusNode();
    addTearDown(oldFocus.dispose);
    Widget panel(String name) => _app(
      Swap(
        id: name,
        child: Focus(
          focusNode: name == 'First' ? oldFocus : null,
          child: GestureDetector(onTap: () {}, child: Text(name)),
        ),
      ),
    );
    await tester.pumpWidget(panel('First'));
    expect(oldFocus.canRequestFocus, isTrue);
    await tester.pumpWidget(panel('Second'));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('First'), findsOneWidget);
    expect(find.text('First').hitTestable(), findsNothing);
    expect(oldFocus.canRequestFocus, isFalse);
    expect(find.semantics.byLabel('First'), findsNothing);
    expect(find.semantics.byLabel('Second'), findsOne);
    await tester.pumpWidget(panel('Third'));
    await tester.pumpAndSettle();
    expect(find.text('First'), findsNothing);
    expect(find.text('Second'), findsNothing);
    expect(find.text('Third').hitTestable(), findsOneWidget);
  });

  testWidgets('value changes respect reduced motion during a crossfade', (
    tester,
  ) async {
    Widget value(int n, {bool reduced = false}) => _app(
      AppValueTransition(value: n, child: Text('$n')),
      reduced: reduced,
    );
    await tester.pumpWidget(value(1));
    await tester.pumpWidget(value(2));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(value(2, reduced: true));
    expect(find.text('1'), findsNothing);
    expect(find.semantics.byLabel('2'), findsOne);
    await tester.pumpWidget(value(3, reduced: true));
    expect(find.text('2'), findsNothing);
    expect(find.semantics.byLabel('3'), findsOne);
    await tester.pumpAndSettle();
  });

  testWidgets(
    'loading keeps its size and readable status without a running spinner',
    (tester) async {
      const loading = AppLoadingIndicator(label: 'Loading stations');
      await tester.pumpWidget(_app(loading));
      final size = tester.getSize(find.byType(AppLoadingIndicator));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.pumpWidget(_app(loading, reduced: true));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.bySemanticsLabel('Loading stations'), findsOneWidget);
      expect(tester.getSize(find.byType(AppLoadingIndicator)), size);
      expect(tester.binding.transientCallbackCount, 0);
    },
  );

  testWidgets(
    'an interrupted dialog returns its result and clears the barrier',
    (tester) async {
      await tester.pumpWidget(_app(const Text('Trigger')));
      final context = tester.element(find.text('Trigger'));
      final result = showAppDialog<bool>(
        context,
        title: 'Confirm',
        actions: (dialog) => [
          AppButton(label: 'OK', onTap: () => Navigator.pop(dialog, true)),
        ],
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(await result, isTrue);
      expect(find.text('Confirm'), findsNothing);
      expect(find.text('Trigger').hitTestable(), findsOneWidget);
    },
    variant: mobile,
  );

  testWidgets('reduced motion keeps toast feedback readable and replaceable', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const Text('Trigger'), reduced: true));
    final context = tester.element(find.text('Trigger'));
    showToast(context, 'Saved');
    await tester.pump();
    expect(find.text('Saved'), findsOneWidget);
    expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
    showToast(context, 'Try again', success: false);
    await tester.pump();
    expect(find.text('Saved'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Try again'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets(
    'edge menus stay inside safe bounds and scroll above the keyboard',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 480);
      tester.view.padding = const FakeViewPadding(left: 40, top: 24, right: 30);
      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewInsets);
      for (final alignment in [Alignment.topLeft, Alignment.bottomRight]) {
        await tester.pumpWidget(
          _app(Align(alignment: alignment, child: const Text('Trigger'))),
        );
        final menu = showAppMenu(tester.element(find.text('Trigger')), [
          for (var i = 0; i < 10; i++)
            AppMenuItem(i, 'A longer menu option $i'),
        ]);
        await tester.pumpAndSettle();
        final rect = tester.getRect(find.byType(Glass));
        expect(rect.left, greaterThanOrEqualTo(40));
        expect(rect.right, lessThanOrEqualTo(290));
        expect(rect.top, greaterThanOrEqualTo(24));
        expect(rect.bottom, lessThanOrEqualTo(300));
        final last = find.text('A longer menu option 9');
        await tester.ensureVisible(last);
        await tester.pumpAndSettle();
        await tester.tap(last);
        await tester.pumpAndSettle();
        expect(await menu, 9);
      }
    },
    variant: mobile,
  );

  testWidgets(
    'reduced motion opens menus and sheets immediately and preserves dismissal',
    (tester) async {
      await tester.pumpWidget(_app(const Text('Trigger'), reduced: true));
      final context = tester.element(find.text('Trigger'));
      final menu = showAppMenu(context, const [AppMenuItem(1, 'Select')]);
      await tester.pump();
      expect(
        tester
            .widgetList<AppFade>(find.byType(AppFade))
            .every((fade) => fade.opacity.value == 1),
        isTrue,
      );
      await tester.tap(find.text('Select'));
      await tester.pumpAndSettle();
      expect(await menu, 1);
      final sheet = showAppSheet<void>(
        context,
        title: 'Options',
        builder: (_) => const Text('Sheet content'),
      );
      await tester.pump();
      expect(find.text('Sheet content').hitTestable(), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await sheet;
      expect(find.text('Options'), findsNothing);
    },
    variant: mobile,
  );
}
