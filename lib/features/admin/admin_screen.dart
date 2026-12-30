import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/glass.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/remote/remote_store.dart';
import '../../state/app_state.dart';
import '../shared/shared_widgets.dart';

/// Profile-only administrator console. Approves communities and providers,
/// verifies owners, makes final moderation decisions, and shows the
/// reference data and the audit log.
class AdminScreen extends StatefulWidget {
  const AdminScreen({super.key});

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> {
  int _tab = 0;
  bool _revoked = false;

  static const _tabs = [
    'Approvals',
    'Verification',
    'Moderation',
    'Reference data',
    'Audit log',
  ];

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    if (!state.isAdmin || _revoked) {
      // Hide privileged data immediately, then dismiss any review sheet and
      // the console itself if this account lost its role during a refresh.
      final route = ModalRoute.of(context);
      if (!_revoked && route != null && !route.isFirst) {
        _revoked = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !route.isActive) return;
          final navigator = Navigator.of(context);
          navigator.popUntil((page) => page == route);
          navigator.removeRoute(route);
        });
      }
      return const SizedBox.shrink();
    }
    return Scaffold(body: AppBackdrop(child: _console(context, state)));
  }

  Widget _console(BuildContext context, AppState state) {
    final approvals =
        state.pendingCommunities.length + state.pendingProviders.length;
    return TabPage(
      title: 'Admin tools',
      onBack: Navigator.canPop(context) ? () => Navigator.pop(context) : null,
      children: [
        Row(
          children: [
            Expanded(
              child: StatTile(
                icon: 'check',
                value: '$approvals',
                label: 'Approvals',
                onTap: () => setState(() => _tab = 0),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: StatTile(
                icon: 'verified',
                value: '${state.pendingVerifications.length}',
                label: 'Verifications',
                accent: true,
                onTap: () => setState(() => _tab = 1),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: StatTile(
                icon: 'flag',
                value: '${state.reportsForAdmin.length}',
                label: 'Reports',
                onTap: () => setState(() => _tab = 2),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        PillRow(
          padding: EdgeInsets.zero,
          labels: _tabs,
          index: _tab,
          onChanged: (i) => setState(() => _tab = i),
        ),
        const SizedBox(height: 16),
        Swap(
          id: _tab,
          child: switch (_tab) {
            0 => const _Approvals(),
            1 => const _Verifications(),
            2 => const _Moderation(),
            3 => const _Reference(),
            _ => const _Audit(),
          },
        ),
      ],
    );
  }
}

/// Approve and decline buttons shared by the admin queues.
class _Decision extends StatelessWidget {
  const _Decision({
    required this.onApprove,
    required this.onDecline,
    this.approveLabel = 'Approve',
    this.declineLabel = 'Decline',
  });

  final VoidCallback onApprove;
  final VoidCallback onDecline;
  final String approveLabel;
  final String declineLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        children: [
          Expanded(
            child: AppButton(
              label: declineLabel,
              kind: AppButtonKind.soft,
              small: true,
              onTap: onDecline,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: AppButton(
              label: approveLabel,
              small: true,
              onTap: onApprove,
            ),
          ),
        ],
      ),
    );
  }
}

class _Approvals extends StatelessWidget {
  const _Approvals();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final communities = state.pendingCommunities;
    final providers = state.pendingProviders;
    final text = Theme.of(context).textTheme;
    if (communities.isEmpty && providers.isEmpty) {
      return const EmptyState(
        icon: 'check',
        title: 'No pending approvals',
        message: 'New communities and provider listings appear here.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (communities.isNotEmpty) ...[
          Text('New communities', style: text.titleMedium),
          const SizedBox(height: 10),
        ],
        for (final c in communities)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(c.name, style: text.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    '${c.type.label} · created by ${state.userName(c.members.keys.first)} · ${timeAgo(c.createdAt)}',
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    c.description,
                    style: const TextStyle(color: AppColors.inkSoft),
                  ),
                  const SizedBox(height: 8),
                  const NoticeBox(
                    'Check that the name does not impersonate an existing club before approving.',
                    icon: 'shield',
                  ),
                  _Decision(
                    onApprove: () {
                      state.decideCommunity(c, approve: true);
                      showToast(context, '${c.name} approved.');
                    },
                    onDecline: () {
                      state.decideCommunity(c, approve: false);
                      showToast(context, '${c.name} declined.', success: false);
                    },
                  ),
                ],
              ),
            ),
          ),
        if (providers.isNotEmpty) ...[
          Text('Provider listings', style: text.titleMedium),
          const SizedBox(height: 10),
        ],
        for (final p in providers)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.name, style: text.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    '${p.category.label} · ${p.address} · listed by ${state.userName(p.ownerId)}',
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Services: ${p.services.join(', ')}',
                    style: const TextStyle(color: AppColors.inkSoft),
                  ),
                  _Decision(
                    approveLabel: 'Verify',
                    onApprove: () {
                      state.decideProvider(p, approve: true);
                      showToast(context, '${p.name} verified.');
                    },
                    onDecline: () {
                      state.decideProvider(p, approve: false);
                      showToast(context, '${p.name} declined.', success: false);
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Verifications extends StatelessWidget {
  const _Verifications();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final list = state.pendingVerifications;
    if (list.isEmpty) {
      return const EmptyState(
        icon: 'verified',
        title: 'No pending owner verifications',
      );
    }
    return Column(
      children: [
        const NoticeBox(
          'Owners ask to be verified from their profile. Document upload is not connected yet, so check ownership with the owner directly before deciding.',
          icon: 'lock',
        ),
        const SizedBox(height: 12),
        for (final u in list)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Avatar(
                        u.initials,
                        imageUrl: u.avatarUrl,
                        imageBytes: u.avatarBytes,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              u.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '${u.vehicle?.name ?? 'No vehicle'} · ${u.region}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const InfoRow(
                    'document',
                    'Proof of ownership submitted (held in private storage)',
                  ),
                  _Decision(
                    approveLabel: 'Verify owner',
                    onApprove: () {
                      state.decideVerification(u, approve: true);
                      showToast(context, '${u.name} verified.');
                    },
                    onDecline: () {
                      state.decideVerification(u, approve: false);
                      showToast(
                        context,
                        'Verification declined.',
                        success: false,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Moderation extends StatelessWidget {
  const _Moderation();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final list = state.reportsForAdmin;
    final decided = state.reports
        .where(
          (r) =>
              r.status == ReportStatus.removed ||
              r.status == ReportStatus.dismissed,
        )
        .toList();
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (list.isEmpty)
          const EmptyState(
            icon: 'flag',
            title: 'Moderation queue is clear',
            message: 'Forum reports, flagged reviews and group escalations appear here.',
          ),
        for (final r in list)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Tag(switch (r.contentType) {
                    'forum_post' => 'Forum post',
                    'forum_reply' => 'Forum reply',
                    _ => r.contentType,
                  }, tone: Tone.neutral),
                  const SizedBox(height: 8),
                  Text(r.contentTitle, style: text.titleSmall),
                  const SizedBox(height: 4),
                  Text(
                    'Reason: ${r.reason} · reported by ${state.userName(r.reporterId)} · ${timeAgo(r.createdAt)}',
                    style: text.bodySmall,
                  ),
                  if (r.isForum)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: AppButton(
                        label: r.contentType == 'forum_post'
                            ? 'Review post'
                            : 'Review reply',
                        small: true,
                        onTap: () async {
                          final decision = await showAppSheet<bool>(
                            context,
                            title: 'Review report',
                            builder: (_) => _ForumReview(report: r),
                          );
                          if (context.mounted && decision != null) {
                            showToast(
                              context,
                              decision
                                  ? 'Content removed.'
                                  : 'Report dismissed.',
                            );
                          }
                        },
                      ),
                    )
                  else
                    _Decision(
                      approveLabel: 'Remove content',
                      declineLabel: 'Dismiss report',
                      onApprove: () {
                        state.decideReport(r, ReportStatus.removed);
                        showToast(context, 'Content removed.');
                      },
                      onDecline: () {
                        state.decideReport(r, ReportStatus.dismissed);
                        showToast(context, 'Report dismissed.', success: false);
                      },
                    ),
                ],
              ),
            ),
          ),
        if (decided.isNotEmpty) ...[
          const SectionHeader('Decided'),
          for (final r in decided)
            InfoRow('check', '${r.status.label}: ${r.contentTitle}'),
        ],
      ],
    );
  }
}

