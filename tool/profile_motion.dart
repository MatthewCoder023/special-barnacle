// Run only with flutter run --profile --no-pub -t tool/profile_motion.dart.
// The regular application entry point never imports this recorder.
import 'dart:async';
import 'dart:convert';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:evyahe/main.dart' as app;
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  if (!kProfileMode ||
      (defaultTargetPlatform != TargetPlatform.iOS &&
          defaultTargetPlatform != TargetPlatform.android)) {
    throw UnsupportedError('Use profile mode on an iPhone or Android phone.');
  }
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final recorder = MotionRecorder((summary) {
    debugPrint(
      'EVYAHE_MOTION ${jsonEncode({'platform': defaultTargetPlatform.name, ...summary})}',
    );
  });
  binding.addTimingsCallback((batch) {
    final display = binding.platformDispatcher.implicitView?.display;
    recorder.add(batch, display?.refreshRate);
  });
  AppLifecycleListener(onHide: recorder.flush);
  await app.main();
}

/// Group engine timings by activity, including when several frames arrive in
/// one callback. No overlay, frame scheduling or per-frame console output.
class MotionRecorder {
  MotionRecorder(this.report);

  final void Function(Map<String, Object?>) report;
  static const _idle = Duration(seconds: 2);
  static const _maxFrames = 3600;
  final _frames = <FrameTiming>[];
  Timer? _timer;
  double? _hz;
  int _sequence = 0;

  int _vsync(FrameTiming frame) =>
      frame.timestampInMicroseconds(FramePhase.vsyncStart);

  void add(List<FrameTiming> batch, double? refreshRate) {
    if (batch.isEmpty) return;
    final hz = refreshRate != null && refreshRate.isFinite && refreshRate > 0
        ? refreshRate
        : null;
    for (final frame in batch) {
      if (_frames.isNotEmpty &&
          (_hz != hz ||
              _vsync(frame) - _vsync(_frames.last) >= _idle.inMicroseconds)) {
        flush();
      }
      _hz = hz;
      _frames.add(frame);
      if (_frames.length == _maxFrames) flush();
    }
    _timer?.cancel();
    if (_frames.isNotEmpty) _timer = Timer(_idle, flush);
  }

  void flush() {
    _timer?.cancel();
    if (_frames.isEmpty) return;
    final hz = _hz;
    final budget = hz == null ? null : Duration.microsecondsPerSecond / hz;
    final build = <int>[];
    final raster = <int>[];
    final span = <int>[];
    var slowBuild = 0;
    var slowRaster = 0;
    var slowEither = 0;
    for (final frame in _frames) {
      final ui = frame.buildDuration.inMicroseconds;
      final gpu = frame.rasterDuration.inMicroseconds;
      build.add(ui);
      raster.add(gpu);
      span.add(frame.totalSpan.inMicroseconds);
      if (budget != null) {
        if (ui > budget) slowBuild++;
        if (gpu > budget) slowRaster++;
        if (ui > budget || gpu > budget) slowEither++;
      }
    }
    report({
      'sample': ++_sequence,
      'firstFrame': _frames.first.frameNumber,
      'lastFrame': _frames.last.frameNumber,
      'frames': _frames.length,
      'reportedHz': hz,
      if (budget != null) ...{
        'budgetUs': budget.round(),
        'buildOver': slowBuild,
        'rasterOver': slowRaster,
        'eitherOver': slowEither,
      },
      'buildUs': _stats(build),
      'rasterUs': _stats(raster),
      'spanUs': _stats(span),
    });
    _frames.clear();
  }

  static Map<String, int> _stats(List<int> values) {
    values.sort();
    int percentile(int p) => values[(p * values.length / 100).ceil() - 1];
    return {
      'p50': percentile(50),
      'p95': percentile(95),
      'p99': percentile(99),
      'max': values.last,
    };
  }
}
