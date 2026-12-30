import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_motion.dart';
import '../../core/utils/format.dart';
import '../../core/widgets/basics.dart';
import '../../core/widgets/overlays.dart';
import '../../data/models.dart';
import '../../data/seed_data.dart';
import '../../domain/community_rules.dart';
import '../../state/app_state.dart';
import '../admin/insights_screen.dart';
import '../chat/group_chat_screen.dart';
import '../engagement/discussion_screens.dart';
import '../engagement/proposal_screens.dart';
import '../engagement/voice_screens.dart';
import '../events/create_event_screen.dart';
import '../events/events_screen.dart';
import '../petitions/group_petitions_screen.dart';
import '../shared/shared_widgets.dart';
import 'communities_screen.dart';
import 'create_community_screen.dart';
import 'group_search_field.dart';

/// Hub for one community or tribe. Its tabs cover M1 (members, tribes),
/// M2 (feed, polls, Community Voice) and the group's M3 events.
class CommunityDetailScreen extends StatefulWidget {
  const CommunityDetailScreen({
    super.key,
    required this.communityId,
    this.initialTab,
    this.returnToChat = false,
  });

  final String communityId;
  final String? initialTab;
  final bool returnToChat;

  @override
  State<CommunityDetailScreen> createState() => _CommunityDetailScreenState();
}

class _CommunityDetailScreenState extends State<CommunityDetailScreen> {
  late String _tab = widget.initialTab ?? 'Feed';
  final _memberQuery = TextEditingController();
  String _memberFilter = 'All';
  int _topic = 0;

  @override
  void dispose() {
    _memberQuery.dispose();
    super.dispose();
  }

  void _showTab(String tab, {String filter = 'All'}) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (_tab != tab) _topic = 0;
      _tab = tab;
      _memberFilter = filter;
      _memberQuery.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = state.communityById(widget.communityId);
    if (c == null) {
      return const DetailScaffold(
        title: 'Community',
        children: [
          EmptyState(
            icon: 'community',
            title: 'This community is not available',
          ),
        ],
      );
    }
    final member = state.isMemberOf(c);
    final manage = state.canManage(c);
    final approved = c.status == ApprovalStatus.approved;
    // Approval-based groups show their content to members only.
    final canView =
        approved &&
        (member || state.isAdmin || c.joinPolicy == JoinPolicy.open);
    final tabs = canView
        ? [
            'Feed',
            if (!c.isTribe) 'Tribes',
            'Polls',
            'Voice',
            'Events',
            'Members',
            'About',
          ]
        : ['About'];
    final tab = tabs.contains(_tab) ? _tab : tabs.first;
    final discussions = tab == 'Feed'
        ? state
              .discussionsOf(c.id)
              .where(
                (d) => _topic == 0 || d.topic == SeedData.topics[_topic - 1],
              )
              .toList()
        : null;
    final events = tab == 'Events' ? state.eventsOf(c.id) : null;
    final members = tab == 'Members'
        ? _memberRows(
            context,
            state,
            c,
            query: _memberQuery,
            filter: _memberFilter,
            onFilter: (value) => setState(() => _memberFilter = value),
          )
        : null;

