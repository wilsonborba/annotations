import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../core/settings.dart';
import '../../dal/local/device_note_store.dart';
import '../../dal/remote/aes_cbc.dart';
import 'installed_account.dart';
import 'native_auth_service.dart';

import '../../core/platform_profile.dart';
import '../models/local_note.dart';
import '../models/note_document.dart';
import 'local_note_store.dart';
import 'note_backup_service.dart';
import 'note_sync_service.dart';

/// The writer workspace of an installed app (annotations#38 scope 3 and 8):
/// the notes on this device, their projects and tags, and the backup. The
/// browser has none (D1.2).
class LocalWorkspace {
  LocalWorkspace({
    required this.store,
    required this.catalog,
    required this.profile,
    NoteBackupService? backup,
  }) : backup = backup ?? NoteBackupService();

  final LocalNoteStore store;
  final ProjectTagCatalog catalog;
  final PlatformProfile profile;
  final NoteBackupService backup;

  static final _original = DocumentSchema('note-original', 1);

  final _open = <String, int>{};

  /// Marks the note [id] as open in an editor. A cloud pull never replaces
  /// an open note: the editor would save its older copy over it (#85).
  void hold(String id) => _open[id] = (_open[id] ?? 0) + 1;

  /// Ends one [hold] of the note [id].
  void release(String id) {
    final count = (_open[id] ?? 0) - 1;
    if (count > 0) {
      _open[id] = count;
    } else {
      _open.remove(id);
    }
  }

  /// True while an editor holds the note [id].
  bool isOpen(String id) => _open.containsKey(id);

  /// Phones create paper notes without handwriting so files, reports and
  /// tasks are available alongside typed text blocks.
  bool get typedOnly => false;

  /// Creates an empty, untitled note and returns its id.
  Future<String> createNote() => _createNote(_original);

  /// Creates a separate blank Original linked to an already published Typed
  /// note. The source page itself is never modified.
  Future<String> createHandwrittenStudy(StudySourceReference source) async {
    if (profile != PlatformProfile.fullWriter) {
      throw StateError('Handwritten studies require the full writer.');
    }
    if (source.noteId.length > 128 ||
        source.noteId.isEmpty ||
        !source.noteId.codeUnits.every(
          (unit) => unit >= 0x21 && unit <= 0x7e,
        )) {
      throw ArgumentError.value(source.noteId, 'source.noteId');
    }
    return _createNote(_original, studySource: source);
  }

