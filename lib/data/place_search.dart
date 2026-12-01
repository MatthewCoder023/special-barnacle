import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/config/mapbox_config.dart';
import 'models.dart';

/// One place found by [PlaceSearch].
class PlaceHit {
  const PlaceHit({required this.place, required this.detail});

  final Place place;

  /// Address or area, shown under the name.
  final String detail;
}

/// Destination search with the Mapbox Search Box API (`/forward`), limited
/// to Luzon and ranked by distance from the driver.
///
/// One request per search, made only after typing pauses, so ordinary use
/// stays well inside the free monthly requests. It uses the app's public
/// token, which is meant to be shipped in apps.
class PlaceSearch {
  PlaceSearch({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static bool get isAvailable => MapboxConfig.accessToken.startsWith('pk.');

  /// Places matching [query] near [near]. Returns an empty list on any
  /// failure, so local results still show.
  Future<List<PlaceHit>> search(String query, {required Place near}) async {
    final q = query.trim();
    if (!isAvailable || q.length < 3) return const [];
    final uri = Uri.https('api.mapbox.com', '/search/searchbox/v1/forward', {
      'q': q,
      'access_token': MapboxConfig.accessToken,
      'country': 'PH',
      'bbox': MapboxConfig.bbox,
      'proximity': '${near.lng},${near.lat}',
      'language': 'en',
      'limit': '8',
      'types': 'poi,address,street,neighborhood,locality,place',
    });
    try {
      final res = await _client.get(uri).timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return const [];
      final features =
          (jsonDecode(res.body) as Map<String, dynamic>)['features'] as List? ??
          const [];
      final hits = <PlaceHit>[];
      for (final f in features) {
        final props = (f as Map)['properties'] as Map? ?? const {};
        final coords = (f['geometry'] as Map?)?['coordinates'] as List?;
        if (coords == null || coords.length < 2) continue;
        final lng = (coords[0] as num).toDouble();
        final lat = (coords[1] as num).toDouble();
        if (!MapboxConfig.inLuzon(lat, lng)) continue;
        hits.add(
          PlaceHit(
            place: Place(props['name'] as String? ?? q, lat, lng),
            detail:
                props['full_address'] as String? ??
                props['place_formatted'] as String? ??
                '',
          ),
        );
      }
      return hits;
    } catch (_) {
      return const [];
    }
  }
}
