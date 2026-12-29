import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'models.dart';

typedef BatteryReading = ({double percent, DateTime updatedAt});

/// The profile identifies a catalog model, not a physical car. Sample models
/// have no database id, so use their stable catalog names instead.
typedef BatteryKey = ({String account, String model});

enum BatterySource { planningDefault, manual, vehicle, tripEstimate }

enum ChargingState {
  unknown,
  disconnected,
  pluggedIn,
  charging,
  paused,
  completed,
  interrupted,
}

/// Local handoff for a trusted vehicle connection. Charge state and
/// percentage can arrive separately and must have their own observation times.
class VehicleBatteryUpdate {
  const VehicleBatteryUpdate({
    required this.key,
    required this.observedAt,
    required this.validUntil,
    this.percent,
    this.charging,
  });

  final BatteryKey key;
  final DateTime observedAt;
  final DateTime validUntil;
  final double? percent;
  final ChargingState? charging;
}

class BatterySnapshot {
  const BatterySnapshot({
    required this.key,
    required this.percent,
    required this.source,
    required this.updatedAt,
    required this.charging,
    required this.chargingAt,
    required this.chargingUntil,
  });

  final BatteryKey? key;
  final double percent;
  final BatterySource source;
  final DateTime? updatedAt;
  final ChargingState charging;
  final DateTime? chargingAt;
  final DateTime? chargingUntil;
}

BatteryKey? batteryKey(AppUser? user, {Vehicle? vehicle}) {
  final car = vehicle ?? user?.vehicle;
  if (user == null || car == null) return null;
  return (
    account: user.id,
    model: car.id ?? jsonEncode([car.brand, car.model, car.type.name]),
  );
}

/// One manual reading per account and vehicle on this device. The existing
/// Supabase Flutter preferences adapter needs no signed-in Supabase client.
/// These keys are independent of session storage and of other projects.
class BatteryReadings {
  BatteryReadings.local({required String scope})
    : this(
        createStorage: SharedPreferencesGotrueAsyncStorage.new,
        scope: scope,
      );

  BatteryReadings({this._createStorage, this._scope = 'sample'});

  final GotrueAsyncStorage Function()? _createStorage;
  late final GotrueAsyncStorage? _storage = _createStorage?.call();
  final String _scope;
  final _values = <BatteryKey, BatteryReading>{};
  // Only driver entries go to preferences. Provider observations are scoped
  // to this session and never replace a manual reading on disk.
  final _measured = <BatteryKey, VehicleBatteryUpdate>{};
  final _states = <BatteryKey, VehicleBatteryUpdate>{};
  Future<void> _writes = Future.value();

  String _key(BatteryKey key) =>
      'evyahe.battery.v1.${jsonEncode([_scope, key.account, key.model])}';

  BatteryReading? operator [](BatteryKey? key) => _values[key];

  /// Only fresh observations that still take precedence over manual input
  /// can adjust a drive. The profile can display older readings with a date.
  BatteryReading? liveReading(BatteryKey key, DateTime now) {
    final value = _measured[key];
    if (value == null ||
        !now.isBefore(value.validUntil) ||
        !_afterManual(value.observedAt, _values[key])) {
      return null;
    }
    return (percent: value.percent!, updatedAt: value.observedAt);
  }

