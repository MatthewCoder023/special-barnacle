import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/config/mapbox_config.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../data/models.dart';
import 'mapbox_ev_map.dart';

enum MarkerKind { station, stop, destination }

/// A pin on the map.
class MapMarker {
  const MapMarker({
    required this.place,
    required this.kind,
    this.tone = Tone.cyan,
    this.dim = false,
    this.badge,
    this.onTap,
  });

  final Place place;
  final MarkerKind kind;
  final Tone tone;

  /// Shown faded, for stations the vehicle cannot plug into.
  final bool dim;

  /// Short count shown on the pin, such as the number of drivers waiting.
  final String? badge;
  final VoidCallback? onTap;
}

/// Map for the Route tab.
///
/// With a Mapbox token (see `MapboxConfig`) this is a Mapbox map of Luzon:
/// stations are clustered, colored by reported condition and show how many
/// drivers are waiting, and routes are drawn on real roads. Without a token,
/// on the web and in tests, or if the map cannot load, it falls back to a
/// schematic map that places everything by latitude and longitude at true
/// scale on a drawn road grid. Both take the same inputs and offer [fitTo]
/// and [recenter], so the screens do not care which one is showing.
class EvMapView extends StatefulWidget {
  const EvMapView({
    super.key,
    required this.origin,
    required this.markers,
    this.routes = const [],
    this.selectedRoute = 0,
    this.progress,
    this.bottomInset = 0,
  });

  /// The driver's location.
  final Place origin;
  final List<MapMarker> markers;

  /// Route lines, each a list of points.
  final List<List<Place>> routes;
  final int selectedRoute;

  /// Position along the selected route from 0 to 1, while navigating.
  final double? progress;

  /// Height covered by the bottom panel, so the map centers above it.
  final double bottomInset;

  /// True when this map shows Mapbox tiles rather than the schematic grid.
  static bool get usesMapbox => MapboxConfig.isConfigured;

  @override
  State<EvMapView> createState() => EvMapViewState();
}

class EvMapViewState extends State<EvMapView> {
  final _mapbox = GlobalKey<MapboxEvMapState>();
  final _schematic = GlobalKey<_SchematicMapState>();

  /// Set when Mapbox failed to load (for example a revoked token), so the
  /// schematic map takes over for the rest of the session.
  static bool _mapboxFailed = false;

  bool get _useMapbox => EvMapView.usesMapbox && !_mapboxFailed;

  /// Moves the camera so every point in [points] is visible.
  void fitTo(List<Place> points) => _useMapbox
      ? _mapbox.currentState?.fitTo(points)
      : _schematic.currentState?.fitTo(points);

  /// Returns to the driver's position at the default zoom.
  void recenter() => _useMapbox
      ? _mapbox.currentState?.recenter()
      : _schematic.currentState?.recenter();

  @override
  Widget build(BuildContext context) {
    if (_useMapbox) {
      return MapboxEvMap(
        key: _mapbox,
        config: widget,
        onFailed: () {
          if (!mounted) return;
          setState(() => _mapboxFailed = true);
        },
      );
    }
    return _SchematicMap(key: _schematic, config: widget);
  }
}

/// The schematic stand-in map. It supports drag and pinch, markers, route
/// lines and a moving position marker.
class _SchematicMap extends StatefulWidget {
  const _SchematicMap({super.key, required this.config});

  final EvMapView config;

  @override
  State<_SchematicMap> createState() => _SchematicMapState();
}

