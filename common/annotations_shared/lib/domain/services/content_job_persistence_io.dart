import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../models/transcription_session.dart';
import 'content_job_models.dart';

final class FileContentJobPersistence implements ContentJobPersistence {
  final File file;

  FileContentJobPersistence(this.file);

  Map<String, dynamic> _read() {
    if (!file.existsSync()) return {};
    return Map<String, dynamic>.from(
      jsonDecode(file.readAsStringSync()) as Map,
    );
  }

  // Older note-only keys are intentionally left untouched and never adopted:
  // their owner cannot be established safely.
  String _key(String accountId, String noteId) =>
      jsonEncode([accountId, noteId]);

  void _write(Map<String, dynamic> data) {
    file.parent.createSync(recursive: true);
    final unix = Platform.isLinux || Platform.isAndroid || Platform.isMacOS;
    final pending = File('${file.path}.pending');
    pending.createSync();
    if (unix && Process.runSync('chmod', ['600', pending.path]).exitCode != 0) {
      throw StateError('Cannot protect private job storage');
    }
    pending.writeAsStringSync(jsonEncode(data), flush: true);
    pending.renameSync(file.path);
  }

  @override
  Future<ContentJobRef?> loadRef(String accountId, String noteId) async {
    final refs = _read()['refs'];
    final key = _key(accountId, noteId);
    if (refs is! Map || refs[key] is! Map) return null;
    return ContentJobRef.fromJson(Map<String, dynamic>.from(refs[key] as Map));
  }

  @override
  Future<void> saveRef(String accountId, ContentJobRef ref) async {
    final data = _read();
    final refs = Map<String, dynamic>.from((data['refs'] as Map?) ?? const {});
    refs[_key(accountId, ref.noteId)] = ref.toJson();
    data['refs'] = refs;
    _write(data);
  }

  @override
  Future<ContentJobDraft?> loadDraft(String accountId, String noteId) async {
    final drafts = _read()['drafts'];
    final key = _key(accountId, noteId);
    if (drafts is! Map || drafts[key] is! Map) return null;
    return ContentJobDraft.fromJson(
      Map<String, dynamic>.from(drafts[key] as Map),
    );
  }

  @override
  Future<bool> saveTerminalProjection(
    String accountId,
    ContentJobRef expectedRef,
    ContentJobRef terminalRef,
    ContentJobDraft? draft,
  ) async {
    final data = _read();
    final key = _key(accountId, expectedRef.noteId);
    final refs = Map<String, dynamic>.from((data['refs'] as Map?) ?? const {});
    final rawRef = refs[key];
    if (rawRef is! Map) return false;
    final current = ContentJobRef.fromJson(Map<String, dynamic>.from(rawRef));
    if (current.jobId != expectedRef.jobId ||
        current.clientJobId != expectedRef.clientJobId ||
        current.status == 'result_inserted' ||
        current.status == 'result_discarded' ||
        terminalRef.jobId != expectedRef.jobId ||
        terminalRef.clientJobId != expectedRef.clientJobId) {
      return false;
    }
    refs[key] = terminalRef.toJson();
    data['refs'] = refs;
    if (draft != null) {
      final drafts = Map<String, dynamic>.from(
        (data['drafts'] as Map?) ?? const {},
      );
      drafts[key] = draft.toJson();
      data['drafts'] = drafts;
    }
    _write(data);
    return true;
  }

  @override
  Future<void> saveDraft(String accountId, ContentJobDraft draft) async {
    final data = _read();
    final drafts = Map<String, dynamic>.from(
      (data['drafts'] as Map?) ?? const {},
    );
    drafts[_key(accountId, draft.noteId)] = draft.toJson();
    data['drafts'] = drafts;
    _write(data);
  }

  @override
  Future<void> finishDraft(
    String accountId,
    String noteId,
    String jobId, {
    required bool inserted,
  }) async {
    final data = _read();
    final key = _key(accountId, noteId);
    final refs = Map<String, dynamic>.from((data['refs'] as Map?) ?? const {});
    final rawRef = refs[key];
    if (rawRef is! Map || rawRef['job_id'] != jobId) {
      throw StateError(
        'The content job changed before the result was handled.',
      );
    }
    refs[key] = ContentJobRef.fromJson(Map<String, dynamic>.from(rawRef))
        .copyWith(status: inserted ? 'result_inserted' : 'result_discarded')
        .toJson();
    data['refs'] = refs;
    final drafts = Map<String, dynamic>.from(
      (data['drafts'] as Map?) ?? const {},
    );
    final rawDraft = drafts[key];
    if (rawDraft is! Map || rawDraft['job_id'] != jobId) {
      throw StateError('The saved content job result changed.');
    }
    if (inserted) {
      final draft = ContentJobDraft.fromJson(
        Map<String, dynamic>.from(rawDraft),
      );
      drafts[key] = ContentJobDraft(
        noteId: draft.noteId,
        jobId: draft.jobId,
        extractedText: draft.extractedText,
        accepted: true,
      ).toJson();
    } else {
      drafts.remove(key);
    }
    data['drafts'] = drafts;
    _write(data);
  }

  @override
  Future<void> clearNoteState(String accountId, String noteId) async {
    final data = _read();
    final key = _key(accountId, noteId);
    final refs = Map<String, dynamic>.from((data['refs'] as Map?) ?? const {});
    final drafts = Map<String, dynamic>.from(
      (data['drafts'] as Map?) ?? const {},
    );
    final changed = refs.remove(key) != null || drafts.remove(key) != null;
    if (!changed) return;
    data['refs'] = refs;
    data['drafts'] = drafts;
    _write(data);
  }
}

/// Loads or caches a private note snapshot PDF on local file storage.
Future<List<int>> loadOrSaveSnapshotPdf(
  ContentJobPersistence persistence, {
  required TranscriptionSession session,
  required String noteId,
  required int revision,
  required bool Function(String status) isBackendTerminal,
  required Future<List<int>> Function() buildPdf,
}) async {
  if (persistence is! FileContentJobPersistence) {
    return buildPdf();
  }
  final identity = sha256
      .convert(
        utf8.encode(jsonEncode([session.accountId, noteId, revision])),
      )
      .toString();
  final directory = Directory('${persistence.file.parent.path}/snapshots');
  await directory.create(recursive: true);
  final file = File('${directory.path}/$identity.pdf');
  final previous = await persistence.loadRef(session.accountId, noteId);
  session.requireCurrent();
  final resuming =
      previous != null &&
      !isBackendTerminal(previous.status) &&
      previous.status != 'result_inserted' &&
      previous.status != 'result_discarded';
  // A new explicit question gets a fresh view of live cards. Only the
  // same interrupted request reuses its frozen snapshot bytes.
  if (!resuming && await file.exists()) await file.delete();
  if (await file.exists()) {
    return file.readAsBytes();
  }
  final bytes = await buildPdf();
  session.requireCurrent();
  final temporary = File('${file.path}.pending');
  await temporary.writeAsBytes(bytes, flush: true);
  await temporary.rename(file.path);
  if (Platform.isLinux || Platform.isAndroid || Platform.isMacOS) {
    await Process.run('chmod', ['700', directory.path]);
    await Process.run('chmod', ['600', file.path]);
  }
  return bytes;
}
