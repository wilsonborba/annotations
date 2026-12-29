import 'dart:math' as math;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';

import '../../../domain/models/local_note.dart';
import '../../../domain/services/installed_account.dart';
import '../../../domain/services/local_workspace.dart';
import '../../../domain/services/note_sync_service.dart';
import 'backup_io.dart';

/// The state of the writer workspace list: filters, notes, and the backup
/// and removal actions (annotations#38 scope 3, 5, 6).
class WorkspaceHandler extends ChangeNotifier {
  WorkspaceHandler(
    this.workspace, {
    Future<String?> Function(String name)? saveLocation,
    Future<String?> Function()? openBackup,
    this.account,
    this.sync,
  }) : _saveLocation = saveLocation ?? _pickSave,
       _openBackup = openBackup ?? _pickOpen;

  final LocalWorkspace workspace;

  /// The installed account and the cloud service (null: local only).
  final InstalledAccount? account;
  final NoteSyncService? sync;

  /// Cloud actions running or failed, by note id (#38 scope 4).
  final busy = <String>{};
  final failed = <String, Future<void> Function()>{};

  /// Publication revisions of the notes published here, by note id.
  final published = <String, int>{};

  /// Receives why a cloud action failed, so the page can say it.
  void Function(({String key, String? detail}) failure)? onFailure;

  bool get canSync =>
      account?.signedIn == true &&
      sync != null &&
      account!.userUuidId.isNotEmpty;
  final Future<String?> Function(String name) _saveLocation;
  final Future<String?> Function() _openBackup;

  static Future<String?> _pickSave(String name) async =>
      (await fs.getSaveLocation(suggestedName: name))?.path;

  static Future<String?> _pickOpen() async => (await fs.openFile(
    acceptedTypeGroups: const [
      fs.XTypeGroup(label: 'Annotations backup', extensions: ['json']),
    ],
  ))?.path;

  String? projectId, tag;
  List<LocalNote>? notes;
  List<LocalNote> _accountNotes = const [];
  Object? error;
  int _loadGeneration = 0;
  int _page = 1;
  int _pageSize = 12;
  bool _syncingCloud = false;
  DateTime? _lastSyncedAt;
  String? _syncError;

  /// True while pulling or refreshing cloud notes for the signed-in account.
  bool get isSyncingCloud => _syncingCloud;

  /// Last completed cloud sync timestamp in this session.
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// Translation key of the most recent cloud sync error, if any.
  String? get syncError => _syncError;

  /// Current 1-based pagination page for the Workspace list.
  int get currentPage => _page;

  /// Active page size (12 on wide layouts, 10 on compact layouts).
  int get pageSize => _pageSize;

  /// Total notes matching current filters.
  int get totalNotes => notes?.length ?? 0;

  /// Total pages (>= 1) for [totalNotes] at [pageSize].
  int get totalPages =>
      totalNotes == 0 ? 1 : ((totalNotes - 1) ~/ _pageSize) + 1;

  /// Notes sliced for [currentPage], or null while loading.
  List<LocalNote>? get pageNotes {
    final all = notes;
    if (all == null) return null;
    if (all.isEmpty) return const [];
    final safePage = _page.clamp(1, totalPages);
    final start = (safePage - 1) * _pageSize;
    final end = math.min(start + _pageSize, all.length);
    return all.sublist(start, end);
  }

  /// 1-based start index of the current page range (0 when empty).
  int get rangeStart =>
      totalNotes == 0 ? 0 : ((_page.clamp(1, totalPages) - 1) * _pageSize) + 1;

  /// 1-based end index of the current page range (0 when empty).
  int get rangeEnd => totalNotes == 0
      ? 0
      : math.min(_page.clamp(1, totalPages) * _pageSize, totalNotes);

  void setPage(int page) {
    final clamped = page.clamp(1, totalPages);
    if (clamped == _page) return;
    _page = clamped;
    notifyListeners();
  }

  void setPageSize(int size) {
    if (size < 1 || size == _pageSize) return;
    _pageSize = size;
    _page = _page.clamp(1, totalPages);
    notifyListeners();
  }

  Map<String, String> get visibleProjects =>
      workspace.catalog.projectsForNotes(_accountNotes);

  List<String> get visibleTags => workspace.catalog.tagsForNotes(_accountNotes);

