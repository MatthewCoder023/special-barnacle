import 'package:evyahe/data/models.dart';
import 'package:evyahe/domain/charging_rules.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_comparison.dart';
import 'package:evyahe/domain/route_guidance.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/domain/trip_plan.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mapbox_test.dart' show encode;

const _car = Vehicle(
  brand: 'Test',
  model: '100 km',
  type: VehicleType.bev,
  connectors: [ConnectorType.type2],
  batteryKwh: 20,
  kwhPerKm: 0.2,
);
final _now = DateTime(2026, 12, 1, 12);
const _start = Place('Start', 14, 121);

// One percent per km. Place test stations at precise offline leg distances.
Place _point(double km, [double offset = 0]) =>
    Place('Point $km', 14 + km / Geo.roadKm(14, 121, 15, 121), 121 + offset);

Station _station(
  String id,
  double km, {
  double offset = 0,
  double kw = 10,
  bool down = false,
  int waiting = 0,
}) {
  final point = _point(km, offset);
  return Station(
    id: id,
    name: id,
    operator: 'Operator',
    address: '',
    city: '',
    lat: point.lat,
    lng: point.lng,
    fee: '',
    feeDate: _now,
    hours: '',
    parking: '',
    source: '',
    sourceDate: _now,
    connectors: [
      const StationConnector(ConnectorType.ccs2, 150),
      StationConnector(ConnectorType.type2, kw),
    ],
    reports: [StatusReport(userId: 'driver', working: !down, createdAt: _now)],
    checkIns: [
      for (var i = 0; i < waiting; i++)
        CheckIn(userId: '$i', charging: false, createdAt: _now),
    ],
  );
}

Future<List<RouteOption>> _plan(
  List<Station> stations, {
  double km = 90,
  double battery = 50,
  double reserve = 10,
  double target = 80,
  RouteService service = const EstimatedRouteService(),
}) => service.plan(
  origin: _start,
  destination: _point(km),
  vehicle: _car,
  batteryPct: battery,
  stations: stations,
  now: _now,
  reservePct: reserve,
  chargeToPct: target,
);

Map<String, dynamic> _road(List<Place> points, List<double> legs) => {
  'geometry': encode(points),
  'km': legs.reduce((a, b) => a + b),
  'legs': [
    for (final km in legs) {'km': km, 'minutes': km},
  ],
  'steps': [
    {'text': 'Continue', 'at_km': 1},
  ],
};

