import 'package:evyahe/core/theme/app_motion.dart';
import 'package:evyahe/core/widgets/basics.dart';
import 'package:evyahe/features/route/mapbox_ev_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late VoidCallback loaded;
  var builds = 0;
  var taps = 0;
  const map = ValueKey('native map');

  Widget app({bool visible = true}) => MaterialApp(
    home: Scaffold(
      body: TickerMode(
        enabled: visible,
        child: AndroidMapStartup(
          buildMap: (onLoaded) {
            builds++;
            loaded = onLoaded;
            return GestureDetector(
              key: map,
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
            );
          },
        ),
      ),
    ),
  );

  setUp(() {
    builds = 0;
    taps = 0;
  });

  testWidgets('the first rendered map fades in once and keeps its gestures', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    final view = tester.element(find.byKey(map));
    expect(find.text('Loading map…'), findsOneWidget);
    await tester.tap(find.byKey(map));
    expect(taps, 1);
    loaded();
    await tester.pump();
    await tester.pump(AppMotion.fast ~/ 2);
    expect(find.text('Loading map…'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('Loading map…'), findsNothing);
    loaded();
    await tester.pumpWidget(app(visible: false));
    await tester.pumpWidget(app());
    expect(find.text('Loading map…'), findsNothing);
    expect(tester.element(find.byKey(map)), same(view));
    expect(builds, 1);
    await tester.tap(find.byKey(map));
    expect(taps, 2);
  });

  testWidgets('a hidden Route tab cannot exhaust the missing-tile timeout', (
    tester,
  ) async {
    await tester.pumpWidget(app(visible: false));
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(app());
    expect(find.text('Loading map…'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('Loading map…'), findsNothing);
    expect(builds, 1);
    loaded();
    await tester.pump();
    expect(find.byKey(map), findsOneWidget);
  });

  testWidgets('Remove animations uses static feedback and an instant reveal', (
    tester,
  ) async {
    final dispatcher = tester.platformDispatcher;
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    await tester.pumpWidget(app());
    expect(find.byType(AppLoadingIndicator), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    loaded();
    await tester.pump();
    expect(find.text('Loading map…'), findsNothing);
    expect(find.byKey(map), findsOneWidget);
  });

  testWidgets('a style failure can replace the map before a late event', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpWidget(const SizedBox.shrink());
    loaded();
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });
}
