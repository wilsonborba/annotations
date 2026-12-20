import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/settings.dart';
import '../models/local_note.dart';
import '../models/note_provenance.dart';
import 'read_only_store.dart';

/// Current state of browser cloud synchronization.
enum CloudSyncStatus { idle, syncing, synced, error, offline }

/// Tracks real-time cloud sync progress and failures for the Web workspace.
final class CloudSyncTracker extends ChangeNotifier {
  CloudSyncStatus _status = CloudSyncStatus.idle;
  DateTime? _lastSyncedAt;
  Object? _lastError;

  CloudSyncStatus get status => _status;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  Object? get lastError => _lastError;

  void markSyncing() {
    _status = CloudSyncStatus.syncing;
    _lastError = null;
    notifyListeners();
  }

  void markSynced([DateTime? at]) {
    _status = CloudSyncStatus.synced;
    _lastSyncedAt = at ?? DateTime.now();
    _lastError = null;
    notifyListeners();
  }

  void markError(Object error, {bool offline = false}) {
    _status = offline ? CloudSyncStatus.offline : CloudSyncStatus.error;
    _lastError = error;
    notifyListeners();
  }
}

/// A cloud project ("Group" in the Annotations UI) returned by `/projects`.
class CloudProject {
  const CloudProject({
    required this.id,
    required this.name,
    required this.revision,
    this.createdAt,
    this.updatedAt,
  });

  factory CloudProject.fromJson(Map<String, dynamic> json) => CloudProject(
    id: '${json['project_id'] ?? json['id'] ?? ''}',
    name: '${json['name'] ?? ''}',
    revision: (json['revision'] as num?)?.toInt() ?? 1,
    createdAt: _epochSeconds(json['created_at']),
    updatedAt: _epochSeconds(json['updated_at']),
  );

  final String id;
  final String name;
  final int revision;
  final DateTime? createdAt;
  final DateTime? updatedAt;
}

DateTime? _epochSeconds(Object? value) {
  if (value is num && value > 0) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt() * 1000);
  }
  return null;
}

/// One of the signed-in user's notes in the cloud workspace.
class MyNoteSummary {
  const MyNoteSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.published,
    this.createdAt,
    this.revision,
    this.provenance,
    this.tags = const [],
    this.projectIds = const [],
    this.representations = const [],
    this.clientNoteId,
    this.mainRepresentation,
    this.preparedStudyId,
    this.autoSyncEnabled = false,
  });

  factory MyNoteSummary.fromJson(Map<String, dynamic> json) => MyNoteSummary(
    id: '${json['note_id']}',
    title: (json['title'] as String?) ?? '',
    updatedAt: DateTime.fromMillisecondsSinceEpoch(
      ((json['updated_at'] as num?) ?? 0).toInt() * 1000,
    ),
    published: json['published'] != null && json['published'] != false,
    createdAt: json['created_at'] is num && (json['created_at'] as num) > 0
        ? DateTime.fromMillisecondsSinceEpoch(
            (json['created_at'] as num).toInt() * 1000,
          )
        : null,
    revision: (json['revision'] as num?)?.toInt(),
    provenance: NoteProvenance.fromJson(json['provenance']),
    tags: [
      for (final raw in (json['tags'] as List?) ?? const [])
        if ('$raw'.trim().isNotEmpty) '$raw'.trim(),
    ],
    projectIds: [
      for (final raw in (json['project_ids'] as List?) ?? const [])
        if ('$raw'.trim().isNotEmpty) '$raw'.trim(),
    ],
    representations: _parseRepresentationNames(json['representations']),
    clientNoteId: json['client_note_id'] as String?,
    mainRepresentation: json['main_representation'] as String?,
    preparedStudyId: json['prepared_study_id'] as String?,
    autoSyncEnabled: json['auto_sync_enabled'] == true,
  );

  static List<String> _parseRepresentationNames(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    for (final item in raw) {
      if (item is String && item.isNotEmpty) {
        out.add(item);
      } else if (item is Map && item['representation'] is String) {
        out.add('${item['representation']}');
      }
    }
    return out;
  }

  final String id;

  /// Empty until the note is named: the list shows "Untitled note".
  final String title;
  final DateTime updatedAt;
  final bool published;

  /// First server receipt, distinct from device-recorded creation.
  final DateTime? createdAt;
  final int? revision;
  final NoteProvenance? provenance;
  final List<String> tags;
  final List<String> projectIds;
  final List<String> representations;
  final String? clientNoteId;
  final String? mainRepresentation;
  final String? preparedStudyId;
  final bool autoSyncEnabled;
}

