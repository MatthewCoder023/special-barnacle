import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../forum.dart';
import '../group_chat.dart';
import '../models.dart';
import '../petition.dart';
import 'remote_store.dart';
import 'row_mapping.dart';

/// Supabase project settings, passed at build time so no key is committed:
///
///     flutter run --dart-define-from-file=supabase.json
///
/// Without them the app runs on the bundled sample data.
class SupabaseConfig {
  SupabaseConfig._();

  static const url = String.fromEnvironment('SUPABASE_URL');
  static const publishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );

  static bool get isConfigured => url.isNotEmpty && publishableKey.isNotEmpty;
}

/// [RemoteStore] backed by Supabase: Auth for accounts and PostgREST for
/// data. Row-level security on the server decides what each call may do.
class SupabaseStore implements RemoteStore {
  SupabaseStore._(this._client);

  final SupabaseClient _client;

  /// Connects with the settings in [SupabaseConfig] and restores any saved
  /// session.
  static Future<SupabaseStore> connect() async {
    final supabase = await Supabase.initialize(
      url: SupabaseConfig.url,
      publishableKey: SupabaseConfig.publishableKey,
    );
    return SupabaseStore._(supabase.client);
  }

  @override
  String? get userId => _client.auth.currentUser?.id;

  @override
  String? get userEmail => _client.auth.currentUser?.email;

  @override
  Future<void> signIn(String email, String password) => _guard(
    () => _client.auth.signInWithPassword(email: email, password: password),
  );

  @override
  Future<bool> signUp({
    required String email,
    required String password,
    required String name,
    required String region,
    required PlatformRole role,
  }) => _guard(() async {
    // The database trigger reads these to create the profile.
    final response = await _client.auth.signUp(
      email: email,
      password: password,
      data: {'name': name, 'region': region, 'role': role.name},
    );
    return response.session != null;
  });

  @override
  Future<void> signOut() => _guard(() => _client.auth.signOut());

  /// Deep link the browser returns to after Google or Apple sign-in. It
  /// must be listed under Authentication > URL Configuration in Supabase and
  /// matches the URL scheme registered in the iOS and Android projects.
  static const oauthRedirect = 'ph.evyahe.evyahe://login-callback';

  @override
  Future<Set<String>> oauthProviders() => _guard(() async {
    final response = await http.get(
      Uri.parse('${SupabaseConfig.url}/auth/v1/settings'),
      headers: {'apikey': SupabaseConfig.publishableKey},
    );
    final external =
        (jsonDecode(response.body) as Map<String, dynamic>)['external']
            as Map<String, dynamic>? ??
        const {};
    return {
      for (final name in const ['google', 'apple'])
        if (external[name] == true) name,
    };
  });

  @override
  Future<void> signInWithOAuth(String provider) => _guard(
    () => _client.auth.signInWithOAuth(
      provider == 'apple' ? OAuthProvider.apple : OAuthProvider.google,
      redirectTo: kIsWeb ? null : oauthRedirect,
    ),
  );

  /// Storage bucket for profile photos. Each user writes only to the folder
  /// named after their own id (see the storage policies in the migration).
  static const _avatars = 'avatars';

  @override
  Future<String> uploadAvatar(Uint8List bytes, String contentType) =>
      _guard(() async {
        final path = '${userId!}/avatar';
        await _client.storage
            .from(_avatars)
            .uploadBinary(
              path,
              bytes,
              fileOptions: FileOptions(contentType: contentType, upsert: true),
            );
        // The path never changes, so add a version so the new photo is not
        // hidden by a cached copy of the old one.
        final url = _client.storage.from(_avatars).getPublicUrl(path);
        return '$url?v=${DateTime.now().millisecondsSinceEpoch}';
      });

  @override
  Future<void> removeAvatar() => _guard(
    () => _client.storage.from(_avatars).remove(['${userId!}/avatar']),
  );

  @override
  Future<void> changePassword(String current, String next) => _guard(() async {
    final email = _client.auth.currentUser?.email;
    if (email == null) {
      throw const AuthException(
        'This account signs in with Google or Apple and has no password here.',
      );
    }
    try {
      await _client.auth.signInWithPassword(email: email, password: current);
    } on AuthException {
      throw const AuthException('Your current password is not correct.');
    }
    await _client.auth.updateUser(UserAttributes(password: next));
  });

