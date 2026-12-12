import 'dart:convert';

enum ContentJobKind {
  extraction('extraction'),
  studyNotes('study_notes');

  const ContentJobKind(this.code);
  final String code;
}

final class ContentJobSelectedFile {
  final String filename;
  final String contentType;
  final List<int>? bytes;
  final int? size;
  final Future<List<int>> Function()? readBytes;

  const ContentJobSelectedFile({
    required this.filename,
    required this.contentType,
    this.bytes,
    this.size,
    this.readBytes,
  });

  Future<List<int>> loadBytes() async {
    final data = bytes;
    if (data != null) return data;
    final read = readBytes;
    if (read == null) throw StateError('Selected file bytes are unavailable.');
    return read();
  }
}

final class ContentJobFileIdentity {
  const ContentJobFileIdentity({
    required this.filename,
    required this.contentType,
    required this.size,
    required this.sha256,
  });

  final String filename;
  final String contentType;
  final int size;
  final String sha256;

  Map<String, Object?> toJson() => {
    'filename': filename,
    'content_type': contentType,
    'size': size,
    'sha256': sha256,
  };

  factory ContentJobFileIdentity.fromJson(Map<String, dynamic> json) =>
      ContentJobFileIdentity(
        filename: '${json['filename']}',
        contentType: '${json['content_type']}',
        size: (json['size'] as num).toInt(),
        sha256: '${json['sha256']}',
      );

  bool matches(ContentJobFileIdentity other) =>
      filename == other.filename &&
      contentType == other.contentType &&
      size == other.size &&
      sha256 == other.sha256;
}

final class ContentJobRef {
  final String noteId;
  final String clientJobId;
  final String? jobId;
  final int lastEventSeq;
  final String status;
  final List<String> uploadedFileIds;
  final ContentJobKind? kind;
  final List<ContentJobFileIdentity> selectedFiles;
  final String? errorCode;
  final String? errorMessage;
  final bool temporaryInputs;
  final bool inputCleanupPending;
  final bool inputCleanupConfirmed;

  const ContentJobRef({
    required this.noteId,
    required this.clientJobId,
    this.jobId,
    this.lastEventSeq = 0,
    required this.status,
    required this.uploadedFileIds,
    this.kind,
    this.selectedFiles = const [],
    this.errorCode,
    this.errorMessage,
    this.requestTextHash,
    this.requestText,
    this.temporaryInputs = false,
    this.inputCleanupPending = false,
    this.inputCleanupConfirmed = false,
  });

  final String? requestTextHash;
  final String? requestText;

  ContentJobRef copyWith({
    String? jobId,
    int? lastEventSeq,
    String? status,
    List<String>? uploadedFileIds,
    ContentJobKind? kind,
    List<ContentJobFileIdentity>? selectedFiles,
    String? errorCode,
    String? errorMessage,
    bool clearError = false,
    String? requestTextHash,
    String? requestText,
    bool? temporaryInputs,
    bool? inputCleanupPending,
    bool? inputCleanupConfirmed,
  }) => ContentJobRef(
    noteId: noteId,
    clientJobId: clientJobId,
    jobId: jobId ?? this.jobId,
    lastEventSeq: lastEventSeq ?? this.lastEventSeq,
    status: status ?? this.status,
    uploadedFileIds: uploadedFileIds ?? this.uploadedFileIds,
    kind: kind ?? this.kind,
    selectedFiles: selectedFiles ?? this.selectedFiles,
    errorCode: clearError ? null : errorCode ?? this.errorCode,
    errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
    requestTextHash: requestTextHash ?? this.requestTextHash,
    requestText: requestText ?? this.requestText,
    temporaryInputs: temporaryInputs ?? this.temporaryInputs,
    inputCleanupPending: inputCleanupPending ?? this.inputCleanupPending,
    inputCleanupConfirmed: inputCleanupConfirmed ?? this.inputCleanupConfirmed,
  );

  Map<String, Object?> toJson() => {
    'note_id': noteId,
    'client_job_id': clientJobId,
    'job_id': jobId,
    'last_event_seq': lastEventSeq,
    'status': status,
    'uploaded_file_ids': uploadedFileIds,
    'kind': kind?.code,
    'selected_files': [for (final file in selectedFiles) file.toJson()],
    'error_code': errorCode,
    'error_message': errorMessage,
    'temporary_inputs': temporaryInputs,
    'input_cleanup_pending': inputCleanupPending,
    'input_cleanup_confirmed': inputCleanupConfirmed,
    if (requestTextHash != null) 'request_text_hash': requestTextHash,
    if (requestText != null) 'request_text': requestText,
  };