/// One representation of an own note: `original` or `typed`, with its
/// document as the API stores it.
typedef MyNoteDocument = ({int schemaVersion, Map<String, dynamic> document});

/// An own note with its documents and revision metadata.
class MyNoteDetail {
  const MyNoteDetail({
    required this.summary,
    required this.main,
    required this.documents,
    this.revisionIds = const {},
    this.studySource,
  });

  factory MyNoteDetail.fromJson(Map<String, dynamic> json) {
    final documents = <String, MyNoteDocument>{};
    final revisionIds = <String, String>{};
    for (final item in (json['representations'] as List?) ?? const []) {
      if (item is! Map) continue;
      final name = '${item['representation']}';
      if (name != 'original' && name != 'typed') continue;
      final revId = item['revision_id'] as String?;
      if (revId != null && revId.isNotEmpty) {
        revisionIds[name] = revId;
      }
      if (item['document'] is Map) {
        documents[name] = (
          schemaVersion: (item['schema_version'] as num?)?.toInt() ?? 1,
          document: Map<String, dynamic>.from(item['document'] as Map),
        );
      }
    }
    final revisions = json['revisions'];
    if (revisions is Map) {
      for (final key in const ['original', 'typed']) {
        final v = revisions[key];
        if (v is String && v.isNotEmpty) revisionIds[key] = v;
      }
    }
    StudySourceReference? studySource;
    final rawSource = json['study_source'];
    if (rawSource is Map && rawSource['note_id'] is String) {
      studySource = StudySourceReference.fromJson(
        Map<String, dynamic>.from(rawSource),
      );
    }
    return MyNoteDetail(
      summary: MyNoteSummary.fromJson(json),
      main: '${json['main_representation'] ?? 'original'}',
      documents: documents,
      revisionIds: Map.unmodifiable(revisionIds),
      studySource: studySource,
    );
  }

  final MyNoteSummary summary;

  /// The representation the note opens with: `original` or `typed`.
  final String main;

  /// The documents by representation name; empty when the note has none.
  final Map<String, MyNoteDocument> documents;

  /// Server representation revision ids (`original`, `typed`) for publication.
  final Map<String, String> revisionIds;

  /// Attached public study source metadata when present.
  final StudySourceReference? studySource;
}

/// A refused or failed call; [status] 0 means no answer.
class MyNotesError implements Exception {
  const MyNotesError(this.status, {this.message, this.details});
  final int status;
  final String? message;
  final Map<String, dynamic>? details;
  bool get refused => status == 401 || status == 403;
  bool get missing => status == 404;
  bool get conflict => status == 409;
  @override
  String toString() => message != null
      ? 'MyNotesError($status): $message'
      : 'MyNotesError($status)';
}

/// HTTP 409 optimistic locking conflict returned by `annotations_api`.
final class MyNotesConflictError extends MyNotesError {
  const MyNotesConflictError({
    this.serverRevision,
    super.message,
    super.details,
  }) : super(409);

  final int? serverRevision;
}

/// Builds the `PUT /notes/{note_id}/publication` payload.
///
/// When updating an existing publication, keeps only the representations that
/// were already published (mapped to their latest revision IDs) so private
/// drafts in the other representation are not published accidentally. Falls
/// back to all [latestRevisions] on initial publish or when there is no
/// intersection. Preserves the existing publication language when non-empty.
({String language, Map<String, String> representations})
publicationUpdatePayload({
  required Map<String, Object?>? publication,
  required Map<String, String> latestRevisions,
  required String fallbackLanguage,
  bool? updating,
}) {
  final isUpdating = updating ?? (publication?['published'] == true);
  final publishedKeys = <String>{};
  if (isUpdating) {
    final rawReps = publication?['representations'];
    if (rawReps is List) {
      for (final item in rawReps) {
        if (item is Map) {
          final key = item['representation'];
          if (key == 'original' || key == 'typed') {
            publishedKeys.add(key as String);
          }
        }
      }
    }
  }
  final filtered = <String, String>{};
  for (final key in publishedKeys) {
    final revId = latestRevisions[key];
    if (revId != null && revId.isNotEmpty) {
      filtered[key] = revId;
    }
  }
  final representations = filtered.isNotEmpty
      ? filtered
      : Map<String, String>.from(latestRevisions);
  final existingLang = publication?['language'];
  final language = existingLang is String && existingLang.trim().isNotEmpty
      ? existingLang.trim()
      : fallbackLanguage;
  return (language: language, representations: representations);
}

