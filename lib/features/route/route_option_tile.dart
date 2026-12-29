import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../domain/route_comparison.dart';
import '../../domain/route_planner.dart';

/// Shared by the map preview and the complete trip review.
class RouteOptionTile extends StatelessWidget {
  const RouteOptionTile({
    super.key,
    required this.option,
    required this.selected,
    required this.comparison,
    required this.onTap,
  });

  final RouteOption option;
  final bool selected;
  final RouteComparison comparison;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final o = option;
    final arrival = o.batteryOnArrival;
    final best = comparison.recommended;
    final recommended = o == best;
    final multiple = comparison.options.length > 1;
    final explanation = comparison.explanation(o);
    final onward = comparison.onward(o);
    final difference =
        best != null &&
            !recommended &&
            best.estimated == o.estimated &&
            comparison.eligible.contains(o)
        ? o.minutes.round() - best.minutes.round()
        : 0;
    final small = Theme.of(context).textTheme.bodySmall;
    return Pressable(
      onTap: onTap,
      child: Semantics(
        selected: selected,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppMotion.fast),
          curve: AppMotion.move,
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: AppColors.white.withValues(alpha: selected ? 0.95 : 0.6),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? AppColors.teal : AppColors.white,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stack =
                  constraints.maxWidth <
                  MediaQuery.textScalerOf(context).scale(14) * 15;
              final details = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        o.label,
                        maxLines: stack ? null : 1,
                        overflow: stack ? null : TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (recommended)
                        const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Tag('Recommended', tone: Tone.teal),
                        ),
                    ],
                  ),
                  if (multiple && o.roadSummary != null)
                    Text(
                      o.roadSummary!,
                      maxLines: stack ? null : 1,
                      overflow: stack ? null : TextOverflow.ellipsis,
                      style: small,
                    ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (multiple && o.estimated) 'Estimated',
                      minutes(o.minutes),
                      navigationDistance(o.km),
                      if (o.stops.isNotEmpty)
                        'charging ${minutes(o.chargeMinutes)}',
                      if (o.detourKm >= 1) '+${km(o.detourKm)} detour',
                      if (difference > 0)
                        '+${minutes(difference.toDouble())} vs recommended',
                    ].join(' · '),
                    style: small,
                  ),
                  if (explanation != null && (multiple || !recommended))
                    Text(
                      explanation,
                      style: small?.copyWith(
                        color: recommended
                            ? AppColors.tealDeep
                            : AppColors.danger,
                      ),
                    ),
                  if (selected && onward?.needsEarlierCharge == true)
                    Text(
                      'Consider charging before arrival for onward travel.',
                      style: small?.copyWith(color: AppColors.ink),
                    ),
                  // With several stops the label only gives the count, so
                  // name them here with the level on reaching each.
                  if (o.stops.length > 1 || selected)
                    for (final s in o.stops)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Row(
                          children: [
                            const AppIcon(
                              'charging',
                              size: 12,
                              color: AppColors.tealDeep,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                '${s.station.name} · arrive ${s.arriveBattery.floor()}%${s.chargeMinutes > 0 ? ', charge to ${s.chargeToPct.round()}%' : ''}',
                                maxLines: stack ? null : 1,
                                overflow: stack ? null : TextOverflow.ellipsis,
                                style: small?.copyWith(fontSize: 11.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                  if (o.note != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        o.note!,
                        style: TextStyle(
                          fontSize: 12,
                          color: o.feasible
                              ? AppColors.inkSoft
                              : AppColors.danger,
                        ),
                      ),
                    ),
                ],
              );
              if (arrival == null || (!o.feasible && o.stops.isNotEmpty)) {
                return details;
              }
              final battery = <Widget>[
                Text(
                  // Rounded down, so a level just under the reserve
                  // never reads as the reserve itself.
                  '${arrival.floor()}%',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: o.feasible ? AppColors.ink : AppColors.danger,
                  ),
                ),
                const Text(
                  'on arrival',
                  style: TextStyle(fontSize: 10.5, color: AppColors.inkSoft),
                ),
              ];
              if (stack) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    details,
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: battery,
                    ),
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: details),
                  const SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: battery,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