class _SchematicMapState extends State<_SchematicMap>
    with SingleTickerProviderStateMixin {
  /// Pixels per kilometer, and the drag offset in pixels.
  double _ppk = 26;
  Offset _pan = Offset.zero;
  double _ppkAtStart = 26;

  late final AnimationController _fly = AnimationController(
    vsync: this,
    duration: AppMotion.slow,
  );
  double _fromPpk = 26, _toPpk = 26;
  Offset _fromPan = Offset.zero, _toPan = Offset.zero;
  Size _size = Size.zero;
  bool _gesturing = false;
  bool _reduced = false;

  // Panning and simulated driving change positions, but the pin widgets
  // and their tap handlers stay the same until the marker list changes.
  late List<_Pin> _pins = _buildPins();

  List<_Pin> _buildPins() => [
    for (final m in widget.config.markers) _Pin(marker: m),
  ];

  @override
  void initState() {
    super.initState();
    _fly.addListener(() {
      final t = AppMotion.move.transform(_fly.value);
      setState(() {
        _ppk = _fromPpk + (_toPpk - _fromPpk) * t;
        _pan = Offset.lerp(_fromPan, _toPan, t)!;
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = AppMotion.reduced(context);
    if (_reduced && _fly.isAnimating) _fly.value = 1;
  }

  @override
  void didUpdateWidget(_SchematicMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.config.markers != oldWidget.config.markers) {
      _pins = _buildPins();
    }
    final delta = widget.config.bottomInset - oldWidget.config.bottomInset;
    if (delta == 0 || _reduced) return;
    // Changing the visible map area moves its center. Start at the previous
    // screen position so fitting the route doesn't begin with a jump.
    final targetPan = _fly.isAnimating ? _toPan : _pan;
    _pan += Offset(0, delta * _centerFraction);
    if (!_gesturing) _flyTo(_fly.isAnimating ? _toPpk : _ppk, targetPan);
  }

  @override
  void dispose() {
    _fly.dispose();
    super.dispose();
  }

  double get _kx => 111.32 * math.cos(widget.config.origin.lat * math.pi / 180);
  static const _ky = 110.57;

  /// Position in kilometers east and south of the driver.
  Offset _world(Place p) => Offset(
    (p.lng - widget.config.origin.lng) * _kx,
    -(p.lat - widget.config.origin.lat) * _ky,
  );

  static const _centerFraction = 0.52;
  Offset get _center => Offset(
    _size.width / 2,
    (_size.height - widget.config.bottomInset) * _centerFraction,
  );

  Offset _screen(Place p) => _center + _pan + _world(p) * _ppk;

  /// Moves the camera so every point in [points] is visible.
  void fitTo(List<Place> points) {
    if (points.isEmpty || _size == Size.zero) return;
    final w = [for (final p in points) _world(p)];
    final minX = w.map((o) => o.dx).reduce(math.min);
    final maxX = w.map((o) => o.dx).reduce(math.max);
    final minY = w.map((o) => o.dy).reduce(math.min);
    final maxY = w.map((o) => o.dy).reduce(math.max);
    final spanX = math.max(maxX - minX, 1.5);
    final spanY = math.max(maxY - minY, 1.5);
    final usableH = (_size.height - widget.config.bottomInset) * 0.62;
    final ppk = math
        .min((_size.width - 110) / spanX, usableH / spanY)
        .clamp(1.5, 300.0)
        .toDouble();
    final mid = Offset((minX + maxX) / 2, (minY + maxY) / 2);
    _flyTo(ppk, -mid * ppk);
  }

  /// Returns to the driver's position at the default zoom.
  void recenter() => _flyTo(26, Offset.zero);

  void _flyTo(double ppk, Offset pan) {
    if (_gesturing) return;
    _fly.stop();
    _fromPpk = _ppk;
    _fromPan = _pan;
    _toPpk = ppk;
    _toPan = pan;
    if (_reduced) {
      setState(() {
        _ppk = ppk;
        _pan = pan;
      });
    } else {
      _fly.forward(from: 0);
    }
  }

  /// Point at fraction [t] along a route line.
  static Offset _along(List<Offset> line, double t) {
    if (line.length < 2) return line.first;
    final lengths = [
      for (var i = 0; i < line.length - 1; i++)
        (line[i + 1] - line[i]).distance,
    ];
    final total = lengths.fold<double>(0, (a, b) => a + b);
    var remaining = total * t.clamp(0.0, 1.0);
    for (var i = 0; i < lengths.length; i++) {
      if (remaining <= lengths[i] || i == lengths.length - 1) {
        final f = lengths[i] == 0 ? 0.0 : remaining / lengths[i];
        return Offset.lerp(line[i], line[i + 1], f.clamp(0.0, 1.0))!;
      }
      remaining -= lengths[i];
    }
    return line.last;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _size = constraints.biggest;
        final lines = [
          for (final r in widget.config.routes) [for (final p in r) _screen(p)],
        ];
        final selected = widget.config.selectedRoute < lines.length
            ? lines[widget.config.selectedRoute]
            : null;
        final progress = widget.config.progress;
        final here = progress != null && selected != null
            ? _along(selected, progress)
            : _screen(widget.config.origin);

        return GestureDetector(
          onScaleStart: (_) {
            _gesturing = true;
            _fly.stop();
            _ppkAtStart = _ppk;
          },
          onScaleEnd: (_) => _gesturing = false,
          // The map tracks the fingers directly, with no smoothing lag.
          onScaleUpdate: (d) => setState(() {
            final next = (_ppkAtStart * d.scale).clamp(1.5, 300.0).toDouble();
            // Zoom about the focal point so it stays under the fingers.
            final focal = d.localFocalPoint - _center - _pan;
            _pan += d.focalPointDelta + focal * (1 - next / _ppk);
            _ppk = next;
          }),
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _MapPainter(
                    origin: _center + _pan,
                    ppk: _ppk,
                    lines: lines,
                    selected: widget.config.selectedRoute,
                    progressPoint: progress == null ? null : here,
                    progress: progress,
                  ),
                ),
              ),
              for (final pin in _pins)
                _positioned(
                  _screen(pin.marker.place),
                  pin.marker.kind == MarkerKind.station ? 34 : 44,
                  pin,
                ),
              _positioned(here, 46, const _DriverMarker()),
            ],
          ),
        );
      },
    );
  }

  Widget _positioned(Offset at, double size, Widget child) => Positioned(
    left: at.dx - size / 2,
    top: at.dy - size / 2,
    width: size,
    height: size,
    child: child,
  );
}

