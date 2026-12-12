import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../dal/remote/api_adapter.dart';
import '../../dal/remote/io_errors.dart';
import '../models/transcription_session.dart';
import 'content_job_models.dart';
import 'content_job_persistence.dart';

export 'content_job_models.dart';
export 'content_job_persistence.dart';

/// Optional Cortex content-job adapter with durable resume (annotations#47).
/// - Off by default (`enabled == false`).
/// - Generates & persists `client_job_id` before any network call.
/// - Uploads ONLY selected files via `POST /me/files` (`purpose: content_job`) +
///   `PUT /me/files/{id}/content`, never `note_id` or full notes.
/// - Resumes SSE `GET /me/content_jobs/{id}/events` with `?after=<seq>` and `Last-Event-ID`.
class ContentJobService {
  static const maxSelectedFiles = 20;
  static const maxFileBytes = 100000000;
  static const maxFilenameCharacters = 255;
  static const maxSseReconnectAttempts = 6;

  static Duration _defaultSseReconnectDelay(int attempt) =>
      Duration(seconds: attempt);

  final ApiAdapter api;
  final ContentJobPersistence persistence;
  final bool enabled;
  final TranscriptionSessionProvider? sessionProvider;
  final Duration Function(int attempt)? sseReconnectDelay;
  final Random _random = Random.secure();
  final Map<String, int> _operationEpochs = {};

  ContentJobService({
    required this.api,
    required this.persistence,
    this.enabled = false,
    this.sessionProvider,
    this.sseReconnectDelay,
  });

  String _newClientJobId() {
    final n = _random.nextInt(1 << 30);
    return 'cj_${DateTime.now().microsecondsSinceEpoch}_$n';
  }

  Future<List<ContentJobFileIdentity>> _identifySelectedFiles(
    TranscriptionSession session,
    List<ContentJobSelectedFile> files,
  ) async {
    final identities = <ContentJobFileIdentity>[];
    for (final file in files) {
      session.requireCurrent();
      final bytes = await file.loadBytes();
      session.requireCurrent();
      if (file.size != null && bytes.length != file.size) {
        throw StateError('The selected file changed after it was chosen.');
      }
      if (bytes.length > maxFileBytes) {
        throw ArgumentError('Each selected file must be 100 MB or less.');
      }
      identities.add(
        ContentJobFileIdentity(
          filename: file.filename,
          contentType: file.contentType,
          size: bytes.length,
          sha256: sha256.convert(bytes).toString(),
        ),
      );
    }
    return identities;
  }

  static bool _isBackendTerminal(String status) =>
      status == 'completed' ||
      status == 'partial' ||
      status == 'cancelled' ||
      status == 'failed';

  static bool isActiveStatus(String status) =>
      status == 'queued' || status == 'uploading' || status == 'running';

  static bool _sameSelection(
    List<ContentJobFileIdentity> left,
    List<ContentJobFileIdentity> right,
  ) =>
      left.length == right.length &&
      Iterable<int>.generate(
        left.length,
      ).every((index) => left[index].matches(right[index]));

  String _ownerNoteKey(TranscriptionSession session, String noteId) =>
      '${session.accountId}\u0000$noteId';

  int _advanceEpoch(String key) =>
      _operationEpochs.update(key, (value) => value + 1, ifAbsent: () => 1);

  bool _isCurrentEpoch(String key, int epoch) => _operationEpochs[key] == epoch;

  /// Starts a content job only on explicit request when [enabled] is true.
  /// A private stable snapshot allows the same interrupted explicit upload to
  /// resume after restart without regenerating different PDF bytes.
  Future<ContentJobSelectedFile> prepareNoteSnapshot({
    required String noteId,
    required int revision,
    required Future<List<int>> Function() buildPdf,
  }) async {
    final session = await _verifiedSession();
    session.requireCurrent();
    final bytes = await loadOrSaveSnapshotPdf(
      persistence,
      session: session,
      noteId: noteId,
      revision: revision,
      isBackendTerminal: _isBackendTerminal,
      buildPdf: buildPdf,
    );
    session.requireCurrent();
    return ContentJobSelectedFile(
      filename: 'Note revision $revision.pdf',
      contentType: 'application/pdf',
      bytes: bytes,
      size: bytes.length,
    );
  }

