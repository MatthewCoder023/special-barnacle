import 'dart:async';

import 'package:evyahe/data/battery_readings.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/features/profile/profile_settings_screens.dart';
import 'package:evyahe/features/route/route_screen.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'backend_test.dart' show FakeStore;

const _model = Vehicle(
  id: 'catalog-id',
  brand: 'Tesla',
  model: 'Model 3',
  type: VehicleType.bev,
  connectors: [ConnectorType.ccs2],
  batteryKwh: 60,
  kwhPerKm: .14,
);

class _Backend extends FakeStore {
  Completer<Map<String, dynamic>>? pending;

  @override
  Future<Map<String, dynamic>> callFunction(
    String name,
    Map<String, dynamic> body,
  ) {
    if (body['action'] == 'read' && pending != null) {
      calls.add((name, body));
      return pending!.future;
    }
    return super.callFunction(name, body);
  }

  Map<String, dynamic> reply({bool linked = true, Map? reading, String? url}) =>
      functionReplies['tesla-battery'] = {
        'account': user,
        'vehicleId': _model.id,
        'linked': linked,
        'reading': ?reading,
        'url': ?url,
      };
}

class _Driver extends AppState {
  _Driver(super.remote, bool enabled)
    : super.remote(teslaPilotEnabled: enabled);

  @override
  DateTime now = DateTime.utc(2026, 12, 28, 8);

  @override
  Future<void> useDeviceLocation() async {}

  @override
  Future<void> resumeDeviceLocation() async {}
}

