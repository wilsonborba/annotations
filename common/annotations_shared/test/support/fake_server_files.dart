import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

/// One file of [FakeServerFiles].
final class FakeServerFile {
  FakeServerFile({
    required this.owner,
    required this.filename,
    required this.contentType,
    required this.size,
    required this.checksum,
  });

  final String owner, filename, contentType, checksum;
  final int size;
  Uint8List? bytes;

  bool get ready => bytes != null;
}

/// The `/me/files` routes of annotations_api for tests (annotations#71):
/// reserve, upload, detail and download for one owner, and the
/// `missing_file` rule that a note names only ready files of its owner
/// (`lib/domain/note_documents.rs`).
final class FakeServerFiles {
  final files = <String, FakeServerFile>{};
  var _seq = 0;

  /// Reservations made, uploads finished and downloads served.
  var reservations = 0, uploads = 0, downloads = 0;

  static const _prefix = '/apps/annotations/v1';

  static http.Response _json(Object body, int status) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );

  static http.Response _error(int status, String code) =>
      _json({'code': code, 'error': code}, status);

  Map<String, Object?> _view(String id, FakeServerFile f) => {
    'file_id': id,
    'filename': f.filename,
    'content_type': f.contentType,
    'size': f.size,
    'checksum': f.checksum,
    'purpose': 'attachment',
    'status': f.ready ? 'ready' : 'reserved',
  };

  /// The answer of a files route for [owner], or null for another route.
  http.Response? handle(
    http.Request req,
    Map<String, dynamic>? body, {
    required String owner,
  }) {
    var path = req.url.path;
    if (path.startsWith(_prefix)) path = path.substring(_prefix.length);
    if (req.method == 'POST' && path == '/me/files') {
      final b = body ?? const {};
      final id = 'srv_file_${++_seq}';
      files[id] = FakeServerFile(
        owner: owner,
        filename: '${b['filename']}',
        contentType: '${b['content_type']}',
        size: b['size'] as int,
        checksum: '${b['checksum']}',
      );
      reservations++;
      return _json(_view(id, files[id]!), 201);
    }
    final match = RegExp(r'^/me/files/([^/]+)(/content)?$').firstMatch(path);
    if (match == null) return null;
    final id = match.group(1)!;
    final file = files[id];
    if (file == null || file.owner != owner) return _error(404, 'not_found');
    final content = match.group(2) != null;
    if (req.method == 'PUT' && content) {
      if (req.headers['content-type'] != file.contentType) {
        return _error(422, 'content_type_mismatch');
      }
      if (req.bodyBytes.length != file.size) {
        return _error(422, 'size_mismatch');
      }
      if (sha256.convert(req.bodyBytes).toString() != file.checksum) {
        return _error(422, 'checksum_mismatch');
      }
      file.bytes = Uint8List.fromList(req.bodyBytes);
      uploads++;
      return _json(_view(id, file), 200);
    }
    if (req.method == 'GET' && content) {
      if (!file.ready) return _error(409, 'file_not_ready');
      downloads++;
      return http.Response.bytes(
        file.bytes!,
        200,
        headers: {'content-type': file.contentType},
      );
    }
    if (req.method == 'GET') return _json(_view(id, file), 200);
    return null;
  }

  /// 422 `missing_file` when [body] names a file that is not a ready file of
  /// [owner], as the API answers a note save; null when every file is ready.
  http.Response? checkNote(
    Map<String, dynamic>? body, {
    required String owner,
  }) {
    String? missing;
    void visit(Object? value) {
      if (missing != null) return;
      if (value is Map) {
        for (final MapEntry(:key, :value) in value.entries) {
          if ((key == 'file_id' || key == 'preview_file_id') &&
              value is String) {
            final file = files[value];
            if (file == null || file.owner != owner || !file.ready) {
              missing = value;
            }
          } else {
            visit(value);
          }
        }
      } else if (value is List) {
        value.forEach(visit);
      }
    }

    visit(body);
    if (missing == null) return null;
    return _json({
      'code': 'invalid_request',
      'error': 'missing_file: The file does not exist',
    }, 422);
  }
}
