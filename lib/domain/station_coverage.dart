import '../data/models.dart';
import 'charging_rules.dart';

/// Each station contributes one current condition. Historical reliability
/// counts reports, including repeat observations of the same station.
class StationCoverage {
  StationCoverage._(
    this.byCity,
    this.working,
    this.down,
    this.unknown,
    this.workingReports,
    this.reports,
  );

  final List<MapEntry<String, int>> byCity;
  final int working;
  final int down;
  final int unknown;
  final int workingReports;
  final int reports;
  int get total => working + down + unknown;

  static String city(Station s) =>
      s.city.trim().isEmpty ? 'Unspecified city' : s.city.trim();

  factory StationCoverage.from(
    Iterable<Station> stations,
    DateTime now, {
    Vehicle? compatibleWith,
    required Duration reportWindow,
  }) {
    final counts = <String, int>{};
    final cutoff = now.subtract(reportWindow);
    int working = 0, down = 0, unknown = 0, reports = 0, ok = 0;
    for (final station in stations) {
      if (compatibleWith != null &&
          !ChargingRules.compatible(compatibleWith, station)) {
        continue;
      }
      counts.update(city(station), (n) => n + 1, ifAbsent: () => 1);
      switch (ChargingRules.condition(station, now)) {
        case StationCondition.working:
          working++;
        case StationCondition.notWorking:
          down++;
        case StationCondition.unknown:
          unknown++;
      }
      for (final report in station.reports) {
        if (report.createdAt.isBefore(cutoff) ||
            report.createdAt.isAfter(now)) {
          continue;
        }
        reports++;
        if (report.working) ok++;
      }
    }
    final cities = counts.entries.toList()
      ..sort((a, b) {
        final bySize = b.value.compareTo(a.value);
        return bySize != 0 ? bySize : a.key.compareTo(b.key);
      });
    return StationCoverage._(cities, working, down, unknown, ok, reports);
  }
}
