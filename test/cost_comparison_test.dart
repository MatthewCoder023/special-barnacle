import 'package:evyahe/features/charging/tools_screens.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

void main() {
  const mobile = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
  });

  Future<void> open(WidgetTester tester, {bool hybrid = false}) async {
    final app = AppState();
    addTearDown(app.dispose);
    app.signIn(app.userById('u1')!);
    await app.setVehicle(
      app.vehicleCatalog.firstWhere((v) => v.hasEngine == hybrid),
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 1300);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: app,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: const TextScaler.linear(1.4),
            ),
            child: child!,
          ),
          home: const CostComparisonScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'an invalid rate suspends ranking and never substitutes a sample',
    (tester) async {
      await open(tester);
      expect(find.text('Lowest'), findsOneWidget);
      expect(
        find.textContaining('Sample inputs include home rate'),
        findsOneWidget,
      );
      for (final value in ['', '-1', '0', 'NaN', 'Infinity', '1e308']) {
        await tester.enterText(find.byType(TextField).first, value);
        await tester.pumpAndSettle();
        expect(find.text('Lowest'), findsNothing, reason: value);
        expect(find.text('— per km'), findsNWidgets(3));
        expect(tester.takeException(), isNull);
      }
      await tester.enterText(find.byType(TextField).at(1), '12.00');
      await tester.enterText(find.byType(TextField).first, '12');
      await tester.pumpAndSettle();
      expect(find.text('Tied lowest'), findsNWidgets(2));
      expect(
        find.textContaining('Sample inputs include fuel price, fuel economy.'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField).first, '10');
      await tester.pumpAndSettle();
      expect(find.text('Lowest'), findsOneWidget);
      expect(find.text('Tied lowest'), findsNothing);
    },
    variant: mobile,
  );

  testWidgets('zero electric share gives three equal monthly estimates', (
    tester,
  ) async {
    await open(tester, hybrid: true);
    tester.widget<Slider>(find.byType(Slider).last).onChanged!(0);
    await tester.pumpAndSettle();
    expect(find.text('Tied lowest'), findsNWidgets(3));
    expect(find.text('₱5,000'), findsNWidgets(3));
    expect(find.text('Lowest'), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: mobile);
}
