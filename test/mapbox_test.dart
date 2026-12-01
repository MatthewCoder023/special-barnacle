import 'dart:async';
import 'dart:math' as math;

import 'package:evyahe/core/location/device_location.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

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

class FakeLocation extends DeviceLocation {
  FakeLocation(this.access);

  final LocationAccess access;
  final positions = StreamController<Place>();

  @override
  Future<LocationAccess> request() async => access;

  @override
  Stream<Place> watch() => positions.stream;
}

void main() {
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

    Future<List<RouteOption>> plan(CallFunction call, {double battery = 80}) =>
        MapboxRouteService(call).plan(
          origin: origin,
          destination: batangas,
          vehicle: atto,
          batteryPct: battery,
          stations: seed.stations,
          now: now,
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
      final stop = withStop.stops.first;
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