  Future<ContentJobRef> startExplicitJob({
    required String noteId,
    required ContentJobKind kind,
    required List<ContentJobSelectedFile> selectedFiles,
    String requestText = '',
    bool temporaryInputs = false,
    bool replacePendingUpload = false,
  }) async {
    if (!enabled) {
      throw StateError('Cortex content jobs are disabled by default.');
    }
    final session = await _verifiedSession();
    session.requireCurrent();
    _advanceEpoch(_ownerNoteKey(session, noteId));
    if (selectedFiles.isEmpty && requestText.trim().isEmpty) {
      throw ArgumentError('Choose note context or at least one selected file.');
    }
    if (utf8.encode(requestText).length > 100000) {
      throw ArgumentError('The selected note context is too large.');
    }
    final textHash = sha256.convert(utf8.encode(requestText)).toString();
    if (selectedFiles.length > maxSelectedFiles) {
      throw ArgumentError('Select no more than $maxSelectedFiles files.');
    }
    for (final file in selectedFiles) {
      if (file.filename.runes.length > maxFilenameCharacters) {
        throw ArgumentError('The selected file name is too long.');
      }
      if (file.size != null && (file.size! < 0 || file.size! > maxFileBytes)) {
        throw ArgumentError('Each selected file must be 100 MB or less.');
      }
    }

    var existing = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (existing?.status == 'result_inserted' ||
        existing?.status == 'result_discarded' ||
        (existing != null && _isBackendTerminal(existing.status))) {
      existing = null;
    }

    if (existing != null && existing.jobId == null && replacePendingUpload) {
      await persistence.clearNoteState(session.accountId, noteId);
      session.requireCurrent();
      existing = null;
    }

    if (existing?.jobId != null) {
      throw StateError(
        'This job already exists. Resume it before starting another.',
      );
    }
    if (existing != null &&
        existing.requestTextHash != null &&
        existing.requestTextHash != textHash) {
      throw StateError(
        'This interrupted request belongs to a different question or note revision. Resume its original request.',
      );
    }
    if (existing != null &&
        existing.requestTextHash == null &&
        requestText.isNotEmpty) {
      throw StateError(
        'The saved upload cannot be reused for a different note request.',
      );
    }
    if (existing != null &&
        existing.selectedFiles.isEmpty &&
        existing.requestTextHash == null) {
      throw StateError(
        'This interrupted upload has no saved file identity and cannot be resumed safely.',
      );
    }
    if (existing?.kind != null && existing!.kind != kind) {
      throw StateError(
        'This interrupted upload belongs to a different content type.',
      );
    }

    final selectedIdentities = await _identifySelectedFiles(
      session,
      selectedFiles,
    );
    session.requireCurrent();
    if (existing != null && existing.selectedFiles.isNotEmpty) {
      if (!_sameSelection(existing.selectedFiles, selectedIdentities)) {
        throw StateError(
          'This upload belongs to different selected files. Choose the original files to continue.',
        );
      }
      if (existing.uploadedFileIds.length > selectedIdentities.length) {
        throw StateError('The saved upload state is invalid.');
      }
    }

    // Persist the client id and selected-file fingerprint before network I/O.
    final clientJobId = existing?.clientJobId ?? _newClientJobId();
    var ref =
        existing ??
        ContentJobRef(
          noteId: noteId,
          clientJobId: clientJobId,
          status: 'reserving',
          uploadedFileIds: const [],
          kind: kind,
          selectedFiles: selectedIdentities,
          requestTextHash: textHash,
          requestText: requestText,
          temporaryInputs: temporaryInputs,
        );
    session.requireCurrent();
    await persistence.saveRef(session.accountId, ref);
    session.requireCurrent();

    final uploadedIds = <String>[...ref.uploadedFileIds];
    for (
      var index = uploadedIds.length;
      index < selectedFiles.length;
      index++
    ) {
      final file = selectedFiles[index];
      final identity = selectedIdentities[index];
      session.requireCurrent();
      final bytes = await file.loadBytes();
      session.requireCurrent();
      if (bytes.length != identity.size ||
          sha256.convert(bytes).toString() != identity.sha256) {
        throw StateError('The selected file changed while it was uploaded.');
      }
      final reserved = await api.request(
        '/me/files',
        method: 'POST',
        headers: session.headers(mutation: true),
        body: {
          'purpose': 'content_job',
          if (ref.temporaryInputs) 'temporary': true,
          'filename': file.filename,
          'content_type': file.contentType,
          'size': bytes.length,
          'checksum': identity.sha256,
        },
      );
      session.requireCurrent();
      final fileId = '${reserved['file_id'] ?? reserved['id']}';
      final putReq = http.Request(
        'PUT',
        Uri.parse('${api.base}/me/files/$fileId/content'),
      );
      putReq.headers['content-type'] = file.contentType;
      putReq.headers.addAll(session.headers(mutation: true));
      putReq.bodyBytes = bytes;
      session.requireCurrent();
      final putResp = await http.Response.fromStream(
        await api.client.send(putReq),
      );
      session.requireCurrent();
      if (putResp.statusCode >= 400) {
        throw ApiError(putResp.statusCode, 'File upload failed');
      }
      uploadedIds.add(fileId);
      ref = ref.copyWith(uploadedFileIds: uploadedIds, status: 'uploading');
      session.requireCurrent();
      await persistence.saveRef(session.accountId, ref);
      session.requireCurrent();
    }

    ref = ref.copyWith(status: 'starting');
    session.requireCurrent();
    await persistence.saveRef(session.accountId, ref);
    session.requireCurrent();

    session.requireCurrent();
    final created = await api.request(
      '/me/content_jobs',
      method: 'POST',
      headers: session.headers(mutation: true),
      body: {
        'client_job_id': clientJobId,
        'kind': kind.code,
        if (requestText.isNotEmpty) 'text': requestText,
        'file_ids': uploadedIds,
      },
    );
    session.requireCurrent();

    final updated = ref.copyWith(
      jobId: '${created['job_id'] ?? created['id']}',
      lastEventSeq:
          (created['last_event_seq'] as num?)?.toInt() ?? ref.lastEventSeq,
      status: '${created['status'] ?? 'queued'}',
    );
    await persistence.saveRef(session.accountId, updated);
    session.requireCurrent();
    return updated;
  }