void main() {
  late _Backend store;
  late _Driver driver;
  Future<void> setup({bool enabled = true}) async {
    store = _Backend()..isSignedIn = true;
    driver = _Driver(store, enabled);
    addTearDown(driver.dispose);
    await driver.restoreSession();
    expect(driver.teslaPilot, isNull);
    driver.setVehicle(_model);
    await Future<void>.value();
  }

  Map<String, Object> reading([
    double percent = 43,
    String status = 'charging',
  ]) => {
    'observedAt': driver.now.millisecondsSinceEpoch,
    'percent': percent,
    'charging': status,
  };

  Widget app(Widget child, {bool visible = true}) =>
      ChangeNotifierProvider<AppState>.value(
        value: driver,
        child: MaterialApp(
          home: Scaffold(
            body: TickerMode(enabled: visible, child: child),
          ),
        ),
      );

  testWidgets(
    'ordinary builds and sample accounts have no Tesla controls or calls',
    (tester) async {
      await setup(enabled: false);
      final sample = AppState()..signIn(SeedData(DateTime.now()).users[1]);
      addTearDown(sample.dispose);
      expect(sample.teslaPilot, isNull);
      expect(driver.teslaPilot, isNull);
      await tester.pumpWidget(app(const VehicleScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Connect Tesla'), findsNothing);
      await tester.pumpWidget(app(const RouteScreen()));
      await tester.pumpAndSettle();
      expect(store.calls, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('read-only sync updates the next plan, respects corrections and falls back on disconnect', () async {
    await setup();
    final pilot = driver.teslaPilot!;
    driver.setBattery(61);
    driver.now = driver.now.add(const Duration(minutes: 1));
    store.reply(reading: reading());
    await Future.wait([pilot.refresh(), pilot.refresh()]);
    expect(store.calls.single.$1, 'tesla-battery');
    expect(store.calls.single.$2, {'action': 'read', 'vehicleId': _model.id});
    expect(driver.tripPlan(SeedData.places.first, null).batteryPct, 43);
    expect(driver.batteryFor().source, BatterySource.vehicle);
    expect(driver.chargingUntil, driver.now.add(const Duration(minutes: 5)));
    final entered = driver.now;
    driver.setBattery(73);
    await pilot.refresh(force: true);
    expect(driver.batteryPct, 73);
    driver.now = driver.now.add(const Duration(minutes: 2));
    store.reply(reading: reading(77, 'completed'));
    await pilot.refresh();
    expect(driver.batteryPct, 77);
    expect(driver.chargingUntil, isNull);
    store.reply(linked: false);
    expect(await pilot.disconnect(), isTrue);
    expect(driver.batteryPct, 73);
    expect(driver.batteryUpdatedAt, entered);
    expect(driver.batteryFor().charging, ChargingState.unknown);
    expect(store.calls.last.$2['action'], 'disconnect');
    expect(store.writes.map((w) => w.$2), ['profiles']);
  });

  test(
    'disconnect supersedes a pending read across refresh triggers',
    () async {
      await setup();
      final pilot = driver.teslaPilot!;
      driver.setBattery(25);
      driver.now = driver.now.add(const Duration(minutes: 1));
      store.reply(reading: reading());
      await pilot.refresh();
      expect(driver.batteryPct, 43);
      driver.now = driver.now.add(const Duration(minutes: 2));
      final pending = store.pending = Completer();
      final reply = store.reply(reading: reading(54));
      final read = pilot.refresh();
      await pilot.refresh(force: true);
      await Future<void>.delayed(Duration.zero);
      expect(store.calls, hasLength(2));
      store.reply(linked: false);
      expect(await pilot.disconnect(), isTrue);
      pending.complete(reply);
      await read;
      expect(pilot.linked, isFalse);
      expect(driver.batteryPct, 25);
      expect(driver.chargingUntil, isNull);
    },
  );

  test('invalid, future, stale and foreign readings are discarded, offline uses the last level', () async {
    await setup();
    final pilot = driver.teslaPilot!;
    final ms = driver.now.millisecondsSinceEpoch;
    for (final bad in [
      {...reading(), 'observedAt': ms + 1},
      {...reading(), 'observedAt': ms - 300000},
      {...reading(), 'observedAt': 'yesterday'},
      {...reading(), 'percent': '43'},
      reading(101),
      reading(-1),
      reading(double.nan),
    ]) {
      store.reply(reading: bad);
      await pilot.refresh(force: true);
      expect(driver.batteryUpdatedAt, isNull);
      expect(driver.chargingUntil, isNull);
    }
    for (final field in ['account', 'vehicleId']) {
      store.reply(reading: reading())[field] = 'someone else';
      await pilot.refresh(force: true);
      expect(driver.batteryUpdatedAt, isNull);
    }
    store.reply(reading: {...reading(), 'observedAt': ms - 299000});
    await pilot.refresh(force: true);
    expect(driver.chargingUntil, driver.now.add(const Duration(seconds: 1)));
    store.functionReplies.clear();
    driver.now = driver.now.add(const Duration(seconds: 2));
    await pilot.refresh(force: true);
    expect(driver.batteryPct, 43);
    expect(driver.batteryFor().charging, ChargingState.unknown);
    expect(driver.syncError, isNull);
    store.reply(linked: false);
    await pilot.refresh(force: true);
    expect(driver.batteryPct, 62);
    expect(driver.batteryUpdatedAt, isNull);
  });

  test('late responses cannot cross a vehicle switch or a new sign-in to the same account', () async {
    await setup();
    for (final signOut in [false, true]) {
      final pilot = driver.teslaPilot!;
      final gate = store.pending = Completer();
      final reply = store.reply(reading: reading());
      final read = pilot.refresh();
      await Future<void>.delayed(Duration.zero);
      if (signOut) {
        driver.signOut();
        store.isSignedIn = true;
        await driver.restoreSession();
      } else {
        driver.setVehicle(SeedData.vehicles.first);
      }
      expect(driver.teslaPilot, isNull);
      driver.setVehicle(_model);
      gate.complete(reply);
      await read;
      expect(driver.batteryUpdatedAt, isNull);
      expect(driver.chargingUntil, isNull);
      expect(driver.teslaPilot, isNot(same(pilot)));
    }
    expect(store.calls, hasLength(2));
  });

  test('only Tesla read-only consent can be opened and the app sends no secrets', () async {
    await setup();
    final pilot = driver.teslaPilot!;
    store.reply(linked: false);
    await pilot.refresh();
    const path =
        '/oauth2/v3/authorize?scope=openid+offline_access+vehicle_device_data';
    for (final url in [
      'http://auth.tesla.com$path',
      'https://example.invalid$path',
      'https://auth.tesla.com$path+vehicle_cmds',
    ]) {
      store.reply(url: url);
      expect(await pilot.startConsent(), isNull);
    }
    store.reply(url: 'https://auth.tesla.com$path');
    expect((await pilot.startConsent())!.host, 'auth.tesla.com');
    expect(store.calls.last.$2, {'action': 'connect', 'vehicleId': _model.id});
  });

  testWidgets(
    'My EV detects consent on resume and disconnect restores the manual level',
    (tester) async {
      await setup();
      driver.setBattery(33);
      driver.now = driver.now.add(const Duration(minutes: 1));
      store.reply(linked: false);
      await tester.pumpWidget(app(const VehicleScreen()));
      await tester.scrollUntilVisible(
        find.textContaining('Route planning keeps'),
        240,
      );
      await tester.pumpAndSettle();
      expect(driver.teslaPilot!.linked, isFalse);
      expect(find.text('Connect Tesla'), findsOneWidget);
      store.reply(reading: reading());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(driver.batteryPct, 43);
      final button = find.text('Disconnect Tesla');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(driver.batteryPct, 43);
      store.reply(linked: false);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Disconnect'));
      await tester.pumpAndSettle();
      expect(driver.batteryPct, 33);
      expect(find.text('Connect Tesla'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'only foreground Route requests readings and hidden tabs do not poll',
    (tester) async {
      await setup();
      store.reply(reading: reading());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(app(const RouteScreen(), visible: false));
      await tester.pumpAndSettle();
      expect(store.calls, isEmpty);
      await tester.pumpWidget(app(const RouteScreen()));
      await tester.pumpAndSettle();
      expect(store.calls, hasLength(1));
      expect(driver.batteryPct, 43);
      expect(
        find.bySemanticsLabel(RegExp('Battery 43 percent')),
        findsOneWidget,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      driver.now = driver.now.add(const Duration(minutes: 2));
      await tester.pump(const Duration(minutes: 2));
      expect(store.calls, hasLength(1));
      store.reply(reading: reading(44, 'paused'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(store.calls, hasLength(2));
      expect(driver.batteryPct, 44);
      expect(driver.chargingUntil, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
