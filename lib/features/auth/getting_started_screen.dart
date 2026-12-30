import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/brand.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../profile/profile_settings_screens.dart';
import 'onboarding_screen.dart';

/// A short, optional handoff to Community. Profile reopens the same guide
/// as a regular detail screen without changing the selected module.
class GettingStartedScreen extends StatefulWidget {
  const GettingStartedScreen({super.key, this.firstRun = false});

  final bool firstRun;

  @override
  State<GettingStartedScreen> createState() => _GettingStartedScreenState();
}

class _GettingStartedScreenState extends State<GettingStartedScreen> {
  String? _open = 'Community';

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final user = state.me;
    final role = user.role;
    final hasPhoto = user.avatarUrl != null || user.avatarBytes != null;
    final driver = role == PlatformRole.member || role == PlatformRole.guest;
    final text = Theme.of(context).textTheme;
    final tips = [
      (
        'community',
        'Community',
        switch (role) {
          PlatformRole.member => 'Find a group in Discover. After joining, open Chats if the group has chat enabled.',
          PlatformRole.guest => 'Open Discover to join an open group. Browse Forums and Petitions to see what EV owners are discussing.',
          _ =>
            'Browse groups in Discover, read Forums and see upcoming Events.',
        },
      ),
      (
        'route',
        'Route',
        'Search for a destination or choose Plan trip. Check the distance and charging stops before you leave.',
      ),
      if (driver) ...[
        (
          'store',
          'Marketplace',
          'Choose a service category, then open a provider to see its details and reviews.',
        ),
        (
          'chart',
          'Analytics',
          'Check station reports. After adding your EV, select My connector to see matching stations.',
        ),
      ],
      if (role == PlatformRole.provider) ...[
        (
          'store',
          'Listings',
          'Manage your shop details and check feedback on your listings.',
        ),
        (
          'wrench',
          'Services',
          'Choose a category to explore local EV services.',
        ),
      ],
      if (role == PlatformRole.admin)
        (
          'home',
          'Home',
          'Read the latest EV news and open a story for details.',
        ),
    ];

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.firstRun) ...[
          Text(
            'Welcome, ${user.name.trim().split(' ').first}!',
            style: text.headlineMedium,
          ),
          const SizedBox(height: 6),
          Text(
            'Set up now or revisit Getting started from your profile.',
            style: text.bodyMedium?.copyWith(color: AppColors.inkSoft),
          ),
          const SizedBox(height: 18),
        ],
        FadeIn(
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [
                _GuideRow(
                  icon: 'profile',
                  title: 'Edit profile',
                  completed: user.region.trim().isNotEmpty || hasPhoto,
                  detail: user.region.trim().isNotEmpty
                      ? user.region
                      : hasPhoto
                      ? 'Profile photo added'
                      : 'Add your city or photo',
                  onTap: () => pushScreen(context, const EditProfileScreen()),
                ),
                if (driver) ...[
                  const Divider(height: 1),
                  _GuideRow(
                    icon: 'car',
                    title: 'My EV',
                    completed: user.vehicle != null,
                    detail: user.vehicle?.name ?? 'Match chargers to your EV',
                    onTap: () => pushScreen(context, const VehicleScreen()),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        Text('Explore EVyahe', style: text.titleMedium),
        const SizedBox(height: 10),
        FadeIn(
          index: 1,
          child: AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Column(
              children: [
                for (final (icon, title, detail) in tips) ...[
                  if (title != tips.first.$2) const Divider(height: 1),
                  _GuideRow(
                    key: ValueKey(title),
                    icon: icon,
                    title: title,
                    detail: detail,
                    expanded: _open == title,
                    onTap: () =>
                        setState(() => _open = _open == title ? null : title),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        AppButton(
          label: 'Try the demos',
          kind: AppButtonKind.ghost,
          onTap: () => pushScreen(context, const WelcomeScreen(replay: true)),
        ),
      ],
    );

    if (!widget.firstRun) {
      return DetailScaffold(
        title: 'Getting started',
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 540),
              child: content,
            ),
          ),
        ],
      );
    }
    return Scaffold(
      body: AppBackdrop(
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 580),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 10, 4),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: BrandLogo(size: 21),
                            ),
                          ),
                        ),
                        AppButton(
                          label: 'Skip',
                          kind: AppButtonKind.ghost,
                          onTap: state.finishGettingStarted,
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                      child: content,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                    child: AppButton(
                      label: 'Open Community',
                      expand: true,
                      fitLabel: true,
                      onTap: state.finishGettingStarted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _GuideRow extends StatelessWidget {
  const _GuideRow({
    super.key,
    required this.icon,
    required this.title,
    required this.detail,
    required this.onTap,
    this.expanded,
    this.completed = false,
  });

  final String icon;
  final String title;
  final String detail;
  final VoidCallback onTap;
  final bool? expanded;
  final bool completed;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      expanded: expanded,
      child: Pressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AppValueTransition(
                value: completed,
                child: Semantics(
                  label: completed ? 'Set up' : null,
                  child: AppIcon(
                    completed ? 'check' : icon,
                    size: 21,
                    color: completed || expanded == true
                        ? AppColors.tealDeep
                        : AppColors.ink,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: text.titleSmall),
                    AppReveal(
                      expanded: expanded ?? true,
                      builder: (_) => Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Text(
                          detail,
                          style: text.bodyMedium?.copyWith(
                            color: AppColors.inkSoft,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              AnimatedRotation(
                turns: expanded == true ? 0.25 : 0,
                duration: AppMotion.of(context, AppMotion.fast),
                curve: AppMotion.move,
                child: const AppIcon(
                  'chevron',
                  size: 18,
                  color: AppColors.inkSoft,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
