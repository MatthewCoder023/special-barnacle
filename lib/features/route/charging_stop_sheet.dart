import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../domain/charging_rules.dart';
import '../../domain/route_planner.dart';
import '../../state/app_state.dart';
import '../../state/navigation_session.dart';
import '../charging/station_detail_screen.dart';
import 'battery_summary.dart';

Future<void> showChargingStop(
  BuildContext context,
  NavigationSession session,
  ChargingStop stop,
) => showAppSheet<void>(
  context,
  title: 'Charging stop',
  builder: (_) => _ChargingStopSheet(session: session, stop: stop),
);

class _ChargingStopSheet extends StatefulWidget {
  const _ChargingStopSheet({required this.session, required this.stop});

  final NavigationSession session;
  final ChargingStop stop;

  @override
  State<_ChargingStopSheet> createState() => _ChargingStopSheetState();
}

class _ChargingStopSheetState extends State<_ChargingStopSheet> {
  // Keep slider changes local. Closing this sheet, opening the station or
  // checking in must never change the battery or the route.
  double? _reading;

  void _continue({double? reading}) {
    if (widget.session.continueTrip(widget.stop, batteryPct: reading)) {
      Navigator.of(context).pop();
    }
  }

  bool _confirmSkip = false;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final session = widget.session;
    final stop = widget.stop;
    final small = Theme.of(context).textTheme.bodySmall;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        if (session.chargingStop != stop) {
          return const Text('This stop is no longer on your active route.');
        }
        if (!session.canUpdateStop) {
          return Text(
            session.reroute == RerouteStatus.finding
                ? 'Updating trip…'
                : 'Waiting for live guidance to resume.',
          );
        }
        if (_confirmSkip) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Skip ${stop.station.name}?',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                'Check the remaining range and look for another route. No charge will be added.',
                style: small,
              ),
              const SizedBox(height: 16),
              AppButton(label: 'Skip stop', onTap: () => _continue()),
              const SizedBox(height: 8),
              AppButton(
                label: 'Cancel',
                kind: AppButtonKind.soft,
                onTap: () => setState(() => _confirmSkip = false),
              ),
            ],
          );
        }
        final station = state.stationById(stop.station.id);
        final vehicle = session.plan!.vehicle!;
        final battery = state.batteryFor(
          vehicle: vehicle,
          tripEstimate: session.liveBattery ?? session.plan!.batteryPct,
        );
        final percent = _reading ?? battery.percent.floorToDouble();
        final arrived = session.atChargingStop;
        final unavailable = session.chargerUnavailable;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              stop.station.name,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            if (unavailable)
              const Text(
                'Charger unavailable. Check the station or look for another route.',
                style: TextStyle(color: AppColors.danger),
              )
            else
              Text(
                'Planned charge to ${stop.chargeToPct.round()}% · ${minutes(session.guidance.chargeMinutesAt(stop))}',
                style: small,
              ),
            if (station != null) ...[
              const SizedBox(height: 12),
              AppButton(
                label: 'Station details and queue',
                icon: 'charging',
                kind: AppButtonKind.soft,
                onTap: () => pushScreen(
                  context,
                  StationDetailScreen(stationId: station.id, fromTrip: true),
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (arrived) ...[
              BatterySummary(
                vehicle: vehicle,
                percent: percent.round(),
                rangeKm: ChargingRules.remainingRangeKm(
                  vehicle,
                  percent,
                ).round(),
                chargingUntil: station == null
                    ? null
                    : state.chargingLightUntil(battery, atStation: station),
              ),
              Slider(
                min: 0,
                max: 100,
                divisions: 100,
                value: percent,
                semanticFormatterCallback: (v) =>
                    '${v.round()} percent battery',
                onChanged: (v) => setState(() => _reading = v),
              ),
              Text(
                'Set the battery level shown on your vehicle before continuing. The starting value is an estimate.',
                style: small,
              ),
              const SizedBox(height: 12),
              AppButton(
                label: 'Confirm ${percent.round()}% and continue',
                onTap: () => _continue(reading: percent),
              ),
            ] else
              Text(
                'Estimated battery now ${percent.round()}% · ${session.plan!.reservePct}% reserve',
                style: small,
              ),
            if (session.canKeepStop)
              AppButton(
                label: 'Keep original stop',
                onTap: () {
                  if (session.keepStop(stop)) Navigator.of(context).pop();
                },
              ),
            if (!session.updatingTrip)
              AppButton(
                label: unavailable ? 'Find another route' : 'Skip stop',
                kind: AppButtonKind.ghost,
                onTap: () => setState(() => _confirmSkip = true),
              ),
          ],
        );
      },
    );
  }
}
