import '../models/transcription_session.dart';
import 'content_job_models.dart';

/// Unsupported stub for platforms without local file storage.
final class FileContentJobPersistence implements ContentJobPersistence {
  final Object file;

  FileContentJobPersistence(this.file);

  @override
  Future<ContentJobRef?> loadRef(String accountId, String noteId) =>
      throw UnsupportedError('File persistence requires local storage.');

  @override
  Future<void> saveRef(String accountId, ContentJobRef ref) =>
      throw UnsupportedError('File persistence requires local storage.');

  @override
  Future<void> saveDraft(String accountId, ContentJobDraft draft) =>
      throw UnsupportedError('File persistence requires local storage.');

  @override
  Future<ContentJobDraft?> loadDraft(String accountId, String noteId) =>
      throw UnsupportedError('File persistence requires local storage.');

  @override
  Future<bool> saveTerminalProjection(
    String accountId,
    ContentJobRef expectedRef,
    ContentJobRef terminalRef,
    ContentJobDraft? draft,
  ) => throw UnsupportedError('File persistence requires local storage.');

  @override
  Future<void> finishDraft(
    String accountId,
    String noteId,
    String jobId, {
    required bool inserted,
  }) => throw UnsupportedError('File persistence requires local storage.');

  @override
  Future<void> clearNoteState(String accountId, String noteId) =>
      throw UnsupportedError('File persistence requires local storage.');
}

/// Builds note snapshot bytes in memory when local file storage is unavailable.
Future<List<int>> loadOrSaveSnapshotPdf(
  ContentJobPersistence persistence, {
  required TranscriptionSession session,
  required String noteId,
  required int revision,
  required bool Function(String status) isBackendTerminal,
  required Future<List<int>> Function() buildPdf,
}) => buildPdf();
