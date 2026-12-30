import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../admin/admin_screen.dart';
import '../auth/getting_started_screen.dart';
import '../home/notifications_screen.dart';
import '../shared/shared_widgets.dart';
import 'profile_settings_screens.dart';

/// Profile: who the user is, then everything they can customize, grouped
/// into a short menu. Each row opens its own screen.
class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, this.onBack});

  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final me = state.me;
    final text = Theme.of(context).textTheme;
    final showMemberTools =
        me.role == PlatformRole.member || me.role == PlatformRole.guest;
    final steps = state.profileSteps;

    return TabPage(
      title: 'Profile',
      onBack: onBack,
      actions: [
        IconSquare(
          icon: 'notifications',
          label: 'Notifications',
          dot: state.unreadCount > 0,
          onTap: () => pushScreen(context, const NotificationsScreen()),
        ),
      ],
      children: [
        AppCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Identity(user: me, email: state.accountEmail),
              AppAnimatedSize(
                child: steps.isEmpty
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Divider(height: 1),
                            const SizedBox(height: 12),
                            const Text(
                              'Finish your profile',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 3),
                            Text(steps.join(' · '), style: text.bodySmall),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _MenuGroup(
          rows: [
            _MenuRow(
              icon: 'edit',
              title: 'Edit profile',
              onTap: () => pushScreen(context, const EditProfileScreen()),
            ),
            if (state.isAdmin)
              _MenuRow(
                icon: 'shield',
                title: 'Admin tools',
                onTap: () {
                  if (state.isAdmin) pushScreen(context, const AdminScreen());
                },
              ),
            if (showMemberTools)
              _MenuRow(
                icon: 'car',
                title: 'My EV',
                detail: me.vehicle == null
                    ? 'Add a vehicle'
                    : '${me.vehicle!.name} · ${me.chargeToPct}% target · ${me.reservePct}% reserve',
                onTap: () => pushScreen(context, const VehicleScreen()),
              ),
            if (showMemberTools)
              _MenuRow(
                icon: 'community',
                title: 'Communities and activity',
                detail:
                    '${plural(state.myGroups.length, 'group')} · ${plural(state.myDiscussions.length + state.myReplyCount, 'post')}',
                onTap: () => pushScreen(context, const MyActivityScreen()),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _MenuGroup(
          rows: [
            _MenuRow(
              icon: 'notifications',
              title: 'Notification settings',
              detail: _summary({
                'Community': me.notifyCommunity,
                'Events': me.notifyEvents,
                'Polls': me.notifyPolls,
              }),
              onTap: () =>
                  pushScreen(context, const NotificationSettingsScreen()),
            ),
            _MenuRow(
              icon: 'lock',
              title: 'Privacy',
              onTap: () => pushScreen(context, const PrivacyScreen()),
            ),
            _MenuRow(
              icon: 'shield',
              title: 'Password and security',
              onTap: () => pushScreen(context, const ChangePasswordScreen()),
            ),
            _MenuRow(
              icon: 'info',
              title: 'Getting started',
              onTap: () => pushScreen(context, const GettingStartedScreen()),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _MenuGroup(
          rows: [
            if (!state.isRemote)
              _MenuRow(
                icon: 'profile',
                title: 'Switch sample account',
                onTap: () => _switchAccount(context),
              ),
            _MenuRow(
              icon: 'logout',
              title: 'Sign out',
              danger: true,
              onTap: () async {
                final ok = await confirmAction(
                  context,
                  title: 'Sign out?',
                  message: 'You can sign back in at any time.',
                  confirmLabel: 'Sign out',
                );
                if (ok) state.signOut();
              },
            ),
          ],
        ),
      ],
    );
  }

  /// "All on", "All off", or the kinds that are on.
  static String _summary(Map<String, bool> kinds) {
    final on = [
      for (final e in kinds.entries)
        if (e.value) e.key,
    ];
    if (on.length == kinds.length) return 'All on';
    if (on.isEmpty) return 'All off';
    return '${on.join(', ')} on';
  }

  Future<void> _switchAccount(BuildContext context) async {
    final state = context.read<AppState>();
    final picked = await pickOption<AppUser>(
      context,
      title: 'Switch sample account',
      options: state.demoAccounts,
      label: (u) => u.name,
      subtitle: (u) =>
          u.role == PlatformRole.member &&
              state.communities.any(
                (c) => !c.isTribe && c.members[u.id] == GroupRole.leader,
              )
          ? 'Community leader'
          : u.role.label,
      selected: state.me,
    );
    if (picked != null) state.signIn(picked);
  }
}

class _Identity extends StatelessWidget {
  const _Identity({required this.user, required this.email});

  final AppUser user;
  final String? email;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final handle = user.username?.trim() ?? '';
    final details = [
      if (handle.isNotEmpty) '@$handle',
      if (user.region.trim().isNotEmpty) user.region.trim(),
    ].join(' · ');
    final photo = Builder(
      builder: (anchor) => Pressable(
        onTap: () => changePhoto(anchor),
        label: 'Change profile photo',
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ProfileAvatar(user: user, size: 70),
            Positioned(
              right: -2,
              bottom: -2,
              child: Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.line),
                ),
                child: const AppIcon('camera', size: 14),
              ),
            ),
          ],
        ),
      ),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < 260 ||
            MediaQuery.textScalerOf(context).scale(14) > 19;
        final align = stacked ? TextAlign.center : TextAlign.start;
        final info = Column(
          crossAxisAlignment: stacked
              ? CrossAxisAlignment.center
              : CrossAxisAlignment.start,
          children: [
            Text(user.name, textAlign: align, style: text.titleLarge),
            if (email case final address?) ...[
              const SizedBox(height: 4),
              Text(
                address,
                textAlign: align,
                style: text.bodyMedium?.copyWith(color: AppColors.inkSoft),
              ),
            ],
            if (details.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(details, textAlign: align, style: text.bodySmall),
            ],
          ],
        );
        if (stacked) {
          return Column(children: [photo, const SizedBox(height: 12), info]);
        }
        return Row(
          children: [
            photo,
            const SizedBox(width: 16),
            Expanded(child: info),
          ],
        );
      },
    );
  }
}

/// A group of menu rows on one glass card, separated by hairlines.
class _MenuGroup extends StatelessWidget {
  const _MenuGroup({required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        children: [
          for (final (i, row) in rows.indexed) ...[
            if (i > 0) const Divider(),
            row,
          ],
        ],
      ),
    );
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.detail,
    this.danger = false,
  });

  final String icon;
  final String title;
  final String? detail;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.danger : AppColors.ink;
    return Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            AppIcon(
              icon,
              size: 20,
              color: danger ? AppColors.danger : AppColors.inkSoft,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                  if (detail != null) ...[
                    const SizedBox(height: 3),
                    Text(detail!, style: Theme.of(context).textTheme.bodySmall),
                  ],
                ],
              ),
            ),
            if (!danger) ...[
              const SizedBox(width: 10),
              const AppIcon('chevron', size: 16, color: AppColors.inkFaint),
            ],
          ],
        ),
      ),
    );
  }
}
