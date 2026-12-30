import 'dart:typed_data';

import '../forum.dart';
import '../group_chat.dart';
import '../models.dart';
import '../petition.dart';

/// Everything the app loads from the backend in one pass.
class RemoteSnapshot {
  RemoteSnapshot({
    required this.users,
    required this.vehicles,
    required this.communities,
    required this.announcements,
    required this.discussions,
    required this.reviews,
    required this.proposals,
    required this.concerns,
    required this.summaries,
    required this.reports,
    required this.events,
    required this.stations,
    required this.providers,
    required this.audit,
    required this.referenceData,
    required this.notifications,
    required this.news,
  });

  final List<AppUser> users;
  final List<Vehicle> vehicles;
  final List<Community> communities;
  final List<Announcement> announcements;
  final List<Discussion> discussions;
  final List<Review> reviews;
  final List<Proposal> proposals;
  final List<Concern> concerns;
  final List<PositionSummary> summaries;
  final List<ContentReport> reports;
  final List<CommunityEvent> events;
  final List<Station> stations;
  final List<ServiceProvider> providers;
  final List<AuditEntry> audit;
  final List<ReferenceData> referenceData;
  final List<AppNotification> notifications;
  final List<NewsArticle> news;
}

/// A backend failure with a message that can be shown to the user.
class RemoteException implements Exception {
  RemoteException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The backend, as the app sees it. `SupabaseStore` implements it; `AppState`
/// depends only on this interface, so the rules stay testable without a
/// network and the backend can change without touching the screens.
///
/// Every method throws [RemoteException] on failure.
abstract class RemoteStore {
  /// Id of the signed-in user, or null when signed out.
  String? get userId;

  /// Private to the current authentication session, never a public profile field.
  String? get userEmail;

  Future<void> signIn(String email, String password);

  /// Registers an account. Returns true when the user is signed in straight
  /// away, false when they must confirm their email first.
  Future<bool> signUp({
    required String email,
    required String password,
    required String name,
    required String region,
    required PlatformRole role,
  });

  Future<void> signOut();

  /// Sign-in providers switched on at the backend, for example 'google' and
  /// 'apple'. The app only offers the ones listed here.
  Future<Set<String>> oauthProviders();

  /// Starts sign-in with [provider] in the browser. The session arrives
  /// later through [sessionChanges].
  Future<void> signInWithOAuth(String provider);

  /// Stores the user's profile photo and returns its public link.
  Future<String> uploadAvatar(Uint8List bytes, String contentType);

  Future<void> removeAvatar();

  /// Changes the password. [current] is checked first, so someone holding
  /// an unlocked phone cannot change it without knowing it.
  Future<void> changePassword(String current, String next);

  /// Fires when the authenticated account signs in, switches or signs out.
  Stream<void> get sessionChanges;

  /// Loads every record the signed-in user is allowed to see.
  Future<RemoteSnapshot> load();

  /// Private group pages are fetched on demand, outside the shared snapshot.
  Future<PetitionPage> loadPetitions(
    String communityId, {
    int? target,
    int? beforeId,
  });
  Future<int> changePetition(
    String communityId,
    PetitionAction action, {
    int? target,
    int? expected,
    required Map<String, dynamic> details,
  });

  Future<List<PublicPetition>> publicPetitions({
    int? target,
    int? beforeId,
    String search = '',
  });
  Future<int> changePublicPetition(
    PublicPetitionAction action,
    int target, {
    String? communityId,
    int? expected,
    String? outcome,
  });

  /// Forum requests are scoped to the open page, with one look-ahead row.
  Future<List<ForumPost>> loadForumPosts(
    ForumFilter filter, {
    ForumPost? before,
  });
  Future<ForumThread?> loadForumThread(String id, {Reply? before});
  Future<ForumPost> publishForumPost({
    required String title,
    required String body,
    required ForumCategory category,
    required bool isQuestion,
  });
  Future<ForumReply> publishForumReply(String postId, String body);
  Future<ForumFeedback> rateForum(
    ForumContribution item,
    ForumRating rating,
    bool selected,
  );
  Future<bool> reportForum(ForumContribution item, String reason);
  Future<String?> forumReportBody(ContentReport report);
  Future<void> reviewForumReport(String reportId, {required bool remove});

  /// Private conversations are fetched only on demand. The backend derives
  /// the sender and reader from the authenticated session.
  Future<List<GroupChatSummary>> loadGroupChatInbox();

  Future<List<GroupChatAlert>> loadGroupChatAlerts();
  Future<bool> groupChatMuted(String communityId);
  Future<bool> reportGroupChatMessage(
    String communityId,
    int messageId,
    String reason,
  );
  Future<List<GroupChatReport>> loadGroupChatReports(
    String communityId, {
    int? beforeId,
  });
  Future<void> dismissGroupChatReport(String communityId, int reportId);

  Stream<GroupChatChange> watchGroupChats({String? communityId});

  Future<DateTime?> groupChatJoinedAt(String communityId);

  Future<List<GroupChatMessage>> loadGroupChatMessages(
    String communityId, {
    int? beforeId,
    String? imageId,
  });

  Future<GroupChatMessage> sendGroupChatMessage(
    String communityId,
    String body,
  );

  Future<void> uploadChatImage(String path, Uint8List bytes);
  Future<Uint8List> downloadChatImage(String path);
  Future<void> discardChatImage(String path);
  Future<GroupChatMessage> sendChatImage(
    String communityId,
    String imageId,
    String caption,
  );

  Future<void> updateGroupChatPreferences(
    String communityId, {
    int? readThrough,
    bool? muted,
  });

  Future<void> removeGroupChatMessage(String communityId, int messageId);

  /// Loads only the rows of `stationActivityTables`, keyed by table name, to
  /// refresh live queues cheaply: status reports filed at or after
  /// [reportsSince], and every open check-in.
  Future<Map<String, List<Map<String, dynamic>>>> loadStationActivity({
    required DateTime reportsSince,
  });

  /// Calls a backend function (a Supabase Edge Function) as the signed-in
  /// user and returns its JSON reply.
  Future<Map<String, dynamic>> callFunction(
    String name,
    Map<String, dynamic> body,
  );

  Future<void> insert(String table, Map<String, dynamic> row);

  /// Inserts the row, or updates it when its primary key already exists.
  Future<void> upsert(String table, Map<String, dynamic> row);

  Future<void> update(
    String table,
    Map<String, dynamic> values,
    Map<String, Object> match,
  );

  Future<void> delete(String table, Map<String, Object> match);
}
