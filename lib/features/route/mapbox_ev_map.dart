import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter_svg/flutter_svg.dart';

import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' as mb;
import 'package:material_ui/material_ui.dart';

import '../../core/config/mapbox_config.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/glass.dart';
import '../../data/models.dart';
import 'ev_map.dart';

/// The Mapbox map behind [EvMapView], which describes what it shows.
///
/// It uses the Mapbox Standard style, toned down so EVYAHE's own layers stand
/// out, and keeps the camera inside Luzon. Everything EVYAHE draws comes from
/// a handful of GeoJSON sources that are replaced when the inputs change, so
/// no marker objects are kept in sync by hand.
class MapboxEvMap extends StatefulWidget {
  const MapboxEvMap({super.key, required this.config, required this.onFailed});

  final EvMapView config;

  /// Called when the style cannot load, for example with a bad token.
  final VoidCallback onFailed;

  @override
  State<MapboxEvMap> createState() => MapboxEvMapState();
}

class MapboxEvMapState extends State<MapboxEvMap> {
  static const _stations = 'evy-stations';
  static const _pins = 'evy-pins';
  static const _routes = 'evy-routes';
  static const _traveled = 'evy-traveled';
  static const _me = 'evy-me';

  mb.MapboxMap? _map;
  bool _styleReady = false;

  /// The last GeoJSON sent to each source, so unchanged data is not resent.
  final _sent = <String, String>{};

  /// Coalesces updates: during navigation the inputs change every frame, but
  /// the map only needs about fifteen updates a second.
  Timer? _syncTimer;
  bool _syncing = false;
  bool _routeSyncPending = false;
  bool _layersDirty = true;

  bool _cameraReady = false;
  VoidCallback? _pendingCamera;
  int _cameraRevision = 0;
  bool _reduced = false;
  Timer? _cameraMotion;

