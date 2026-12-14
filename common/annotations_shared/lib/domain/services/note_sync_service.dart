import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../models/local_note.dart';
import '../models/note_provenance.dart';
import '../models/note_document.dart';
import '../../dal/remote/api_adapter.dart';
import '../../dal/remote/io_errors.dart';
import 'catalog_persistence.dart';
import 'installed_account.dart';
import 'local_note_store.dart';
import 'sync_operation.dart';

export 'local_note_store.dart'
    show AutoSyncMetadataStore, DeletableLocalNoteStore;

class AccountOwnershipException implements Exception {
  final String message;
  AccountOwnershipException(this.message);
  @override
  String toString() => message;
}

class CloudIdentityException implements Exception {
  final String message;
  CloudIdentityException(this.message);
  @override
  String toString() => message;
}

enum PublicationRepresentation {
  original('original'),
  typed('typed'),
  both('both');

  const PublicationRepresentation(this.code);
  final String code;
}

/// Policy controlling how `409 Conflict` sync collisions are resolved.
enum SyncConflictPolicy {
  mostRecent('most_recent'),
  ask('ask'),
  overrideCloud('override_cloud'),
  pullCloud('pull_cloud');

  const SyncConflictPolicy(this.storageKey);

  final String storageKey;

  static SyncConflictPolicy fromStorage(String? raw) => values.firstWhere(
    (v) => v.storageKey == raw,
    orElse: () => SyncConflictPolicy.mostRecent,
  );
}

/// Resolution chosen for a single sync conflict.
enum SyncConflictResolution { overrideCloud, pullCloud }

/// Metadata presented to the user when [SyncConflictPolicy.ask] prompts.
final class SyncConflictInfo {
  const SyncConflictInfo({
    required this.noteTitle,
    required this.localUpdatedAt,
    this.serverUpdatedAt,
    required this.serverRevision,
  });

  final String noteTitle;
  final DateTime localUpdatedAt;
  final DateTime? serverUpdatedAt;
  final int serverRevision;
}

/// User selection returned by the sync conflict dialog.
final class SyncConflictChoice {
  const SyncConflictChoice({
    required this.resolution,
    this.rememberForNextSync = false,
  });

  final SyncConflictResolution resolution;
  final bool rememberForNextSync;
}

/// Optional handler invoked when [SyncConflictPolicy.ask] hits a conflict.
typedef SyncConflictPrompter =
    Future<SyncConflictChoice?> Function(SyncConflictInfo info);

final class SyncResult {
  final bool isConflict;
  final bool isCancelled;
  final SyncConflictResolution? resolution;
  final LocalNote localNote;
  final LocalNote? conflictCopy;
  final int? serverRevision;

  const SyncResult.synced({
    required this.localNote,
    this.serverRevision,
    this.resolution,
    this.isConflict = false,
  }) : isCancelled = false,
       conflictCopy = null;

  const SyncResult.cancelled({required this.localNote, this.serverRevision})
    : isConflict = true,
      isCancelled = true,
      resolution = null,
      conflictCopy = null;
}

final class PublicationResult {
  final bool published;
  final int restrictedEmbedCount;
  final Map<String, dynamic>? response;

  const PublicationResult({
    required this.published,
    required this.restrictedEmbedCount,
    this.response,
  });
}

final class ServerPublicationState {
  const ServerPublicationState({
    required this.published,
    required this.revision,
  });

  final bool published;
  final int revision;
}

/// Why a cloud action failed, for the user (annotations#71): a message key,
/// and the server message when the server refused the request.
({String key, String? detail}) describeCloudFailure(Object error) =>
    switch (error) {
      ApiError(status: 401 || 403) => (key: 'cloudSignInAgain', detail: null),
      ApiError(status: 413) => (key: 'cloudTooLarge', detail: null),
      ApiError(:final details?) when details['code'] == 'file_too_large' => (
        key: 'cloudTooLarge',
        detail: null,
      ),
      ApiError(status: >= 500) => (key: 'cloudUnavailable', detail: null),
      ApiError(:final message) => (key: 'cloudRefused', detail: message),
      final e when isIoNetworkException(e) => (
        key: 'cloudOffline',
        detail: null,
      ),
      http.ClientException() ||
      TimeoutException() => (key: 'cloudOffline', detail: null),
      _ => (key: 'cloudFailed', detail: null),
    };

/// Counts non-public/restricted embedded cards (`reports_embed`, `task_card`, `quiz_card`)
/// in [document] before publishing (annotations_api `lib/domain/publication.rs`).
int countRestrictedEmbeds(NoteDocument document) {
  const embedKinds = {
    'reports_embed',
    'report_embed',
    'task_card',
    'quiz_card',
  };
  var count = 0;
  void visit(Object? v) {
    if (v is Map) {
      final kind = '${v['kind'] ?? v['type'] ?? ''}';
      if (embedKinds.contains(kind)) {
        if (v['restricted'] == true ||
            '${v['visibility'] ?? 'restricted'}' != 'public') {
          count++;
        }
      }
      for (final val in v.values) {
        visit(val);
      }
    } else if (v is List) {
      for (final item in v) {
        visit(item);
      }
    }
  }

  visit(document.toJson());
  return count;
}

/// Explicit per-note sync, publication, account binding, deletion scopes, and
/// headless typed-note API operations aligned with `annotations_api/lib/presentation/notes.rs`
/// and `lib/domain/publication.rs` (annotations#37).
class NoteSyncService {
  final LocalNoteStore store;
  final ApiAdapter api;

  NoteSyncService({required this.store, required this.api});

  /// Returns only notes visible to [accountId]: unbound local notes (`accountId == null`)
  /// plus notes bound to [accountId]. Another account's notes are never exposed.
  Future<List<LocalNote>> notesForAccount(String? accountId) async {
    final all = await store.notes();
    return [
      for (final n in all)
        if (n.accountId == null ||
            (accountId != null && n.accountId == accountId))
          n,
    ];
  }

  Future<int>? _pulling;

  /// Brings the account's cloud notes to this device (annotations#85). A
  /// cloud note that this device does not hold is saved here, bound to the
  /// account and with its files. A held note that is unchanged here takes
  /// a newer cloud version. A note changed here keeps its change: the next
  /// explicit sync settles it. Private notes come down like all others,
  /// because the list holds only the notes of this account. Only the main
  /// representation comes down; a Typed copy needs the transcription data
  /// of the device that made it. A note removed from this device stays
  /// removed here. Returns the number of notes added or
  /// updated. A pull that runs already is shared. [isOpen] names the notes
  /// open in an editor; a pull never replaces them.
  Future<int> pullAccountNotes(
    String accountId, {
    bool Function(String id)? isOpen,
  }) {
    final running = _pulling;
    if (running != null) return running;
    final pull = _pull(
      accountId,
      isOpen ?? (_) => false,
    ).whenComplete(() => _pulling = null);
    return _pulling = pull;
  }

  Future<int> _pull(String accountId, bool Function(String id) isOpen) async {
    final removed = store is RemovedCloudNoteStore
        ? await (store as RemovedCloudNoteStore).removedCloudNotes(accountId)
        : const <String>{};
    final held = <String, LocalNote>{};
    final ids = <String>{};
    for (final note in await store.notes()) {
      ids.add(note.id);
      final serverId = note.serverNoteId;
      if (serverId != null &&
          note.accountId == accountId &&
          note.transcriptionSourceNoteId == null) {
        held[serverId] = note;
      }
    }
    var changed = 0;
    final seenServerIds = <String>{};
    String? cursor;
    do {
      final page = await api.request('/me/notes', query: {'cursor': ?cursor});
      for (final raw in (page['items'] as List?) ?? const []) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final serverId = '${item['note_id'] ?? ''}';
        if (serverId.isEmpty) continue;
        seenServerIds.add(serverId);
        final local = held[serverId];
        if (local == null) {
          // Removed from this device: it stays removed here.
          if (removed.contains(serverId)) continue;
          final clientId = '${item['client_note_id'] ?? ''}';
          // A note with this id is here already (made on this device, or an
          // earlier pull that stopped): an explicit sync recovers it.
          if (clientId.isEmpty || ids.contains(clientId)) continue;
          await _pullNew(serverId, clientId, accountId);
          ids.add(clientId);
          changed++;
        } else {
          final serverAutoSync = item.containsKey('auto_sync_enabled')
              ? item['auto_sync_enabled'] == true
              : null;
          if (serverAutoSync != null &&
              serverAutoSync != local.autoSyncEnabled &&
              store is AutoSyncMetadataStore) {
            await (store as AutoSyncMetadataStore).setAutoSync(
              local.id,
              serverAutoSync,
            );
            changed++;
          }
          if (local.syncState == LocalSyncState.synced &&
              await _pullUpdate(local, item, accountId, isOpen)) {
            changed++;
          }
        }
      }
      final next = page['next_cursor'];
      cursor = next is String && next.isNotEmpty ? next : null;
    } while (cursor != null);

