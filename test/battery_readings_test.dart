import 'dart:async';
import 'dart:convert';

import 'package:evyahe/data/battery_readings.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show GotrueAsyncStorage;

import 'backend_test.dart' show FakeStore;

class _Preferences implements GotrueAsyncStorage {
  final values = <String, String>{};
  Completer<void>? readGate;
  Completer<void>? writeGate;
  bool unavailable = false;

  @override
  Future<String?> getItem({required String key}) async {
    if (unavailable) throw StateError('No local storage');
    final value = values[key];
    await readGate?.future;
    return value;
  }

  @override
  Future<void> setItem({required String key, required String value}) async {
    if (unavailable) throw StateError('No local storage');
    await writeGate?.future;
    values[key] = value;
  }

  @override
  Future<void> removeItem({required String key}) async => values.remove(key);
}

class _Driver extends AppState {
  _Driver(BatteryReadings readings) : super(batteries: readings);

  @override
  DateTime now = DateTime.utc(2026, 12, 20, 10, 45);
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  late _Preferences disk;
  setUp(() => disk = _Preferences());

  BatteryReadings open([String scope = 'demo']) =>
      BatteryReadings(createStorage: () => disk, scope: scope);

  _Driver signIn([String scope = 'demo']) {
    final state = _Driver(open(scope));
    addTearDown(state.dispose);
    state.signIn(state.demoAccounts.first);
    return state;
  }

  bool report(
    _Driver driver, {
    BatteryKey? key,
    double? level,
    ChargingState? state,
    DateTime? at,
    DateTime? until,
  }) => driver.acceptVehicleUpdate(
    VehicleBatteryUpdate(
      key: key ?? batteryKey(driver.me)!,
      observedAt: at ?? driver.now,
      validUntil: until ?? driver.now.add(const Duration(minutes: 5)),
      percent: level,
      charging: state,
    ),
  );

  test(
    'planning defaults, estimates, manual and measured readings stay distinct',
    () async {
      final driver = signIn();
      expect(driver.batteryFor().source, BatterySource.planningDefault);
      expect(driver.batteryFor().updatedAt, isNull);
      driver.setBattery(35);
      final manual = driver.batteryFor();
      expect(manual.source, BatterySource.manual);
      expect(manual.key, batteryKey(driver.me));
      expect(report(driver, level: 22), isFalse);
      driver.now = driver.now.add(const Duration(seconds: 1));
      expect(report(driver, level: 45.5), isTrue);
      expect(driver.batteryFor().source, BatterySource.vehicle);
      expect(driver.batteryUpdatedAt, driver.now);
      expect(driver.tripPlan(SeedData.places.first, null).batteryPct, 45.5);
      final trip = driver.batteryFor(tripEstimate: 12.2);
      expect(trip.source, BatterySource.tripEstimate);
      expect(trip.percent, 12.2);
      expect(driver.batteryPct, 45.5);
      await _settle();
      expect(jsonDecode(disk.values.values.single)['percent'], 35);
      driver.setBattery(50);
      expect(driver.batteryFor().source, BatterySource.manual);
      expect(report(driver, level: 20), isFalse);
      expect(driver.batteryPct, 50);
      driver.now = driver.now.add(const Duration(seconds: 2));
      expect(report(driver, level: 51), isTrue);
      expect(driver.batteryPct, 51);
    },
  );

  test('old, invalid, expired or mismatched vehicle updates never replace a reading', () {
    final driver = signIn();
    final key = batteryKey(driver.me)!;
    expect(report(driver, level: 44, state: ChargingState.paused), isTrue);
    final observed = driver.now;
    driver.now = driver.now.add(const Duration(minutes: 1));
    for (final bad in [double.nan, double.infinity, 101.0, -1.0]) {
      expect(
        report(driver, level: bad, state: ChargingState.charging),
        isFalse,
      );
    }
    expect(report(driver, level: 90, until: driver.now), isFalse);
    expect(
      report(
        driver,
        level: 1,
        at: observed.subtract(const Duration(seconds: 1)),
      ),
      isFalse,
    );
    expect(
      report(driver, state: ChargingState.completed, at: observed),
      isFalse,
    );
    expect(
      report(driver, level: 5, at: driver.now.add(const Duration(seconds: 1))),
      isFalse,
    );
    expect(
      report(driver, key: (account: 'other', model: key.model), level: 60),
      isFalse,
    );
    expect(report(driver), isFalse);
    expect(driver.batteryPct, 44);
    expect(driver.batteryUpdatedAt, observed);
    expect(driver.batteryFor().charging, ChargingState.paused);
    final car = driver.me.vehicle!;
    driver.setVehicle(SeedData.vehicles.last);
    expect(report(driver, key: key, level: 60), isFalse);
    expect(driver.batteryFor().charging, ChargingState.unknown);
    expect(driver.batteryFor(vehicle: car).percent, 44);
    driver.signOut();
    expect(report(driver, key: key, level: 60), isFalse);
    driver.signIn(driver.demoAccounts.first);
    expect(
      driver.batteryFor(vehicle: car).source,
      BatterySource.planningDefault,
    );
  });

