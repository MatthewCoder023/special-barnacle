// Renders the app icon and splash image from the SVGs in this folder.
//
// Run from the project root, then resize with tool/brand/make_icons.sh:
//
//   flutter test tool/brand/render_icons_test.dart
//
// It is a test only so that it runs with Flutter's renderer; it is not part
// of the app's test suite (flutter test runs test/ by default).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _render(String svgPath, String outPath, int width) async {
  final svg = await vg.loadPicture(
    SvgStringLoader(File(svgPath).readAsStringSync()),
    null,
  );
  final height = (width * svg.size.height / svg.size.width).round();
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder)
    ..scale(width / svg.size.width, height / svg.size.height)
    ..drawPicture(svg.picture);
  final image = await recorder.endRecording().toImage(width, height);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  File(outPath)
    ..createSync(recursive: true)
    ..writeAsBytesSync(png!.buffer.asUint8List());
}

void main() {
  test('render brand images', () async {
    const dir = 'tool/brand';
    const out = 'tool/brand/out';
    await _render('$dir/app_icon.svg', '$out/app_icon_1024.png', 1024);
    await _render(
      '$dir/app_icon_rounded.svg',
      '$out/app_icon_rounded_1024.png',
      1024,
    );
    // Splash bolt at 3x for a 64 pt wide image.
    await _render('$dir/splash_bolt.svg', '$out/splash_bolt_3x.png', 192);
  });
}
