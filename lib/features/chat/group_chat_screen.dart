import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../data/group_chat.dart';
import '../../data/models.dart';
import '../../data/petition.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import '../community/community_detail_screen.dart';
import '../petitions/public_petition_screen.dart';
import 'chat_photo.dart';
import 'chat_reports_screen.dart';
import 'live_chat_state.dart';

/// Bind a pushed page to the original account and admission. Rejoining must
/// never revive a conversation or draft from an earlier membership.
class GroupChatScreen extends StatefulWidget {
  const GroupChatScreen({
    super.key,
    required this.communityId,
    this.pickPhoto = pickChatPhoto,
  });
  final String communityId;
  final Future<Uint8List?> Function() pickPhoto;

  @override
  State<GroupChatScreen> createState() => _GroupChatScreenState();
}

class _GroupChatScreenState extends State<GroupChatScreen> {
  late final String? _viewer;
  DateTime? _joined;

  @override
  void initState() {
    super.initState();
    _viewer = context.read<AppState>().currentUser?.id;
  }

  @override
  void didUpdateWidget(GroupChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.communityId != widget.communityId) _joined = null;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final group = app.communityById(widget.communityId);
    // An open join immediately starts a directory reload. Wait for the
    // server's admission timestamp before binding the first session.
    if (_joined == null && app.loading && _viewer == app.currentUser?.id) {
      return const DetailScaffold(
        title: 'Group chat',
        children: [AppLoadingIndicator(label: 'Checking membership…')],
      );
    }
    _joined ??= group?.joinedAt[_viewer];
    if (group == null ||
        !app.groupChats.canAccess(group) ||
        _viewer != app.currentUser?.id ||
        _joined != group.joinedAt[_viewer]) {
      return const _Unavailable();
    }
    return _Thread(
      key: ValueKey(group.id),
      group: group,
      pickPhoto: widget.pickPhoto,
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable();

  @override
  Widget build(BuildContext context) => const DetailScaffold(
    title: 'Group chat',
    children: [
      EmptyState(
        icon: 'lock',
        title: 'Chat unavailable',
        message: 'Check your group membership and chat settings.',
      ),
    ],
  );
}

class _Thread extends StatefulWidget {
  const _Thread({super.key, required this.group, required this.pickPhoto});
  final Community group;
  final Future<Uint8List?> Function() pickPhoto;

  @override
  State<_Thread> createState() => _ThreadState();
}

class _ThreadState extends LiveChatState<_Thread> {
  final _scroll = ScrollController();
  final _draft = TextEditingController();
  final _messages = <GroupChatMessage>[];
  bool _loaded = false;
  bool _more = false;
  bool _older = false;
  bool _sending = false;
  bool _uploadingPhoto = false;
  int? _confirmedPhoto;
  PhotoConfirmationPending? _pendingPhoto;
  bool _picking = false;
  Uint8List? _photo;
  int? _arrival;
  bool _revoked = false;
  bool _newMessages = false;
  String? _sendError;
  int _readThrough = 0;
  bool _reading = false;
  int _version = 0;

  @override
  String get roomId => widget.group.id;
  bool get _atEnd =>
      _scroll.hasClients &&
      _scroll.position.hasViewportDimension &&
      _scroll.position.viewportDimension > 0 &&
      _scroll.offset <= 8;