  void _interruptCamera() {
    _pendingCamera = null;
    _cameraRevision++;
    if (_cameraMotion?.isActive ?? false) {
      _cameraMotion!.cancel();
      _map?.cancelCameraAnimation().catchError((Object e) {
        debugPrint('EVYAHE map (cancel camera): $e');
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduced(context);
    if (reduced && !_reduced && _cameraReady) {
      _map?.cancelCameraAnimation().catchError((Object e) {
        debugPrint('EVYAHE map (cancel camera): $e');
      });
    }
    _reduced = reduced;
  }

  @override
  void didUpdateWidget(MapboxEvMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.bottomInset != widget.config.bottomInset) {
      _placeOrnaments();
    }
    // A simulation tick only changes progress. Avoid encoding every station
    // and the entire road geometry again for each position update.
    final old = oldWidget.config;
    final next = widget.config;
    final routeChanged =
        old.selectedRoute != next.selectedRoute ||
        !listEquals(old.routes, next.routes);
    if (old.markers != next.markers || routeChanged) _layersDirty = true;
    // Draw a new route alongside the camera move. Only continuous position
    // changes should wait behind the simulation throttle.
    if (routeChanged || (old.progress == null) != (next.progress == null)) {
      _syncTimer?.cancel();
      if (_syncing) {
        _routeSyncPending = true;
      } else {
        unawaited(_sync());
      }
    } else {
      _scheduleSync();
    }
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _cameraMotion?.cancel();
    super.dispose();
  }

  // ───────────────────────────── Camera ─────────────────────────────

  static mb.Point _point(double lat, double lng) =>
      mb.Point(coordinates: mb.Position(lng, lat));

  static mb.Point _at(Place p) => _point(p.lat, p.lng);

  /// Keeps framed content clear of the floating controls and bottom panel.
  mb.MbxEdgeInsets _padding() => mb.MbxEdgeInsets(
    top: MediaQuery.paddingOf(context).top + 90,
    left: 44,
    bottom: widget.config.bottomInset + 28,
    right: 44,
  );

  /// Size of the map view, recorded on each build.
  Size _viewSize = Size.zero;

  /// Web Mercator position of a coordinate in a 512-point world (zoom 0).
  static Offset _mercator(double lat, double lng) {
    final s = math.sin(lat.clamp(-85.0, 85.0) * math.pi / 180);
    return Offset(
      (lng + 180) / 360 * 512,
      (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * 512,
    );
  }

  /// A camera showing every point in [points] inside the padded area.
  mb.CameraOptions? _cameraFor(List<Place> points) {
    final pad = _padding();
    final width = _viewSize.width - pad.left - pad.right;
    final height = _viewSize.height - pad.top - pad.bottom;
    if (width <= 0 || height <= 0) return null;
    final xy = [for (final p in points) _mercator(p.lat, p.lng)];
    final minX = xy.map((o) => o.dx).reduce(math.min);
    final maxX = xy.map((o) => o.dx).reduce(math.max);
    final minY = xy.map((o) => o.dy).reduce(math.min);
    final maxY = xy.map((o) => o.dy).reduce(math.max);
    // Fit both spans; a single point or a tiny route stops at zoom 16.
    final zoomX = maxX > minX ? math.log(width / (maxX - minX)) / math.ln2 : 16;
    final zoomY = maxY > minY
        ? math.log(height / (maxY - minY)) / math.ln2
        : 16;
    final zoom = math.min(math.min(zoomX, zoomY).toDouble(), 16.0);
    // Back from Mercator to a coordinate for the middle of the box.
    final cx = (minX + maxX) / 2 / 512, cy = (minY + maxY) / 2 / 512;
    final lng = cx * 360 - 180;
    final lat = math.atan(_sinh(math.pi * (1 - 2 * cy))) * 180 / math.pi;
    return mb.CameraOptions(
      center: _point(lat, lng),
      zoom: math.max(zoom, 5.5),
      padding: pad,
    );
  }

  static double _sinh(double x) => (math.exp(x) - math.exp(-x)) / 2;

  Future<void> _move(mb.MapboxMap map, mb.CameraOptions camera) {
    _cameraMotion?.cancel();
    if (_reduced) return map.setCamera(camera);
    // The native call returns when easing starts. Limit gesture cancellation
    // to our own move so later Mapbox zoom and pan gestures run normally.
    _cameraMotion = Timer(AppMotion.slow, () => _cameraMotion = null);
    return map.easeTo(
      camera,
      mb.MapAnimationOptions(duration: AppMotion.slow.inMilliseconds),
    );
  }

  /// Moves the camera so every point in [points] is visible.
  Future<void> fitTo(List<Place> points) async {
    final map = _map;
    if (points.isEmpty) return;
    _cameraRevision++;
    if (!_cameraReady || map == null) {
      _pendingCamera = () => fitTo(points);
      return;
    }
    try {
      // Computed here: on iOS the plugin's camera-for-coordinates call
      // throws and the bounds form returns the current zoom unchanged.
      final camera = _cameraFor(points);
      if (camera == null || !mounted) return;
      await _move(map, camera);
    } catch (e) {
      debugPrint('EVYAHE map (fit): $e');
      // A camera that cannot be computed leaves the view where it is.
    }
  }

  /// Returns to the driver's position at the default zoom.
  Future<void> recenter() async {
    final map = _map;
    _cameraRevision++;
    if (!_cameraReady || map == null) {
      _pendingCamera = recenter;
      return;
    }
    try {
      await _move(
        map,
        mb.CameraOptions(
          center: _at(widget.config.origin),
          zoom: 13.5,
          padding: _padding(),
        ),
      );
    } catch (e) {
      debugPrint('EVYAHE map (recenter): $e');
    }
  }

  // ─────────────────────────── Map lifecycle ───────────────────────────

  Future<void> _onMapCreated(mb.MapboxMap map) async {
    _map = map;
    _cameraReady = false;
    try {
      await map.setBounds(
        mb.CameraBoundsOptions(
          bounds: mb.CoordinateBounds(
            southwest: _point(MapboxConfig.luzonSouth, MapboxConfig.luzonWest),
            northeast: _point(MapboxConfig.luzonNorth, MapboxConfig.luzonEast),
            infiniteBounds: false,
          ),
          minZoom: 5.5,
        ),
      );
      if (!mounted) return;
      await map.setCamera(
        mb.CameraOptions(
          center: _at(widget.config.origin),
          zoom: 12.5,
          padding: _padding(),
        ),
      );
      // A flat, north-up map: rotation and tilt add little when choosing
      // stations and only make the route harder to read.
      await map.gestures.updateSettings(
        mb.GesturesSettings(rotateEnabled: false, pitchEnabled: false),
      );
      await map.compass.updateSettings(mb.CompassSettings(enabled: false));
      await map.scaleBar.updateSettings(mb.ScaleBarSettings(enabled: false));
      await _placeOrnaments();
    } catch (e) {
      debugPrint('EVYAHE map (setup): $e');
      // Settings are cosmetic; the map still works without them.
    }
    if (!mounted || map != _map) return;
    _cameraReady = true;
    final move = _pendingCamera;
    _pendingCamera = null;
    move?.call();
  }

  /// The Mapbox logo and attribution must stay visible, so lift them above
  /// the bottom panel.
  Future<void> _placeOrnaments() async {
    final map = _map;
    if (map == null) return;
    final bottom = widget.config.bottomInset + 6;
    try {
      await map.logo.updateSettings(mb.LogoSettings(marginBottom: bottom));
      await map.attribution.updateSettings(
        mb.AttributionSettings(
          marginBottom: bottom,
          iconColor: AppColors.inkSoft.toARGB32(),
        ),
      );
    } catch (e) {
      debugPrint('EVYAHE map (ornaments): $e');
    }
  }

  /// The brand guide's "Map Navy" pin, drawn from its SVG into a bitmap the
  /// style can use for the destination marker.
  static const _pinImage = 'evy-map-pin';
  static const _pinWidth = 34.0;
  static const _pinScale = 3.0;

  Future<void> _addPinImage(mb.MapboxMap style) async {
    try {
      final svg = await vg.loadPicture(
        const SvgAssetLoader('assets/brand/map_pin.svg'),
        null,
      );
      final w = (_pinWidth * _pinScale).round();
      final h = (w * svg.size.height / svg.size.width).round();
      final recorder = ui.PictureRecorder();
      Canvas(recorder)
        ..scale(w / svg.size.width, h / svg.size.height)
        ..drawPicture(svg.picture);
      final image = await recorder.endRecording().toImage(w, h);
      svg.picture.dispose();
      await style.addImage(
        _pinImage,
        _pinScale,
        await mb.StyleImage.fromImage(image),
      );
      image.dispose();
    } catch (e) {
      debugPrint('EVYAHE map (pin image): $e');
    }
  }

  Future<void> _onStyleLoaded(mb.StyleLoadedEventData _) async {
    final map = _map;
    if (map == null) return;
    final style = map;
    try {
      // Standard style settings: daylight, muted colors, no 3D buildings.
      await style.setStyleImportConfigProperties('basemap', {
        'lightPreset': 'day',
        'theme': 'faded',
        'show3dObjects': false,
        'showTransitLabels': false,
      });
    } catch (e) {
      debugPrint('EVYAHE map (style config): $e');
      // Older or custom styles may not have these settings.
    }
    try {
      // Sources are added as raw style JSON: the plugin's typed
      // `GeoJsonSource` drops the clustering settings on iOS.
      const empty = {'type': 'FeatureCollection', 'features': <Object>[]};
      await style.addStyleSource(
        _stations,
        jsonEncode({
          'type': 'geojson',
          'data': empty,
          'cluster': true,
          'clusterRadius': 44,
          'clusterMaxZoom': 11,
        }),
      );
      for (final id in [_routes, _traveled, _pins, _me]) {
        await style.addStyleSource(
          id,
          jsonEncode({'type': 'geojson', 'data': empty}),
        );
      }
      await _addPinImage(style);
      for (final layer in _layers()) {
        await style.addStyleLayer(jsonEncode(layer), null);
      }
    } catch (e) {
      debugPrint('EVYAHE map (layers): $e');
      // Already added (the style reloaded); keep going and refresh the data.
    }
    _addInteractions(map);
    _styleReady = true;
    _sent.clear();
    _layersDirty = true;
    await _sync();
  }

  void _onLoadError(mb.MapLoadingErrorEventData e) {
    // Only a style failure means the map is unusable (usually a bad or
    // restricted token). Missing tiles fix themselves when back online.
    if (e.type == mb.MapLoadErrorType.STYLE) widget.onFailed();
  }

  // ─────────────────────────── Interactions ───────────────────────────

  bool _interactionsAdded = false;

  void _addInteractions(mb.MapboxMap map) {
    if (_interactionsAdded) return;
    _interactionsAdded = true;
    for (final layer in ['evy-station-dots', 'evy-pin-dots']) {
      map.addInteraction(
        mb.TapInteraction(
          mb.FeaturesetDescriptor(layerId: layer),
          (feature, _) => _tapMarker(feature.properties['i']),
        ),
      );
    }
    map.addInteraction(
      mb.TapInteraction(
        mb.FeaturesetDescriptor(layerId: 'evy-clusters'),
        (feature, _) => _zoomInto(feature.geometry),
      ),
    );
  }

  void _tapMarker(Object? index) {
    if (index is! num) return;
    final markers = widget.config.markers;
    final i = index.toInt();
    if (i >= 0 && i < markers.length) markers[i].onTap?.call();
  }

  Future<void> _zoomInto(Map<String?, Object?> geometry) async {
    final map = _map;
    final c = geometry['coordinates'];
    if (map == null || c is! List || c.length < 2) return;
    final revision = ++_cameraRevision;
    try {
      final state = await map.getCameraState();
      if (!mounted || map != _map || revision != _cameraRevision) return;
      await _move(
        map,
        mb.CameraOptions(
          center: _point((c[1] as num).toDouble(), (c[0] as num).toDouble()),
          zoom: state.zoom + 2,
        ),
      );
    } catch (e) {
      debugPrint('EVYAHE map (cluster zoom): $e');
    }
  }

  // ─────────────────────────────── Data ───────────────────────────────

  void _scheduleSync() {
    if (_syncTimer?.isActive ?? false) return;
    _syncTimer = Timer(const Duration(milliseconds: 66), _sync);
  }

  Future<void> _sync() async {
    if (!mounted || !_styleReady) return;
    if (_syncing) {
      _scheduleSync();
      return;
    }
    _syncing = true;
    try {
      if (_layersDirty) {
        _layersDirty = false;
        await _syncLayers(widget.config);
      }
      if (mounted) await _syncPosition();
    } finally {
      _syncing = false;
      if (_routeSyncPending && mounted) {
        _routeSyncPending = false;
        unawaited(_sync());
      }
    }
  }

  Future<void> _syncPosition() async {
    final c = widget.config;
    final selected = c.selectedRoute < c.routes.length
        ? c.routes[c.selectedRoute]
        : null;
    final progress = c.progress;
    final traveled = selected != null && progress != null
        ? _alongRoute(selected, progress)
        : null;
    final here = traveled?.last ?? c.origin;
    await _send(_traveled, [
      if (traveled != null && traveled.length > 1)
        _lineFeature(traveled, const {}),
    ]);
    await _send(_me, [_pointFeature(here, const {})]);
  }

  Future<void> _syncLayers(EvMapView c) async {
    final stations = <Map<String, Object?>>[];
    final pins = <Map<String, Object?>>[];
    for (var i = 0; i < c.markers.length; i++) {
      final m = c.markers[i];
      final props = <String, Object?>{
        'i': i,
        'name': m.place.name,
        // The schematic's pale grey disappears on the muted basemap.
        'color': _hex(
          m.tone == Tone.neutral ? AppColors.inkSoft : markerColor(m.tone),
        ),
        'dim': m.dim,
        if (m.badge != null) 'badge': m.badge,
        if (m.kind != MarkerKind.station) 'kind': m.kind.name,
        // The destination itself gets the navy pin; the chosen start keeps a
        // plain dot.
        if (m.kind == MarkerKind.destination && m.tone != Tone.neutral)
          'pin': true,
      };
      (m.kind == MarkerKind.station ? stations : pins).add(
        _pointFeature(m.place, props),
      );
    }

    await _send(_stations, stations);
    await _send(_pins, pins);
    await _send(_routes, [
      for (var i = 0; i < c.routes.length; i++)
        if (c.routes[i].length > 1)
          _lineFeature(c.routes[i], {'sel': i == c.selectedRoute}),
    ]);
  }

  Future<void> _send(String source, List<Map<String, Object?>> features) async {
    final map = _map;
    if (map == null || !mounted) return;
    final data = jsonEncode({
      'type': 'FeatureCollection',
      'features': features,
    });
    if (_sent[source] == data) return;
    _sent[source] = data;
    try {
      await map.setStyleSourceProperty(source, 'data', data);
    } catch (e) {
      debugPrint('EVYAHE map (source $source): $e');
      _sent.remove(source);
      if (source == _stations || source == _pins || source == _routes) {
        _layersDirty = true;
      }
    }
  }

  static Map<String, Object?> _pointFeature(
    Place p,
    Map<String, Object?> props,
  ) => {
    'type': 'Feature',
    'geometry': {
      'type': 'Point',
      'coordinates': [p.lng, p.lat],
    },
    'properties': props,
  };

  static Map<String, Object?> _lineFeature(
    List<Place> line,
    Map<String, Object?> props,
  ) => {
    'type': 'Feature',
    'geometry': {
      'type': 'LineString',
      'coordinates': [
        for (final p in line) [p.lng, p.lat],
      ],
    },
    'properties': props,
  };

  static String _hex(Color c) =>
      '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// The part of [line] from its start to fraction [t] of its length. The
  /// last point is the position at [t].
  static List<Place> _alongRoute(List<Place> line, double t) {
    if (line.length < 2) return line;
    double km(Place a, Place b) {
      final dLat = (b.lat - a.lat) * 110.57;
      final dLng = (b.lng - a.lng) * 111.32 * math.cos(a.lat * math.pi / 180);
      return math.sqrt(dLat * dLat + dLng * dLng);
    }

    final legs = [
      for (var i = 0; i < line.length - 1; i++) km(line[i], line[i + 1]),
    ];
    var remaining = legs.fold<double>(0, (a, b) => a + b) * t.clamp(0.0, 1.0);
    final out = [line.first];
    for (var i = 0; i < legs.length; i++) {
      if (remaining <= legs[i] || i == legs.length - 1) {
        final f = legs[i] == 0 ? 0.0 : (remaining / legs[i]).clamp(0.0, 1.0);
        final a = line[i], b = line[i + 1];
        out.add(
          Place('', a.lat + (b.lat - a.lat) * f, a.lng + (b.lng - a.lng) * f),
        );
        return out;
      }
      remaining -= legs[i];
      out.add(line[i + 1]);
    }
    return out;
  }

  // ────────────────────────────── Layers ──────────────────────────────

  static final _ink = _hex(AppColors.ink);
  static final _white = _hex(AppColors.white);
  static final _navy = _hex(AppColors.navy);
  static final _cyan = _hex(AppColors.cyan);
  static const _boldFont = ['DIN Pro Bold', 'Arial Unicode MS Bold'];
  static const _mediumFont = ['DIN Pro Medium', 'Arial Unicode MS Regular'];

  /// EVYAHE's layers, bottom to top. Routes sit in the Standard style's
  /// middle slot, under its labels. Markers have no slot, so they draw above
  /// everything, labels included; in the top slot, label halos hid them.
  static List<Map<String, Object?>> _layers() {
    const notCluster = [
      '!',
      ['has', 'point_count'],
    ];
    const round = {'line-cap': 'round', 'line-join': 'round'};
    return [
      {
        'id': 'evy-route-alt',
        'type': 'line',
        'source': _routes,
        'slot': 'middle',
        'filter': [
          '!',
          ['get', 'sel'],
        ],
        'layout': round,
        'paint': {
          'line-color': _cyan,
          'line-width': 5,
          'line-opacity': 0.4,
          'line-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-route-casing',
        'type': 'line',
        'source': _routes,
        'slot': 'middle',
        'filter': ['get', 'sel'],
        'layout': round,
        'paint': {
          'line-color': _white,
          'line-width': 11,
          'line-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-route',
        'type': 'line',
        'source': _routes,
        'slot': 'middle',
        'filter': ['get', 'sel'],
        'layout': round,
        'paint': {
          'line-color': _cyan,
          'line-width': 6.5,
          'line-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-traveled',
        'type': 'line',
        'source': _traveled,
        'slot': 'middle',
        'layout': round,
        'paint': {
          'line-color': _navy,
          'line-width': 6.5,
          'line-opacity': 0.55,
          'line-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-clusters',
        'type': 'circle',
        'source': _stations,
        'filter': ['has', 'point_count'],
        'paint': {
          'circle-color': _navy,
          'circle-radius': [
            'step',
            ['get', 'point_count'],
            15,
            10,
            19,
            30,
            23,
          ],
          'circle-stroke-color': _white,
          'circle-stroke-width': 3,
          'circle-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-cluster-count',
        'type': 'symbol',
        'source': _stations,
        'filter': ['has', 'point_count'],
        'layout': {
          'text-field': ['get', 'point_count_abbreviated'],
          'text-font': _boldFont,
          'text-size': 13,
          'text-allow-overlap': true,
          'text-ignore-placement': true,
        },
        'paint': {'text-color': _white},
      },
      {
        'id': 'evy-station-dots',
        'type': 'circle',
        'source': _stations,
        'filter': notCluster,
        'paint': {
          // White with a ring in the condition color, like the schematic
          // map's pins, so stations never look like the position dot.
          'circle-color': _white,
          'circle-radius': [
            'interpolate',
            ['linear'],
            ['zoom'],
            8,
            5,
            13,
            8.5,
            16,
            11,
          ],
          'circle-stroke-color': ['get', 'color'],
          'circle-stroke-width': 3.5,
          'circle-opacity': [
            'case',
            ['get', 'dim'],
            0.45,
            1,
          ],
          'circle-stroke-opacity': [
            'case',
            ['get', 'dim'],
            0.45,
            1,
          ],
          'circle-emissive-strength': 1,
        },
      },
      // Live queue: the number of drivers waiting, as a navy badge.
      {
        'id': 'evy-queue-badge',
        'type': 'circle',
        'source': _stations,
        'minzoom': 10,
        'filter': [
          'all',
          notCluster,
          ['has', 'badge'],
        ],
        'paint': {
          'circle-color': _navy,
          'circle-radius': 8,
          'circle-translate': [10, -10],
          'circle-stroke-color': _white,
          'circle-stroke-width': 1.5,
          'circle-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-queue-count',
        'type': 'symbol',
        'source': _stations,
        'minzoom': 10,
        'filter': [
          'all',
          notCluster,
          ['has', 'badge'],
        ],
        'layout': {
          'text-field': ['get', 'badge'],
          'text-font': _boldFont,
          'text-size': 10,
          'text-offset': [1.0, -1.0],
          'text-allow-overlap': true,
          'text-ignore-placement': true,
        },
        'paint': {'text-color': _white},
      },
      {
        'id': 'evy-pin-dots',
        'type': 'circle',
        'source': _pins,
        'filter': [
          '!',
          ['has', 'pin'],
        ],
        'paint': {
          'circle-color': ['get', 'color'],
          'circle-radius': [
            'match',
            ['get', 'kind'],
            'destination',
            11,
            9.5,
          ],
          'circle-stroke-color': _white,
          'circle-stroke-width': 3,
          'circle-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-dest-pin',
        'type': 'symbol',
        'source': _pins,
        'filter': ['has', 'pin'],
        'layout': {
          'icon-image': _pinImage,
          // The pin's tip and ground glow sit on the point.
          'icon-anchor': 'bottom',
          'icon-offset': [0, 3],
          'icon-allow-overlap': true,
          'icon-ignore-placement': true,
        },
      },
      {
        'id': 'evy-pin-labels',
        'type': 'symbol',
        'source': _pins,
        'layout': {
          'text-field': ['get', 'name'],
          'text-font': _mediumFont,
          'text-size': 12,
          'text-anchor': 'top',
          'text-offset': [0, 1.2],
          'text-max-width': 12,
          'text-optional': true,
        },
        'paint': {
          'text-color': _ink,
          'text-halo-color': _white,
          'text-halo-width': 1.5,
        },
      },
      {
        'id': 'evy-me-halo',
        'type': 'circle',
        'source': _me,
        'paint': {
          'circle-color': _cyan,
          'circle-opacity': 0.3,
          'circle-radius': 17,
          'circle-emissive-strength': 1,
        },
      },
      {
        'id': 'evy-me',
        'type': 'circle',
        'source': _me,
        'paint': {
          'circle-color': _ink,
          'circle-radius': 8,
          'circle-stroke-color': _white,
          'circle-stroke-width': 2.5,
          'circle-emissive-strength': 1,
        },
      },
    ];
  }

  Widget _buildMap(VoidCallback? onLoaded) => mb.MapWidget(
    key: const ValueKey('evyahe-mapbox'),
    styleUri: mb.MapboxStyles.STANDARD,
    // Android's SurfaceView can show black through the tab crossfade
    // before Flutter paints the cover. TextureView composes with that fade.
    textureView: defaultTargetPlatform == TargetPlatform.android ? true : null,
    onMapCreated: _onMapCreated,
    onStyleLoadedListener: _onStyleLoaded,
    onMapLoadedListener: onLoaded == null ? null : (_) => onLoaded(),
    onMapLoadErrorListener: _onLoadError,
  );

  // Keep the platform view configuration stable across driver updates.
  late final _mapWidget = defaultTargetPlatform == TargetPlatform.android
      ? AndroidMapStartup(buildMap: _buildMap)
      : _buildMap(null);

  @override
  Widget build(BuildContext context) {
    _viewSize = MediaQuery.sizeOf(context);
    return Listener(
      onPointerDown: (_) => _interruptCamera(),
      child: _mapWidget,
    );
  }
}

/// The Android surface can be black or empty before the first tiles render.
/// Keep it painting under the cover so Mapbox can finish loading.
class AndroidMapStartup extends StatefulWidget {
  const AndroidMapStartup({super.key, required this.buildMap});

  final Widget Function(VoidCallback onLoaded) buildMap;

  @override
  State<AndroidMapStartup> createState() => _AndroidMapStartupState();
}

class _AndroidMapStartupState extends State<AndroidMapStartup> {
  late final _map = widget.buildMap(_reveal);
  bool _ready = false;
  Timer? _timeout;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The shell mounts Route before it becomes visible. A missing tile can
    // prevent MapLoaded, so allow a partially loaded map after a bounded wait.
    if (!_ready && TickerMode.valuesOf(context).enabled) {
      _timeout ??= Timer(const Duration(seconds: 4), _reveal);
    } else {
      _timeout?.cancel();
      _timeout = null;
    }
  }

  void _reveal() {
    if (!mounted || _ready) return;
    _timeout?.cancel();
    setState(() => _ready = true);
  }

  @override
  void dispose() {
    _timeout?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      _map,
      IgnorePointer(
        child: AppValueTransition(
          value: _ready,
          duration: AppMotion.fast,
          child: _ready
              ? const SizedBox.expand()
              : const AppBackdrop(
                  child: Align(
                    alignment: Alignment(0, -0.3),
                    child: AppLoadingIndicator(label: 'Loading map…'),
                  ),
                ),
        ),
      ),
    ],
  );
}
