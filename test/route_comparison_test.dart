import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:evyahe/domain/route_comparison.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 11, 16, 12);

  RouteOption route(
    double drive, {
    bool feasible = true,
    bool estimated = false,
    double km = 60,
    double arrival = 20,
    double? charging,
    Station? station,
  }) => RouteOption(
    label: 'Trip',
    points: [SeedData.userPlace, SeedData.places.last],
    km: km,
    driveMinutes: drive,
    feasible: feasible,
    estimated: estimated,
    batteryOnArrival: arrival,
    stops: [
      if (charging != null)
        ChargingStop(
          station: station ?? (SeedData(now).stations.first..reports.clear()),
          kmFromPrevious: 22,
          arriveBattery: 14,
          chargeToPct: 80,
          chargeMinutes: charging,
        ),
    ],
  );

  test('uses total time and never recommends a route below the reserve', () {
    final charging = route(40, charging: 30);
    final direct = route(55);
    final unsafe = route(36, feasible: false);
    final comparison = RouteComparison([charging, unsafe, direct], now);
    expect(comparison.recommended, direct);
    expect(comparison.explanation(direct), 'Fastest total time');
    expect(RouteComparison([unsafe], now).recommended, isNull);
  });

  test(
    'a recent outage excludes a charger from recommendations until it expires',
    () {
      final station = SeedData(now).stations.first;
      station.reports
        ..clear()
        ..add(StatusReport(userId: 'test', working: false, createdAt: now));
      final stop = route(20, station: station, charging: 5);
      final other = route(70);
      final comparison = RouteComparison([stop, other], now);
      expect(comparison.recommended, other);
      expect(comparison.explanation(stop), contains('reported not working'));
      expect(RouteComparison([stop], now).recommended, isNull);
      expect(
        RouteComparison([
          stop,
          other,
        ], now.add(const Duration(hours: 24))).recommended,
        stop,
      );
    },
  );

  test('road data wins over optimistic estimates only for eligible routes', () {
    final estimate = route(25, estimated: true);
    final road = route(60);
    final comparison = RouteComparison([estimate, road], now);
    expect(comparison.recommended, road);
    expect(comparison.explanation(road), 'Road data available');
    expect(
      RouteComparison([route(30, feasible: false), estimate], now).recommended,
      estimate,
    );
  });

  test('ties use fewer stops, shorter distance, arrival charge and finally input order', () {
    final direct = route(45);
    for (final other in [
      route(40, charging: 5),
      route(45, km: 70),
      route(45, arrival: 15),
    ]) {
      expect(RouteComparison([other, direct], now).recommended, direct);
    }
    final equal = route(45);
    expect(RouteComparison([equal, direct], now).recommended, equal);
    expect(RouteComparison([direct, equal], now).recommended, direct);
  });
}
