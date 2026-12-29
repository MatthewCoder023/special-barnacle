import 'package:evyahe/core/location/device_location.dart';
import 'package:evyahe/features/route/live_driver_marker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget marker(
  int second,
  double meters, {
  double course = 0,
  double bearing = 0,
  bool signalLost = false,
  bool reduced = false,
  bool visible = true,
}) => MediaQuery(
  data: MediaQueryData(reduceMotion: reduced),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: TickerMode(
      enabled: visible,
      child: Stack(
        children: [
          LiveDriverMarker(
            fix: DriverFix(
              14.55,
              121 + meters / 108000,
              DateTime.utc(2026, 1, 1, 0, 0, second),
              course: course,
            ),
            mapBearing: bearing,
            signalLost: signalLost,
            project: (p) => Offset(100 + (p.lng - 121) * 108000, 120),
          ),
        ],
      ),
    ),
  ),
);

void main() {
  final driver = find.byType(DriverMarker);
  double x(WidgetTester tester) => tester.getCenter(driver).dx;
  double direction(WidgetTester tester) =>
      tester.widget<DriverMarker>(driver).direction!;

  testWidgets(
    'retargeting starts at the displayed pose and turns across north',
    (tester) async {
      await tester.pumpWidget(marker(0, 0, course: 350));
      await tester.pumpWidget(marker(1, 20, course: 10));
      await tester.pump(const Duration(milliseconds: 125));
      expect(x(tester), closeTo(110, 0.1));
      expect(direction(tester), closeTo(360, 0.1));
      final midway = x(tester);
      await tester.pumpWidget(marker(2, 30, course: 20, bearing: 10));
      expect(x(tester), closeTo(midway, 0.001));
      expect(direction(tester), closeTo(350, 0.1));
      await tester.pumpAndSettle();
      expect(x(tester), closeTo(130, 0.001));
      expect(direction(tester), 10);
      await tester.pump(const Duration(seconds: 10));
      expect(x(tester), closeTo(130, 0.001));
    },
  );

  testWidgets(
    'signal loss, recovery and long gaps never animate across missing fixes',
    (tester) async {
      await tester.pumpWidget(marker(0, 0));
      await tester.pumpWidget(marker(1, 20));
      await tester.pump(const Duration(milliseconds: 70));
      expect(x(tester), lessThan(120));
      await tester.pumpWidget(marker(1, 20, signalLost: true));
      expect(x(tester), closeTo(120, 0.001));
      await tester.pumpWidget(marker(2, 40));
      expect(x(tester), closeTo(140, 0.001));
      await tester.pumpWidget(marker(9, 60));
      expect(x(tester), closeTo(160, 0.001));
      await tester.pumpWidget(marker(12, 180));
      expect(x(tester), closeTo(280, 0.001));
    },
  );

  testWidgets('reduced motion and hidden tabs finish movement without replay', (
    tester,
  ) async {
    await tester.pumpWidget(marker(0, 0));
    await tester.pumpWidget(marker(1, 20));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpWidget(marker(1, 20, reduced: true));
    expect(x(tester), closeTo(120, 0.001));
    await tester.pumpWidget(
      marker(2, 35, reduced: true, course: 200, bearing: 210),
    );
    expect(x(tester), closeTo(135, 0.001));
    expect(direction(tester), -10);
    await tester.pumpWidget(marker(3, 45, visible: false));
    await tester.pumpWidget(marker(4, 60, visible: false));
    await tester.pumpWidget(marker(4, 60));
    expect(x(tester), closeTo(160, 0.001));
  });
}
