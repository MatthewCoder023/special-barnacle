import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/seed_data.dart';
import '../../domain/charging_rules.dart';
import '../../domain/community_rules.dart';
import '../../domain/route_comparison.dart';
import '../../domain/route_planner.dart';
import '../../domain/trip_plan.dart';
import '../../state/app_state.dart';
import '../../state/navigation_session.dart';
import '../route/route_option_tile.dart';
import '../shared/shared_widgets.dart';
import 'station_detail_screen.dart';

/// All destinations the tools can check: preset places, stations, providers.
List<Place> _destinations(AppState state) => [
  ...SeedData.places,
  for (final s in state.stations) Place(s.name, s.lat, s.lng),
  for (final p in state.directory) Place(p.name, p.lat, p.lng),
];

class _DestinationField extends StatelessWidget {
  const _DestinationField({required this.value, required this.onPicked});

  final Place? value;
  final ValueChanged<Place> onPicked;

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    return _TripField(
      name: value?.name,
      icon: 'pin',
      onTap: () async {
        final picked = await pickOption<Place>(
          context,
          title: 'Destination',
          options: _destinations(state),
          label: (p) => p.name,
          subtitle: (p) =>
              'About ${km(Geo.roadKm(state.location.lat, state.location.lng, p.lat, p.lng))} by road',
          selected: value,
        );
        if (picked != null && context.mounted) onPicked(picked);
      },
    );
  }
}

class _TripField extends StatelessWidget {
  const _TripField({
    required this.name,
    required this.icon,
    required this.onTap,
    this.label,
  });

  final String? name;
  final String icon;
  final String? label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Pressable(
      label: label,
      onTap: onTap,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: AppColors.cyanMist,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.line),
        ),
        child: Row(
          children: [
            AppIcon(icon, size: 18, color: AppColors.inkSoft),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name ?? 'Choose a destination',
                style: TextStyle(
                  color: name == null ? AppColors.inkFaint : AppColors.ink,
                ),
              ),
            ),
            const AppIcon('chevron', size: 16, color: AppColors.inkFaint),
          ],
        ),
      ),
    );
  }
}

/// Line that states where the trip starts and with what charge.
class _StartLine extends StatelessWidget {
  const _StartLine();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final v = state.me.vehicle!;
    return InfoRow(
      'battery',
      'From ${state.location.name} with ${v.name} at ${state.batteryPct.round()}% '
          '(about ${ChargingRules.remainingRangeKm(v, state.batteryPct).round()} km${v.hasEngine ? ' electric' : ''}). '
          'Change the battery level on the Route tab.',
    );
  }
}

const _estimateNote =
    'Road distance is estimated and the check does not account for traffic or temperature. Treat it as a guide, not a guarantee.';

/// Compares the remaining range with the road distance there and back.
class RangeCheckScreen extends StatefulWidget {
  const RangeCheckScreen({super.key});

  @override
  State<RangeCheckScreen> createState() => _RangeCheckScreenState();
}