  factory ContentJobRef.fromJson(Map<String, dynamic> j) => ContentJobRef(
    noteId: '${j['note_id']}',
    clientJobId: '${j['client_job_id']}',
    jobId: j['job_id'] as String?,
    lastEventSeq: (j['last_event_seq'] as num?)?.toInt() ?? 0,
    status: '${j['status'] ?? 'pending'}',
    uploadedFileIds: ((j['uploaded_file_ids'] as List?) ?? const [])
        .map((e) => '$e')
        .toList(),
    kind: _contentJobKind(j['kind']),
    selectedFiles: ((j['selected_files'] as List?) ?? const [])
        .map(
          (e) => ContentJobFileIdentity.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList(),
    errorCode: j['error_code'] as String?,
    errorMessage: j['error_message'] as String?,
    requestTextHash: j['request_text_hash'] as String?,
    requestText: j['request_text'] as String?,
    temporaryInputs: j['temporary_inputs'] == true,
    inputCleanupPending: j['input_cleanup_pending'] == true,
    inputCleanupConfirmed: j['input_cleanup_confirmed'] == true,
  );
}

ContentJobKind? _contentJobKind(Object? code) {
  for (final kind in ContentJobKind.values) {
    if (kind.code == code) return kind;
  }
  return null;
}

final class ContentJobDraft {
  final String noteId;
  final String jobId;
  final String extractedText;
  final bool accepted;

  const ContentJobDraft({
    required this.noteId,
    required this.jobId,
    required this.extractedText,
    this.accepted = false,
  });

  Map<String, Object?> toJson() => {
    'note_id': noteId,
    'job_id': jobId,
    'extracted_text': extractedText,
    'accepted': accepted,
  };

  factory ContentJobDraft.fromJson(Map<String, dynamic> j) => ContentJobDraft(
    noteId: '${j['note_id']}',
    jobId: '${j['job_id']}',
    extractedText: '${j['extracted_text'] ?? ''}',
    accepted: (j['accepted'] as bool?) ?? false,
  );
}

final class ContentJobReviewState {
  const ContentJobReviewState({this.ref, this.draft});

  final ContentJobRef? ref;
  final ContentJobDraft? draft;
}

abstract interface class ContentJobPersistence {
  Future<ContentJobRef?> loadRef(String accountId, String noteId);
  Future<void> saveRef(String accountId, ContentJobRef ref);
  Future<void> saveDraft(String accountId, ContentJobDraft draft);
  Future<ContentJobDraft?> loadDraft(String accountId, String noteId);
  Future<bool> saveTerminalProjection(
    String accountId,
    ContentJobRef expectedRef,
    ContentJobRef terminalRef,
    ContentJobDraft? draft,
  );
  Future<void> finishDraft(
    String accountId,
    String noteId,
    String jobId, {
    required bool inserted,
  });
  Future<void> clearNoteState(String accountId, String noteId);
}

final class InMemoryContentJobPersistence implements ContentJobPersistence {
  final Map<String, ContentJobRef> _refs = {};
  final Map<String, ContentJobDraft> _drafts = {};

  String _key(String accountId, String noteId) =>
      jsonEncode([accountId, noteId]);

  @override
  Future<ContentJobRef?> loadRef(String accountId, String noteId) async =>
      _refs[_key(accountId, noteId)];

  @override
  Future<void> saveRef(String accountId, ContentJobRef ref) async {
    _refs[_key(accountId, ref.noteId)] = ref;
  }

  @override
  Future<void> saveDraft(String accountId, ContentJobDraft draft) async {
    _drafts[_key(accountId, draft.noteId)] = draft;
  }

  @override
  Future<ContentJobDraft?> loadDraft(String accountId, String noteId) async =>
      _drafts[_key(accountId, noteId)];

  @override
  Future<bool> saveTerminalProjection(
    String accountId,
    ContentJobRef expectedRef,
    ContentJobRef terminalRef,
    ContentJobDraft? draft,
  ) async {
    final key = _key(accountId, expectedRef.noteId);
    final current = _refs[key];
    if (current?.jobId != expectedRef.jobId ||
        current?.clientJobId != expectedRef.clientJobId ||
        current?.status == 'result_inserted' ||
        current?.status == 'result_discarded' ||
        terminalRef.jobId != expectedRef.jobId ||
        terminalRef.clientJobId != expectedRef.clientJobId) {
      return false;
    }
    _refs[key] = terminalRef;
    if (draft != null) _drafts[key] = draft;
    return true;
  }

  @override
  Future<void> finishDraft(
    String accountId,
    String noteId,
    String jobId, {
    required bool inserted,
  }) async {
    final key = _key(accountId, noteId);
    final draft = _drafts[key];
    final ref = _refs[key];
    if (draft?.jobId != jobId || ref?.jobId != jobId) {
      throw StateError('The saved content job result changed.');
    }
    _refs[key] = ref!.copyWith(
      status: inserted ? 'result_inserted' : 'result_discarded',
    );
    if (inserted) {
      _drafts[key] = ContentJobDraft(
        noteId: draft!.noteId,
        jobId: draft.jobId,
        extractedText: draft.extractedText,
        accepted: true,
      );
    } else {
      _drafts.remove(key);
    }
  }

  @override
  Future<void> clearNoteState(String accountId, String noteId) async {
    final key = _key(accountId, noteId);
    _refs.remove(key);
    _drafts.remove(key);
  }
}