    return DetailScaffold(
      title: c.isTribe ? 'Tribe' : 'EV Group',
      // Keep the same viewport when changing tabs.
      rows: switch (tab) {
        'Feed' => rowsAfterEntrance(
          discussions!,
          (d) => DiscussionCard(key: ValueKey(d.id), discussion: d, community: c),
        ),
        'Events' => rowsAfterEntrance(
          events!,
          (e) => EventCard(key: ValueKey(e.id), event: e),
        ),
        _ => members?.rows ?? SliverChildListDelegate.fixed(const []),
      },
      actions: [
        if (state.groupChats.canAccess(c))
          IconSquare(
            icon: 'chat',
            label: 'Open group chat',
            onTap: () {
              if (widget.returnToChat) {
                Navigator.of(context).pop();
              } else {
                pushScreen(context, GroupChatScreen(communityId: c.id));
              }
            },
          ),
        if (approved && (manage || member))
          MenuButton<String>(
            items: [
              if (manage && !c.isTribe)
                const AppMenuItem('tribe', 'Create a tribe', icon: 'flag'),
              if (manage)
                const AppMenuItem(
                  'insights',
                  'Community insights',
                  icon: 'chart',
                ),
              if (state.isLeaderOf(c))
                const AppMenuItem(
                  'settings',
                  'Membership and voting rules',
                  icon: 'sliders',
                ),
              if (member && !state.isLeaderOf(c))
                AppMenuItem(
                  'leave',
                  'Leave ${c.kind}',
                  icon: 'logout',
                  danger: true,
                ),
            ],
            onSelected: (v) => _onMenu(v, c),
          ),
      ],
      children: [
        _Header(
          community: c,
          onReview: tab == 'Members'
              ? null
              : () => _showTab('Members', filter: 'Requests'),
        ),
        const SizedBox(height: 16),
        if (tabs.length > 1) ...[
          PillRow(
            padding: EdgeInsets.zero,
            labels: tabs,
            index: tabs.indexOf(tab),
            onChanged: (i) => _showTab(tabs[i]),
          ),
          const SizedBox(height: 16),
        ],
        Swap(
          id: tab,
          child: switch (tab) {
            'Feed' => _FeedTab(
              community: c,
              discussions: discussions!,
              topic: _topic,
              onTopic: (i) => setState(() => _topic = i),
            ),
            'Tribes' => _TribesTab(community: c),
            'Polls' => _PollsTab(community: c),
            'Voice' => _VoiceTab(community: c),
            'Events' => _EventsTab(community: c, list: events!),
            'Members' => members!.header,
            _ => _AboutTab(community: c, limited: !canView),
          },
        ),
      ],
    );
  }

  Future<void> _onMenu(String value, Community c) async {
    final state = context.read<AppState>();
    switch (value) {
      case 'tribe':
        pushScreen(context, CreateCommunityScreen(parent: c));
      case 'insights':
        pushScreen(context, InsightsScreen(communityId: c.id));
      case 'settings':
        showAppSheet<void>(
          context,
          title: 'Membership and voting rules',
          builder: (_) => _SettingsForm(community: c),
        );
      case 'leave':
        if (state.leadsTribeOf(c, state.me.id)) {
          showToast(
            context,
            'Ask an administrator to reassign your tribe leadership first.',
          );
          return;
        }
        final ok = await confirmAction(
          context,
          title: 'Leave ${c.name}?',
          message: c.isTribe
              ? 'You can join again later.'
              : 'You will also leave its tribes. You can join again later.',
          confirmLabel: 'Leave',
          danger: true,
        );
        if (!ok || !mounted) return;
        final left = await state.leave(c);
        if (left && mounted) showToast(context, 'You left ${c.name}.');
    }
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.community, this.onReview});

  final Community community;
  final VoidCallback? onReview;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = community;
    final role = state.roleIn(c);
    final parent = c.parentId == null ? null : state.communityById(c.parentId!);
    final block = state.joinBlockReason(c);
    final approved = c.status == ApprovalStatus.approved;
    final requests = state.requestsToReview(c);

    Widget action;
    if (c.status == ApprovalStatus.rejected) {
      action = const NoticeBox(
        'This group was not approved.',
        tone: Tone.warning,
      );
    } else if (!approved) {
      action = const NoticeBox(
        'Waiting for the platform administrator to approve this community. Approval prevents impersonation of real clubs.',
        tone: Tone.warning,
      );
    } else if (role != null) {
      action = Row(
        children: [
          const AppIcon('check', size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(switch (role) {
              GroupRole.leader => 'You are the Leader',
              GroupRole.officer => 'You are a Co-Leader',
              GroupRole.member => 'You are a member',
            }, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
        ],
      );
    } else if (state.hasRequested(c)) {
      action = Row(
        children: [
          const Expanded(
            child: Text(
              'Request sent. Awaiting approval.',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          AppButton(
            label: 'Cancel',
            kind: AppButtonKind.soft,
            small: true,
            busy: state.membershipPending(c, state.me.id),
            onTap: () => state.cancelRequest(c),
          ),
        ],
      );
    } else if (block != null) {
      action = Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.white.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            const AppIcon('lock', size: 16),
            const SizedBox(width: 10),
            Expanded(child: Text(block, style: const TextStyle(fontSize: 13))),
          ],
        ),
      );
    } else {
      action = AppButton(
        label: c.joinPolicy == JoinPolicy.open ? 'Join' : 'Request to join',
        expand: true,
        busy: state.membershipPending(c, state.me.id),
        onTap: () async {
          final joined = c.joinPolicy == JoinPolicy.open;
          final saved = await state.join(c);
          if (!saved || !context.mounted) return;
          showToast(
            context,
            joined ? 'You joined ${c.name}.' : 'Join request sent.',
          );
        },
      );
    }

    return AppCard(
      color: AppColors.cyanLight,
      border: false,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (parent != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                'Tribe of ${parent.name}',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          Text(c.name, style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          Text(
            [
              c.type.label,
              plural(c.memberCount, 'member'),
              c.joinPolicy.label,
            ].join(' · '),
            style: const TextStyle(fontSize: 13),
          ),
          const SizedBox(height: 16),
          Semantics(
            liveRegion: true,
            child: AppAnimatedSize(
              alignment: Alignment.topLeft,
              child: AppValueTransition(
                value: (role, state.hasRequested(c), approved, block),
                useIncomingHeight: true,
                alignment: Alignment.topLeft,
                child: action,
              ),
            ),
          ),
          if (requests > 0 && onReview != null) ...[
            const SizedBox(height: 12),
            AppButton(
              label: 'Review ${plural(requests, 'request')}',
              small: true,
              expand: true,
              onTap: onReview,
            ),
          ],
        ],
      ),
    );
  }
}

