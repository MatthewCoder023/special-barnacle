import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/group_chat.dart';
import '../../data/models.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import '../shared/shared_widgets.dart';
import '../shell/module_shortcuts.dart';
import 'group_chat_screen.dart';
import 'live_chat_state.dart';

/// A Community section. The shell keeps Community mounted when hidden,
/// but only a visible member inbox needs private previews and a channel.
class GroupChatsScreen extends StatelessWidget {
  const GroupChatsScreen({super.key, this.tabs, this.onDiscover});
  final Widget? tabs;
  final VoidCallback? onDiscover;

  @override
  Widget build(BuildContext context) {
    if (!TickerMode.valuesOf(context).enabled) return const SizedBox.shrink();
    final app = context.watch<AppState>();
    if (!app.canParticipate) return const SizedBox.shrink();
    return _Inbox(key: ValueKey(app.me.id), tabs: tabs, onDiscover: onDiscover);
  }
}

class _Inbox extends StatefulWidget {
  const _Inbox({super.key, this.tabs, this.onDiscover});
  final Widget? tabs;
  final VoidCallback? onDiscover;

  @override
  State<_Inbox> createState() => _InboxState();
}

class _InboxState extends LiveChatState<_Inbox> {
  List<GroupChatSummary>? _rows;
  final _muting = <String>{};
  // A refresh replaces the directory. Don't reuse previews from a prior
  // membership while the fresh summaries are in flight.
  final _joined = <String, DateTime>{};
  List<(String, DateTime?)>? _memberships;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = context.watch<AppState>();
    final next = [
      for (final group in state.myGroups)
        if (chats.canAccess(group)) (group.id, group.joinedAt[state.me.id]),
    ];
    if (_memberships != null && !listEquals(_memberships, next)) {
      reload(full: true);
    }
    _memberships = next;
  }

  @override
  void clearPrivateData() {
    _rows = null;
    _joined.clear();
  }

  @override
  Future<void> fetch({
    required bool full,
    required bool Function() current,
  }) async {
    final rows = await chats.inbox(reconcile: full);
    if (!current()) return;
    _rows = rows;
    _joined.clear();
    for (final row in rows) {
      final joined = app.communityById(row.communityId)?.joinedAt[app.me.id];
      if (joined != null) _joined[row.communityId] = joined;
    }
  }

  Future<void> _mute(Community group, bool muted) async {
    if (!_muting.add(group.id)) return;
    setState(() {});
    try {
      await chats.setMuted(group, muted);
      if (mounted) await reload();
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    } finally {
      if (mounted) setState(() => _muting.remove(group.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = [
      for (final row in _rows ?? const <GroupChatSummary>[])
        if (app.communityById(row.communityId) case final group?)
          if (chats.canAccess(group) &&
              _joined[group.id] == group.joinedAt[app.me.id])
            (row, group),
    ];
    final positions = {
      for (final (index, row) in rows.indexed) row.$2.id: index,
    };
    return TabPage(
      title: widget.tabs == null ? 'Group chats' : 'Community',
      actions: moduleShortcuts(context, community: true),
      onRefresh: () => reload(full: true),
      rows: SliverChildBuilderDelegate(
        (context, index) {
          final (row, group) = rows[index];
          final latest = row.latestMessage;
          final author = latest == null
              ? ''
              : latest.senderId == app.me.id
              ? 'You'
              : app.userName(latest.senderId);
          final text = Theme.of(context).textTheme;
          return Padding(
            key: ValueKey(group.id),
            padding: const EdgeInsets.only(bottom: 10),
            child: AppCard(
              onTap: () =>
                  pushScreen(context, GroupChatScreen(communityId: group.id)),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          group.name,
                          style: row.unreadCount > 0 && !row.muted
                              ? text.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                )
                              : text.titleMedium,
                        ),
                        const SizedBox(height: 5),
                        if (latest?.imageId != null && latest?.body != 'Photo')
                          const Tag(
                            'Photo',
                            icon: 'camera',
                            tone: Tone.neutral,
                          ),
                        Text(
                          latest == null
                              ? 'No messages yet'
                              : '$author: ${latest.body}',
                          style: text.bodyMedium?.copyWith(
                            color: AppColors.inkSoft,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (latest != null || row.muted) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              AppValueTransition(
                                value: (row.unreadCount, row.muted),
                                duration: AppMotion.fast,
                                child: row.unreadCount == 0
                                    ? const SizedBox.shrink()
                                    : Tag(
                                        '${row.unreadCount} unread',
                                        tone: row.muted
                                            ? Tone.neutral
                                            : Tone.teal,
                                      ),
                              ),
                              if (row.muted)
                                const Tag('Muted', tone: Tone.neutral),
                              if (latest != null)
                                Text(
                                  timeAgo(latest.createdAt, now: app.now),
                                  style: text.bodySmall,
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (!_muting.contains(group.id))
                    MenuButton<bool>(
                      label: 'Chat options for ${group.name}',
                      items: [
                        AppMenuItem(
                          !row.muted,
                          row.muted ? 'Unmute chat' : 'Mute chat',
                          icon: 'notifications',
                        ),
                      ],
                      onSelected: (value) => _mute(group, value),
                    ),
                ],
              ),
            ),
          );
        },
        childCount: rows.length,
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? positions[key.value] : null,
      ),
      children: [
        if (widget.tabs case final tabs?) ...[tabs, const SizedBox(height: 14)],
        if (failed || offline) retry,
        if (_rows == null && !failed)
          const Center(
            child: AppLoadingIndicator(label: 'Loading chats…', stacked: true),
          )
        else if (rows.isEmpty && !failed) ...[
          const EmptyState(
            icon: 'chat',
            title: 'No group chats yet',
            message:
                'Join an EV group with chat enabled to start a conversation.',
          ),
          if (widget.onDiscover != null)
            AppButton(label: 'Discover EV groups', onTap: widget.onDiscover),
        ],
      ],
    );
  }
}