    // Propagate cloud deletions (Delete everywhere) to other synced devices
    // only after the complete unfiltered list sweep succeeded cleanly.
    if (store is DeletableLocalNoteStore) {
      final deletable = store as DeletableLocalNoteStore;
      for (final entry in held.entries) {
        final serverId = entry.key;
        final local = entry.value;
        if (seenServerIds.contains(serverId)) continue;
        if (local.isConflictCopy ||
            local.syncState != LocalSyncState.synced ||
            isOpen(local.id)) {
          continue;
        }
        await deletable.deleteNote(local.id);
        changed++;
      }
    }
    return changed;
  }

  static String? _normalizeTitle(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<Map<String, dynamic>> _serverNote(String serverId) =>
      api.request('/me/notes/${Uri.encodeComponent(serverId)}');

  Future<void> _pullNew(
    String serverId,
    String clientId,
    String accountId,
  ) async {
    final detail = await _serverNote(serverId);
    final main = detail['main_representation'] == 'typed'
        ? DocumentFamily.typed
        : DocumentFamily.original;
    final (schema, fileDoc) = _extractServerConflictDocument(
      detail,
      DocumentSchema(main.schemaName, 1),
    );
    final document = await _withLocalFiles(fileDoc, accountId: accountId);
    await store.save(
      LocalNoteDraft(
        id: clientId,
        imported: true,
        provenance: NoteProvenance.fromJson(detail['provenance']),
        schema: schema,
        document: document,
        title: _normalizeTitle(detail['title']),
        accountId: accountId,
        autoSyncEnabled: detail['auto_sync_enabled'] == true,
      ),
    );
    await _markPulled(clientId, detail, accountId, serverId);
  }

  /// True when the cloud copy of [local] changed and this device took it.
  Future<bool> _pullUpdate(
    LocalNote local,
    Map<String, dynamic> item,
    String accountId,
    bool Function(String id) isOpen,
  ) async {
    final serverId = local.serverNoteId!;
    final (original, typed) = _parseRevisions(item);
    final current = local.schema.family == DocumentFamily.typed
        ? (typed, local.serverTypedRevisionId)
        : (original, local.serverOriginalRevisionId);
    final revision = (item['revision'] as num?)?.toInt();
    if (isOpen(local.id)) return false;
    if (current.$1 == null || current.$1 == current.$2) {
      if (item.containsKey('title')) {
        final remoteTitle = _normalizeTitle(item['title']);
        final localTitle = _normalizeTitle(local.title);
        if (remoteTitle != localTitle) {
          final now = await store.load(local.id);
          if (now != null &&
              now.syncState == LocalSyncState.synced &&
              now.revision == local.revision &&
              !isOpen(local.id)) {
            await store.save(
              LocalNoteDraft(
                id: local.id,
                imported: true,
                provenance:
                    NoteProvenance.fromJson(item['provenance']) ??
                    local.provenance,
                schema: local.schema,
                document: local.document,
                title: remoteTitle,
                accountId: accountId,
                studySource: local.studySource,
                autoSyncEnabled: item.containsKey('auto_sync_enabled')
                    ? item['auto_sync_enabled'] == true
                    : now.autoSyncEnabled,
              ),
            );
            await store.setSync(
              local.id,
              state: LocalSyncState.synced,
              accountId: accountId,
              serverNoteId: serverId,
              serverRevision: revision ?? local.serverRevision,
              serverOriginalRevisionId:
                  original ?? local.serverOriginalRevisionId,
              serverTypedRevisionId: typed ?? local.serverTypedRevisionId,
              autoSyncEnabled: item.containsKey('auto_sync_enabled')
                  ? item['auto_sync_enabled'] == true
                  : null,
            );
            return true;
          }
        }
      }
      // The document is the same; only keep the If-Match of the next sync.
      final serverAutoSync = item.containsKey('auto_sync_enabled')
          ? item['auto_sync_enabled'] == true
          : null;
      if ((revision != null && revision != local.serverRevision) ||
          (serverAutoSync != null && serverAutoSync != local.autoSyncEnabled)) {
        await store.setSync(
          local.id,
          state: LocalSyncState.synced,
          accountId: accountId,
          serverNoteId: serverId,
          serverRevision: revision ?? local.serverRevision,
          serverOriginalRevisionId: local.serverOriginalRevisionId,
          serverTypedRevisionId: local.serverTypedRevisionId,
          autoSyncEnabled: serverAutoSync,
        );
      }
      return false;
    }
    final detail = await _serverNote(serverId);
    final (schema, fileDoc) = _extractServerConflictDocument(
      detail,
      local.schema,
    );
    final document = await _withLocalFiles(fileDoc, accountId: accountId);
    // The note may have changed here while the cloud copy came down.
    final now = await store.load(local.id);
    if (now == null ||
        now.syncState != LocalSyncState.synced ||
        now.revision != local.revision ||
        isOpen(local.id)) {
      return false;
    }
    await store.save(
      LocalNoteDraft(
        id: local.id,
        imported: true,
        provenance: NoteProvenance.fromJson(detail['provenance']),
        schema: schema,
        document: document,
        title: detail.containsKey('title')
            ? _normalizeTitle(detail['title'])
            : local.title,
        accountId: accountId,
        studySource: local.studySource,
        autoSyncEnabled: detail.containsKey('auto_sync_enabled')
            ? detail['auto_sync_enabled'] == true
            : now.autoSyncEnabled,
      ),
    );
    await _markPulled(local.id, detail, accountId, serverId);
    return true;
  }

  Future<void> _markPulled(
    String id,
    Map<String, dynamic> detail,
    String accountId,
    String serverId,
  ) async {
    final (original, typed) = _parseRevisions(detail);
    await store.setSync(
      id,
      state: LocalSyncState.synced,
      accountId: accountId,
      serverNoteId: serverId,
      serverRevision: (detail['revision'] as num?)?.toInt(),
      serverOriginalRevisionId: original,
      serverTypedRevisionId: typed,
      autoSyncEnabled: detail.containsKey('auto_sync_enabled')
          ? detail['auto_sync_enabled'] == true
          : null,
    );
  }

  void _requireOwner(LocalNote note, String accountId) {
    if (note.accountId != null && note.accountId != accountId) {
      throw AccountOwnershipException(
        'Note ${note.id} is bound to another account and cannot be taken over.',
      );
    }
  }

  static (String?, String?) _parseRevisions(Map<String, dynamic> payload) {
    String? original;
    String? typed;
    final list = payload['revisions'] ?? payload['representations'];
    if (list is List) {
      for (final item in list) {
        if (item is! Map) continue;
        final rep = item['representation'] as String?;
        final revId = item['revision_id'] as String?;
        if (revId == null || revId.isEmpty) continue;
        if (rep == 'original') original = revId;
        if (rep == 'typed') typed = revId;
      }
    } else if (list is Map) {
      final origVal = list['original'];
      final typedVal = list['typed'];
      if (origVal is String && origVal.isNotEmpty) original = origVal;
      if (typedVal is String && typedVal.isNotEmpty) typed = typedVal;
    }
    return (original, typed);
  }

  static String _requireServerNoteId(Map<String, dynamic> payload) {
    final id = payload['note_id'];
    if (id is String && id.isNotEmpty) return id;
    throw CloudIdentityException('Server response is missing note_id.');
  }

  static (DocumentSchema, NoteDocument) _extractServerConflictDocument(
    Map<String, dynamic> serverResp,
    DocumentSchema fallbackSchema,
  ) {
    final rawReps = serverResp['representations'] ?? serverResp['revisions'];
    if (rawReps is List && rawReps.isNotEmpty) {
      final preferredRep = fallbackSchema.family == DocumentFamily.typed
          ? 'typed'
          : 'original';
      final mainRep = serverResp['main_representation'] as String?;
      Map<String, dynamic>? chosen;
      for (final item in rawReps) {
        if (item is! Map) continue;
        final map = Map<String, dynamic>.from(item);
        if (map['document'] is! Map && map['payload'] is! Map) continue;
        if (map['representation'] == preferredRep) {
          chosen = map;
          break;
        }
        chosen ??= (mainRep != null && map['representation'] == mainRep)
            ? map
            : null;
      }
      chosen ??= rawReps
          .whereType<Map>()
          .map(Map<String, dynamic>.from)
          .firstWhere(
            (m) => m['document'] is Map || m['payload'] is Map,
            orElse: () => <String, dynamic>{},
          );
      final rawChosenDoc = chosen['document'] ?? chosen['payload'];
      if (rawChosenDoc is Map) {
        final rep = '${chosen['representation'] ?? 'original'}';
        final schemaName = rep == 'typed'
            ? DocumentFamily.typed.schemaName
            : DocumentFamily.original.schemaName;
        final schemaVersion =
            (chosen['schema_version'] as num?)?.toInt() ??
            fallbackSchema.version;
        final serverSchema = DocumentSchema(schemaName, schemaVersion);
        final serverDoc = NoteDocument.fromJson(
          Map<String, dynamic>.from(rawChosenDoc),
          schema: serverSchema,
        );
        return (serverSchema, serverDoc);
      }
    }

    final rawSchema = (serverResp['schema'] as Map?) ?? const {};
    final serverSchema = DocumentSchema(
      '${rawSchema['name'] ?? fallbackSchema.name}',
      (rawSchema['version'] as num?)?.toInt() ?? fallbackSchema.version,
    );
    final serverDoc = NoteDocument.fromJson(
      Map<String, dynamic>.from(serverResp['document'] as Map),
      schema: serverSchema,
    );
    return (serverSchema, serverDoc);
  }

  Future<LocalNote> _recoverMappingByClientId(
    LocalNote note,
    String accountId,
  ) async {
    String? cursor;
    while (true) {
      final resp = await api.request(
        '/me/notes',
        method: 'GET',
        query: {'limit': '100', 'cursor': ?cursor},
      );
      final items = (resp['items'] as List?) ?? const [];
      for (final rawItem in items) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (item['client_note_id'] != note.id) continue;
        final serverNoteId = _requireServerNoteId(item);
        final serverRevision = (item['revision'] as num?)?.toInt();
        final (origRevId, typedRevId) = _parseRevisions(item);
        await store.setSync(
          note.id,
          state: note.syncState,
          accountId: accountId,
          serverNoteId: serverNoteId,
          serverRevision: serverRevision,
          serverOriginalRevisionId: origRevId,
          serverTypedRevisionId: typedRevId,
        );
        return (await store.load(note.id)) ??
            LocalNote(
              id: note.id,
              schema: note.schema,
              document: note.document,
              title: note.title,
              revision: note.revision,
              createdAt: note.createdAt,
              updatedAt: note.updatedAt,
              syncState: note.syncState,
              accountId: accountId,
              serverNoteId: serverNoteId,
              serverRevision: serverRevision,
              serverOriginalRevisionId: origRevId,
              serverTypedRevisionId: typedRevId,
              preparedStudyId: note.preparedStudyId,
            );
      }
      final nextCursor = resp['next_cursor'] as String?;
      if (nextCursor == null || nextCursor.isEmpty || items.isEmpty) break;
      cursor = nextCursor;
    }
    throw CloudIdentityException(
      'Could not recover a cloud note mapping for ${note.id}.',
    );
  }

  Future<LocalNote> _resolveBoundIdentity(
    LocalNote note,
    String accountId, {
    bool requireRevision = false,
    bool allowRepresentationHydration = false,
    Set<String> requiredRepresentationRevisions = const {},
  }) async {
    var current = (await store.load(note.id)) ?? note;
    _requireOwner(current, accountId);
    if (current.isConflictCopy) {
      throw CloudIdentityException(
        'A server conflict copy has no reusable cloud identity and cannot be synced directly.',
      );
    }
    if (current.accountId == null && current.serverNoteId == null) {
      throw CloudIdentityException(
        'Note ${current.id} is not bound to the cloud yet.',
      );
    }
    if (current.serverNoteId == null) {
      current = await _recoverMappingByClientId(current, accountId);
    }
    bool hasRequiredRepresentationRevisions(LocalNote candidate) {
      for (final representation in requiredRepresentationRevisions) {
        if (representation == 'original' &&
            (candidate.serverOriginalRevisionId == null ||
                candidate.serverOriginalRevisionId!.isEmpty)) {
          return false;
        }
        if (representation == 'typed' &&
            (candidate.serverTypedRevisionId == null ||
                candidate.serverTypedRevisionId!.isEmpty)) {
          return false;
        }
      }
      return true;
    }

    final hasRevision = current.serverRevision != null;
    final hasRepresentationRevisions = hasRequiredRepresentationRevisions(
      current,
    );
    if ((!requireRevision || hasRevision) && hasRepresentationRevisions) {
      return current;
    }
    if (!hasRepresentationRevisions &&
        requiredRepresentationRevisions.isNotEmpty &&
        !allowRepresentationHydration) {
      throw CloudIdentityException(
        'Server detail for ${current.serverNoteId} is missing representation revision metadata.',
      );
    }
    final detail = await api.request(
      '/me/notes/${current.serverNoteId}',
      method: 'GET',
    );
    final rev = (detail['revision'] as num?)?.toInt();
    final serverRevision = rev ?? current.serverRevision;
    if (requireRevision && serverRevision == null) {
      throw CloudIdentityException(
        'Server detail for ${current.serverNoteId} is missing revision.',
      );
    }
    final (origRevId, typedRevId) = _parseRevisions(detail);
    final serverOriginalRevisionId = origRevId;
    final serverTypedRevisionId = typedRevId;
    for (final representation in requiredRepresentationRevisions) {
      final revisionId = switch (representation) {
        'original' => serverOriginalRevisionId,
        'typed' => serverTypedRevisionId,
        _ => null,
      };
      if (revisionId == null || revisionId.isEmpty) {
        throw CloudIdentityException(
          'Server detail for ${current.serverNoteId} is missing the $representation representation revision.',
        );
      }
    }
    await store.setSync(
      current.id,
      state: current.syncState,
      accountId: accountId,
      serverNoteId: current.serverNoteId,
      serverRevision: serverRevision,
      serverOriginalRevisionId: serverOriginalRevisionId,
      serverTypedRevisionId: serverTypedRevisionId,
      autoSyncEnabled: detail.containsKey('auto_sync_enabled')
          ? detail['auto_sync_enabled'] == true
          : null,
    );
    return (await store.load(current.id)) ??
        LocalNote(
          id: current.id,
          schema: current.schema,
          document: current.document,
          title: current.title,
          revision: current.revision,
          createdAt: current.createdAt,
          updatedAt: current.updatedAt,
          syncState: current.syncState,
          accountId: accountId,
          serverNoteId: current.serverNoteId,
          serverRevision: serverRevision,
          serverOriginalRevisionId: serverOriginalRevisionId,
          serverTypedRevisionId: serverTypedRevisionId,
          preparedStudyId: current.preparedStudyId,
          isConflictCopy: current.isConflictCopy,
          autoSyncEnabled: detail.containsKey('auto_sync_enabled')
              ? detail['auto_sync_enabled'] == true
              : current.autoSyncEnabled,
        );
  }

  /// Extracts authoritative UTC update timestamp from a server note payload.
  static DateTime? serverUpdatedAtFromDetail(Map<String, dynamic> detail) {
    final prov = NoteProvenance.fromJson(detail['provenance']);
    if (prov?.lastContentEdit != null) {
      return prov!.lastContentEdit!.at.toUtc();
    }
    final raw = detail['updated_at'];
    if (raw is num && raw > 0) {
      final ms = raw > 1000000000000 ? raw.toInt() : raw.toInt() * 1000;
      return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    }
    if (raw is String) return DateTime.tryParse(raw)?.toUtc();
    return null;
  }

  /// Updates the account-wide `auto_sync_enabled` flag on the server and in
  /// the local store without changing revisions or `If-Match`.
  Future<LocalNote> setNoteAutoSync(
    LocalNote note, {
    required String accountId,
    required bool enabled,
  }) async {
    final bound = await _resolveBoundIdentity(note, accountId);
    final serverId = bound.serverNoteId!;
    if (store is AutoSyncMetadataStore) {
      await (store as AutoSyncMetadataStore).setAutoSync(bound.id, enabled);
    }
    final resp = await api.request(
      '/me/notes/$serverId/auto-sync',
      method: 'PATCH',
      body: {'auto_sync_enabled': enabled},
    );
    final confirmed = resp.containsKey('auto_sync_enabled')
        ? resp['auto_sync_enabled'] == true
        : enabled;
    if (store is AutoSyncMetadataStore) {
      await (store as AutoSyncMetadataStore).setAutoSync(bound.id, confirmed);
      for (final other in await store.notes()) {
        if (other.id != bound.id &&
            other.serverNoteId == serverId &&
            other.accountId == accountId) {
          await (store as AutoSyncMetadataStore).setAutoSync(
            other.id,
            confirmed,
          );
        }
      }
    }
    return (await store.load(bound.id)) ?? (await store.load(note.id)) ?? bound;
  }

  /// Checks `GET /me/notes/{serverNoteId}` for an open note, propagating
  /// `auto_sync_enabled` and pulling newer cloud revisions in-place when
  /// auto-sync is enabled.
  Future<({LocalNote? note, bool deletedOnServer, bool pulledCloud})>
  refreshOpenNoteState(
    LocalNote local, {
    required String accountId,
    SyncConflictPolicy conflictPolicy = SyncConflictPolicy.mostRecent,
    SyncConflictPrompter? onConflict,
  }) async {
    _requireOwner(local, accountId);
    final serverId = local.serverNoteId;
    if (serverId == null || serverId.isEmpty || local.isConflictCopy) {
      return (note: local, deletedOnServer: false, pulledCloud: false);
    }
    final Map<String, dynamic> detail;
    try {
      detail = await _serverNote(serverId);
    } on ApiError catch (err) {
      if (err.status == 404) {
        return (note: null, deletedOnServer: true, pulledCloud: false);
      }
      rethrow;
    }
    final serverAutoSync = detail.containsKey('auto_sync_enabled')
        ? detail['auto_sync_enabled'] == true
        : local.autoSyncEnabled;
    if (serverAutoSync != local.autoSyncEnabled &&
        store is AutoSyncMetadataStore) {
      await (store as AutoSyncMetadataStore).setAutoSync(
        local.id,
        serverAutoSync,
      );
    }
    final serverRev = (detail['revision'] as num?)?.toInt();
    var current = (await store.load(local.id)) ?? local;
    if (!serverAutoSync ||
        serverRev == null ||
        serverRev <= (current.serverRevision ?? 0)) {
      return (note: current, deletedOnServer: false, pulledCloud: false);
    }
    if (current.syncState == LocalSyncState.synced) {
      final pulled = await _applyPulledDetailInPlace(
        current,
        detail,
        accountId,
        serverId,
      );
      return (note: pulled, deletedOnServer: false, pulledCloud: true);
    }
    final resolved = await _resolveConflictInPlace(
      current,
      accountId: accountId,
      serverNoteId: serverId,
      serverResp: detail,
      requestApi: api,
      conflictPolicy: conflictPolicy,
      onConflict: onConflict,
    );
    return (
      note: resolved.localNote,
      deletedOnServer: false,
      pulledCloud: resolved.resolution == SyncConflictResolution.pullCloud,
    );
  }

  /// Explicitly syncs [note] for [accountId].
  /// - First upload (`note.accountId == null`): `POST /me/notes` with full document
  ///   and `client_note_id: note.id`; persists returned server `note_id` and `revision`.
  /// - Subsequent syncs (`note.accountId != null`): resolves persisted (or
  ///   recovered via `GET /me/notes`) server `note_id` and `serverRevision`,
  ///   then sends `PATCH /me/notes/{serverNoteId}` or `PUT /me/notes/{serverNoteId}`
  ///   with `If-Match`. Never uses the local note id or local save counter.
  /// - Uses `gzipBody` (`compress: true`).
  /// - On `409 Conflict`, resolves IN-PLACE on [note.id] according to
  ///   [conflictPolicy] (defaulting to [SyncConflictPolicy.mostRecent]), never
  ///   creating duplicate conflict copy notes.
  Future<SyncResult> syncNote(
    LocalNote note, {
    required String accountId,
    NoteDocument? baseDocument,
    int? baseRevision,
    SyncConflictPolicy conflictPolicy = SyncConflictPolicy.mostRecent,
    SyncConflictPrompter? onConflict,
  }) async {
    _requireOwner(note, accountId);
    if (note.schema.family == DocumentFamily.typed &&
        note.transcriptionSourceNoteId != null) {
      return _syncTranscribedTyped(note, accountId: accountId);
    }

    final isFirstUpload = note.accountId == null && note.serverNoteId == null;
    final op = (!isFirstUpload && baseDocument != null)
        ? syncOperation(baseDocument, note.document)
        : null;

    final String path;
    final String method;
    final Map<String, String>? headers;
    final Map<String, dynamic> payload;
    String? knownServerNoteId;

    final repKey = note.schema.family == DocumentFamily.typed
        ? 'typed'
        : 'original';
    final usePatch =
        op != null && note.schema.family == DocumentFamily.original;

    final sessionSnapshot = isFirstUpload && api.client is SessionClient
        ? (api.client as SessionClient).captureSnapshot()
        : null;
    if (sessionSnapshot != null &&
        (!sessionSnapshot.isCurrent ||
            sessionSnapshot.session?.verifiedUserUuidId != accountId)) {
      throw AccountOwnershipException(
        'The installed account changed before the note upload started.',
      );
    }
    final requestApi = sessionSnapshot == null
        ? api
        : (ApiAdapter(client: sessionSnapshot.client, base: api.base)
            ..onError = api.onError);

    if (isFirstUpload) {
      path = '/me/notes';
      method = 'POST';
      headers = null;
      final title = _normalizeTitle(note.title);
      payload = {
        'client_note_id': note.id,
        'main_representation': repKey,
        if (title != null) 'metadata': {'title': title},
        if (note.studySource != null)
          'study_source_note_id': note.studySource!.noteId,
        'representations': {
          repKey: {
            'schema_version': note.schema.version,
            'document': note.document.toJson(),
          },
        },
      };
    } else {
      final identity = await _resolveBoundIdentity(
        note,
        accountId,
        requireRevision: baseRevision == null,
      );
      knownServerNoteId = identity.serverNoteId!;
      final rev = baseRevision ?? identity.serverRevision;
      if (rev == null) {
        throw CloudIdentityException(
          'Missing authoritative server revision for ${identity.id}.',
        );
      }
      path = '/me/notes/$knownServerNoteId';
      method = usePatch ? 'PATCH' : 'PUT';
      headers = {'if-match': '"$rev"'};
      final syncTitle = _normalizeTitle(note.title) ?? '';
      payload = usePatch
          ? {
              'original': op,
              'metadata': {'title': syncTitle},
            }
          : {
              'representation': repKey,
              'schema_version': note.schema.version,
              'document': note.document.toJson(),
              'metadata': {'title': syncTitle},
            };
    }

    if (note.provenance != null) {
      final history = note.provenance!.toJson(
        forSync: true,
        accountId: accountId,
      );
      if (!isFirstUpload) history.remove('origin');
      if (history.isNotEmpty) payload['provenance'] = history;
    }

    // The API accepts only ready server files of the owner (annotations#71).
    final body = await _withServerFiles(
      payload,
      accountId: accountId,
      requestApi: requestApi,
    );

    try {
      Map<String, dynamic> resp;
      try {
        resp = await requestApi.request(
          path,
          method: method,
          body: body,
          headers: headers,
          compress: true,
        );
      } on ApiError catch (err) {
        // The API validates study_source_note_id before reserving/creating a
        // note. If the public source disappeared while this study was offline,
        // retry once with the same note id and document, dropping only the
        // optional remote relation. The local source reference stays intact.
        if (!isFirstUpload ||
            note.studySource == null ||
            err.details?['code'] != 'study_source_unavailable') {
          rethrow;
        }
        if (sessionSnapshot != null && !sessionSnapshot.isCurrent) {
          rethrow;
        }
        final contentOnly = Map<String, dynamic>.of(body)
          ..remove('study_source_note_id');
        resp = await requestApi.request(
          path,
          method: method,
          body: contentOnly,
          headers: headers,
          compress: true,
        );
      }
      if (sessionSnapshot != null && !sessionSnapshot.isCurrent) {
        throw AccountOwnershipException(
          'The installed account changed during the note upload.',
        );
      }
      final serverNoteId = knownServerNoteId ?? _requireServerNoteId(resp);
      final serverRev = (resp['revision'] as num?)?.toInt();
      final (origRevId, typedRevId) = _parseRevisions(resp);
      await store.setSync(
        note.id,
        state: LocalSyncState.synced,
        accountId: accountId,
        serverNoteId: serverNoteId,
        serverRevision: serverRev,
        serverOriginalRevisionId: origRevId,
        serverTypedRevisionId: typedRevId,
        autoSyncEnabled: resp.containsKey('auto_sync_enabled')
            ? resp['auto_sync_enabled'] == true
            : null,
      );
      if (isFirstUpload && note.studySource != null) {
        final responseSource = resp['study_source'];
        final relationAttached =
            responseSource is Map &&
            responseSource['note_id'] == note.studySource!.noteId;
        if (store is StudySourceMetadataStore) {
          final metadataStore = store as StudySourceMetadataStore;
          await metadataStore.setStudySourceRelationAttached(
            note.id,
            relationAttached,
          );
        }
      }
      final updated = (await store.load(note.id)) ?? note;
      return SyncResult.synced(localNote: updated, serverRevision: serverRev);
    } on ApiError catch (err) {
      if (err.status != 409 || knownServerNoteId == null) rethrow;
      final serverResp = await api.request(
        '/me/notes/$knownServerNoteId',
        method: 'GET',
      );
      return _resolveConflictInPlace(
        (await store.load(note.id)) ?? note,
        accountId: accountId,
        serverNoteId: knownServerNoteId,
        serverResp: serverResp,
        requestApi: requestApi,
        conflictPolicy: conflictPolicy,
        onConflict: onConflict,
      );
    }
  }

  Future<LocalNote> _applyPulledDetailInPlace(
    LocalNote local,
    Map<String, dynamic> detail,
    String accountId,
    String serverId,
  ) async {
    final (serverSchema, serverFileDoc) = _extractServerConflictDocument(
      detail,
      local.schema,
    );
    final serverDoc = await _withLocalFiles(
      serverFileDoc,
      accountId: accountId,
    );
    await store.save(
      LocalNoteDraft(
        id: local.id,
        imported: true,
        provenance: NoteProvenance.fromJson(detail['provenance']),
        schema: serverSchema,
        document: serverDoc,
        title: detail.containsKey('title')
            ? _normalizeTitle(detail['title'])
            : local.title,
        accountId: accountId,
        studySource: local.studySource,
        autoSyncEnabled: detail.containsKey('auto_sync_enabled')
            ? detail['auto_sync_enabled'] == true
            : local.autoSyncEnabled,
      ),
    );
    await _markPulled(local.id, detail, accountId, serverId);
    return (await store.load(local.id)) ?? local;
  }

  Future<SyncResult> _resolveConflictInPlace(
    LocalNote local, {
    required String accountId,
    required String serverNoteId,
    required Map<String, dynamic> serverResp,
    required ApiAdapter requestApi,
    required SyncConflictPolicy conflictPolicy,
    SyncConflictPrompter? onConflict,
  }) async {
    final serverRev = (serverResp['revision'] as num?)?.toInt() ?? 1;
    final serverAutoSync = serverResp.containsKey('auto_sync_enabled')
        ? serverResp['auto_sync_enabled'] == true
        : null;
    if (serverAutoSync != null &&
        serverAutoSync != local.autoSyncEnabled &&
        store is AutoSyncMetadataStore) {
      await (store as AutoSyncMetadataStore).setAutoSync(
        local.id,
        serverAutoSync,
      );
    }
    final localUpdatedAt =
        (local.provenance?.lastContentEdit?.at ?? local.updatedAt).toUtc();
    final serverUpdatedAt = serverUpdatedAtFromDetail(serverResp);

    SyncConflictResolution mostRecentChoice() =>
        (serverUpdatedAt != null && serverUpdatedAt.isAfter(localUpdatedAt))
        ? SyncConflictResolution.pullCloud
        : SyncConflictResolution.overrideCloud;

    final SyncConflictResolution resolution;
    switch (conflictPolicy) {
      case SyncConflictPolicy.overrideCloud:
        resolution = SyncConflictResolution.overrideCloud;
      case SyncConflictPolicy.pullCloud:
        resolution = SyncConflictResolution.pullCloud;
      case SyncConflictPolicy.mostRecent:
        resolution = mostRecentChoice();
      case SyncConflictPolicy.ask:
        if (onConflict == null) {
          resolution = mostRecentChoice();
        } else {
          final choice = await onConflict(
            SyncConflictInfo(
              noteTitle:
                  _normalizeTitle(local.title) ??
                  _normalizeTitle(serverResp['title']) ??
                  'Untitled note',
              localUpdatedAt: localUpdatedAt,
              serverUpdatedAt: serverUpdatedAt,
              serverRevision: serverRev,
            ),
          );
          if (choice == null) {
            return SyncResult.cancelled(
              localNote: (await store.load(local.id)) ?? local,
              serverRevision: serverRev,
            );
          }
          resolution = choice.resolution;
        }
    }

    if (resolution == SyncConflictResolution.pullCloud) {
      final pulled = await _applyPulledDetailInPlace(
        local,
        serverResp,
        accountId,
        serverNoteId,
      );
      return SyncResult.synced(
        localNote: pulled,
        serverRevision: serverRev,
        resolution: SyncConflictResolution.pullCloud,
        isConflict: true,
      );
    }

    final repKey = local.schema.family == DocumentFamily.typed
        ? 'typed'
        : 'original';
    final syncTitle = _normalizeTitle(local.title) ?? '';
    final overridePayload = <String, dynamic>{
      'representation': repKey,
      'schema_version': local.schema.version,
      'document': local.document.toJson(),
      'metadata': {'title': syncTitle},
    };
    if (local.provenance != null) {
      final history = local.provenance!.toJson(
        forSync: true,
        accountId: accountId,
      )..remove('origin');
      if (history.isNotEmpty) overridePayload['provenance'] = history;
    }
    final overrideBody = await _withServerFiles(
      overridePayload,
      accountId: accountId,
      requestApi: requestApi,
    );
    final putResp = await requestApi.request(
      '/me/notes/$serverNoteId',
      method: 'PUT',
      headers: {'if-match': '"$serverRev"'},
      body: overrideBody,
      compress: true,
    );
    final newRev = (putResp['revision'] as num?)?.toInt() ?? (serverRev + 1);
    final (origRevId, typedRevId) = _parseRevisions(putResp);
    await store.setSync(
      local.id,
      state: LocalSyncState.synced,
      accountId: accountId,
      serverNoteId: serverNoteId,
      serverRevision: newRev,
      serverOriginalRevisionId: origRevId,
      serverTypedRevisionId: typedRevId,
      autoSyncEnabled: putResp.containsKey('auto_sync_enabled')
          ? putResp['auto_sync_enabled'] == true
          : serverAutoSync,
    );
    final updated = (await store.load(local.id)) ?? local;
    return SyncResult.synced(
      localNote: updated,
      serverRevision: newRev,
      resolution: SyncConflictResolution.overrideCloud,
      isConflict: true,
    );
  }

  Future<SyncResult> _syncTranscribedTyped(
    LocalNote typed, {
    required String accountId,
  }) async {
    final sourceId = typed.transcriptionSourceNoteId!;
    final runId = typed.transcriptionRunId;
    final acceptedAtLocalRevision = typed.transcriptionSourceLocalRevision;
    if (runId == null ||
        runId.trim().isEmpty ||
        acceptedAtLocalRevision == null) {
      throw CloudIdentityException(
        'Accepted Typed source metadata is incomplete for ${typed.id}.',
      );
    }
    var source = await store.load(sourceId);
    if (source == null ||
        source.schema.family != DocumentFamily.original ||
        source.revision != acceptedAtLocalRevision) {
      throw CloudIdentityException(
        'The Original changed after this Typed version was accepted.',
      );
    }
    _requireOwner(source, accountId);
    if (typed.transcriptionSourceRevisionId != null &&
        source.serverOriginalRevisionId !=
            typed.transcriptionSourceRevisionId) {
      throw CloudIdentityException(
        'The accepted source revision is no longer current.',
      );
    }
    if (source.accountId == null ||
        source.serverNoteId == null ||
        source.serverRevision == null ||
        source.serverOriginalRevisionId == null ||
        source.syncState != LocalSyncState.synced) {
      final sourceSync = await syncNote(source, accountId: accountId);
      if (sourceSync.isConflict) {
        throw CloudIdentityException(
          'The Original must sync before its Typed version.',
        );
      }
      source = await store.load(sourceId) ?? sourceSync.localNote;
    }
    _requireOwner(source, accountId);
    if (source.serverNoteId == null ||
        source.serverRevision == null ||
        source.serverOriginalRevisionId == null) {
      throw CloudIdentityException(
        'The Original is missing authoritative server revision metadata.',
      );
    }
    if (source.revision != acceptedAtLocalRevision) {
      throw CloudIdentityException(
        'The Original changed after this Typed version was accepted.',
      );
    }
    final response = await api.request(
      '/me/notes/${source.serverNoteId}',
      method: 'PUT',
      headers: {'if-match': '"${source.serverRevision}"'},
      body: await _withServerFiles(
        {
          'representation': 'typed',
          'schema_version': typed.schema.version,
          'document': typed.document.toJson(),
          'metadata': {
            'title': _normalizeTitle(typed.title ?? source.title) ?? '',
          },
          'transcription_run_id': runId,
          if (typed.provenance?.lastContentEdit case final edit?)
            'provenance': {
              'last_content_edit': edit.toJson(
                forSync: true,
                accountId: accountId,
              ),
            },
        },
        accountId: accountId,
        requestApi: api,
      ),
      compress: true,
    );
    final newServerRevision = (response['revision'] as num?)?.toInt();
    final (responseOriginalRevision, typedRevision) = _parseRevisions(response);
    final originalRevision =
        responseOriginalRevision ?? source.serverOriginalRevisionId;
    if (newServerRevision == null || typedRevision == null) {
      throw CloudIdentityException(
        'Typed sync response is missing authoritative revision metadata.',
      );
    }
    await store.setSync(
      source.id,
      state: LocalSyncState.synced,
      accountId: accountId,
      serverNoteId: source.serverNoteId,
      serverRevision: newServerRevision,
      serverOriginalRevisionId: originalRevision,
      serverTypedRevisionId: typedRevision,
    );
    await store.setSync(
      typed.id,
      state: LocalSyncState.synced,
      accountId: accountId,
      serverNoteId: source.serverNoteId,
      serverRevision: newServerRevision,
      serverOriginalRevisionId: originalRevision,
      serverTypedRevisionId: typedRevision,
    );
    final updated = await store.load(typed.id);
    if (updated == null) throw LocalStoreException('missing_note', typed.id);
    return SyncResult.synced(
      localNote: updated,
      serverRevision: newServerRevision,
    );
  }

  /// [payload] with the server ids of the managed local files it references
  /// (annotations#71). The API accepts only ready files of the same owner, so
  /// each local file uploads first: `POST /me/files` (purpose `attachment`)
  /// and `PUT /me/files/{id}/content`. A file uploads once per account; a
  /// remembered file that is no longer ready uploads again. An id that is not
  /// a local file already names a server file and stays.
  Future<Map<String, dynamic>> _withServerFiles(
    Map<String, dynamic> payload, {
    required String accountId,
    required ApiAdapter requestApi,
  }) async {
    final ids = <String>{};
    _collectFileIds(payload, ids);
    final renamed = <String, String>{};
    for (final id in ids) {
      final file = await store.attachment(id);
      if (file == null) continue;
      renamed[id] = await _serverFile(
        file,
        accountId: accountId,
        requestApi: requestApi,
      );
    }
    if (renamed.isEmpty) return payload;
    return Map<String, dynamic>.from(_renameFiles(payload, renamed) as Map);
  }

  Future<String> _serverFile(
    LocalAttachment file, {
    required String accountId,
    required ApiAdapter requestApi,
  }) async {
    final files = store is ServerFileStore ? store as ServerFileStore : null;
    final known = await files?.serverFileFor(file.id, accountId: accountId);
    if (known != null && await _serverFileReady(known, requestApi)) {
      return known;
    }
    final bytes = await store.readAttachment(file.id);
    if (bytes == null) throw LocalStoreException('missing_attachment', file.id);
    final type = _mediaType(file.type);
    final reserved = await requestApi.request(
      '/me/files',
      method: 'POST',
      body: {
        'purpose': 'attachment',
        'filename': _uploadName(file.name),
        'content_type': type,
        'size': bytes.length,
        'checksum': sha256.convert(bytes).toString(),
      },
    );
    final serverId = reserved['file_id'];
    if (serverId is! String || serverId.isEmpty) {
      throw CloudIdentityException('The file reservation has no file id.');
    }
    final upload =
        http.Request(
            'PUT',
            Uri.parse(
              '${requestApi.base}/me/files/'
              '${Uri.encodeComponent(serverId)}/content',
            ),
          )
          ..headers['content-type'] = '${reserved['content_type'] ?? type}'
          ..bodyBytes = bytes;
    final response = await http.Response.fromStream(
      await requestApi.client.send(upload),
    );
    if (response.statusCode >= 400) {
      throw ApiError(response.statusCode, 'The attachment upload failed.');
    }
    await files?.rememberServerFile(
      file.id,
      accountId: accountId,
      serverFileId: serverId,
    );
    return serverId;
  }

  static Future<bool> _serverFileReady(
    String serverFileId,
    ApiAdapter requestApi,
  ) async {
    try {
      final found = await requestApi.request(
        '/me/files/${Uri.encodeComponent(serverFileId)}',
      );
      return found['status'] == 'ready';
    } on ApiError catch (error) {
      if (error.status == 404) return false;
      rethrow;
    }
  }

  /// [document] from the server with local attachment ids, so the local
  /// store can save it (annotations#71). A file that this device uploaded
  /// maps back to its local copy; another file downloads into the store.
  Future<NoteDocument> _withLocalFiles(
    NoteDocument document, {
    required String accountId,
  }) async {
    final files = store is ServerFileStore ? store as ServerFileStore : null;
    final renamed = <String, String>{};
    for (final id in referencedFiles(document)) {
      if (await store.attachment(id) != null) continue;
      final local = await files?.attachmentForServerFile(
        id,
        accountId: accountId,
      );
      if (local != null && await store.attachment(local) != null) {
        renamed[id] = local;
        continue;
      }
      final path = '/me/files/${Uri.encodeComponent(id)}';
      final info = await api.request(path);
      final response = await api.client.get(
        Uri.parse('${api.base}$path/content'),
      );
      if (response.statusCode >= 400) {
        throw ApiError(response.statusCode, 'The attachment download failed.');
      }
      final kept = await store.importBytes(
        response.bodyBytes,
        name: _uploadName('${info['filename'] ?? ''}'),
        type: _mediaType('${info['content_type'] ?? ''}'),
      );
      await files?.rememberServerFile(
        kept.id,
        accountId: accountId,
        serverFileId: id,
      );
      renamed[id] = kept.id;
    }
    if (renamed.isEmpty) return document;
    return NoteDocument.fromJson(
      _renameFiles(document.toJson(), renamed),
      schema: document.schema,
    );
  }

  static void _collectFileIds(Object? value, Set<String> ids) {
    if (value is Map) {
      for (final MapEntry(:key, :value) in value.entries) {
        if (noteFileFields.contains(key) && value is String) {
          ids.add(value);
        } else {
          _collectFileIds(value, ids);
        }
      }
    } else if (value is List) {
      for (final item in value) {
        _collectFileIds(item, ids);
      }
    }
  }

  /// A copy of [value] whose file fields name `renamed[id]` where known.
  static Object? _renameFiles(Object? value, Map<String, String> renamed) {
    if (value is Map) {
      return <String, Object?>{
        for (final MapEntry(:key, :value) in value.entries)
          '$key': noteFileFields.contains(key) && value is String
              ? renamed[value] ?? value
              : _renameFiles(value, renamed),
      };
    }
    if (value is List) {
      return [for (final item in value) _renameFiles(item, renamed)];
    }
    return value;
  }

  static final _mediaTypePattern = RegExp(
    r"^[a-z0-9][a-z0-9!#$&^_.+-]{0,126}/[a-z0-9][a-z0-9!#$&^_.+-]{0,126}$",
  );

  /// A lowercase `type/subtype` without parameters, as the API accepts it.
  static String _mediaType(String type) {
    final name = type.split(';').first.trim().toLowerCase();
    return _mediaTypePattern.hasMatch(name) ? name : 'application/octet-stream';
  }

  /// A file name of 1 to 255 characters without control characters or path
  /// separators, as the API accepts it.
  static String _uploadName(String name) {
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

  /// Publishes [note] via `PUT /me/notes/{serverNoteId}/publication` (`If-Match: <pubRev>`).
  /// When restricted embeds exist and [allowRestrictedEmbeds] is false, returns a warning
  /// result with `published: false` and `restrictedEmbedCount`.
  Future<PublicationResult> publishNote(
    LocalNote note, {
    required String accountId,
    required PublicationRepresentation representation,
    int publicationRevision = 0,
    bool allowRestrictedEmbeds = false,
    String language = 'en',
    String? originalRevisionId,
    String? typedRevisionId,
  }) async {
    _requireOwner(note, accountId);
    final restricted = countRestrictedEmbeds(note.document);
    if (restricted > 0 && !allowRestrictedEmbeds) {
      return PublicationResult(
        published: false,
        restrictedEmbedCount: restricted,
      );
    }

    var noteToPublish = note;
    var syncedLocalNote = false;
    if (note.accountId == null && note.serverNoteId == null) {
      final synced = await syncNote(note, accountId: accountId);
      if (synced.isConflict) {
        throw CloudIdentityException(
          'The note changed on the server and cannot be published until the conflict is resolved.',
        );
      }
      noteToPublish = synced.localNote;
      syncedLocalNote = true;
    }
    final requiredRepresentationRevisions = <String>{
      if ((representation == PublicationRepresentation.original ||
              representation == PublicationRepresentation.both) &&
          originalRevisionId == null)
        'original',
      if ((representation == PublicationRepresentation.typed ||
              representation == PublicationRepresentation.both) &&
          typedRevisionId == null)
        'typed',
    };
    final identity = await _resolveBoundIdentity(
      noteToPublish,
      accountId,
      allowRepresentationHydration: syncedLocalNote,
      requiredRepresentationRevisions: requiredRepresentationRevisions,
    );
    final serverNoteId = identity.serverNoteId!;
    final reps = <String, String>{};
    if (representation == PublicationRepresentation.original ||
        representation == PublicationRepresentation.both) {
      reps['original'] = _requireRepresentationRevision(
        originalRevisionId ?? identity.serverOriginalRevisionId,
        'original',
      );
    }
    if (representation == PublicationRepresentation.typed ||
        representation == PublicationRepresentation.both) {
      reps['typed'] = _requireRepresentationRevision(
        typedRevisionId ?? identity.serverTypedRevisionId,
        'typed',
      );
    }

    final resp = await api.request(
      '/me/notes/$serverNoteId/publication',
      method: 'PUT',
      headers: {'if-match': '"$publicationRevision"'},
      body: {'language': language, 'representations': reps},
      compress: true,
    );
    await store.setSync(
      note.id,
      state: LocalSyncState.synced,
      accountId: accountId,
      serverNoteId: serverNoteId,
      serverRevision: identity.serverRevision,
      serverOriginalRevisionId: identity.serverOriginalRevisionId,
      serverTypedRevisionId: identity.serverTypedRevisionId,
    );
    return PublicationResult(
      published: true,
      restrictedEmbedCount: restricted,
      response: resp,
    );
  }

  /// Reads the server-owned publication state and its If-Match revision.
  /// `null` means the note is currently unpublished; revision zero is only
  /// used when creating its first publication.
  Future<ServerPublicationState?> publicationState(
    LocalNote note, {
    required String accountId,
  }) async {
    if (note.accountId == null && note.serverNoteId == null) return null;
    final identity = await _resolveBoundIdentity(note, accountId);
    final serverNoteId = identity.serverNoteId;
    if (serverNoteId == null) return null;
    final response = await api.request('/me/notes/$serverNoteId/publication');
    final revision = response['revision'];
    if (revision is! int || revision < 0) {
      throw CloudIdentityException(
        'The server returned no authoritative publication revision.',
      );
    }
    return ServerPublicationState(
      published: response['published'] == true,
      revision: revision,
    );
  }

  static String _requireRepresentationRevision(String? revisionId, String rep) {
    if (revisionId == null || revisionId.isEmpty) {
      throw CloudIdentityException(
        'Missing authoritative $rep representation revision id.',
      );
    }
    return revisionId;
  }

  /// Deletion scope 1: removes only the local device copy from [store].
  Future<void> deleteLocalCopy(String noteId) async {
    if (store is DeletableLocalNoteStore) {
      await (store as DeletableLocalNoteStore).deleteNote(noteId);
    } else {
      throw UnsupportedError('Store does not support local note deletion');
    }
  }

  Future<void> _deleteCloudRevisionWithRetry(
    String serverNoteId, {
    required int initialRevision,
    bool deleteOwnedReports = false,
  }) async {
    final path = '/me/notes/$serverNoteId';
    final query = deleteOwnedReports ? {'delete_owned_reports': 'true'} : null;
    try {
      await api.request(
        path,
        method: 'DELETE',
        headers: {'if-match': '"$initialRevision"'},
        query: query,
      );
    } on ApiError catch (err) {
      if (err.status == 404) return;
      if (err.status != 409) rethrow;
      var freshRev = (err.details?['current_revision'] as num?)?.toInt();
      if (freshRev == null) {
        try {
          final detail = await _serverNote(serverNoteId);
          freshRev = (detail['revision'] as num?)?.toInt();
        } on ApiError catch (detailErr) {
          if (detailErr.status == 404) return;
          rethrow;
        }
      }
      if (freshRev == null) rethrow;
      try {
        await api.request(
          path,
          method: 'DELETE',
          headers: {'if-match': '"$freshRev"'},
          query: query,
        );
      } on ApiError catch (retryErr) {
        if (retryErr.status == 404) return;
        rethrow;
      }
    }
  }

  /// Deletion scope 2: deletes the cloud note via `DELETE /me/notes/{serverNoteId}`
  /// with `If-Match` (retrying once on `409`, tolerating `404`) and unbinds local copy.
  Future<void> deleteCloudNote(
    String noteId, {
    required String accountId,
    int? expectedRevision,
    bool deleteOwnedReports = false,
  }) async {
    final existing = await store.load(noteId);
    if (existing == null) {
      throw CloudIdentityException(
        'Note $noteId does not exist locally to resolve its server identity.',
      );
    }
    final identity = await _resolveBoundIdentity(
      existing,
      accountId,
      requireRevision: expectedRevision == null,
    );
    final rev = expectedRevision ?? identity.serverRevision;
    if (rev == null) {
      throw CloudIdentityException(
        'Missing authoritative server revision for ${existing.id}.',
      );
    }
    await _deleteCloudRevisionWithRetry(
      identity.serverNoteId!,
      initialRevision: rev,
      deleteOwnedReports: deleteOwnedReports,
    );
    await store.setSync(noteId, state: LocalSyncState.local, accountId: null);
  }

  /// Deletes both the cloud note (with `409` revision retry and `404` tolerance)
  /// and the local copy on this device (including any paired local Typed copy).
  Future<void> deleteEverywhere(
    String noteId, {
    required String accountId,
    bool deleteOwnedReports = false,
  }) async {
    final existing = await store.load(noteId);
    if (existing == null) return;
    if (existing.serverNoteId != null &&
        existing.serverNoteId!.isNotEmpty &&
        !existing.isConflictCopy) {
      final identity = await _resolveBoundIdentity(
        existing,
        accountId,
        requireRevision: existing.serverRevision == null,
      );
      final rev = identity.serverRevision ?? 1;
      await _deleteCloudRevisionWithRetry(
        identity.serverNoteId!,
        initialRevision: rev,
        deleteOwnedReports: deleteOwnedReports,
      );
    }
    final companions = [
      for (final other in await store.notes())
        if (other.id != noteId && other.transcriptionSourceNoteId == noteId)
          other.id,
    ];
    for (final companionId in companions) {
      await deleteLocalCopy(companionId);
    }
    await deleteLocalCopy(noteId);
  }

  /// Deletion scope 3: unpublishes via `DELETE /me/notes/{serverNoteId}/publication`.
  Future<void> unpublishNote(
    String noteId, {
    required String accountId,
    required int publicationRevision,
  }) async {
    final existing = await store.load(noteId);
    if (existing == null) {
      throw CloudIdentityException(
        'Note $noteId does not exist locally to resolve its server identity.',
      );
    }
    final identity = await _resolveBoundIdentity(existing, accountId);
    await api.request(
      '/me/notes/${identity.serverNoteId}/publication',
      method: 'DELETE',
      headers: {'if-match': '"$publicationRevision"'},
    );
  }

  /// Creates and publishes a typed note directly via the API without opening the editor.
  /// Never sends `account_id` in the body (identity comes from the gateway).
  Future<Map<String, dynamic>> createAndPublishTypedNote({
    required String title,
    required List<Map<String, Object?>> blocks,
    PublicationRepresentation representation = PublicationRepresentation.typed,
    String language = 'en',
    String? clientNoteId,
  }) async {
    final cid =
        clientNoteId ?? 'typed_${DateTime.now().microsecondsSinceEpoch}';
    final created = await api.request(
      '/me/notes',
      method: 'POST',
      body: {
        'client_note_id': cid,
        'main_representation': 'typed',
        'metadata': {'title': title},
        'representations': {
          'typed': {
            'schema_version': 1,
            'document': {'blocks': blocks},
          },
        },
      },
      compress: true,
    );
    final noteId = _requireServerNoteId(created);
    final (_, parsedTypedRevId) = _parseRevisions(created);
    final repId = _requireRepresentationRevision(parsedTypedRevId, 'typed');
    return api.request(
      '/me/notes/$noteId/publication',
      method: 'PUT',
      headers: const {'if-match': '"0"'},
      body: {
        'language': language,
        'representations': {'typed': repId},
      },
      compress: true,
    );
  }
}