  /// Parses an SSE (`text/event-stream`) response body into `(seq, status)` pairs.
  static List<({int seq, String status})> parseSseFrames(String body) {
    final frames = <({int seq, String status})>[];
    int? currentId;
    String? currentEvent;
    final dataLines = <String>[];

    void flush() {
      if (dataLines.isEmpty && currentEvent == null && currentId == null) {
        return;
      }
      final dataStr = dataLines.join('\n');
      String status = currentEvent ?? 'running';
      if (dataStr.isNotEmpty) {
        try {
          final decoded = jsonDecode(dataStr);
          if (decoded is Map && decoded['status'] != null) {
            status = '${decoded['status']}';
          }
        } catch (_) {}
      }
      if (currentId != null) {
        frames.add((seq: currentId!, status: status));
      }
      currentId = null;
      currentEvent = null;
      dataLines.clear();
    }

    for (final line in const LineSplitter().convert(body)) {
      if (line.isEmpty) {
        flush();
      } else if (line.startsWith('id:')) {
        currentId = int.tryParse(line.substring(3).trim());
      } else if (line.startsWith('event:')) {
        currentEvent = line.substring(6).trim();
      } else if (line.startsWith('data:')) {
        dataLines.add(line.substring(5).trim());
      }
    }
    flush();
    return frames;
  }

