import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import '../tool/profile_motion.dart';

FrameTiming _frame(int n, {int build = 4000, int raster = 5000}) {
  final start = n * 20000;
  final finish = start + build + raster;
  return FrameTiming(
    frameNumber: n,
    vsyncStart: start,
    buildStart: start,
    buildFinish: start + build,
    rasterStart: start + build,
    rasterFinish: finish,
    rasterFinishWallTime: finish,
  );
}

void main() {
  late List<Map<String, Object?>> reports;
  late MotionRecorder recorder;
  setUp(() {
    reports = [];
    recorder = MotionRecorder(reports.add);
  });

  test('counts a slow frame once even when both stages exceed budget', () {
    recorder.add([
      _frame(1, build: 10000, raster: 10000),
      _frame(2, build: 17000),
      _frame(3, raster: 18000),
      _frame(4, build: 19000, raster: 20000),
    ], 60);
    recorder.flush();
    final report = reports.single;
    expect(report['budgetUs'], 16667);
    expect(report['buildOver'], 2);
    expect(report['rasterOver'], 2);
    expect(report['eitherOver'], 3);
    expect((report['spanUs'] as Map)['max'], 39000);
  });

  test('uses the unrounded refresh budget and separates display changes', () {
    recorder.add([_frame(1, build: 16667)], 60);
    recorder.add([_frame(2, build: 8333), _frame(3, build: 8334)], 120);
    recorder.flush();
    expect(reports.first['buildOver'], 1);
    expect(reports.last['reportedHz'], 120);
    expect(reports.last['budgetUs'], 8333);
    expect(reports.last['buildOver'], 1);
    expect(reports.last['frames'], 2);
  });

  test('unknown refresh rates retain timings without inventing a budget', () {
    recorder.add([_frame(1)], null);
    recorder.add([_frame(2)], 0);
    recorder.add([_frame(3)], double.nan);
    recorder.flush();
    expect(reports.single['reportedHz'], isNull);
    expect(reports.single['frames'], 3);
    expect(reports.single.containsKey('eitherOver'), isFalse);
    expect(reports.single.containsKey('budgetUs'), isFalse);
  });

  test('nearest-rank percentiles cover all batches in one activity', () {
    for (var i = 0; i < 100; i += 10) {
      recorder.add([
        for (var j = i; j < i + 10; j++) _frame(j, build: 100 - j),
      ], 90);
    }
    recorder.flush();
    expect(reports.single['buildUs'], {
      'p50': 50,
      'p95': 95,
      'p99': 99,
      'max': 100,
    });
  });

  testWidgets('splits idle gaps within a batch and flushes once after idle', (
    tester,
  ) async {
    recorder.add([_frame(1), _frame(2), _frame(102)], 60);
    expect(reports.single['frames'], 2);
    await tester.pump(const Duration(seconds: 1));
    recorder.add([_frame(103)], 60);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(reports, hasLength(1));
    await tester.pump(const Duration(milliseconds: 500));
    recorder.flush();
    expect(reports, hasLength(2));
    expect(reports.last['firstFrame'], 102);
    expect(reports.last['lastFrame'], 103);
    expect(reports.last['sample'], 2);
  });

  test('continuous motion stays bounded without losing the next frame', () {
    recorder.add(List.generate(3601, (i) => _frame(i)), 60);
    expect(reports.single['frames'], 3600);
    recorder.flush();
    expect(reports.last['frames'], 1);
    expect(reports.last['firstFrame'], 3600);
  });
}
