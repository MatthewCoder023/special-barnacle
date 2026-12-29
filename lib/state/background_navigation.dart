import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/utils/format.dart';
import 'navigation_session.dart';

/// A projection of the existing drive. No second GPS subscription, route
/// storage or native navigation engine. Only the visible app can start it.
class BackgroundNavigation {
  BackgroundNavigation(this._onAvailabilityChanged);

  static const _channel = MethodChannel('ph.evyahe/background_navigation');
  final VoidCallback _onAvailabilityChanged;
  bool _requested = false;
  bool _available = false;
  bool _failed = false;
  bool get available => _available;
  int _revision = 0;
  DateTime? _sentAt;
  Map<String, String>? _last;
  Object? _target;

  void update(
    NavigationSession session,
    DateTime now, {
    required bool foreground,
  }) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return;
    }

    final paused = session.phase == TripPhase.paused;
    if ((!paused && session.phase != TripPhase.live) ||
        session.progress >= 1 ||
        session.option?.estimated != false) {
      stop();
      return;
    }
    if (_failed || (!_requested && (!foreground || paused))) return;
    final guidance = session.guidance;
    final cue = guidance.cue;
    final target = paused
        ? session.pauseMessage
        : (
            session.option,
            guidance.maneuver?.step,
            guidance.atCharger,
            cue.instruction,
          );
    final arrival = now.add(
      Duration(seconds: (guidance.remainingMinutes * 60).round()),
    );
    final message = <String, String>{
      'instruction': paused ? session.pauseMessage : cue.instruction,
      if (!paused) ...{
        'distance': navigationDistance(cue.km),
        'summary':
            '${navigationDistance(guidance.remainingKm)} left · ETA ${fmtTime(arrival)}',
        'type': cue.type,
        'modifier': cue.modifier,
      },
    };
    // Changed turns and pauses are immediate. Limit distance refreshes and
    // renew the native expiry even at a standstill with fresh measurements.
    if (_sentAt != null && _target == target) {
      final age = now.difference(_sentAt!);
      if (age >= Duration.zero &&
          (age < Duration(seconds: cue.km <= 0.15 ? 1 : 4) ||
              (mapEquals(_last, message) &&
                  age < const Duration(seconds: 18)))) {
        return;
      }
    }
    final start = !_requested;
    _requested = true;
    _last = message;
    _sentAt = now;
    _target = target;
    unawaited(_publish(start, message, _revision));
  }

  Future<void> _publish(
    bool start,
    Map<String, String> message,
    int revision,
  ) async {
    bool? ok;
    try {
      ok = await _channel.invokeMethod<bool>(
        start ? 'start' : 'update',
        message,
      );
    } on MissingPluginException {
      // Foreground guidance remains usable on unsupported hosts.
    } on PlatformException {
      // A denied start never enables background requests.
    }
    if (revision != _revision) return;
    if (ok != true) {
      _failed = true;
      _revision++;
      _available = false;
      _onAvailabilityChanged();
    } else if (start) {
      _available = true;
      _onAvailabilityChanged();
    }
  }

  // Retry a denied service only after a return to the foreground, with a
  // fresh live fix. Never start a service from a background stream event.
  void resume() {
    if (_failed) stop();
  }

  void stop() {
    if (!_requested) return;
    _requested = false;
    _available = false;
    _failed = false;
    _revision++;
    _target = null;
    _sentAt = null;
    _last = null;
    unawaited(_stopNative());
  }

  Future<void> _stopNative() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }
}
