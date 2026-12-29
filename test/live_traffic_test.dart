import 'dart:async';

import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_guidance.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:evyahe/state/carplay_navigation.dart';
import 'package:evyahe/state/navigation_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mapbox_test.dart' show encode;

const start = Place('Start', 14.55, 121);
const end = Place('End', 14.55, 121.05);
Place at(double km) => Place('GPS', 14.55, 121 + km / 100);

Map<String, dynamic> road(double from, double minutes, {bool detour = false}) =>
    {
      'geometry': encode([
        at(from),
        if (detour) const Place('', 14.56, 121.03),
        end,
      ]),
      'km': 5 - from,
      'legs': [
        {'km': 5 - from, 'minutes': minutes},
      ],
      'steps': [
        {'text': 'Turn left', 'type': 'turn', 'at_km': 3.0},
      ],
    };

class _Drive extends AppState {
  _Drive() {
    signIn(demoAccounts.first);
    me.vehicle = null;
    location = start;
    locationIsLive = true;
  }

  DateTime clock = DateTime.utc(2026);
  @override
  DateTime get now => clock;
  final calls = <Map<String, dynamic>>[];
  final replies = <Completer<Map<String, dynamic>>>[];

  @override
  late final MapboxRouteService routeService = MapboxRouteService((
    name,
    body,
  ) async {
    expectSync(name, MapboxRouteService.function);
    calls.add(body);
    if (calls.length == 1) {
      return {
        'routes': [road(0, 15)],
      };
    }
    final reply = Completer<Map<String, dynamic>>();
    replies.add(reply);
    return reply.future;
  });

  void fix(double km, {int seconds = 0}) {
    clock = clock.add(Duration(seconds: seconds));
    location = at(km);
    locationIsLive = true;
    notifyListeners();
  }

  void loseSignal() {
    locationIsLive = false;
    notifyListeners();
  }

  void offRoute() {
    location = const Place('Other street', 14.551, 121.01);
    notifyListeners();
  }
}

Future<_Drive> _driving(WidgetTester tester, {bool simulate = false}) async {
  final state = _Drive();
  addTearDown(state.dispose);
  state.navigation.open(end);
  await tester.pump();
  state.navigation.start(simulate: simulate);
  expect(
    state.navigation.phase,
    simulate ? TripPhase.simulation : TripPhase.live,
  );
  return state;
}

