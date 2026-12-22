import 'package:evyahe/core/widgets/vehicle_artwork.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/seed_data.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _approved = {
  'BYD Atto 3': 'assets/vehicles/byd-atto-3.png',
  'Tesla Model 3': 'assets/vehicles/tesla-model-3.png',
  'BYD Sealion 6 DM-i': 'assets/vehicles/byd-sealion-6-dmi.png',
};

Vehicle _vehicle(String brand, String model) => Vehicle(
  id: 'remote-id',
  brand: brand,
  model: model,
  type: VehicleType.bev,
  connectors: const [ConnectorType.type2],
  batteryKwh: 60,
  kwhPerKm: 0.15,
);

class _MissingPngBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    if (key.endsWith('.png')) throw FlutterError('Missing vehicle image');
    return rootBundle.load(key);
  }
}

Widget _preview(Vehicle? vehicle) => Center(
  child: SizedBox(width: 320, child: VehicleArtwork(vehicle: vehicle)),
);

void main() {
  test('the sample catalog maps only the three approved vehicles', () {
    final actual = {
      for (final vehicle in SeedData.vehicles)
        vehicle.name: VehicleArtwork.assetFor(vehicle),
    };
    expect(actual, containsPair('Nissan Leaf', VehicleArtwork.fallbackAsset));
    actual.removeWhere((_, path) => path == VehicleArtwork.fallbackAsset);
    expect(actual, _approved);
  });

  test('remote IDs, case, spacing and hyphen variants do not change art', () {
    expect(
      VehicleArtwork.assetFor(_vehicle(' byd ', 'ATTO  3')),
      _approved['BYD Atto 3'],
    );
    expect(
      VehicleArtwork.assetFor(_vehicle('TESLA', 'Model 3 ')),
      _approved['Tesla Model 3'],
    );
    expect(
      VehicleArtwork.assetFor(_vehicle('Byd', 'Sea Lion 6 DM‑i')),
      _approved['BYD Sealion 6 DM-i'],
    );
  });

  test('missing vehicles, different makes and near matches stay generic', () {
    for (final v in [
      null,
      _vehicle('', ''),
      _vehicle('BYD', 'Model 3'),
      _vehicle('BYD', 'Atto 30'),
      _vehicle('BYD', 'Sealion 7'),
      _vehicle('Tesla', 'Model 3 Plus'),
    ]) {
      expect(VehicleArtwork.assetFor(v), VehicleArtwork.fallbackAsset);
    }
  });

  testWidgets('the bundled PNGs decode at the approved 2:1 size', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (final path in _approved.values) {
        final bytes = await rootBundle.load(path);
        final image = await decodeImageFromList(Uint8List.sublistView(bytes));
        expect(image.width, 1200);
        expect(image.height, 600);
        image.dispose();
      }
    });
  });

  testWidgets('changing the vehicle keeps the frame and replaces the artwork', (
    tester,
  ) async {
    for (final entry in _approved.entries) {
      final vehicle = SeedData.vehicles.singleWhere((v) => v.name == entry.key);
      await tester.pumpWidget(_preview(vehicle));
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.image, AssetImage(entry.value));
      expect(tester.getSize(find.byType(VehicleArtwork)), const Size(320, 160));
    }
    await tester.pumpWidget(_preview(null));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsNothing);
    expect(tester.getSize(find.byType(SvgPicture)), const Size(320, 160));
  });

  testWidgets('a missing model image falls back in the same frame', (
    tester,
  ) async {
    await tester.pumpWidget(
      DefaultAssetBundle(
        bundle: _MissingPngBundle(),
        child: _preview(_vehicle('Tesla', 'Model 3')),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(SvgPicture)), const Size(320, 160));
    expect(tester.takeException(), isNull);
  });

  testWidgets('charging keeps the same image and fill while the light moves', (
    tester,
  ) async {
    final until = DateTime.now().add(const Duration(hours: 1));
    final vehicle = _vehicle('BYD', 'Atto 3');
    Widget frame(int? percent) => Center(
      child: SizedBox(
        width: 200,
        child: VehicleArtwork(
          vehicle: vehicle,
          charging: percent == null ? null : (percent: percent, until: until),
        ),
      ),
    );
    await tester.pumpWidget(frame(null));
    final image = tester.element(find.byType(Image));
    await tester.pumpWidget(frame(50));
    final light = find.descendant(
      of: find.byType(VehicleArtwork),
      matching: find.byType(CustomPaint),
    );
    final painter = tester.widget<CustomPaint>(light).painter!;
    var repaints = 0;
    void countRepaint() => repaints++;
    painter.addListener(countRepaint);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(repaints, greaterThan(0));
    painter.removeListener(countRepaint);
    expect(tester.element(find.byType(Image)), same(image));
    expect(tester.getSize(light), const Size(200, 100));
    expect(
      tester.renderObject(light),
      paints
        ..rrect()
        ..rrect(
          rrect: RRect.fromLTRBR(32, 89, 100, 94, const Radius.circular(2.5)),
        ),
    );
    await tester.pumpWidget(frame(100));
    await tester.pumpAndSettle();
    expect(light, findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(frame(55));
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pumpWidget(frame(null));
    expect(light, findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('charging respects both motion settings and hidden views', (
    tester,
  ) async {
    final until = DateTime.now().add(const Duration(hours: 1));
    Widget frame({
      bool ios = false,
      bool android = false,
      bool visible = true,
    }) => MediaQuery(
      data: MediaQueryData(reduceMotion: ios, disableAnimations: android),
      child: TickerMode(
        enabled: visible,
        child: Center(
          child: SizedBox(
            width: 96,
            child: VehicleArtwork(
              vehicle: null,
              charging: (percent: 62, until: until),
            ),
          ),
        ),
      ),
    );
    for (final paused in [
      frame(ios: true),
      frame(android: true),
      frame(visible: false),
    ]) {
      await tester.pumpWidget(frame());
      await tester.pump(const Duration(milliseconds: 120));
      expect(tester.binding.transientCallbackCount, 1);
      await tester.pumpWidget(paused);
      await tester.pumpAndSettle();
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.getSize(find.byType(SvgPicture)), const Size(96, 48));
      expect(find.byType(CustomPaint), findsWidgets);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a renewed check-in expires even without a station refresh', (
    tester,
  ) async {
    final start = DateTime.now();
    Widget frame(int seconds) => Center(
      child: VehicleArtwork(
        vehicle: SeedData.vehicles.first,
        charging: (percent: 35, until: start.add(Duration(seconds: seconds))),
      ),
    );
    await tester.pumpWidget(frame(3));
    await tester.pumpWidget(frame(12));
    await tester.pump(const Duration(seconds: 5));
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pump(const Duration(seconds: 8));
    expect(tester.binding.transientCallbackCount, 0);
    expect(find.byType(VehicleArtwork), findsOneWidget);
    expect(find.byType(CustomPaint), findsNothing);
  });
}
