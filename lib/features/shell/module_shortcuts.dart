import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_motion.dart';
import '../../core/widgets/basics.dart';
import '../../state/app_state.dart';
import '../home/home_screen.dart';
import '../home/search_screen.dart';
import 'app_shell.dart';

/// Providers also open News from Community, but have a dedicated Profile tab.
List<Widget> moduleShortcuts(
  BuildContext context, {
  bool community = false,
  bool search = false,
}) {
  final consumer = AppShell.hasHeaderShortcuts(context);
  final providerNews =
      community &&
      context.watch<AppState>().isProvider &&
      context.findAncestorWidgetOfExactType<AppShell>() != null;
  if (!consumer && !providerNews) return const [];
  return [
    if (community) ...[
      IconSquare(
        icon: 'document',
        label: 'News',
        onTap: () => AppShell.goTo(context, 'News'),
      ),
      const NotificationBell(),
    ],
    if (search)
      IconSquare(
        icon: 'search',
        label: 'Search',
        onTap: () => pushScreen(context, const SearchScreen()),
      ),
    if (consumer) const ProfileShortcut(),
  ];
}

class ProfileShortcut extends StatelessWidget {
  const ProfileShortcut({super.key});

  @override
  Widget build(BuildContext context) {
    final user = context.watch<AppState>().currentUser;
    if (user == null) return const SizedBox.shrink();
    return Pressable(
      label: 'Profile',
      onTap: () => AppShell.goTo(context, 'Profile'),
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: 44,
          child: Center(
            child: Avatar(
              user.initials,
              size: 38,
              imageUrl: user.avatarUrl,
              imageBytes: user.avatarBytes,
            ),
          ),
        ),
      ),
    );
  }
}