// ───────────────────────────────── Feed ─────────────────────────────────

class _FeedTab extends StatelessWidget {
  const _FeedTab({
    required this.community,
    required this.discussions,
    required this.topic,
    required this.onTopic,
  });

  final Community community;
  final List<Discussion> discussions;
  final int topic;
  final ValueChanged<int> onTopic;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = community;
    final member = state.isMemberOf(c);
    final manage = state.canManage(c);
    final announcements = state.announcementsOf(c.id);
    final flagged = manage ? state.reportsForLeader(c) : <ContentReport>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (member && (manage || state.canParticipate))
          Row(
            children: [
              if (manage) ...[
                Expanded(
                  child: AppButton(
                    label: 'Announce',
                    icon: 'megaphone',
                    kind: AppButtonKind.cyan,
                    onTap: () =>
                        showNewPostSheet(context, c, announcement: true),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: AppButton(
                  label: 'New post',
                  icon: 'add',
                  onTap: () =>
                      showNewPostSheet(context, c, announcement: false),
                ),
              ),
            ],
          ),
        if (flagged.isNotEmpty) ...[
          const SizedBox(height: 12),
          AppCard(
            color: AppColors.warningSoft,
            border: false,
            onTap: () => showAppSheet<void>(
              context,
              title: 'Reported content',
              builder: (_) => _ReportsReview(community: c),
            ),
            child: Row(
              children: [
                const AppIcon('flag', size: 18, color: AppColors.warning),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${plural(flagged.length, 'report')} to review',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const AppIcon('chevron', size: 16),
              ],
            ),
          ),
        ],
        if (announcements.isNotEmpty) const SectionHeader('Announcements'),
        for (final (i, a) in announcements.indexed)
          FadeIn.list(
            key: ValueKey((Announcement, a.id)),
            index: i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                color: a.pinned ? AppColors.cyanMist : AppColors.white,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (a.pinned) ...[
                          const Tag(
                            'Pinned',
                            tone: Tone.teal,
                            icon: 'bookmark',
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Text(
                            '${state.userName(a.authorId)} · ${timeAgo(a.createdAt)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        if (manage)
                          Pressable(
                            onTap: () => state.togglePin(a),
                            label: a.pinned ? 'Unpin' : 'Pin',
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: AppIcon(
                                'bookmark',
                                size: 17,
                                color: a.pinned
                                    ? AppColors.tealDeep
                                    : AppColors.inkFaint,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      a.title,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      a.body,
                      style: const TextStyle(color: AppColors.inkSoft),
                    ),
                  ],
                ),
              ),
            ),
          ),
        const SectionHeader('Discussions'),
        PillRow(
          padding: EdgeInsets.zero,
          labels: ['All', ...SeedData.topics],
          index: topic,
          onChanged: onTopic,
        ),
        const SizedBox(height: 12),
        if (discussions.isEmpty && state.loading)
          const Center(
            child: AppLoadingIndicator(label: 'Loading discussions…'),
          )
        else if (discussions.isEmpty)
          const EmptyState(
            icon: 'chat',
            title: 'No discussions here yet',
            message: 'Members can post questions and experiences by topic.',
          ),
        for (final (i, d) in discussions.take(AppMotion.entranceRows).indexed)
          FadeIn.list(
            key: ValueKey((topic, d.id)),
            index: i,
            stagger: topic == 0,
            child: DiscussionCard(discussion: d, community: c),
          ),
      ],
    );
  }
}

