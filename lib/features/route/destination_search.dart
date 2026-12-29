import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/config/mapbox_config.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../data/models.dart';
import '../../data/place_search.dart';
import '../../data/seed_data.dart';
import '../../domain/charging_rules.dart';
import '../../state/app_state.dart';

/// Dismissing the sheet returns null. A choice without a place opens the map.
class PlaceChoice {
  const PlaceChoice.onMap() : hit = null;
  const PlaceChoice.selected(PlaceHit value) : hit = value;
  final PlaceHit? hit;
}

final _separators = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _santa = RegExp(r'\bsta\b');
final _santo = RegExp(r'\bsto\b');

String _address(String address, String city) =>
    address.toLowerCase().contains(city.toLowerCase())
    ? address
    : '$address, $city';

String _normalize(String text) => text
    .toLowerCase()
    .replaceAll('ñ', 'n')
    .replaceAll(_separators, ' ')
    .trim()
    .replaceAll(_santa, 'santa')
    .replaceAll(_santo, 'santo');

/// Keep different branches of a business, even when their names match.
bool sameDestination(Place a, Place b) =>
    _normalize(a.name) == _normalize(b.name) &&
    Geo.haversineKm(a.lat, a.lng, b.lat, b.lng) < 0.03;

class _Result {
  const _Result(this.place, this.icon, this.detail, [this.extra = '']);

  _Result.online(PlaceHit hit)
    : place = hit.place,
      detail = hit.detail.isEmpty ? 'Place' : hit.detail,
      icon = 'pin',
      extra = '';
  final Place place;
  final String icon;
  final String detail;
  final String extra;
}

class DestinationSearch extends StatefulWidget {
  const DestinationSearch({
    super.key,
    required this.recent,
    required this.clearRecent,
    this.currentLocation,
    this.near,
    this.search = const PlaceSearch(),
  });

  final List<PlaceHit> recent;
  final VoidCallback clearRecent;
  final Place? currentLocation;
  final Place? near;
  final PlaceSearch search;

  @override
  State<DestinationSearch> createState() => _DestinationSearchState();
}