  @override
  Stream<void> get sessionChanges => _client.auth.onAuthStateChange
      .where(
        (change) =>
            change.event == AuthChangeEvent.signedIn ||
            change.event == AuthChangeEvent.signedOut,
      )
      .map((_) {});

  /// Rows per request. Supabase's API returns at most 1,000 rows per
  /// request by default; this must not be larger than that setting.
  static const _page = 1000;

  /// Every row of [table] the user may see, fetched a page at a time in key
  /// order so nothing is cut off at the API's row limit. Tables in
  /// [latestRows] load only their newest rows, and status reports only
  /// those filed since [reportsSince].
  Future<List<Map<String, dynamic>>> _rows(
    String table, {
    DateTime? reportsSince,
  }) async {
    final latest = latestRows[table];
    if (latest != null) {
      return _client
          .from(table)
          .select()
          .order(latest.column, ascending: false)
          .limit(latest.count);
    }
    final keys = tableKeys[table] ?? const ['id'];
    final out = <Map<String, dynamic>>[];
    for (var from = 0; ; from += _page) {
      var query = _client.from(table).select();
      if (table == 'status_reports' && reportsSince != null) {
        query = query.gte('created_at', reportsSince.toUtc().toIso8601String());
      }
      var ordered = query.order(keys.first, ascending: true);
      for (final key in keys.skip(1)) {
        ordered = ordered.order(key, ascending: true);
      }
      final rows = await ordered.range(from, from + _page - 1);
      out.addAll(rows);
      if (rows.length < _page) return out;
    }
  }

  @override
  Future<RemoteSnapshot> load() => _guard(() async {
    final account = userId;
    final since = DateTime.now().subtract(statusReportWindow);
    final results = await Future.wait([
      for (final table in remoteTables) _rows(table, reportsSince: since),
    ]);
    final tables = {
      for (final (i, table) in remoteTables.indexed) table: results[i],
    };
    final admin =
        account == userId && shouldLoadAudit(account, tables['profiles']!);
    final additional = await Future.wait([
      for (final fn in remoteFunctions)
        _client
            .rpc(fn)
            .then(
              (rows) => [
                for (final r in rows as List)
                  Map<String, dynamic>.from(r as Map),
              ],
            ),
      if (admin) _rows('audit_log'),
    ]);
    return buildSnapshot({
      ...tables,
      for (var i = 0; i < remoteFunctions.length; i++)
        remoteFunctions[i]: additional[i],
      if (admin) 'audit_log': additional.last,
    });
  });

  @override
  Future<PetitionPage> loadPetitions(
    String communityId, {
    int? target,
    int? beforeId,
  }) => _guard(() async {
    final row = await _client.rpc(
      'group_petitions',
      params: {'cid': communityId, 'target': target, 'before_id': beforeId},
    );
    return petitionPageFromRow(row as Row);
  });

  @override
  Future<int> changePetition(
    String communityId,
    PetitionAction action, {
    int? target,
    int? expected,
    required Row details,
  }) => _guard(() async {
    final id = await _client.rpc(
      'change_petition',
      params: {
        'cid': communityId,
        'action': action.name,
        'target': target,
        'expected': expected,
        'details': details,
      },
    );
    return id as int;
  });

  @override
  Future<List<PublicPetition>> publicPetitions({
    int? target,
    int? beforeId,
    String search = '',
  }) => _guard(() async {
    final rows = await _client.rpc(
      'community_petitions',
      params: {'target': target, 'before_id': beforeId, 'term': search},
    );
    return (rows as List).cast<Row>().map(publicPetitionFromRow).toList();
  });

  @override
  Future<int> changePublicPetition(
    PublicPetitionAction action,
    int target, {
    String? communityId,
    int? expected,
    String? outcome,
  }) => _guard(() async {
    final id = await _client.rpc(
      'change_public_petition',
      params: {
        'target': target,
        'action': action.name,
        'cid': communityId,
        'expected': expected,
        'outcome': outcome,
      },
    );
    return id as int;
  });

  @override
  Future<List<ForumPost>> loadForumPosts(
    ForumFilter filter, {
    ForumPost? before,
  }) => _guard(() async {
    final rows = await _client.rpc(
      'forum_feed_with_feedback',
      params: {
        'search_text': filter.search,
        'topic': ?filter.category?.name,
        'unanswered': filter.unanswered,
        'before_time': ?before?.createdAt.toUtc().toIso8601String(),
        'before_id': ?before?.id,
      },
    ) as List;
    return rows.cast<Row>().map(forumPostFromRow).toList();
  });

