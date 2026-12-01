import 'package:flutter/foundation.dart';

/// Mapbox settings, read from `--dart-define-from-file=mapbox.json`.
///
/// Only the public token (`pk.…`) belongs here. It ships inside the app, so
/// restrict it in the Mapbox account (see `docs/mapbox-setup.md`). The secret
/// token used for routing lives only in the Supabase Edge Function.
class MapboxConfig {
  MapboxConfig._();

  static const accessToken = String.fromEnvironment('MAPBOX_ACCESS_TOKEN');

  /// True when a public token is set and the platform has the native SDK.
  /// Without it the app draws its schematic map and estimates routes.
  static bool get isConfigured =>
      accessToken.startsWith('pk.') &&
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android);

  /// Service area: Luzon and its nearby islands, as west, south, east, north.
  /// The camera, place search and routing stay inside it.
  static const luzonWest = 116.9;
  static const luzonSouth = 12.3;
  static const luzonEast = 124.6;
  static const luzonNorth = 18.7;

  static bool inLuzon(double lat, double lng) =>
      lat >= luzonSouth &&
      lat <= luzonNorth &&
      lng >= luzonWest &&
      lng <= luzonEast;

  /// The same box as a Mapbox `bbox` parameter.
  static const bbox = '$luzonWest,$luzonSouth,$luzonEast,$luzonNorth';
}