/// Leaders and Co-Leaders review reported content in their own group.
class _ReportsReview extends StatelessWidget {
  const _ReportsReview({required this.community});

  final Community community;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final group = state.communityById(community.id);
    if (group == null || !state.canManage(group)) {
      return const NoticeBox(
        'You no longer have permission to review reports.',
      );
    }
    final list = state.reportsForLeader(group);
    if (list.isEmpty) {
      return const EmptyState(icon: 'check', title: 'All reports reviewed');
    }
    return Column(
      children: [
        for (final r in list)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.contentTitle,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Reason: ${r.reason} · reported by ${state.userName(r.reporterId)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      AppButton(
                        label: 'Remove',
                        kind: AppButtonKind.danger,
                        small: true,
                        onTap: () =>
                            state.decideReport(r, ReportStatus.removed),
                      ),
                      AppButton(
                        label: 'Dismiss',
                        kind: AppButtonKind.soft,
                        small: true,
                        onTap: () =>
                            state.decideReport(r, ReportStatus.dismissed),
                      ),
                      AppButton(
                        label: 'Send to admin',
                        kind: AppButtonKind.ghost,
                        small: true,
                        onTap: () =>
                            state.decideReport(r, ReportStatus.escalated),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ───────────────────────────────── Tribes ─────────────────────────────────

class _TribesTab extends StatelessWidget {
  const _TribesTab({required this.community});

  final Community community;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final tribes = state.tribesOf(community);
    return Column(
      children: [
        if (state.canManage(community))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppButton(
              label: 'Create a tribe',
              icon: 'add',
              expand: true,
              onTap: () =>
                  pushScreen(context, CreateCommunityScreen(parent: community)),
            ),
          ),
        if (tribes.isEmpty)
          const EmptyState(
            icon: 'flag',
            title: 'No tribes yet',
            message: 'Tribes are smaller groups by model, region or interest inside a community.',
          ),
        for (final (i, t) in tribes.indexed)
          FadeIn.list(
            key: ValueKey(t.id),
            index: i,
            child: CommunityCard(community: t),
          ),
      ],
    );
  }
}

// ───────────────────────────────── Polls ─────────────────────────────────

class _PollsTab extends StatelessWidget {
  const _PollsTab({required this.community});

  final Community community;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final list = state.proposalsOf(community.id);
    return Column(
      children: [
        if (state.canPropose(community))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppButton(
              label: 'New proposal or poll',
              icon: 'add',
              expand: true,
              onTap: () => showNewProposalSheet(context, community),
            ),
          ),
        if (list.isEmpty)
          const EmptyState(
            icon: 'vote',
            title: 'No proposals yet',
            message: 'Proposals and polls let the group decide openly, with a deadline and a quorum.',
          ),
        for (final (i, p) in list.indexed)
          FadeIn.list(
            key: ValueKey(p.id),
            index: i,
            child: _ProposalCard(proposal: p),
          ),
      ],
    );
  }
}

class _ProposalCard extends StatelessWidget {
  const _ProposalCard({required this.proposal});