  @override
  Future<ForumThread?> loadForumThread(String id, {Reply? before}) =>
      _guard(() async {
        final row = await _client.rpc(
          'forum_thread_with_feedback',
          params: {
            'target': id,
            'before_time': ?before?.createdAt.toUtc().toIso8601String(),
            'before_id': ?before?.id,
          },
        );
        return row == null ? null : forumThreadFromRow(row as Row);
      });

  @override
  Future<ForumPost> publishForumPost({
    required String title,
    required String body,
    required ForumCategory category,
    required bool isQuestion,
  }) => _guard(() async {
    final row = await _client
        .from('forum_posts')
        .insert({
          'title': title,
          'body': body,
          'category': category.name,
          'is_question': isQuestion,
        })
        .select()
        .single();
    return forumPostFromRow(row);
  });

  @override
  Future<ForumReply> publishForumReply(String postId, String body) =>
      _guard(() async {
        final row = await _client
            .from('forum_replies')
            .insert({'post_id': postId, 'body': body})
            .select()
            .single();
        return forumReplyFromRow(row);
      });

  @override
  Future<ForumFeedback> rateForum(
    ForumContribution item,
    ForumRating rating,
    bool selected,
  ) => _guard(() async {
    final row = await _client.rpc(
      'set_forum_rating',
      params: {
        'kind': item.kind,
        'target': item.id,
        'signal': rating.name,
        'selected': selected,
      },
    );
    return forumFeedbackFromRow(row as Row);
  });

  @override
  Future<bool> reportForum(ForumContribution item, String reason) => _guard(
    () async => await _client.rpc(
      'report_forum_content',
      params: {'kind': item.kind, 'target': item.id, 'complaint': reason},
    ) as bool,
  );

  @override
  Future<String?> forumReportBody(ContentReport report) => _guard(() async {
    final table = report.contentType == 'forum_post'
        ? 'forum_posts'
        : 'forum_replies';
    final row = await _client
        .from(table)
        .select('body')
        .eq('id', report.contentId)
        .maybeSingle();
    return row?['body'] as String?;
  });

  @override
  Future<void> reviewForumReport(String reportId, {required bool remove}) =>
      _guard(() async {
        await _client.rpc(
          'review_forum_report',
          params: {'rid': reportId, 'remove_content': remove},
        );
      });

  int _chatChannelId = 0;

