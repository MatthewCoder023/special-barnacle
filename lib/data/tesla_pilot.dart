import 'package:flutter/foundation.dart';

import 'battery_readings.dart';
import 'remote/remote_store.dart';

/// One signed-in catalog selection. Only the server knows the approved VIN.
/// Replacing this object invalidates every request from the previous session.
class TeslaPilot extends ChangeNotifier {
  TeslaPilot({
    required this.key,
    required this.store,
    required this.now,
    required this.onReading,
    required this.onDisconnect,
    required this.profileSaved,
  });

  final BatteryKey key;
  final RemoteStore store;
  final DateTime Function() now;
  final ValueChanged<VehicleBatteryUpdate> onReading;
  final VoidCallback onDisconnect;
  final Future<void> profileSaved;

  /// Null until the server confirms this account is eligible for the pilot.
  bool? get linked => _linked;
  bool? _linked;
  DateTime? _nextRead;
  bool _closed = false;
  int _request = 0;
  bool _changing = false;
  bool _reading = false;

  bool get _current => !_closed && store.userId == key.account;

  Future<Map<String, dynamic>?> _call(String action, int request) async {
    try {
      await profileSaved;
      if (!_current || request != _request) return null;
      final response = await store
          .callFunction('tesla-battery', {
            'action': action,
            'vehicleId': key.model,
          })
          .timeout(const Duration(seconds: 16));
      if (_current &&
          request == _request &&
          response['account'] == key.account &&
          response['vehicleId'] == key.model) {
        return response;
      }
    } catch (_) {
      // An unavailable pilot must never block a route or replace a reading.
    }
    return null;
  }

  Future<void> refresh({bool force = false}) async {
    if (!_current || _changing || _reading) return;
    final time = now();
    if (!force && (_linked == false || (_nextRead?.isAfter(time) ?? false))) {
      return;
    }
    _nextRead = time.add(const Duration(minutes: 2));
    _reading = true;
    final request = ++_request;
    final response = await _call('read', request);
    _reading = false;
    if (!_current || request != _request) return;
    final linked = response?['linked'];
    if (linked is! bool) return;
    if (linked != _linked) {
      final previous = _linked;
      _linked = linked;
      if (previous == true && !linked) onDisconnect();
      if (_current) notifyListeners();
    }
    if (!_current || !linked) return;
    final reading = response?['reading'];
    if (reading is! Map || reading['observedAt'] is! int) return;
    final ms = reading['observedAt'] as int;
    final age = now().millisecondsSinceEpoch - ms;
    const lifetime = Duration(minutes: 5);
    if (ms <= 0 || age < 0 || age >= lifetime.inMilliseconds) return;
    final percent = reading['percent'];
    if (percent != null &&
        (percent is! num ||
            !percent.isFinite ||
            percent < 0 ||
            percent > 100)) {
      return;
    }
    final status = reading['charging'];
    final charging = ChargingState.values
        .where((s) => s.name == status)
        .firstOrNull;
    if (percent == null && charging == null) return;
    final at = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    onReading(
      VehicleBatteryUpdate(
        key: key,
        observedAt: at,
        validUntil: at.add(lifetime),
        percent: (percent as num?)?.toDouble(),
        charging: charging,
      ),
    );
  }

  Future<Uri?> startConsent() async {
    if (!_current || _changing || _linked != false) return null;
    _changing = true;
    try {
      final response = await _call('connect', ++_request);
      final value = response?['url'];
      final uri = value is String ? Uri.tryParse(value) : null;
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.authority != 'auth.tesla.com' ||
          uri.path != '/oauth2/v3/authorize' ||
          uri.queryParameters['scope'] !=
              'openid offline_access vehicle_device_data') {
        return null;
      }
      return uri;
    } finally {
      _changing = false;
    }
  }

  Future<bool> disconnect() async {
    if (!_current || _changing || _linked != true) return false;
    _changing = true;
    try {
      final response = await _call('disconnect', ++_request);
      if (response?['linked'] != false) return false;
      _linked = false;
      onDisconnect();
      if (_current) notifyListeners();
      return true;
    } finally {
      _changing = false;
    }
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