/// The authenticated routes of annotations_api through the gateway, with session cookies
/// and CSRF tokens on mutations.
class MyNotesService {
  MyNotesService({
    required this.client,
    String? apiBase,
    this.csrfProvider,
    this.syncTracker,
  }) : apiBase = apiBase ?? Settings.current.apiBase;

  final http.Client client;
  final String apiBase;
  final String? Function()? csrfProvider;
  final CloudSyncTracker? syncTracker;

  Map<String, String> _mutationHeaders({int? ifMatchRevision}) {
    final csrf = csrfProvider?.call()?.trim();
    return {
      'content-type': 'application/json',
      if (ifMatchRevision != null) 'if-match': '"$ifMatchRevision"',
      if (csrf != null && csrf.isNotEmpty) 'x-csrf-token': csrf,
    };
  }

  /// Every note of the account: the list follows `next_cursor` to its end.
  Future<List<MyNoteSummary>> list() async {
    final notes = <MyNoteSummary>[];
    String? cursor;
    do {
      final body = await _get(
        Uri.parse(
          '$apiBase/notes',
        ).replace(queryParameters: {'cursor': ?cursor}),
      );
      final page = body['items'] == null && body['data'] is Map
          ? body['data'] as Map
          : body;
      notes.addAll([
        for (final item in page['items'] as List)
          MyNoteSummary.fromJson(Map<String, dynamic>.from(item as Map)),
      ]);
      final next = page['next_cursor'];
      cursor = next is String && next.isNotEmpty && next != cursor
          ? next
          : null;
    } while (cursor != null);
    return notes;
  }

  /// The note [id] with the documents of every representation.
  Future<MyNoteDetail> detail(String id) async => MyNoteDetail.fromJson(
    await _get(Uri.parse('$apiBase/notes/${Uri.encodeComponent(id)}')),
  );

  /// Every project ("Group" in UI) owned by this account.
  Future<List<CloudProject>> listProjects() async {
    final body = await _get(Uri.parse('$apiBase/projects'));
    final items = (body['items'] as List?) ?? const [];
    return [
      for (final raw in items)
        if (raw is Map) CloudProject.fromJson(Map<String, dynamic>.from(raw)),
    ];
  }

