import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/petition.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';

class PetitionCounts extends StatelessWidget {
  const PetitionCounts({super.key, required this.item, this.announce = true});
  final PublicPetition item;
  final bool announce;
  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: announce,
    child: AppValueTransition(
      value: (item.supporters, item.endorsements),
      alignment: Alignment.centerLeft,
      child: Text(
        '${plural(item.supporters, 'supporter')} · ${plural(item.endorsements, 'group endorsement')}',
        style: Theme.of(context).textTheme.titleSmall,
      ),
    ),
  );
}

/// All entry points resolve a publication ID. A shared chat reference cannot
/// open a private review or bypass an account or group status change.
class PublicPetitionScreen extends StatefulWidget {
  const PublicPetitionScreen({super.key, required this.id, this.onChanged});
  final int id;
  final ValueChanged<PublicPetition?>? onChanged;

  @override
  State<PublicPetitionScreen> createState() => _PublicPetitionScreenState();
}

class _PublicPetitionScreenState extends State<PublicPetitionScreen>
    with WidgetsBindingObserver {
  late final Petitions _service;
  late final (int, String?) _viewer;
  PublicPetition? _item;
  // Retain a confirmed write across failed reads. Retry only reloads totals.
  String? _confirmation;
  String? _error;
  bool _busy = false;

  bool get _active =>
      mounted && _service.canBrowse && _viewer == _service.viewer;

  @override
  void initState() {
    super.initState();
    _service = context.read<AppState>().petitions;
    _viewer = _service.viewer;
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        ModalRoute.of(context)?.isCurrent == true) {
      _load();
    }
  }

  Future<void> _load() async {
    if (!_active || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final page = await _service.directory(target: widget.id);
      if (!_active) return;
      _item = page.firstOrNull;
      _confirmation = null;
      widget.onChanged?.call(_item);
    } on RemoteException catch (e) {
      if (!_active) return;
      _item = null;
      _error = e.message;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notify(String message, {bool success = true}) {
    if (_active) showToast(context, message, success: success);
  }

  Future<void> _save(
    PublicPetition p,
    PublicPetitionAction action, {
    String? groupId,
    String? outcome,
  }) async {
    if (!_active || _busy || p.closed) return;
    setState(() => _busy = true);
    try {
      await _service.respond(p, action, groupId: groupId, outcome: outcome);
      if (!_active) return;
      _confirmation = switch (action) {
        PublicPetitionAction.support => 'Support recorded',
        PublicPetitionAction.withdraw => 'Support withdrawn',
        PublicPetitionAction.endorse => 'Group endorsement recorded',
        PublicPetitionAction.revoke => 'Group endorsement withdrawn',
        PublicPetitionAction.close => 'Petition closed',
        _ => 'Saved',
      };
      _notify(_confirmation!);
    } on RemoteException catch (e) {
      _notify(e.message, success: false);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _load();
      }
    }
  }

  Future<void> _support(PublicPetition p) async {
    final yes = await confirmAction(
      context,
      title: p.supported ? 'Withdraw your support?' : 'Support this petition?',
      message: p.supported
          ? 'This removes only your personal support.'
          : 'Your name stays private. This counts as one individual supporter.',
      confirmLabel: p.supported ? 'Withdraw' : 'Support',
    );
    if (yes) {
      await _save(
        p,
        p.supported
            ? PublicPetitionAction.withdraw
            : PublicPetitionAction.support,
      );
    }
  }

  Future<void> _endorse(PublicPetition p, List<Community> groups) async {
    final group = groups.length == 1
        ? groups.single
        : await pickOption<Community>(
            context,
            title: 'Choose a group',
            options: groups,
            label: (c) => c.name,
            subtitle: (c) =>
                p.myEndorsements.contains(c.id) ? 'Endorsed' : 'Not endorsed',
          );
    if (!mounted || !_active || group == null || !_service.leads(group.id)) {
      return;
    }
    final remove = p.myEndorsements.contains(group.id);
    final yes = await confirmAction(
      context,
      title: remove ? 'Withdraw endorsement?' : 'Endorse as a group?',
      message: remove
          ? 'Remove the endorsement from ${group.name}? Personal support stays unchanged.'
          : 'Confirm the decision of ${group.name}. This adds one group endorsement. Members decide individually whether to support.',
      confirmLabel: remove ? 'Withdraw' : 'Endorse',
    );
    if (yes) {
      await _save(
        p,
        remove ? PublicPetitionAction.revoke : PublicPetitionAction.endorse,
        groupId: group.id,
      );
    }
  }

  Future<void> _close(PublicPetition p) async {
    final outcome = await showAppSheet<String>(
      context,
      title: 'Close petition',
      builder: (_) => const _OutcomeForm(),
    );
    if (!mounted ||
        !_active ||
        outcome == null ||
        !_service.leads(p.communityId)) {
      return;
    }
    final yes = await confirmAction(
      context,
      title: 'Close petition permanently?',
      message: 'The outcome will be visible to everyone in EVyahe. Support and group endorsements will be final.',
      confirmLabel: 'Close petition',
      danger: true,
    );
    if (yes) await _save(p, PublicPetitionAction.close, outcome: outcome);
  }

  Future<void> _share(PublicPetition p) async {
    final app = context.read<AppState>();
    final chats = app.myGroups.where(app.groupChats.canAccess).toList();
    final option = await pickOption<String>(
      context,
      title: 'Share petition',
      options: ['Copy summary', if (chats.isNotEmpty) 'Send to group chat'],
      label: (s) => s,
    );
    if (!mounted || !_active || option == null) return;
    if (option == 'Copy summary') {
      try {
        await Clipboard.setData(
          ClipboardData(
            text:
                '${p.reference}\n${p.groupName}\n${p.objective}\n\nFind #${p.id} in EVyahe → Community → Petitions.',
          ),
        );
        _notify('Petition summary copied');
      } on PlatformException {
        _notify('Could not copy summary.', success: false);
      }
      return;
    }
    final group = await pickOption<Community>(
      context,
      title: 'Choose a group chat',
      options: chats,
      label: (c) => c.name,
    );
    if (!mounted || !_active || group == null) return;
    final yes = await confirmAction(
      context,
      title: 'Share with ${group.name}?',
      message: p.title,
      confirmLabel: 'Send',
    );
    if (!mounted || !_active || !yes || _busy) return;
    setState(() => _busy = true);
    try {
      await app.groupChats.send(group, p.reference);
      _notify('Sent to ${group.name}');
    } on RemoteException catch (e) {
      _notify(e.message, success: false);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final p = _active ? _item : null;
    final text = Theme.of(context).textTheme;
    final groups = p == null
        ? const <Community>[]
        : _service.endorsementGroups(p);
    final write = p != null && !p.closed && state.canParticipate;
    return DetailScaffold(
      title: 'Petition',
      actions: [
        if (p != null)
          IconSquare(
            icon: 'share',
            label: 'Share petition',
            onTap: _busy ? null : () => _share(p),
          ),
      ],
      children: [
        if (!_active)
          const EmptyState(
            icon: 'lock',
            title: 'Reopen this petition after signing in',
          )
        else if (p == null) ...[
          if (_busy)
            const AppLoadingIndicator()
          else ...[
            EmptyState(
              icon: 'document',
              title:
                  _confirmation ??
                  (_error == null
                      ? 'Petition unavailable'
                      : 'Could not load petition'),
              message: _confirmation == null ? _error : 'Could not refresh this petition. Retry to load the latest details.',
            ),
            AppButton(label: 'Retry', kind: AppButtonKind.soft, onTap: _load),
          ],
        ] else ...[
          SectionHeader(
            'Petition #${p.id}',
            action: 'Refresh',
            onAction: _busy ? null : _load,
          ),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Tag(
                  p.closed ? 'Closed' : 'Published',
                  tone: p.closed ? Tone.neutral : Tone.teal,
                ),
                const SizedBox(height: 12),
                Text(p.title, style: text.titleLarge),
                const SizedBox(height: 8),
                Text(p.groupName, style: text.titleSmall),
                Text(
                  'Approved ${fmtDate(p.approvedAt)} · Published ${fmtDate(p.publishedAt)}',
                  style: text.bodySmall,
                ),
                const SizedBox(height: 16),
                PetitionCounts(item: p),
                if (p.closed) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Outcome · ${fmtDate(p.closedAt!)}',
                    style: text.titleSmall,
                  ),
                  Text(p.outcome!),
                ],
                for (final (title, body) in [
                  ('Objective', p.objective),
                  ('Background', p.background),
                  ('Supporting arguments', p.arguments),
                ])
                  if (body != null) ...[
                    const SizedBox(height: 16),
                    Text(title, style: text.titleSmall),
                    const SizedBox(height: 4),
                    Text(body),
                  ],
              ],
            ),
          ),
          if (write) ...[
            const SizedBox(height: 14),
            AppButton(
              label: p.supported ? 'Withdraw support' : 'Support petition',
              expand: true,
              kind: p.supported ? AppButtonKind.soft : AppButtonKind.primary,
              onTap: _busy ? null : () => _support(p),
            ),
            if (groups.isNotEmpty) ...[
              const SizedBox(height: 10),
              AppButton(
                label: groups.length > 1
                    ? 'Group endorsements'
                    : p.myEndorsements.contains(groups.single.id)
                    ? 'Withdraw endorsement'
                    : 'Endorse as a group',
                expand: true,
                kind: AppButtonKind.soft,
                onTap: _busy ? null : () => _endorse(p, groups),
              ),
            ],
            if (_service.leads(p.communityId))
              AppButton(
                label: 'Close petition',
                expand: true,
                kind: AppButtonKind.ghost,
                onTap: _busy ? null : () => _close(p),
              ),
          ],
          if (_busy) const AppLoadingIndicator(label: 'Updating…'),
        ],
      ],
    );
  }
}

class _OutcomeForm extends StatefulWidget {
  const _OutcomeForm();
  @override
  State<_OutcomeForm> createState() => _OutcomeFormState();
}

class _OutcomeFormState extends State<_OutcomeForm> {
  final _note = TextEditingController();
  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final note = _note.text.trim();
    return Column(
      children: [
        AppField(
          controller: _note,
          label: 'Final outcome',
          hint: 'What changed?',
          maxLines: 4,
          onChanged: (_) => setState(() {}),
        ),
        if (note.runes.length > 1000) const Text('Use up to 1000 characters.'),
        AppButton(
          label: 'Review closure',
          expand: true,
          onTap: note.isEmpty || note.runes.length > 1000
              ? null
              : () => Navigator.of(context).pop(note),
        ),
      ],
    );
  }
}
