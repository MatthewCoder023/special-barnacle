import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/widgets/basics.dart';
import '../../data/group_chat.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';

/// Only a visible chat surface needs a channel. Subscribe before fetching,
/// then catch up at every successful join to close the HTTP/socket race.
abstract class LiveChatState<T extends StatefulWidget> extends State<T>
    with WidgetsBindingObserver {
  late final app = context.read<AppState>();
  late final chats = app.groupChats;
  String? get roomId => null;
  StreamSubscription<GroupChatChange>? _subscription;
  late bool _resumed;
  bool _visible = false;
  bool _running = false;
  bool _queued = false;
  bool _full = false;
  bool _access = false;
  int _generation = 0;
  bool offline = false;
  bool failed = false;
  bool get active => mounted && _resumed && _visible;

  @override
  void initState() {
    super.initState();
    // A route can mount after the app has already lost the foreground.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _resumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    if (_visible != visible) {
      _visible = visible;
      _connect();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _resumed) return;
    _resumed = resumed;
    _connect();
  }

  void _disconnect() {
    _generation++;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void _connect() {
    _disconnect();
    if (!active) return;
    _subscription = chats.watch(communityId: roomId).listen(_event);
    reload(full: true);
  }

  void _event(GroupChatChange change) {
    if (!active) return;
    if (change == GroupChatChange.offline) {
      setState(() => offline = true);
      return;
    }
    if (change == GroupChatChange.connected && offline) {
      setState(() => offline = false);
    }
    if (change == GroupChatChange.access) {
      _generation++;
      _access = true;
      setState(clearPrivateData);
    }
    reload(full: change != GroupChatChange.message);
  }

  void clearPrivateData();
  Future<void> fetch({required bool full, required bool Function() current});

  /// Coalesce bursts while a page is loading. A pending access change or
  /// moderation refresh always takes precedence over a new-message signal.
  Future<void> reload({bool full = false}) async {
    if (!active) return;
    _queued = true;
    _full |= full;
    if (_running) return;
    _running = true;
    try {
      while (active && _queued) {
        final generation = _generation;
        bool current() => active && generation == _generation;
        final refreshAccess = _access;
        final refreshAll = _full;
        _queued = _full = _access = false;
        try {
          if (refreshAccess) await app.refresh();
          if (!current()) continue;
          await fetch(full: refreshAll, current: current);
          if (current()) setState(() => failed = false);
        } on RemoteException {
          if (current()) setState(() => failed = true);
        }
      }
    } finally {
      _running = false;
    }
  }

  Widget get retry => Semantics(
    liveRegion: true,
    child: TextButton.icon(
      onPressed: _connect,
      icon: const AppIcon('alert', size: 18, color: AppColors.cyanDeep),
      label: Text(
        failed ? 'Couldn’t load chats. Retry' : 'Live updates paused. Retry',
      ),
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disconnect();
    super.dispose();
  }
}