/// Persistent local + synced project and tag catalog (`annotations_api/lib/presentation/projects.rs`).
class ProjectTagCatalog {
  final Object? persistenceFile;
  final Map<String, String> _projectsByNormalizedName = {};
  final Map<String, String> _projectNamesById = {};
  final Map<String, Set<String>> _tagsByNoteId = {};
  final Map<String, String> _projectByNoteId = {};

  ProjectTagCatalog({this.persistenceFile}) {
    _loadFromDisk();
  }

  static String normalizeProjectName(String name) => name.trim().toLowerCase();

  void _loadFromDisk() {
    final content = readCatalogFileSync(persistenceFile);
    if (content == null) return;
    final raw = jsonDecode(content) as Map<String, dynamic>;
    final projs = (raw['projects'] as Map?) ?? const {};
    for (final e in projs.entries) {
      final id = '${e.key}';
      final name = '${e.value}';
      _projectNamesById[id] = name;
      _projectsByNormalizedName[normalizeProjectName(name)] = id;
    }
    final noteProjs = (raw['note_projects'] as Map?) ?? const {};
    for (final e in noteProjs.entries) {
      _projectByNoteId['${e.key}'] = '${e.value}';
    }
    final noteTags = (raw['note_tags'] as Map?) ?? const {};
    for (final e in noteTags.entries) {
      _tagsByNoteId['${e.key}'] = ((e.value as List?) ?? const [])
          .map((t) => '$t')
          .toSet();
    }
  }