  @override
  Stream<GroupChatChange> watchGroupChats({String? communityId}) {
    final viewer = userId;
    if (viewer == null) return const Stream.empty();
    final channel = _client.channel(
      'group-chats-${++_chatChannelId}',
      opts: const RealtimeChannelConfig(replicationReady: true),
    );
    final controller = StreamController<GroupChatChange>();
    void signal(GroupChatChange event) {
      if (controller.hasListener && viewer == userId) controller.add(event);
    }

    controller.onListen = () {
      channel
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'group_chat_access_changes',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: viewer,
          ),
          callback: (event) {
            if (event.newRecord['user_id'] == viewer) {
              signal(GroupChatChange.access);
            }
          },
        )
        ..onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'group_chat_activity',
          filter: communityId == null
              ? null
              : PostgresChangeFilter(
                  type: PostgresChangeFilterType.eq,
                  column: 'community_id',
                  value: communityId,
                ),
          callback: (event) {
            final id = event.newRecord['community_id'];
            if (id == null || communityId != null && communityId != id) return;
            signal(
              event.newRecord['reload_history'] == true
                  ? GroupChatChange.history
                  : GroupChatChange.message,
            );
          },
        )
        // A successful channel join can precede replication setup. Catch
        // up only once Postgres Changes is actually ready to send events.
        ..onSystemEvents((payload) {
          if (payload is Map &&
              payload['status'] == 'ok' &&
              (payload['extension'] == 'postgres_changes' ||
                  payload['extension'] == 'system')) {
            signal(GroupChatChange.connected);
          }
        })
        ..subscribe((status, _) {
          if (status != RealtimeSubscribeStatus.subscribed) {
            signal(GroupChatChange.offline);
          }
        });
    };
    controller.onCancel = () async {
      await _client.removeChannel(channel);
    };
    return controller.stream;
  }

  @override
  Future<DateTime?> groupChatJoinedAt(String communityId) => _guard(() async {
    final joined = await _client.rpc(
      'group_chat_joined_at',
      params: {'cid': communityId},
    );
    return joined == null ? null : DateTime.parse(joined as String).toLocal();
  });

  @override
  Future<List<GroupChatAlert>> loadGroupChatAlerts() => _guard(() async {
    final rows = await _client.rpc('group_chat_alerts') as List;
    return rows.cast<Row>().map(groupChatAlertFromRow).toList();
  });

  @override
  Future<bool> groupChatMuted(String communityId) => _guard(() async {
    final row = await _client
        .from('group_chat_preferences')
        .select('muted')
        .eq('community_id', communityId)
        .maybeSingle();
    return row?['muted'] as bool? ?? false;
  });

  @override
  Future<bool> reportGroupChatMessage(
    String communityId,
    int messageId,
    String reason,
  ) => _guard(
    () async => await _client.rpc(
      'report_group_chat_message',
      params: {'cid': communityId, 'mid': messageId, 'complaint': reason},
    ) as bool,
  );

  @override
  Future<List<GroupChatReport>> loadGroupChatReports(
    String communityId, {
    int? beforeId,
  }) => _guard(() async {
    final rows = await _client.rpc(
      'group_chat_reports',
      params: {'cid': communityId, 'before_id': ?beforeId},
    ) as List;
    return rows.cast<Row>().map(groupChatReportFromRow).toList();
  });

  @override
  Future<void> dismissGroupChatReport(String communityId, int reportId) =>
      _guard(() async {
        await _client.rpc(
          'dismiss_group_chat_report',
          params: {'cid': communityId, 'rid': reportId},
        );
      });

  @override
  Future<List<GroupChatSummary>> loadGroupChatInbox() => _guard(() async {
    final account = userId;
    final entries = <GroupChatSummary>[];
    for (var from = 0; ; from += _page) {
      if (account == null || userId != account) {
        throw RemoteException('Account changed.');
      }
      final rows = await _client
          .rpc('group_chat_inbox')
          .order('community_id')
          .range(from, from + _page - 1);
      for (final row in rows as List) {
        entries.add(groupChatSummaryFromRow(row as Row));
      }
      if (rows.length < _page) return entries;
    }
  });

  @override
  Future<List<GroupChatMessage>> loadGroupChatMessages(
    String communityId, {
    int? beforeId,
    String? imageId,
  }) => _guard(() async {
    var query = _client
        .from('group_chat_messages')
        .select()
        .eq('community_id', communityId);
    if (beforeId != null) query = query.lt('id', beforeId);
    // Match the unique upload, even after it leaves the newest history page.
    if (imageId != null) query = query.eq('image_id', imageId);
    final page = await query
        .order('id', ascending: false)
        .limit(imageId == null ? GroupChatMessage.pageSize : 1);
    return page.map(groupChatMessageFromRow).toList();
  });

  @override
  Future<GroupChatMessage> sendGroupChatMessage(
    String communityId,
    String body,
  ) => _guard(() async {
    final row = await _client
        .rpc(
          'send_group_chat_message',
          params: {'cid': communityId, 'message_body': body},
        )
        .single();
    return groupChatMessageFromRow(row);
  });

  @override
  Future<void> uploadChatImage(String path, Uint8List bytes) =>
      _guard(() async {
        await _client.storage
            .from(_chatBucket)
            .uploadBinary(
              path,
              bytes,
              fileOptions: const FileOptions(
                contentType: 'image/png',
                cacheControl: '0',
              ),
            );
      });

  static const _chatBucket = 'group-chat-images';

  @override
  Future<Uint8List> downloadChatImage(String path) =>
      _guard(() => _client.storage.from(_chatBucket).download(path));

  @override
  Future<void> discardChatImage(String path) => _guard(() async {
    await _client.storage.from(_chatBucket).remove([path]);
  });

  @override
  Future<GroupChatMessage> sendChatImage(
    String communityId,
    String imageId,
    String caption,
  ) => _guard(() async {
    final row = await _client
        .rpc(
          'send_group_chat_image',
          params: {'cid': communityId, 'photo': imageId, 'caption': caption},
        )
        .single();
    return groupChatMessageFromRow(row);
  });

  @override
  Future<void> updateGroupChatPreferences(
    String communityId, {
    int? readThrough,
    bool? muted,
  }) => _guard(() async {
    await _client.rpc(
      'update_group_chat_preferences',
      params: {
        'cid': communityId,
        'read_through': ?readThrough,
        'mute': ?muted,
      },
    );
  });

  @override
  Future<void> removeGroupChatMessage(String communityId, int messageId) =>
      _guard(() async {
        await _client.rpc(
          'remove_group_chat_message',
          params: {'cid': communityId, 'message_id': messageId},
        );
      });

  @override
  Future<Map<String, List<Map<String, dynamic>>>> loadStationActivity({
    required DateTime reportsSince,
  }) => _guard(() async {
    final results = await Future.wait([
      for (final table in stationActivityTables)
        _rows(table, reportsSince: reportsSince),
    ]);
    return {
      for (var i = 0; i < stationActivityTables.length; i++)
        stationActivityTables[i]: results[i],
    };
  });

  @override
  Future<Map<String, dynamic>> callFunction(
    String name,
    Map<String, dynamic> body,
  ) => _guard(() async {
    final response = await _client.functions.invoke(name, body: body);
    final data = response.data;
    return data is Map ? Map<String, dynamic>.from(data) : {};
  });

  @override
  Future<void> insert(String table, Map<String, dynamic> row) =>
      _guard(() => _client.from(table).insert(row));

  @override
  Future<void> upsert(String table, Map<String, dynamic> row) =>
      _guard(() => _client.from(table).upsert(row));

  @override
  Future<void> update(
    String table,
    Map<String, dynamic> values,
    Map<String, Object> match,
  ) => _guard(
    () => _mutate(table, _client.from(table).update(values).match(match)),
  );

  @override
  Future<void> delete(String table, Map<String, Object> match) =>
      _guard(() => _mutate(table, _client.from(table).delete().match(match)));

  // PostgREST may successfully affect zero rows when access was revoked or
  // another reviewer already decided the request. Never confirm that change.
  Future<void> _mutate(
    String table,
    PostgrestFilterBuilder<dynamic> query,
  ) async {
    if (table == 'profiles' ||
        table == 'providers' ||
        table == 'rsvps' ||
        table == 'community_members' ||
        table == 'join_requests' ||
        table == 'communities') {
      final result = await query.count(CountOption.exact);
      if (result.count != 1) {
        if (table == 'profiles') {
          throw RemoteException(
            'Could not confirm the profile update. Refresh and try again.',
          );
        }
        if (table == 'providers' || table == 'rsvps') {
          throw RemoteException('This item changed. Refresh and try again.');
        }
        throw RemoteException('Group access changed. Refresh and try again.');
      }
    } else {
      await query;
    }
  }

  // Only fixed messages intended for users can pass through from database
  // functions. Never display arbitrary constraint text, values or diagnostics.
  static const _publicMessages = {
    'Action unavailable. Refresh this petition.',
    'Choose a report reason.',
    'Choose a valid minimum turnout.',
    'Complete all petition fields.',
    'Contribution unavailable.',
    'Discuss the petition before opening the vote.',
    'Enter a comment.',
    'Enter an outcome of up to 1000 characters.',
    'Image unavailable.',
    'Message unavailable.',
    'Only approved petitions can be published.',
    'Only drafts can be edited.',
    'Rating unavailable.',
    'Reassign tribe leadership before leaving the community.',
    'Report already handled or unavailable.',
    'Report already handled.',
    'Report unavailable.',
    'Search is too long.',
    'This event is full.',
    'This petition changed. Refresh and try again.',
    'This petition has closed.',
  };

  /// Turns Supabase errors into [RemoteException]s with a plain message.
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on AuthException catch (e) {
      throw RemoteException(e.message);
    } on PostgrestException catch (e) {
      throw RemoteException(switch (e.code) {
        '42501' => 'You do not have permission to do that.',
        _ when _publicMessages.contains(e.message) => e.message,
        '23505' => 'This record already exists. Refresh and try again.',
        '23503' || 'P0002' => 'This item changed. Refresh and try again.',
        '23502' || '23514' || '22023' => 'Check your entries and try again.',
        _ => 'Could not complete this request. Refresh and try again.',
      });
    } on FunctionException catch (e) {
      // Edge Functions reply with {"error": "..."} when they refuse.
      final details = e.details;
      throw RemoteException(
        details is Map && details['error'] is String
            ? details['error'] as String
            : 'The server could not complete that request.',
      );
    } on RemoteException {
      rethrow;
    } catch (_) {
      throw RemoteException(
        'Could not reach the server. Check your connection and try again.',
      );
    }
  }
}