  final Proposal proposal;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final p = proposal;
    final open = state.isOpen(p);
    final tally = VotingRules.tally(p);
    final voted = p.votes.containsKey(state.me.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        onTap: () =>
            pushScreen(context, ProposalDetailScreen(proposalId: p.id)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                AppValueTransition(
                  value: open,
                  child: Tag(
                    open ? 'Open · closes ${timeLeft(p.deadline)}' : 'Closed',
                    tone: open ? Tone.success : Tone.neutral,
                  ),
                ),
                Tag(p.ranked ? 'Ranked choice' : 'Single choice'),
                if (voted)
                  const Tag('You voted', tone: Tone.teal, icon: 'check'),
              ],
            ),
            const SizedBox(height: 10),
            Text(p.title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 10),
            QuorumProgress(tally: tally, quorum: p.quorum),
            const SizedBox(height: 6),
            Text(
              '${plural(tally.totalVotes, 'vote')} of ${p.quorum} needed for quorum',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (p.outcome != null) ...[
              const SizedBox(height: 8),
              Text(
                'Outcome: ${p.outcome}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ───────────────────────────── Community Voice ─────────────────────────────

class _VoiceTab extends StatelessWidget {
  const _VoiceTab({required this.community});

  final Community community;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = community;
    final concerns = state.concernsOf(c.id);
    final published = state.summariesOf(c.id);
    final member = state.isMemberOf(c);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const NoticeBox(
          'Community Voice gathers members\' concerns. Support the ones that affect you, and leaders compile them into a dated position summary.',
          icon: 'megaphone',
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            if (member && state.canParticipate)
              Expanded(
                child: AppButton(
                  label: 'File a concern',
                  icon: 'add',
                  onTap: () => showFileConcernSheet(context, c),
                ),
              ),
            if (state.canManage(c)) ...[
              const SizedBox(width: 10),
              Expanded(
                child: AppButton(
                  label: 'Compile',
                  icon: 'document',
                  kind: AppButtonKind.cyan,
                  onTap: () => pushScreen(
                    context,
                    CompileSummaryScreen(communityId: c.id),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (state.canParticipateIn(c)) ...[
          const SizedBox(height: 10),
          AppButton(
            label: 'Group petitions',
            icon: 'document',
            kind: AppButtonKind.soft,
            expand: true,
            onTap: () => pushScreen(
              context,
              GroupPetitionsScreen(communityId: c.id),
            ),
          ),
        ],
        if (published.isNotEmpty) ...[
          const SectionHeader('Position summaries'),
          for (final s in published)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                color: AppColors.tealSoft,
                border: false,
                onTap: () => pushScreen(context, SummaryScreen(summary: s)),
                child: Row(
                  children: [
                    const AppIcon(
                      'document',
                      size: 20,
                      color: AppColors.tealDeep,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.title,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            '${fmtDate(s.createdAt)} · ${plural(s.concernCount, 'concern')} · ${plural(s.supportCount, 'supporter')}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    const AppIcon(
                      'chevron',
                      size: 16,
                      color: AppColors.tealDeep,
                    ),
                  ],
                ),
              ),
            ),
        ],
        const SectionHeader('Concern board'),
        if (concerns.isEmpty)
          const EmptyState(
            icon: 'megaphone',
            title: 'No concerns filed',
            message: 'Members can file a concern with a category, location and photo.',
          ),
        for (final (i, k) in concerns.indexed)
          FadeIn.list(
            key: ValueKey(k.id),
            index: i,
            child: ConcernCard(concern: k),
          ),
      ],
    );
  }
}

// ───────────────────────────────── Events ─────────────────────────────────

class _EventsTab extends StatelessWidget {
  const _EventsTab({required this.community, required this.list});

  final Community community;
  final List<CommunityEvent> list;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Column(
      children: [
        if (state.canManage(community))
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AppButton(
              label: 'Create an event',
              icon: 'add',
              expand: true,
              onTap: () =>
                  pushScreen(context, CreateEventScreen(community: community)),
            ),
          ),
        if (list.isEmpty)
          const EmptyState(
            icon: 'events',
            title: 'No upcoming events',
            message: 'Meetups, convoys, drives and outreach appear here.',
          ),
        for (final (i, e) in list.take(AppMotion.entranceRows).indexed)
          FadeIn.list(
            key: ValueKey(e.id),
            index: i,
            child: EventCard(event: e),
          ),
      ],
    );
  }
}

// ───────────────────────────────── Members ─────────────────────────────────

({Widget header, SliverChildDelegate rows}) _memberRows(
  BuildContext context,
  AppState state,
  Community c, {
  required TextEditingController query,
  required String filter,
  required ValueChanged<String> onFilter,
}) {
  final title = Theme.of(context).textTheme.titleMedium;
  if (!state.isAdmin && !state.isMemberOf(c)) {
    return (
      header: Text(plural(c.memberCount, 'member'), style: title),
      rows: SliverChildListDelegate.fixed(const []),
    );
  }
  final manage = state.canManage(c);
  final filters = [
    'All',
    'Leadership',
    if (state.requestsToReview(c) > 0) 'Requests',
  ];
  final canFilter = manage || c.memberCount > 8;
  final selected = canFilter && filters.contains(filter) ? filter : 'All';
  final term = query.text.trim().toLowerCase();
  // Intersect search hits with visible rows. Never reveal other applicants
  // or match a private vehicle through the member search.
  final hits = term.isEmpty
      ? null
      : {
          for (final u in state.users)
            if (u.name.toLowerCase().contains(term) ||
                (u.username != null &&
                    '@${u.username}'.toLowerCase().contains(term)))
              u.id,
        };
  final requests = [
    if (manage && selected != 'Leadership')
      for (final id in c.joinRequests)
        if (hits == null || hits.contains(id)) id,
  ];
  final members = [
    if (selected != 'Requests')
      for (final m in c.members.entries)
        if ((selected == 'All' || m.value != GroupRole.member) &&
            (hits == null || hits.contains(m.key)))
          m,
  ]..sort((a, b) => a.value.index.compareTo(b.value.index));
  final count = requests.length + (members.isEmpty ? 0 : 1 + members.length);
  final leading = count.clamp(0, AppMotion.entranceRows + 1);

  Widget row(int index) {
    if (index < requests.length) {
      final id = requests[index];
      return Padding(
        key: ValueKey(('request', id)),
        padding: const EdgeInsets.only(bottom: 10),
        child: _RequestCard(community: c, userId: id),
      );
    }
    if (index == requests.length) {
      return Padding(
        padding: EdgeInsets.only(top: requests.isEmpty ? 0 : 10, bottom: 10),
        child: Text(plural(members.length, 'member'), style: title),
      );
    }
    final i = index - requests.length - 1;
    final entry = members[i];
    final member = _MemberRow(
      key: ValueKey(entry.key),
      community: c,
      entry: entry,
      manage: manage,
      onAction: (action) =>
          _confirmMemberAction(context, state, c, entry, action),
    );
    if (index >= leading) return member;
    return FadeIn.list(key: member.key, index: i, child: member);
  }

  return (
    header: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (canFilter || query.text.isNotEmpty)
          GroupSearchField(
            hint: manage ? 'Find a member or applicant' : 'Find a member',
            controller: query,
            onChanged: () => onFilter(selected),
          ),
        if (canFilter) ...[
          PillRow(
            labels: filters,
            padding: EdgeInsets.zero,
            index: filters.indexOf(selected),
            onChanged: (i) => onFilter(filters[i]),
          ),
          const SizedBox(height: 12),
        ],
        if (requests.isNotEmpty) ...[
          Text('Join requests', style: title),
          const SizedBox(height: 10),
        ],
        if (count == 0) const EmptyState(icon: 'search', title: 'No matches'),
        for (var i = 0; i < leading; i++) row(i),
      ],
    ),
    rows: SliverChildBuilderDelegate(
      (_, i) => row(leading + i),
      childCount: count - leading,
    ),
  );
}

enum _MemberAction {
  promote,
  demote,
  remove;

