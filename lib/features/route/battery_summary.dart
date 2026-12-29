import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/widgets/vehicle_artwork.dart';
import '../../data/models.dart';

class BatterySummary extends StatelessWidget {
  const BatterySummary({
    super.key,
    required this.vehicle,
    required this.percent,
    required this.rangeKm,
    required this.chargingUntil,
  });

  final Vehicle vehicle;
  final int percent;
  final int rangeKm;
  final DateTime? chargingUntil;

  @override
  Widget build(BuildContext context) {
    final readings = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(vehicle.name, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        Text(
          '$percent%',
          style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w700),
        ),
        Text(
          'about $rangeKm km${vehicle.hasEngine ? ' electric' : ''}',
          style: const TextStyle(fontSize: 15),
        ),
      ],
    );
    final artwork = VehicleArtwork(
      vehicle: vehicle,
      charging: chargingUntil == null
          ? null
          : (percent: percent, until: chargingUntil!),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Reserve space for the range independently of the slider's value.
        final textWidth = MediaQuery.textScalerOf(context).scale(15) * 11;
        final width = math.min(200.0, constraints.maxWidth - textWidth - 8);
        if (width < 104) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(child: SizedBox(width: 160, child: artwork)),
              readings,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: readings),
            const SizedBox(width: 8),
            SizedBox(width: width, child: artwork),
          ],
        );
      },
    );
  }
}