  Future<CloudProject> createProject(String name, {String? projectId}) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw const MyNotesError(422, message: 'Group name cannot be empty.');
    }
    final res = await _mutateJson(
      Uri.parse('$apiBase/projects'),
      method: 'POST',
      body: {
        'name': clean,
        if (projectId != null && projectId.isNotEmpty) 'project_id': projectId,
      },
    );
    return CloudProject.fromJson(res);
  }

  Future<CloudProject> renameProject(
    String projectId,
    String name, {
    required int revision,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) {
      throw const MyNotesError(422, message: 'Group name cannot be empty.');
    }
    final res = await _mutateJson(
      Uri.parse('$apiBase/projects/${Uri.encodeComponent(projectId)}'),
      method: 'PATCH',
      ifMatchRevision: revision,
      body: {'name': clean},
    );
    return CloudProject.fromJson(res);
  }

  Future<void> deleteProject(String projectId, {required int revision}) async {
    await _mutateJson(
      Uri.parse('$apiBase/projects/${Uri.encodeComponent(projectId)}'),
      method: 'DELETE',
      ifMatchRevision: revision,
    );
  }

  Future<void> assignNoteToProject(String projectId, String noteId) async {
    await _mutateJson(
      Uri.parse(
        '$apiBase/projects/${Uri.encodeComponent(projectId)}/notes/${Uri.encodeComponent(noteId)}',
      ),
      method: 'PUT',
    );
  }

  Future<void> removeNoteFromProject(String projectId, String noteId) async {
    await _mutateJson(
      Uri.parse(
        '$apiBase/projects/${Uri.encodeComponent(projectId)}/notes/${Uri.encodeComponent(noteId)}',
      ),
      method: 'DELETE',
    );
  }

  Future<Map<String, dynamic>> createNote({
    required String clientNoteId,
    required String mainRepresentation,
    required String title,
    List<String> tags = const [],
    required Map<String, ({int schemaVersion, Map<String, dynamic> document})>
    representations,
    Map<String, dynamic>? provenance,
    List<String>? projectIds,
    StudySourceReference? studySource,
  }) {
    final body = <String, dynamic>{
      'client_note_id': clientNoteId,
      'main_representation': mainRepresentation,
      'metadata': {'title': title, 'tags': tags},
      'representations': {
        for (final entry in representations.entries)
          entry.key: {
            'schema_version': entry.value.schemaVersion,
            'document': entry.value.document,
          },
      },
      if (provenance != null && provenance.isNotEmpty) 'provenance': provenance,
      if (projectIds != null && projectIds.isNotEmpty)
        'project_ids': projectIds,
      if (studySource != null) 'study_source': studySource.toJson(),
    };
    return _mutateJson(
      Uri.parse('$apiBase/notes'),
      method: 'POST',
      body: body,
    );
  }

  Future<Map<String, dynamic>> putNoteRepresentation(
    String noteId, {
    required String representation,
    required int schemaVersion,
    required Map<String, dynamic> document,
    required int ifMatchRevision,
    String? title,
    Map<String, dynamic>? provenance,
  }) => _mutateJson(
    Uri.parse('$apiBase/notes/${Uri.encodeComponent(noteId)}'),
    method: 'PUT',
    ifMatchRevision: ifMatchRevision,
    body: {
      'representation': representation,
      'schema_version': schemaVersion,
      'document': document,
      if (title != null) 'metadata': {'title': title},
      if (provenance != null && provenance.isNotEmpty) 'provenance': provenance,
    },
  );

  Future<Map<String, dynamic>> patchNoteMetadata(
    String noteId, {
    String? title,
    List<String>? tags,
    required int ifMatchRevision,
    Map<String, dynamic>? provenance,
  }) => _mutateJson(
    Uri.parse('$apiBase/notes/${Uri.encodeComponent(noteId)}'),
    method: 'PATCH',
    ifMatchRevision: ifMatchRevision,
    body: {
      'metadata': {'title': ?title, 'tags': ?tags},
      if (provenance != null && provenance.isNotEmpty) 'provenance': provenance,
    },
  );

  Future<bool> setNoteAutoSync(String noteId, bool enabled) async {
    final res = await _mutateJson(
      Uri.parse('$apiBase/notes/${Uri.encodeComponent(noteId)}/auto-sync'),
      method: 'PATCH',
      body: {'auto_sync_enabled': enabled},
    );
    if (res.containsKey('auto_sync_enabled')) {
      return res['auto_sync_enabled'] == true;
    }
    return enabled;
  }

  Future<void> deleteNote(
    String noteId, {
    required int ifMatchRevision,
    bool deleteOwnedReports = false,
  }) async {
    final uri = Uri.parse('$apiBase/notes/${Uri.encodeComponent(noteId)}')
        .replace(
          queryParameters: deleteOwnedReports
              ? const {'delete_owned_reports': 'true'}
              : null,
        );
    try {
      await _mutateJson(
        uri,
        method: 'DELETE',
        ifMatchRevision: ifMatchRevision,
      );
    } on MyNotesConflictError catch (conflict) {
      int? freshRev = conflict.serverRevision;
      if (freshRev == null) {
        try {
          freshRev = (await detail(noteId)).summary.revision;
        } on MyNotesError catch (detailError) {
          if (detailError.missing) return;
          rethrow;
        }
      }
      if (freshRev == null) rethrow;
      try {
        await _mutateJson(uri, method: 'DELETE', ifMatchRevision: freshRev);
      } on MyNotesError catch (retryError) {
        if (retryError.missing) return;
        rethrow;
      }
    } on MyNotesError catch (error) {
      if (error.missing) return;
      rethrow;
    }
  }

  Future<Map<String, dynamic>?> getPublication(String noteId) async {
    final uri = Uri.parse(
      '$apiBase/notes/${Uri.encodeComponent(noteId)}/publication',
    );
    final http.Response res;
    try {
      res = await client.get(uri).timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const MyNotesError(0);
    }
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) throw _errorFromResponse(res);
    return Map<String, dynamic>.from(
      jsonDecode(utf8.decode(res.bodyBytes)) as Map,
    );
  }

  Future<Map<String, dynamic>> publishNote(
    String noteId, {
    required int publicationRevision,
    required String language,
    required Map<String, String> representations,
  }) => _mutateJson(
    Uri.parse('$apiBase/notes/${Uri.encodeComponent(noteId)}/publication'),
    method: 'PUT',
    ifMatchRevision: publicationRevision,
    body: {'language': language, 'representations': representations},
  );

  Future<void> unpublishNote(
    String noteId, {
    required int publicationRevision,
  }) async {
    await _mutateJson(
      Uri.parse('$apiBase/notes/${Uri.encodeComponent(noteId)}/publication'),
      method: 'DELETE',
      ifMatchRevision: publicationRevision,
    );
  }

  static final _mediaTypePattern = RegExp(
    r'^[a-z0-9][a-z0-9!#$&^_.+-]{0,126}/[a-z0-9][a-z0-9!#$&^_.+-]{0,126}$',
  );

  static String _sanitizeMediaType(String type) {
    final normalized = type.split(';').first.trim().toLowerCase();
    return _mediaTypePattern.hasMatch(normalized)
        ? normalized
        : 'application/octet-stream';
  }

  static String _sanitizeFilename(String name) {
    final clean = String.fromCharCodes(
      name.runes.map(
        (c) => c < 0x20 || (c >= 0x7f && c <= 0x9f) || c == 0x2f || c == 0x5c
            ? 0x5f
            : c,
      ),
    ).trim();
    if (clean.isEmpty) return 'attachment';
    final runes = clean.runes.toList();
    return runes.length <= 255 ? clean : String.fromCharCodes(runes.take(255));
  }

  Future<String> uploadAttachment({
    required Uint8List bytes,
    required String filename,
    required String contentType,
  }) async {
    final checksum = sha256.convert(bytes).toString();
    final safeFilename = _sanitizeFilename(filename);
    final safeType = _sanitizeMediaType(contentType);
    final created = await _mutateJson(
      Uri.parse('$apiBase/files'),
      method: 'POST',
      body: {
        'purpose': 'attachment',
        'filename': safeFilename,
        'content_type': safeType,
        'size': bytes.length,
        'checksum': checksum,
      },
    );
    final fileId = '${created['file_id'] ?? created['id'] ?? ''}';
    if (fileId.isEmpty) {
      throw const MyNotesError(
        500,
        message: 'Server did not return a file id.',
      );
    }
    final csrf = csrfProvider?.call()?.trim();
    final putUri = Uri.parse(
      '$apiBase/files/${Uri.encodeComponent(fileId)}/content',
    );
    final http.Response res;
    try {
      res = await client
          .put(
            putUri,
            headers: {
              'content-type': '${created['content_type'] ?? safeType}',
              if (csrf != null && csrf.isNotEmpty) 'x-csrf-token': csrf,
            },
            body: bytes,
          )
          .timeout(const Duration(seconds: 120));
    } on TimeoutException {
      throw const MyNotesError(0);
    } on Object {
      throw const MyNotesError(0);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw _errorFromResponse(res);
    }
    return fileId;
  }

  Future<Map<String, dynamic>> _mutateJson(
    Uri uri, {
    required String method,
    Map<String, dynamic>? body,
    int? ifMatchRevision,
  }) async {
    final headers = _mutationHeaders(ifMatchRevision: ifMatchRevision);
    final encoded = body == null ? null : jsonEncode(body);
    final http.Response res;
    try {
      res = switch (method.toUpperCase()) {
        'POST' =>
          await client
              .post(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 30)),
        'PUT' =>
          await client
              .put(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 30)),
        'PATCH' =>
          await client
              .patch(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 30)),
        'DELETE' =>
          await client
              .delete(uri, headers: headers, body: encoded)
              .timeout(const Duration(seconds: 30)),
        _ => throw ArgumentError('Unsupported mutation method: $method'),
      };
    } on TimeoutException {
      throw const MyNotesError(0);
    } on Object {
      throw const MyNotesError(0);
    }
    if (res.statusCode == 204 || res.bodyBytes.isEmpty) {
      if (res.statusCode >= 200 && res.statusCode < 300) {
        return const <String, dynamic>{};
      }
      throw _errorFromResponse(res);
    }
    if (res.statusCode >= 400) {
      throw _errorFromResponse(res);
    }
    try {
      return Map<String, dynamic>.from(
        jsonDecode(utf8.decode(res.bodyBytes)) as Map,
      );
    } catch (_) {
      throw const MyNotesError(0);
    }
  }

  MyNotesError _errorFromResponse(http.Response res) {
    Map<String, dynamic>? parsed;
    String? msg;
    int? serverRev;
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map) {
        parsed = Map<String, dynamic>.from(decoded);
        final err = parsed['error'];
        if (err is Map) {
          msg = err['message'] as String?;
          final details = err['details'];
          if (details is Map) {
            serverRev = (details['server_revision'] as num?)?.toInt();
          }
        }
        msg ??= parsed['message'] as String?;
        final topDetails = parsed['details'];
        if (topDetails is Map) {
          serverRev ??= (topDetails['server_revision'] as num?)?.toInt();
        }
        serverRev ??= (parsed['server_revision'] as num?)?.toInt();
      }
    } catch (_) {
      // Unstructured error body falls back to status code only.
    }
    if (res.statusCode == 409) {
      return MyNotesConflictError(
        serverRevision: serverRev,
        message: msg,
        details: parsed,
      );
    }
    return MyNotesError(res.statusCode, message: msg, details: parsed);
  }

  /// The file [id] of the account with its name and type, throwing
  /// [MyNotesError] when the request fails or returns a non-200 status.
  Future<({LocalAttachment info, Uint8List bytes})> fetchFile(String id) async {
    final path = '$apiBase/files/${Uri.encodeComponent(id)}';
    final http.Response info;
    final http.Response content;
    try {
      (info, content) = await (
        client.get(Uri.parse(path)).timeout(const Duration(seconds: 20)),
        client
            .get(Uri.parse('$path/content'))
            .timeout(const Duration(seconds: 120)),
      ).wait;
    } on Object {
      throw const MyNotesError(0);
    }
    if (content.statusCode != 200) {
      throw MyNotesError(content.statusCode);
    }
    final meta = info.statusCode == 200
        ? jsonDecode(utf8.decode(info.bodyBytes)) as Map
        : const {};
    final type =
        '${meta['content_type'] ?? content.headers['content-type'] ?? ''}'
            .split(';')
            .first
            .trim()
            .toLowerCase();
    final name = '${meta['filename'] ?? ''}'.trim();
    final bytes = content.bodyBytes;
    return (
      info: LocalAttachment(
        id: id,
        name: name.isEmpty ? id : name,
        type: type.isEmpty ? 'application/octet-stream' : type,
        size: bytes.length,
        path: '',
      ),
      bytes: bytes,
    );
  }

  /// The file [id] of the account with its name and type, or null when the
  /// API does not serve it: the reader then shows the card placeholder.
  Future<({LocalAttachment info, Uint8List bytes})?> file(String id) async {
    try {
      return await fetchFile(id);
    } on Object {
      return null;
    }
  }

  Future<Map<String, dynamic>> _get(Uri uri) async {
    final http.Response res;
    try {
      res = await client.get(uri).timeout(const Duration(seconds: 20));
    } catch (_) {
      throw const MyNotesError(0);
    }
    if (res.statusCode != 200) throw MyNotesError(res.statusCode);
    try {
      return Map<String, dynamic>.from(
        jsonDecode(utf8.decode(res.bodyBytes)) as Map,
      );
    } catch (_) {
      throw const MyNotesError(0);
    }
  }
}