  void accountChanged() {
    projectId = null;
    tag = null;
    _page = 1;
    _syncingCloud = false;
    _syncError = null;
    _lastSyncedAt = null;
    load();
  }

  Future<void> load() async {
    final generation = ++_loadGeneration;
    final accountId = account?.localOwnerId;
    notes = null;
    _accountNotes = const [];
    error = null;
    _syncError = null;
    published.clear();
    notifyListeners();
    try {
      if (!await _list(generation, accountId)) return;
      await _pullAndRefreshCloud(generation, accountId, notifyOnError: false);
    } catch (e) {
      if (generation == _loadGeneration) error = e;
    }
    if (generation == _loadGeneration) notifyListeners();
  }

  /// Explicitly pulls cloud notes and publication states without clearing the
  /// visible note list, exposing live progress through [isSyncingCloud].
  Future<void> syncAllNow() async {
    if (!canSync || _syncingCloud) return;
    final generation = _loadGeneration;
    final accountId = account?.localOwnerId;
    if (accountId == null) return;
    await _pullAndRefreshCloud(generation, accountId, notifyOnError: true);
    if (generation == _loadGeneration) notifyListeners();
  }

  Future<void> _pullAndRefreshCloud(
    int generation,
    String? accountId, {
    required bool notifyOnError,
  }) async {
    // Notes synced on another device of this account come down after the
    // local list shows; offline, the local list stays (#85).
    if (canSync && accountId != null) {
      _syncingCloud = true;
      _syncError = null;
      notifyListeners();
      try {
        final pulled = await sync!.pullAccountNotes(
          account!.userUuidId,
          isOpen: workspace.isOpen,
        );
        if (generation != _loadGeneration) return;
        if (pulled > 0 && !await _list(generation, accountId)) return;
        _lastSyncedAt = DateTime.now();
      } catch (err) {
        if (generation != _loadGeneration) return;
        _syncError = 'cloudSyncError';
        if (notifyOnError) {
          onFailure?.call(describeCloudFailure(err));
        }
      } finally {
        if (generation == _loadGeneration) {
          _syncingCloud = false;
          notifyListeners();
        }
      }
    }
    if (account?.signedIn == true &&
        accountId != null &&
        sync != null &&
        notes != null) {
      for (final note in notes!) {
        if (generation != _loadGeneration) return;
        if (note.accountId != accountId) continue;
        try {
          final state = await sync!.publicationState(
            note,
            accountId: accountId,
          );
          if (generation != _loadGeneration) return;
          if (state?.published == true) {
            published[note.id] = state!.revision;
          }
        } catch (_) {
          // The local library remains readable offline. A cloud action
          // refreshes authoritative publication state before it mutates.
        }
      }
    }
  }

  /// Shows the local notes of [accountId]; false when a newer load started.
  Future<bool> _list(int generation, String? accountId) async {
    final accountNotes = await workspace.physicalNotes(accountId: accountId);
    final logicalNotes = await workspace.notes(
      accountId: accountId,
      projectId: projectId,
      tag: tag,
    );
    if (generation != _loadGeneration) return false;
    _accountNotes = accountNotes;
    notes = logicalNotes;
    _page = _page.clamp(1, totalPages);
    error = null;
    notifyListeners();
    return true;
  }

  void filter({String? project, String? tag}) {
    projectId = project;
    this.tag = tag;
    _page = 1;
    load();
  }

  Future<String> create() => workspace.createNote();

  /// Writes the note's backup package to a file the user picks. True when
  /// saved, false when the user cancelled; throws when it failed.
  Future<bool> exportBackup(LocalNote note) async {
    final path = await _saveLocation('${note.title ?? 'note'}.json');
    if (path == null) return false;
    final package = await workspace.backup.exportPackage(
      workspace.store,
      note.id,
      accountId: account?.localOwnerId,
    );
    await writeBackupFile(path, package);
    return true;
  }

  /// Restores a backup file the user picks. True when restored.
  Future<bool> restoreBackup() async {
    final path = await _openBackup();
    if (path == null) return false;
    await workspace.backup.restorePackage(
      workspace.store,
      await readBackupFile(path),
    );
    await load();
    return true;
  }

