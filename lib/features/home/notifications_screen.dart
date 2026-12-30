import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/group_chat.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../chat/group_chat_screen.dart';
import '../chat/live_chat_state.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends LiveChatState<NotificationsScreen> {
  late final List<AppNotification> _items;
  late final Set<AppNotification> _unread;
  late final String? _viewer;
  List<GroupChatAlert>? _alerts;
  bool _acknowledged = false;

  @override
  void initState() {
    super.initState();
    final state = context.read<AppState>();
    _viewer = state.currentUser?.id;
    _items = state.myNotifications;
    _unread = _items.where((n) => !n.read).toSet();
  }

  @override
  void clearPrivateData() => _alerts = null;

  @override
  Future<void> fetch({
    required bool full,
    required bool Function() current,
  }) async {
    // A push can be interrupted before the first visible frame. Recheck on
    // return, independently of chat availability and the chat read cursor.
    if (!_acknowledged && _unread.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!current() || _acknowledged || app.currentUser?.id != _viewer) {
          return;
        }
        _acknowledged = true;
        app.markNotificationsRead();
      });
    }
    final alerts = await chats.alerts();
    if (current() && app.currentUser?.id == _viewer) _alerts = alerts;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (_viewer != state.currentUser?.id) return const SizedBox.shrink();
    final visible = (_alerts ?? const <GroupChatAlert>[]).where(
      chats.canShowAlert,
    );
    return DetailScaffold(
      title: 'Notifications',
      children: [
        if (chats.alertsEnabled && (failed || offline)) retry,
        if (_alerts == null && !failed && chats.alertsEnabled)
          const AppLoadingIndicator(label: 'Checking chats…'),
        for (final alert in visible)
          Padding(
            key: ValueKey(alert.communityId),
            padding: const EdgeInsets.only(bottom: 10),
            child: AppCard(
              color: AppColors.cyanMist,
              onTap: () {
                if (chats.canShowAlert(alert)) {
                  pushScreen(
                    context,
                    GroupChatScreen(communityId: alert.communityId),
                  );
                }
              },
              child: Row(
                children: [
                  const AppIcon('chat', size: 18, color: AppColors.tealDeep),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          state.communityById(alert.communityId)!.name,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        Text(
                          alert.unreadCount == 1
                              ? '1 unread message'
                              : '${alert.unreadCount} unread messages',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_items.isEmpty &&
            visible.isEmpty &&
            (_alerts != null || !chats.alertsEnabled))
          const EmptyState(
            icon: 'notifications',
            title: 'Nothing new',
            message: 'Announcements, approvals and event updates appear here.',
          ),
        for (final (i, n) in _items.indexed)
          FadeIn.list(
            key: ObjectKey(n),
            index: i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                color: _unread.contains(n)
                    ? AppColors.cyanMist
                    : AppColors.white,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: AppIcon(
                        'notifications',
                        size: 18,
                        color: _unread.contains(n)
                            ? AppColors.tealDeep
                            : AppColors.inkFaint,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  n.title,
                                  style: Theme.of(context).textTheme.titleSmall,
                                ),
                              ),
                              if (_unread.contains(n))
                                const Tag('New', tone: Tone.teal),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(n.body),
                          const SizedBox(height: 4),
                          Text(
                            timeAgo(n.at),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
