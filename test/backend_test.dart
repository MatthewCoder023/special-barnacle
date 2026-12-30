import 'dart:async';
import 'dart:typed_data';

import 'package:evyahe/data/forum.dart';
import 'package:evyahe/data/petition.dart';
import 'package:evyahe/data/group_chat.dart';
import 'package:evyahe/data/models.dart';
import 'package:evyahe/data/remote/remote_store.dart';
import 'package:evyahe/data/remote/row_mapping.dart';
import 'package:evyahe/domain/charging_rules.dart';
import 'package:evyahe/domain/community_rules.dart';
import 'package:evyahe/domain/mapbox_routes.dart';
import 'package:evyahe/domain/route_planner.dart';
import 'package:evyahe/state/app_state.dart';
import 'package:flutter_test/flutter_test.dart';

const _me = '11111111-1111-4111-8111-111111111111';
const _leader = '22222222-2222-4222-8222-222222222222';
const _community = '33333333-3333-4333-8333-333333333333';
const _vehicle = '44444444-4444-4444-8444-444444444444';
const _station = '55555555-5555-4555-8555-555555555555';
const _discussion = '66666666-6666-4666-8666-666666666666';
const _proposal = '77777777-7777-4777-8777-777777777777';
const _closedGroup = '88888888-8888-4888-8888-888888888888';
const _stamp = '2026-11-10T08:00:00+00:00';

/// Rows as PostgREST returns them, for a member in one open community.
Map<String, List<Row>> _tables() => {
      'vehicles': [
        {
          'id': _vehicle, 'brand': 'BYD', 'model': 'Atto 3', 'type': 'bev',
          'connectors': ['ccs2', 'type2'], 'battery_kwh': 60.5, 'kwh_per_km': 0.156,
        },
      ],
      'profiles': [
        {'id': _me, 'name': 'Mika Santos', 'role': 'member', 'region': 'Makati', 'vehicle_id': _vehicle, 'verification': 'verified'},
        {'id': _leader, 'name': 'Rafael Cruz', 'role': 'member', 'region': 'Taguig', 'vehicle_id': null, 'verification': 'none'},
      ],
      'communities': [
        {
          'id': _community, 'parent_id': null, 'name': 'Metro EV Owners Circle', 'type': 'region',
          'chat_enabled': true,
          'description': 'd', 'rules': 'r', 'join_policy': 'open', 'requires_verification': false,
          'criteria_model': null, 'criteria_region': 'Metro Manila', 'members_can_propose': true,
          'status': 'approved', 'created_by': _leader, 'created_at': _stamp,
        },
        {
          'id': _closedGroup, 'parent_id': null, 'name': 'Atto 3 Drivers PH', 'type': 'model',
          'description': 'd', 'rules': 'r', 'join_policy': 'approval', 'requires_verification': true,
          'criteria_model': 'BYD Atto 3', 'criteria_region': null, 'members_can_propose': false,
          'status': 'approved', 'created_by': _leader, 'created_at': _stamp,
        },
      ],
      'community_members': [
        {'community_id': _community, 'user_id': _leader, 'role': 'leader', 'joined_at': _stamp},
        {'community_id': _community, 'user_id': _me, 'role': 'member', 'joined_at': _stamp},
        {'community_id': _closedGroup, 'user_id': _leader, 'role': 'leader', 'joined_at': _stamp},
      ],
      'discussions': [
        {
          'id': _discussion, 'community_id': _community, 'author_id': _leader, 'title': 't', 'body': 'b',
          'topic': 'Charging', 'vehicle_model': null, 'is_question': true, 'created_at': _stamp,
        },
      ],
      'helpful_votes': [
        {'target_type': 'discussion', 'target_id': _discussion, 'user_id': _leader},
      ],
      'proposals': [
        {
          'id': _proposal, 'community_id': _community, 'author_id': _leader, 'title': 'p', 'description': '',
          'options': ['A', 'B'], 'ranked': false, 'deadline': '2099-01-01T00:00:00+00:00', 'quorum': 2,
          'closed': false, 'outcome': null, 'created_at': _stamp,
        },
      ],
      'votes': [
        {'proposal_id': _proposal, 'user_id': _leader, 'choice': [1], 'updated_at': _stamp},
      ],
      'stations': [
        {
          'id': _station, 'name': 'Makati CBD Charging Hub', 'operator': 'Metro Charge', 'address': 'a',
          'city': 'Makati', 'lat': 14.5547, 'lng': 121.0244,
          'connectors': [{'type': 'ccs2', 'power_kw': 60}, {'type': 'type2', 'power_kw': 22}],
          'fee': '₱28 per kWh', 'fee_date': '2026-10-27', 'hours': '24 hours', 'parking': 'p',
          'source': 'Sample data', 'source_date': '2026-10-27',
        },
      ],
      'status_reports': [
        {'id': 'x', 'station_id': _station, 'user_id': _leader, 'working': true, 'note': '', 'created_at': _stamp},
      ],
    };

