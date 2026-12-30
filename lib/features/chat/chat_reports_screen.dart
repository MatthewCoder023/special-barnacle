import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/group_chat.dart';
import '../../data/models.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import 'chat_photo.dart';
import 'live_chat_state.dart';

Future<bool> confirmChatRemoval(BuildContext context) => confirmAction(
  context,
  title: 'Remove message?',
  message: 'This removes the message for everyone in this chat.',
  confirmLabel: 'Remove',
  danger: true,
);

/// Reports never enter the shared directory or the general moderation feed.
/// Bind this route to the original reviewer and membership, even on rejoin.
class ChatReportsScreen extends StatefulWidget {
  const ChatReportsScreen({super.key, required this.communityId});
  final String communityId;

  @override
  State<ChatReportsScreen> createState() => _ChatReportsScreenState();
}

class _ChatReportsScreenState extends LiveChatState<ChatReportsScreen> {
  @override
  String get roomId => widget.communityId;
  late final String? _viewer;
  late final DateTime? _joined;
  List<GroupChatReport>? _page;
  int? _before;
  bool _busy = false;
  bool _revoked = false;

  @override
  void initState() {
    super.initState();
    _viewer = app.currentUser?.id;
    _joined = app.communityById(roomId)?.joinedAt[_viewer];
  }

  Community? get _group {
    final group = app.communityById(roomId);
    if (_revoked ||
        group == null ||
        _viewer != app.currentUser?.id ||
        _joined != group.joinedAt[_viewer] ||
        !chats.canModerate(group)) {
      return null;
    }
    return group;
  }

  @override
  void clearPrivateData() {
    _page = null;
    _before = null;
  }

  @override
  Future<void> fetch({
    required bool full,
    required bool Function() current,
  }) async {
    // Ordinary traffic doesn't change the queue. Redaction and access
    // signals, reconnects and explicit refreshes do require a fresh page.
    if (!full) return;
    final group = _group;
    final cursor = _before;
    setState(() => _page = null);
    if (group == null) return;
    if (!await chats.verifyAccess(group)) {
      if (current()) {
        setState(() => _revoked = true);
        await app.refresh();
      }
      return;
    }
    if (!current() || _group == null) return;
    final rows = await chats.reports(group, beforeId: cursor);
    if (current() && cursor == _before && _group != null) _page = rows;
  }

  void _load([int? cursor]) {
    _before = cursor;
    reload(full: true);
  }

  Future<void> _decide(GroupChatReport report, {required bool remove}) async {
    if (_busy) return;
    final confirmed = remove
        ? await confirmChatRemoval(context)
        : await confirmAction(
            context,
            title: 'Dismiss report?',
            message: 'The message will stay in this chat.',
            confirmLabel: 'Dismiss',
          );
    if (!mounted || !confirmed || _busy) return;
    final group = _group;
    if (group == null) return;
    setState(() => _busy = true);
    try {
      if (remove) {
        await chats.removeMessage(
          group,
          report.message.id,
          original: report.message,
        );
      } else {
        await chats.dismissReport(group, report.id);
      }
      if (mounted) {
        showToast(context, remove ? 'Message removed.' : 'Report dismissed.');
      }
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        reload(full: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AppState>();
    final rows = _page;
    final available = _group != null;
    final more = rows?.length == GroupChatReport.pageSize;
    return DetailScaffold(
      title: 'Reported messages',
      actions: [
        if (available)
          TextButton(
            onPressed: _busy ? null : () => _load(),
            child: Text(_before == null ? 'Refresh' : 'Latest'),
          ),
      ],
      rows: !available || rows == null
          ? null
          : SliverChildBuilderDelegate((context, index) {
              if (index == rows.length) {
                return TextButton(
                  onPressed: () => _load(rows.last.id),
                  child: const Text('Older reports'),
                );
              }
              final report = rows[index];
              final message = report.message;
              return Padding(
                key: ValueKey(report.id),
                padding: const EdgeInsets.only(bottom: 12),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        report.reason,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${app.userName(message.senderId)} · ${timeAgo(message.createdAt)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (message.imagePath != null)
                        ChatPhoto(message: message),
                      if (message.imagePath == null || message.body != 'Photo')
                        Text(message.body!),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          AppButton(
                            label: 'Dismiss report',
                            small: true,
                            kind: AppButtonKind.soft,
                            onTap: _busy
                                ? null
                                : () => _decide(report, remove: false),
                          ),
                          AppButton(
                            label: 'Remove message',
                            small: true,
                            kind: AppButtonKind.danger,
                            onTap: _busy
                                ? null
                                : () => _decide(report, remove: true),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }, childCount: rows.length + (more ? 1 : 0)),
      children: [
        if (!available)
          const EmptyState(
            icon: 'lock',
            title: 'Review unavailable',
            message: 'Check your group role and chat access.',
          )
        else ...[
          if (failed || offline) retry,
          if (rows == null && !failed)
            const AppLoadingIndicator(label: 'Checking reports…'),
          if (rows != null && rows.isEmpty)
            EmptyState(
              icon: 'flag',
              title: _before == null ? 'No open reports' : 'No older reports',
            ),
        ],
      ],
    );
  }
}
