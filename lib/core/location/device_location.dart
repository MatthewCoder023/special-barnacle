import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../../data/models.dart';
import '../../domain/charging_rules.dart' show Geo;
import 'driver_fix.dart';

export 'driver_fix.dart';

/// Whether the app may read the device location.
enum LocationAccess {
  granted,

  /// The user said no. They can change it in the system settings.
  denied,

  /// Location services are switched off on the device.
  off,

  /// No location on this platform (the web preview, tests).
  unavailable,
}

/// One source of validated device positions per signed-in session.
class DeviceLocation {
  static const maxAge = Duration(seconds: 30);
  static const _guidanceMaxAge = Duration(seconds: 10);
  static const confirmationLimit = Duration(seconds: 8);
  static const _clockTolerance = Duration(seconds: 2);
  static const _maxAccuracyMeters = 60.0;

  // Keep one history across the browsing and guidance subscriptions. A
  // platform may deliver its cached last position again on each restart.
  Position? _accepted;
  Position? _courseAnchor;
  double? _course;
  ({DateTime time, double speed})? _lastSpeed;
  DateTime? get lastFixAt => _accepted?.timestamp;
  DateTime get now => DateTime.now();

  void reset() {
    _accepted = null;
    _courseAnchor = null;
    _course = null;
    _lastSpeed = null;
  }

  /// Asks for permission when it has not been decided yet.
  Future<LocationAccess> request() => _access(prompt: true);

  /// Recheck on return from Settings without showing another permission dialog.
  Future<LocationAccess> check() => _access(prompt: false);

  /// Called only from an explicit user action after the initial permission check.
  Future<bool> openSettings(LocationAccess access) async {
    try {
      return switch (access) {
        LocationAccess.off => await Geolocator.openLocationSettings(),
        LocationAccess.denied => await Geolocator.openAppSettings(),
        _ => false,
      };
    } catch (_) {
      // Settings may be unavailable on the current platform.
      return false;
    }
  }

