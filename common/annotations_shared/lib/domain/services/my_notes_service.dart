import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/settings.dart';
import '../models/local_note.dart';
import '../models/note_provenance.dart';
import 'read_only_store.dart';

/// One of the signed-in user's notes in the read-only browser list.
class MyNoteSummary {
  const MyNoteSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.published,
    this.createdAt,
    this.revision,
    this.provenance,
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
  );

  final String id;

  /// Empty until the note is named: the list shows "Untitled note".
  final String title;
  final DateTime updatedAt;
  final bool published;

  /// First server receipt, distinct from device-recorded creation.
  final DateTime? createdAt;
  final int? revision;
  final NoteProvenance? provenance;
}

/// One representation of an own note: `original` or `typed`, with its
/// document as the API stores it.
typedef MyNoteDocument = ({int schemaVersion, Map<String, dynamic> document});

/// An own note with its documents, for the browser reader (annotations#86).
class MyNoteDetail {
  const MyNoteDetail({
    required this.summary,
    required this.main,
    required this.documents,
  });

  factory MyNoteDetail.fromJson(Map<String, dynamic> json) {
    final documents = <String, MyNoteDocument>{};
    for (final item in (json['representations'] as List?) ?? const []) {
      if (item is! Map || item['document'] is! Map) continue;
      final name = '${item['representation']}';
      if (name != 'original' && name != 'typed') continue;
      documents[name] = (
        schemaVersion: (item['schema_version'] as num?)?.toInt() ?? 1,
        document: Map<String, dynamic>.from(item['document'] as Map),
      );
    }
    return MyNoteDetail(
      summary: MyNoteSummary.fromJson(json),
      main: '${json['main_representation'] ?? 'original'}',
      documents: documents,
    );
  }

  final MyNoteSummary summary;

  /// The representation the note opens with: `original` or `typed`.
  final String main;

  /// The documents by representation name; empty when the note has none.
  final Map<String, MyNoteDocument> documents;
}

/// A refused or failed call; [status] 0 means no answer.
class MyNotesError implements Exception {
  const MyNotesError(this.status);
  final int status;
  bool get refused => status == 401 || status == 403;
  bool get missing => status == 404;
}

/// The `/me` routes of annotations_api through the gateway, with the
/// session cookies (annotations#38 scope 7: browser My notes, read only;
/// annotations#86: the browser reader of an own note).
class MyNotesService {
  MyNotesService({required this.client, String? apiBase})
    : apiBase = apiBase ?? Settings.current.apiBase;

  final http.Client client;
  final String apiBase;

  /// Every note of the account: the list follows `next_cursor` to its end.
  Future<List<MyNoteSummary>> list() async {
    final notes = <MyNoteSummary>[];
    String? cursor;
    do {
      final body = await _get(
        Uri.parse(
          '$apiBase/me/notes',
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
    await _get(Uri.parse('$apiBase/me/notes/${Uri.encodeComponent(id)}')),
  );

  /// The file [id] of the account with its name and type, throwing
  /// [MyNotesError] when the request fails or returns a non-200 status.
  Future<({LocalAttachment info, Uint8List bytes})> fetchFile(String id) async {
    final path = '$apiBase/me/files/${Uri.encodeComponent(id)}';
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