  test(
    'charge transitions do not invent SOC or convert check-ins to telemetry',
    () {
      final driver = signIn()..setBattery(42);
      final station = driver.stations.first;
      driver.checkIn(station, charging: true);
      final initial = driver.batteryFor();
      expect(initial.charging, ChargingState.unknown);
      expect(driver.chargingUntil, isNotNull);
      for (final state in [
        ChargingState.pluggedIn,
        ChargingState.charging,
        ChargingState.paused,
        ChargingState.charging,
        ChargingState.interrupted,
        ChargingState.disconnected,
        ChargingState.completed,
        ChargingState.unknown,
      ]) {
        driver.now = driver.now.add(const Duration(seconds: 1));
        expect(report(driver, state: state), isTrue);
        expect(driver.batteryFor().charging, state);
        expect(driver.batteryFor().chargingAt, driver.now);
        expect(driver.chargingUntil != null, state == ChargingState.charging);
        expect(driver.batteryPct, 42);
        expect(driver.batteryUpdatedAt, initial.updatedAt);
      }
      expect(driver.myCheckIn(station)!.charging, isTrue);
      driver.now = driver.now.add(const Duration(seconds: 1));
      expect(report(driver, level: 83, state: ChargingState.completed), isTrue);
      expect(driver.batteryPct, 83);
      expect(driver.chargingUntil, isNull);
    },
  );

  testWidgets(
    'a repeated status cannot extend charging or revive an older check-in',
    (tester) async {
      final driver = signIn();
      final station = driver.stations.first;
      driver.checkIn(station, charging: true);
      driver.now = driver.now.add(const Duration(seconds: 1));
      const ttl = Duration(seconds: 30);
      final expiry = driver.now.add(ttl);
      expect(
        report(driver, state: ChargingState.charging, until: expiry),
        isTrue,
      );
      expect(report(driver, level: 51, state: ChargingState.charging), isTrue);
      expect(driver.chargingUntil, expiry);
      var changes = 0;
      driver.addListener(() => changes++);
      driver.now = expiry;
      await tester.pump(ttl);
      expect(changes, 1);
      expect(driver.batteryFor().charging, ChargingState.unknown);
      expect(driver.chargingUntil, isNull);
      expect(driver.batteryPct, 51);
      driver.checkIn(station, charging: true);
      expect(driver.chargingUntil, isNotNull);
      expect(driver.batteryFor().charging, ChargingState.unknown);
    },
  );

  test('expired status becomes unknown and retains the last measured level and time', () {
    final driver = signIn();
    final at = driver.now;
    report(driver, state: ChargingState.charging, level: 70);
    driver.now = at.add(const Duration(minutes: 1));
    report(driver, level: 71);
    expect(driver.batteryFor().chargingAt, at);
    expect(driver.chargingUntil, at.add(const Duration(minutes: 5)));
    driver.now = at.add(const Duration(minutes: 5));
    expect(driver.batteryFor().charging, ChargingState.unknown);
    expect(driver.chargingUntil, isNull);
    expect(driver.batteryPct, 71);
    expect(driver.batteryUpdatedAt, at.add(const Duration(minutes: 1)));
  });

  test(
    'restart restores the entered level and original time for planning',
    () async {
      final first = signIn();
      expect(first.batteryPct, 62);
      expect(first.batteryUpdatedAt, isNull);
      expect(disk.values, isEmpty);
      first.setBattery(38.5);
      await _settle();
      final second = signIn()..now = first.now.add(const Duration(days: 4));
      await _settle();
      expect(second.batteryPct, 38.5);
      expect(second.batteryUpdatedAt, first.now);
      expect(second.tripPlan(SeedData.places.first, null).batteryPct, 38.5);
      second.checkIn(second.stations.first, charging: true);
      second.setChargingPrefs(reservePct: 20);
      expect(second.batteryUpdatedAt, first.now);
      second.setBattery(38.5);
      expect(second.batteryUpdatedAt, second.now);
    },
  );

