import 'dart:async';

import 'package:flutter/services.dart';

import '../data/models.dart';
import '../domain/route_guidance.dart';
import '../domain/route_planner.dart';
import 'app_state.dart';
import 'navigation_session.dart';

/// Only the native CarPlay scene subscribes. The phone remains the sole
/// owner of routing, GPS, charging decisions and spoken instructions.
class CarPlayNavigation {
  CarPlayNavigation(this._app);

  static const _channel = MethodChannel('ph.evyahe/carplay_navigation');
  final AppState _app;
  NavigationSession? _session;
  RouteOption? _route;
  int _revision = 0;
  Place? _position;

  void attach() {
    _channel.setMethodCallHandler(_handle);
    unawaited(_send('ready'));
  }

  Future<void> _send(String method, [Object? data]) async {
    try {
      await _channel.invokeMethod<void>(method, data);
    } on MissingPluginException {
      // The phone can run independently of a CarPlay host.
    } on PlatformException {
      // Resend the complete geometry on the next update after a lost frame.
      _route = null;
    }
  }

  Future<bool> _handle(MethodCall call) async {
    if (call.method == 'connected') {
      _disconnect();
      if (call.arguments == true) {
        _session = _app.navigation..addListener(_publish);
        _app.navigationVoice.addListener(_publish);
        _app.addListener(_locationChanged);
        _publish();
      }
      return true;
    }
    // A delayed button action must never end a later trip.
    final session = _session;
    if (session == null ||
        _route == null ||
        session.option != _route ||
        call.arguments != _revision) {
      return false;
    }
    switch (call.method) {
      case 'end':
        session.end();
      case 'voice':
        _app.navigationVoice.toggle();
      default:
        return false;
    }
    return true;
  }

  Place? get _livePosition =>
      _app.currentUser != null && _app.locationIsLive ? _app.location : null;

  void _locationChanged() {
    if (_route == null && _position != _livePosition) _publish();
  }

  static List<double> _point(Place place) => [place.lat, place.lng];

  void _publish() {
    final session = _session;
    if (session == null) return;
    final route = session.option;
    final driving =
        session.phase == TripPhase.live || session.phase == TripPhase.paused;
    if (!driving ||
        route == null ||
        route.estimated ||
        _app.currentUser == null ||
        session.progress >= 1) {
      _position = _livePosition;
      final finished = driving && session.progress >= 1;
      _route = null;
      unawaited(
        _send('update', {
          'phase': finished ? 'arrived' : 'idle',
          if (_position case final position?) 'position': _point(position),
        }),
      );
      return;
    }
    final changed = route != _route;
    if (changed) {
      _revision++;
      _route = route;
    }
    final paused = session.phase == TripPhase.paused;
    final guidance = session.guidance;
    unawaited(
      _send('update', {
        'revision': _revision,
        'phase': paused ? 'paused' : 'live',
        if (session.driverPosition case final fix?) 'position': _point(fix),
        if (changed) ...{
          'destination': session.plan!.destination.name,
          'path': [for (final p in route.points) _point(p)],
          'stops': [for (final stop in route.stops) _point(stop.place)],
        },
        'muted': _app.navigationVoice.muted,
        'voiceAvailable': !_app.navigationVoice.unavailable,
        if (paused)
          'pause': session.pauseMessage
        else ...{
          'meters': guidance.remainingKm * 1000,
          'seconds': guidance.remainingMinutes * 60,
          ..._cue(guidance),
        },
      }),
    );
  }

  static Map<String, Object> _cue(RouteGuidance guidance) {
    final cue = guidance.cue;
    final km = cue.km;
    // Subtract the remaining itinerary at the maneuver, excluding any
    // future charging dwell from the time to this turn.
    final route = guidance.route;
    final legEnd = guidance.traveledKm + km;
    final after = RouteGuidance(
      route,
      route.km == 0 ? 1 : legEnd / route.km,
      guidance.startPct,
      liveVehicle: guidance.liveVehicle,
      extraKm: guidance.extraKm,
      traffic: guidance.traffic,
    );
    return {
      'instruction': cue.instruction,
      'type': cue.type,
      'modifier': cue.modifier,
      'cueMeters': km * 1000,
      'cueSeconds':
          (guidance.remainingMinutes - after.remainingMinutes).clamp(
            0.0,
            guidance.remainingMinutes,
          ) *
          60,
      'cueAt': (legEnd * 1000).round(),
    };
  }

  void _disconnect() {
    _session?.removeListener(_publish);
    _app.navigationVoice.removeListener(_publish);
    _app.removeListener(_locationChanged);
    _route = null;
    _session = null;
    _position = null;
  }

  void dispose() {
    _disconnect();
    _channel.setMethodCallHandler(null);
    unawaited(_send('reset'));
  }
}
