import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter_svg/flutter_svg.dart';

import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart' as mb;
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/glass.dart';
import '../../data/models.dart';
import 'ev_map.dart';
import 'live_driver_marker.dart';
import 'route_camera.dart';

/// The Mapbox map behind [EvMapView], which describes what it shows.
///
/// It uses the Mapbox Standard style, toned down so EVYAHE's own layers stand
/// out, and keeps the camera inside Luzon. Routes and pins use GeoJSON
/// sources. The live arrow moves locally over the flat native surface.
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
  int _routeRevision = 0;
  bool _layersDirty = true;

  bool _cameraReady = false;
  VoidCallback? _pendingCamera;
  int _cameraRevision = 0;
  bool _reduced = false;
  Timer? _cameraMotion;
  mb.CameraOptions? _cameraTarget;
  final _cameraState = ValueNotifier<mb.CameraState?>(null);

  void _interruptCamera() {
    _pendingCamera = null;
    _cameraRevision++;
    if (_cameraMotion?.isActive ?? false) {
      _cameraMotion!.cancel();
      _cameraTarget = null;
      _map?.cancelCameraAnimation().catchError((Object e) {
        debugPrint('EVYAHE map (cancel camera): $e');
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = AppMotion.reduced(context);
    final target = _cameraTarget;
    if (reduced && !_reduced && target != null) {
      // Finish only our own move. A finger on the map clears the target.
      _cameraMotion?.cancel();
      _cameraTarget = null;
      unawaited(_finishCamera(target, _cameraRevision));
    }
    _reduced = reduced;
  }

  Future<void> _finishCamera(mb.CameraOptions target, int revision) async {
    final map = _map;
    if (map == null) return;
    try {
      await map.cancelCameraAnimation();
      if (mounted && map == _map && revision == _cameraRevision) {
        await map.setCamera(target);
      }
    } catch (e) {
      debugPrint('EVYAHE map (finish camera): $e');
    }
  }

  @override
  void didUpdateWidget(MapboxEvMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.insets != widget.config.insets) {
      _placeOrnaments();
    }
    // A simulation tick only changes progress. Avoid encoding every station
    // and the entire road geometry again for each position update.
    final old = oldWidget.config;
    final next = widget.config;
    final routeChanged =
        old.selectedRoute != next.selectedRoute ||
        !listEquals(old.routes, next.routes);
    if (routeChanged) _routeRevision++;
    if (routeChanged || !old.sameMarkerData(next)) _layersDirty = true;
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
    _cameraState.dispose();
    super.dispose();
  }

  // ───────────────────────────── Camera ─────────────────────────────

  static mb.Point _point(double lat, double lng) =>
      mb.Point(coordinates: mb.Position(lng, lat));

  static mb.Point _at(Place p) => _point(p.lat, p.lng);

  /// Keeps framed content clear of the floating controls and bottom panel.
  mb.MbxEdgeInsets _padding() {
    final visible = widget.config.visibleMap(_viewSize);
    final horizontal = math.min(44.0, visible.width / 4);
    final vertical = math.min(28.0, visible.height / 4);
    return mb.MbxEdgeInsets(
      top: visible.top + vertical,
      left: visible.left + horizontal,
      bottom: _viewSize.height - visible.bottom + vertical,
      right: _viewSize.width - visible.right + horizontal,
    );
  }

  /// Size of the map view, recorded on each build.
  Size _viewSize = Size.zero;

  Size? _nativeSize;
  (Rect, double)? _limits;

  bool _current(mb.MapboxMap map, int revision) =>
      mounted && map == _map && revision == _cameraRevision;

  // Flutter can finish a rotation before the native surface has resized.
  // Check only on a new size, never for every GPS fix. A touch or a newer
  // camera command supersedes the wait.
  Future<void> _waitForSize(mb.MapboxMap map, int revision) async {
    // Mapbox 3.36's iOS MapInterfaceController.getSize always throws.
    if (defaultTargetPlatform != TargetPlatform.android ||
        _nativeSize == _viewSize) {
      return;
    }
    for (final delay in const [0, 32, 64, 128, 256, 512]) {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      if (!_current(map, revision)) return;
      final mb.Size size;
      try {
        size = await map.getSize();
      } catch (_) {
        // The Flutter layout is still usable if the platform can't report it.
        return;
      }
      if ((size.width - _viewSize.width).abs() <= 1 &&
          (size.height - _viewSize.height).abs() <= 1) {
        _nativeSize = _viewSize;
        return;
      }
    }
  }

  Future<void> _setLimits(mb.MapboxMap map, [RouteCamera? fit]) async {
    final bounds = fit?.bounds ?? RouteCamera.region;
    final minZoom = math.min(5.5, fit?.zoom ?? 5.5);
    final limits = (bounds, minZoom);
    if (_limits == limits) return;
    _limits = limits;
    try {
      await map.setBounds(
        mb.CameraBoundsOptions(
          bounds: mb.CoordinateBounds(
            southwest: _point(bounds.top, bounds.left),
            northeast: _point(bounds.bottom, bounds.right),
            infiniteBounds: false,
          ),
          minZoom: minZoom,
        ),
      );
    } catch (_) {
      if (_limits == limits) _limits = null;
      rethrow;
    }
  }

  Future<void> _move(mb.MapboxMap map, mb.CameraOptions camera) {
    _cameraMotion?.cancel();
    if (_reduced) return map.setCamera(camera);
    // The native call returns when easing starts. Limit gesture cancellation
    // to our own move so later Mapbox zoom and pan gestures run normally.
    _cameraTarget = camera;
    _cameraMotion = Timer(AppMotion.slow, () => _cameraTarget = null);
    return map.easeTo(
      camera,
      mb.MapAnimationOptions(duration: AppMotion.slow.inMilliseconds),
    );
  }

  /// Moves the camera so every point in [points] is visible.
  Future<void> fitTo(List<Place> points, {FollowFrame? follow}) async {
    final map = _map;
    if (points.isEmpty) return;
    final revision = ++_cameraRevision;
    if (!_cameraReady || map == null) {
      _pendingCamera = () => fitTo(points, follow: follow);
      return;
    }
    try {
      await _waitForSize(map, revision);
      if (!_current(map, revision)) return;
      final fit = RouteCamera.fit(
        points,
        _viewSize,
        widget.config.visibleMap(_viewSize),
        follow: follow,
      );
      if (fit == null) return;
      await _setLimits(map, fit);
      if (!_current(map, revision)) return;
      final target = mb.CameraOptions(
        center: _at(fit.center),
        zoom: fit.zoom,
        bearing: fit.bearing,
        pitch: 0,
        padding: mb.MbxEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
      );
      final duration = _reduced ? Duration.zero : AppMotion.slow;
      await _move(map, target);
      if (points.length > 1) {
        // A native resize or iOS route transition may interrupt easeTo
        // without reporting an error. Verify once, never on GPS updates.
        await Future<void>.delayed(duration);
        if (!_current(map, revision)) return;
        final pixels = await map.pixelsForCoordinates([
          _at(fit.northWest),
          _at(fit.southEast),
        ]);
        if (!_current(map, revision)) return;
        final visible = widget.config.visibleMap(_viewSize);
        final safe = visible.deflate(math.min(24, visible.shortestSide / 5));
        if (pixels.any((p) => !safe.contains(Offset(p.x, p.y)))) {
          await _finishCamera(target, revision);
        }
      }
    } catch (e) {
      debugPrint('EVYAHE map (fit): $e');
      // A camera that cannot be computed leaves the view where it is.
    }
  }

  /// Returns to the driver's position at the default zoom.
  Future<void> recenter() async {
    final map = _map;
    final revision = ++_cameraRevision;
    if (!_cameraReady || map == null) {
      _pendingCamera = recenter;
      return;
    }
    try {
      await _waitForSize(map, revision);
      if (!_current(map, revision)) return;
      await _setLimits(map);
      if (!_current(map, revision)) return;
      await _move(
        map,
        mb.CameraOptions(
          center: _at(widget.config.origin),
          zoom: 13.5,
          bearing: 0,
          pitch: 0,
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
    _nativeSize = null;
    _limits = null;
    try {
      await _setLimits(map);
      if (!mounted) return;
      await map.setCamera(
        mb.CameraOptions(
          center: _at(widget.config.origin),
          zoom: 12.5,
          padding: _padding(),
        ),
      );
      // Only live guidance changes bearing. Keep the map flat for the
      // same position projection while panning and following.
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
    final insets = widget.config.insets;
    final bottom = insets.bottom + 6;
    final android = defaultTargetPlatform == TargetPlatform.android;
    try {
      await map.logo.updateSettings(
        mb.LogoSettings(
          marginBottom: bottom,
          marginLeft: insets.left + (android ? 4 : 8),
        ),
      );
      await map.attribution.updateSettings(
        mb.AttributionSettings(
          marginBottom: bottom,
          // Android places attribution beside the logo, iOS on the right.
          marginLeft: insets.left + (android ? 92 : 8),
          marginRight: insets.right + 8,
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
    // Layer interactions are registered last so pins and clusters get first
    // refusal. Read the current configuration, not the one at style load.
    map.addInteraction(
      mb.TapInteraction.onMap((gesture) {
        if (mounted) widget.config.onPick?.call(_placeAt(gesture));
      }, stopPropagation: false),
    );
    map.addInteraction(
      mb.LongTapInteraction.onMap((gesture) {
        if (mounted) widget.config.onLongPress?.call(_placeAt(gesture));
      }),
    );
    // Register below pins and clusters. The selected line consumes taps
    // along shared stretches so a hidden alternative cannot steal them.
    for (final layer in ['evy-route-alt', 'evy-route']) {
      map.addInteraction(
        mb.TapInteraction(mb.FeaturesetDescriptor(layerId: layer), (
          feature,
          gesture,
        ) {
          if (!mounted) return;
          final c = widget.config;
          if (c.onPick != null) {
            c.onPick!(_placeAt(gesture));
            return;
          }
          final props = feature.properties;
          if (props['revision'] != _routeRevision || props['sel'] != false) {
            return;
          }
          final index = props['index'];
          if (index is num && index >= 0 && index < c.routes.length) {
            c.onSelectRoute?.call(index.toInt());
          }
        }),
      );
    }
    for (final layer in [
      'evy-station-dots',
      'evy-pin-dots',
      'evy-queue-badge',
      'evy-pin-labels',
    ]) {
      map.addInteraction(
        mb.TapInteraction(
          mb.FeaturesetDescriptor(layerId: layer),
          (feature, _) => _tapMarker(feature.properties['stationId']),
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

  Place _placeAt(mb.MapContentGestureContext gesture) {
    final point = gesture.point.coordinates;
    return Place('', point.lat.toDouble(), point.lng.toDouble());
  }

  void _tapMarker(Object? stationId) {
    if (!mounted || stationId is! String) return;
    for (final marker in widget.config.markers) {
      if (marker.stationId == stationId) {
        marker.onTap?.call();
        return;
      }
    }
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
          padding: _padding(),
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
    final here = c.driverLocation ?? traveled?.last ?? c.origin;
    await _send(_traveled, [
      if (traveled != null && traveled.length > 1)
        _lineFeature(traveled, const {}),
    ]);
    await _send(_me, [
      if (c.driverLocation == null || _cameraState.value == null)
        _pointFeature(here, const {}),
    ]);
  }

  Future<void> _syncLayers(EvMapView c) async {
    final revision = _routeRevision;
    final stations = <Map<String, Object?>>[];
    final pins = <Map<String, Object?>>[];
    for (final m in c.markers) {
      final props = <String, Object?>{
        if (m.stationId != null) 'stationId': m.stationId,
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
          _lineFeature(c.routes[i], {
            'sel': i == c.selectedRoute,
            'index': i,
            'revision': revision,
          }),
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
    onCameraChangeListener: (event) {
      if (!mounted) return;
      final first = _cameraState.value == null;
      _cameraState.value = event.cameraState;
      if (first && widget.config.driverLocation != null) _scheduleSync();
    },
    onStyleLoadedListener: _onStyleLoaded,
    onMapLoadedListener: onLoaded == null ? null : (_) => onLoaded(),
    onMapLoadErrorListener: _onLoadError,
  );

  // Keep the platform view configuration stable across driver updates.
  late final _mapWidget = defaultTargetPlatform == TargetPlatform.android
      ? AndroidMapStartup(buildMap: _buildMap)
      : _buildMap(null);

  Widget _driver(Place fix) => ValueListenableBuilder<mb.CameraState?>(
    valueListenable: _cameraState,
    builder: (context, camera, _) {
      if (camera == null) return const SizedBox.shrink();
      final coordinates = camera.center.coordinates;
      final center = Place(
        '',
        coordinates.lat.toDouble(),
        coordinates.lng.toDouble(),
      );
      final p = camera.padding;
      // The Android plugin serializes camera-change events in physical
      // pixels. iOS reports points, already in Flutter's coordinate space.
      final density = defaultTargetPlatform == TargetPlatform.android
          ? MediaQuery.devicePixelRatioOf(context)
          : 1.0;
      final pixelCenter =
          _viewSize.center(Offset.zero) +
          Offset(p.left - p.right, p.top - p.bottom) / (2 * density);
      return LiveDriverMarker(
        fix: fix,
        signalLost: widget.config.signalLost,
        size: 36,
        mapBearing: camera.bearing,
        project: (point) => RouteCamera.screenPoint(
          point,
          center,
          camera.zoom,
          camera.bearing,
          pixelCenter,
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (_, constraints) {
        if (_viewSize != constraints.biggest) {
          _viewSize = constraints.biggest;
          _nativeSize = null;
        }
        return Listener(
          onPointerDown: (_) => _interruptCamera(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _mapWidget,
              if (widget.config.driverLocation case final fix?) _driver(fix),
            ],
          ),
        );
      },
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
