import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/config/mapbox_config.dart';
import 'models.dart';

class PlaceHit {
  const PlaceHit({required this.place, required this.detail});
  final Place place;
  final String detail;
}

enum SearchIssue { offline, timeout, limited, unavailable, invalid }

class SearchResult {
  const SearchResult(this.hits, {this.issue});
  final List<PlaceHit> hits;
  final SearchIssue? issue;
}

/// One temporary Mapbox lookup per settled query. Search Box can find POIs
/// that Geocoding v6 omits. Use the latter for explicit street addresses.
class PlaceSearch {
  const PlaceSearch({this._client, this._token = MapboxConfig.accessToken});

  final http.Client? _client;
  final String _token;

  bool get isAvailable => _token.startsWith('pk.');

  static final _street = RegExp(
    r'\b(avenue|ave|street|st|road|rd|boulevard|blvd|highway|hwy|drive|dr|lane|ln|extension|ext)\.?(?:\s*,|$)',
    caseSensitive: false,
  );

  Future<SearchResult> search(String query, {required Place near}) async {
    final q = query.trim();
    if (!isAvailable || q.length < 3) return const SearchResult([]);
    final address = _street.hasMatch(q);
    final uri = Uri.https(
      'api.mapbox.com',
      address ? '/search/geocode/v6/forward' : '/search/searchbox/v1/forward',
      {
        'q': q,
        'access_token': _token,
        'country': 'PH',
        'bbox': MapboxConfig.bbox,
        'proximity': '${near.lng},${near.lat}',
        'language': 'en',
        'limit': '8',
        if (!address) 'types': 'poi,address,street,neighborhood,locality,place',
      },
    );
    try {
      final response = await (_client?.get(uri) ?? http.get(uri)).timeout(
        const Duration(seconds: 8),
      );
      if (response.statusCode != 200) {
        return SearchResult(
          [],
          issue: response.statusCode == 429
              ? SearchIssue.limited
              : SearchIssue.unavailable,
        );
      }
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      if (body is! Map || body['features'] is! List) {
        return const SearchResult([], issue: SearchIssue.invalid);
      }
      final hits = <PlaceHit>[];
      var malformed = false;
      for (final feature in body['features'] as List) {
        if (feature
            case {
              'properties': {'name': String name},
              'geometry': {'coordinates': [num lng, num lat, ...]},
            }
            when name.trim().isNotEmpty && lng.isFinite && lat.isFinite) {
          if (!MapboxConfig.inLuzon(lat.toDouble(), lng.toDouble())) continue;
          final props = feature['properties'] as Map;
          final detail =
              [
                    props['full_address'],
                    props['place_formatted'],
                    props['address'],
                  ]
                  .whereType<String>()
                  .where((s) => s.trim().isNotEmpty && s != name)
                  .firstOrNull;
          hits.add(
            PlaceHit(
              place: Place(name.trim(), lat.toDouble(), lng.toDouble()),
              detail: detail ?? '',
            ),
          );
        } else {
          malformed = true;
        }
      }
      return SearchResult(
        hits,
        issue: hits.isEmpty && malformed ? SearchIssue.invalid : null,
      );
    } on TimeoutException {
      return const SearchResult([], issue: SearchIssue.timeout);
    } on FormatException {
      return const SearchResult([], issue: SearchIssue.invalid);
    } on http.ClientException {
      return const SearchResult([], issue: SearchIssue.offline);
    } on Exception {
      return const SearchResult([], issue: SearchIssue.unavailable);
    }
  }
}
