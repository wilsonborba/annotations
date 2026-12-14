import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/platform_profile.dart';
import '../models/local_note.dart';
import '../models/note_document.dart';
import '../models/note_provenance.dart';
import 'account_service.dart';
import 'local_note_store.dart';
import 'local_workspace.dart';
import 'my_notes_service.dart';
import 'note_sync_service.dart';

/// Conflict snapshot raised when the server returns HTTP 409 (`If-Match` mismatch).
final class WebCloudConflictState {
  const WebCloudConflictState({
    required this.noteId,
    required this.serverNoteId,
    this.serverRevision,
    required this.pendingDraft,
  });

  final String noteId;
  final String serverNoteId;
  final int? serverRevision;
  final LocalNoteDraft pendingDraft;
}

/// Server-backed [LocalNoteStore] for signed-in Web sessions (`platform: 'web'`).
///
/// Notes, revisions, `If-Match` tokens, provenance, projects ("Groups"), tags,
/// and attachments live in memory for the current browser session and persist
/// directly to `annotations_api` via [MyNotesService].
class WebCloudNoteStore
    implements
        DeletableLocalNoteStore,
        AutoSyncMetadataStore,
        ServerFileStore,
        StudySourceMetadataStore {
  WebCloudNoteStore({
    required this.myNotes,
    required this.account,
    required this.catalog,
    CloudSyncTracker? syncTracker,
    SyncConflictPolicy Function()? conflictPolicyReader,
  }) : syncTracker = syncTracker ?? myNotes.syncTracker ?? CloudSyncTracker(),
       _conflictPolicyReader =
           conflictPolicyReader ?? (() => SyncConflictPolicy.mostRecent);

  final MyNotesService myNotes;
  final AccountService account;
  final ProjectTagCatalog catalog;
  final CloudSyncTracker syncTracker;
  final SyncConflictPolicy Function() _conflictPolicyReader;
  final ValueNotifier<int> remoteSyncRevision = ValueNotifier<int>(0);

  final Map<String, LocalNote> _notes = {};
  final Map<String, List<String>> _noteProjectIds = {};
  final Map<String, bool> _notePublished = {};
  final Map<String, List<String>> _noteTags = {};
  final Map<String, LocalAttachment> _attachments = {};
  final Map<String, Uint8List> _attachmentBytes = {};
  final Map<String, String> _localToServerFile = {};
  final Map<String, String> _serverToLocalFile = {};
  final Map<String, WebCloudConflictState> _conflicts = {};
  final Map<String, Future<void>> _inFlightSaves = {};
  final ValueNotifier<int> conflictsRevision = ValueNotifier<int>(0);

  int _localCounter = 0;

  String get _accountId => account.userUuidId.trim();

  WebCloudConflictState? conflictFor(String noteId) => _conflicts[noteId];

  bool hasInFlightSave(String noteId) => _inFlightSaves.containsKey(noteId);

  void evictCachedNote(String noteId) {
    _notes.remove(noteId);
    _notes.remove('$noteId::original');
    _notes.remove('$noteId::typed');
    _noteProjectIds.remove(noteId);
    _notePublished.remove(noteId);
    _noteTags.remove(noteId);
    if (_conflicts.remove(noteId) != null) {
      conflictsRevision.value++;
    }
  }

  bool isPublished(String noteId) => _notePublished[noteId] == true;

  List<String> projectIdsFor(String noteId) =>
      List.unmodifiable(_noteProjectIds[noteId] ?? const []);

  List<String> tagsFor(String noteId) =>
      List.unmodifiable(_noteTags[noteId] ?? const []);

  void _requireSignedIn() {
    if (!account.signedIn || _accountId.isEmpty) {
      throw const MyNotesError(401, message: 'Sign in required.');
    }
  }

  void _handleRefused(AccountSessionGuard guard, MyNotesError error) {
    if (!error.refused) return;
    if (!account.isCurrentSession(guard)) {
      unawaited(account.check());
    } else {
      account.expireIfCurrent(guard);
    }
  }

  NoteProvenance _webProvenance(NoteProvenance? existing) {
    final now = DateTime.now().toUtc();
    final name = account.name.trim();
    final actor = NoteActivity(
      at: now,
      platform: 'web',
      actorId: _accountId,
      actorName: name.isEmpty ? null : name,
    );
    return NoteProvenance(
      origin: existing?.origin ?? actor,
      lastContentEdit: actor,
    );
  }

  static NoteDocument _decodeNoteDocument(
    String representation,
    int schemaVersion,
    Map<String, dynamic> raw,
  ) {
    final schema = DocumentSchema(
      representation == 'typed' ? 'note-typed' : 'note-original',
      schemaVersion,
    );
    return NoteDocument.fromJson(raw, schema: schema);
  }

  static NoteDocument _emptyDocument(String representation) =>
      NoteDocument.fromJson(
        representation == 'typed'
            ? const {'blocks': <Object>[]}
            : const {
                'page': {
                  'width': 1000,
                  'background': {
                    'kind': 'ruled',
                    'spacing': 32,
                    'visibility': 0.5,
                  },
                },
                'items': <Object>[],
              },
        schema: DocumentSchema(
          representation == 'typed' ? 'note-typed' : 'note-original',
          1,
        ),
      );

  /// Hydrates a cloud note into this store so [NoteEditorPage] can open it
  /// directly, including both `original` and optional `typed` representations.
  Future<LocalNote> openCloudNote(String noteOrRepId) async {
    _requireSignedIn();
    final guard = account.captureSessionGuard();
    syncTracker.markSyncing();
    var baseId = noteOrRepId;
    if (baseId.endsWith('::typed')) {
      baseId = baseId.substring(0, baseId.length - 7);
    } else if (baseId.endsWith('::original')) {
      baseId = baseId.substring(0, baseId.length - 10);
    }
    try {
      final detail = await myNotes.detail(baseId);
      final stored = await _hydrateDetail(detail);
      syncTracker.markSynced();
      return _notes[noteOrRepId] ?? stored;
    } on MyNotesError catch (error) {
      _handleRefused(guard, error);
      syncTracker.markError(error, offline: error.status == 0);
      rethrow;
    } on Object catch (error) {
      syncTracker.markError(error);
      rethrow;
    }
  }

  Future<LocalNote> _hydrateDetail(MyNoteDetail detail) async {
    final summary = detail.summary;
    final rev = summary.revision ?? 1;
    final origRevId = detail.revisionIds['original'];
    final typedRevId = detail.revisionIds['typed'];
    final hasOriginal = detail.documents.containsKey('original');
    final hasTyped = detail.documents.containsKey('typed');
    final mainRep = detail.documents.containsKey(detail.main)
        ? detail.main
        : hasOriginal
        ? 'original'
        : 'typed';
    final altRep = mainRep == 'original'
        ? (hasTyped ? 'typed' : null)
        : (hasOriginal ? 'original' : null);

    final mainRaw = detail.documents[mainRep];
    final mainDoc = mainRaw == null
        ? _emptyDocument(mainRep)
        : _decodeNoteDocument(mainRep, mainRaw.schemaVersion, mainRaw.document);
    final originalId = mainRep == 'original'
        ? summary.id
        : '${summary.id}::original';

    final primary = LocalNote(
      id: summary.id,
      schema: mainDoc.schema,
      document: mainDoc,
      title: summary.title.isEmpty ? null : summary.title,
      revision: rev,
      createdAt: summary.createdAt ?? summary.updatedAt,
      updatedAt: summary.updatedAt,
      syncState: LocalSyncState.synced,
      accountId: _accountId,
      serverNoteId: summary.id,
      serverRevision: rev,
      serverOriginalRevisionId: origRevId,
      serverTypedRevisionId: typedRevId,
      preparedStudyId: summary.preparedStudyId,
      transcriptionSourceNoteId: mainRep == 'typed' && hasOriginal
          ? originalId
          : null,
      transcriptionSourceRevisionId: mainRep == 'typed' && hasOriginal
          ? origRevId
          : null,
      studySource: detail.studySource,
      provenance: summary.provenance,
      autoSyncEnabled: summary.autoSyncEnabled,
    );
    _notes[primary.id] = primary;
    _notePublished[primary.id] = summary.published;
    _noteTags[primary.id] = List.of(summary.tags);
    _noteProjectIds[primary.id] = List.of(summary.projectIds);

    if (altRep != null) {
      final altRaw = detail.documents[altRep]!;
      final altDoc = _decodeNoteDocument(
        altRep,
        altRaw.schemaVersion,
        altRaw.document,
      );
      final altId = '${summary.id}::$altRep';
      _notes[altId] = LocalNote(
        id: altId,
        schema: altDoc.schema,
        document: altDoc,
        title: summary.title.isEmpty ? null : summary.title,
        revision: rev,
        createdAt: summary.createdAt ?? summary.updatedAt,
        updatedAt: summary.updatedAt,
        syncState: LocalSyncState.synced,
        accountId: _accountId,
        serverNoteId: summary.id,
        serverRevision: rev,
        serverOriginalRevisionId: origRevId,
        serverTypedRevisionId: typedRevId,
        transcriptionSourceNoteId: altRep == 'typed' ? originalId : null,
        transcriptionSourceRevisionId: altRep == 'typed' ? origRevId : null,
        provenance: summary.provenance,
        autoSyncEnabled: summary.autoSyncEnabled,
      );
      _notePublished[altId] = summary.published;
      _noteTags[altId] = List.of(summary.tags);
      _noteProjectIds[altId] = List.of(summary.projectIds);
    }

    _syncCatalogForNote(primary.id, summary);
    _conflicts.remove(primary.id);
    return primary;
  }

  void _syncCatalogForNote(String noteId, MyNoteSummary summary) {
    for (final tag in summary.tags) {
      catalog.addTag(noteId, tag);
    }
    if (summary.projectIds.isNotEmpty) {
      final firstProj = summary.projectIds.first;
      if (catalog.projects.containsKey(firstProj)) {
        catalog.assignNoteToProject(noteId, firstProj);
      }
    }
  }

  /// Creates a brand-new cloud note (`platform: 'web'`) and returns it ready
  /// to edit under its authoritative server note id.
  Future<LocalNote> createCloudNote({
    String title = '',
    List<String> tags = const [],
    List<String> projectIds = const [],
    NoteDocument? initialDocument,
    String mainRepresentation = 'original',
  }) async {
    _requireSignedIn();
    final guard = account.captureSessionGuard();
    syncTracker.markSyncing();
    final now = DateTime.now();
    final clientNoteId =
        'web-${now.microsecondsSinceEpoch}-${Random.secure().nextInt(0x7fffffff)}';
    final doc = initialDocument ?? _emptyDocument(mainRepresentation);
    final docJson = doc.toJson();
    final provenance = _webProvenance(null);
    try {
      final created = await myNotes.createNote(
        clientNoteId: clientNoteId,
        mainRepresentation: mainRepresentation,
        title: title,
        tags: tags,
        projectIds: projectIds.isEmpty ? null : projectIds,
        provenance: provenance.toJson(forSync: true, accountId: _accountId),
        representations: {
          mainRepresentation: (
            schemaVersion: doc.schema.version,
            document: docJson,
          ),
        },
      );
      final serverId = '${created['note_id'] ?? created['id'] ?? ''}';
      if (serverId.isEmpty) {
        throw const MyNotesError(
          500,
          message: 'Server did not return note_id.',
        );
      }
      final detail = await myNotes.detail(serverId);
      final hydrated = await _hydrateDetail(detail);
      syncTracker.markSynced();
      return hydrated;
    } on MyNotesError catch (error) {
      _handleRefused(guard, error);
      syncTracker.markError(error, offline: error.status == 0);
      rethrow;
    } on Object catch (error) {
      syncTracker.markError(error);
      rethrow;
    }
  }

  /// Reloads [noteId] from the server, clearing any active 409 conflict banner.
  Future<LocalNote?> reloadNoteFromCloud(String noteId) async {
    final current = _notes[noteId];
    final serverId = current?.serverNoteId ?? noteId;
    final loaded = await openCloudNote(serverId);
    _conflicts.remove(noteId);
    conflictsRevision.value++;
    return loaded;
  }

  /// Overwrites cloud note [noteId] using the latest server `revision` and
  /// replays the blocked pending draft.
  Future<LocalNote> overwriteCloudNote(String noteId) async {
    final conflict = _conflicts[noteId];
    final latest = await myNotes.detail(conflict?.serverNoteId ?? noteId);
    final current = _notes[noteId];
    if (current != null) {
      _notes[noteId] = LocalNote(
        id: current.id,
        schema: current.schema,
        document: current.document,
        title: current.title,
        revision: current.revision,
        createdAt: current.createdAt,
        updatedAt: current.updatedAt,
        syncState: LocalSyncState.changed,
        accountId: current.accountId,
        serverNoteId: latest.summary.id,
        serverRevision: latest.summary.revision ?? 1,
        serverOriginalRevisionId:
            latest.revisionIds['original'] ?? current.serverOriginalRevisionId,
        serverTypedRevisionId:
            latest.revisionIds['typed'] ?? current.serverTypedRevisionId,
        preparedStudyId: current.preparedStudyId,
        transcriptionSourceNoteId: current.transcriptionSourceNoteId,
        transcriptionSourceRevisionId: current.transcriptionSourceRevisionId,
        studySource: current.studySource,
        provenance: current.provenance,
        autoSyncEnabled: current.autoSyncEnabled,
      );
    }
    _conflicts.remove(noteId);
    conflictsRevision.value++;
    final draft =
        conflict?.pendingDraft ??
        LocalNoteDraft(
          id: noteId,
          schema: current!.schema,
          document: current.document,
          title: current.title,
          accountId: _accountId,
          autoSyncEnabled: current.autoSyncEnabled,
        );
    return save(draft);
  }

  /// Updates account-wide `auto_sync_enabled` on the server (`PATCH /me/notes/{id}/auto-sync`)
  /// and propagates the confirmed value to cached representations.
  Future<LocalNote> setNoteAutoSync(String noteId, bool enabled) async {
    _requireSignedIn();
    final current = _notes[noteId];
    if (current == null || current.serverNoteId == null) {
      throw const MyNotesError(404, message: 'Note is not synced to cloud.');
    }
    final guard = account.captureSessionGuard();
    await setAutoSync(noteId, enabled);
    try {
      final confirmed = await myNotes.setNoteAutoSync(
        current.serverNoteId!,
        enabled,
      );
      for (final entry in _notes.entries.toList()) {
        if (entry.value.serverNoteId == current.serverNoteId) {
          _notes[entry.key] = _copyWithAutoSync(entry.value, confirmed);
        }
      }
      return _notes[noteId] ?? _copyWithAutoSync(current, confirmed);
    } on MyNotesError catch (error) {
      _handleRefused(guard, error);
      rethrow;
    }
  }

  /// Checks `GET /me/notes/{serverNoteId}` to propagate `auto_sync_enabled`
  /// and hydrate any newer cloud revision when auto-sync is enabled.
  Future<({LocalNote? note, bool deletedOnServer, bool pulledCloud})>
  refreshOpenCloudNote(String noteId) async {
    _requireSignedIn();
    final current = _notes[noteId];
    if (current == null || current.serverNoteId == null) {
      return (note: current, deletedOnServer: false, pulledCloud: false);
    }
    final guard = account.captureSessionGuard();
    final MyNoteDetail detail;
    try {
      detail = await myNotes.detail(current.serverNoteId!);
    } on MyNotesError catch (error) {
      _handleRefused(guard, error);
      if (error.missing) {
        return (note: null, deletedOnServer: true, pulledCloud: false);
      }
      rethrow;
    }
    final serverAutoSync = detail.summary.autoSyncEnabled;
    if (serverAutoSync != current.autoSyncEnabled) {
      for (final entry in _notes.entries.toList()) {
        if (entry.value.serverNoteId == current.serverNoteId) {
          _notes[entry.key] = _copyWithAutoSync(entry.value, serverAutoSync);
        }
      }
    }
    final serverRev = detail.summary.revision ?? 0;
    if (!serverAutoSync || serverRev <= (current.serverRevision ?? 0)) {
      return (
        note: _notes[noteId] ?? current,
        deletedOnServer: false,
        pulledCloud: false,
      );
    }
    if (current.syncState == LocalSyncState.synced &&
        !hasInFlightSave(noteId) &&
        _conflicts[noteId] == null) {
      await _hydrateDetail(detail);
      remoteSyncRevision.value++;
      return (note: _notes[noteId], deletedOnServer: false, pulledCloud: true);
    }
    return (
      note: _notes[noteId] ?? current,
      deletedOnServer: false,
      pulledCloud: false,
    );
  }

  static LocalNote _copyWithAutoSync(LocalNote n, bool enabled) => LocalNote(
    id: n.id,
    schema: n.schema,
    document: n.document,
    title: n.title,
    revision: n.revision,
    createdAt: n.createdAt,
    updatedAt: n.updatedAt,
    syncState: n.syncState,
    accountId: n.accountId,
    serverNoteId: n.serverNoteId,
    serverRevision: n.serverRevision,
    serverOriginalRevisionId: n.serverOriginalRevisionId,
    serverTypedRevisionId: n.serverTypedRevisionId,
    preparedStudyId: n.preparedStudyId,
    transcriptionSourceNoteId: n.transcriptionSourceNoteId,
    transcriptionRunId: n.transcriptionRunId,
    transcriptionSourceRevisionId: n.transcriptionSourceRevisionId,
    transcriptionSourceHash: n.transcriptionSourceHash,
    transcriptionSourceLocalRevision: n.transcriptionSourceLocalRevision,
    studySource: n.studySource,
    isConflictCopy: n.isConflictCopy,
    provenance: n.provenance,
    autoSyncEnabled: enabled,
  );

  @override
  Future<void> setAutoSync(String id, bool enabled) async {
    final existing = _notes[id];
    if (existing == null) return;
    _notes[id] = _copyWithAutoSync(existing, enabled);
  }

  /// Updates tags (`PATCH /me/notes/{id}`) and project membership (`/me/projects`).
  Future<void> saveTagsAndGroup(
    String noteId, {
    required List<String> tags,
    String? projectId,
  }) async {
    _requireSignedIn();
    final guard = account.captureSessionGuard();
    final current = _notes[noteId];
    if (current == null || current.serverNoteId == null) return;
    final serverId = current.serverNoteId!;
    syncTracker.markSyncing();
    try {
      final cleanTags = [
        for (final t in tags)
          if (t.trim().isNotEmpty) t.trim().toLowerCase(),
      ]..sort();
      final patched = await myNotes.patchNoteMetadata(
        serverId,
        tags: cleanTags,
        ifMatchRevision: current.serverRevision ?? 1,
        provenance: _webProvenance(
          current.provenance,
        ).toJson(forSync: true, accountId: _accountId),
      );
      final newRev =
          (patched['revision'] as num?)?.toInt() ??
          ((current.serverRevision ?? 1) + 1);
      final oldProjectIds = List<String>.of(
        _noteProjectIds[noteId] ?? const [],
      );
      for (final oldProj in oldProjectIds) {
        if (oldProj != projectId) {
          await myNotes.removeNoteFromProject(oldProj, serverId);
        }
      }
      if (projectId != null &&
          projectId.isNotEmpty &&
          !oldProjectIds.contains(projectId)) {
        await myNotes.assignNoteToProject(projectId, serverId);
      }
      _noteTags[noteId] = cleanTags;
      _noteProjectIds[noteId] = projectId != null && projectId.isNotEmpty
          ? [projectId]
          : const [];
      _notes[noteId] = LocalNote(
        id: current.id,
        schema: current.schema,
        document: current.document,
        title: current.title,
        revision: newRev,
        createdAt: current.createdAt,
        updatedAt: DateTime.now(),
        syncState: LocalSyncState.synced,
        accountId: current.accountId,
        serverNoteId: serverId,
        serverRevision: newRev,
        serverOriginalRevisionId: current.serverOriginalRevisionId,
        serverTypedRevisionId: current.serverTypedRevisionId,
        preparedStudyId: current.preparedStudyId,
        studySource: current.studySource,
        provenance: current.provenance,
        autoSyncEnabled: current.autoSyncEnabled,
      );
      syncTracker.markSynced();
    } on MyNotesConflictError catch (conflict) {
      _recordConflict(
        noteId,
        serverId,
        conflict.serverRevision,
        LocalNoteDraft(
          id: noteId,
          schema: current.schema,
          document: current.document,
          title: current.title,
          accountId: _accountId,
        ),
      );
      syncTracker.markError(conflict);
      rethrow;
    } on MyNotesError catch (error) {
      _handleRefused(guard, error);
      syncTracker.markError(error, offline: error.status == 0);
      rethrow;
    }
  }

  void _recordConflict(
    String noteId,
    String serverNoteId,
    int? serverRevision,
    LocalNoteDraft draft,
  ) {
    _conflicts[noteId] = WebCloudConflictState(
      noteId: noteId,
      serverNoteId: serverNoteId,
      serverRevision: serverRevision,
      pendingDraft: draft,
    );
    conflictsRevision.value++;
  }

  @override
  Future<LocalNote?> load(String id) async => _notes[id];

  @override
  Future<List<LocalNote>> notes() async {
    final list = _notes.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  Future<LocalNote> save(LocalNoteDraft draft) async {
    final previousFlight = _inFlightSaves[draft.id];
    final completer = Completer<void>();
    _inFlightSaves[draft.id] = completer.future;
    if (previousFlight != null) {
      await previousFlight.catchError((_) {});
    }
    try {
      return await _saveInternal(draft);
    } finally {
      completer.complete();
      if (identical(_inFlightSaves[draft.id], completer.future)) {
        _inFlightSaves.remove(draft.id);
      }
    }
  }

  Future<LocalNote> _saveInternal(LocalNoteDraft draft) async {
    _requireSignedIn();
    final guard = account.captureSessionGuard();
    final existing = _notes[draft.id];
    final provenance = _webProvenance(draft.provenance ?? existing?.provenance);
    final representation = draft.schema.family == DocumentFamily.typed
        ? 'typed'
        : 'original';

    // Validate all referenced files exist locally or on server.
    final refs = referencedFiles(draft.document);
    final fileReplacements = <String, String>{};
    syncTracker.markSyncing();
    try {
      for (final fileId in refs) {
        final alreadyServer = _localToServerFile[fileId];
        if (alreadyServer != null) {
          fileReplacements[fileId] = alreadyServer;
          continue;
        }
        final bytes = _attachmentBytes[fileId];
        final meta = _attachments[fileId];
        if (bytes == null || meta == null) {
          // If it wasn't uploaded locally, treat it as an already-remote id
          // when we already synced this note or can verify with server.
          if (!_attachmentBytes.containsKey(fileId) &&
              existing?.serverNoteId == null) {
            throw LocalStoreException('missing_attachment', fileId);
          }
          continue;
        }
        if (!fileId.startsWith('web-local-')) continue;
        final serverFileId = await myNotes.uploadAttachment(
          bytes: bytes,
          filename: meta.name,
          contentType: meta.type,
        );
        _localToServerFile[fileId] = serverFileId;
        _serverToLocalFile[serverFileId] = fileId;
        _attachments[serverFileId] = LocalAttachment(
          id: serverFileId,
          name: meta.name,
          type: meta.type,
          size: meta.size,
          path: '',
        );
        _attachmentBytes[serverFileId] = bytes;
        fileReplacements[fileId] = serverFileId;
      }

      final uploadedDoc = fileReplacements.isEmpty
          ? draft.document
          : _rewriteFileIds(draft.document, fileReplacements);
      final docJson = uploadedDoc.toJson();

      var serverNoteId = existing?.serverNoteId;
      var serverRevision = existing?.serverRevision ?? 1;
      var origRevId = existing?.serverOriginalRevisionId;
      var typedRevId = existing?.serverTypedRevisionId;

      if (serverNoteId == null) {
        final created = await myNotes.createNote(
          clientNoteId: draft.id,
          mainRepresentation: representation,
          title: draft.title ?? '',
          tags: _noteTags[draft.id] ?? const [],
          provenance: provenance.toJson(forSync: true, accountId: _accountId),
          studySource: draft.studySource,
          representations: {
            representation: (
              schemaVersion: uploadedDoc.schema.version,
              document: docJson,
            ),
          },
        );
        serverNoteId = '${created['note_id'] ?? created['id'] ?? ''}';
        serverRevision = (created['revision'] as num?)?.toInt() ?? 1;
        (origRevId, typedRevId) = _extractRevisions(created);
      } else {
        final docChanged =
            existing == null ||
            jsonEncode(existing.document.toJson()) != jsonEncode(docJson);
        final titleChanged =
            existing == null || (draft.title ?? '') != (existing.title ?? '');

        if (docChanged || !titleChanged) {
          final putResp = await myNotes.putNoteRepresentation(
            serverNoteId,
            representation: representation,
            schemaVersion: uploadedDoc.schema.version,
            document: docJson,
            ifMatchRevision: serverRevision,
            title: titleChanged ? (draft.title?.trim() ?? '') : null,
            provenance: provenance.toJson(forSync: true, accountId: _accountId),
          );
          serverRevision =
              (putResp['revision'] as num?)?.toInt() ?? (serverRevision + 1);
          final (o, t) = _extractRevisions(putResp);
          origRevId = o ?? origRevId;
          typedRevId = t ?? typedRevId;
        } else if (titleChanged) {
          final patchResp = await myNotes.patchNoteMetadata(
            serverNoteId,
            title: draft.title ?? '',
            ifMatchRevision: serverRevision,
            provenance: provenance.toJson(forSync: true, accountId: _accountId),
          );
          serverRevision =
              (patchResp['revision'] as num?)?.toInt() ?? (serverRevision + 1);
        }
      }

      final now = DateTime.now();
      final saved = LocalNote(
        id: draft.id,
        schema: uploadedDoc.schema,
        document: uploadedDoc,
        title: draft.title,
        revision: serverRevision,
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
        syncState: LocalSyncState.synced,
        accountId: _accountId,
        serverNoteId: serverNoteId,
        serverRevision: serverRevision,
        serverOriginalRevisionId: origRevId,
        serverTypedRevisionId: typedRevId,
        preparedStudyId: existing?.preparedStudyId,
        transcriptionSourceNoteId:
            draft.transcriptionSourceNoteId ??
            existing?.transcriptionSourceNoteId,
        transcriptionRunId:
            draft.transcriptionRunId ?? existing?.transcriptionRunId,
        transcriptionSourceRevisionId:
            draft.transcriptionSourceRevisionId ??
            existing?.transcriptionSourceRevisionId,
        transcriptionSourceHash:
            draft.transcriptionSourceHash ?? existing?.transcriptionSourceHash,
        transcriptionSourceLocalRevision:
            draft.transcriptionSourceLocalRevision ??
            existing?.transcriptionSourceLocalRevision,
        studySource: draft.studySource ?? existing?.studySource,
        provenance: provenance,
        autoSyncEnabled: existing?.autoSyncEnabled ?? draft.autoSyncEnabled,
      );
      _notes[saved.id] = saved;
      _conflicts.remove(saved.id);
      conflictsRevision.value++;
      syncTracker.markSynced(now);
      return saved;
    } on MyNotesConflictError catch (conflict) {
      final serverId = existing?.serverNoteId ?? draft.id;
      final policy = _conflictPolicyReader();
      if (policy != SyncConflictPolicy.ask && existing?.serverNoteId != null) {
        try {
          final latest = await myNotes.detail(serverId);
          final localUpdatedAt =
              (existing?.provenance?.lastContentEdit?.at ??
                      existing?.updatedAt ??
                      DateTime.now())
                  .toUtc();
          final serverUpdatedAt =
              (latest.summary.provenance?.lastContentEdit?.at ??
                      latest.summary.updatedAt)
                  .toUtc();
          final shouldPull = switch (policy) {
            SyncConflictPolicy.pullCloud => true,
            SyncConflictPolicy.overrideCloud => false,
            SyncConflictPolicy.mostRecent => serverUpdatedAt.isAfter(
              localUpdatedAt,
            ),
            SyncConflictPolicy.ask => false,
          };
          if (shouldPull) {
            final pulled = await _hydrateDetail(latest);
            _conflicts.remove(draft.id);
            conflictsRevision.value++;
            remoteSyncRevision.value++;
            syncTracker.markSynced();
            return _notes[draft.id] ?? pulled;
          }
          // Override cloud automatically with fresh server revision.
          final freshRev =
              latest.summary.revision ?? conflict.serverRevision ?? 1;
          final repName = draft.schema.family == DocumentFamily.typed
              ? 'typed'
              : 'original';
          final uploaded = fileReplacements.isEmpty
              ? draft.document
              : _rewriteFileIds(draft.document, fileReplacements);
          final putResp = await myNotes.putNoteRepresentation(
            serverId,
            representation: repName,
            schemaVersion: uploaded.schema.version,
            document: uploaded.toJson(),
            ifMatchRevision: freshRev,
            title: draft.title?.trim() ?? '',
            provenance: provenance.toJson(forSync: true, accountId: _accountId),
          );
          final newRev =
              (putResp['revision'] as num?)?.toInt() ?? (freshRev + 1);
          final (o, t) = _extractRevisions(putResp);
          final now = DateTime.now();
          final updated = LocalNote(
            id: draft.id,
            schema: uploaded.schema,
            document: uploaded,
            title: draft.title,
            revision: newRev,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now,
            syncState: LocalSyncState.synced,
            accountId: _accountId,
            serverNoteId: serverId,
            serverRevision: newRev,
            serverOriginalRevisionId: o ?? existing?.serverOriginalRevisionId,
            serverTypedRevisionId: t ?? existing?.serverTypedRevisionId,
            preparedStudyId: existing?.preparedStudyId,
            studySource: draft.studySource ?? existing?.studySource,
            provenance: provenance,
            autoSyncEnabled: latest.summary.autoSyncEnabled,
          );
          _notes[draft.id] = updated;
          _conflicts.remove(draft.id);
          conflictsRevision.value++;
          syncTracker.markSynced(now);
          return updated;
        } on MyNotesError catch (resolveErr) {
          _handleRefused(guard, resolveErr);
          if (resolveErr.refused) {
            syncTracker.markError(resolveErr, offline: false);
            rethrow;
          }
        }
      }
      _recordConflict(draft.id, serverId, conflict.serverRevision, draft);
      syncTracker.markError(conflict);
      // Update local in-memory note optimistically so editor stays intact while
      // conflict dialog or banner is shown.
      final now = DateTime.now();
      final local = LocalNote(
        id: draft.id,
        schema: draft.schema,
        document: draft.document,
        title: draft.title,
        revision: (existing?.revision ?? 0) + 1,
        createdAt: existing?.createdAt ?? now,
        updatedAt: now,
        syncState: LocalSyncState.changed,
        accountId: _accountId,
        serverNoteId: serverId,
        serverRevision: existing?.serverRevision,
        serverOriginalRevisionId: existing?.serverOriginalRevisionId,
        serverTypedRevisionId: existing?.serverTypedRevisionId,
        preparedStudyId: existing?.preparedStudyId,
        studySource: draft.studySource ?? existing?.studySource,
        provenance: provenance,
        autoSyncEnabled: existing?.autoSyncEnabled ?? draft.autoSyncEnabled,
      );
      _notes[draft.id] = local;
      return local;
    } on MyNotesError catch (error) {
      _handleRefused(guard, error);
      syncTracker.markError(error, offline: error.status == 0);
      rethrow;
    } on Object catch (error) {
      syncTracker.markError(error);
      rethrow;
    }
  }

  static (String?, String?) _extractRevisions(Map<String, dynamic> payload) {
    String? orig;
    String? typed;
    final list = payload['revisions'] ?? payload['representations'];
    if (list is List) {
      for (final item in list) {
        if (item is! Map) continue;
        final rep = item['representation'] as String?;
        final revId = item['revision_id'] as String?;
        if (revId == null || revId.isEmpty) continue;
        if (rep == 'original') orig = revId;
        if (rep == 'typed') typed = revId;
      }
    } else if (list is Map) {
      if (list['original'] is String) orig = list['original'] as String;
      if (list['typed'] is String) typed = list['typed'] as String;
    }
    return (orig, typed);
  }

  static NoteDocument _rewriteFileIds(
    NoteDocument doc,
    Map<String, String> replacements,
  ) {
    Object? walk(Object? value) {
      if (value is List) return [for (final item in value) walk(item)];
      if (value is Map) {
        return {
          for (final entry in value.entries)
            entry.key:
                noteFileFields.contains(entry.key) &&
                    entry.value is String &&
                    replacements.containsKey(entry.value)
                ? replacements[entry.value]
                : walk(entry.value),
        };
      }
      return value;
    }

    return NoteDocument.fromJson(walk(doc.toJson()), schema: doc.schema);
  }

  @override
  Future<void> setSync(
    String id, {
    required LocalSyncState state,
    required String? accountId,
    String? serverNoteId,
    int? serverRevision,
    String? serverOriginalRevisionId,
    String? serverTypedRevisionId,
    bool? autoSyncEnabled,
  }) async {
    final existing = _notes[id];
    if (existing == null) return;
    _notes[id] = LocalNote(
      id: existing.id,
      schema: existing.schema,
      document: existing.document,
      title: existing.title,
      revision: existing.revision,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt,
      syncState: state,
      accountId: accountId,
      serverNoteId: accountId == null ? null : serverNoteId,
      serverRevision: accountId == null ? null : serverRevision,
      serverOriginalRevisionId: accountId == null
          ? null
          : serverOriginalRevisionId,
      serverTypedRevisionId: accountId == null ? null : serverTypedRevisionId,
      preparedStudyId: accountId == null ? null : existing.preparedStudyId,
      studySource: existing.studySource,
      provenance: existing.provenance,
      autoSyncEnabled: accountId == null
          ? false
          : (autoSyncEnabled ?? existing.autoSyncEnabled),
    );
  }

  @override
  Future<void> savePreparedStudyReference(
    String id, {
    required String accountId,
    required String serverNoteId,
    required int serverRevision,
    required String studyId,
  }) async {
    final existing = _notes[id];
    if (existing == null ||
        existing.accountId != accountId ||
        existing.serverNoteId != serverNoteId) {
      return;
    }
    _notes[id] = LocalNote(
      id: existing.id,
      schema: existing.schema,
      document: existing.document,
      title: existing.title,
      revision: existing.revision,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt,
      syncState: existing.syncState,
      accountId: existing.accountId,
      serverNoteId: existing.serverNoteId,
      serverRevision: existing.serverRevision,
      serverOriginalRevisionId: existing.serverOriginalRevisionId,
      serverTypedRevisionId: existing.serverTypedRevisionId,
      preparedStudyId: studyId,
      studySource: existing.studySource,
      provenance: existing.provenance,
      autoSyncEnabled: existing.autoSyncEnabled,
    );
  }

  @override
  Future<void> clearPreparedStudyReference(
    String id, {
    required String accountId,
    required String serverNoteId,
    required String studyId,
  }) async {
    final existing = _notes[id];
    if (existing == null || existing.preparedStudyId != studyId) return;
    _notes[id] = LocalNote(
      id: existing.id,
      schema: existing.schema,
      document: existing.document,
      title: existing.title,
      revision: existing.revision,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt,
      syncState: existing.syncState,
      accountId: existing.accountId,
      serverNoteId: existing.serverNoteId,
      serverRevision: existing.serverRevision,
      serverOriginalRevisionId: existing.serverOriginalRevisionId,
      serverTypedRevisionId: existing.serverTypedRevisionId,
      preparedStudyId: null,
      studySource: existing.studySource,
      provenance: existing.provenance,
      autoSyncEnabled: existing.autoSyncEnabled,
    );
  }

  @override
  Future<LocalAttachment> importFile(
    String sourcePath, {
    required String type,
  }) {
    throw UnsupportedError('Use importBytes on the Web store.');
  }

  @override
  Future<LocalAttachment> importBytes(
    Uint8List bytes, {
    required String name,
    required String type,
  }) async {
    final id = 'web-local-${++_localCounter}';
    final attachment = LocalAttachment(
      id: id,
      name: name,
      type: type,
      size: bytes.length,
      path: '',
    );
    _attachments[id] = attachment;
    _attachmentBytes[id] = bytes;
    return attachment;
  }

  @override
  Future<LocalAttachment?> attachment(String id) async {
    final cached = _attachments[id];
    if (cached != null) return cached;
    try {
      final fetched = await myNotes.fetchFile(id);
      _attachments[id] = fetched.info;
      _attachmentBytes[id] = fetched.bytes;
      return fetched.info;
    } on Object {
      return null;
    }
  }

  @override
  Future<Uint8List?> readAttachment(String id) async {
    final cached = _attachmentBytes[id];
    if (cached != null) return cached;
    try {
      final fetched = await myNotes.fetchFile(id);
      _attachments[id] = fetched.info;
      _attachmentBytes[id] = fetched.bytes;
      return fetched.bytes;
    } on Object {
      return null;
    }
  }

  @override
  Future<void> discardAttachment(String id) async {
    for (final note in _notes.values) {
      if (referencedFiles(note.document).contains(id)) return;
    }
    _attachments.remove(id);
    _attachmentBytes.remove(id);
  }

  @override
  Future<void> deleteNote(String id) async {
    final existing = _notes[id];
    final serverId = existing?.serverNoteId;
    if (serverId != null) {
      final guard = account.captureSessionGuard();
      try {
        await myNotes.deleteNote(
          serverId,
          ifMatchRevision: existing?.serverRevision ?? 1,
        );
      } on MyNotesError catch (error) {
        _handleRefused(guard, error);
        rethrow;
      }
    }
    _notes.remove(id);
    _notes.remove('$id::original');
    _notes.remove('$id::typed');
    _notePublished.remove(id);
    _noteTags.remove(id);
    _noteProjectIds.remove(id);
    _conflicts.remove(id);
  }

  @override
  Future<String?> serverFileFor(
    String attachmentId, {
    required String accountId,
  }) async => _localToServerFile[attachmentId];

  @override
  Future<String?> attachmentForServerFile(
    String serverFileId, {
    required String accountId,
  }) async => _serverToLocalFile[serverFileId];

  @override
  Future<void> rememberServerFile(
    String attachmentId, {
    required String accountId,
    required String serverFileId,
  }) async {
    _localToServerFile[attachmentId] = serverFileId;
    _serverToLocalFile[serverFileId] = attachmentId;
  }

  @override
  Future<void> setStudySourceRelationAttached(String id, bool attached) async {
    final existing = _notes[id];
    if (existing?.studySource == null) return;
    _notes[id] = LocalNote(
      id: existing!.id,
      schema: existing.schema,
      document: existing.document,
      title: existing.title,
      revision: existing.revision,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt,
      syncState: existing.syncState,
      accountId: existing.accountId,
      serverNoteId: existing.serverNoteId,
      serverRevision: existing.serverRevision,
      serverOriginalRevisionId: existing.serverOriginalRevisionId,
      serverTypedRevisionId: existing.serverTypedRevisionId,
      preparedStudyId: existing.preparedStudyId,
      studySource: existing.studySource!.copyWith(relationAttached: attached),
      provenance: existing.provenance,
      autoSyncEnabled: existing.autoSyncEnabled,
    );
  }

  @override
  Future<void> close() async {}
}

/// Builds a browser cloud [LocalWorkspace] backed by [WebCloudNoteStore].
LocalWorkspace openWebCloudWorkspace({
  required AccountService account,
  required MyNotesService myNotes,
  CloudSyncTracker? syncTracker,
  SyncConflictPolicy Function()? conflictPolicyReader,
}) {
  final catalog = ProjectTagCatalog();
  final store = WebCloudNoteStore(
    myNotes: myNotes,
    account: account,
    catalog: catalog,
    syncTracker: syncTracker,
    conflictPolicyReader: conflictPolicyReader,
  );
  return LocalWorkspace(
    store: store,
    catalog: catalog,
    profile: PlatformProfile.browser,
  );
}