  bool allowed(AppState state, Community c, String id) => switch (this) {
    promote => state.canSetRole(c, id, GroupRole.officer),
    demote => state.canSetRole(c, id, GroupRole.member),
    remove => state.canRemoveMember(c, id),
  };
}

Future<void> _confirmMemberAction(
  BuildContext context,
  AppState state,
  Community c,
  MapEntry<String, GroupRole> entry,
  _MemberAction action,
) async {
  final actor = state.currentUser?.id;
  final id = entry.key;
  final joinedAt = c.joinedAt[id];
  final name = state.userName(id);
  final (title, message, confirm) = switch (action) {
    _MemberAction.promote => (
      'Make Co-Leader?',
      '$name can review requests, remove ordinary members, see member vehicles, moderate posts and manage announcements, events and polls in ${c.name}. Only the Leader can change rules or appoint Co-Leaders.',
      'Make Co-Leader',
    ),
    _MemberAction.demote => (
      'Remove Co-Leader role?',
      '$name will stay in ${c.name} as a member and lose management permissions here.',
      'Remove role',
    ),
    _MemberAction.remove => (
      'Remove from group?',
      c.isTribe
          ? '$name will leave ${c.name} and stay in the parent community.'
          : '$name will lose access to ${c.name} and its Tribes.',
      'Remove member',
    ),
  };
  final confirmed = await showAppSheet<bool>(
    context,
    title: title,
    builder: (sheet) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(message),
        const SizedBox(height: 16),
        AppButton(
          label: confirm,
          kind: action == _MemberAction.promote
              ? AppButtonKind.primary
              : AppButtonKind.danger,
          onTap: () => Navigator.of(sheet).pop(true),
        ),
        const SizedBox(height: 8),
        AppButton(
          label: 'Cancel',
          kind: AppButtonKind.soft,
          onTap: () => Navigator.of(sheet).pop(false),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted || actor != state.currentUser?.id) {
    return;
  }
  // A refresh or another leader's decision may have changed the roster.
  if (!identical(state.communityById(c.id), c) ||
      c.members[id] != entry.value ||
      c.joinedAt[id] != joinedAt ||
      !action.allowed(state, c, id)) {
    showToast(
      context,
      'Group access changed. Review the member again.',
      success: false,
    );
    return;
  }
  // For role changes the updated badge is the confirmation. A floating
  // message can cover the next member's controls in a short viewport.
  switch (action) {
    case _MemberAction.promote:
      await state.setRole(c, id, GroupRole.officer);
    case _MemberAction.demote:
      await state.setRole(c, id, GroupRole.member);
    case _MemberAction.remove:
      final saved = await state.removeMember(c, id);
      if (saved && context.mounted && actor == state.currentUser?.id) {
        showToast(context, '$name was removed.');
      }
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({
    super.key,
    required this.community,
    required this.entry,
    required this.manage,
    required this.onAction,
  });

  final Community community;
  final MapEntry<String, GroupRole> entry;
  final bool manage;
  final ValueChanged<_MemberAction> onAction;

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final c = community;
    final user = state.userById(entry.key);
    final isSelf = entry.key == state.me.id;
    final actions = [
      if (_MemberAction.promote.allowed(state, c, entry.key))
        const AppMenuItem(
          _MemberAction.promote,
          'Make Co-Leader',
          icon: 'shield',
        ),
      if (_MemberAction.demote.allowed(state, c, entry.key))
        const AppMenuItem(
          _MemberAction.demote,
          'Remove Co-Leader role',
          icon: 'profile',
        ),
      if (_MemberAction.remove.allowed(state, c, entry.key))
        const AppMenuItem(
          _MemberAction.remove,
          'Remove from group',
          icon: 'close',
          danger: true,
        ),
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        children: [
          Avatar(
            user?.initials ?? '?',
            imageUrl: user?.avatarUrl,
            imageBytes: user?.avatarBytes,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${user?.name ?? 'Former member'}${isSelf ? ' (you)' : ''}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  (user?.showVehicle ?? true) || manage || isSelf
                      ? user?.vehicle?.name ?? 'No vehicle on profile'
                      : 'Vehicle not shared',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if ((user?.isVerified ?? false) ||
                    entry.value != GroupRole.member) ...[
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      if (entry.value != GroupRole.member)
                        Tag(entry.value.label, tone: Tone.teal),
                      if (user?.isVerified ?? false)
                        const Tag(
                          'Verified',
                          tone: Tone.success,
                          icon: 'check',
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (actions.isNotEmpty)
            Builder(
              builder: (anchor) => Pressable(
                label: 'Member options',
                onTap: state.membershipPending(c, entry.key)
                    ? null
                    : () async {
                        final actor = state.currentUser?.id;
                        final selected = await showAppMenu(anchor, actions);
                        if (selected != null &&
                            anchor.mounted &&
                            actor == state.currentUser?.id) {
                          onAction(selected);
                        }
                      },
                child: const SizedBox.square(
                  dimension: 44,
                  child: Center(
                    child: AppIcon('more', size: 18, color: AppColors.inkSoft),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({required this.community, required this.userId});

  final Community community;
  final String userId;

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    final user = state.userById(userId);
    final c = community;
    final busy = state.membershipPending(c, userId);
    final meetsModel =
        c.criteriaModel == null || user?.vehicle?.name == c.criteriaModel;
    return AppCard(
      color: AppColors.tealSoft,
      border: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Avatar(
                user?.initials ?? '?',
                imageUrl: user?.avatarUrl,
                imageBytes: user?.avatarBytes,
                accent: true,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user?.name ?? 'Unknown',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '${user?.vehicle?.name ?? 'No vehicle'} · ${user?.region ?? ''}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              Tag(
                user?.verification.label ?? 'Not verified',
                tone: (user?.isVerified ?? false) ? Tone.success : Tone.neutral,
              ),
              if (c.criteriaModel != null)
                Tag(
                  meetsModel
                      ? 'Meets model criteria'
                      : 'Different model than ${c.criteriaModel}',
                  tone: meetsModel ? Tone.success : Tone.warning,
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Decline',
                  kind: AppButtonKind.soft,
                  small: true,
                  onTap: busy
                      ? null
                      : () => state.decideRequest(c, userId, approve: false),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: AppButton(
                  label: 'Approve',
                  small: true,
                  onTap: busy || !state.canApproveRequest(c, userId)
                      ? null
                      : () async {
                          final saved = await state.decideRequest(
                            c,
                            userId,
                            approve: true,
                          );
                          if (!saved || !context.mounted) return;
                          showToast(
                            context,
                            '${user?.name ?? 'Member'} approved.',
                          );
                        },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ───────────────────────────────── About ─────────────────────────────────

class _AboutTab extends StatelessWidget {
  const _AboutTab({required this.community, required this.limited});

  final Community community;
  final bool limited;

  @override
  Widget build(BuildContext context) {
    final c = community;
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (limited && c.status == ApprovalStatus.approved) ...[
          const NoticeBox(
            'Posts, polls, events and the member list are visible to members only.',
            icon: 'lock',
          ),
          const SizedBox(height: 14),
        ],
        Text('About', style: text.titleMedium),
        const SizedBox(height: 6),
        Text(c.description, style: const TextStyle(color: AppColors.inkSoft)),
        const SizedBox(height: 18),
        Text('Membership', style: text.titleMedium),
        const SizedBox(height: 6),
        InfoRow(
          'community',
          c.joinPolicy == JoinPolicy.open
              ? 'Open: anyone eligible can join right away'
              : 'A Leader or Co-Leader reviews each request',
        ),
        InfoRow(
          'verified',
          c.requiresVerification
              ? 'Vehicle ownership must be verified'
              : 'Ownership verification is not required',
        ),
        if (c.criteriaModel != null)
          InfoRow('car', 'Vehicle model: ${c.criteriaModel}'),
        if (c.criteriaRegion != null)
          InfoRow('pin', 'Region: ${c.criteriaRegion}'),
        InfoRow(
          'vote',
          c.membersCanPropose
              ? 'Members can open proposals and polls'
              : 'Only Leaders and Co-Leaders open proposals and polls',
        ),
        const SizedBox(height: 18),
        Text('Rules', style: text.titleMedium),
        const SizedBox(height: 6),
        Text(c.rules, style: const TextStyle(color: AppColors.inkSoft)),
        const SizedBox(height: 18),
        Text('Created ${fmtDate(c.createdAt)}', style: text.bodySmall),
      ],
    );
  }
}

/// Leader settings: joining, verification and who may open proposals.
class _SettingsForm extends StatefulWidget {
  const _SettingsForm({required this.community});

  final Community community;

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  late final _rules = TextEditingController(text: widget.community.rules);

  @override
  void dispose() {
    _rules.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final c = state.communityById(widget.community.id);
    if (c == null || !state.isLeaderOf(c)) {
      return const NoticeBox('Only the group leader can edit these rules.');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ToggleRow(
          title: 'Approve each join request',
          subtitle: 'Off means anyone eligible joins right away.',
          value: c.joinPolicy == JoinPolicy.approval,
          onChanged: (v) => state.updateGroupSettings(
            c,
            joinPolicy: v ? JoinPolicy.approval : JoinPolicy.open,
          ),
        ),
        ToggleRow(
          title: 'Require verified ownership',
          subtitle: 'Only members with the verified-owner label can join.',
          value: c.requiresVerification,
          onChanged: (v) =>
              state.updateGroupSettings(c, requiresVerification: v),
        ),
        ToggleRow(
          title: 'Group chat',
          subtitle: 'Turning this off pauses access and keeps the messages.',
          value: c.chatEnabled,
          onChanged: (v) => state.groupChats.setEnabled(c, v),
        ),
        ToggleRow(
          title: 'Members can open proposals',
          subtitle: 'When off, only Leaders and Co-Leaders can start polls or proposals.',
          value: c.membersCanPropose,
          onChanged: (v) => state.updateGroupSettings(c, membersCanPropose: v),
        ),
        const SizedBox(height: 6),
        AppField(controller: _rules, label: 'Rules', maxLines: 6),
        AppButton(
          label: 'Save rules',
          expand: true,
          onTap: () {
            state.updateGroupSettings(c, rules: _rules.text.trim());
            Navigator.of(context).pop();
            showToast(context, 'Rules saved.');
          },
        ),
      ],
    );
  }
}