  /// Report only a bounded failure category, never event/source bodies or
  /// exception text that could include note data. Diagnostics cannot affect
  /// owner fences or start another execution.
  void reportProgressFailure(Object error, StackTrace stack) {
    final kind = error is ApiError
        ? 'http'
        : error is FormatException
        ? 'protocol'
        : error is TranscriptionSessionChangedException
        ? 'session_changed'
        : error is http.ClientException || isIoNetworkException(error)
        ? 'transport'
        : 'unknown';
    try {
      api.onError?.call(
        _ContentJobProgressFailure(
          kind,
          error is ApiError ? error.status : null,
        ),
        stack,
        'GET /me/content_jobs/:job_id/events failure=$kind${error is ApiError && error.status >= 100 && error.status <= 599 ? ' status=${error.status}' : ''}',
      );
    } on Object {
      // A failed diagnostic must not change the private result/retry flow.
    }
  }

  /// Resumes SSE events from `GET /me/content_jobs/{id}/events?after=<seq>` with
  /// `Last-Event-ID` header without re-uploading any files.
  Future<ContentJobDraft?> resumeJob(
    String noteId, {
    void Function(int sequence, String status)? onProgress,
  }) async {
    if (!enabled) return null;
    final session = await _verifiedSession();
    session.requireCurrent();
    final key = _ownerNoteKey(session, noteId);
    final epoch = _advanceEpoch(key);
    final ref = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return null;
    if (ref == null || ref.jobId == null) return null;
    if (ref.status == 'result_inserted' || ref.status == 'result_discarded') {
      return null;
    }
    final savedDraft = await persistence.loadDraft(session.accountId, noteId);
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return null;
    if (savedDraft?.jobId == ref.jobId) {
      return savedDraft!.accepted ? null : savedDraft;
    }
    if (_isBackendTerminal(ref.status)) {
      return _fetchTerminalResult(session, noteId, ref, key: key, epoch: epoch);
    }

    var currentRef = ref;
    var nextSeq = ref.lastEventSeq;
    var status = ref.status;
    var reconnectAttempts = 0;

    while (true) {
      final uri =
          Uri.parse(
            '${api.base}/me/content_jobs/${currentRef.jobId}/events',
          ).replace(
            queryParameters: {if (nextSeq > 0) 'after': '$nextSeq'},
          );
      final req = http.Request('GET', uri);
      req.headers['accept'] = 'text/event-stream';
      req.headers.addAll(session.headers(mutation: false));
      if (nextSeq > 0) {
        req.headers['last-event-id'] = '$nextSeq';
      }
      session.requireCurrent();
      try {
        final response = await api.client.send(req);
        try {
          session.requireCurrent();
        } on TranscriptionSessionChangedException {
          // The headers arrived after this account snapshot expired. This stream
          // belongs to this request, so cancel only its body subscription; the
          // shared ApiAdapter client remains available to other requests.
          await response.stream.listen((_) {}, onError: (Object _) {}).cancel();
          rethrow;
        }
        if (!_isCurrentEpoch(key, epoch)) {
          await response.stream.listen((_) {}, onError: (Object _) {}).cancel();
          return null;
        }
        if (response.statusCode >= 400) {
          await response.stream.drain<void>();
          session.requireCurrent();
          throw ApiError(
            response.statusCode,
            'Failed to read content job events',
          );
        }

        final contentType = response.headers['content-type'] ?? '';
        if (contentType.toLowerCase().contains('application/json')) {
          final body = await response.stream.bytesToString();
          session.requireCurrent();
          if (!_isCurrentEpoch(key, epoch)) return null;
          final decoded = jsonDecode(body);
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('Invalid content job event response.');
          }
          nextSeq = (decoded['last_event_seq'] as num?)?.toInt() ?? nextSeq;
          status = '${decoded['status'] ?? status}';
        } else {
          await for (final frame in _parseContentJobSse(response.stream)) {
            if (!_isCurrentEpoch(key, epoch)) break;
            session.requireCurrent();
            if (frame.seq <= nextSeq) continue;
            nextSeq = frame.seq;
            status = frame.status;
            currentRef = currentRef.copyWith(
              lastEventSeq: nextSeq,
              status: status,
            );
            await persistence.saveRef(session.accountId, currentRef);
            session.requireCurrent();
            if (!_isCurrentEpoch(key, epoch)) break;
            onProgress?.call(frame.seq, frame.status);
          }
        }
        break;
      } on Object catch (error, stack) {
        if (error is! http.ClientException && !isIoNetworkException(error)) {
          rethrow;
        }
        final recovery = await _recoverKnownTransportFailure(
          session,
          noteId,
          currentRef.copyWith(lastEventSeq: nextSeq, status: status),
          key: key,
          epoch: epoch,
          canReconnect: reconnectAttempts < maxSseReconnectAttempts,
          error: error,
          stack: stack,
        );
        if (recovery.finished) return recovery.draft;
        final resumedRef = recovery.activeRef!;
        final progressed =
            resumedRef.lastEventSeq != nextSeq || resumedRef.status != status;
        nextSeq = resumedRef.lastEventSeq;
        status = resumedRef.status;
        currentRef = resumedRef;
        if (progressed) {
          onProgress?.call(nextSeq, status);
        }
        reconnectAttempts += 1;
        final delay = (sseReconnectDelay ?? _defaultSseReconnectDelay)(
          reconnectAttempts,
        );
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
        }
        session.requireCurrent();
        if (!_isCurrentEpoch(key, epoch)) return null;
      }
    }

    if (!_isCurrentEpoch(key, epoch)) return null;
    session.requireCurrent();
    await persistence.saveRef(
      session.accountId,
      currentRef.copyWith(lastEventSeq: nextSeq, status: status),
    );
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return null;

    if (_isBackendTerminal(status)) {
      return _fetchTerminalResult(
        session,
        noteId,
        currentRef.copyWith(lastEventSeq: nextSeq, status: status),
        key: key,
        epoch: epoch,
      );
    }
    return null;
  }

  Future<({bool finished, ContentJobDraft? draft, ContentJobRef? activeRef})>
  _recoverKnownTransportFailure(
    TranscriptionSession session,
    String noteId,
    ContentJobRef ref, {
    required String key,
    required int epoch,
    required bool canReconnect,
    required Object error,
    required StackTrace stack,
  }) async {
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) {
      return (finished: true, draft: null, activeRef: null);
    }
    // Read only the already accepted durable job; never POST/reexecute a model.
    final job = await api.request(
      '/me/content_jobs/${ref.jobId}',
      headers: session.headers(mutation: false),
    );
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) {
      return (finished: true, draft: null, activeRef: null);
    }
    if (job['job_id'] == ref.jobId) {
      final serverStatus = '${job['status'] ?? ''}';
      if (_isBackendTerminal(serverStatus)) {
        final draft = await _persistTerminalProjection(
          session,
          noteId,
          ref,
          job,
          key: key,
          epoch: epoch,
        );
        return (finished: true, draft: draft, activeRef: null);
      }
      if (canReconnect && isActiveStatus(serverStatus)) {
        final cursor =
            (job['event_cursor'] as num?)?.toInt() ??
            (job['last_event_seq'] as num?)?.toInt() ??
            ref.lastEventSeq;
        final mergedSeq = cursor > ref.lastEventSeq ? cursor : ref.lastEventSeq;
        final nextRef = ref.copyWith(
          lastEventSeq: mergedSeq,
          status: serverStatus,
        );
        await persistence.saveRef(session.accountId, nextRef);
        session.requireCurrent();
        if (!_isCurrentEpoch(key, epoch)) {
          return (finished: true, draft: null, activeRef: null);
        }
        return (finished: false, draft: null, activeRef: nextRef);
      }
    }
    Error.throwWithStackTrace(error, stack);
  }

  Future<ContentJobDraft?> _fetchTerminalResult(
    TranscriptionSession session,
    String noteId,
    ContentJobRef ref, {
    required String key,
    required int epoch,
  }) async {
    final job = await api.request(
      '/me/content_jobs/${ref.jobId}',
      headers: session.headers(mutation: false),
    );
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return null;
    return _persistTerminalProjection(
      session,
      noteId,
      ref,
      job,
      key: key,
      epoch: epoch,
    );
  }

  Future<ContentJobDraft?> _persistTerminalProjection(
    TranscriptionSession session,
    String noteId,
    ContentJobRef ref,
    Map<String, dynamic> job, {
    required String key,
    required int epoch,
  }) async {
    if (!_isCurrentEpoch(key, epoch)) return null;
    if (job['job_id'] != ref.jobId || job['status'] is! String) {
      throw const FormatException('Invalid content job result.');
    }
    final status = job['status'] as String;
    if (!_isBackendTerminal(status)) {
      throw const FormatException('Content job response is not terminal.');
    }
    final rawError = job['error'];
    final errorCode = rawError is Map && rawError['code'] is String
        ? rawError['code'] as String
        : null;
    final errorMessage = rawError is Map && rawError['message'] is String
        ? rawError['message'] as String
        : null;
    final nextRef = ref.copyWith(
      status: status,
      lastEventSeq: (job['event_cursor'] as num?)?.toInt() ?? ref.lastEventSeq,
      errorCode: errorCode,
      errorMessage: errorMessage,
      clearError: errorCode == null && errorMessage == null,
    );
    final rawDraft = job['draft'];
    ContentJobDraft? draft;
    if (rawDraft != null) {
      if (rawDraft is! Map ||
          rawDraft['format'] != 'markdown' ||
          rawDraft['text'] is! String) {
        throw const FormatException('Invalid content job draft.');
      }
      final text = rawDraft['text'] as String;
      if (text.trim().isNotEmpty) {
        draft = ContentJobDraft(
          noteId: noteId,
          jobId: ref.jobId!,
          extractedText: text,
          accepted: false,
        );
      }
    }
    if (!_isCurrentEpoch(key, epoch)) return null;
    final saved = await persistence.saveTerminalProjection(
      session.accountId,
      ref,
      nextRef,
      draft,
    );
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch) || !saved) return null;
    if (_hasTemporaryInputIntent(ref)) {
      await _cleanupInputs(session, noteId, nextRef, key: key, epoch: epoch);
    }
    return draft;
  }

  bool _hasTemporaryInputIntent(ContentJobRef ref) =>
      ref.temporaryInputs ||
      (ref.requestText?.startsWith(
            'Answer the owner question using only the supplied note snapshot and explicitly selected resources.',
          ) ??
          false); // Unambiguous legacy2.5 Q&A request, not a title inference.

  Future<void> _cleanupInputs(
    TranscriptionSession session,
    String noteId,
    ContentJobRef ref, {
    required String key,
    required int epoch,
  }) async {
    var pending = false;
    try {
      session.requireCurrent();
      final receipt = await api.request(
        '/me/content_jobs/${ref.jobId}/inputs',
        method: 'DELETE',
        headers: session.headers(mutation: true),
      );
      if (receipt['job_id'] != ref.jobId ||
          receipt['draft_preserved'] != true ||
          receipt['original_assets_preserved'] != true ||
          receipt['deleted_input_copies'] is! num ||
          receipt['protected_originals_or_shared_inputs'] is! num) {
        throw const FormatException('Invalid temporary input cleanup receipt.');
      }
      session.requireCurrent();
    } on TranscriptionSessionChangedException {
      rethrow;
    } on ApiError catch (error) {
      // Server 404/410 means temporary inputs are already gone.
      pending = error.status != 404 && error.status != 410;
    } on Object {
      pending =
          true; // Keep the private answer; retry never starts another model.
    }
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return;
    final current = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch) || current?.jobId != ref.jobId) return;
    await persistence.saveRef(
      session.accountId,
      current!.copyWith(
        inputCleanupPending: pending,
        inputCleanupConfirmed: !pending,
      ),
    );
  }

  /// Clears an interrupted upload or terminal request state so the owner can
  /// modify files or start a fresh question without being locked out.
  Future<void> clearPendingRequest(String noteId) async {
    if (!enabled) return;
    final session = await _verifiedSession();
    final key = _ownerNoteKey(session, noteId);
    _advanceEpoch(key);
    final ref = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (ref == null) return;
    final isActiveBackendJob =
        ref.jobId != null &&
        !_isBackendTerminal(ref.status) &&
        ref.status != 'result_inserted' &&
        ref.status != 'result_discarded';
    if (isActiveBackendJob) {
      throw StateError('Cancel the running job before starting a new request.');
    }
    await persistence.clearNoteState(session.accountId, noteId);
    session.requireCurrent();
  }

  /// Dismisses a pending temporary-input cleanup notice after retention of the
  /// answer so subsequent questions remain unblocked.
  Future<void> dismissCleanupPending(String noteId) async {
    if (!enabled) return;
    final session = await _verifiedSession();
    final key = _ownerNoteKey(session, noteId);
    _advanceEpoch(key);
    final ref = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (ref == null || !ref.inputCleanupPending) return;
    await persistence.saveRef(
      session.accountId,
      ref.copyWith(inputCleanupPending: false),
    );
    session.requireCurrent();
  }

  Future<void> retryInputCleanup(String noteId) async {
    final session = await _verifiedSession();
    final key = _ownerNoteKey(session, noteId);
    final epoch = _advanceEpoch(key);
    final ref = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch) ||
        ref?.jobId == null ||
        !_hasTemporaryInputIntent(ref!)) {
      return;
    }
    await _cleanupInputs(session, noteId, ref, key: key, epoch: epoch);
  }

  /// Cancels only this owner's active job. The server returns its durable
  /// terminal projection, including any partial draft; the shared HTTP client
  /// is never closed or otherwise modified.
  Future<ContentJobDraft?> cancelJob(String noteId) async {
    if (!enabled) throw StateError('Cortex content jobs are disabled.');
    final session = await _verifiedSession();
    final key = _ownerNoteKey(session, noteId);
    final epoch = _advanceEpoch(key);
    final ref = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return null;
    if (ref?.jobId == null) return null;
    if (_isBackendTerminal(ref!.status)) {
      return _fetchTerminalResult(session, noteId, ref, key: key, epoch: epoch);
    }
    session.requireCurrent();
    final response = await api.request(
      '/me/content_jobs/${ref.jobId}/execution',
      method: 'DELETE',
      headers: session.headers(mutation: true),
    );
    session.requireCurrent();
    if (!_isCurrentEpoch(key, epoch)) return null;
    if (response['job_id'] != ref.jobId) {
      throw const FormatException('Invalid content job cancellation result.');
    }
    // DELETE returns the same owner-scoped durable projection as GET detail.
    return _persistTerminalProjection(
      session,
      noteId,
      ref,
      response,
      key: key,
      epoch: epoch,
    );
  }

  Future<TranscriptionSession> _verifiedSession() async {
    final provider = sessionProvider;
    if (provider == null) throw const TranscriptionSignInRequiredException();
    final session = await provider();
    if (session == null) throw const TranscriptionSignInRequiredException();
    session.requireCurrent();
    return session;
  }

  Future<ContentJobReviewState> loadReviewState(String noteId) async {
    if (!enabled) return const ContentJobReviewState();
    final session = await _verifiedSession();
    var ref = await persistence.loadRef(session.accountId, noteId);
    session.requireCurrent();
    if (ref?.jobId != null &&
        _hasTemporaryInputIntent(ref!) &&
        !ref.inputCleanupPending &&
        !ref.inputCleanupConfirmed &&
        (_isBackendTerminal(ref.status) ||
            ref.status == 'result_inserted' ||
            ref.status == 'result_discarded')) {
      final key = _ownerNoteKey(session, noteId);
      final epoch = _advanceEpoch(key);
      await _cleanupInputs(session, noteId, ref, key: key, epoch: epoch);
      ref = await persistence.loadRef(session.accountId, noteId);
      session.requireCurrent();
    }
    final draft = await persistence.loadDraft(session.accountId, noteId);
    session.requireCurrent();
    return ContentJobReviewState(
      ref: ref,
      draft: draft?.jobId == ref?.jobId ? draft : null,
    );
  }

  /// Marks a result as inserted into the local note. The draft remains
  /// durable so resume cannot insert it a second time after reopening.
  Future<void> markDraftInserted(String noteId, String jobId) async {
    if (!enabled) throw StateError('Cortex content jobs are disabled.');
    final session = await _verifiedSession();
    final draft = await persistence.loadDraft(session.accountId, noteId);
    session.requireCurrent();
    if (draft == null || draft.jobId != jobId) {
      throw StateError('The saved content job result changed.');
    }
    await persistence.finishDraft(
      session.accountId,
      noteId,
      jobId,
      inserted: true,
    );
    session.requireCurrent();
  }

  /// Discards only this owner's local review result; server history and
  /// uploaded files remain governed by the content-job API.
  Future<void> discardDraft(String noteId, String jobId) async {
    if (!enabled) throw StateError('Cortex content jobs are disabled.');
    final session = await _verifiedSession();
    final draft = await persistence.loadDraft(session.accountId, noteId);
    session.requireCurrent();
    if (draft == null || draft.jobId != jobId) return;
    await persistence.finishDraft(
      session.accountId,
      noteId,
      jobId,
      inserted: false,
    );
    session.requireCurrent();
  }
}

