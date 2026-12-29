import 'dart:async';
import 'dart:math' as math;

import 'package:evyahe/core/location/device_location.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_comparison.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:evyahe/state/navigation_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' show Position;

/// Encodes points the way Mapbox does, to build fake replies.
String encode(List<Place> points, {int precision = 6}) {
  final factor = math.pow(10, precision);
  final out = StringBuffer();
  var lastLat = 0, lastLng = 0;
  void put(int v) {
    var x = v < 0 ? ~(v << 1) : v << 1;
    while (x >= 0x20) {
      out.writeCharCode((0x20 | (x & 0x1f)) + 63);
      x >>= 5;
    }
    out.writeCharCode(x + 63);
  }

  for (final p in points) {
    final lat = (p.lat * factor).round(), lng = (p.lng * factor).round();
    put(lat - lastLat);
    put(lng - lastLng);
    lastLat = lat;
    lastLng = lng;
  }
  return out.toString();
}

class _RoadState extends AppState {
  _RoadState(CallFunction call) : routeService = MapboxRouteService(call) {
    signIn(demoAccounts.first);
  }

  @override
  final MapboxRouteService routeService;

  void fix(Place p) {
    location = p;
    locationIsLive = true;
    notifyListeners();
  }
}

class _RecordedLocation extends DeviceLocation {
  @override
  Stream<Position> positionUpdates({bool guidance = false}) {
    final now = DateTime.now();
    Position fix(int age, double lat, {double accuracy = 8}) => Position(
      latitude: lat,
      longitude: 121,
      timestamp: now.subtract(Duration(seconds: age)),
      accuracy: accuracy,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );
    return Stream.fromIterable([
      fix(90, 14),
      fix(5, 15),
      fix(10, 16),
      if (guidance) fix(2, 16, accuracy: 500),
      fix(1, guidance ? 15.0001 : 17),
    ]);
  }
}

class FakeLocation extends DeviceLocation {
  FakeLocation(this.access);

  LocationAccess access;
  int prompts = 0;
  int checks = 0;
  final positions = StreamController<Place>();

  @override
  Future<LocationAccess> request() async {
    prompts++;
    return access;
  }

  @override
  Future<LocationAccess> check() async {
    checks++;
    return access;
  }