  // History pages and live messages share the same newest-first id order.
  // A late send acknowledgement can belong behind a newer arrival.
  int _slot(int id) {
    var low = 0;
    var high = _messages.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_messages[mid].id > id) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  int? _indexOf(int id) {
    final index = _slot(id);
    return index < _messages.length && _messages[index].id == id ? index : null;
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _draft.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void clearPrivateData() {
    _version++;
    _messages.clear();
    _arrival = null;
    _photo = null;
    _confirmedPhoto = null;
    _pendingPhoto = null;
    _sendError = null;
    _loaded = _more = _newMessages = false;
  }

  @override
  Future<void> fetch({
    required bool full,
    required bool Function() current,
  }) async {
    final group = app.communityById(roomId);
    if (group == null || !chats.canAccess(group) || _revoked) return;
    // Avoid shifting the reader's position when a message arrives. Fetch
    // the latest page on return. Moderation and access changes still run.
    if (!full && _messages.isNotEmpty && _scroll.hasClients && !_atEnd) {
      _newMessages = true;
      return;
    }
    if (full || !_loaded) {
      final allowed = await chats.verifyAccess(group);
      if (!current()) return;
      if (!allowed) {
        clearPrivateData();
        _draft.clear();
        _revoked = true;
        unawaited(app.refresh());
        return;
      }
    }
    final version = _version;
    // New messages normally cost one page. After a gap or moderation change,
    // re-read the loaded window so older redacted text cannot linger.
    final fresh = <GroupChatMessage>[];
    final previous = _messages.firstOrNull?.id;
    bool more;
    do {
      final page = await chats.history(group, beforeId: fresh.lastOrNull?.id);
      if (!current() || _revoked) return;
      if (version != _version) {
        unawaited(reload(full: full));
        return;
      }
      fresh.addAll(page);
      more = page.length == GroupChatMessage.pageSize;
      if (!full &&
          previous != null &&
          fresh.isNotEmpty &&
          fresh.last.id <= previous) {
        if (more) {
          // Preserve only ids strictly older than the new page's last id.
          final start = _slot(fresh.last.id - 1);
          fresh.addAll(_messages.getRange(start, _messages.length));
          more = _more;
        }
        break;
      }
    } while (more && fresh.length < _messages.length);
    if (previous != null &&
        fresh.isNotEmpty &&
        fresh.first.id > previous &&
        !_atEnd) {
      _newMessages = true;
    }
    if (_loaded &&
        fresh.isNotEmpty &&
        (previous == null || (_atEnd && fresh.first.id > previous))) {
      _arrival = fresh.first.id;
    }
    _messages
      ..clear()
      ..addAll(fresh);
    _loaded = true;
    _more = more;
    if (!_sending) _checkHistoryForReceipt();
    _scheduleRead();
  }

  Future<void> _loadOlder() async {
    if (_older || !_more || _messages.isEmpty) return;
    setState(() => _older = true);
    final cursor = _messages.last.id;
    final version = _version;
    try {
      final page = await chats.history(widget.group, beforeId: cursor);
      if (active && version == _version && _messages.lastOrNull?.id == cursor) {
        _version++;
        _messages.addAll(page);
        _more = page.length == GroupChatMessage.pageSize;
      }
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    } finally {
      if (mounted) setState(() => _older = false);
    }
  }

  void _scheduleRead() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // FadeIn retains its own controller. Rebuilding this row after it
      // scrolls out of the cache must not replay the arrival.
      _arrival = null;
      if (active) _onScroll();
    });
  }

  void _onScroll() {
    if (!active || !_atEnd || _messages.isEmpty || _revoked) return;
    if (_newMessages) {
      setState(() => _newMessages = false);
      unawaited(reload());
      return;
    }
    if (!_reading && _messages.first.id > _readThrough) {
      unawaited(_markRead(_messages.first.id));
    }
  }

  Future<void> _markRead(int id) async {
    _reading = true;
    try {
      await chats.markRead(widget.group, id);
      _readThrough = id;
      if (active && _messages.firstOrNull?.id != id) _scheduleRead();
    } on RemoteException {
      // Keep the old cursor. The next scroll or reconnect retries the write.
    } finally {
      _reading = false;
    }
  }

  void _latest() {
    if (!_scroll.hasClients) return;
    if (AppMotion.reduced(context)) {
      _scroll.jumpTo(0);
    } else {
      _scroll.animateTo(
        0,
        duration: AppMotion.standard,
        curve: AppMotion.enter,
      );
    }
  }

  Future<void> _attach() async {
    if (_sending || _picking || !active || !_loaded) return;
    final group = widget.group;
    setState(() {
      _picking = true;
      _sendError = null;
    });
    try {
      final image = await widget.pickPhoto();
      if (!mounted || _revoked || !_loaded || !chats.canAccess(group)) return;
      if (image != null) _photo = image;
    } on RemoteException catch (error) {
      _sendError = error.message;
    } catch (_) {
      _sendError = 'Could not open the photo. Try another image.';
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _confirmSend(GroupChatMessage message) {
    _pendingPhoto = null;
    _sendError = null;
    _draft.clear();
    _confirmedPhoto = message.imageId == null ? null : message.id;
    _photo = null;
  }

  // Realtime can deliver the original send before or after the failed read.
  // Use already authorized history and leave the reader's scroll position alone.
  void _checkHistoryForReceipt() {
    final pending = _pendingPhoto;
    if (pending == null) return;
    for (final message in _messages) {
      if (pending.confirms(message, app.sessionRevision)) {
        _confirmSend(message);
        return;
      }
    }
  }

  Future<void> _send() async {
    if (_sending || _picking || !_loaded || !active) return;
    final text = _draft.text;
    if (text.trim().isEmpty && _photo == null) return;
    final group = widget.group;
    final pending = _pendingPhoto;
    setState(() {
      _sending = true;
      _uploadingPhoto = pending == null && _photo != null && app.isRemote;
      _sendError = null;
    });
    try {
      final message = pending != null
          ? await chats.checkPhoto(group, pending)
          : await chats.send(
              group,
              text,
              image: _photo,
              onPhotoUploaded: () {
                if (mounted && !_revoked) {
                  setState(() => _uploadingPhoto = false);
                }
              },
            );
      if (!mounted || _revoked || !chats.canAccess(group)) return;
      if (message == null) {
        _pendingPhoto = null;
        _sendError = 'Photo not found. You can send it again.';
        return;
      }
      _confirmSend(message);
      // The change signal may have beaten the RPC response.
      final slot = _slot(message.id);
      if (_loaded &&
          (slot == _messages.length || _messages[slot].id != message.id)) {
        _version++;
        _arrival = message.id;
        _messages.insert(slot, message);
      }
      _latest();
      _scheduleRead();
    } on RemoteException catch (e) {
      if (mounted && _loaded && !_revoked && chats.canAccess(group)) {
        if (e is PhotoConfirmationPending) {
          if (_photo == null) return;
          _pendingPhoto = e;
        }
        _sendError = e.message;
        _checkHistoryForReceipt();
      }
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          _uploadingPhoto = false;
        });
      }
    }
  }

  Future<void> _report(GroupChatMessage message) async {
    final reason = await pickOption<String>(
      context,
      title: 'Report to group leaders',
      options: [
        for (final reason in GroupChatReport.reasons)
          if (reason != 'Inappropriate image' || message.imagePath != null)
            reason,
      ],
      label: (reason) => reason,
    );
    if (!mounted || reason == null || _revoked) return;
    try {
      final sent = await chats.report(widget.group, message, reason);
      if (mounted) {
        showToast(
          context,
          sent ? 'Report sent to group leaders.' : 'Already reported.',
        );
      }
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    }
  }

  Future<void> _notifications() async {
    try {
      final muted = await chats.isMuted(widget.group);
      // A cached preference can arrive before the menu pop has rebuilt
      // LiveChatState. Check the actual route before opening the sheet.
      if (!mounted || _revoked || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final next = await pickOption<bool>(
        context,
        title: 'Chat notifications',
        options: const [false, true],
        selected: muted,
        label: (value) => value ? 'Muted' : 'Use Community settings',
        subtitle: (value) => value
            ? 'Keep unread counts in Chats only.'
            : app.me.notifyCommunity
            ? 'Show unread messages in Notifications.'
            : 'Community notifications are off in Profile.',
      );
      if (!mounted || _revoked || next == null || next == muted) return;
      await chats.setMuted(widget.group, next);
      if (mounted) showToast(context, next ? 'Chat muted.' : 'Chat unmuted.');
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    }
  }

  Future<void> _remove(GroupChatMessage message) async {
    final confirmed = await confirmChatRemoval(context);
    if (!mounted || !confirmed || _revoked) return;
    try {
      await chats.removeMessage(widget.group, message.id, original: message);
      if (!mounted) return;
      final index = _indexOf(message.id);
      if (index != null) {
        setState(() {
          _version++;
          _messages[index] = GroupChatMessage(
            id: message.id,
            communityId: roomId,
            senderId: message.senderId,
            createdAt: message.createdAt,
            body: null,
            removedAt: app.now,
          );
        });
      }
    } on RemoteException catch (e) {
      if (mounted) showToast(context, e.message, success: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_revoked) return const _Unavailable();
    final group = widget.group;
    return Scaffold(
      body: AppBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Row(
                  children: [
                    IconSquare(
                      icon: 'back',
                      label: 'Back',
                      filled: true,
                      onTap: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text(
                          group.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    MenuButton<String>(
                      label: 'Group details',
                      icon: 'info',
                      items: [
                        const AppMenuItem('About', 'Group info', icon: 'info'),
                        const AppMenuItem(
                          'Members',
                          'Members',
                          icon: 'community',
                        ),
                        const AppMenuItem(
                          'alerts',
                          'Chat notifications',
                          icon: 'notifications',
                        ),
                        if (chats.canModerate(group))
                          const AppMenuItem(
                            'reports',
                            'Reported messages',
                            icon: 'flag',
                          ),
                      ],
                      onSelected: (tab) {
                        if (tab == 'alerts') {
                          _notifications();
                          return;
                        }
                        if (tab == 'reports') {
                          pushScreen(
                            context,
                            ChatReportsScreen(communityId: group.id),
                          );
                          return;
                        }
                        pushScreen(
                          context,
                          CommunityDetailScreen(
                            communityId: group.id,
                            initialTab: tab,
                            returnToChat: true,
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              Expanded(child: LayoutBuilder(builder: _conversation)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _conversation(BuildContext context, BoxConstraints space) {
    final compact = space.maxHeight < 300;
    final disconnected = failed || offline;
    return Column(
      children: [
        if (!compact && disconnected) retry,
        Expanded(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (event) {
              // The keyboard can temporarily cover the entire history.
              // Recheck read status when the list becomes visible again.
              if (event.depth == 0 && event.metrics.viewportDimension > 0) {
                _onScroll();
              }
              return false;
            },
            child: _history(),
          ),
        ),
        // Keep the same editor mounted across keyboard and size changes.
        // Only scroll the controls if the available height is exhausted.
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: space.maxHeight),
          child: SingleChildScrollView(
            primary: false,
            reverse: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (compact && disconnected) retry,
                if (_newMessages)
                  Semantics(
                    liveRegion: true,
                    child: TextButton(
                      onPressed: _latest,
                      child: const Text('New messages'),
                    ),
                  ),
                if (_loaded) _composer(compact),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _history() {
    if (!_loaded) {
      return failed
          ? const SizedBox.shrink()
          : const Center(
              child: SingleChildScrollView(
                child: AppLoadingIndicator(
                  label: 'Loading messages…',
                  stacked: true,
                ),
              ),
            );
    }
    if (_messages.isEmpty) {
      return ListView(
        children: const [
          EmptyState(
            icon: 'chat',
            title: 'Start the conversation',
            message: 'Only members of this group can read messages.',
          ),
        ],
      );
    }
    return ListView.builder(
      controller: _scroll,
      reverse: true,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: _messages.length + (_more ? 1 : 0),
      findChildIndexCallback: (key) =>
          key is ValueKey<int> ? _indexOf(key.value) : null,
      itemBuilder: (context, index) {
        if (index == _messages.length) {
          return TextButton(
            onPressed: _older ? null : _loadOlder,
            child: Text(_older ? 'Loading…' : 'Earlier messages'),
          );
        }
        final msg = _messages[index];
        final mine = msg.senderId == app.me.id;
        return FadeIn.list(
          key: ValueKey(msg.id),
          index: msg.id == _arrival && !msg.isRemoved
              ? 0
              : AppMotion.entranceRows,
          stagger: false,
          child: _Bubble(
            message: msg,
            mine: mine,
            confirmed: mine && !msg.isRemoved && msg.id == _confirmedPhoto,
            author: mine ? 'You' : app.userName(msg.senderId),
            report: mine || msg.isRemoved ? null : () => _report(msg),
            remove: !msg.isRemoved && chats.canModerate(widget.group)
                ? () => _remove(msg)
                : null,
          ),
        );
      },
    );
  }

  Widget _composer(bool compact) {
    final image = _photo;
    final canSend = !_picking && !_sending;
    final checking = _pendingPhoto != null;
    final status = checking
        ? 'Checking photo…'
        : _uploadingPhoto
        ? 'Uploading photo…'
        : 'Sending photo…';
    void remove() => setState(() {
      _photo = null;
      _pendingPhoto = null;
      _sendError = null;
    });
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (compact && _sendError != null)
            Semantics(
              liveRegion: true,
              child: Text(
                _sendError!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppColors.danger,
                ),
              ),
            ),
          AppAnimatedSize(
            alignment: Alignment.bottomLeft,
            child: image == null || compact
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.memory(
                            image,
                            height: 68,
                            width: 88,
                            fit: BoxFit.cover,
                            semanticLabel: 'Attached photo',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: AppValueTransition(
                            value: (_sending, status),
                            alignment: Alignment.centerLeft,
                            duration: AppMotion.fast,
                            child: Text(
                              _sending ? status : 'Photo',
                              style: Theme.of(context).textTheme.labelLarge,
                            ),
                          ),
                        ),
                        IconSquare(
                          icon: 'close',
                          label: 'Remove photo',
                          onTap: canSend ? remove : null,
                        ),
                      ],
                    ),
                  ),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (image == null)
                IconSquare(
                  label: _picking ? 'Opening photos' : 'Attach photo',
                  icon: _picking ? 'clock' : 'camera',
                  onTap: canSend ? _attach : null,
                )
              else if (compact)
                Pressable(
                  label: 'Remove photo',
                  onTap: canSend ? remove : null,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Stack(
                      alignment: Alignment.topRight,
                      children: [
                        Image.memory(
                          image,
                          height: 44,
                          width: 44,
                          fit: BoxFit.cover,
                        ),
                        const ColoredBox(
                          color: AppColors.white,
                          child: AppIcon('close', size: 16),
                        ),
                      ],
                    ),
                  ),
                ),
              if (image == null || compact) const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _draft,
                  readOnly: _sending || checking,
                  minLines: 1,
                  maxLines: compact ? 1 : 3,
                  keyboardType: TextInputType.multiline,
                  onChanged: (_) {
                    if (_sendError != null) setState(() => _sendError = null);
                  },
                  decoration: InputDecoration(
                    hintText: image == null ? 'Message group' : 'Caption',
                    errorText: compact ? null : _sendError,
                    errorMaxLines: 2,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              if (_sending)
                Semantics(
                  liveRegion: true,
                  label: image == null ? 'Sending message' : status,
                  child: SizedBox.square(
                    dimension: 44,
                    child: Center(
                      child: AppValueTransition(
                        value: _uploadingPhoto,
                        duration: AppMotion.fast,
                        child: _uploadingPhoto && !AppMotion.reduced(context)
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.cyanDeep,
                                ),
                              )
                            : const AppIcon('clock', color: AppColors.cyanDeep),
                      ),
                    ),
                  ),
                )
              else
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _draft,
                  builder: (_, value, _) => IconSquare(
                    icon: 'arrow',
                    label: checking ? 'Check photo status' : 'Send message',
                    filled:
                        canSend &&
                        (image != null || value.text.trim().isNotEmpty),
                    onTap:
                        canSend &&
                            (image != null || value.text.trim().isNotEmpty)
                        ? _send
                        : null,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.mine,
    required this.confirmed,
    required this.author,
    required this.report,
    required this.remove,
  });
  final GroupChatMessage message;
  final bool mine;
  final bool confirmed;
  final String author;
  final VoidCallback? report;
  final VoidCallback? remove;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final date = message.createdAt.toLocal();
    final publication = message.isRemoved || message.imagePath != null
        ? null
        : PublicPetition.referenceId(message.body);
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * .8,
        ),
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: mine ? AppColors.cyanSoft : AppColors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: mine ? AppColors.cyanLight : AppColors.line,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    author,
                    style: text.labelLarge?.copyWith(color: AppColors.cyanDeep),
                  ),
                ),
                if (remove != null || report != null)
                  MenuButton<bool>(
                    label: remove != null
                        ? 'Message options'
                        : 'Report message',
                    items: [
                      if (report != null)
                        const AppMenuItem(
                          false,
                          'Report message',
                          icon: 'flag',
                        ),
                      if (remove != null)
                        const AppMenuItem(true, 'Remove message', danger: true),
                    ],
                    onSelected: (delete) =>
                        delete ? remove?.call() : report?.call(),
                  ),
              ],
            ),
            if (message.imagePath != null)
              ChatPhoto(key: ValueKey(message.imagePath), message: message),
            if (message.imagePath == null || message.body != 'Photo')
              Text(
                message.body ?? 'Message removed',
                style: message.isRemoved ? text.bodySmall : text.bodyLarge,
              ),
            if (publication != null)
              AppButton(
                label: 'View petition',
                kind: AppButtonKind.ghost,
                small: true,
                onTap: () =>
                    pushScreen(context, PublicPetitionScreen(id: publication)),
              ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${fmtDate(date)} · ${fmtTime(date)}',
                  style: text.bodySmall,
                ),
                if (confirmed)
                  Semantics(
                    liveRegion: true,
                    label: 'Photo sent',
                    child: const AppIcon(
                      'check',
                      size: 14,
                      color: AppColors.tealDeep,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