Stream<({int seq, String status})> _parseContentJobSse(
  Stream<List<int>> bytes,
) async* {
  const maxFrameCharacters = 64 * 1024;
  int? id;
  String? event;
  final data = <String>[];
  var frameCharacters = 0;

  ({int seq, String status})? flush() {
    final eventId = id;
    if (eventId == null) return null;
    var status = event ?? 'running';
    if (data.isNotEmpty) {
      final decoded = jsonDecode(data.join('\n'));
      if (decoded is Map && decoded['status'] is String) {
        status = decoded['status'] as String;
      }
    }
    return (seq: eventId, status: status);
  }

  ({int seq, String status})? consumeLine(String line) {
    frameCharacters += line.length + 1;
    if (frameCharacters > maxFrameCharacters) {
      throw const FormatException('Content job event frame is too large.');
    }
    if (line.isEmpty) {
      final frame = flush();
      id = null;
      event = null;
      data.clear();
      frameCharacters = 0;
      return frame;
    }
    if (line.startsWith(':')) return null;
    if (line.startsWith('id:')) {
      id = int.tryParse(line.substring(3).trim());
    } else if (line.startsWith('event:')) {
      event = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      data.add(line.substring(5).trim());
    }
    return null;
  }

  var pendingLine = '';
  await for (final chunk in bytes.transform(utf8.decoder)) {
    final text = pendingLine + chunk;
    var lineStart = 0;
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code != 10 && code != 13) continue;
      if (code == 13 && i == text.length - 1) break;
      final frame = consumeLine(text.substring(lineStart, i));
      if (frame != null) yield frame;
      if (code == 13 && text.codeUnitAt(i + 1) == 10) i++;
      lineStart = i + 1;
    }
    pendingLine = text.substring(lineStart);
    if (pendingLine.length > maxFrameCharacters) {
      throw const FormatException('Content job event line is too large.');
    }
  }

  if (pendingLine.endsWith('\r')) {
    final frame = consumeLine(pendingLine.substring(0, pendingLine.length - 1));
    if (frame != null) yield frame;
    final finalFrame = consumeLine('');
    if (finalFrame != null) yield finalFrame;
  } else if (pendingLine.isNotEmpty) {
    final frame = consumeLine(pendingLine);
    if (frame != null) yield frame;
  }
  final finalFrame = flush();
  if (finalFrame != null) yield finalFrame;
}

final class _ContentJobProgressFailure implements Exception {
  const _ContentJobProgressFailure(this.kind, this.status);
  final String kind;
  final int? status;
  @override
  String toString() =>
      'Content job progress failure: $kind${status == null ? '' : ' (HTTP $status)'}';
}