/// The files of one own note in the browser reader: each file downloads
/// once while the reader is open, tracking failures for explicit retry.
final class OwnerNoteMedia extends ChangeNotifier implements NoteMedia {
  OwnerNoteMedia(this.service);

  final MyNotesService service;
  final _files = <String, Future<({LocalAttachment info, Uint8List bytes})?>>{};
  final _failed = <String, int>{};
  bool _disposed = false;

  bool hasFailed(String id) => _failed.containsKey(id);
  bool get hasFailures => _failed.isNotEmpty;
  List<String> get failedFileIds => List<String>.unmodifiable(_failed.keys);
  int? failureStatus(String id) => _failed[id];

  @override
  Future<({LocalAttachment info, Uint8List bytes})?> file(String id) =>
      _files[id] ??= _load(id);

  Future<({LocalAttachment info, Uint8List bytes})?> _load(String id) async {
    try {
      final result = await service.fetchFile(id);
      if (_failed.remove(id) != null && !_disposed) {
        notifyListeners();
      }
      return result;
    } on MyNotesError catch (error) {
      _failed[id] = error.status;
      if (!_disposed) notifyListeners();
      return null;
    } on Object {
      _failed[id] = 0;
      if (!_disposed) notifyListeners();
      return null;
    }
  }

  /// Drops cached error state for [id] so the next read fetches again.
  void retry(String id) {
    _files.remove(id);
    _failed.remove(id);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
