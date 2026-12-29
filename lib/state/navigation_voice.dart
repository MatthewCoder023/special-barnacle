import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/route_announcement.dart';
import '../domain/route_planner.dart';
import 'navigation_session.dart';

/// Speech follows the active drive, independently of map builds, tab changes
/// and animation ticks. The native engine replaces rather than queues cues.
class NavigationVoice extends ChangeNotifier {
  NavigationVoice({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  static const _channel = MethodChannel('ph.evyahe/navigation_voice');

  bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  NavigationSession? _drive;
  RouteOption? _route;
  RouteAnnouncement? _spoken;
  ({Object? fix, DateTime after})? _retry;
  bool _foreground = true;
  bool _muted = false;
  bool _unavailable = false;
  int _revision = 0;

  bool get muted => _muted;
  bool get unavailable => _unavailable;

  void update(NavigationSession session) {
    if (!supported) return;
    if (session.phase != TripPhase.live && session.phase != TripPhase.paused) {
      if (_drive != null) {
        _stop();
        _drive = null;
        _route = null;
        _unavailable = false;
      }
      return;
    }
    _drive = session;
    _announce();
  }

  void toggle() {
    if (_drive == null) return;
    _muted = !_unavailable && !_muted;
    _unavailable = false;
    if (_muted) {
      _stop();
    } else {
      repeat();
    }
    notifyListeners();
  }

  void setForeground(bool value) {
    _foreground = value;
    if (!value) _stop();
    // Wait for a new position before speaking again.
  }

  void repeat() => _announce(force: true);

  void _announce({bool force = false}) {
    final drive = _drive;
    if (drive == null || !_foreground || _muted || _unavailable) return;
    final route = drive.option!;
    final changed = _route != null && _route != route;
    _route = route;
    RouteAnnouncement cue;
    if (drive.phase == TripPhase.paused) {
      // Stop the old instruction on the first suspect fix. Wait for the
      // confirmed departure before saying that a reroute is in progress.
      if (drive.offRoute && drive.reroute == RerouteStatus.idle) {
        _stop();
        return;
      }
      cue = RouteAnnouncement(drive.reroute, switch (drive.reroute) {
        RerouteStatus.idle => 'Location lost. Guidance paused.',
        RerouteStatus.finding =>
          drive.updatingTrip ? 'Updating trip.' : 'Rerouting.',
        RerouteStatus.unavailable =>
          drive.rangeShortfall
              ? 'No route found within your battery reserve. Guidance paused.'
              : drive.updatingTrip
              ? 'Trip update unavailable. Guidance paused.'
              : 'Rerouting unavailable. Guidance paused.',
      });
    } else {
      cue = RouteAnnouncement.from(drive.guidance);
    }
    // A focus change must never replay a stored sentence. Wait for an
    // accepted fix, then use the current turn and distance. A traffic or
    // profile update alone must not retrigger an interrupted cue.
    final retry = _retry;
    var refreshed = false;
    if (retry != null && !identical(retry.fix, drive.lastFix)) {
      refreshed =
          drive.phase == TripPhase.live &&
          drive.progress < 1 &&
          !_now().isBefore(retry.after);
      if (!refreshed) _retry = (fix: drive.lastFix, after: retry.after);
    }
    if (!force && !changed && !refreshed && !cue.follows(_spoken)) return;
    _retry = null;
    final resumed =
        _spoken?.target is RerouteStatus && drive.phase == TripPhase.live;
    final urgent = drive.progress >= 1 || (cue.meters ?? 999) <= 80;
    final prefix = force || urgent
        ? ''
        : changed
        ? 'Route updated. '
        : resumed
        ? 'Guidance resumed. '
        : '';
    _spoken = cue;
    unawaited(_speak('$prefix${cue.text}', ++_revision));
  }

  Future<void> _speak(String text, int revision) async {
    try {
      final result = await _channel.invokeMethod<Object>('speak', text);
      if (revision != _revision || result == true) return;
      if (result == 'refresh' || result == 'busy') {
        final drive = _drive;
        if (drive != null &&
            drive.phase == TripPhase.live &&
            drive.progress < 1) {
          // Focus denial may persist for a whole call. Limit retries without
          // delaying a different maneuver, urgent reminder or explicit repeat.
          _retry = (
            fix: drive.lastFix,
            after: result == 'busy'
                ? _now().add(const Duration(seconds: 8))
                : _now(),
          );
        }
        return;
      }
    } on MissingPluginException {
      // An unsupported or older host can still display full visual guidance.
    } on PlatformException {
      // No usable voice or a failed system speech service.
    }
    if (revision != _revision) return;
    _unavailable = true;
    _spoken = null;
    notifyListeners();
  }

  void _stop() {
    _retry = null;
    if (_spoken == null) return;
    _spoken = null;
    _revision++;
    unawaited(_silence());
  }

  Future<void> _silence() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  void reset() {
    _stop();
    _drive = null;
    _route = null;
    _muted = false;
    _unavailable = false;
  }

  @override
  void dispose() {
    reset();
    super.dispose();
  }
}