  Future<LocationAccess> _access({required bool prompt}) async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return LocationAccess.off;
      }
      var permission = await Geolocator.checkPermission();
      if (prompt && permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      return switch (permission) {
        LocationPermission.always ||
        LocationPermission.whileInUse => LocationAccess.granted,
        LocationPermission.denied ||
        LocationPermission.deniedForever => LocationAccess.denied,
        LocationPermission.unableToDetermine => LocationAccess.unavailable,
      };
    } catch (_) {
      // No plugin on this platform (web preview, widget tests).
      return LocationAccess.unavailable;
    }
  }

  /// Only a user-started drive may extend the existing stream past lock.
  /// The Android host owns the one ongoing navigation notification.
  LocationSettings streamSettings({required bool guidance}) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      return AppleSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: guidance ? 5 : 25,
        activityType: guidance
            ? ActivityType.automotiveNavigation
            : ActivityType.other,
        allowBackgroundLocationUpdates: guidance,
        showBackgroundLocationIndicator: guidance,
      );
    }
    if (guidance &&
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: 5,
        intervalDuration: const Duration(seconds: 2),
      );
    }
    return LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: guidance ? 5 : 25,
    );
  }

  Stream<Position> positionUpdates({bool guidance = false}) =>
      Geolocator.getPositionStream(
        locationSettings: streamSettings(guidance: guidance),
      );

  /// A distance-filtered stream can be silent at a stoplight. Request one
  /// measurement without cancelling the stream or using a last-known point.
  Future<Position> currentPosition() => Geolocator.getCurrentPosition(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      timeLimit: confirmationLimit,
    ),
  );

  Stream<Place> watch({bool guidance = false}) =>
      positionUpdates(guidance: guidance)
          .map((p) => accept(p, guidance: guidance))
          .where((point) => point != null)
          .cast<Place>();

  /// Both the stream and a one-shot confirmation must pass the same checks.
  /// Ignore old packets. Report unreliable new samples as recoverable errors
  /// so a single bad reading cannot advance guidance or poison the history.
  Place? accept(Position p, {required bool guidance}) {
    final age = now.difference(p.timestamp);
    final previous = _accepted;
    if (age > (guidance ? _guidanceMaxAge : maxAge) ||
        age < -_clockTolerance ||
        (previous != null && !p.timestamp.isAfter(previous.timestamp))) {
      return null;
    }
    if (!p.latitude.isFinite ||
        p.latitude.abs() > 90 ||
        !p.longitude.isFinite ||
        p.longitude.abs() > 180 ||
        !p.accuracy.isFinite ||
        p.accuracy <= 0 ||
        p.accuracy > _maxAccuracyMeters) {
      throw const FormatException('Unreliable position');
    }
    if (guidance && previous != null) {
      final elapsed = p.timestamp.difference(previous.timestamp);
      if (elapsed <= maxAge) {
        // A generous road-speed ceiling plus both uncertainty radii catches
        // GPS jumps without assuming which road the driver is on.
        final meters = _meters(previous, p);
        final allowance =
            previous.accuracy +
            p.accuracy +
            DriverFix.maxMetersPerSecond *
                elapsed.inMilliseconds /
                Duration.millisecondsPerSecond;
        if (meters > allowance) {
          throw const FormatException('Implausible position change');
        }
      }
    }
    final fix = _driverFix(p, previous);
    _accepted = p;
    return fix;
  }

  static double _meters(Position a, Position b) =>
      Geo.haversineKm(a.latitude, a.longitude, b.latitude, b.longitude) * 1000;

  DriverFix _driverFix(Position p, Position? previous) {
    final validSpeed =
        p.hasSpeed &&
        p.speed.isFinite &&
        p.speed >= 0 &&
        p.speed <= DriverFix.maxMetersPerSecond &&
        (!p.hasSpeedAccuracy || (p.speedAccuracy >= 0 && p.speedAccuracy <= 5));
    double? speed = validSpeed ? p.speed : null;
    double? direction;

    // The guidance confirmation comes after 12 quiet seconds at a light.
    // Retain orientation for a stationary fix, never infer across the gap.
    if (previous != null) {
      final gap = p.timestamp.difference(previous.timestamp);
      if (gap > _guidanceMaxAge) {
        _courseAnchor = null;
        if (gap > maxAge ||
            (speed ?? 0) >= 2 ||
            _meters(previous, p) > previous.accuracy + p.accuracy) {
          _course = null;
        }
      }
    }

    // Accumulate enough displacement to separate direction from GPS drift.
    // No compass permissions or predicted positions are needed.
    final anchor = _courseAnchor;
    if (anchor == null ||
        p.timestamp.difference(anchor.timestamp) > _guidanceMaxAge) {
      _courseAnchor = p;
    } else {
      final seconds =
          p.timestamp.difference(anchor.timestamp).inMilliseconds / 1000;
      final meters = _meters(anchor, p);
      if (seconds >= 0.5 &&
          meters >= math.max(8, anchor.accuracy + p.accuracy)) {
        final inferred = meters / seconds;
        if (inferred >= 2 && inferred <= DriverFix.maxMetersPerSecond) {
          speed ??= inferred;
          final east =
              (p.longitude - anchor.longitude) *
              math.cos(p.latitude * math.pi / 180);
          direction =
              math.atan2(east, p.latitude - anchor.latitude) * 180 / math.pi;
        }
        _courseAnchor = p;
      }
    }
    // A real northbound course is zero. Use the plugin's presence flags to
    // distinguish it from a missing value, and hold direction while stopped.
    if (speed != null && speed >= 2) {
      if (p.hasHeading &&
          p.heading >= 0 &&
          p.heading < 360 &&
          (!p.hasHeadingAccuracy ||
              (p.headingAccuracy >= 0 && p.headingAccuracy <= 30))) {
        direction = p.heading;
      }
      if (direction != null) {
        if (_course == null || DriverFix.turn(_course!, direction).abs() >= 4) {
          _course = direction % 360;
        }
      }
    } else if (validSpeed) {
      _courseAnchor = p;
    }
    final freshCourse = direction != null && speed != null && speed >= 2;
    // A missing speed sample between fixes shouldn't pump the zoom. Only
    // carry speed for framing, never as evidence for accepting a new course.
    final last = _lastSpeed;
    if (speed != null) {
      _lastSpeed = (time: p.timestamp, speed: speed);
    } else if (last != null &&
        p.timestamp.difference(last.time) <= const Duration(seconds: 3)) {
      speed = last.speed;
    }
    return DriverFix(
      p.latitude,
      p.longitude,
      p.timestamp,
      course: _course,
      speed: speed,
      accuracyMeters: p.accuracy,
      freshCourse: freshCourse,
    );
  }
}