class _DestinationSearchState extends State<DestinationSearch> {
  final _query = TextEditingController();
  Timer? _debounce;
  int _revision = 0;
  SearchResult _response = const SearchResult([]);
  bool _searching = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    final revision = ++_revision;
    final q = value.trim();
    setState(() {
      _response = const SearchResult([]);
      _searching = widget.search.isAvailable && q.length >= 3;
    });
    if (!_searching) return;
    _debounce = Timer(const Duration(milliseconds: 450), () async {
      final near = widget.near ?? context.read<AppState>().location;
      final response = await widget.search.search(q, near: near);
      // A → B → A also needs a revision check.
      if (!mounted || revision != _revision) return;
      setState(() {
        _response = response;
        _searching = false;
      });
    });
  }

  Iterable<_Result> _local(AppState state) sync* {
    if (widget.currentLocation case final here?) {
      yield _Result(here, 'route', 'Your location');
    }
    for (final p in widget.recent) {
      yield _Result(
        p.place,
        'clock',
        p.detail.isEmpty ? 'Recent destination' : p.detail,
      );
    }
    for (final p in SeedData.places) {
      yield _Result(
        p,
        'pin',
        'Place',
        p.name.startsWith('Bonifacio Global City') ? 'BGC' : '',
      );
    }
    for (final s in state.stations) {
      yield _Result(
        Place(s.name, s.lat, s.lng),
        'charging',
        'Charging station · ${_address(s.address, s.city)}',
        s.operator,
      );
    }
    for (final p in state.directory) {
      yield _Result(
        Place(p.name, p.lat, p.lng),
        'wrench',
        '${p.category.label} · ${_address(p.address, p.city)}',
        p.brands.join(' '),
      );
    }
  }

  List<_Result> _matches(AppState state, Place here) {
    final q = _normalize(_query.text);
    final terms = q.split(' ');
    final results = <_Result>[];
    void add(_Result item) {
      if (!results.any((r) => sameDestination(r.place, item.place))) {
        results.add(item);
      }
    }

    // Preserve current location and recent ordering, and avoid scanning the
    // full station directory for an empty query.
    if (q.isEmpty) {
      for (final item in _local(state)) {
        if (MapboxConfig.inLuzon(item.place.lat, item.place.lng)) add(item);
        if (results.length == 30) break;
      }
      return results;
    }

    final ranked = <({int score, double distance, _Result item})>[];
    for (final item in _local(state)) {
      final p = item.place;
      if (!MapboxConfig.inLuzon(p.lat, p.lng)) continue;
      final name = _normalize(p.name);
      final all = '$name ${_normalize(item.detail)} ${_normalize(item.extra)}';
      if (!terms.every(all.contains)) continue;
      ranked.add((
        score: name == q
            ? 0
            : name.startsWith(q)
            ? 1
            : name.contains(q)
            ? 2
            : 3,
        distance: Geo.haversineKm(here.lat, here.lng, p.lat, p.lng),
        item: item,
      ));
    }
    ranked.sort(
      (a, b) => a.score != b.score
          ? a.score.compareTo(b.score)
          : a.distance.compareTo(b.distance),
    );
    // Preserve Mapbox relevance. Keep strong local matches and the first
    // address/POI visible together, even with a short keyboard viewport.
    for (final r in ranked.where((r) => r.score < 3).take(3)) {
      add(r.item);
    }
    if (_response.hits.isNotEmpty) add(_Result.online(_response.hits.first));
    for (final r in ranked.take(8)) {
      add(r.item);
    }
    for (final hit in _response.hits.skip(1)) {
      add(_Result.online(hit));
    }
    for (final r in ranked.skip(8)) {
      add(r.item);
      if (results.length >= 30) break;
    }
    return results;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final here = widget.near ?? state.location;
    final results = _matches(state, here);
    final q = _query.text.trim();
    final issue = _response.issue;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _query,
          autofocus: true,
          onChanged: _onChanged,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Place, address, station or service provider',
            prefixIcon: const Padding(
              padding: EdgeInsets.all(13),
              child: AppIcon('search', size: 18, color: AppColors.inkSoft),
            ),
            suffixIcon: _query.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    icon: const AppIcon('close', size: 17),
                    onPressed: () {
                      _query.clear();
                      _onChanged('');
                    },
                  ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Pressable(
                onTap: () =>
                    Navigator.of(context).pop(const PlaceChoice.onMap()),
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  child: Row(
                    children: [
                      AppIcon('pin', size: 18, color: AppColors.tealDeep),
                      SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          'Choose on map',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (q.isEmpty && widget.recent.isNotEmpty)
              TextButton(
                onPressed: () {
                  widget.clearRecent();
                  setState(() {});
                },
                child: const Text('Clear recent'),
              ),
          ],
        ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: AppLoadingIndicator(label: 'Searching places'),
          )
        else if (issue != null)
          Row(
            children: [
              Expanded(
                child: Text(switch (issue) {
                  SearchIssue.offline =>
                    'Check your connection to search online.',
                  SearchIssue.timeout => 'Online search timed out.',
                  SearchIssue.limited =>
                    'Search limit reached. Try again later.',
                  SearchIssue.unavailable ||
                  SearchIssue.invalid => 'Online search is unavailable.',
                }, style: Theme.of(context).textTheme.bodySmall),
              ),
              TextButton(
                onPressed: () => _onChanged(q),
                child: const Text('Retry'),
              ),
            ],
          )
        else if (results.isEmpty)
          EmptyState(
            icon: 'search',
            title: 'Nothing matches',
            message: !widget.search.isAvailable
                ? 'Only local places are available. Try a station, service provider or map pin.'
                : q.length < 3
                ? 'Type at least 3 characters to search online.'
                : 'Try a street, landmark or city in Luzon.',
          ),
        for (final r in results)
          Pressable(
            onTap: () => Navigator.of(context).pop(
              PlaceChoice.selected(PlaceHit(place: r.place, detail: r.detail)),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    alignment: Alignment.center,
                    decoration: const BoxDecoration(
                      color: AppColors.cyanSoft,
                      shape: BoxShape.circle,
                    ),
                    child: AppIcon(r.icon, size: 17, color: AppColors.cyanDeep),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.place.name,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${r.detail} · about ${km(Geo.roadKm(here.lat, here.lng, r.place.lat, r.place.lng))}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
