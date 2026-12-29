import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/route_corridor.dart';
import 'package:evyahe/domain/route_guidance.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final stations = SeedData(DateTime(2026, 12, 20)).stations;
  final stops = [
    ChargingStop(
      station: stations[0],
      kmFromPrevious: 10,
      arriveBattery: 15,
      chargeToPct: 80,
      chargeMinutes: 20,
    ),
    ChargingStop(
      station: stations[1],
      kmFromPrevious: 20,
      arriveBattery: 25,
      chargeToPct: 80,
      chargeMinutes: 10,
    ),
  ];
  RouteOption trip({List<RouteStep> steps = const [], bool timed = true}) =>
      RouteOption(
        label: 'Two stops',
        points: const [Place('', 14, 121), Place('', 14, 121.4)],
        km: 40,
        driveMinutes: 60,
        feasible: true,
        steps: steps,
        stops: stops,
        legDriveMinutes: timed ? const [10, 40, 10] : const [],
        batteryOnArrival: 45,
        estimated: !timed,
      );

  test('short turns stay visible to the maneuver and blank or past cues are ignored', () {
    final route = trip(
      steps: const [
        RouteStep(text: 'Depart', atKm: 0, type: 'depart'),
        RouteStep(text: 'Second', atKm: 1.006),
        RouteStep(text: '  ', atKm: 0.998),
        RouteStep(text: 'First', atKm: 1),
        RouteStep(text: 'Outside route', atKm: 41),
      ],
    );
    expect(route.nextStepAt(0.995 / 40)!.step.text, 'First');
    expect(route.nextStepAt(1 / 40)!.km, closeTo(0.006, 1e-10));
    expect(route.nextStepAt(1.006 / 40), isNull);
    expect(route.nextStepAt(0.99), isNull);
  });

  test('intermediate arrivals, departures and later turns never hide the next charging stop', () {
    final route = trip(
      steps: const [
        RouteStep(text: 'Turn before station', atKm: 9.995),
        RouteStep(text: 'Waypoint', atKm: 10, type: 'arrive'),
        RouteStep(text: 'Depart', atKm: 10, type: 'depart'),
        RouteStep(text: 'Next road', atKm: 11, type: 'turn'),
        RouteStep(text: 'Destination', atKm: 40, type: 'arrive'),
      ],
    );
    expect(RouteGuidance(route, 9.99 / 40, 50).atCharger, isNull);
    expect(route.nextStepAt(9.998 / 40), isNull);
    final atStop = RouteGuidance(route, 0.25, 50);
    expect(atStop.atCharger, same(stops.first));
    expect(atStop.battery, 15);
    final leaving = RouteGuidance(route, 10.1 / 40, 50);
    expect(leaving.atCharger, isNull);
    expect(leaving.maneuver!.step.text, 'Next road');
    expect(leaving.next.stop, same(stops.last));
    expect(route.nextStepAt(0.5), isNull);
    expect(route.nextStepAt(0.9)!.step.text, 'Destination');
  });

  test(
    'a turn immediately after a charger does not skip the planned charge',
    () {
      final route = trip(
        steps: const [RouteStep(text: 'Turn right', atKm: 10.02, type: 'turn')],
      );
      final atStop = RouteGuidance(route, 0.25, 50);
      expect(atStop.atCharger, same(stops.first));
      expect(atStop.battery, 15);
      expect(atStop.remainingMinutes, 80);
      final departing = RouteGuidance(route, 10.005 / 40, 50);
      expect(departing.atCharger, isNull);
      expect(departing.maneuver!.km, closeTo(0.015, 1e-9));
    },
  );

  test(
    'ETA keeps future charges in full and prorates only the current road leg',
    () {
      final route = trip();
      double time(double km) =>
          RouteGuidance(route, km / 40, 50).remainingMinutes;
      expect(time(0), 90);
      expect(time(5), 85);
      expect(time(10), 80);
      expect(time(20), 40);
      expect(time(30), 20);
      expect(time(35), 5);
      expect(time(40), 0);
      expect(
        RouteGuidance(trip(timed: false), 0.125, 50).remainingMinutes,
        82.5,
      );
    },
  );

  test(
    'a shared road segment uses prior progress to disambiguate the return leg',
    () {
      const start = Place('', 14, 121), middle = Place('', 14, 121.01);
      final corridor = RouteCorridor([start, middle, middle, start], 2);
      double? along(double previous) => corridor
          .project(14, 121.005, maxOffset: 0.06, previousKm: previous)
          ?.along;
      expect(along(0), closeTo(0.5, 0.001));
      expect(along(1), closeTo(1.5, 0.001));
      expect(along(1.25), closeTo(1.5, 0.001));
      expect(corridor.project(14.01, 121.005, maxOffset: 0.06), isNull);
    },
  );

  test('a stale waypoint or rounded arrival cannot replace the final turn', () {
    final route = trip(
      steps: const [
        RouteStep(text: 'Old station', atKm: 32, type: 'arrive'),
        RouteStep(text: 'Destination', atKm: 39.994, type: 'arrive'),
        RouteStep(text: 'Driveway', atKm: 39.997, type: 'turn'),
      ],
    );
    expect(route.nextStepAt(31 / 40)?.step.text, 'Driveway');
    expect(route.nextStepAt(39.996 / 40)?.step.text, 'Driveway');
    final finalCue = route.nextStepAt(39.998 / 40)!;
    expect(finalCue.step.text, 'Destination');
    expect(finalCue.km, closeTo(0.002, 1e-9));
    expect(route.nextStepAt(1), isNull);
  });

  test('arrival is terminal and no charge time or maneuvers remain', () {
    final end = RouteGuidance(trip(), 1.1, 50);
    expect(end.arrived, isTrue);
    expect(end.atCharger, isNull);
    expect(end.battery, 45);
    expect(end.remainingKm, 0);
    expect(end.remainingMinutes, 0);
    expect(end.maneuver, isNull);
  });
}