/// In-memory stand-in for Supabase that records every write.
class FakeStore implements RemoteStore {
  final writes = <(String op, String table, Map<String, dynamic> data)>[];
  Map<String, Object>? lastUpdateMatch;
  bool isSignedIn = false;

  /// Who signs in; the member by default.
  String user = _me;
  PlatformRole role = PlatformRole.member;

  /// Rows added to the standard tables, for tests that need them.
  Map<String, List<Row>> extra = {};

  /// Table whose writes fail, to exercise the error path.
  String? rejectTable;
  Completer<void>? writeDelay;
  int loads = 0;

  @override
  String? get userId => isSignedIn ? user : null;

  String? email;

  @override
  String? get userEmail => isSignedIn ? email : null;

  @override
  Future<void> signIn(String email, String password) async {
    if (password != 'correct-horse') throw RemoteException('Invalid login credentials');
    this.email = email;
    isSignedIn = true;
  }

  @override
  Future<bool> signUp({
    required String email,
    required String password,
    required String name,
    required String region,
    required PlatformRole role,
  }) async => false; // email confirmation required

  @override
  Future<void> signOut() async => isSignedIn = false;

  @override
  Future<Set<String>> oauthProviders() async => {'google'};

  @override
  Future<void> signInWithOAuth(String provider) async {}

  @override
  Stream<void> get sessionChanges => const Stream.empty();

  @override
  Future<String> uploadAvatar(Uint8List bytes, String contentType) async =>
      'https://example.invalid/avatar';

  @override
  Future<void> removeAvatar() async {}

  @override
  Future<void> changePassword(String current, String next) async {
    if (current != 'correct-horse') {
      throw RemoteException('Your current password is not correct.');
    }
  }

  @override
  Future<RemoteSnapshot> load() async {
    loads++;
    final tables = _tables();
    tables['profiles']!.first['role'] = role.name;
    extra.forEach((table, rows) => tables[table] = [...?tables[table], ...rows]);
    return buildSnapshot(tables);
  }

  @override
  Future<Map<String, List<Row>>> loadStationActivity({
    required DateTime reportsSince,
  }) async {
    activityLoads++;
    lastReportsSince = reportsSince;
    final tables = _tables();
    extra.forEach((table, rows) => tables[table] = [...?tables[table], ...rows]);
    return {for (final t in stationActivityTables) t: tables[t] ?? []};
  }

  /// Replies to [callFunction] by function name; a missing reply fails.
  Map<String, Map<String, dynamic>> functionReplies = {};
  final calls = <(String name, Map<String, dynamic> body)>[];
  int activityLoads = 0;
  DateTime? lastReportsSince;

  final inbox = <GroupChatSummary>[];
  Future<PetitionPage>? petitionResult;
  @override
  Future<PetitionPage> loadPetitions(String communityId, {int? target, int? beforeId}) =>
      petitionResult ?? Future.error(RemoteException('No test page.'));

