import 'package:crypto/crypto.dart';

import '../../dal/remote/api_adapter.dart';

enum InstantSharingState {
  connecting,
  sharing,
  shared,
  connectionLost,
  expired,
}

final class InstantRuleError implements Exception {
  final String code;
  final String message;

  const InstantRuleError(this.code, this.message);

  @override
  String toString() => '$code: $message';
}

final class InstantConflictDraft {
  final String itemId;
  final int attemptedRevision;
  final String? keptText;
  final Map<String, Object?> rejectedPayload;

  const InstantConflictDraft({
    required this.itemId,
    required this.attemptedRevision,
    required this.keptText,
    required this.rejectedPayload,
  });
}

final class InstantUploadAllowance {
  final int maxFileBytes;
  final int usedBytes;
  final int maxTotalBytes;

  const InstantUploadAllowance({
    required this.maxFileBytes,
    required this.usedBytes,
    required this.maxTotalBytes,
  });

  int get remainingBytes =>
      maxTotalBytes > usedBytes ? maxTotalBytes - usedBytes : 0;

  bool canUpload(int sizeBytes) =>
      sizeBytes <= maxFileBytes && sizeBytes <= remainingBytes;
}

final class InstantUploadedFile {
  final String fileId;
  final String name;
  final int sizeBytes;
  final bool ready;

  const InstantUploadedFile({
    required this.fileId,
    required this.name,
    required this.sizeBytes,
    required this.ready,
  });
}

/// Client-side Instant room adapter and state machine (annotations#43).
/// No login, no history, fixed expiry with no extension or Note conversion.
class InstantRoomService {
  final ApiAdapter api;
  String? roomCode;
  DateTime? expiresAt;
  InstantSharingState state = InstantSharingState.connecting;

  final Map<String, Map<String, Object?>> items = {};

  /// The page settings of the room document, as the server last sent them.
  Map<String, Object?> page = const {
    'width': 1000,
    'background': {'kind': 'blank'},
  };

  /// The room document as the server last accepted it: page and items in
  /// server order (annotations#44).
  Map<String, Object?> get document => {
    'page': page,
    'items': [for (final it in items.values) it],
  };
  final Map<String, int> itemRevisions = {};
  final List<InstantConflictDraft> conflicts = [];
  final List<Map<String, Object?>> pendingEdits = [];
  final List<InstantUploadedFile> files = [];

  /// The files of the room as the server lists them, by id: filename,
  /// content_type, size_bytes and preview (annotations#44).
  final Map<String, Map<String, Object?>> roomFiles = {};

  InstantUploadAllowance allowance = const InstantUploadAllowance(
    maxFileBytes: 10 * 1024 * 1024,
    usedBytes: 0,
    maxTotalBytes: 50 * 1024 * 1024,
  );

  bool get hasHistory => false;
  bool get canExtend => false;
  bool get canConvertToNote => false;
  bool get canEdit =>
      state == InstantSharingState.sharing ||
      state == InstantSharingState.shared;

  InstantRoomService(this.api);

  /// Binds every operation to this room generation, independently of device clock.
  Map<String, String> get generationHeaders => {
    if (expiresAt != null)
      'x-room-expires-at': '${expiresAt!.millisecondsSinceEpoch ~/ 1000}',
  };