class _RangeCheckScreenState extends State<RangeCheckScreen> {
  Place? _dest;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final v = state.me.vehicle!;
    final dest = _dest;
    final check = dest == null
        ? null
        : ChargingRules.roundTrip(
            vehicle: v,
            batteryPct: state.batteryPct,
            lat: state.location.lat,
            lng: state.location.lng,
            destLat: dest.lat,
            destLng: dest.lng,
            reservePct: state.me.reservePct.toDouble(),
          );
    return DetailScaffold(
      title: 'Round-trip range check',
      children: [
        const _StartLine(),
        const SizedBox(height: 12),
        _DestinationField(
          value: _dest,
          onPicked: (p) => setState(() => _dest = p),
        ),
        const SizedBox(height: 16),
        Swap(
          id: '${dest?.name}${check?.passes}',
          child: check == null
              ? const EmptyState(
                  icon: 'battery',
                  title: 'Choose where you are going',
                  message: 'The check compares your remaining range with the road distance to the destination and back.',
                )
              : AppCard(
                  color: check.passes
                      ? AppColors.successSoft
                      : AppColors.dangerSoft,
                  border: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          AppIcon(
                            check.passes ? 'check' : 'alert',
                            color: check.passes
                                ? AppColors.success
                                : AppColors.danger,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              check.passes
                                  ? 'You can get there and back'
                                  : check.withinRange
                                  ? 'Round trip would use your reserve'
                                  : v.hasEngine
                                  ? 'Not on electricity alone'
                                  : 'Not enough range for the round trip',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      InfoRow(
                        'route',
                        '${km(check.roadKm)} each way, ${km(check.roadKm * 2)} round trip',
                        color: AppColors.ink,
                      ),
                      InfoRow(
                        'battery',
                        'Remaining range about ${km(check.rangeKm)} · ${state.me.reservePct}% reserve',
                        color: AppColors.ink,
                      ),
                      InfoRow(
                        'charging',
                        'Battery about ${check.batteryOnArrival.floor()}% on arrival and ${check.batteryAfterRoundTrip.floor()}% after the round trip',
                        color: AppColors.ink,
                      ),
                      if (!check.withinRange && v.hasEngine)
                        const InfoRow(
                          'info',
                          'Your vehicle\'s engine can extend the range beyond the electric-only figure.',
                          color: AppColors.ink,
                        ),
                    ],
                  ),
                ),
        ),
        const SizedBox(height: 14),
        Text(_estimateNote, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

/// The list view and the map share a preview. A separate check opened
/// during guidance is read-only with respect to the active journey.
class TripCheckScreen extends StatefulWidget {
  const TripCheckScreen({
    super.key,
    this.onChangeOrigin,
    this.onChangeDestination,
    this.onBattery,
    this.onSelect,
  });

  final VoidCallback? onChangeOrigin;
  final VoidCallback? onChangeDestination;
  final VoidCallback? onBattery;
  final ValueChanged<int>? onSelect;

  @override
  State<TripCheckScreen> createState() => _TripCheckScreenState();
}

class _TripCheckScreenState extends State<TripCheckScreen> {
  late final _state = context.read<AppState>();
  late final _independent = _state.navigation.navigating;
  late final _preview = _independent
      ? NavigationSession(_state)
      : _state.navigation;
  bool _expanded = true;

  @override
  void dispose() {
    if (_independent) _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _preview,
    builder: (context, _) => _buildTrip(context),
  );

  Widget _buildTrip(BuildContext context) {
    final state = context.watch<AppState>();
    final v = state.me.vehicle;
    final plan = _preview.plan;
    final dest = plan?.destination;
    final origin = _preview.customOrigin;
    final text = Theme.of(context).textTheme;
    final ready = _preview.phase == TripPhase.preview && !_preview.needsRefresh;
    return DetailScaffold(
      title: _independent ? 'Trip check' : 'Plan trip',
      bottom: !ready
          ? null
          : AppButton(
              label: _independent ? 'Return to navigation' : 'View on map',
              icon: 'route',
              expand: true,
              onTap: () => Navigator.of(context).maybePop(),
            ),
      children: [
        if (!_independent && widget.onChangeOrigin != null) ...[
          _TripField(
            label: 'Change starting point',
            icon: 'route',
            name:
                origin?.name ??
                (state.locationIsLive ? 'Your location' : state.location.name),
            onTap: widget.onChangeOrigin!,
          ),
          if (origin != null && state.locationIsLive)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => _preview.setOrigin(null),
                child: const Text('Use current location'),
              ),
            )
          else if (origin != null)
            const InfoRow(
              'info',
              'Custom start. You can simulate this trip from the map.',
            )
          else if (!state.locationIsLive)
            const InfoRow(
              'info',
              'Using a reference point until your location is available.',
            ),
        ] else if (v != null)
          const _StartLine(),
        const SizedBox(height: 12),
        if (!_independent && widget.onChangeDestination != null)
          _TripField(
            label: 'Change destination',
            icon: 'pin',
            name: dest?.name,
            onTap: widget.onChangeDestination!,
          )
        else
          _DestinationField(value: dest, onPicked: _preview.open),
        const SizedBox(height: 10),
        if (v != null) ...[
          if (!_independent && widget.onBattery != null)
            SectionHeader(
              '${v.name} · ${state.batteryPct.round()}%',
              action: 'Edit battery',
              onAction: widget.onBattery,
            ),
          InfoRow(
            'sliders',
            '${state.me.reservePct}% safety reserve · Charge to ${state.me.chargeToPct}% at each stop',
          ),
        ] else if (_preview.option?.note == null)
          const InfoRow(
            'info',
            'Add a vehicle in My EV to check range and charging stops.',
          ),
        const SizedBox(height: 10),
        if (plan == null)
          EmptyState(
            icon: 'route',
            title: 'Choose a destination',
            message: v == null
                ? 'Preview travel time and distance before leaving.'
                : 'If the trip is beyond your range, up to two compatible charging stops within 2 km of the route are suggested.',
          )
        else if (_preview.phase == TripPhase.loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(child: AppLoadingIndicator(label: 'Finding routes')),
          )
        else if (!ready) ...[
          Text(
            _preview.needsRefresh
                ? 'Your starting location changed.'
                : _preview.phase == TripPhase.empty
                ? 'No routes found for this trip.'
                : 'Could not load routes. Check your connection and try again.',
          ),
          AppButton(
            label: _preview.needsRefresh ? 'Refresh route' : 'Retry',
            onTap: _preview.retry,
          ),
        ] else ...[
          if (_preview.options.length > 1) ...[
            const SectionHeader('Route options'),
            for (final (i, option) in _preview.options.indexed)
              RouteOptionTile(
                option: option,
                selected: i == _preview.selected,
                comparison: _preview.comparison!,
                onTap: () => (widget.onSelect ?? _preview.select)(i),
              ),
          ],
          FadeIn(
            child: _TripResult(
              plan: plan,
              shown: _preview.option!,
              onward: _preview.comparison!.onward(_preview.option!),
              expanded: _expanded,
              onToggle: () => setState(() => _expanded = !_expanded),
            ),
          ),
        ],
        const SizedBox(height: 14),
        Text(
          state.isRemote
              ? 'Road routes use Mapbox when available. Estimates are marked. Traffic changes and temperature are not accounted for.'
              : _estimateNote,
          style: text.bodySmall,
        ),
      ],
    );
  }
}

class _TripResult extends StatelessWidget {
  const _TripResult({
    required this.plan,
    required this.shown,
    required this.onward,
    required this.expanded,
    required this.onToggle,
  });