  @override
  Future<int> changePetition(String communityId, PetitionAction action, {
    int? target, int? expected, required Map<String, dynamic> details,
  }) async {
    await _record(action.name, 'petitions', {
      'cid': communityId, 'target': target, 'expected': expected, 'details': details,
    });
    return target ?? 1;
  }

  final publicPages = <String, Future<List<PublicPetition>>>{};
  @override
  Future<List<PublicPetition>> publicPetitions({int? target, int? beforeId, String search = ''}) async =>
      await publicPages[target?.toString() ?? search] ?? [];

  @override
  Future<int> changePublicPetition(PublicPetitionAction action, int target, {
    String? communityId, int? expected, String? outcome,
  }) async {
    await _record(action.name, 'public_petitions', {
      'target': target, 'cid': communityId, 'expected': expected, 'outcome': outcome,
    });
    return target;
  }

  final forumSearches = <ForumFilter>[];
  final forumResults = <String, Future<List<ForumPost>>>{};
  ForumThread? forumThread;

  @override
  Future<List<ForumPost>> loadForumPosts(ForumFilter filter, {ForumPost? before}) async {
    forumSearches.add(filter);
    return await forumResults[filter.search] ?? [];
  }

  @override
  Future<ForumThread?> loadForumThread(String id, {Reply? before}) async => forumThread;

  @override
  Future<ForumPost> publishForumPost({
    required String title, required String body, required ForumCategory category,
    required bool isQuestion,
  }) async {
    final author = userId!;
    await _record('insert', 'forum_posts', {
      'title': title, 'body': body, 'category': category.name, 'is_question': isQuestion,
    });
    return ForumPost(id: 'server', authorId: author, title: title, body: body,
      category: category, isQuestion: isQuestion, createdAt: DateTime.now());
  }

  @override
  Future<ForumReply> publishForumReply(String postId, String body) async {
    final author = userId!;
    await _record('insert', 'forum_replies', {'post_id': postId, 'body': body});
    return ForumReply(id: 'reply', authorId: author, body: body, createdAt: DateTime.now());
  }
  ForumFeedback feedback = const ForumFeedback();
  String? reportedBody;

  @override
  Future<ForumFeedback> rateForum(ForumContribution item, ForumRating rating, bool selected) async {
    await _record('rate', 'forum_ratings', {
      'kind': item.kind, 'target': item.id, 'signal': rating.name, 'selected': selected,
    });
    return feedback;
  }

  @override
  Future<bool> reportForum(ForumContribution item, String reason) async {
    await _record('report', 'content_reports', {'kind': item.kind, 'target': item.id, 'complaint': reason});
    return true;
  }

  @override
  Future<String?> forumReportBody(ContentReport report) async => reportedBody;

  @override
  Future<void> reviewForumReport(String reportId, {required bool remove}) async {
    await _record('review', 'content_reports', {'rid': reportId, 'remove_content': remove});
    for (final row in extra['content_reports'] ?? const <Row>[]) {
      if (row['id'] == reportId) row['status'] = remove ? 'removed' : 'dismissed';
    }
  }
  final chatAlerts = <GroupChatAlert>[];
  final chatReports = <GroupChatReport>[];

  @override
  Future<List<GroupChatAlert>> loadGroupChatAlerts() async {
    if (chatDelay != null) await chatDelay!.future;
    return chatAlerts;
  }

  @override
  Future<bool> groupChatMuted(String communityId) async =>
      inbox.where((i) => i.communityId == communityId).firstOrNull?.muted ?? false;

  @override
  Future<bool> reportGroupChatMessage(String communityId, int messageId, String reason) async {
    await _record('report', 'message_reports', {
      'community_id': communityId, 'id': messageId, 'reason': reason,
    });
    return true;
  }

  @override
  Future<List<GroupChatReport>> loadGroupChatReports(String communityId, {int? beforeId}) async {
    if (chatDelay != null) await chatDelay!.future;
    return chatReports.where((r) => beforeId == null || r.id < beforeId).toList();
  }

