import 'route_guidance.dart';

/// The spoken counterpart of the active banner. Identify a maneuver by its
/// step, not by its text: two consecutive turns can have identical wording.
class RouteAnnouncement {
  const RouteAnnouncement(this.target, this.text, [this.meters]);

  final Object target;
  final String text;
  final int? meters;

  factory RouteAnnouncement.from(RouteGuidance guidance) {
    if (guidance.arrived) {
      return const RouteAnnouncement(
        'arrived',
        'You have arrived at your destination.',
      );
    }
    final charging = guidance.atCharger;
    if (guidance.chargerUnavailable &&
        (charging != null || guidance.maneuver == null)) {
      return const RouteAnnouncement(
        'outage',
        'Planned charger unavailable. Review your charging stop.',
      );
    }
    if (charging != null) {
      return RouteAnnouncement(
        ('charging', charging),
        'Charging stop. ${charging.station.name}. Planned charge to ${charging.chargeToPct.round()} percent.',
      );
    }
    final maneuver = guidance.maneuver;
    if (maneuver != null && maneuver.step.type != 'arrive') {
      final meters = (maneuver.km * 1000).round();
      final instruction = maneuver.step.text.trim();
      return RouteAnnouncement(
        maneuver.step,
        meters <= 15 ? instruction : 'In ${_distance(meters)}, $instruction',
        meters,
      );
    }
    final stop = guidance.next.stop;
    final meters = (guidance.next.km * 1000).round();
    final name = stop == null
        ? 'Your destination'
        : 'Charging stop at ${stop.station.name}';
    return RouteAnnouncement(
      stop ?? 'destination',
      meters <= 15 ? '$name is ahead.' : '$name in ${_distance(meters)}.',
      meters,
    );
  }

  static String _distance(int meters) {
    if (meters >= 1000) {
      final km = (meters / 100).round() / 10;
      if (km == 1) return '1 kilometer';
      return '${km.toStringAsFixed(km == km.round() ? 0 : 1)} kilometers';
    }
    return '$meters meters';
  }

  /// Skip intermediate prompts when GPS jumps forward. Don't repeat a cue
  /// just because the first reading was a few meters before a threshold.
  bool follows(RouteAnnouncement? previous) {
    if (previous == null || previous.target != target) return true;
    final from = previous.meters, to = meters;
    if (from == null || to == null) return false;
    if (to <= 80) return from >= 120;
    return to <= 500 && from >= 600;
  }
}