  final TripPlan plan;
  final RouteOption shown;
  final OnwardCheck? onward;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final text = Theme.of(context).textTheme;
    final stops = shown.stops;
    final vehicle = plan.vehicle;
    final here = plan.origin;
    final dest = plan.destination;
    final arrival = state.now.add(Duration(minutes: shown.minutes.round()));
    final lastLeg = shown.legKm(stops.length);
    final reserve = plan.reservePct.toDouble();
    final usable = vehicle == null
        ? 0.0
        : ChargingRules.usableRangeKm(vehicle, plan.batteryPct, reserve);
    final requiredStart = vehicle == null
        ? 0
        : ChargingRules.requiredDeparturePct(vehicle, shown.legKm(0), reserve);
    final title = vehicle == null
        ? 'Trip overview'
        : !shown.feasible
        ? 'Outside your battery or reserve limits'
        : stops.isEmpty
        ? 'Feasible without charging'
        : 'Feasible with ${plural(stops.length, 'charging stop')}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppCard(
          color: vehicle == null
              ? AppColors.cyanSoft
              : !shown.feasible
              ? AppColors.dangerSoft
              : stops.isEmpty
              ? AppColors.successSoft
              : AppColors.cyanSoft,
          border: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: text.titleMedium),
              const SizedBox(height: 10),
              InfoRow(
                'route',
                '${navigationDistance(shown.km)} ${shown.estimated ? '(estimated)' : 'by road'} · ${minutes(shown.minutes)} total',
                color: AppColors.ink,
              ),
              if (stops.isNotEmpty)
                InfoRow(
                  'charging',
                  '${minutes(shown.driveMinutes)} driving · ${minutes(shown.chargeMinutes)} charging',
                ),
              if (shown.feasible || vehicle == null || vehicle.hasEngine)
                InfoRow(
                  'clock',
                  'Leave now · Arrive around ${fmtDateTime(arrival)}',
                ),
              if (vehicle != null)
                InfoRow(
                  'battery',
                  'Starting${vehicle.hasEngine ? ' electric' : ''} range about ${navigationDistance(ChargingRules.remainingRangeKm(vehicle, plan.batteryPct))} · ${navigationDistance(usable)} before the ${plan.reservePct}% reserve',
                ),
              if (vehicle != null &&
                  shown.feasible &&
                  shown.batteryOnArrival != null)
                InfoRow(
                  'battery',
                  'About ${shown.batteryOnArrival!.floor()}% left on arrival · '
                      '${drivingEnergy(ChargingRules.energyKwh(vehicle, shown.km))} estimated for driving',
                  color: AppColors.ink,
                ),
              if (onward case final check?) ...[
                InfoRow(
                  'route',
                  _returnAdvice(check, vehicle!.hasEngine),
                  color: AppColors.ink,
                ),
                if (check.charger case final point?)
                  InfoRow(
                    'charging',
                    '${point.station.name} · about ${navigationDistance(point.roadKm)} from the destination · '
                        '${point.batteryOnArrival.floor()}% on arrival · ${point.condition.label}',
                  )
                else if (!check.canReturn)
                  InfoRow(
                    'alert',
                    check.needsEarlierCharge
                        ? 'No listed compatible charger within reserve after arrival. Consider charging earlier.'
                        : 'No suitable charger listed. Check charging access at your destination.',
                  ),
              ],
              if (shown.note != null)
                InfoRow('info', shown.note!, color: AppColors.ink),
              if (vehicle != null && requiredStart > plan.batteryPct)
                InfoRow(
                  'charging',
                  requiredStart > 100
                      ? 'This leg needs another charging stop even at full charge.'
                      : 'Start with at least $requiredStart% to reach ${stops.isEmpty ? 'the destination' : 'the first stop'} with your reserve.',
                  color: AppColors.ink,
                ),
            ],
          ),
        ),
        SectionHeader(
          'Itinerary',
          action: expanded ? 'Hide' : 'Show',
          onAction: onToggle,
        ),
        AppReveal(
          expanded: expanded,
          builder: (_) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InfoRow(
                'route',
                'From ${here.name}${vehicle == null ? '' : ' · ${plan.batteryPct.round()}%'}',
              ),
              for (final (i, stop) in stops.indexed) ...[
                const SizedBox(height: 12),
                AppCard(
                  onTap: () => pushScreen(
                    context,
                    StationDetailScreen(stationId: stop.station.id),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Tag(
                          stops.length == 1
                              ? 'Suggested charging stop'
                              : 'Charging stop ${i + 1} of ${stops.length}',
                          tone: Tone.teal,
                          icon: 'charging',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(stop.station.name, style: text.titleSmall),
                      InfoRow(
                        'route',
                        '${navigationDistance(stop.kmFromPrevious)} from the ${i == 0 ? 'start' : 'previous stop'}, arriving at about ${stop.arriveBattery.floor()}%',
                      ),
                      InfoRow(
                        'charging',
                        stop.chargeMinutes > 0
                            ? 'Charge to ${stop.chargeToPct.round()}%, about ${minutes(stop.chargeMinutes)}'
                            : 'No charge needed at this stop.',
                      ),
                      if (vehicle != null)
                        _StopRange(
                          stop: stop,
                          vehicle: vehicle,
                          nextKm: shown.legKm(i + 1),
                          reserve: reserve,
                          now: state.now,
                        ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 10),
              InfoRow(
                'pin',
                'To ${dest.name} · ${navigationDistance(lastLeg)} from the ${stops.isEmpty ? 'start' : 'previous stop'}',
              ),
              if (stops.isNotEmpty) ...[
                const SizedBox(height: 14),
                StationMap(
                  height: 160,
                  me: here,
                  route: [here, for (final s in stops) s.place, dest],
                  pins: [
                    for (final s in stops)
                      MapPin(
                        lat: s.station.lat,
                        lng: s.station.lng,
                        label: s.station.name,
                        tone: Tone.teal,
                      ),
                    MapPin(lat: dest.lat, lng: dest.lng, label: dest.name),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

String _returnAdvice(OnwardCheck check, bool hasEngine) {
  final label = hasEngine ? 'Electric return' : 'Return';
  if (check.canReturn) {
    return '$label estimate · ${check.returnPct.floor()}% left after the same distance back without recharging.';
  }
  return check.departurePct > 100
      ? '$label estimate · plan a charging stop even if you leave at 100%.'
      : '$label estimate · leave the destination with at least ${check.departurePct}% to keep your reserve.';
}

class _StopRange extends StatelessWidget {
  const _StopRange({
    required this.stop,
    required this.vehicle,
    required this.nextKm,
    required this.reserve,
    required this.now,
  });

  final ChargingStop stop;
  final Vehicle vehicle;
  final double nextKm;
  final double reserve;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final station = stop.station;
    final plug = ChargingRules.tripConnector(vehicle, station);
    final waiting = ChargingRules.waitingCount(station, now);
    final power = plug?.powerKw;
    final requiredPct = ChargingRules.requiredDeparturePct(
      vehicle,
      nextKm,
      reserve,
    );
    final meetsTarget = stop.chargeToPct >= requiredPct;
    return Column(
      children: [
        InfoRow(
          'info',
          [
            if (plug != null && power != null)
              '${plug.type.label} · ${chargingPower(power)}',
            ChargingRules.condition(station, now).label,
            if (waiting > 0) '$waiting waiting now · Queue time excluded',
          ].join(' · '),
        ),
        InfoRow(
          'battery',
          requiredPct > 100
              ? 'This leg needs another stop even at full charge.'
              : meetsTarget
              ? 'Next leg ${navigationDistance(nextKm)} · Leave with at least $requiredPct% including reserve'
              : 'Raise your charge target to at least $requiredPct% for the next leg.',
          color: meetsTarget ? AppColors.inkSoft : AppColors.danger,
        ),
      ],
    );
  }
}

/// Both Marketplace and Analytics open the same editable calculator.
class CostComparisonCard extends StatelessWidget {
  const CostComparisonCard({super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return AppCard(
      color: AppColors.cyanLight,
      onTap: () => pushScreen(context, const CostComparisonScreen()),
      child: Row(
        children: [
          const AppIcon('wallet', size: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Cost comparison', style: text.titleSmall),
                const Text(
                  'Monthly costs for home charging, public charging and fuel',
                  style: TextStyle(fontSize: 12.5),
                ),
              ],
            ),
          ),
          const AppIcon('chevron', size: 16),
        ],
      ),
    );
  }
}

/// Monthly cost of home charging, public charging and fuel.
class CostComparisonScreen extends StatefulWidget {
  const CostComparisonScreen({super.key});

  @override
  State<CostComparisonScreen> createState() => _CostComparisonScreenState();
}

class _CostComparisonScreenState extends State<CostComparisonScreen> {
  double _monthlyKm = 1000;
  double _share = 60;
  bool _dragging = false;
  final _home = TextEditingController(text: '15.55');
  final _public = TextEditingController(text: '35.00');
  final _fuel = TextEditingController(text: '60.00');
  final _kmPerLiter = TextEditingController(text: '12');
  final _edited = <TextEditingController>{};

  void _edit(TextEditingController field) => setState(() => _edited.add(field));

  @override
  void dispose() {
    for (final c in [_home, _public, _fuel, _kmPerLiter]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _rate(TextEditingController field) {
    final value = double.tryParse(field.text.trim());
    return value != null && value.isFinite && value > 0 ? value : null;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final v = state.me.vehicle;
    final kwhPerKm = v?.kwhPerKm ?? 0.16;
    final hybrid = v?.hasEngine ?? false;
    final home = _rate(_home);
    final public = _rate(_public);
    final fuel = _rate(_fuel);
    final efficiency = _rate(_kmPerLiter);
    final samples = [
      if (!_edited.contains(_home)) 'home rate',
      if (!_edited.contains(_public)) 'public rate',
      if (!_edited.contains(_fuel)) 'fuel price',
      if (!_edited.contains(_kmPerLiter)) 'fuel economy',
    ];
    final invalid = [
      if (home == null) 'home rate',
      if (public == null) 'public rate',
      if (fuel == null) 'fuel price',
      if (efficiency == null) 'fuel economy',
    ];
    final result =
        home == null || public == null || fuel == null || efficiency == null
        ? null
        : CostRules.compare(
            monthlyKm: _monthlyKm,
            kwhPerKm: kwhPerKm,
            homeRate: home,
            publicRate: public,
            fuelPrice: fuel,
            fuelKmPerLiter: efficiency,
            electricShare: hybrid ? _share / 100 : 1,
          );
    final rows = [
      ('Home charging', result?.home),
      ('Public charging', result?.public),
      ('Fuel only', result?.fuel),
    ];
    // Use the same whole-peso precision as the labels when comparing costs.
    // An extreme pasted value may overflow during multiplication or division.
    const exactWholePesoLimit = 1 << 53;
    final amounts = rows.map((r) => r.$2).whereType<double>().toList();
    final valid =
        amounts.length == rows.length &&
        amounts.every((n) => n.isFinite && n > 0 && n < exactWholePesoLimit);
    final highest = valid ? amounts.reduce((a, b) => a > b ? a : b) : null;
    final lowest = valid
        ? amounts.reduce((a, b) => a < b ? a : b).round()
        : null;
    final tie = valid && amounts.where((n) => n.round() == lowest).length > 1;
    final text = Theme.of(context).textTheme;

    return DetailScaffold(
      title: 'Cost comparison',
      children: [
        InfoRow(
          'car',
          v == null
              ? 'No vehicle on your profile; using a typical ${kwhPerKm.toStringAsFixed(2)} kWh per km.'
              : '${v.name} · rated ${v.kwhPerKm.toStringAsFixed(3)} kWh per km${hybrid ? ' on electricity' : ''}',
        ),
        const SizedBox(height: 10),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Estimated cost per month', style: text.titleSmall),
              const SizedBox(height: 10),
              for (final (i, r) in rows.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          Text(r.$1),
                          if (valid && r.$2!.round() == lowest)
                            Tag(
                              tie ? 'Tied lowest' : 'Lowest',
                              tone: Tone.success,
                            ),
                          Text(
                            valid ? peso(r.$2!) : '—',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          height: 9,
                          color: AppColors.cyanSoft,
                          alignment: Alignment.centerLeft,
                          child: AnimatedFractionallySizedBox(
                            // Stop any in-flight tween immediately when a drag
                            // starts or the system requests reduced motion.
                            key: ValueKey(
                              _dragging || AppMotion.reduced(context),
                            ),
                            duration: _dragging
                                ? Duration.zero
                                : AppMotion.of(context, AppMotion.fast),
                            curve: AppMotion.move,
                            widthFactor: highest == null
                                ? 0
                                : (r.$2! / highest).clamp(0.02, 1.0).toDouble(),
                            heightFactor: 1,
                            child: Container(
                              color: i == 2 ? AppColors.teal : AppColors.cyan,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        valid
                            ? '₱${(r.$2! / _monthlyKm).toStringAsFixed(2)} per km'
                            : '— per km',
                        style: text.bodySmall,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        FieldLabel('Distance driven: ${_monthlyKm.round()} km per month'),
        Slider(
          value: _monthlyKm,
          min: 200,
          max: 3000,
          divisions: 28,
          onChangeStart: (_) => setState(() => _dragging = true),
          onChangeEnd: (_) => setState(() => _dragging = false),
          onChanged: (x) => setState(() => _monthlyKm = x),
        ),
        if (hybrid) ...[
          FieldLabel('Electric share: ${_share.round()}% of distance'),
          Slider(
            value: _share,
            min: 0,
            max: 100,
            divisions: 20,
            onChangeStart: (_) => setState(() => _dragging = true),
            onChangeEnd: (_) => setState(() => _dragging = false),
            onChanged: (x) => setState(() => _share = x),
          ),
          Text(
            'For PHEV and REEV, the rest of the distance burns fuel at the engine\'s rate below.',
            style: text.bodySmall,
          ),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            Expanded(
              child: AppField(
                controller: _home,
                label: 'Home rate, ₱ per kWh',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => _edit(_home),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: AppField(
                controller: _public,
                label: 'Public rate, ₱ per kWh',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => _edit(_public),
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: AppField(
                controller: _fuel,
                label: 'Fuel price, ₱ per liter',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => _edit(_fuel),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: AppField(
                controller: _kmPerLiter,
                label: 'Fuel economy, km per liter',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                onChanged: (_) => _edit(_kmPerLiter),
              ),
            ),
          ],
        ),
        Semantics(
          liveRegion: !valid,
          child: AppValueTransition(
            value: valid,
            alignment: Alignment.centerLeft,
            child: valid
                ? NoticeBox(
                    samples.isEmpty
                        ? 'Estimates use your rates and fuel economy.'
                        : 'Sample inputs include ${samples.join(', ')}. Enter your own values for a closer estimate.',
                  )
                : NoticeBox(
                    invalid.isEmpty
                        ? 'Check the amounts. The result is outside the supported range.'
                        : 'Enter a number greater than zero for ${invalid.join(', ')}.',
                    tone: Tone.warning,
                    icon: 'alert',
                  ),
          ),
        ),
      ],
    );
  }
}