  void _saveToDisk() {
    if (persistenceFile == null) return;
    writeCatalogFileSync(
      persistenceFile,
      jsonEncode({
        'projects': _projectNamesById,
        'note_projects': _projectByNoteId,
        'note_tags': {
          for (final e in _tagsByNoteId.entries)
            e.key: (e.value.toList()..sort()),
        },
      }),
    );
  }

  String createLocalProject(String id, String displayName) {
    final norm = normalizeProjectName(displayName);
    if (norm.isEmpty) throw ArgumentError('Project name cannot be empty');
    if (_projectsByNormalizedName.containsKey(norm)) {
      throw StateError('Duplicate project name: $displayName');
    }
    _projectsByNormalizedName[norm] = id;
    _projectNamesById[id] = displayName.trim();
    _saveToDisk();
    return id;
  }

  void assignNoteToProject(String noteId, String projectId) {
    _projectByNoteId[noteId] = projectId;
    _saveToDisk();
  }

  String? projectForNote(String noteId) => _projectByNoteId[noteId];

  /// Every project: id to display name (the workspace filter, #38).
  Map<String, String> get projects => Map.unmodifiable(_projectNamesById);

  /// Project names used by the currently scoped notes only.
  Map<String, String> projectsForNotes(Iterable<LocalNote> notes) {
    final ids = <String>{};
    for (final note in notes) {
      final id = _projectByNoteId[note.id];
      if (id != null) ids.add(id);
    }
    final names = <String, String>{};
    for (final id in ids) {
      final name = _projectNamesById[id];
      if (name != null) names[id] = name;
    }
    return Map.unmodifiable(names);
  }