void main() {
  testWidgets(
    'traffic adjusts CarPlay arrival and cue time without replaying voice',
    (tester) async {
      const car = MethodChannel('ph.evyahe/carplay_navigation');
      const voice = MethodChannel('ph.evyahe/navigation_voice');
      final updates = <Map<Object?, Object?>>[];
      final spoken = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(car, (call) async {
        if (call.method == 'update') {
          updates.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      });
      messenger.setMockMethodCallHandler(voice, (call) async {
        if (call.method == 'speak') spoken.add(call.arguments as String);
        return true;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(car, null);
        messenger.setMockMethodCallHandler(voice, null);
      });
      final state = await _driving(tester);
      final link = CarPlayNavigation(state)..attach();
      addTearDown(link.dispose);
      await messenger.handlePlatformMessage(
        car.name,
        car.codec.encodeMethodCall(const MethodCall('connected', true)),
        null,
      );
      state.fix(1, seconds: 300);
      await tester.pump();
      final before = List.of(spoken);
      expect(before, isNotEmpty);
      expect(updates.last['seconds'], closeTo(12 * 60, 0.01));
      expect(updates.last['cueSeconds'], closeTo(6 * 60, 0.01));
      state.replies.single.complete({
        'routes': [road(1, 24)],
      });
      await tester.pump();
      expect(updates.last['seconds'], closeTo(24 * 60, 0.01));
      expect(updates.last['cueSeconds'], closeTo(12 * 60, 0.01));
      expect(updates.last['instruction'], 'Turn left');
      expect(updates.last.containsKey('path'), isFalse);
      expect(spoken, before);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'traffic updates the selected road from the request position without switching roads',
    (tester) async {
      final state = await _driving(tester);
      final session = state.navigation;
      final selected = session.option;
      state.fix(1, seconds: 180);
      expect(state.calls, hasLength(1));
      state.fix(1.5, seconds: 120);
      expect(state.calls, hasLength(2));
      expect(state.calls.last['routes'], [
        [
          [121.015, 14.55],
          [121.05, 14.55],
        ],
      ]);
      state.fix(2, seconds: 4);
      expect(state.calls, hasLength(2));
      state.replies.single.complete({
        'routes': [
          {
            ...road(1.5, 6, detour: true),
            'alternatives': [road(1.5, 21)],
          },
        ],
      });
      await tester.pump();
      expect(session.phase, TripPhase.live);
      expect(session.option, same(selected));
      expect(session.progress, closeTo(0.4, 1e-6));
      expect(session.guidance.remainingMinutes, closeTo(18, 1e-6));
      expect(session.guidance.maneuver!.km, closeTo(1, 1e-6));
      state.fix(2.5, seconds: 10);
      expect(session.guidance.remainingMinutes, closeTo(15, 1e-6));
      session.end();
      expect(session.guidance.traffic, isNull);
      expect(session.option!.driveMinutes, 15);
    },
  );

  testWidgets(
    'a sustained delay allows an earlier check and failures are rate limited',
    (tester) async {
      final state = await _driving(tester);
      state.fix(0.1, seconds: 179);
      expect(state.calls, hasLength(1));
      state.fix(0.1, seconds: 1);
      expect(state.calls, hasLength(2));
      state.replies.single.complete({
        'routes': [road(0.1, 25)],
      });
      await tester.pump();
      expect(state.navigation.guidance.remainingMinutes, closeTo(25, 1e-6));
      state.fix(0.1, seconds: 180);
      state.replies.last.completeError(TimeoutException('offline'));
      await tester.pump();
      state.fix(0.1, seconds: 179);
      expect(state.calls, hasLength(3));
      expect(state.navigation.guidance.remainingMinutes, closeTo(25, 1e-6));
      expect(state.navigation.reroute, RerouteStatus.idle);
      expect(state.navigation.phase, TripPhase.live);
    },
  );

  for (final event in [
    'lost GPS',
    'off route',
    'background',
    'end',
    'arrival',
    'sign out',
    'timeout',
  ]) {
    testWidgets('a late ETA is ignored after $event', (tester) async {
      final state = await _driving(tester);
      final session = state.navigation;
      state.fix(1, seconds: 300);
      final pending = state.replies.single;
      switch (event) {
        case 'lost GPS':
          state.loseSignal();
          state.fix(1.1);
        case 'off route':
          state.offRoute();
          state.fix(1.1);
        case 'background':
          state.suspendLocationChecks();
          await state.resumeDeviceLocation();
        case 'end':
          session.end();
        case 'arrival':
          state.fix(5);
        case 'sign out':
          state.signOut();
        case 'timeout':
          await tester.pump(const Duration(seconds: 13));
      }
      final phase = session.phase;
      pending.complete({
        'routes': [road(1, 80)],
      });
      await tester.pump();
      expect(session.phase, phase);
      if (session.option != null) expect(session.guidance.traffic, isNull);
      expect(state.calls, hasLength(2));
    });
  }

  for (final mode in ['simulation', 'background', 'near arrival']) {
    testWidgets('no traffic requests during $mode', (tester) async {
      final state = await _driving(tester, simulate: mode == 'simulation');
      if (mode == 'background') state.suspendLocationChecks();
      state.fix(mode == 'near arrival' ? 4.95 : 1, seconds: 600);
      expect(state.calls, hasLength(1));
    });
  }

  test(
    'traffic checks keep charging waypoints and all pending charge time',
    () async {
      final station = SeedData(DateTime.utc(2026)).stations.first;
      final stop = ChargingStop(
        station: station,
        kmFromPrevious: 2,
        arriveBattery: 20,
        chargeToPct: 80,
        chargeMinutes: 25,
      );
      final selected = RouteOption(
        label: 'Via station',
        points: [start, at(2), end],
        km: 5,
        driveMinutes: 15,
        feasible: true,
        estimated: false,
        stops: [stop],
      );
      final calls = <Map<String, dynamic>>[];
      final service = MapboxRouteService((_, body) async {
        calls.add(body);
        return {
          'routes': [
            {
              'geometry': encode([at(1), at(2), end]),
              'legs': [
                {'km': 1, 'minutes': 8},
                {'km': 3, 'minutes': 12},
              ],
            },
          ],
        };
      });
      final times = await service.remainingLegMinutes(
        route: selected,
        origin: at(1),
        destination: end,
        traveledKm: 1,
      );
      expect(times, [8, 12]);
      expect(calls.single['alternatives'], false);
      expect(calls.single['routes'], [
        [
          [121.01, 14.55],
          [station.lng, station.lat],
          [121.05, 14.55],
        ],
      ]);
      RouteGuidance guidance(double km) => RouteGuidance(
        selected,
        km / 5,
        80,
        traffic: (fromKm: 1.0, minutes: times!),
      );
      expect(guidance(1.5).remainingDriveMinutes, 16);
      expect(guidance(1.5).remainingMinutes, 41);
      expect(guidance(2).remainingMinutes, 37);
      expect(guidance(3).remainingMinutes, 8);
      expect(guidance(5).remainingMinutes, 0);
    },
  );

  testWidgets('invalid times and different roads preserve the previous ETA', (
    tester,
  ) async {
    final state = await _driving(tester);
    for (final invalid in [
      road(1, -1),
      road(1, double.nan),
      road(1, 20, detour: true),
      road(3, 10),
      {...road(1, 15), 'geometry': '??'},
      {'error': 'limit reached'},
    ]) {
      state.fix(1, seconds: 300);
      state.replies.last.complete({
        'routes': [invalid],
      });
      await tester.pump();
      expect(state.navigation.guidance.remainingMinutes, closeTo(12, 1e-6));
      expect(state.navigation.phase, TripPhase.live);
    }
  });
}