/// Pin color for a marker tone, shared by both maps.
Color markerColor(Tone tone) => switch (tone) {
  Tone.success => AppColors.success,
  Tone.danger => AppColors.danger,
  Tone.teal => AppColors.teal,
  Tone.neutral => AppColors.inkFaint,
  _ => AppColors.cyanDeep,
};

class _Pin extends StatelessWidget {
  const _Pin({required this.marker});

  final MapMarker marker;

  @override
  Widget build(BuildContext context) {
    final m = marker;
    final color = markerColor(m.tone);
    final big = m.kind != MarkerKind.station;
    final pin = Container(
      decoration: BoxDecoration(
        color: big ? color : AppColors.white,
        shape: BoxShape.circle,
        border: Border.all(
          color: big ? AppColors.white : color,
          width: big ? 3 : 2,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.ink.withValues(alpha: 0.16),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: AppIcon(
        m.kind == MarkerKind.destination ? 'pin' : 'charging',
        size: big ? 19 : 15,
        // Navy reads on the bright teal and cyan fills; white would not.
        color: big ? AppColors.navy : color,
      ),
    );
    final badge = m.badge;
    return Opacity(
      opacity: m.dim ? 0.45 : 1,
      child: Pressable(
        onTap: m.onTap,
        label: badge == null ? m.place.name : '${m.place.name}, $badge waiting',
        child: badge == null
            ? pin
            : Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(child: pin),
                  Positioned(
                    right: -6,
                    top: -6,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 17),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      height: 17,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.navy,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: AppColors.white, width: 1.5),
                      ),
                      child: Text(
                        badge,
                        style: const TextStyle(
                          color: AppColors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          height: 1,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// The driver's position: an arrow in a ringed disc.
class _DriverMarker extends StatelessWidget {
  const _DriverMarker();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Your position',
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.cyan.withValues(alpha: 0.35),
          shape: BoxShape.circle,
        ),
        padding: const EdgeInsets.all(7),
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.ink,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.white, width: 2.5),
          ),
          alignment: Alignment.center,
          // The arrow icon points up-right; turn it to point up.
          child: Transform.rotate(
            angle: -math.pi / 4,
            child: const AppIcon('route', size: 14, color: AppColors.white),
          ),
        ),
      ),
    );
  }
}

class _MapPainter extends CustomPainter {
  _MapPainter({
    required this.origin,
    required this.ppk,
    required this.lines,
    required this.selected,
    required this.progressPoint,
    required this.progress,
  });

  /// Screen position of the driver's real location (world 0,0).
  final Offset origin;
  final double ppk;
  final List<List<Offset>> lines;
  final int selected;
  final Offset? progressPoint;
  final double? progress;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFE6F2F8),
    );

    // Schematic road grid. The spacing steps with zoom so lines stay a
    // comfortable distance apart on screen.
    const steps = [0.25, 0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0];
    final gridKm = steps.firstWhere((s) => s * ppk >= 64, orElse: () => 100.0);
    final spacing = gridKm * ppk;
    final minor = Paint()
      ..color = AppColors.white.withValues(alpha: 0.9)
      ..strokeWidth = 5;
    final major = Paint()
      ..color = AppColors.white
      ..strokeWidth = 10;
    final firstX = ((0 - origin.dx) / spacing).floor();
    final lastX = ((size.width - origin.dx) / spacing).ceil();
    for (var i = firstX; i <= lastX; i++) {
      final x = origin.dx + i * spacing;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        i % 5 == 0 ? major : minor,
      );
    }
    final firstY = ((0 - origin.dy) / spacing).floor();
    final lastY = ((size.height - origin.dy) / spacing).ceil();
    for (var i = firstY; i <= lastY; i++) {
      final y = origin.dy + i * spacing;
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        i % 5 == 0 ? major : minor,
      );
    }

    // Alternatives first, then the selected route on top.
    for (var i = 0; i < lines.length; i++) {
      if (i != selected) _line(canvas, lines[i], AppColors.inkFaint, 5);
    }
    if (selected < lines.length) {
      final line = lines[selected];
      _line(canvas, line, AppColors.white, 11);
      _line(canvas, line, AppColors.cyan, 6.5);
      final at = progressPoint;
      if (at != null && progress != null) {
        _line(
          canvas,
          _traveled(line, at),
          AppColors.navy.withValues(alpha: 0.55),
          6.5,
        );
      }
    }
  }

  /// The part of [line] from its start up to [at].
  List<Offset> _traveled(List<Offset> line, Offset at) {
    final total = [
      for (var i = 0; i < line.length - 1; i++)
        (line[i + 1] - line[i]).distance,
    ];
    var remaining = total.fold<double>(0, (a, b) => a + b) * (progress ?? 0);
    final out = [line.first];
    for (var i = 0; i < total.length; i++) {
      if (remaining <= total[i]) break;
      remaining -= total[i];
      out.add(line[i + 1]);
    }
    return out..add(at);
  }

  void _line(Canvas canvas, List<Offset> points, Color color, double width) {
    if (points.length < 2) return;
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MapPainter old) => true;
}