  /// Every tag in use, sorted (the workspace filter, #38).
  List<String> get tags =>
      ({for (final t in _tagsByNoteId.values) ...t}.toList()..sort());

  /// Tags used by the currently scoped notes only.
  List<String> tagsForNotes(Iterable<LocalNote> notes) =>
      ({for (final note in notes) ...?_tagsByNoteId[note.id]}.toList()..sort());

  void addTag(String noteId, String tag) {
    final clean = tag.trim().toLowerCase();
    if (clean.isEmpty) return;
    _tagsByNoteId.putIfAbsent(noteId, () => <String>{}).add(clean);
    _saveToDisk();
  }

  void removeTag(String noteId, String tag) {
    _tagsByNoteId[noteId]?.remove(tag.trim().toLowerCase());
    _saveToDisk();
  }

  Set<String> tagsForNote(String noteId) =>
      Set.unmodifiable(_tagsByNoteId[noteId] ?? const <String>{});

  /// Replaces in-memory catalog mappings from authoritative cloud summaries
  /// (used by the Web cloud workspace so Groups and tags match `/me/projects`).
  void replaceCloudState({
    required Map<String, String> projectNamesById,
    required Map<String, String> projectByNoteId,
    required Map<String, Set<String>> tagsByNoteId,
  }) {
    _projectNamesById
      ..clear()
      ..addAll(projectNamesById);
    _projectsByNormalizedName.clear();
    for (final entry in projectNamesById.entries) {
      _projectsByNormalizedName[normalizeProjectName(entry.value)] = entry.key;
    }
    _projectByNoteId
      ..clear()
      ..addAll(projectByNoteId);
    _tagsByNoteId.clear();
    for (final entry in tagsByNoteId.entries) {
      _tagsByNoteId[entry.key] = {
        for (final tag in entry.value)
          if (tag.trim().isNotEmpty) tag.trim().toLowerCase(),
      };
    }
  }

