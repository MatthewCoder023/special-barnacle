import 'dart:async';

import 'package:evyahe/core/location/device_location.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/domain/charging_rules.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:evyahe/state/navigation_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart'
    show ActivityType, AndroidSettings, AppleSettings, Position;

import 'mapbox_test.dart' show encode;

const _end = Place('Destination', 14.55, 121.01);
const _mobile = TargetPlatformVariant({
  TargetPlatform.iOS,
  TargetPlatform.android,
});

class _Gps extends DeviceLocation {
  _Gps(this.clock);
  final DateTime Function() clock;
  @override
  DateTime get now => clock();

  LocationAccess access = LocationAccess.granted;
  int prompts = 0;
  final modes = <bool>[];
  final requests = <Completer<Position>>[];
  late StreamController<Position> stream;

  @override
  Future<LocationAccess> request() async {
    prompts++;
    return access;
  }

  @override
  Future<LocationAccess> check() async => access;

  @override
  Stream<Position> positionUpdates({bool guidance = false}) {
    modes.add(guidance);
    // Resolve cancellation in the test clock's zone, as a platform
    // subscription would when switching movement filters.
    stream = StreamController<Position>(onCancel: () async {});
    return stream.stream;
  }

  @override
  Future<Position> currentPosition() {
    final request = Completer<Position>();
    requests.add(request);
    return request.future;
  }

  Position fix({
    double lat = 14.55,
    double lng = 121,
    double accuracy = 6,
    int age = 0,
    double? course,
    double? courseAccuracy,
    double? speed,
    double? speedAccuracy,
  }) => Position(
    latitude: lat,
    longitude: lng,
    timestamp: now.subtract(Duration(seconds: age)),
    accuracy: accuracy,
    altitude: 0,
    altitudeAccuracy: 0,
    heading: course ?? 0,
    hasHeading: course != null,
    headingAccuracy: courseAccuracy ?? 0,
    hasHeadingAccuracy: courseAccuracy != null,
    speed: speed ?? 0,
    hasSpeed: speed != null,
    speedAccuracy: speedAccuracy ?? 0,
    hasSpeedAccuracy: speedAccuracy != null,
  );
}

class _Roads implements RouteService {
  int plans = 0;
  List<RouteStep> steps = const [];
  @override
  bool get isEstimate => false;

  @override
  Future<List<RouteOption>> plan({
    required Place origin,
    required Place destination,
    required Vehicle? vehicle,
    required double batteryPct,
    required List<Station> stations,
    required DateTime now,
    double chargeToPct = 80,
    double reservePct = 10,
  }) async {
    plans++;
    return [
      RouteOption(
        label: 'Road',
        steps: steps,
        points: [origin, destination],
        km: 1.08,
        driveMinutes: 3,
        feasible: true,
        estimated: false,
      ),
    ];
  }
}

class _Replay extends AppState {
  _Replay(this.gps, CallFunction directions)
    : routeService = MapboxRouteService(directions) {
    deviceLocation = gps;
    signIn(demoAccounts.first);
    stations.clear();
  }

  final _Gps gps;
  @override
  DateTime get now => gps.now;
  @override
  final MapboxRouteService routeService;
}

class _Driver extends AppState {
  _Driver(this.gps) {
    deviceLocation = gps;
    signIn(demoAccounts.first);
  }
  final _Gps gps;
  @override
  DateTime get now => gps.now;
  @override
  final _Roads routeService = _Roads();
}

Future<_Driver> _open(
  WidgetTester tester, {
  bool start = true,
  List<RouteStep> steps = const [],
}) async {
  final gps = _Gps(tester.binding.clock.now);
  final state = _Driver(gps);
  state.routeService.steps = steps;
  await state.useDeviceLocation();
  gps.stream.add(gps.fix());
  await tester.pump();
  state.navigation.open(_end);
  await tester.pump();
  expect(state.navigation.liveAvailable, isTrue);
  if (start) {
    state.navigation.start(simulate: false);
    await tester.pump();
    expect(gps.modes, [false, true]);
    expect(state.navigation.phase, TripPhase.live);
  }
  return state;
}

class _Host {
  _Host(
    WidgetTester tester, {
    Future<bool> Function()? start,
    Future<Object> Function()? speak,
  }) {
    const drive = MethodChannel('ph.evyahe/background_navigation');
    const voice = MethodChannel('ph.evyahe/navigation_voice');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(drive, (call) async {
      events.add(call);
      return call.method == 'start' && start != null ? await start() : true;
    });
    messenger.setMockMethodCallHandler(voice, (call) async {
      spoken.add(call.arguments as String? ?? '<stop>');
      if (call.method == 'speak' && speak != null) return await speak();
      return true;
    });
  }

  final events = <MethodCall>[];
  final spoken = <String>[];
  List<String> get methods => events.map((call) => call.method).toList();
  Map<Object?, Object?> get last =>
      events.last.arguments as Map<Object?, Object?>;
}