  @override
  Future<void> dismissGroupChatReport(String communityId, int reportId) =>
      _record('dismiss', 'message_reports', {'community_id': communityId, 'id': reportId});
  final messages = <GroupChatMessage>[];
  final photos = <String, Uint8List>{};

  @override
  Future<void> uploadChatImage(String path, Uint8List bytes) async {
    await _record('upload', 'chat-images', {'path': path});
    photos[path] = bytes;
  }

  @override
  Future<void> discardChatImage(String path) async {
    photos.remove(path);
  }

  @override
  Future<Uint8List> downloadChatImage(String path) async {
    if (chatDelay != null) await chatDelay!.future;
    return photos[path] ?? (throw RemoteException('Photo unavailable.'));
  }

  @override
  Future<GroupChatMessage> sendChatImage(String communityId, String imageId, String caption) async {
    await _record('send', 'group_chat_messages', {'image_id': imageId});
    final message = GroupChatMessage(
      id: messages.length + 1, communityId: communityId, senderId: user,
      imageId: imageId, body: caption.isEmpty ? 'Photo' : caption,
      createdAt: DateTime.parse(_stamp).add(Duration(seconds: messages.length + 1)),
    );
    messages.insert(0, message);
    return message;
  }
  final chatReads = <(String, int?)>[];
  Completer<void>? chatDelay;
  int inboxLoads = 0;

  final chatChanges = StreamController<GroupChatChange>.broadcast();
  DateTime? chatJoinedAt = DateTime.parse(_stamp).toLocal();

  @override
  Stream<GroupChatChange> watchGroupChats({String? communityId}) => chatChanges.stream;

  @override
  Future<DateTime?> groupChatJoinedAt(String communityId) async => chatJoinedAt;

  @override
  Future<List<GroupChatSummary>> loadGroupChatInbox() async {
    inboxLoads++;
    if (chatDelay != null) await chatDelay!.future;
    return inbox;
  }

  @override
  Future<List<GroupChatMessage>> loadGroupChatMessages(
    String communityId, {
    int? beforeId,
    String? imageId,
  }) async {
    chatReads.add((communityId, beforeId));
    if (chatDelay != null) await chatDelay!.future;
    if (imageId != null) {
      return messages
          .where((m) => m.imageId == imageId && m.communityId == communityId)
          .toList();
    }
    return messages;
  }

  @override
  Future<GroupChatMessage> sendGroupChatMessage(String communityId, String body) async {
    final sender = user;
    await _record('send', 'group_chat_messages', {'community_id': communityId, 'body': body});
    final message = GroupChatMessage(
      id: messages.length + 1, communityId: communityId, senderId: sender,
      body: body, createdAt: DateTime.parse(_stamp).add(Duration(seconds: messages.length + 1)),
    );
    messages.insert(0, message);
    return message;
  }

  @override
  Future<void> updateGroupChatPreferences(String communityId, {int? readThrough, bool? muted}) =>
      _record('preferences', 'group_chat_preferences', {
        'community_id': communityId, 'read_through': ?readThrough, 'mute': ?muted,
      });

  @override
  Future<void> removeGroupChatMessage(String communityId, int messageId) =>
      _record('remove', 'group_chat_messages', {'community_id': communityId, 'id': messageId});

  @override
  Future<Map<String, dynamic>> callFunction(String name, Map<String, dynamic> body) async {
    calls.add((name, body));
    final reply = functionReplies[name];
    if (reply == null) throw RemoteException('Function $name is not available.');
    return reply;
  }

  Future<void> _record(String op, String table, Map<String, dynamic> data) async {
    if (writeDelay != null) await writeDelay!.future;
    if (table == rejectTable) throw RemoteException('You do not have permission to do that.');
    writes.add((op, table, data));
  }

  @override
  Future<void> insert(String table, Map<String, dynamic> row) => _record('insert', table, row);

