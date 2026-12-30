import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/remote/row_mapping.dart' show statusReportWindow;
import '../../domain/charging_rules.dart';
import '../../domain/station_coverage.dart';
import '../../state/app_state.dart';
import '../admin/insights_screen.dart';
import '../charging/tools_screens.dart';
import '../route/stations_list.dart';
import '../shared/shared_widgets.dart';
import '../shell/module_shortcuts.dart';

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({super.key, required this.active});
  final bool active;

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  bool _matching = false;
  StationCoverage? _coverage;

  Future<void> _insights(List<Community> groups) async {
    final selected = groups.length == 1
        ? groups.single
        : await pickOption<Community>(
            context,
            title: 'Community insights',
            options: groups,
            label: (c) => c.name,
          );
    if (!mounted || selected == null) return;
    final state = context.read<AppState>();
    final current = state.communityById(selected.id);
    if (current != null && state.canManage(current)) {
      await pushScreen(context, InsightsScreen(communityId: current.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep the scroll position and last chart for the exit fade. Avoid
    // scanning stations during navigation or while another module is open.
    if (!widget.active && _coverage == null) return const SizedBox.shrink();
    final state = context.watch<AppState>();
    final vehicle = state.currentUser?.vehicle;
    final filter = _matching ? vehicle : null;
    if (widget.active) {
      _coverage = StationCoverage.from(
        state.stations,
        state.now,
        compatibleWith: filter,
        reportWindow: statusReportWindow,
      );
    }
    final stats = _coverage!;
    final managed = state.managedGroups;
    final text = Theme.of(context).textTheme;
    return TabPage(
      title: 'Analytics',
      actions: moduleShortcuts(context),
      rows: SliverChildBuilderDelegate((_, index) {
        final entry = stats.byCity[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: AppCard(
            onTap: () => pushScreen(
              context,
              _CityStations(city: entry.key, matching: filter != null),
            ),
            child: Row(
              children: [
                Expanded(child: Text(entry.key, style: text.titleSmall)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    plural(entry.value, 'station'),
                    style: text.bodySmall,
                  ),
                ),
                const SizedBox(width: 8),
                const AppIcon('chevron', size: 16, color: AppColors.inkFaint),
              ],
            ),
          ),
        );
      }, childCount: stats.byCity.length),
      children: [
        const CostComparisonCard(),
        if (managed.isNotEmpty) ...[
          const SizedBox(height: 12),
          AppCard(
            onTap: () => _insights(managed),
            child: Row(
              children: [
                const AppIcon('community', size: 22),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Community insights', style: text.titleSmall),
                      Text(
                        managed.length == 1
                            ? managed.single.name
                            : plural(managed.length, 'managed group'),
                        style: text.bodySmall,
                      ),
                    ],
                  ),
                ),
                const AppIcon('chevron', size: 16),
              ],
            ),
          ),
        ],
        const SectionHeader('Station reports'),
        if (vehicle != null) ...[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoicePill(
                label: 'All stations',
                selected: !_matching,
                onTap: () => setState(() => _matching = false),
              ),
              ChoicePill(
                label: 'My connector',
                selected: _matching,
                onTap: () => setState(() => _matching = true),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        if (stats.total == 0)
          Semantics(
            liveRegion: widget.active,
            child: EmptyState(
              icon: 'charging',
              title: filter == null
                  ? 'No stations listed'
                  : 'No matching connectors',
              message: filter == null
                  ? null
                  : 'Select All stations to see the full list.',
            ),
          )
        else ...[
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  liveRegion: widget.active,
                  excludeSemantics: true,
                  label:
                      '${filter == null ? 'All stations' : 'My connector'}. '
                      '${stats.working} of ${plural(stats.total, 'station')} reported working '
                      'in the last 24 hours. ${stats.down} reported down. ${stats.unknown} unknown.',
                  child: AppValueTransition(
                    value: (filter != null, stats.total),
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '${plural(stats.total, 'station')} · Last 24 hours',
                      style: text.titleSmall,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                BarList(
                  items: [
                    (StationCondition.working.label, stats.working),
                    (StationCondition.notWorking.label, stats.down),
                    (StationCondition.unknown.label, stats.unknown),
                  ],
                ),
                const SizedBox(height: 10),
                AppValueTransition(
                  value: (stats.workingReports, stats.reports),
                  alignment: Alignment.centerLeft,
                  child: Text(
                    stats.reports == 0
                        ? 'No reports in the last ${statusReportWindow.inDays} days.'
                        : '${stats.workingReports} of ${plural(stats.reports, 'report')} marked working in the last ${statusReportWindow.inDays} days.',
                    style: text.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          const SectionHeader('Coverage by city'),
        ],
      ],
    );
  }
}

class _CityStations extends StatelessWidget {
  const _CityStations({required this.city, required this.matching});
  final String city;
  final bool matching;
  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final vehicle = state.currentUser?.vehicle;
    final stations =
        state.stations
            .where(
              (s) =>
                  StationCoverage.city(s) == city &&
                  (!matching ||
                      (vehicle != null &&
                          ChargingRules.compatible(vehicle, s))),
            )
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));
    return DetailScaffold(
      title: city,
      rows: SliverChildBuilderDelegate((_, i) {
        final station = stations[i];
        return StationCard(
          key: ValueKey(station.id),
          station: station,
          option: null,
          compatible: vehicle == null
              ? null
              : ChargingRules.compatible(vehicle, station),
        );
      }, childCount: stations.length),
      children: [
        if (stations.isEmpty)
          const EmptyState(icon: 'charging', title: 'No stations available')
        else if (matching && vehicle != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text('Matching connectors for ${vehicle.name}'),
          ),
      ],
    );
  }
}
