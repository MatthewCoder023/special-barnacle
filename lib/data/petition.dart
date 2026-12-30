import 'models.dart';

enum PetitionStatus {
  draft('Draft'),
  review('Under group review'),
  voting('Voting'),
  approved('Approved'),
  rejected('Rejected');

  const PetitionStatus(this.label);
  final String label;
  bool get decided => this == approved || this == rejected;
}

enum PetitionAction { create, edit, submit, redraft, comment, start, vote }

class PetitionDraft {
  const PetitionDraft({
    required this.title,
    required this.objective,
    required this.background,
    required this.arguments,
  });

  final String title;
  final String objective;
  final String background;
  final String arguments;

  Map<String, String> get fields => {
    'title': title.trim(),
    'objective': objective.trim(),
    'background': background.trim(),
    'arguments': arguments.trim(),
  };

  String? get error {
    const limits = {
      'title': 140,
      'objective': 500,
      'background': 3000,
      'arguments': 3000,
    };
    for (final entry in fields.entries) {
      final limit = limits[entry.key]!;
      if (entry.value.isEmpty ||
          entry.value.contains('\u0000') ||
          entry.value.runes.length > limit) {
        return 'Enter 1 to $limit characters for ${entry.key}.';
      }
    }
    return null;
  }

  factory PetitionDraft.fromFields(Map<String, dynamic> fields) =>
      PetitionDraft(
        title: fields['title'] as String,
        objective: fields['objective'] as String,
        background: fields['background'] as String,
        arguments: fields['arguments'] as String,
      );
}

/// A viewer-specific projection. Other members' ballots never reach the UI.
class Petition {
  const Petition({
    required this.id,
    required this.communityId,
    required this.authorId,
    required this.content,
    required this.createdAt,
    required this.revision,
    required this.status,
    required this.commentCount,
    required this.totalVotes,
    this.quorum,
    this.deadline,
    this.approvals,
    this.myVote,
    this.publicationId,
    this.closedAt,
  });

  final int id;
  final String communityId;
  final String authorId;
  final PetitionDraft content;
  final DateTime createdAt;
  final int revision;
  final PetitionStatus status;
  final int commentCount;
  final int totalVotes;
  final int? quorum;
  final DateTime? deadline;
  final int? approvals;
  final bool? myVote;
  final int? publicationId;
  final DateTime? closedAt;

  String get stageLabel => closedAt != null
      ? 'Closed'
      : publicationId != null
      ? 'Published'
      : status.label;
}

class PetitionPage {
  const PetitionPage({
    required this.items,
    required this.comments,
    required this.eligible,
    required this.serverTime,
  });
  static const size = 20;
  final List<Petition> items;
  final List<Reply> comments;
  final int eligible;
  final DateTime serverTime;
}

enum PublicPetitionAction { publish, support, withdraw, endorse, revoke, close }

/// A publication has its own identifier. Never carry a group's review,
/// comments or voting data into public pages or chat references.
class PublicPetition {
  const PublicPetition({
    required this.id,
    required this.communityId,
    required this.groupName,
    required this.title,
    required this.objective,
    required this.approvedAt,
    required this.publishedAt,
    required this.supporters,
    required this.endorsements,
    required this.supported,
    this.background,
    this.arguments,
    this.closedAt,
    this.outcome,
    this.myEndorsements = const {},
  });
  final int id;
  final String communityId;
  final String groupName;
  final String title;
  final String objective;
  final String? background;
  final String? arguments;
  final DateTime approvedAt;
  final DateTime publishedAt;
  final DateTime? closedAt;
  final String? outcome;
  final int supporters;
  final int endorsements;
  final bool supported;
  final Set<String> myEndorsements;
  bool get closed => closedAt != null;
  String get reference =>
      'EVyahe petition #$id\n${title.replaceAll(RegExp(r'\s+'), ' ')}';

  // Sharing uses an ordinary, backwards-compatible chat message. Resolve
  // only the numeric reference. The destination always fetches the live text.
  static final _reference = RegExp(
    r'^EVyahe petition #([1-9][0-9]{0,14})\n[^\r\n]+$',
  );
  static int? referenceId(String? body) {
    if (body == null || !body.startsWith('EVyahe petition #')) return null;
    final match = _reference.firstMatch(body);
    return match == null ? null : int.tryParse(match[1]!);
  }
}