  @override
  Future<void> upsert(String table, Map<String, dynamic> row) => _record('upsert', table, row);

  @override
  Future<void> update(String table, Map<String, dynamic> values, Map<String, Object> match) {
    lastUpdateMatch = match;
    return _record('update', table, {...match, ...values});
  }

  @override
  Future<void> delete(String table, Map<String, Object> match) => _record('delete', table, match);
}

/// Lets queued writes finish.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('buildSnapshot', () {
    final snap = buildSnapshot(_tables());

    test('folds child rows into their parents', () {
      final c = snap.communities.firstWhere((c) => c.id == _community);
      expect(c.members, {_leader: GroupRole.leader, _me: GroupRole.member});
      expect(c.joinedAt[_me], DateTime.parse(_stamp).toLocal());
      expect(c.criteriaRegion, 'Metro Manila');

      expect(snap.discussions.single.helpful, {_leader});
      expect(snap.proposals.single.votes, {_leader: [1]});

      final s = snap.stations.single;
      expect(s.connectors.map((c) => c.type), [ConnectorType.ccs2, ConnectorType.type2]);
      expect(s.maxPowerKw, 60);
      expect(s.reports.single.working, isTrue);
    });

    test('links a profile to its vehicle', () {
      final me = snap.users.firstWhere((u) => u.id == _me);
      expect(me.vehicle?.name, 'BYD Atto 3');
      expect(me.vehicle?.id, _vehicle);
      expect(me.isVerified, isTrue);
    });

    test('private records arrive as counts and anonymous ballots', () {
      const event = '99999999-9999-4999-8999-999999999999';
      final s = buildSnapshot({
        ..._tables(),
        // Only the user's own RSVP is readable; the backend says 5 are going.
        'events': [
          {
            'id': event, 'community_id': _community, 'creator_id': _leader, 'title': 'Run',
            'type': 'convoy', 'description': '', 'starts_at': _stamp, 'venue_name': 'Tagaytay',
            'venue_lat': 14.1, 'venue_lng': 120.9, 'capacity': 10, 'visibility': 'community',
            'cancelled': false,
          },
        ],
        'rsvps': [
          {'event_id': event, 'user_id': _me, 'vehicle_id': _vehicle, 'start_battery_pct': 80},
        ],
        'event_attendance': [
          {'event_id': event, 'attendees': 5},
        ],
        // 2 members are readable; the community has 40.
        'member_counts': [
          {'community_id': _community, 'members': 40},
        ],
        // Three other members' ballots, with no voter attached.
        'poll_ballots': [
          {'proposal_id': _proposal, 'choice': [0]},
          {'proposal_id': _proposal, 'choice': [0]},
          {'proposal_id': _proposal, 'choice': [1]},
        ],
      });

      final c = s.communities.firstWhere((c) => c.id == _community);
      expect(c.members.length, 2);
      expect(c.memberCount, 40);

      final p = s.proposals.single;
      // The readable vote keeps its voter; the others are counted anonymously.
      expect(p.votes, {_leader: [1]});
      final t = VotingRules.tally(p);
      expect(t.totalVotes, 4);
      expect(t.firstChoice, [2, 2]);

      final e = s.events.single;
      expect(e.rsvps.single.userId, _me);
      expect(e.attendeeCount, 5);
    });

    test('without counts nothing is hidden', () {
      final c = snap.communities.firstWhere((c) => c.id == _community);
      expect(c.memberCount, c.members.length);
      expect(snap.proposals.single.hiddenBallots, isEmpty);
    });

    test('tolerates tables that returned no rows', () {
      final empty = buildSnapshot({});
      expect(empty.users, isEmpty);
      expect(empty.stations, isEmpty);
    });
  });

  group('AppState with a backend', () {
    late FakeStore store;
    late AppState state;

    setUp(() async {
      store = FakeStore();
      state = AppState.remote(store);
      await state.signInWithPassword('mika@example.com', 'correct-horse');
    });

    test('sign-in loads records and sets the user', () {
      expect(state.currentUser?.name, 'Mika Santos');
      expect(state.myCommunities.single.name, 'Metro EV Owners Circle');
      expect(state.vehicleCatalog.single.name, 'BYD Atto 3');
      expect(state.loading, isFalse);
    });

    test('wrong password surfaces the server message', () async {
      final other = AppState.remote(FakeStore());
      await expectLater(
        other.signInWithPassword('mika@example.com', 'nope'),
        throwsA(isA<RemoteException>()
            .having((e) => e.message, 'message', 'Invalid login credentials')),
      );
      expect(other.currentUser, isNull);
    });

    test('registration that needs email confirmation does not sign in', () async {
      final other = AppState.remote(FakeStore());
      final signedIn = await other.register(
        email: 'a@b.co', password: 'password1', name: 'A', region: '', role: PlatformRole.member);
      expect(signedIn, isFalse);
      expect(other.currentUser, isNull);
    });

    test('actions are written to the matching tables', () async {
      final c = state.communityById(_community)!;
      state.postDiscussion(c, title: 'Hello', body: 'World', topic: 'Charging', isQuestion: false);
      state.toggleHelpful(state.discussions.first.helpful, type: 'discussion', id: _discussion);
      state.castVote(state.proposals.single, [0]);
      state.reportStatus(state.stations.single, working: false, note: 'Fault');
      state.checkIn(state.stations.single, charging: false);
      await _settle();

      final byTable = {for (final w in store.writes) w.$2: w};
      expect(byTable['discussions']!.$1, 'insert');
      expect(byTable['discussions']!.$3['author_id'], _me);
      expect(byTable['discussions']!.$3['community_id'], _community);
      // Ids are generated on the device as UUIDs.
      expect(byTable['discussions']!.$3['id'],
          matches(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(byTable['helpful_votes']!.$3,
          {'target_type': 'discussion', 'target_id': _discussion, 'user_id': _me});
      expect(byTable['votes']!.$1, 'upsert');
      expect(byTable['votes']!.$3['choice'], [0]);
      expect(byTable['status_reports']!.$3['working'], isFalse);
      expect(byTable['check_ins']!.$1, 'upsert');
      // Writes go out in the order the actions happened.
      expect([for (final w in store.writes) w.$2],
          ['discussions', 'helpful_votes', 'votes', 'status_reports', 'check_ins']);
    });

    test('filing a concern also records the author as a supporter', () async {
      state.fileConcern(state.communityById(_community)!,
          category: 'Charging stations', title: 't', details: 'd', location: 'Makati', hasPhoto: false);
      await _settle();
      expect([for (final w in store.writes) w.$2], ['concerns', 'concern_supporters']);
      expect(store.writes.last.$3['concern_id'], store.writes.first.$3['id']);
    });

    test('role rules still apply before anything is sent', () async {
      // Approval-based group: the request is filed, not a membership.
      final closed = state.communityById(_closedGroup)!;
      expect(await state.join(closed), isTrue);
      expect(state.hasRequested(closed), isTrue);
      expect(state.isMemberOf(closed), isFalse);
      // Members cannot announce.
      state.postAnnouncement(state.communityById(_community)!, 't', 'b', pinned: false);
      await _settle();
      expect([for (final w in store.writes) w.$2], ['join_requests']);
    });

    test('a rejected write shows an error and reloads from the server', () async {
      store.rejectTable = 'discussions';
      final before = store.loads;
      state.postDiscussion(state.communityById(_community)!,
          title: 'Hello', body: 'World', topic: 'Charging', isQuestion: false);
      expect(state.discussions.length, 2); // applied here first
      await _settle();
      await _settle();
      expect(state.syncError, 'You do not have permission to do that.');
      expect(store.loads, before + 1);
      expect(state.discussions.length, 1); // back to what is stored
    });

    test('sample-data mode sends nothing', () {
      final demo = AppState();
      demo.signIn(demo.demoAccounts.first);
      expect(demo.isRemote, isFalse);
      demo.setBattery(40);
      expect(demo.recommendation, isNotNull);
    });
  });

  group('server-side notifications', () {
    late FakeStore store;
    late AppState state;

    setUp(() async {
      // Signed in as the leader, with one pending request to the closed group.
      store = FakeStore()
        ..user = _leader
        ..extra = {
          'join_requests': [
            {'community_id': _closedGroup, 'user_id': _me, 'created_at': _stamp},
          ],
        };
      state = AppState.remote(store);
      await state.signInWithPassword('rafael@example.com', 'correct-horse');
    });

    test('the app never writes notifications; the database sends them', () async {
      final group = state.communityById(_community)!;
      state.postAnnouncement(group, 'Hello', 'Body', pinned: false);
      state.closeProposal(state.proposals.single, 'B wins');
      await _settle();
      expect([for (final w in store.writes) w.$2], isNot(contains('notifications')));
      expect(state.notifications, isEmpty);
    });

    test('approval uses one server transaction and ignores repeat taps', () async {
      final closed = state.communityById(_closedGroup)!;
      final approval = state.decideRequest(closed, _me, approve: true);
      expect(closed.members, isNot(contains(_me)));
      expect(state.membershipPending(closed, _me), isTrue);
      expect(await state.decideRequest(closed, _me, approve: false), isFalse);
      expect(await approval, isTrue);
      expect(closed.members[_me], GroupRole.member);
      expect(closed.joinRequests, isEmpty);
      expect([for (final w in store.writes) '${w.$1} ${w.$2}'],
          ['insert community_members']);
    });

    test('a failed admission retains the request and never grants access', () async {
      final closed = state.communityById(_closedGroup)!;
      store.rejectTable = 'community_members';
      expect(await state.decideRequest(closed, _me, approve: true), isFalse);
      await _settle();
      expect(store.writes, isEmpty);
      expect(state.syncError, isNotNull);
      expect(closed.members, isNot(contains(_me)));
      expect(closed.joinRequests, [_me]);
      final loaded = state.communityById(_closedGroup)!;
      expect(loaded.joinRequests, [_me]);
      expect(state.membershipPending(loaded, _me), isFalse);
      expect(state.canManage(closed), isFalse);
      expect(state.canManage(loaded), isTrue);
    });

    test('a rejected tribe never grants its creator local leader access', () async {
      final parent = state.communityById(_community)!;
      final previous = state.communities.length;
      store.rejectTable = 'communities';
      final create = state.createCommunity(
        parent: parent,
        name: 'New tribe',
        type: CommunityType.interest,
        description: 'Trips',
        rules: 'Be kind',
        joinPolicy: JoinPolicy.open,
        requiresVerification: false,
      );
      expect(state.communities, hasLength(previous));
      expect(await create, isNull);
      expect(state.tribesOf(parent), isEmpty);
      expect(state.syncError, isNotNull);
    });

    test('Co-Leader changes require the reviewed role and server confirmation', () async {
      final group = state.communityById(_community)!;
      final delay = store.writeDelay = Completer<void>();
      final promotion = state.setRole(group, _me, GroupRole.officer);
      await _settle();
      expect(group.members[_me], GroupRole.member);
      expect(state.membershipPending(group, _me), isTrue);
      expect(await state.removeMember(group, _me), isFalse);
      expect(store.lastUpdateMatch, {
        'community_id': _community, 'user_id': _me, 'role': 'member',
      });
      delay.complete();
      expect(await promotion, isTrue);
      expect(group.members[_me], GroupRole.officer);
      expect(store.writes.single.$3['role'], 'officer');
      expect(await state.setRole(group, _me, GroupRole.member), isTrue);
      expect(store.lastUpdateMatch!['role'], 'officer');
      expect(store.writes.last.$3['role'], 'member');
      expect(group.members[_me], GroupRole.member);
      expect(await state.removeMember(group, _me), isTrue);
      expect(store.writes.last.$3['role'], 'member');
      expect(store.writes.last.$1, 'delete');
    });

    test('a failed promotion leaves the member and roster intact', () async {
      final group = state.communityById(_community)!;
      store.rejectTable = 'community_members';
      expect(await state.setRole(group, _me, GroupRole.officer), isFalse);
      await _settle();
      expect(state.syncError, isNotNull);
      expect(group.members[_me], GroupRole.member);
      expect(state.communityById(_community)!.members[_me], GroupRole.member);
      expect(store.writes, isEmpty);
    });

    test('sign-out invalidates pending and queued group changes', () async {
      final closed = state.communityById(_closedGroup)!;
      final open = state.communityById(_community)!;
      final delay = store.writeDelay = Completer<void>();
      final approval = state.decideRequest(closed, _me, approve: true);
      final promotion = state.setRole(open, _me, GroupRole.officer);
      await _settle();
      expect(open.members[_me], GroupRole.member);
      state.signOut();
      delay.complete();
      expect(await approval, isFalse);
      expect(await promotion, isFalse);
      expect(store.writes, hasLength(1));
      expect(closed.members, isNot(contains(_me)));
      expect(open.members[_me], GroupRole.member);
      expect(state.syncError, isNull);
    });

    test('an event announcement is linked to its event', () async {
      final e = state.createEvent(
        community: state.communityById(_community)!,
        title: 'Meetup',
        type: EventType.meetup,
        description: '',
        start: state.now.add(const Duration(days: 3)),
        venue: const Place('BGC', 14.55, 121.05),
        capacity: 10,
        visibility: EventVisibility.community,
      );
      await _settle();
      final announcement = store.writes.firstWhere((w) => w.$2 == 'announcements');
      expect(announcement.$3['event_id'], e!.id);
    });
  });

  group('live queue and routing', () {
    late FakeStore store;
    late AppState state;

    setUp(() async {
      store = FakeStore();
      state = AppState.remote(store);
      await state.signInWithPassword('mika@example.com', 'correct-horse');
    });

    test('queue refresh reloads only check-ins and status reports', () async {
      final loadsBefore = store.loads;
      store.extra = {
        'check_ins': [
          {
            'station_id': _station,
            'user_id': _leader,
            'charging': false,
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        ],
      };
      await state.refreshStationActivity();
      final station = state.stations.single;
      expect(ChargingRules.waitingCount(station, state.now), 1);
      // The report already loaded comes back in the overlap but is not
      // added twice.
      expect(station.reports, hasLength(1));
      expect(store.loads, loadsBefore);
      expect(store.activityLoads, 1);
      // Only reports since the newest one known are asked for, with a
      // few minutes of overlap.
      final newest = station.reports.single.createdAt;
      expect(store.lastReportsSince, newest.subtract(const Duration(minutes: 5)));
    });

    test('a refresh adds new status reports and keeps the old ones', () async {
      store.extra = {
        'status_reports': [
          {
            'id': 'y',
            'station_id': _station,
            'user_id': _leader,
            'working': false,
            'note': 'Charger 2 down',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        ],
      };
      await state.refreshStationActivity();
      final station = state.stations.single;
      expect(station.reports.map((r) => r.id), unorderedEquals(['x', 'y']));
      expect(ChargingRules.condition(station, state.now), StationCondition.notWorking);
    });

    test('a status report is sent with the id it has on the device', () async {
      final station = state.stations.single;
      state.reportStatus(station, working: true);
      await pumpEventQueue();
      final row = store.writes.lastWhere((w) => w.$2 == 'status_reports').$3;
      expect(row['id'], station.reports.last.id);
      expect(row['id'], isNotNull);
    });

    test('signed in, routes go through the Mapbox Edge Function', () {
      expect(state.routeService, isA<MapboxRouteService>());
      expect(AppState().routeService, isA<EstimatedRouteService>());
    });
  });
}