  /// Syncs local catalog data for [note] through its server identity.
  /// Catalog entries use [LocalNote.id]; cloud routes use [LocalNote.serverNoteId].
  Future<void> syncProjectAndTags(
    ApiAdapter api, {
    required String accountId,
    required LocalNote note,
  }) async {
    final serverNoteId = note.serverNoteId;
    final serverRevision = note.serverRevision;
    if (note.accountId != accountId ||
        note.isConflictCopy ||
        serverNoteId == null ||
        serverRevision == null) {
      throw CloudIdentityException(
        'Project and tag sync needs this account to own a note with authoritative server identity and revision.',
      );
    }
    final projectId = _projectByNoteId[note.id];
    if (projectId != null) {
      final name = _projectNamesById[projectId] ?? projectId;
      await api.request(
        '/me/projects',
        method: 'POST',
        body: {'project_id': projectId, 'name': name},
      );
      await api.request(
        '/me/projects/$projectId/notes/$serverNoteId',
        method: 'PUT',
      );
    }
    await api.request(
      '/me/notes/$serverNoteId',
      method: 'PATCH',
      headers: {'if-match': '"$serverRevision"'},
      body: {
        'metadata': {'tags': tagsForNote(note.id).toList()..sort()},
      },
      compress: true,
    );
  }
}