  @override
  Stream<Place> watch({bool guidance = false}) => positions.stream;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 11, 16, 12);
  final seed = SeedData(now);
  final atto = SeedData.vehicles.first;
  const origin = SeedData.userPlace;
  final batangas = SeedData.places[10];

  group('polyline', () {
    test('decodes the reference example at precision 5', () {
      final points = decodePolyline(
        '_p~iF~ps|U_ulLnnqC_mqNvxq`@',
        precision: 5,
      );
      expect(points.map((p) => [p.lat, p.lng]).toList(), [
        [38.5, -120.2],
        [40.7, -120.95],
        [43.252, -126.453],
      ]);
    });

    test('round-trips at precision 6 and rejects garbage', () {
      final line = [origin, batangas];
      final back = decodePolyline(encode(line));
      expect(back.first.lat, closeTo(origin.lat, 1e-6));
      expect(back.last.lng, closeTo(batangas.lng, 1e-6));
      expect(decodePolyline('~'), isEmpty);
    });
  });

  group('MapboxRouteService', () {
    // A road route for each requested candidate, [factor] times the
    // straight-line distance of each leg.
    Map<String, dynamic> roads(Map<String, dynamic> body, double factor) {
      final routes = body['routes'] as List;
      return {
        'routes': [
          for (final r in routes)
            () {
              final pts = [
                for (final c in r as List)
                  Place('', (c as List)[1] as double, c[0] as double),
              ];
              final legs = [
                for (var i = 0; i < pts.length - 1; i++)
                  {
                    'km': _km(pts[i], pts[i + 1]) * factor,
                    'minutes': _km(pts[i], pts[i + 1]) * factor * 1.5,
                  },
              ];
              final km = legs.fold<double>(0, (a, l) => a + (l['km']!));
              return {
                'km': km,
                'minutes': km * 1.5,
                'legs': legs,
                'geometry': encode(pts),
                'steps': [
                  {'text': 'Head south on EDSA', 'type': 'depart', 'at_km': 0},
                  {
                    'text': 'Turn right onto SLEX',
                    'type': 'turn',
                    'modifier': 'right',
                    'at_km': 5,
                  },
                ],
              };
            }(),
        ],
      };
    }

    test('live reroutes send the latest GPS origin and keep road guidance on an offline fallback', () async {
      final calls = <Map<String, dynamic>>[];
      final state = _RoadState((name, body) async {
        calls.add(body);
        if (calls.length == 2) throw TimeoutException('offline');
        return roads(body, 1.2);
      });
      addTearDown(state.dispose);
      const start = Place('Start', 14.55, 121);
      const end = Place('End', 14.55, 121.05);
      state.fix(start);
      final session = state.navigation;
      session.open(end);
      await pumpEventQueue();
      final original = session.option!;
      session.start(simulate: false);
      for (final lat in [14.551, 14.552, 14.553]) {
        state.fix(Place('GPS', lat, 121.01));
      }
      await pumpEventQueue();
      expect(calls, hasLength(2));
      expect((calls.last['routes'] as List).first, [
        [121.01, 14.553],
        [end.lng, end.lat],
      ]);
      expect(session.reroute, RerouteStatus.unavailable);
      expect(session.option, same(original));
      state.fix(const Place('GPS', 14.554, 121.01));
      session.retryReroute();
      await pumpEventQueue();
      expect(calls, hasLength(3));
      expect(session.phase, TripPhase.live);
      expect(session.option!.estimated, isFalse);
      expect(session.option!.points.first.lat, closeTo(14.554, 1e-6));
      expect(session.option!.nextStepAt(0)!.step.text, 'Turn right onto SLEX');
      expect(session.plan!.destination, same(end));
    });

    Future<List<RouteOption>> plan(CallFunction call, {double battery = 80}) =>
        MapboxRouteService(call).plan(
          origin: origin,
          destination: batangas,
          vehicle: atto,
          batteryPct: battery,
          stations: seed.stations,
          now: now,
        );

    Map<String, dynamic> candidate(double km, double time, double bend) => {
      'km': km,
      'geometry': encode([origin, Place('', 14.15, bend), batangas]),
      'summary': 'Road $bend',
      'legs': [
        {'km': km, 'minutes': time},
      ],
      'steps': [
        {
          'text': 'Turn at $bend',
          'at_km': 1.25,
          'type': 'turn',
          'modifier': 'left',
        },
      ],
    };

    Future<List<RouteOption>> compare(
      Map<String, dynamic> road, {
      Vehicle? vehicle,
    }) =>
        MapboxRouteService((name, body) async {
          expect(body['alternatives'], isTrue);
          expect(body['routes'], hasLength(1));
          return {
            'routes': [road],
          };
        }).plan(
          origin: origin,
          destination: batangas,
          vehicle: vehicle,
          batteryPct: 80,
          stations: const [],
          now: now,
        );

    test('direct alternatives use their own road, guidance, time and reserve check', () async {
      final options = await compare({
        ...candidate(110, 125, 121.1),
        'alternatives': [candidate(120, 112, 121.2), candidate(450, 90, 121.3)],
      }, vehicle: atto);
      expect(options, hasLength(3));
      final fast = options[1];
      expect(fast.estimated, isFalse);
      expect(fast.minutes, 112);
      expect(fast.roadSummary, 'Road 121.2');
      expect(fast.km, 120);
      expect(fast.points[1].lng, closeTo(121.2, 1e-6));
      expect(fast.nextStepAt(0)!.step.text, 'Turn at 121.2');
      expect(fast.batteryOnArrival, lessThan(options.first.batteryOnArrival!));
      expect(options.last.feasible, isFalse);
      expect(RouteComparison(options, now).recommended, fast);
    });

    test(
      'mixed results respect the card limit and retain a charging choice',
      () async {
        var calls = 0;
        final options = await plan((_, body) async {
          calls++;
          final response = roads(body, 1.2);
          final direct = (response['routes'] as List).first as Map;
          return {
            'routes': [
              {
                ...direct,
                'alternatives': [
                  candidate(106, 95, 121.2),
                  candidate(107, 99, 121.3),
                ],
              },
              ...(response['routes'] as List).skip(1),
            ],
          };
        });
        expect(calls, 1);
        expect(options, hasLength(3));
        expect(options.any((o) => o.stops.isNotEmpty && o.feasible), isTrue);
        expect(RouteComparison(options, now).recommended!.minutes, 95);
      },
    );

    test('skips duplicate roads and rejects invalid alternative legs or geometry locally', () async {
      final main = candidate(110, 125, 121.1);
      for (final invalid in [
        {...candidate(120, 110, 121.2), 'geometry': '~'},
        {...candidate(120, 110, 121.2), 'legs': 'not a list'},
        candidate(120, -5, 121.2),
        {...candidate(120, 110, 121.2), 'km': 10},
        {
          ...candidate(120, 110, 121.2),
          'steps': [null],
        },
      ]) {
        final result = await compare({
          ...main,
          'alternatives': [main, invalid],
        });
        expect(result.single.estimated, isFalse);
        expect(result.single.km, 110);
      }
    });

    test(
      'a valid alternative survives a malformed primary without a vehicle',
      () async {
        final result = await compare({
          'legs': null,
          'alternatives': [candidate(110, 95, 121.1)],
        });
        expect(result.single.estimated, isFalse);
        expect(result.single.batteryOnArrival, isNull);
        expect(result.single.driveMinutes, 95);
      },
    );

    test(
      'a failed charger route retains its estimate alongside valid roads',
      () async {
        final result = await plan((_, body) async {
          final response = roads(body, 1.25);
          final routes = response['routes'] as List;
          return {
            'routes': [
              routes.first,
              for (final _ in routes.skip(1)) {'error': 'Unavailable'},
            ],
          };
        });
        expect(result.first.estimated, isFalse);
        expect(result.last.estimated, isTrue);
        expect(RouteComparison(result, now).recommended, result.first);
      },
    );

    test('uses road distances, lines and steps', () async {
      late Map<String, dynamic> sent;
      final options = await plan((name, body) async {
        expect(name, 'mapbox-directions');
        sent = body;
        return roads(body, 1.2);
      });
      final direct = options.firstWhere((o) => o.stops.isEmpty);
      expect(direct.estimated, isFalse);
      expect(direct.km, closeTo(_km(origin, batangas) * 1.2, 0.01));
      expect(direct.steps.map((s) => s.text), contains('Turn right onto SLEX'));
      expect(direct.nextStepAt(0)!.step.text, 'Turn right onto SLEX');
      // Each candidate is requested as start, stops, destination.
      expect((sent['routes'] as List).length, options.length);
    });

    test('recomputes battery at every stop from the road legs', () async {
      final options = await plan(
        (_, body) async => roads(body, 1.25),
        battery: 25,
      );
      final withStop = options.firstWhere((o) => o.stops.isNotEmpty);
      expect(withStop.legDriveMinutes, hasLength(withStop.stops.length + 1));
      final stop = withStop.stops.first;
      expect(
        withStop.legDriveMinutes.first,
        closeTo(stop.kmFromPrevious * 1.5, 1e-6),
      );
      final expected =
          25 - stop.kmFromPrevious * atto.kwhPerKm / atto.batteryKwh * 100;
      expect(stop.arriveBattery, closeTo(expected, 1e-6));
      expect(withStop.estimated, isFalse);
    });

    test('a long road detour can make an option infeasible', () async {
      final options = await plan(
        (_, body) async => roads(body, 3),
        battery: 40,
      );
      expect(options.where((o) => !o.feasible), isNotEmpty);
      expect(options.firstWhere((o) => !o.feasible).note, isNotNull);
    });

    test('falls back to estimates when routing fails', () async {
      final options = await plan((_, _) async => throw Exception('offline'));
      expect(options, isNotEmpty);
      expect(options.every((o) => o.estimated), isTrue);
    });
  });

  test('progress follows the nearest point on the line', () {
    final o = RouteOption(
      label: 'Direct',
      points: const [Place('', 14.0, 121.0), Place('', 14.0, 121.2)],
      km: 21.6,
      driveMinutes: 30,
      feasible: true,
    );
    expect(o.progressOf(const Place('', 14.01, 121.1)), closeTo(0.5, 0.01));
    expect(o.progressOf(const Place('', 13.9, 120.9)), 0);
  });

  group('device location', () {
    test('a poor-accuracy guidance fix signals a pause without terminating the stream', () async {
      final events = <Object>[];
      await _RecordedLocation()
          .watch(guidance: true)
          .handleError((Object e) {
            events.add('paused');
          })
          .forEach((p) => events.add(p.lat));
      expect(events, [15, 'paused', 15.0001]);
    });

    test('cached and out-of-order device fixes are ignored', () async {
      final fixes = await _RecordedLocation().watch().toList();
      expect(fixes.map((p) => p.lat), [15, 17]);
    });

    test(
      'permission recovery checks Settings without prompting again',
      () async {
        final fake = FakeLocation(LocationAccess.denied);
        final state = AppState()..deviceLocation = fake;
        addTearDown(state.dispose);
        await state.resumeDeviceLocation();
        expect(fake.checks, 0);
        await Future.wait([
          state.useDeviceLocation(),
          state.useDeviceLocation(),
        ]);
        expect(fake.prompts, 1);
        fake.access = LocationAccess.granted;
        await state.resumeDeviceLocation();
        expect(fake.checks, 1);
        expect(fake.prompts, 1);
        expect(state.locationIsLive, isFalse);
        fake.positions.add(const Place('GPS', 14.65, 121.05));
        await pumpEventQueue();
        expect(state.locationIsLive, isTrue);
        fake.access = LocationAccess.off;
        await state.resumeDeviceLocation();
        expect(fake.positions.hasListener, isFalse);
        expect(state.locationIsLive, isFalse);
        expect(state.locationNote, contains('off'));
      },
    );

    test(
      'stream errors, recovery and closure never leave a false live fix',
      () async {
        final fake = FakeLocation(LocationAccess.granted);
        final state = AppState()..deviceLocation = fake;
        addTearDown(state.dispose);
        await state.useDeviceLocation();
        const last = Place('GPS', 14.65, 121.05);
        fake.positions.add(last);
        fake.positions.addError(StateError('no signal'));
        await pumpEventQueue();
        expect(state.location, same(last));
        expect(state.locationIsLive, isFalse);
        expect(state.locationNote, contains('retry'));
        fake.positions.add(last);
        await pumpEventQueue();
        expect(state.locationIsLive, isTrue);
        await fake.positions.close();
        expect(state.locationIsLive, isFalse);
        final replacement = FakeLocation(LocationAccess.granted);
        state.deviceLocation = replacement;
        await state.retryDeviceLocation();
        replacement.positions.add(last);
        await pumpEventQueue();
        expect(state.locationIsLive, isTrue);
        state.signOut();
        expect(replacement.positions.hasListener, isFalse);
        expect(state.locationIsLive, isFalse);
      },
    );

    test(
      'disposing while permission is pending cannot start a new stream',
      () async {
        final fake = FakeLocation(LocationAccess.granted);
        final state = AppState()..deviceLocation = fake;
        final pending = state.useDeviceLocation();
        state.dispose();
        await pending;
        expect(fake.positions.hasListener, isFalse);
      },
    );

    test('returning from the accuracy dialog does not restart a pending or declined stream', () async {
      final fake = FakeLocation(LocationAccess.granted);
      final state = AppState()..deviceLocation = fake;
      addTearDown(state.dispose);
      await state.useDeviceLocation();
      await state.resumeDeviceLocation();
      expect(fake.positions.hasListener, isTrue);
      fake.positions.addError(StateError('accuracy declined'));
      await pumpEventQueue();
      await state.resumeDeviceLocation();
      expect(fake.checks, 2);
      expect(fake.positions.hasListener, isTrue);
      expect(fake.prompts, 1);
      expect(state.locationNote, contains('retry'));
      fake.access = LocationAccess.denied;
      await state.resumeDeviceLocation();
      expect(state.locationAccess, LocationAccess.denied);
      expect(fake.positions.hasListener, isFalse);
    });

    test('in Luzon, the device position is used', () async {
      final fake = FakeLocation(LocationAccess.granted);
      final state = AppState()..deviceLocation = fake;
      await state.useDeviceLocation();
      fake.positions.add(const Place('Your location', 14.65, 121.05));
      await pumpEventQueue();
      expect(state.locationIsLive, isTrue);
      expect(state.location.lat, 14.65);
      expect(state.locationNote, isNull);
    });

    test('outside Luzon, the Makati point stays and is explained', () async {
      final fake = FakeLocation(LocationAccess.granted);
      final state = AppState()..deviceLocation = fake;
      await state.useDeviceLocation();
      fake.positions.add(const Place('Your location', 37.33, -122.03));
      await pumpEventQueue();
      expect(state.locationIsLive, isFalse);
      expect(state.location.name, SeedData.userPlace.name);
      expect(state.locationNote, contains('outside Luzon'));
    });

    test('denied permission keeps the Makati point', () async {
      final state = AppState()
        ..deviceLocation = FakeLocation(LocationAccess.denied);
      await state.useDeviceLocation();
      expect(state.locationIsLive, isFalse);
      expect(state.locationNote, contains('Settings'));
    });
  });

  group('route here', () {
    test('a station hands its place to the Route tab once', () {
      final state = AppState();
      var notified = 0;
      state.addListener(() => notified++);
      const place = Place('SM North EDSA', 14.6566, 121.0296);
      state.requestRoute(place);
      expect(notified, 1);
      expect(state.routeRequest, place);
      expect(state.takeRouteRequest(), place);
      expect(state.routeRequest, isNull);
      expect(state.takeRouteRequest(), isNull);
    });
  });
}

/// Flat-earth distance for the fake replies; only consistency matters.
double _km(Place a, Place b) {
  final dLat = (b.lat - a.lat) * 111.0;
  final dLng = (b.lng - a.lng) * 111.0 * math.cos(a.lat * math.pi / 180);
  return math.sqrt(dLat * dLat + dLng * dLng);
}