  /// Removes the note from this device only (D1.4 deletion scopes).
  Future<void> removeFromDevice(LocalNote note) async {
    final accountId = account?.localOwnerId;
    final allowed = await workspace.loadNoteForAccount(note.id, accountId);
    if (allowed == null) {
      throw StateError('Note is not available to this account');
    }
    final store = workspace.store;
    if (store is! DeletableLocalNoteStore) {
      throw StateError('This store cannot remove notes');
    }
    await store.deleteNote(note.id);
    await load();
  }

  Future<void> _cloud(String id, Future<void> Function() action) async {
    busy.add(id);
    failed.remove(id);
    notifyListeners();
    try {
      await action();
    } catch (error) {
      failed[id] = () => _cloud(id, action);
      onFailure?.call(describeCloudFailure(error));
    } finally {
      busy.remove(id);
      await load();
    }
  }

  /// Sends the note to the private cloud (explicit, never automatic).
  Future<void> syncNote(LocalNote note) => _cloud(note.id, () async {
    _requireLiveAccount();
    final owner = account!.localOwnerId;
    final target = await workspace.syncTarget(note, owner);
    _requireLiveAccount();
    if (owner != account!.localOwnerId || target == null) {
      throw StateError('Note is not available to this account');
    }
    await sync!.syncNote(target, accountId: account!.userUuidId);
  });

  /// Restricted embeds that need the warning before publication.
  int restrictedEmbeds(LocalNote note) => countRestrictedEmbeds(note.document);

  Future<void> publish(
    LocalNote note,
    PublicationRepresentation representation, {
    bool allowRestricted = false,
  }) => _cloud(note.id, () async {
    _requireLiveAccount();
    final publication = await sync!.publicationState(
      note,
      accountId: account!.userUuidId,
    );
    final result = await sync!.publishNote(
      note,
      accountId: account!.userUuidId,
      representation: representation,
      publicationRevision: publication?.revision ?? 0,
      allowRestrictedEmbeds: allowRestricted,
    );
    if (!result.published) throw StateError('restricted embeds');
    final revision = result.response?['revision'];
    if (revision is! int) throw StateError('Missing publication revision');
    published[note.id] = revision;
  });

  Future<void> unpublish(LocalNote note) => _cloud(note.id, () async {
    _requireLiveAccount();
    final publication = await sync!.publicationState(
      note,
      accountId: account!.userUuidId,
    );
    if (publication?.published != true) {
      throw StateError('Note is not published');
    }
    await sync!.unpublishNote(
      note.id,
      accountId: account!.userUuidId,
      publicationRevision: publication!.revision,
    );
    published.remove(note.id);
  });

  /// Deletes both the cloud note and the local device copy.
  Future<void> deleteEverywhere(LocalNote note) => _cloud(note.id, () {
    _requireLiveAccount();
    return sync!.deleteEverywhere(note.id, accountId: account!.userUuidId);
  });

  /// Updates account-wide `auto_sync_enabled` on cloud and device; if turned on
  /// while dirty, syncs immediately, or if clean, pulls newer cloud changes.
  Future<void> setAutoSync(LocalNote note, bool enabled) =>
      _cloud(note.id, () async {
        _requireLiveAccount();
        final accountId = account!.userUuidId;
        final updated = await sync!.setNoteAutoSync(
          note,
          accountId: accountId,
          enabled: enabled,
        );
        if (enabled && updated.syncState == LocalSyncState.changed) {
          await sync!.syncNote(updated, accountId: accountId);
        }
      });

  /// Puts the note in a project; [newName] creates the project first.
  /// Returns false when a project with [newName] exists.
  bool setProject(LocalNote note, {String? projectId, String? newName}) {
    _requireCurrentOwner(note);
    final catalog = workspace.catalog;
    var id = projectId;
    if (newName != null && newName.trim().isNotEmpty) {
      try {
        id = catalog.createLocalProject(
          'p${DateTime.now().microsecondsSinceEpoch}',
          newName,
        );
      } on StateError {
        return false;
      }
    }
    if (id == null) return true;
    catalog.assignNoteToProject(note.id, id);
    load();
    return true;
  }

  void addTag(LocalNote note, String tag) {
    _requireCurrentOwner(note);
    workspace.catalog.addTag(note.id, tag);
    load();
  }

  void _requireCurrentOwner(LocalNote note) {
    final ownerId = account?.localOwnerId;
    if (note.accountId != null && note.accountId != ownerId) {
      throw StateError('Note is not available to this account');
    }
  }

  void _requireLiveAccount() {
    if (!canSync) throw StateError('A live account session is required');
  }
}