void main() {
  group('live drive replay', () {
    testWidgets(
      '30 minutes of GPS, traffic loss and recovery, lock and arrival share one drive',
      (tester) async {
        final host = _Host(tester);
        final gps = _Gps(tester.binding.clock.now);
        // Synthetic 30 km route with a left and right turn. Exercise the
        // Directions decoder, device stream and guidance using a single clock.
        Place point(double km) => Place(
          'Road',
          14.55 + (km - 10).clamp(0, 10) * 0.009,
          121 + (km.clamp(0, 10) + (km - 20).clamp(0, 10)) * 0.0093,
        );
        final calls = <double>[];
        var km = 0.0;
        final state = _Replay(gps, (name, body) async {
          calls.add(km);
          if (calls.length == 2) throw TimeoutException('Traffic offline');
          return {
            'routes': [
              {
                'geometry': encode([
                  point(km),
                  for (final mark in [10.0, 20.0, 30.0])
                    if (km < mark) point(mark),
                ]),
                'km': 30 - km,
                'legs': [
                  {'km': 30 - km, 'minutes': 30 - km + (km > 0 ? 2 : 0)},
                ],
                'steps': [
                  {'text': 'Turn left', 'type': 'turn', 'at_km': 10},
                  {'text': 'Turn right', 'type': 'turn', 'at_km': 20},
                ],
              },
            ],
          };
        });
        addTearDown(state.dispose);
        await state.useDeviceLocation();
        gps.stream.add(gps.fix());
        await tester.pump();
        final trip = state.navigation;
        trip.open(point(30));
        await tester.pump();
        final road = trip.option!;
        final start = state.batteryPct;
        trip.start(simulate: false);
        await tester.pump();
        expect(host.last['instruction'], 'Turn left');
        for (var sample = 1; sample <= 360; sample++) {
          if (sample == 12) state.suspendLocationChecks();
          if (sample == 300) await state.resumeDeviceLocation();
          await tester.pump(const Duration(seconds: 5));
          km = sample / 12;
          final here = point(km);
          final previous = trip.progress;
          gps.stream.add(gps.fix(lat: here.lat, lng: here.lng, speed: 16.67));
          await tester.pump();
          expect(trip.phase, TripPhase.live, reason: 'Sample $sample');
          expect(trip.option, same(road));
          expect(trip.progress, greaterThanOrEqualTo(previous));
          if (sample == 61) expect(trip.guidance.traffic, isNull);
          if (sample == 125) {
            expect(trip.guidance.traffic, isNotNull);
            expect(host.last['instruction'], 'Turn right');
          }
          if (sample == 245) expect(host.last['instruction'], 'Destination');
        }
        expect(calls, [0, 5, 10, 15, 20, 25]);
        expect(trip.progress, 1);
        expect(
          trip.liveBattery,
          closeTo(ChargingRules.pctAfter(state.me.vehicle!, start, 30), 1e-6),
        );
        expect(state.batteryPct, start);
        expect(host.methods.where((m) => m == 'start'), hasLength(1));
        expect(host.methods.last, 'stop');
        expect(host.spoken.where((s) => s.contains('arrived')), hasLength(1));
        expect(gps.modes, [false, true, false]);
        expect(gps.prompts, 1);
        expect(gps.requests, isEmpty);
      },
      variant: _mobile,
    );

    testWidgets(
      'a missed turn while locked replaces the old cue and survives a signal gap',
      (tester) async {
        final host = _Host(tester);
        final state = await _open(
          tester,
          steps: const [RouteStep(text: 'Turn left', atKm: 0.3, type: 'turn')],
        );
        addTearDown(state.dispose);
        final gps = state.gps;
        final trip = state.navigation;
        state.suspendLocationChecks();
        state.routeService.steps = const [
          RouteStep(text: 'Turn right', atKm: 0.6, type: 'turn'),
        ];
        for (final lat in [14.5508, 14.5511, 14.5514]) {
          await tester.pump(const Duration(seconds: 4));
          gps.stream.add(gps.fix(lat: lat, speed: 10));
          await tester.pump();
        }
        expect(state.routeService.plans, 2);
        expect(trip.phase, TripPhase.live);
        expect(host.last['instruction'], 'Turn right');
        expect(host.spoken.last, contains('Turn right'));
        final replayStart = host.spoken.length;
        await tester.pump(const Duration(seconds: 20));
        expect(trip.phase, TripPhase.paused);
        expect(host.last, {'instruction': 'Locating'});
        gps.stream.add(gps.fix(lat: 14.55112, lng: 121.002, speed: 12));
        await tester.pump();
        gps.requests.single.complete(gps.fix(age: 15));
        await tester.pump();
        await state.resumeDeviceLocation();
        expect(trip.phase, TripPhase.live);
        expect(trip.progress, closeTo(0.2, 0.01));
        expect(host.last['instruction'], 'Turn right');
        expect(
          host.spoken.skip(replayStart).join(),
          isNot(contains('Turn left')),
        );
        expect(state.routeService.plans, 2);
        expect(gps.prompts, 1);
        trip.end();
        await tester.pump();
        expect(host.methods.last, 'stop');
        expect(gps.modes, [false, true, false]);
      },
      variant: _mobile,
    );
  });

  group('audio interruptions', () {
    const turns = [
      RouteStep(text: 'Turn right', atKm: 0.15, type: 'turn'),
      RouteStep(text: 'Turn left', atKm: 0.9, type: 'turn'),
    ];

    Future<void> move(
      WidgetTester tester,
      _Gps gps,
      double lng, {
      int seconds = 2,
    }) async {
      await tester.pump(Duration(seconds: seconds));
      gps.stream.add(gps.fix(lng: lng));
      await tester.pump();
    }

    testWidgets(
      'focus recovery waits for new GPS and uses the current distance once',
      (tester) async {
        final pending = Completer<Object>();
        var count = 0;
        final host = _Host(
          tester,
          speak: () async => count++ == 0 ? pending.future : true,
        );
        final state = await _open(tester, steps: turns);
        addTearDown(state.dispose);
        state.suspendLocationChecks();
        await move(tester, state.gps, 121.0003);
        pending.complete('refresh');
        await tester.pump();
        state.navigationVoice.update(state.navigation);
        expect(host.spoken, ['In 150 meters, Turn right']);
        await move(tester, state.gps, 121.0004);
        await move(tester, state.gps, 121.0005);
        expect(host.spoken, [
          'In 150 meters, Turn right',
          'In 107 meters, Turn right',
        ]);
        await state.resumeDeviceLocation();
        expect(host.spoken, hasLength(2));
        expect(state.navigationVoice.unavailable, isFalse);
        expect(host.methods.where((m) => m == 'start'), hasLength(1));
      },
      variant: _mobile,
    );

    testWidgets(
      'late focus gain cannot replay a passed turn or interrupt the next one',
      (tester) async {
        final old = Completer<Object>();
        var calls = 0;
        final host = _Host(
          tester,
          speak: () async => calls++ == 0 ? old.future : true,
        );
        final state = await _open(tester, steps: turns);
        addTearDown(state.dispose);
        await move(tester, state.gps, 121.002, seconds: 4);
        old.complete('refresh');
        await tester.pump();
        await move(tester, state.gps, 121.003);
        expect(host.spoken, [
          'In 150 meters, Turn right',
          'In 684 meters, Turn left',
        ]);
      },
      variant: _mobile,
    );

    testWidgets(
      'audio contention backs off without disabling voice or freezing progress',
      (tester) async {
        var calls = 0;
        final host = _Host(
          tester,
          speak: () async => calls++ == 0 ? 'busy' : true,
        );
        final state = await _open(tester);
        addTearDown(state.dispose);
        for (final lng in [121.0004, 121.0008, 121.0012]) {
          await move(tester, state.gps, lng);
        }
        expect(state.navigation.progress, greaterThan(0.1));
        expect(host.spoken, hasLength(1));
        expect(state.navigationVoice.unavailable, isFalse);
        await tester.pump(const Duration(seconds: 2));
        state.navigationVoice.update(state.navigation);
        expect(host.spoken, hasLength(1));
        await move(tester, state.gps, 121.0016);
        await move(tester, state.gps, 121.0020);
        expect(host.spoken, [
          'Your destination in 1.1 kilometers.',
          'Your destination in 907 meters.',
        ]);
      },
      variant: _mobile,
    );

    testWidgets(
      'urgent reminders, manual repeat and GPS loss override backoff',
      (tester) async {
        final host = _Host(tester, speak: () async => 'busy');
        final state = await _open(tester, steps: turns);
        addTearDown(state.dispose);
        await move(tester, state.gps, 121.0008);
        expect(host.spoken.last, 'In 64 meters, Turn right');
        await move(tester, state.gps, 121.001);
        state.navigationVoice.repeat();
        await tester.pump();
        expect(host.spoken.last, 'In 42 meters, Turn right');
        state.gps.stream.addError(const FormatException('GPS unavailable'));
        await tester.pump();
        expect(host.spoken.last, 'Location lost. Guidance paused.');
        expect(state.navigation.phase, TripPhase.paused);
        await move(tester, state.gps, 121.002);
        expect(host.spoken.last, contains('Turn left'));
        expect(host.spoken, hasLength(5));
      },
    );

    for (final action in ['mute', 'end', 'sign out', 'dispose']) {
      testWidgets('a pending voice recovery respects $action', (tester) async {
        final pending = Completer<Object>();
        final host = _Host(tester, speak: () => pending.future);
        final state = await _open(tester, steps: turns);
        switch (action) {
          case 'mute':
            state.navigationVoice.toggle();
          case 'end':
            state.navigation.end();
          case 'sign out':
            state.signOut();
          case 'dispose':
            state.dispose();
        }
        pending.complete('refresh');
        await tester.pump();
        if (action == 'mute' || action == 'end') {
          await move(tester, state.gps, 121.0005);
        }
        expect(host.spoken, ['In 150 meters, Turn right', '<stop>']);
        if (action != 'dispose') state.dispose();
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets('only a live stream requests navigation location settings', (
    tester,
  ) async {
    final gps = DeviceLocation();
    final browsing = gps.streamSettings(guidance: false);
    final drive = gps.streamSettings(guidance: true);
    expect(browsing.distanceFilter, 25);
    expect(drive.distanceFilter, 5);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      expect(
        (browsing as AppleSettings).allowBackgroundLocationUpdates,
        isFalse,
      );
      expect(browsing.showBackgroundLocationIndicator, isFalse);
      expect((drive as AppleSettings).allowBackgroundLocationUpdates, isTrue);
      expect(drive.showBackgroundLocationIndicator, isTrue);
      expect(drive.activityType, ActivityType.automotiveNavigation);
    } else {
      expect((drive as AndroidSettings).foregroundNotificationConfig, isNull);
      expect(drive.intervalDuration, const Duration(seconds: 2));
    }
  }, variant: _mobile);

  testWidgets(
    'one lock screen session follows turns and voice across lock and unlock',
    (tester) async {
      final host = _Host(tester);
      final state = await _open(
        tester,
        steps: const [
          RouteStep(
            text: 'Turn right',
            atKm: 0.15,
            type: 'turn',
            modifier: 'right',
          ),
          RouteStep(
            text: 'Turn left',
            atKm: 0.7,
            type: 'turn',
            modifier: 'left',
          ),
        ],
      );
      addTearDown(state.dispose);
      final gps = state.gps;
      expect(host.methods, ['start']);
      expect(host.last['instruction'], 'Turn right');
      expect(host.last['distance'], '150 m');
      expect(host.last['summary'], contains('ETA'));
      expect(
        host.last.keys,
        unorderedEquals([
          'instruction',
          'distance',
          'summary',
          'type',
          'modifier',
        ]),
      );
      state.suspendLocationChecks();
      state.suspendLocationChecks();
      expect(host.spoken.single, contains('Turn right'));
      await tester.pump(const Duration(seconds: 2));
      gps.stream.add(gps.fix(lng: 121.0008));
      await tester.pump();
      expect(host.spoken.last, contains('Turn right'));
      expect(host.last['distance'], '64 m');
      await tester.pump(const Duration(seconds: 2));
      gps.stream.add(gps.fix(lng: 121.002));
      await tester.pump();
      expect(host.spoken.last, contains('Turn left'));
      expect(host.last['instruction'], 'Turn left');
      final count = host.spoken.length;
      await state.resumeDeviceLocation();
      await tester.pump();
      expect(host.spoken, hasLength(count));
      expect(host.methods, ['start', 'update', 'update']);
      expect(gps.modes, [false, true]);
      state.navigation.end();
      await tester.pump();
      expect(host.methods.last, 'stop');
      expect(gps.modes, [false, true, false]);
    },
    variant: _mobile,
  );

  testWidgets(
    'simulation and preview stay private and a late start cannot outlive sign-out',
    (tester) async {
      final response = Completer<bool>();
      final host = _Host(tester, start: () => response.future);
      final state = await _open(tester, start: false);
      final gps = state.gps;
      state.navigation.start(simulate: true);
      state.suspendLocationChecks();
      await state.resumeDeviceLocation();
      state.navigation.end();
      expect(host.events, isEmpty);
      state.navigation.start(simulate: false);
      await tester.pump();
      state.signOut();
      response.complete(true);
      await tester.pump(const Duration(minutes: 1));
      expect(host.methods, ['start', 'stop']);
      expect(gps.stream.hasListener, isFalse);
      expect(gps.requests, isEmpty);
      state.dispose();
      expect(host.methods, ['start', 'stop']);
    },
  );

  testWidgets(
    'background signal loss clears the turn, respects mute and releases GPS on arrival',
    (tester) async {
      final host = _Host(tester);
      final state = await _open(tester);
      addTearDown(state.dispose);
      final gps = state.gps;
      state.navigationVoice.toggle();
      state.suspendLocationChecks();
      await tester.pump(const Duration(seconds: 12));
      expect(gps.requests, hasLength(1));
      await tester.pump(const Duration(seconds: 8));
      expect(state.navigation.phase, TripPhase.paused);
      expect(host.last, {'instruction': 'Locating'});
      gps.stream.add(gps.fix(lng: 121.005));
      await tester.pump();
      expect(host.last['instruction'], 'Destination');
      expect(host.last['summary'], isNotNull);
      expect(state.navigation.progress, closeTo(0.5, 0.01));
      gps.requests.single.complete(gps.fix(age: 5));
      await tester.pump(const Duration(seconds: 10));
      gps.stream.add(gps.fix(lng: _end.lng));
      await tester.pump();
      expect(state.navigation.progress, 1);
      expect(host.methods, ['start', 'update', 'update', 'stop']);
      expect(host.spoken.last, '<stop>');
      expect(host.spoken, hasLength(2));
      expect(gps.stream.hasListener, isFalse);
      await tester.pump(const Duration(minutes: 1));
      expect(gps.requests, hasLength(1));
      await state.resumeDeviceLocation();
      expect(gps.modes, [false, true, false]);
      expect(host.methods.last, 'stop');
    },
    variant: _mobile,
  );

  testWidgets(
    'real movement can reroute behind lock without starting a second drive',
    (tester) async {
      final host = _Host(tester);
      final state = await _open(tester);
      addTearDown(state.dispose);
      final gps = state.gps;
      state.suspendLocationChecks();
      for (final lat in [14.551, 14.5512, 14.5514]) {
        await tester.pump(const Duration(seconds: 2));
        gps.stream.add(gps.fix(lat: lat));
        await tester.pump();
      }
      expect(state.routeService.plans, 2);
      expect(host.events.where((e) => e.method == 'start'), hasLength(1));
      expect(
        host.events.map((e) => e.arguments['instruction']),
        containsAllInOrder(['Checking route', 'Rerouting', 'Destination']),
      );
      expect(host.spoken, contains('Rerouting.'));
      expect(state.navigation.phase, TripPhase.live);
    },
  );

  testWidgets(
    'denied location stops a background drive display without requesting access',
    (tester) async {
      final host = _Host(tester);
      final state = await _open(tester);
      addTearDown(state.dispose);
      final gps = state.gps;
      state.suspendLocationChecks();
      gps.access = LocationAccess.denied;
      await tester.pump(const Duration(seconds: 12));
      expect(state.navigation.phase, TripPhase.paused);
      expect(host.methods, ['start', 'stop']);
      expect(gps.stream.hasListener, isFalse);
      expect(gps.prompts, 1);
      gps.access = LocationAccess.granted;
      await state.resumeDeviceLocation();
      gps.stream.add(gps.fix(lng: 121.001));
      await tester.pump();
      expect(host.methods, ['start', 'stop', 'start']);
      expect(gps.prompts, 1);
    },
  );

  testWidgets(
    'a failed start retries only on a live fix after returning to the app',
    (tester) async {
      var attempts = 0;
      final host = _Host(tester, start: () async => ++attempts > 1);
      final state = await _open(tester);
      addTearDown(state.dispose);
      final gps = state.gps;
      state.suspendLocationChecks();
      await tester.pump(const Duration(seconds: 5));
      gps.stream.add(gps.fix(lng: 121.001));
      await tester.pump();
      expect(host.methods, ['start']);
      await state.resumeDeviceLocation();
      expect(attempts, 1);
      await tester.pump(const Duration(seconds: 1));
      gps.stream.add(gps.fix(lng: 121.0011));
      await tester.pump();
      expect(host.methods, ['start', 'stop', 'start']);
      expect(attempts, 2);
      state.suspendLocationChecks();
      await tester.pump(const Duration(seconds: 12));
      expect(gps.requests, hasLength(1));
    },
  );

  testWidgets(
    'distance updates are limited and a suspect fix hides the turn immediately',
    (tester) async {
      final host = _Host(tester);
      final state = await _open(tester);
      addTearDown(state.dispose);
      final gps = state.gps;
      state.suspendLocationChecks();
      for (var i = 1; i <= 4; i++) {
        await tester.pump(const Duration(seconds: 1));
        gps.stream.add(gps.fix(lng: 121 + i * 0.0003));
        await tester.pump();
      }
      expect(host.methods, ['start', 'update']);
      expect(host.last['distance'], '950 m');
      gps.stream.addError(const FormatException('Unreliable position'));
      await tester.pump();
      expect(host.last, {'instruction': 'Locating'});
    },
  );

  testWidgets(
    'failed service start leaves foreground guidance working and never polls while locked',
    (tester) async {
      final host = _Host(tester, start: () async => false);
      final state = await _open(tester);
      final gps = state.gps;
      expect(state.navigation.phase, TripPhase.live);
      expect(host.spoken, isNotEmpty);
      state.suspendLocationChecks();
      await tester.pump(const Duration(minutes: 1));
      expect(gps.requests, isEmpty);
      expect(host.spoken.last, '<stop>');
      state.dispose();
      expect(host.methods, ['start', 'stop']);
    },
  );

  test('a brief missing speed holds zoom without authorizing a new course', () {
    var time = DateTime.utc(2026);
    final gps = _Gps(() => time);
    DriverFix read(Position p) => gps.accept(p, guidance: true) as DriverFix;
    expect(read(gps.fix(speed: 25, course: 180)).speed, 25);
    time = time.add(const Duration(seconds: 2));
    final missing = read(gps.fix(course: 90));
    expect(missing.speed, 25);
    expect(missing.course, 180);
    expect(missing.movingCourse, isNull);
    expect(missing.accuracyMeters, 6);
    time = time.add(const Duration(seconds: 2));
    expect(read(gps.fix()).speed, isNull);
    time = time.add(const Duration(seconds: 1));
    expect(read(gps.fix(speed: 22)).speed, 22);
    time = time.add(const Duration(seconds: 1));
    expect(read(gps.fix(speed: 0)).speed, 0);
  });

  test('GPS course accepts north, holds at stops and resets after a gap or sign-out', () {
    var time = DateTime.utc(2026);
    final gps = _Gps(() => time);
    DriverFix read(Position position) {
      final fix = gps.accept(position, guidance: true) as DriverFix;
      expect(fix.time, time);
      time = time.add(const Duration(seconds: 1));
      return fix;
    }

    expect(read(gps.fix(speed: 10)).course, isNull);
    expect(read(gps.fix(speed: 10, course: 0)).course, 0);
    expect(read(gps.fix(speed: 10, course: 359)).course, 0);
    expect(read(gps.fix(speed: 0, course: 120)).course, 0);
    expect(read(gps.fix(speed: 1, course: 150)).course, 0);
    expect(read(gps.fix(speed: 12, course: 270)).course, 270);
    expect(
      read(gps.fix(speed: 12, course: 30, courseAccuracy: 80)).course,
      270,
    );
    expect(read(gps.fix(speed: 10, course: double.nan)).course, 270);
    expect(read(gps.fix(speed: 12, speedAccuracy: 20, course: 30)).course, 270);
    time = time.add(const Duration(seconds: 11));
    expect(read(gps.fix(speed: 0, course: 90)).course, 270);
    time = time.add(const Duration(seconds: 11));
    expect(read(gps.fix()).course, 270);
    time = time.add(const Duration(seconds: 11));
    expect(read(gps.fix(lng: 121.001)).course, isNull);
    expect(read(gps.fix(lng: 121.001, speed: 5, course: 60)).course, 60);
    time = time.add(const Duration(seconds: 30));
    expect(read(gps.fix(lng: 121.001)).course, isNull);
    gps.reset();
    expect(read(gps.fix(speed: 10, course: 75)).course, 75);
    gps.reset();
    expect(read(gps.fix()).course, isNull);
  });

  test('only accepted displacement above GPS uncertainty supplies missing course and speed', () {
    var time = DateTime.utc(2026);
    final gps = _Gps(() => time);
    DriverFix read(Position position) =>
        gps.accept(position, guidance: true) as DriverFix;
    expect(read(gps.fix()).course, isNull);
    time = time.add(const Duration(seconds: 1));
    expect(read(gps.fix(lng: 121.00005)).course, isNull);
    time = time.add(const Duration(seconds: 1));
    expect(
      () => read(gps.fix(lng: 121.1, speed: 14, course: 180)),
      throwsFormatException,
    );
    final east = read(gps.fix(lng: 121.0002, speed: -1, course: -1));
    expect(east.course, closeTo(90, 0.01));
    expect(east.movingCourse, east.course);
    expect(east.speed, closeTo(10.76, 0.1));
    time = time.add(const Duration(seconds: 1));
    final west = read(gps.fix(speed: 19, course: 10, courseAccuracy: 60));
    expect(west.course, closeTo(270, 0.01));
    expect(west.speed, 19);
    time = time.add(const Duration(seconds: 1));
    expect(read(gps.fix(lat: 14.5502, speed: 0)).course, 270);
  });

  test(
    'quality gate checks both browse and drive fixes and keeps its good anchor',
    () {
      var time = DateTime.utc(2026);
      final gps = _Gps(() => time);
      for (final guidance in [false, true]) {
        gps.reset();
        final original = gps.fix(accuracy: 60);
        expect(gps.accept(original, guidance: guidance), isNotNull);
        time = time.add(const Duration(seconds: 1));
        for (final bad in [
          gps.fix(accuracy: 60.01),
          gps.fix(accuracy: double.nan),
          gps.fix(accuracy: 0),
          gps.fix(accuracy: -1),
          gps.fix(lat: 91),
          gps.fix(lng: -181),
          gps.fix(lng: double.infinity),
        ]) {
          expect(
            () => gps.accept(bad, guidance: guidance),
            throwsFormatException,
          );
        }
        expect(gps.lastFixAt, original.timestamp);
        expect(gps.accept(gps.fix(), guidance: guidance), isNotNull);
      }
    },
  );

  testWidgets(
    'a silent first fix offers retry and a stream fix still recovers',
    (tester) async {
      final gps = _Gps(tester.binding.clock.now);
      final state = _Driver(gps);
      await state.useDeviceLocation();
      await tester.pump(const Duration(seconds: 20));
      expect(gps.requests, hasLength(1));
      await tester.pump(const Duration(seconds: 8));
      expect(state.locationNeedsRetry, isTrue);
      expect(state.locationIsLive, isFalse);
      gps.stream.add(gps.fix());
      await tester.pump();
      expect(state.locationIsLive, isTrue);
      expect(state.locationNote, isNull);
      await tester.pump(const Duration(minutes: 2));
      expect(gps.requests, hasLength(1));
      state.dispose();
    },
  );

  testWidgets(
    'a stale preview cannot start live or silently start simulation',
    (tester) async {
      final state = await _open(tester, start: false);
      final gps = state.gps;
      await tester.pump(const Duration(seconds: 20));
      gps.requests.single.complete(gps.fix(age: 19));
      await tester.pump();
      expect(state.navigation.liveAvailable, isFalse);
      state.navigation.start(simulate: false);
      expect(state.navigation.phase, TripPhase.preview);
      gps.stream.add(gps.fix(accuracy: 80));
      await tester.pump();
      expect(state.navigation.liveAvailable, isFalse);
      gps.stream.add(gps.fix());
      await tester.pump();
      expect(state.navigation.liveAvailable, isTrue);
      expect(state.routeService.plans, 1);
      state.dispose();
    },
  );

  testWidgets(
    'silent GPS pauses, freezes progress and recovers without switching modes',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      await tester.pump(const Duration(seconds: 2));
      gps.stream.add(gps.fix(lng: 121.001));
      await tester.pump();
      final drive = state.navigation;
      final progress = drive.progress;
      final battery = drive.liveBattery;
      final last = drive.lastFix;
      expect(progress, closeTo(0.1, 0.001));
      await tester.pump(const Duration(seconds: 11));
      expect(gps.requests, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(gps.requests, hasLength(1));
      expect(drive.phase, TripPhase.live);
      await tester.pump(const Duration(seconds: 8));
      expect(drive.phase, TripPhase.paused);
      expect(state.locationIsLive, isFalse);
      expect(state.location, same(last));
      expect(drive.lastFix, same(last));
      expect(drive.progress, progress);
      expect(drive.liveBattery, battery);
      expect(drive.offRoute, isFalse);
      gps.requests.single.complete(gps.fix(lng: 121.008));
      await tester.pump();
      expect(drive.phase, TripPhase.paused);
      gps.stream.add(gps.fix(lng: 121.002));
      await tester.pump();
      expect(drive.phase, TripPhase.live);
      expect(drive.progress, closeTo(0.2, 0.001));
      expect(gps.prompts, 1);
      expect(state.routeService.plans, 1);
      state.dispose();
    },
    variant: _mobile,
  );

  testWidgets(
    'a stationary fresh fix renews the timer and newer stream data wins races',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      await tester.pump(const Duration(seconds: 12));
      gps.requests.single.complete(gps.fix());
      await tester.pump();
      await tester.pump(const Duration(seconds: 11));
      expect(gps.requests, hasLength(1));
      expect(state.navigation.phase, TripPhase.live);
      expect(state.navigation.progress, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(gps.requests, hasLength(2));
      gps.stream.add(gps.fix(lng: 121.001));
      await tester.pump();
      gps.requests.last.completeError(TimeoutException('older request'));
      await tester.pump(const Duration(seconds: 8));
      expect(state.navigation.phase, TripPhase.live);
      expect(state.navigation.progress, closeTo(0.1, 0.001));
      expect(gps.modes, [false, true]);
      state.dispose();
    },
    variant: _mobile,
  );

  testWidgets(
    'duplicate, future and stale positions cannot keep guidance alive',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      await tester.pump(const Duration(seconds: 4));
      gps.stream
        ..add(gps.fix(lng: 121.001, age: 4))
        ..add(gps.fix(lng: 121.002, age: 5))
        ..add(gps.fix(lng: 121.003, age: -20));
      await tester.pump(const Duration(seconds: 8));
      expect(gps.requests, hasLength(1));
      expect(state.navigation.progress, 0);
      gps.requests.single.complete(gps.fix(age: 12));
      await tester.pump();
      expect(state.navigation.phase, TripPhase.paused);
      state.dispose();
    },
  );

  testWidgets(
    'one sudden GPS jump cannot cause arrival, rerouting or battery use',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      final battery = state.navigation.liveBattery;
      await tester.pump(const Duration(seconds: 1));
      gps.stream.add(gps.fix(lng: _end.lng));
      await tester.pump();
      expect(state.navigation.phase, TripPhase.paused);
      expect(state.navigation.progress, 0);
      expect(state.navigation.liveBattery, battery);
      expect(state.location.lng, 121);
      await tester.pump(const Duration(seconds: 1));
      gps.stream.add(gps.fix(lng: 121.0003));
      await tester.pump();
      expect(state.navigation.phase, TripPhase.live);
      expect(state.navigation.progress, closeTo(0.03, 0.001));
      expect(state.routeService.plans, 1);
      state.dispose();
    },
  );

  testWidgets(
    'closed stream reconnects without a prompt, then limits repeated failures',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      await gps.stream.close();
      await tester.pump();
      expect(state.navigation.phase, TripPhase.paused);
      await tester.pump(const Duration(seconds: 2));
      expect(gps.modes, [false, true, true]);
      gps.stream.add(gps.fix(lng: 121.0003));
      await tester.pump();
      expect(state.navigation.phase, TripPhase.live);
      for (final delay in [2, 5, 15]) {
        await gps.stream.close();
        await tester.pump();
        await tester.pump(Duration(seconds: delay));
      }
      await gps.stream.close();
      await tester.pump();
      await tester.pump(const Duration(minutes: 2));
      expect(gps.modes, hasLength(6));
      expect(state.locationNeedsRetry, isTrue);
      expect(gps.prompts, 1);
      state.dispose();
    },
  );

  testWidgets('revoked access pauses guidance and awaits a settings change', (
    tester,
  ) async {
    final state = await _open(tester);
    final gps = state.gps;
    gps.access = LocationAccess.off;
    await tester.pump(const Duration(seconds: 12));
    expect(gps.requests, isEmpty);
    expect(gps.stream.hasListener, isFalse);
    expect(state.locationAccess, LocationAccess.off);
    expect(state.navigation.phase, TripPhase.paused);
    gps.access = LocationAccess.granted;
    await state.resumeDeviceLocation();
    gps.stream.add(gps.fix(lng: 121.0003));
    await tester.pump();
    expect(state.navigation.phase, TripPhase.live);
    expect(gps.prompts, 1);
    state.dispose();
  });

  testWidgets(
    'a short interruption keeps the stream and a long one requires a fresh fix',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      state.suspendLocationChecks();
      await tester.pump(const Duration(seconds: 3));
      await state.resumeDeviceLocation();
      expect(state.navigation.phase, TripPhase.live);
      expect(gps.modes, [false, true]);
      expect(gps.requests, isEmpty);
      state.suspendLocationChecks();
      await tester.pump(const Duration(minutes: 1));
      expect(gps.requests, isEmpty);
      await state.resumeDeviceLocation();
      await tester.pump();
      expect(state.navigation.phase, TripPhase.paused);
      expect(state.locationIsLive, isFalse);
      gps.stream.add(gps.fix(age: 18, lng: 121.005));
      await tester.pump();
      expect(state.navigation.phase, TripPhase.paused);
      gps.requests.single.complete(gps.fix(lng: 121.001));
      await tester.pump();
      expect(state.navigation.phase, TripPhase.live);
      expect(state.navigation.progress, closeTo(0.1, 0.001));
      expect(gps.modes, [false, true]);
      expect(gps.prompts, 1);
      state.dispose();
    },
    variant: _mobile,
  );

  testWidgets('clearing a preview cancels a scheduled reconnect', (
    tester,
  ) async {
    final state = await _open(tester, start: false);
    final gps = state.gps;
    await gps.stream.close();
    await tester.pump();
    expect(state.locationNeedsRetry, isTrue);
    state.navigation.clear();
    await tester.pump(const Duration(minutes: 1));
    expect(state.navigation.phase, TripPhase.idle);
    expect(gps.modes, [false]);
    expect(gps.requests, isEmpty);
    state.dispose();
  });

  testWidgets(
    'a recovery check after disposal cannot publish or keep a timer',
    (tester) async {
      final state = await _open(tester);
      final gps = state.gps;
      await tester.pump(const Duration(seconds: 12));
      state.dispose();
      gps.requests.single.complete(gps.fix());
      await tester.pump(const Duration(minutes: 1));
      expect(gps.lastFixAt, isNull);
      expect(gps.stream.hasListener, isFalse);
      expect(gps.requests, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'simulation, background and sign-out invalidate outstanding checks',
    (tester) async {
      final state = await _open(tester, start: false);
      final gps = state.gps;
      await tester.pump(const Duration(seconds: 20));
      state.navigation.start(simulate: true);
      gps.requests.single.complete(gps.fix(lng: 121.004));
      await tester.pump(const Duration(minutes: 1));
      expect(state.navigation.phase, TripPhase.simulation);
      expect(state.location.lng, 121);
      expect(gps.requests, hasLength(1));
      state.navigation.end();
      state.suspendLocationChecks();
      await tester.pump(const Duration(minutes: 1));
      expect(gps.requests, hasLength(1));
      await state.resumeDeviceLocation();
      await tester.pump(const Duration(milliseconds: 1));
      expect(gps.requests, hasLength(2));
      state.signOut();
      gps.requests.last.complete(gps.fix());
      await tester.pump(const Duration(minutes: 1));
      expect(gps.stream.hasListener, isFalse);
      expect(gps.lastFixAt, isNull);
      expect(state.locationIsLive, isFalse);
      expect(state.navigation.phase, TripPhase.idle);
      state.dispose();
    },
  );
}