  Future<Map<String, dynamic>> _request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    Map<String, String>? headers,
  }) => api.request(
    path,
    method: method,
    body: body,
    headers: {...?headers, ...generationHeaders},
  );

  /// Encodes integer coordinate/dimension fields as true integers so web Dart
  /// never sends fractional floats where the server expects integers (#20/#43).
  static Map<String, Object?> normalizeIntegerFields(
    Map<String, Object?> item,
  ) {
    const intKeys = {'x', 'y', 'width', 'height', 'level', 'revision', 'size'};
    final out = Map<String, Object?>.from(item);
    for (final k in intKeys) {
      final v = out[k];
      if (v is num) out[k] = v.toInt();
    }
    return out;
  }

  int revision = 0;

  Future<void> createRoom({
    String code = 'ROOM12',
    int schemaVersion = 1,
    Map<String, Object?>? document,
  }) async {
    state = InstantSharingState.connecting;
    expiresAt = null; // Explicit creation starts a new generation.
    final resp = await _request(
      '/instant/$code',
      method: 'PUT',
      body: {
        'schema_version': schemaVersion,
        'document':
            document ??
            const {
              'page': {
                'width': 1000,
                'background': {'kind': 'blank'},
              },
              'items': [],
            },
      },
    );
    _applyRoomState(resp);
    state = InstantSharingState.shared;
  }

  Future<void> joinRoom(String codeOrLink) async {
    final code = codeOf(codeOrLink);
    state = InstantSharingState.connecting;
    try {
      final resp = await _request('/instant/$code', method: 'GET');
      _applyRoomState(resp);
      state = InstantSharingState.shared;
    } on ApiError catch (err) {
      if (err.status == 410) {
        expire();
        return;
      }
      state = InstantSharingState.connectionLost;
      rethrow;
    }
  }

  /// The room code in a typed code or a pasted room link.
  static String codeOf(String codeOrLink) {
    final trimmed = codeOrLink.trim();
    final uri = Uri.tryParse(trimmed);
    final segments = uri?.pathSegments.where((s) => s.isNotEmpty);
    if (segments != null && segments.isNotEmpty) return segments.last;
    return trimmed;
  }

  /// The server rule for a room code: 1 to 100 of A to Z, a to z, 0 to 9,
  /// hyphen or underscore. Other codes are refused before any request.
  static bool isValidCode(String code) =>
      RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(code);

  void _applyRoomState(Map<String, dynamic> resp) {
    roomCode = '${resp['code'] ?? roomCode ?? ''}';
    if (resp['revision'] is num) {
      revision = (resp['revision'] as num).toInt();
    }
    DateTime? incomingExpiry;
    final rawExp = resp['expires_at'];
    if (rawExp is num) {
      incomingExpiry = DateTime.fromMillisecondsSinceEpoch(
        rawExp.toInt() * 1000,
        isUtc: true,
      );
    } else if (rawExp is String) {
      incomingExpiry = DateTime.tryParse(rawExp);
    }
    if (expiresAt != null &&
        incomingExpiry != null &&
        !expiresAt!.isAtSameMomentAs(incomingExpiry)) {
      expire();
      throw ApiError(
        410,
        'room_expired: A replacement room has a new lifetime',
      );
    }
    expiresAt = incomingExpiry ?? expiresAt;
    final doc = resp['document'];
    if (doc is Map && doc['page'] is Map) {
      page = Map<String, Object?>.from(doc['page'] as Map);
    }
    final rawItems =
        (doc is Map ? doc['items'] as List? : null) ??
        (resp['items'] as List?) ??
        const [];
    final revMap = (resp['item_revisions'] as Map?) ?? const {};
    items.clear();
    itemRevisions.clear();
    for (final raw in rawItems) {
      final map = Map<String, Object?>.from(raw as Map);
      final id = '${map['id']}';
      items[id] = map;
      final r = revMap[id] ?? map['item_revision'];
      itemRevisions[id] = (r as num?)?.toInt() ?? 1;
    }
    if (resp['files'] case final List list) {
      roomFiles
        ..clear()
        ..addEntries([
          for (final f in list)
            if (f is Map && f['id'] != null)
              MapEntry('${f['id']}', Map<String, Object?>.from(f)),
        ]);
    }
    if (resp['max_file_bytes'] is num || resp['max_ip_bytes'] is num) {
      allowance = InstantUploadAllowance(
        maxFileBytes:
            (resp['max_file_bytes'] as num?)?.toInt() ?? allowance.maxFileBytes,
        usedBytes: allowance.usedBytes,
        maxTotalBytes:
            (resp['max_ip_bytes'] as num?)?.toInt() ?? allowance.maxTotalBytes,
      );
    } else if (resp['allowance'] is Map) {
      final a = Map<String, dynamic>.from(resp['allowance'] as Map);
      allowance = InstantUploadAllowance(
        maxFileBytes:
            (a['max_file_bytes'] as num?)?.toInt() ?? allowance.maxFileBytes,
        usedBytes: (a['used_bytes'] as num?)?.toInt() ?? 0,
        maxTotalBytes:
            (a['max_total_bytes'] as num?)?.toInt() ?? allowance.maxTotalBytes,
      );
    }
  }

  void markDisconnected() {
    if (state == InstantSharingState.expired) return;
    state = InstantSharingState.connectionLost;
  }

  /// Stops edits, sharing, uploads and downloads and clears temporary content.
  void expire() {
    state = InstantSharingState.expired;
    items.clear();
    itemRevisions.clear();
    pendingEdits.clear();
    conflicts.clear();
    files.clear();
    roomFiles.clear();
  }

  /// Commits a completed item edit (never called during an unfinished gesture).
  Future<bool> sendCompletedEdit(
    Map<String, Object?> rawItem, {
    bool isGestureInProgress = false,
  }) async {
    if (isGestureInProgress || !canEdit || roomCode == null) {
      if (state == InstantSharingState.connectionLost) {
        pendingEdits.add(rawItem);
      }
      return false;
    }

    final item = normalizeIntegerFields(rawItem);
    final id = '${item['id']}';
    final expectedRev = itemRevisions[id] ?? 0;
    final isNew = expectedRev == 0;

    state = InstantSharingState.sharing;
    try {
      final resp = await _request(
        isNew ? '/instant/$roomCode/items' : '/instant/$roomCode/items/$id',
        method: isNew ? 'POST' : 'PUT',
        body: {'expected_revision': expectedRev, 'item': item},
      );
      if (state == InstantSharingState.expired) return false;
      if (resp['document'] is Map || resp['item_revisions'] is Map) {
        _applyRoomState(resp);
      } else {
        items[id] = item;
        itemRevisions[id] =
            (resp['item_revision'] as num?)?.toInt() ?? (expectedRev + 1);
      }
      state = InstantSharingState.shared;
      return true;
    } on ApiError catch (err) {
      if (state == InstantSharingState.expired) return false;
      if (err.status == 410) {
        expire();
        return false;
      }
      if (err.status == 409) {
        final spans = item['spans'] as List?;
        final keptText = spans == null
            ? item['text'] as String?
            : spans.map((s) => s is Map ? '${s['text'] ?? ''}' : '$s').join();
        conflicts.add(
          InstantConflictDraft(
            itemId: id,
            attemptedRevision: expectedRev,
            keptText: keptText,
            rejectedPayload: item,
          ),
        );
        final details = err.details;
        if (details != null && details['current_item'] is Map) {
          items[id] = Map<String, Object?>.from(details['current_item'] as Map);
          if (details['item_revision'] is num) {
            itemRevisions[id] = (details['item_revision'] as num).toInt();
          }
          if (details['revision'] is num) {
            revision = (details['revision'] as num).toInt();
          }
          state = InstantSharingState.shared;
        } else {
          // Refresh from server state before any retry (no blind replay).
          await joinRoom(roomCode!);
        }
        return false;
      }
      if (err.status == 400 || err.status == 422) {
        state = InstantSharingState.shared;
        throw InstantRuleError('rule_rejected', err.message);
      }
      state = InstantSharingState.connectionLost;
      pendingEdits.add(item);
      rethrow;
    }
  }

  /// Reads the current room state (annotations#44). A 410 expires the room;
  /// another failure marks the connection as lost and rethrows.
  Future<void> refresh() async {
    final code = roomCode;
    if (code == null || state == InstantSharingState.expired) return;
    try {
      final response = await _request('/instant/$code', method: 'GET');
      if (state == InstantSharingState.expired) return;
      _applyRoomState(response);
      state = InstantSharingState.shared;
    } on ApiError catch (err) {
      if (state == InstantSharingState.expired) return;
      if (err.status == 410) {
        expire();
        return;
      }
      markDisconnected();
      rethrow;
    } on Object {
      markDisconnected();
      rethrow;
    }
  }

  /// Writes one ungrouped item: `POST /items` when it is new (revision 0),
  /// `PUT /items/{id}` otherwise. [expected] is the item revision the change
  /// was made on, so the server refuses it when someone changed the item
  /// since (no silent overwrite, C1.5).
  Future<void> writeItem(Map<String, Object?> item, {required int expected}) {
    final id = '${item['id']}';
    return _edit(
      expected == 0 ? '/items' : '/items/$id',
      expected == 0 ? 'POST' : 'PUT',
      itemId: id,
      body: {
        'expected_revision': expected,
        'item': normalizeIntegerFields(item),
      },
    );
  }

  /// Deletes one ungrouped item made on item revision [expected] (If-Match).
  Future<void> deleteItem(String id, {required int expected}) => _edit(
    '/items/$id',
    'DELETE',
    itemId: id,
    headers: {'if-match': '"$expected"'},
  );

  /// Applies one room operation (`PATCH /instant/{code}`) made on room
  /// revision [expected]: needed for groups, their members and the page.
  Future<void> patchRoom(
    Map<String, Object?> operation, {
    required int expected,
  }) => _edit(
    '',
    'PATCH',
    body: {'expected_revision': expected, 'operation': operation},
  );

  /// A stale item write (409) updates the mirror with the server's current
  /// item, or removes it when the server says it was deleted.
  Future<void> _edit(
    String path,
    String method, {
    String? itemId,
    Map<String, Object?>? body,
    Map<String, String>? headers,
  }) async {
    final code = roomCode;
    if (code == null || !canEdit) {
      throw StateError('Cannot edit while room is $state');
    }
    state = InstantSharingState.sharing;
    try {
      final response = await _request(
        '/instant/$code$path',
        method: method,
        body: body,
        headers: headers,
      );
      if (state == InstantSharingState.expired) return;
      _applyRoomState(response);
      state = InstantSharingState.shared;
    } on ApiError catch (err) {
      if (state == InstantSharingState.expired) return;
      if (err.status == 410) {
        expire();
        rethrow;
      }
      if (err.status == 409) {
        final details = err.details ?? const {};
        if (itemId != null && details.containsKey('item_revision')) {
          if (details['current_item'] case final Map current) {
            items[itemId] = Map<String, Object?>.from(current);
          } else {
            items.remove(itemId);
          }
          if (details['item_revision'] case final num rev) {
            itemRevisions[itemId] = rev.toInt();
          }
          if (details['revision'] case final num rev) revision = rev.toInt();
        }
        state = InstantSharingState.shared;
        rethrow;
      }
      if (err.status == 400 || err.status == 422) {
        state = InstantSharingState.shared;
        rethrow;
      }
      markDisconnected();
      rethrow;
    } on Object {
      markDisconnected();
      rethrow;
    }
  }

  /// Two-stage upload: reserves via `POST /instant/{code}/files`, then uploads
  /// raw bytes via [uploadBytes] (to `PUT /instant/{code}/files/{id}/content`).
  /// Failed uploads are never marked ready.
  Future<InstantUploadedFile> uploadFile({
    required String name,
    String contentType = 'application/octet-stream',
    required int sizeBytes,
    required Future<void> Function(String uploadId) uploadBytes,
    String? checksum,
    List<int>? bytes,
  }) async {
    if (!canEdit || roomCode == null) {
      throw StateError('Cannot upload while room is $state');
    }
    if (!allowance.canUpload(sizeBytes)) {
      throw const InstantRuleError(
        'allowance_exceeded',
        'File exceeds single-file limit or room allowance.',
      );
    }

    final resolvedChecksum =
        checksum ?? sha256.convert(bytes ?? const <int>[]).toString();
    final Map<String, dynamic> staged;
    try {
      staged = await _request(
        '/instant/$roomCode/files',
        method: 'POST',
        body: {
          'filename': name,
          'content_type': contentType,
          'size': sizeBytes,
          'checksum': resolvedChecksum,
        },
      );
    } on ApiError catch (error) {
      if (error.status == 410) expire();
      rethrow;
    }
    if (!canEdit) {
      throw StateError('Cannot upload while room is $state');
    }
    final fileId = '${staged['id'] ?? staged['file_id']}';
    try {
      await uploadBytes(fileId);
      if (!canEdit) {
        throw StateError('Cannot finish upload while room is $state');
      }
      final uploaded = InstantUploadedFile(
        fileId: fileId,
        name: name,
        sizeBytes: sizeBytes,
        ready: true,
      );
      files.add(uploaded);
      allowance = InstantUploadAllowance(
        maxFileBytes: allowance.maxFileBytes,
        usedBytes: allowance.usedBytes + sizeBytes,
        maxTotalBytes: allowance.maxTotalBytes,
      );
      return uploaded;
    } catch (error) {
      if (error is ApiError && error.status == 410) expire();
      // Never leave a failed upload looking ready.
      if (state != InstantSharingState.expired) {
        files.add(
          InstantUploadedFile(
            fileId: fileId,
            name: name,
            sizeBytes: sizeBytes,
            ready: false,
          ),
        );
      }
      rethrow;
    }
  }
}