  test(
    'vehicles, accounts sharing a model and projects have separate readings',
    () async {
      final first = signIn();
      final other = first.userById('u3')!;
      expect(other.vehicle, same(first.me.vehicle));
      first.setBattery(0);
      first.setVehicle(SeedData.vehicles[3]);
      expect(first.batteryUpdatedAt, isNull);
      first.setBattery(100);
      first.signOut();
      expect(first.batteryUpdatedAt, isNull);
      first.setBattery(50);
      first.signIn(other);
      expect(first.batteryPct, 62);
      first.setBattery(34);
      await _settle();
      expect(disk.values, hasLength(3));
      final second = signIn();
      final isolated = signIn('different-project');
      await _settle();
      expect(isolated.batteryUpdatedAt, isNull);
      expect(second.batteryPct, 0);
      second.setVehicle(SeedData.vehicles[3]);
      await _settle();
      expect(second.batteryPct, 100);
      second.signOut();
      second.signIn(second.userById('u3')!);
      await _settle();
      expect(second.batteryPct, 34);
      second.signIn(second.userById('u6')!);
      second.setBattery(25);
      expect(second.batteryUpdatedAt, isNull);
      expect(second.batteryPct, 62);
    },
  );

  test(
    'a remote session restores by catalog ID before publishing the user',
    () async {
      final backend = FakeStore()..isSignedIn = true;
      final first = AppState.remote(backend, batteries: open('remote'));
      addTearDown(first.dispose);
      await first.restoreSession();
      first.setBattery(81);
      final entered = first.batteryUpdatedAt;
      await _settle();
      final second = AppState.remote(backend, batteries: open('remote'));
      addTearDown(second.dispose);
      final visible = <double>[];
      second.addListener(() {
        if (second.currentUser != null) visible.add(second.batteryPct);
      });
      await second.restoreSession();
      await second.refresh();
      expect(visible, isNotEmpty);
      expect(visible, everyElement(81));
      expect(second.batteryUpdatedAt, entered);
      expect(backend.writes, isEmpty);
      final original = second.me.vehicle!;
      Vehicle model(String id, String name) => Vehicle(
        id: id,
        brand: original.brand,
        model: name,
        type: original.type,
        connectors: original.connectors,
        batteryKwh: original.batteryKwh,
        kwhPerKm: original.kwhPerKm,
      );
      await second.setVehicle(model('another-id', original.model));
      expect(second.batteryUpdatedAt, isNull);
      await second.setVehicle(model(original.id!, 'Renamed model'));
      expect(second.batteryPct, 81);
    },
  );

  test(
    'late local reads cannot replace an edit or switch the active vehicle',
    () async {
      signIn().setBattery(32);
      await _settle();
      disk.readGate = Completer<void>();
      final edited = signIn()..setBattery(78);
      final switched = signIn()..setVehicle(SeedData.vehicles.last);
      disk.readGate!.complete();
      await _settle();
      expect(edited.batteryPct, 78);
      expect(switched.batteryUpdatedAt, isNull);
      expect(switched.batteryPct, 62);
    },
  );

  test('rapid edits and account changes during a slow write keep the latest values', () async {
    disk.writeGate = Completer<void>();
    final first = signIn()..setBattery(20);
    await _settle();
    first.setBattery(25);
    first.setBattery(30);
    first.signOut();
    first.signIn(first.userById('u3')!);
    first.setBattery(45);
    disk.writeGate!.complete();
    await _settle();
    final second = signIn();
    await _settle();
    expect(second.batteryPct, 30);
    second.signIn(second.userById('u3')!);
    await _settle();
    expect(second.batteryPct, 45);
  });

  test(
    'invalid readings, malformed storage and future timestamps are ignored',
    () async {
      final first = signIn()..setBattery(61);
      await _settle();
      for (final n in [-1.0, 101.0, double.nan, double.infinity]) {
        first.setBattery(n);
      }
      expect(first.batteryPct, 61);
      final key = disk.values.keys.single;
      final ms = first.now.millisecondsSinceEpoch;
      for (final value in [
        'corrupt',
        '{}',
        '[]',
        jsonEncode({'percent': -1, 'updatedAt': ms}),
        jsonEncode({'percent': 110, 'updatedAt': ms}),
        jsonEncode({'percent': 51, 'updatedAt': ms + 1}),
        jsonEncode({'percent': 51, 'updatedAt': 'bad'}),
      ]) {
        disk.values[key] = value;
        final second = signIn();
        await _settle();
        expect(second.batteryPct, 62);
        expect(second.batteryUpdatedAt, isNull);
      }
    },
  );

  test(
    'unavailable storage preserves manual changes and later writes recover',
    () async {
      disk.unavailable = true;
      final state = signIn()..setBattery(57);
      await _settle();
      expect(state.batteryPct, 57);
      expect(disk.values, isEmpty);
      disk.unavailable = false;
      state.setBattery(59);
      await _settle();
      final restarted = signIn();
      await _settle();
      expect(restarted.batteryPct, 59);
    },
  );
}