void main() {
  group('charging recommendations and the way back', () {
    RouteComparison compare(
      List<RouteOption> routes,
      List<Station> stations, {
      double km = 40,
      double reserve = 10,
    }) => RouteComparison(
      routes,
      _now,
      vehicle: _car,
      destination: _point(km),
      stations: stations,
      reservePct: reserve,
    );

    Recommendation nearby(
      List<Station> stations,
      double battery, {
      double reserve = 10,
    }) => ChargingRules.recommend(
      vehicle: _car,
      lat: _start.lat,
      lng: _start.lng,
      now: _now,
      batteryPct: battery,
      stations: stations,
      reservePct: reserve,
    );

    test(
      'a top-up can preserve a return without making the direct trip invalid',
      () async {
        final stations = [_station('AC', 25)];
        final routes = await _plan(stations, km: 40, battery: 55);
        final direct = routes.first;
        final via = routes.last;
        final comparison = compare(routes, stations);
        expect(direct.stops, isEmpty);
        expect(direct.batteryOnArrival, 15);
        expect(comparison.eligible, [via, direct]);
        expect(comparison.onward(direct)!.needsEarlierCharge, isTrue);
        expect(comparison.onward(direct)!.departurePct, 50);
        expect(comparison.explanation(via), 'Keeps the return reserve');
        expect(comparison.onward(via)!.returnPct, 25);
        expect(comparison.onward(via)!.canReturn, isTrue);
        expect(via.stops.single.chargeToPct, 80);
      },
    );

    test('Mapbox keeps the road that reaches a charger within the three-card limit', () async {
      var calls = 0;
      final destination = _point(40);
      final stations = [_station('AC', 30)];
      Map<String, dynamic> direct(double km, double minutes, double bend) => {
        ..._road([_start, _point(20, bend), destination], [km]),
        'legs': [
          {'km': km, 'minutes': minutes},
        ],
      };
      final service = MapboxRouteService((_, body) async {
        calls++;
        expect(body['routes'], hasLength(2));
        return {
          'routes': [
            {
              ...direct(40, 18, 0.01),
              'alternatives': [direct(39, 19, 0.02), direct(35, 22, 0.03)],
            },
            _road([_start, _point(30), destination], [30, 10]),
          ],
        };
      });
      final routes = await _plan(
        stations,
        km: 40,
        battery: 55,
        service: service,
      );
      expect(calls, 1);
      expect(routes, hasLength(3));
      expect(routes.any((o) => o.stops.isNotEmpty), isTrue);
      final comparison = compare(routes, stations);
      final best = comparison.recommended!;
      expect(best.km, 35);
      expect(comparison.eligible, hasLength(3));
      expect(comparison.onward(best)!.charger!.batteryOnArrival, 10);
      expect(comparison.explanation(best), 'Keeps a charger within reach');
      expect(comparison.onward(best)!.departurePct, 45);
    });

    test(
      'an offline return estimate never overrides a usable measured road',
      () async {
        final stations = [_station('AC', 25)];
        final options = await _plan(stations, km: 40, battery: 55);
        final measured = RouteOption(
          label: 'Measured',
          points: options.first.points,
          km: 40,
          driveMinutes: 120,
          estimated: false,
          feasible: true,
          batteryOnArrival: 15,
        );
        final comparison = compare([options.last, measured], stations);
        expect(comparison.onward(measured)!.needsEarlierCharge, isTrue);
        expect(comparison.recommended, measured);
        expect(comparison.explanation(measured), 'Road data available');
      },
    );

    test(
      'an onward charger exactly at reserve avoids an unnecessary stop',
      () async {
        final stations = [_station('AC', 25)];
        final routes = await _plan(stations, km: 40, battery: 65);
        final comparison = compare(routes, stations);
        final check = comparison.onward(routes.first)!;
        expect(comparison.recommended, routes.first);
        expect(check.canReturn, isFalse);
        expect(check.charger!.station, stations.single);
        expect(check.charger!.batteryOnArrival, 10);
        expect(check.needsEarlierCharge, isFalse);
        final lower = await _plan(stations, km: 40, battery: 64.99);
        expect(compare(lower, stations).onward(lower.first)!.charger, isNull);
      },
    );

    test(
      'onward charging uses the destination and the matching plug',
      () async {
        final stations = [
          _station('Incompatible', 40)..connectors.removeLast(),
          _station('Down', 40, down: true),
          _station('Missing rating', 40, kw: 0),
          _station('Queue', 41, waiting: 1),
          _station('Available', 42, kw: 7),
        ];
        final routes = await _plan(stations, km: 40, battery: 58);
        final check = compare(routes, stations).onward(routes.first)!;
        expect(check.charger!.station.id, 'Available');
        expect(check.charger!.connector!.powerKw, 7);
        expect(check.charger!.roadKm, closeTo(2, 1e-8));
        expect(check.charger!.batteryOnArrival, 16);
      },
    );

    test(
      'a long return needs its own stop and never repeats outbound charging',
      () async {
        final stations = [_station('A', 35), _station('B', 94)];
        final routes = await _plan(stations, km: 155);
        final comparison = compare(routes, stations, km: 155);
        final check = comparison.onward(routes.first)!;
        expect(check.departurePct, 165);
        expect(check.canReturn, isFalse);
        expect(check.needsEarlierCharge, isTrue);
        expect(comparison.onward(routes.last), isNull);
      },
    );

    test(
      'no data or a zero-length trip never prompts a speculative top-up',
      () async {
        final routes = await _plan([], km: 40, battery: 50);
        final check = compare(routes, []).onward(routes.single)!;
        expect(check.charger, isNull);
        expect(check.needsEarlierCharge, isFalse);
        expect(check.canReturn, isFalse);
        expect(RouteComparison(routes, _now).onward(routes.single), isNull);
        final zero = await _plan([], km: 0);
        expect(compare(zero, [], km: 0).onward(zero.single), isNull);
      },
    );

    test('return check distinguishes reserve, exhaustion and fractional shortfalls', () {
      RangeCheck check(double pct, double reserve) => ChargingRules.roundTrip(
        vehicle: _car,
        batteryPct: pct,
        reservePct: reserve,
        lat: _start.lat,
        lng: _start.lng,
        destLat: _point(20).lat,
        destLng: _start.lng,
      );
      expect(check(50, 10).passes, isTrue);
      expect(check(49.99, 10).passes, isFalse);
      expect(check(49.99, 10).withinRange, isTrue);
      expect(check(40, 0).passes, isTrue);
      expect(check(39.99, 0).passes, isFalse);
      expect(check(39.99, 0).withinRange, isFalse);
    });

    test(
      'invalid or down stations do not displace a usable one-way fallback',
      () {
        final sites = [
          for (var i = 0; i < 7; i++)
            _station('down $i', i.toDouble(), down: true),
          _station('unrated', 1, kw: double.nan),
          _station('wrong plug', 2)..connectors.removeLast(),
          _station('backup', 10),
        ];
        expect(nearby(sites, 30).options.single.station, sites.last);
        final fallback = nearby(sites, 20);
        expect(fallback.options, isEmpty);
        expect(fallback.fallback!.station, sites.last);
        expect(fallback.fallback!.batteryOnArrival, 10);
        expect(nearby(sites, 19.99).fallback, isNull);
        expect(nearby(sites, 9.99, reserve: 0).fallback, isNull);
      },
    );

    test('nearby power tie-breaks use only the vehicle’s connector', () {
      final slow = _station('A', 10, kw: 7)
        ..connectors.add(const StationConnector(ConnectorType.ccs2, 300));
      final fast = _station('B', 10, kw: 22);
      final rec = nearby([slow, fast], 50);
      expect(rec.options.first.station, fast);
      expect(rec.options.last.connector!.powerKw, 7);
    });
  });

  group('remaining trip energy', () {
    test('electric range runs out before the end of a long trip', () async {
      const phev = Vehicle(
        brand: 'Test',
        model: 'Plug-in',
        type: VehicleType.phev,
        connectors: [ConnectorType.type2],
        batteryKwh: 10,
        kwhPerKm: 0.2,
      );
      final route = (await const EstimatedRouteService().plan(
        origin: _start,
        destination: _point(100),
        vehicle: phev,
        batteryPct: 40,
        stations: [],
        now: _now,
      )).single;
      expect(route.batteryOnArrival, 0);
      expect(route.batteryAt(0.1, 40), 20);
      expect(route.batteryAt(0.2, 40), 0);
      final midway = RouteGuidance(route, 0.5, 40);
      expect(midway.battery, 0);
      expect(midway.energy!.remainingKwh, closeTo(10, 1e-8));
      expect(midway.energy!.nextArrivalPct, -100);
    });

    test(
      'Mapbox road distance replaces the estimate for consumption',
      () async {
        final service = MapboxRouteService(
          (_, _) async => {
            'routes': [
              _road([_start, _point(60)], [100]),
            ],
          },
        );
        final road = (await _plan([], km: 60, service: service)).single;
        expect(road.estimated, isFalse);
        final trip = RouteGuidance(road, 0.25, 50, liveVehicle: _car);
        expect(trip.battery, 25);
        expect(trip.energy!.remainingKwh, 15);
        expect(trip.energy!.nextArrivalPct, -50);
        expect(road.batteryAt(0.55, 50), 0);
      },
    );

    test(
      'forecast ends at the next charger while kWh cover all legs',
      () async {
        final route = (await _plan([_station('AC', 30)])).first;
        final approaching = RouteGuidance(route, 10 / route.km, 50);
        expect(approaching.battery, 40);
        expect(approaching.energy!.remainingKwh, closeTo(16, 1e-8));
        expect(approaching.energy!.nextArrivalPct, 20);
        final detour = RouteGuidance(
          route,
          10 / route.km,
          50,
          liveVehicle: _car,
          extraKm: 12,
        );
        expect(detour.battery, 28);
        expect(detour.energy!.nextArrivalPct, 8);
        expect(detour.energy!.remainingKwh, approaching.energy!.remainingKwh);
        // The additional 2.4 kWh at 8 kW adds 18 minutes to the first stop.
        expect(detour.chargeMinutesAt(route.stops.first), closeTo(108, 1e-8));
        expect(
          detour.remainingMinutes - approaching.remainingMinutes,
          closeTo(18, 1e-8),
        );
        final parked = RouteGuidance(
          route,
          30 / route.km,
          50,
          liveVehicle: _car,
        );
        expect(parked.energy!.nextArrivalPct, 20);
        final simulation = RouteGuidance(route, 35 / route.km, 50);
        expect(simulation.battery, 75);
        expect(simulation.energy!.nextArrivalPct, 20);
        final skipped = RouteGuidance(
          route,
          35 / route.km,
          50,
          liveVehicle: _car,
        );
        expect(skipped.battery, 15);
        expect(skipped.energy!.nextArrivalPct, -40);
      },
    );

    test(
      'preserves exact reserve and distinguishes a shortfall from zero',
      () async {
        final route = (await _plan([], km: 40)).single;
        expect(RouteGuidance(route, 0.33, 50).energy!.nextArrivalPct, 10);
        expect(RouteGuidance(route, 0.33, 40).energy!.nextArrivalPct, 0);
        expect(
          RouteGuidance(route, 0.33, 39.9).energy!.nextArrivalPct,
          lessThan(0),
        );
        final arrived = RouteGuidance(route, 1, 50);
        expect(arrived.energy!.remainingKwh, 0);
        expect(arrived.battery, route.batteryOnArrival);
        final zero = (await _plan([], km: 0)).single;
        expect(RouteGuidance(zero, 1, 50).energy!.nextArrivalPct, 50);
        expect(ChargingRules.energyKwh(_car, -1), 0);
      },
    );

    test(
      'a route without a vehicle has no battery or energy estimate',
      () async {
        final route = (await const EstimatedRouteService().plan(
          origin: _start,
          destination: _point(40),
          vehicle: null,
          batteryPct: 50,
          stations: [],
          now: _now,
        )).single;
        final trip = RouteGuidance(route, 0.5, 50);
        expect(trip.battery, isNull);
        expect(trip.energy, isNull);
      },
    );
  });

  test(
    'charging uses the strongest usable plug and the configured target',
    () async {
      final station = _station('AC', 30);
      station.connectors.add(const StationConnector(ConnectorType.type2, 5));
      final options = await _plan([station], target: 75);
      final via = options.first;
      final stop = via.stops.single;
      expect(ChargingRules.tripConnector(_car, station)!.powerKw, 10);
      expect(stop.arriveBattery, 20);
      expect(stop.chargeToPct, 75);
      expect(stop.chargeMinutes, closeTo(82.5, 1e-6));
      expect(via.batteryOnArrival, 15);
      expect(via.legKm(1), closeTo(60, 1e-6));
      expect(via.minutes, closeTo(via.driveMinutes + 82.5, 1e-6));
    },
  );

  test('invalid, unavailable, incompatible, out-of-corridor and unreachable plugs are excluded', () async {
    final incompatible = _station('CCS only', 30)..connectors.removeLast();
    final bad = _station('unknown power', 30, kw: 0);
    final down = _station('down', 30, down: true);
    final options = await _plan([
      incompatible,
      bad,
      down,
      _station('too far', 41),
      _station('off road', 30, offset: 0.03),
    ]);
    expect(options.single.stops, isEmpty);
    expect(options.single.feasible, isFalse);
    expect(RouteComparison(options, _now).recommended, isNull);
    down.reports.clear();
    expect((await _plan([down])).first.stops.single.station, down);
  });

  test(
    'a complete two-stop chain must respect each leg, order and charge cap',
    () async {
      final stations = [
        _station('too early', 20, kw: 100),
        _station('A', 35),
        _station('B', 94),
      ];
      final via = (await _plan(stations, km: 155)).first;
      expect(via.stops.map((s) => s.station.id), ['A', 'B']);
      expect(via.stops.map((s) => s.arriveBattery), [15, 21]);
      expect(via.batteryOnArrival, 19);
      final middle = RouteGuidance(via, 65 / via.km, 50);
      expect(middle.battery, 50);
      expect(middle.energy!.nextArrivalPct, 21);
      expect(middle.energy!.remainingKwh, closeTo(18, 1e-8));
      final detour = RouteGuidance(via, 0.1, 50, liveVehicle: _car, extraKm: 2);
      expect(
        detour.chargeMinutesAt(via.stops.last),
        via.stops.last.chargeMinutes,
      );
      expect(
        detour.remainingMinutes - RouteGuidance(via, 0.1, 50).remainingMinutes,
        closeTo(3, 1e-8),
      );
      expect(
        (await _plan(stations, km: 155, target: 70)).single.feasible,
        isFalse,
      );
      expect(
        (await _plan([
          ...stations,
          _station('C', 150),
        ], km: 219)).single.feasible,
        isFalse,
      );
    },
  );

  test(
    'no phantom top-up when already above target, including a full battery',
    () async {
      final direct = await _plan([_station('early', 10)], battery: 100, km: 60);
      expect(direct.single.stops, isEmpty);
      expect(direct.single.feasible, isTrue);
      final low = await _plan([_station('at start', 0)], battery: 5, km: 10);
      expect(low.single.feasible, isFalse);
    },
  );

  test('exact reserve passes but a fractional shortfall and zero-reserve overrun do not', () async {
    expect((await _plan([], km: 40)).single.feasible, isTrue);
    expect((await _plan([], km: 40.01)).single.feasible, isFalse);
    expect((await _plan([], km: 50.01, reserve: 0)).single.feasible, isFalse);
    expect(ChargingRules.usableRangeKm(_car, 7, 10), 0);
    expect(ChargingRules.requiredDeparturePct(_car, 40, 10), 50);
    expect(ChargingRules.requiredDeparturePct(_car, 40.01, 10), 51);
    expect(ChargingRules.requiredDeparturePct(_car, 91, 10), 101);
  });

  test('an exact reserve at a charger is reachable and a shorter queue is considered', () async {
    final options = await _plan([
      _station('queue', 40, waiting: 2),
      _station('free', 32),
    ]);
    expect(options.first.stops.single.arriveBattery, 10);
    expect(
      options.expand((o) => o.stops).map((s) => s.station.id),
      contains('free'),
    );
  });

  test('refresh notices a usable power change hidden by a faster incompatible connector', () {
    TripPlan plan(Station s) => TripPlan(
      origin: _start,
      source: TripOrigin.custom,
      destination: _point(90),
      vehicle: _car,
      batteryPct: 50,
      reservePct: 10,
      chargeToPct: 80,
      stations: [s],
      now: _now,
      estimatedOnly: true,
    );
    expect(
      plan(_station('A', 30)).sameSettings(plan(_station('A', 30, kw: 22))),
      isFalse,
    );
  });

  test('uses the remaining request budget to check a backup when road access breaks the reserve', () async {
    final first = _station('Farther', 38);
    final backup = _station('Backup', 31);
    var requests = 0;
    var calls = 0;
    final service = MapboxRouteService((_, body) async {
      calls++;
      final routes = body['routes'] as List;
      requests += routes.length;
      return {
        'routes': [
          for (final route in routes)
            if (route.length == 2)
              _road([_start, _point(90)], [90])
            else if (route[1][1] == first.lat)
              _road([_start, _point(38), _point(90)], [42, 52])
            else
              _road([_start, _point(31), _point(90)], [31, 59]),
        ],
      };
    });
    final result = await _plan([first, backup], service: service);
    expect(calls, 2);
    expect(requests, EstimatedRouteService.maxOptions);
    expect(result, hasLength(3));
    expect(
      RouteComparison(result, _now).recommended!.stops.single.station,
      backup,
    );
  });

  test(
    'a shorter verified leg removes an optional zero-energy detour',
    () async {
      final service = MapboxRouteService(
        (_, body) async => {
          'routes': [
            for (final route in body['routes'] as List)
              if (route.length == 2)
                _road([_start, _point(80)], [75])
              else
                _road([_start, _point(20), _point(80)], [15, 62]),
          ],
        },
      );
      final options = await _plan(
        [_station('A', 20)],
        battery: 95,
        km: 80,
        service: service,
      );
      expect(options.single.stops, isEmpty);
      expect(options.single.estimated, isFalse);
    },
  );

  group('road geometry and charging legs', () {
    final bend = _station('Bend', 30, offset: 0.08);
    final straight = _station('Off the road', 30);
    final via = Place('Bend', bend.lat, bend.lng);
    final destination = _point(90);
    final line = [_start, via, via, destination];

    test(
      'a charger on a bend is discovered then checked with its own road legs',
      () async {
        final requests = <List>[];
        final service = MapboxRouteService((_, body) async {
          final routes = body['routes'] as List;
          requests.add(routes);
          return {
            'routes': [
              for (final route in routes)
                if (route.length == 2)
                  _road(line, [92])
                else
                  _road(line, [36, 62]),
            ],
          };
        });
        final result = await _plan([straight, bend], service: service);
        expect(requests, hasLength(2));
        expect(requests.last.single[1], [bend.lng, bend.lat]);
        final best = RouteComparison(result, _now).recommended!;
        expect(best.estimated, isFalse);
        expect(best.stops.single.station, bend);
        expect(best.stops.single.arriveBattery, 14);
        expect(best.stops.single.chargeMinutes, closeTo(99, 1e-6));
        expect(best.batteryOnArrival, 18);
        expect(best.detourKm, 6);
        expect(best.nextStepAt(0)!.step.text, 'Continue');
      },
    );

    test(
      'an inaccessible first leg stays infeasible after a later top-up',
      () async {
        final service = MapboxRouteService(
          (_, body) async => {
            'routes': [
              for (final route in body['routes'] as List)
                if (route.length == 2)
                  _road(line, [92])
                else
                  _road(line, [40.1, 60]),
            ],
          },
        );
        final result = await _plan([bend], service: service);
        final charging = result.firstWhere((o) => o.stops.isNotEmpty);
        expect(charging.batteryOnArrival, 20);
        expect(charging.feasible, isFalse);
        expect(charging.note, contains('Bend'));
        expect(RouteComparison(result, _now).recommended, isNull);
      },
    );

    test(
      'a failed waypoint request never turns a projection into guidance',
      () async {
        final service = MapboxRouteService((_, body) async {
          if ((body['routes'] as List).first.length > 2) {
            throw StateError('offline');
          }
          return {
            'routes': [
              _road(line, [92]),
            ],
          };
        });
        final result = await _plan([bend], service: service);
        expect(result.single.stops, isEmpty);
        expect(result.single.estimated, isFalse);
        expect(result.single.feasible, isFalse);
      },
    );
  });
}