  BatterySnapshot snapshot(
    BatteryKey? key,
    DateTime now, {
    double? tripEstimate,
  }) {
    final manual = _values[key];
    final measured = _measured[key];
    final status = _states[key];
    final state = status != null && now.isBefore(status.validUntil)
        ? status.charging!
        : ChargingState.unknown;
    // An active journey has its own starting reading and distance estimate.
    // A profile change must not silently rebase it mid-drive.
    final BatterySource source;
    final double percent;
    final DateTime? updatedAt;
    if (key != null && tripEstimate != null && _validPct(tripEstimate)) {
      source = BatterySource.tripEstimate;
      percent = tripEstimate;
      updatedAt = now.toUtc();
    } else if (measured != null && _afterManual(measured.observedAt, manual)) {
      source = BatterySource.vehicle;
      percent = measured.percent!;
      updatedAt = measured.observedAt.toUtc();
    } else {
      source = manual == null
          ? BatterySource.planningDefault
          : BatterySource.manual;
      percent = manual?.percent ?? 62;
      updatedAt = manual?.updatedAt;
    }
    return BatterySnapshot(
      key: key,
      source: source,
      percent: percent,
      updatedAt: updatedAt,
      charging: state,
      chargingAt: status?.observedAt.toUtc(),
      chargingUntil: state == ChargingState.charging
          ? status!.validUntil.toUtc()
          : null,
    );
  }

  static bool _validPct(double pct) => pct.isFinite && pct >= 0 && pct <= 100;
  // Preferences store milliseconds. A manual correction wins a timestamp tie.
  static bool _afterManual(DateTime at, BatteryReading? manual) =>
      manual == null ||
      at.millisecondsSinceEpoch > manual.updatedAt.millisecondsSinceEpoch;

  /// A partial update can advance one field while repeating the other.
  ({bool level, bool charging}) accept(
    VehicleBatteryUpdate update,
    DateTime now,
  ) {
    final key = update.key;
    final at = update.observedAt;
    final pct = update.percent;
    if (at.millisecondsSinceEpoch <= 0 ||
        at.isAfter(now) ||
        !now.isBefore(update.validUntil) ||
        (pct != null && !_validPct(pct))) {
      return (level: false, charging: false);
    }
    bool newerThan(DateTime? previous) =>
        previous == null || at.isAfter(previous);
    final level =
        pct != null &&
        newerThan(_measured[key]?.observedAt) &&
        _afterManual(at, _values[key]);
    final charging =
        update.charging != null && newerThan(_states[key]?.observedAt);
    if (level) _measured[key] = update;
    if (charging) _states[key] = update;
    return (level: level, charging: charging);
  }

  void clearVehicleUpdates() {
    _states.clear();
    _measured.clear();
  }

  void forgetVehicleUpdate(BatteryKey key) {
    _states.remove(key);
    _measured.remove(key);
  }

  Future<bool> restore(BatteryKey key, DateTime now) async {
    final storage = _storage;
    if (storage == null || _values.containsKey(key)) return false;
    try {
      final raw = await storage.getItem(key: _key(key));
      // The driver may have entered a new value while the read was pending.
      if (raw == null || _values.containsKey(key)) return false;
      if (jsonDecode(raw) case {'percent': num pct, 'updatedAt': int ms}) {
        if (pct.isFinite &&
            pct >= 0 &&
            pct <= 100 &&
            ms > 0 &&
            ms <= now.millisecondsSinceEpoch) {
          _values[key] = (
            percent: pct.toDouble(),
            updatedAt: DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
          );
          return true;
        }
      }
    } catch (_) {
      // Missing platform storage or a corrupt record must not block sign-in.
    }
    return false;
  }

  void record(BatteryKey key, double percent, DateTime now) {
    if (!_validPct(percent)) return;
    final reading = (
      percent: percent,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        now.millisecondsSinceEpoch,
        isUtc: true,
      ),
    );
    _values[key] = reading;
    final storage = _storage;
    if (storage == null) return;
    // Keep the slider synchronous. Serialize writes and skip superseded
    // values even when a slow write spans a vehicle or account change.
    _writes = _writes.then((_) async {
      if (_values[key] != reading) return;
      try {
        await storage.setItem(
          key: _key(key),
          value: jsonEncode({
            'percent': percent,
            'updatedAt': reading.updatedAt.millisecondsSinceEpoch,
          }),
        );
      } catch (_) {
        // Keep the in-memory reading usable if preferences are unavailable.
      }
    });
  }
}
