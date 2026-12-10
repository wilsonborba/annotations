/// Operational note history, separate from versioned document content.
/// Unknown historical attributes remain absent; cloud receipt time is separate.
library;

final class NoteActivity {
  const NoteActivity({
    required this.at,
    required this.platform,
    this.actorId,
    this.actorName,
  });
  final DateTime at;
  final String platform;
  final String? actorId, actorName;

  Map<String, Object?> toJson({bool forSync = false, String? accountId}) => {
    'at_ms': at.millisecondsSinceEpoch,
    'platform': platform,
    if (actorId != null &&
        (!forSync || (accountId != null && actorId == accountId)))
      'actor_id': actorId,
    if (!forSync && actorName != null) 'actor_name': actorName,
  };

  static NoteActivity? fromJson(Object? value) {
    if (value is! Map) return null;
    final at = value['at_ms'];
    final platform = value['platform'];
    if (at is! int ||
        at <= 0 ||
        at > 8640000000000000 ||
        platform is! String ||
        platform.isEmpty) {
      return null;
    }
    return NoteActivity(
      at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      platform: platform,
      actorId: value['actor_id'] is String ? value['actor_id'] as String : null,
      actorName: value['actor_name'] is String
          ? value['actor_name'] as String
          : null,
    );
  }
}

final class NoteProvenance {
  const NoteProvenance({this.origin, this.lastContentEdit});
  final NoteActivity? origin, lastContentEdit;
  Map<String, Object?> toJson({bool forSync = false, String? accountId}) => {
    if (origin != null)
      'origin': origin!.toJson(forSync: forSync, accountId: accountId),
    if (lastContentEdit != null)
      'last_content_edit': lastContentEdit!.toJson(
        forSync: forSync,
        accountId: accountId,
      ),
  };
  static NoteProvenance? fromJson(Object? value) {
    if (value is! Map) return null;
    return NoteProvenance(
      origin: NoteActivity.fromJson(value['origin']),
      lastContentEdit: NoteActivity.fromJson(value['last_content_edit']),
    );
  }
}