  Future<String> _createNote(
    DocumentSchema schema, {
    StudySourceReference? studySource,
  }) async {
    final rng = Random.secure();
    final id = List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final document = NoteDocument.fromJson(
      schema.family == DocumentFamily.typed
          ? {'blocks': <Object>[]}
          : {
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
      schema: schema,
    );
    await store.save(
      LocalNoteDraft(
        id: id,
        schema: schema,
        document: document,
        studySource: studySource,
      ),
    );
    return id;
  }

  /// Every physical record remains available to sync and legacy organization.
  Future<List<LocalNote>> physicalNotes({String? accountId}) async =>
      (await store.notes())
          .where(
            (note) =>
                note.accountId == null ||
                (accountId != null && note.accountId == accountId),
          )
          .toList();

  /// One row for an unambiguous linked pair, ordered by either view's latest
  /// change. Legacy associations on either view continue to match filters.
  Future<List<LocalNote>> notes({
    String? accountId,
    String? projectId,
    String? tag,
  }) async {
    final visible = await physicalNotes(accountId: accountId);
    final originals = {
      for (final note in visible)
        if (note.schema.family == DocumentFamily.original) note.id: note,
    };
    final children = <String, List<LocalNote>>{};
    for (final note in visible) {
      final parent = originals[note.transcriptionSourceNoteId];
      if (note.schema.family == DocumentFamily.typed &&
          !note.isConflictCopy &&
          parent != null &&
          (parent.accountId == null || parent.accountId == note.accountId)) {
        (children[parent.id] ??= []).add(note);
      }
    }
    final collapsed = {
      for (final entries in children.entries)
        if (entries.value.length == 1) entries.key: entries.value.single,
    };
    final hidden = collapsed.values.map((note) => note.id).toSet();
    final result = <LocalNote>[];
    for (final note in visible) {
      if (hidden.contains(note.id)) continue;
      final linked = collapsed[note.id];
      final members = [note, ?linked];
      if (projectId != null &&
          !members.any(
            (member) => catalog.projectForNote(member.id) == projectId,
          )) {
        continue;
      }
      if (tag != null &&
          !members.any(
            (member) => catalog.tagsForNote(member.id).contains(tag),
          )) {
        continue;
      }
      final latest = linked != null && linked.updatedAt.isAfter(note.updatedAt)
          ? linked.updatedAt
          : note.updatedAt;
      final state =
          linked != null &&
              linked.syncState != LocalSyncState.synced &&
              note.serverNoteId != null
          ? LocalSyncState.changed
          : note.syncState;
      result.add(
        latest != note.updatedAt || state != note.syncState
            ? note.withLatestChange(latest, state: state)
            : note,
      );
    }
    // Ambiguous multiple Typed/conflict records stay independently recoverable.
    result.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return result;
  }

  /// The logical row's Sync action includes its pending unambiguous Typed
  /// representation. That existing sync path safely syncs the Original first
  /// only when necessary and attaches Typed to the same server note identity.
  Future<LocalNote?> syncTarget(LocalNote row, String? accountId) async {
    final source = await loadNoteForAccount(row.id, accountId);
    if (source == null || source.schema.family != DocumentFamily.original) {
      return source;
    }
    final children = (await physicalNotes(accountId: accountId))
        .where(
          (candidate) =>
              candidate.schema.family == DocumentFamily.typed &&
              !candidate.isConflictCopy &&
              candidate.transcriptionSourceNoteId == source.id &&
              (source.accountId == null ||
                  candidate.accountId == source.accountId),
        )
        .toList();
    if (children.length == 1) {
      final child = children.single;
      final matchesLocalRevision =
          child.transcriptionSourceLocalRevision == null ||
          child.transcriptionSourceLocalRevision == source.revision;
      final matchesServerRevision =
          child.transcriptionSourceRevisionId == null ||
          child.transcriptionSourceRevisionId ==
              source.serverOriginalRevisionId;
      if (child.syncState != LocalSyncState.synced &&
          matchesLocalRevision &&
          matchesServerRevision) {
        return child;
      }
    }
    return source;
  }

  /// Accessible representations of one explicitly linked logical note. An
  /// orphan Typed record stays available; it is never guessed or discarded.
  Future<({LocalNote? original, LocalNote? typed})> representations(
    LocalNote note,
    String? accountId,
  ) async {
    if (note.accountId != null && note.accountId != accountId) {
      return (original: null, typed: null);
    }
    final original = note.schema.family == DocumentFamily.original
        ? note
        : note.transcriptionSourceNoteId == null
        ? null
        : await loadNoteForAccount(note.transcriptionSourceNoteId!, accountId);
    if (original == null ||
        original.schema.family != DocumentFamily.original ||
        (original.accountId != null && original.accountId != note.accountId)) {
      return (
        original: null,
        typed: note.schema.family == DocumentFamily.typed ? note : null,
      );
    }
    final candidates = await store.notes();
    final typed = note.schema.family == DocumentFamily.typed
        ? note
        : candidates
              .where(
                (candidate) =>
                    candidate.schema.family == DocumentFamily.typed &&
                    !candidate.isConflictCopy &&
                    candidate.transcriptionSourceNoteId == original.id &&
                    (candidate.accountId == null ||
                        candidate.accountId == accountId) &&
                    (original.accountId == null ||
                        candidate.accountId == original.accountId),
              )
              .firstOrNull;
    return (original: original, typed: typed);
  }

  /// Loads a note only when it belongs to the active account or is still a
  /// guest note. A deep link must obey the same boundary as the workspace list.
  Future<LocalNote?> loadNoteForAccount(String id, String? accountId) async {
    final note = await store.load(id);
    if (note == null ||
        (note.accountId != null && note.accountId != accountId)) {
      return null;
    }
    return note;
  }
}

/// Opens the workspace of this device (installed apps only).
Future<LocalWorkspace> openDeviceWorkspace(PlatformProfile profile) async {
  final store = await openDeviceNoteStore();
  final support = await getApplicationSupportDirectory();
  return LocalWorkspace(
    store: store,
    catalog: ProjectTagCatalog(
      persistenceFile: File('${support.path}/projects_tags.json'),
    ),
    profile: profile,
  );
}

/// True when the first-start intro was seen on this device.
Future<bool> introWasSeen() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(
          'annotations.intro_seen',
        ) ??
        false;
  } catch (_) {
    return false;
  }
}

/// The installed-app account with the OS secure storage (annotations#36).
InstalledAccount openInstalledAccount(PlatformProfile profile) {
  final client = http.Client();
  return InstalledAccount(
    auth: NativeAuthService(
      client: client,
      storage: OsSecureSessionStorage(),
      gatewayBaseUrl: Uri.parse(Settings.current.apiBase).origin,
    ),
    client: client,
    platform: handoffPlatform(
      defaultTargetPlatform,
      fullWriter: profile == PlatformProfile.fullWriter,
    ),
    open: (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
    aes: aesCbcEncrypt,
    appContextKey: Settings.current.appContextKey,
    authBase: Settings.current.authBase,
  );
}