/// Load only the contribution under review. In particular a reported reply
/// may be much older than the first page of its thread.
class _ForumReview extends StatefulWidget {
  const _ForumReview({required this.report});
  final ContentReport report;

  @override
  State<_ForumReview> createState() => _ForumReviewState();
}

class _ForumReviewState extends State<_ForumReview> {
  late final _forums = context.read<AppState>().forums;
  late Future<String?> _body = _forums.reportBody(widget.report);
  bool _busy = false;
  String? _error;

  Future<void> _decide(bool remove) async {
    if (_busy || !_forums.canReview(widget.report)) return;
    if (remove) {
      final confirmed = await confirmAction(
        context,
        title: 'Remove content?',
        message: widget.report.contentType == 'forum_post'
            ? 'This removes the post and all its replies for everyone.'
            : 'This removes the reply for everyone.',
        confirmLabel: 'Remove',
        danger: true,
      );
      if (!mounted || !confirmed || !_forums.canReview(widget.report)) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _forums.review(widget.report, remove: remove);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(remove);
      }
    } on RemoteException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    if (!app.isAdmin || !_forums.canReview(widget.report)) {
      return _busy && app.isAdmin
          ? const AppLoadingIndicator(label: 'Updating reports…')
          : const NoticeBox('This report is no longer available.');
    }
    return FutureBuilder<String?>(
      future: _body,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return TextButton(
            onPressed: () {
              final next = _forums.reportBody(widget.report);
              setState(() {
                _body = next;
              });
            },
            child: const Text('Couldn’t load content. Retry'),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const AppLoadingIndicator(label: 'Loading content…');
        }
        if (snapshot.data == null) {
          return const NoticeBox('This content is no longer available.');
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Tag(widget.report.reason, tone: Tone.neutral),
            const SizedBox(height: 8),
            Text(
              widget.report.contentTitle,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            Text(snapshot.data!),
            const SizedBox(height: 16),
            if (_error != null) NoticeBox(_error!, tone: Tone.danger),
            if (_busy)
              const AppLoadingIndicator(label: 'Saving decision…')
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  AppButton(
                    label: 'Dismiss report',
                    small: true,
                    kind: AppButtonKind.soft,
                    onTap: () => _decide(false),
                  ),
                  AppButton(
                    label: 'Remove content',
                    small: true,
                    kind: AppButtonKind.danger,
                    onTap: () => _decide(true),
                  ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class _Reference extends StatelessWidget {
  const _Reference();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        const NoticeBox(
          'Every reference dataset is stored with its source and collection date. The values below are sample placeholders.',
          icon: 'database',
        ),
        const SizedBox(height: 12),
        for (final (i, d) in state.referenceData.indexed)
          FadeIn.list(
            index: i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text(d.name, style: text.titleSmall)),
                        Text(
                          d.value,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text('Source: ${d.source}', style: text.bodySmall),
                    Text(
                      'Collected ${fmtDate(d.collected)}',
                      style: text.bodySmall,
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

class _Audit extends StatelessWidget {
  const _Audit();

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final entries = [...state.audit]..sort((a, b) => b.at.compareTo(a.at));
    return Column(
      children: [
        for (final (i, e) in entries.indexed)
          FadeIn.list(
            key: ObjectKey(e),
            index: i,
            child: Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.line),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: AppIcon('list', size: 16, color: AppColors.inkFaint),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.action, style: const TextStyle(fontSize: 13.5)),
                        Text(
                          '${state.userName(e.actorId)} · ${fmtDateTime(e.at)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
