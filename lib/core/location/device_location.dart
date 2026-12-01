import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../../data/models.dart';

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

/// The phone's GPS position, through `geolocator`. It is free and stays on
/// the device: only the screens that need a starting point (route planning,
/// nearest stations, place search) read it.
class DeviceLocation {
  const DeviceLocation();

  /// Asks for permission when it has not been decided yet.
  Future<LocationAccess> request() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        return LocationAccess.off;
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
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

  /// Position updates after moving at least 25 m.
  Stream<Place> watch() => Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 25,
    ),
  ).map((p) => Place('Your location', p.latitude, p.longitude));
}
