import 'dart:async';
import 'dart:math' as math;

import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/landing_settings.dart';
import '../../../../core/settings.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../domain/models/note_provenance.dart';
import '../../../../domain/services/account_service.dart';
import '../../../../domain/services/my_notes_service.dart';
import '../../../../domain/services/web_cloud_note_store.dart';
import '../../components/account_menu.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../workspace/note_editor_page.dart';

/// The route for one signed-in Web note in the editor.
String myNotePath(String id) =>
    '${AccountService.myNotesPath}/${Uri.encodeComponent(id)}';

enum _SidebarSection { myNotes, tags, groups, published }

enum _NotesFilter { all, private, published }

enum _NotesSort { updatedDesc, createdDesc, titleAsc }

/// Signed-in 3-region Web workspace (`My notes`) with full note management,
/// global `Cmd/Ctrl+K` search, `Groups` (`/projects`), `Tags`, real cloud
/// sync status, sort, List/Grid toggle, and aligned 4-region rows.
class MyNotesPage extends StatefulWidget {
  const MyNotesPage({super.key});

  @override
  State<MyNotesPage> createState() => _MyNotesPageState();
}

class _MyNotesPageState extends State<MyNotesPage> {
  static const int _pageSize = 10;

  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  AccountService? _account;
  CloudSyncTracker? _syncTracker;
  Future<({List<MyNoteSummary> notes, List<CloudProject> projects})>? _load;
  int? _loadRevision;
  Object? _loadError;

  _SidebarSection _section = _SidebarSection.myNotes;
  _NotesFilter _filter = _NotesFilter.all;
  _NotesSort _sort = _NotesSort.updatedDesc;
  String? _selectedGroupId;
  String? _selectedTag;
  int _page = 0;
  bool _creatingNote = false;
  bool _sidebarCollapsed = false;
  bool _sidebarAccountExpanded = false;
  final Set<String> _expandedNoteIds = <String>{};

  void _toggleNoteDetails(String noteId) {
    setState(() {
      if (!_expandedNoteIds.remove(noteId)) {
        _expandedNoteIds.add(noteId);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleShortcut);
  }

  bool _handleShortcut(KeyEvent event) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyK &&
        (HardwareKeyboard.instance.isMetaPressed ||
            HardwareKeyboard.instance.isControlPressed)) {
      _searchFocus.requestFocus();
      return true;
    }
    return false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    final account = scope.account;
    final tracker = scope.myNotes?.syncTracker;
    if (!identical(tracker, _syncTracker)) {
      _syncTracker?.removeListener(_onSyncChanged);
      _syncTracker = tracker;
      _syncTracker?.addListener(_onSyncChanged);
    }
    if (!identical(account, _account)) {
      _account?.removeListener(_onAccountChanged);
      _load = null;
      _loadRevision = null;
      _loadError = null;
      _account = account;
      _account?.addListener(_onAccountChanged);
      _startLoad(notify: false);
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleShortcut);
    _account?.removeListener(_onAccountChanged);
    _syncTracker?.removeListener(_onSyncChanged);
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  void _onAccountChanged() {
    final account = _account;
    if (account?.signedIn == true) {
      if (_load == null || _loadRevision != account!.sessionRevision) {
        _refresh();
      }
    } else if (_load != null || _loadRevision != null) {
      setState(() {
        _load = null;
        _loadRevision = null;
        _loadError = null;
      });
    }
  }

  void _refresh() => _startLoad(notify: true);

  void _startLoad({required bool notify}) {
    final account = _account;
    final service = AppScope.of(context).myNotes;
    if (account?.signedIn != true || service == null) return;
    final guard = account!.captureSessionGuard();
    if (notify) {
      _syncTracker?.markSyncing();
    } else {
      scheduleMicrotask(() {
        if (mounted) _syncTracker?.markSyncing();
      });
    }

    final future = () async {
      final notes = await service.list();
      List<CloudProject> projects = const [];
      try {
        projects = await service.listProjects();
      } on MyNotesError catch (error) {
        if (error.refused) rethrow;
      } on Object {
        // Keep note listing resilient when optional project lookup fails.
      }
      if (!account.isCurrentSession(guard)) {
        unawaited(account.check());
        throw const MyNotesError(0);
      }
      _syncCatalogFromCloud(notes, projects);
      _syncTracker?.markSynced();
      return (notes: notes, projects: projects);
    }();

    future.then(
      (_) {},
      onError: (Object error) {
        _loadError = error;
        _syncTracker?.markError(
          error,
          offline: error is MyNotesError && error.status == 0,
        );
        if (!account.isCurrentSession(guard)) {
          unawaited(account.check());
        } else if (error is MyNotesError && error.refused) {
          account.expireIfCurrent(guard);
        }
      },
    );

    _loadError = null;
    _load = future;
    _loadRevision = guard.revision;
    if (notify && mounted) setState(() {});
  }

  void _syncCatalogFromCloud(
    List<MyNoteSummary> notes,
    List<CloudProject> projects,
  ) {
    final workspace = AppScope.of(context).workspace;
    if (workspace == null) return;
    final projNames = <String, String>{for (final p in projects) p.id: p.name};
    final projByNote = <String, String>{};
    final tagsByNote = <String, Set<String>>{};
    for (final note in notes) {
      if (note.projectIds.isNotEmpty) {
        projByNote[note.id] = note.projectIds.first;
      }
      if (note.tags.isNotEmpty) {
        tagsByNote[note.id] = note.tags.toSet();
      }
    }
    workspace.catalog.replaceCloudState(
      projectNamesById: projNames,
      projectByNoteId: projByNote,
      tagsByNoteId: tagsByNote,
    );
  }

  Future<void> _createNewNote() async {
    if (_creatingNote) return;
    final scope = AppScope.of(context);
    final account = scope.account;
    if (account?.signedIn != true) {
      signInOrOpen(context, returnTo: AccountService.myNotesPath);
      return;
    }
    final workspace = scope.workspace;
    final store = workspace?.store;
    if (store is WebCloudNoteStore) {
      setState(() => _creatingNote = true);
      try {
        final created = await store.createCloudNote(
          projectIds:
              _section == _SidebarSection.groups && _selectedGroupId != null
              ? [_selectedGroupId!]
              : const [],
        );
        if (!mounted) return;
        context.go(myNotePath(created.id));
      } on MyNotesError catch (error) {
        if (!mounted) return;
        showAppToast(
          context,
          error.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      } finally {
        if (mounted) setState(() => _creatingNote = false);
      }
      return;
    }
    context.go('${AccountService.myNotesPath}/new');
  }

  List<MyNoteSummary> _filteredAndSorted(
    List<MyNoteSummary> notes,
    Map<String, CloudProject> projectMap,
  ) {
    final query = _search.text.trim().toLowerCase();
    final filtered = notes.where((note) {
      if (_section == _SidebarSection.published && !note.published) {
        return false;
      }
      if (_section == _SidebarSection.groups &&
          _selectedGroupId != null &&
          !note.projectIds.contains(_selectedGroupId)) {
        return false;
      }
      if (_section == _SidebarSection.tags &&
          _selectedTag != null &&
          !note.tags.any((t) => t.toLowerCase() == _selectedTag)) {
        return false;
      }
      final matchesFilter = switch (_filter) {
        _NotesFilter.all => true,
        _NotesFilter.private => !note.published,
        _NotesFilter.published => note.published,
      };
      if (!matchesFilter) return false;
      if (query.isEmpty) return true;
      final title =
          (note.title.isEmpty ? context.tr('untitledNote') : note.title)
              .toLowerCase();
      if (title.contains(query)) return true;
      if (note.tags.any((t) => t.toLowerCase().contains(query))) return true;
      for (final pid in note.projectIds) {
        final pname = projectMap[pid]?.name.toLowerCase() ?? '';
        if (pname.contains(query)) return true;
      }
      final originActor =
          '${note.provenance?.origin?.platform ?? ''} ${note.provenance?.origin?.actorName ?? ''} ${note.provenance?.lastContentEdit?.platform ?? ''} ${note.provenance?.lastContentEdit?.actorName ?? ''}'
              .toLowerCase();
      if (originActor.contains(query)) return true;
      return false;
    }).toList();

    filtered.sort((a, b) {
      return switch (_sort) {
        _NotesSort.updatedDesc => b.updatedAt.compareTo(a.updatedAt),
        _NotesSort.createdDesc => (b.createdAt ?? b.updatedAt).compareTo(
          a.createdAt ?? a.updatedAt,
        ),
        _NotesSort.titleAsc =>
          (a.title.isEmpty ? context.tr('untitledNote') : a.title)
              .toLowerCase()
              .compareTo(
                (b.title.isEmpty ? context.tr('untitledNote') : b.title)
                    .toLowerCase(),
              ),
      };
    });
    return filtered;
  }

  Future<void> _updatePublishedNote(
    MyNotesService service,
    MyNoteSummary note,
  ) async {
    try {
      final pub = await service.getPublication(note.id);
      final pubRev = (pub?['revision'] as num?)?.toInt() ?? 0;
      final detail = await service.detail(note.id);
      if (detail.revisionIds.isEmpty) {
        if (mounted) {
          showAppToast(
            context,
            context.tr('cloudFailed'),
            tone: AppToastTone.warning,
          );
        }
        return;
      }
      if (!mounted) return;
      final payload = publicationUpdatePayload(
        publication: pub,
        latestRevisions: detail.revisionIds,
        fallbackLanguage: AppScope.of(context).preferences.locale,
        updating: true,
      );
      await service.publishNote(
        note.id,
        publicationRevision: pubRev,
        language: payload.language,
        representations: payload.representations,
      );
      if (mounted) {
        showAppToast(context, context.tr('statePublishedUpdated'));
      }
      _refresh();
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<void> _togglePublishNote(
    MyNotesService service,
    MyNoteSummary note,
  ) async {
    try {
      final pub = await service.getPublication(note.id);
      final pubRev = (pub?['revision'] as num?)?.toInt() ?? 0;
      if (note.published) {
        await service.unpublishNote(note.id, publicationRevision: pubRev);
        if (mounted) showAppToast(context, context.tr('notePrivate'));
      } else {
        final detail = await service.detail(note.id);
        final reps = detail.revisionIds;
        if (reps.isEmpty) {
          if (mounted) {
            showAppToast(
              context,
              context.tr('cloudFailed'),
              tone: AppToastTone.warning,
            );
          }
          return;
        }
        if (!mounted) return;
        await service.publishNote(
          note.id,
          publicationRevision: pubRev,
          language: AppScope.of(context).preferences.locale,
          representations: reps,
        );
        if (mounted) showAppToast(context, context.tr('statePublished'));
      }
      _refresh();
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<void> _deleteNoteRow(
    MyNotesService service,
    MyNoteSummary note,
  ) async {
    final confirm = await showAppDialog<bool>(
      context,
      (dialogContext) => AlertDialog(
        title: Text(context.tr('delete')),
        content: Text(
          note.title.isEmpty ? context.tr('untitledNote') : note.title,
        ),
        actions: [
          AppButton.subtle(
            label: context.tr('cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          AppButton.primary(
            key: const Key('my-note-delete-confirm'),
            label: context.tr('delete'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      await service.deleteNote(note.id, ifMatchRevision: note.revision ?? 1);
      _refresh();
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<void> _editRowGroupAndTags(
    MyNotesService service,
    MyNoteSummary note,
    List<CloudProject> projects,
  ) => showAppDialog<void>(
    context,
    (_) => _RowGroupTagsDialog(
      service: service,
      note: note,
      projects: projects,
      onSaved: _refresh,
    ),
  );

  Future<void> _createGroupDialog(MyNotesService service) =>
      showAppDialog<void>(
        context,
        (_) => _GroupNameDialog(
          titleKey: 'createGroup',
          inputKey: const Key('group-create-input'),
          confirmKey: const Key('group-create-confirm'),
          onSubmit: (name) async {
            await service.createProject(name);
            _refresh();
          },
        ),
      );

  Future<void> _renameGroupDialog(MyNotesService service, CloudProject group) =>
      showAppDialog<void>(
        context,
        (_) => _GroupNameDialog(
          titleKey: 'renameGroup',
          initialValue: group.name,
          inputKey: const Key('group-rename-input'),
          confirmKey: const Key('group-rename-confirm'),
          onSubmit: (name) async {
            await service.renameProject(
              group.id,
              name,
              revision: group.revision,
            );
            _refresh();
          },
        ),
      );

  Future<void> _deleteGroup(MyNotesService service, CloudProject group) async {
    final confirm = await showAppDialog<bool>(
      context,
      (dialogContext) => AlertDialog(
        title: Text(context.tr('deleteGroup')),
        content: Text(group.name),
        actions: [
          AppButton.subtle(
            label: context.tr('cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          AppButton.primary(
            key: const Key('group-delete-confirm'),
            label: context.tr('delete'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    try {
      await service.deleteProject(group.id, revision: group.revision);
      if (_selectedGroupId == group.id) {
        setState(() => _selectedGroupId = null);
      }
      _refresh();
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  String _syncDetailLabel(BuildContext context) {
    final status = _syncTracker?.status ?? CloudSyncStatus.idle;
    return switch (status) {
      CloudSyncStatus.syncing => context.tr('cloudSyncSyncing'),
      CloudSyncStatus.error => context.tr('cloudSyncError'),
      CloudSyncStatus.offline => context.tr('cloudSyncOffline'),
      CloudSyncStatus.synced => () {
        final at = _syncTracker?.lastSyncedAt;
        if (at == null) return context.tr('cloudSyncIdle');
        final local = at.toLocal();
        final time =
            '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
        return context.tr('cloudSyncLastSynced', {'time': time});
      }(),
      CloudSyncStatus.idle =>
        _loadError != null
            ? context.tr('cloudSyncError')
            : context.tr('cloudSyncIdle'),
    };
  }

  String _shortcutLabel() =>
      defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.iOS
      ? '⌘ K'
      : 'Ctrl + K';

  @override
  Widget build(BuildContext context) {
    final account = AppScope.of(context).account;
    if (account == null) return const Scaffold(body: SizedBox.shrink());
    return ListenableBuilder(
      listenable: Listenable.merge([account, AppScope.of(context).preferences]),
      builder: (context, _) {
        final size = MediaQuery.sizeOf(context);
        final desktop = size.width >= 1024;
        final c = context.colors;
        final future = _load;

        return FutureBuilder<
          ({List<MyNoteSummary> notes, List<CloudProject> projects})
        >(
          future: future,
          builder: (context, snapshot) {
            final notes = snapshot.data?.notes ?? const <MyNoteSummary>[];
            final projects = snapshot.data?.projects ?? const <CloudProject>[];
            final totalCount = notes.length;

            final bool sidebarCollapsed = desktop && _sidebarCollapsed;
            final double expandedWidth = AsodyaWorkspaceShell.proportionalSidebarWidthFor(
              size.width,
            );
            final double drawerWidth = AsodyaSpacing.drawerWidthFor(size.width);

            Widget buildSidebar({
              required bool closeDrawerOnSelect,
              required bool showPreferences,
              required bool isDrawer,
            }) => Builder(
              builder: (sidebarContext) => _WorkspaceSidebar(
                width: isDrawer
                    ? drawerWidth
                    : (sidebarCollapsed
                        ? AsodyaWorkspaceShell.collapsedRailWidth
                        : expandedWidth),
                collapsed: !isDrawer && sidebarCollapsed,
                isDrawer: isDrawer,
                accountExpanded: _sidebarAccountExpanded,
                section: _section,
                noteCount: totalCount,
                syncTitle: sidebarContext.tr('cloudSyncStatusLabel'),
                syncDetail: _syncDetailLabel(sidebarContext),
                syncStatus: _syncTracker?.status ?? CloudSyncStatus.idle,
                showPreferences: showPreferences,
                account: account,
                onToggleCollapsed: isDrawer
                    ? null
                    : () => setState(() {
                        _sidebarCollapsed = !_sidebarCollapsed;
                        if (_sidebarCollapsed) {
                          _sidebarAccountExpanded = false;
                        }
                      }),
                onToggleAccountExpanded: isDrawer
                    ? null
                    : () => setState(
                        () => _sidebarAccountExpanded =
                            !_sidebarAccountExpanded,
                      ),
                onSelectSection: (next) {
                  setState(() {
                    _section = next;
                    _page = 0;
                    if (next != _SidebarSection.groups) {
                      _selectedGroupId = null;
                    }
                    if (next != _SidebarSection.tags) {
                      _selectedTag = null;
                    }
                    if (next == _SidebarSection.published) {
                      _filter = _NotesFilter.published;
                    } else if (_filter == _NotesFilter.published &&
                        next == _SidebarSection.myNotes) {
                      _filter = _NotesFilter.all;
                    }
                  });
                  if (closeDrawerOnSelect) {
                    Navigator.of(sidebarContext).pop();
                  }
                },
                onNavigateRoute: (route) {
                  if (closeDrawerOnSelect) {
                    Navigator.of(sidebarContext).pop();
                  }
                  context.go(route);
                },
                onSignOut: () async {
                  final router = GoRouter.of(sidebarContext);
                  if (closeDrawerOnSelect) {
                    Navigator.of(sidebarContext).pop();
                  }
                  await account.logOut();
                  router.go('/v1/home');
                },
              ),
            );

            return Scaffold(
              backgroundColor: c.page,
              endDrawer: desktop
                  ? null
                  : Drawer(
                      key: const Key('my-notes-drawer'),
                      width: drawerWidth,
                      backgroundColor: c.surface,
                      shape: const RoundedRectangleBorder(),
                      child: SafeArea(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              height: AsodyaSpacing.mobileHeaderHeight,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              decoration: BoxDecoration(
                                border: Border(
                                  bottom: BorderSide(color: c.border),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const AsodyaLogo(
                                          AsodyaAppId.annotations,
                                          size: 26,
                                          excludeFromSemantics: true,
                                        ),
                                        const SizedBox(width: 8),
                                        Flexible(
                                          child: Text(
                                            'Annotations',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.titleMedium,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Builder(
                                    builder: (drawerContext) => ConstrainedBox(
                                      constraints:
                                          const BoxConstraints.tightFor(
                                            width: 44,
                                            height: 44,
                                          ),
                                      child: AppIconButton.bordered(
                                        key: const Key(
                                          'my-notes-drawer-close',
                                        ),
                                        icon: AppIcons.close,
                                        label: context.tr('close'),
                                        onPressed: () => Navigator.of(
                                          drawerContext,
                                        ).maybePop(),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: buildSidebar(
                                closeDrawerOnSelect: true,
                                showPreferences: true,
                                isDrawer: true,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
              body: SafeArea(
                child: Column(
                  children: [
                    if (desktop)
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            buildSidebar(
                              closeDrawerOnSelect: false,
                              showPreferences: true,
                              isDrawer: false,
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Builder(
                                    builder: (barContext) => _WorkspaceTopBar(
                                      desktop: true,
                                      title: context.tr(switch (_section) {
                                        _SidebarSection.myNotes => 'myNotes',
                                        _SidebarSection.tags => 'tagsHeading',
                                        _SidebarSection.groups =>
                                          'groupsHeading',
                                        _SidebarSection.published =>
                                          'publishedHeading',
                                      }),
                                      searchController: _search,
                                      searchFocus: _searchFocus,
                                      shortcutBadge: _shortcutLabel(),
                                      onSearchChanged: () =>
                                          setState(() => _page = 0),
                                      onOpenDrawer: () => Scaffold.of(
                                        barContext,
                                      ).openEndDrawer(),
                                    ),
                                  ),
                                  Expanded(
                                    child: _buildMainRegion(
                                      context,
                                      account: account,
                                      desktop: desktop,
                                      width: size.width,
                                      snapshot: snapshot,
                                      notes: notes,
                                      projects: projects,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      )
                    else ...[
                      Builder(
                        builder: (barContext) => _WorkspaceTopBar(
                          desktop: false,
                          title: context.tr('myNotes'),
                          searchController: _search,
                          searchFocus: _searchFocus,
                          shortcutBadge: _shortcutLabel(),
                          onSearchChanged: () => setState(() => _page = 0),
                          onOpenDrawer: () =>
                              Scaffold.of(barContext).openEndDrawer(),
                        ),
                      ),
                      Expanded(
                        child: _buildMainRegion(
                          context,
                          account: account,
                          desktop: desktop,
                          width: size.width,
                          snapshot: snapshot,
                          notes: notes,
                          projects: projects,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildMainRegion(
    BuildContext context, {
    required AccountService account,
    required bool desktop,
    required double width,
    required AsyncSnapshot<
      ({List<MyNoteSummary> notes, List<CloudProject> projects})
    >
    snapshot,
    required List<MyNoteSummary> notes,
    required List<CloudProject> projects,
  }) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final service = AppScope.of(context).myNotes;
    final prefs = AppScope.of(context).preferences;
    final horizontalPad = desktop ? 32.0 : 16.0;

    final bodyContent = switch (account.status) {
      AccountStatus.checking => const Padding(
        padding: EdgeInsets.symmetric(vertical: 64),
        child: Center(child: CircularProgressIndicator()),
      ),
      AccountStatus.signedOut => const Padding(
        padding: EdgeInsets.symmetric(vertical: 32),
        child: _SignedOut(returnTo: AccountService.myNotesPath),
      ),
      AccountStatus.signedIn => () {
        if (snapshot.hasError) {
          return Padding(
            key: const Key('my-notes-error'),
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: LoadError(retry: _refresh),
          );
        }
        if (snapshot.connectionState != ConnectionState.done ||
            !snapshot.hasData) {
          return const Padding(
            key: Key('my-notes-loading'),
            padding: EdgeInsets.symmetric(vertical: 64),
            child: Center(child: CircularProgressIndicator()),
          );
        }

        final projectMap = {for (final p in projects) p.id: p};

        if (_section == _SidebarSection.groups && _selectedGroupId == null) {
          return _buildGroupsOverview(context, service!, projects, notes);
        }

        final privateCount = notes.where((n) => !n.published).length;
        final publishedCount = notes.length - privateCount;
        final filtered = _filteredAndSorted(notes, projectMap);
        final totalPages = math.max(
          1,
          (filtered.length + _pageSize - 1) ~/ _pageSize,
        );
        final currentPage = _page.clamp(0, totalPages - 1);
        final start = filtered.isEmpty ? 0 : currentPage * _pageSize;
        final end = math.min(filtered.length, start + _pageSize);
        final pageItems = filtered.isEmpty
            ? const <MyNoteSummary>[]
            : filtered.sublist(start, end);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_section == _SidebarSection.groups &&
                _selectedGroupId != null) ...[
              _SubSectionBackBar(
                label:
                    projectMap[_selectedGroupId]?.name ??
                    context.tr('navGroups'),
                onBack: () => setState(() {
                  _selectedGroupId = null;
                  _page = 0;
                }),
              ),
              const SizedBox(height: 16),
            ],
            if (_section == _SidebarSection.tags) ...[
              _TagsStrip(
                notes: notes,
                selectedTag: _selectedTag,
                onSelectTag: (tag) => setState(() {
                  _selectedTag = _selectedTag == tag ? null : tag;
                  _page = 0;
                }),
              ),
              const SizedBox(height: 16),
            ],
            if (_section == _SidebarSection.myNotes ||
                _section == _SidebarSection.published) ...[
              _StatsStrip(
                total: notes.length,
                privateCount: privateCount,
                publishedCount: publishedCount,
              ),
              const SizedBox(height: 20),
            ],
            if (!desktop) ...[
              _CompactSearchField(
                controller: _search,
                focusNode: _searchFocus,
                onChanged: () => setState(() => _page = 0),
              ),
              const SizedBox(height: 12),
            ],
            _NotesToolbar(
              total: notes.length,
              privateCount: privateCount,
              publishedCount: publishedCount,
              filter: _filter,
              sort: _sort,
              gridView: prefs.myNotesGridView,
              onFilterChanged: (next) => setState(() {
                _filter = next;
                _page = 0;
              }),
              onSortChanged: (next) => setState(() {
                _sort = next;
                _page = 0;
              }),
              onToggleGridView: (grid) => prefs.setMyNotesGridView(grid),
            ),
            Divider(height: 24, thickness: 1, color: c.border),
            if (notes.isEmpty)
              Container(
                key: const Key('my-notes-empty'),
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(appPanelRadius),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(context.tr('myNotesEmpty'), style: text.bodyLarge),
                    const SizedBox(height: 12),
                    _NewNoteButton(
                      buttonKey: const Key('my-notes-empty-new-btn'),
                      busy: _creatingNote,
                      onPressed: _createNewNote,
                    ),
                  ],
                ),
              )
            else if (pageItems.isEmpty)
              Container(
                key: const Key('my-notes-filtered-empty'),
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(appPanelRadius),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.tr('myNotesFilterEmpty'),
                      style: text.bodyLarge,
                    ),
                    const SizedBox(height: 12),
                    AppButton.subtle(
                      key: const Key('my-notes-reset-filters'),
                      label: context.tr('myNotesResetFilters'),
                      onPressed: () => setState(() {
                        _filter = _NotesFilter.all;
                        _selectedTag = null;
                        _search.clear();
                        _page = 0;
                      }),
                    ),
                  ],
                ),
              )
            else if (prefs.myNotesGridView)
              _NotesGridView(
                notes: pageItems,
                projectMap: projectMap,
                expandedNoteIds: _expandedNoteIds,
                onToggleDetails: _toggleNoteDetails,
                onUpdatePublished: (n) => _updatePublishedNote(service!, n),
                onPublishToggle: (n) => _togglePublishNote(service!, n),
                onEditGroupTags: (n) =>
                    _editRowGroupAndTags(service!, n, projects),
                onDelete: (n) => _deleteNoteRow(service!, n),
              )
            else
              Container(
                key: const Key('my-notes-list'),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(appPanelRadius),
                  border: Border.all(color: c.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < pageItems.length; i++) ...[
                      if (i > 0)
                        Divider(height: 1, thickness: 1, color: c.border),
                      _AlignedNoteRow(
                        note: pageItems[i],
                        projectMap: projectMap,
                        expanded: _expandedNoteIds.contains(pageItems[i].id),
                        onToggleDetails: () =>
                            _toggleNoteDetails(pageItems[i].id),
                        onUpdatePublished: () =>
                            _updatePublishedNote(service!, pageItems[i]),
                        onPublishToggle: () =>
                            _togglePublishNote(service!, pageItems[i]),
                        onEditGroupTags: () => _editRowGroupAndTags(
                          service!,
                          pageItems[i],
                          projects,
                        ),
                        onDelete: () => _deleteNoteRow(service!, pageItems[i]),
                      ),
                    ],
                  ],
                ),
              ),
            if (filtered.isNotEmpty) ...[
              const SizedBox(height: 16),
              _PaginationBar(
                page: currentPage,
                totalPages: totalPages,
                start: start + 1,
                end: end,
                totalItems: filtered.length,
                onPageChanged: (next) => setState(() => _page = next),
              ),
            ],
          ],
        );
      }(),
    };

    final headingKey = switch (_section) {
      _SidebarSection.myNotes => 'myNotes',
      _SidebarSection.tags => 'tagsHeading',
      _SidebarSection.groups => 'groupsHeading',
      _SidebarSection.published => 'publishedHeading',
    };
    final leadKey = switch (_section) {
      _SidebarSection.myNotes => 'myNotesLead',
      _SidebarSection.tags => 'tagsLead',
      _SidebarSection.groups => 'groupsLead',
      _SidebarSection.published => 'publishedLead',
    };

    return LayoutBuilder(
      builder: (context, viewportConstraints) => SingleChildScrollView(
        key: const Key('my-notes-main-scroll'),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: viewportConstraints.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  horizontalPad,
                  24,
                  horizontalPad,
                  0,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 16,
                      runSpacing: 12,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.tr(headingKey),
                              style: text.headlineMedium,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              context.tr(leadKey),
                              style: text.bodyMedium!.copyWith(
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        if (account.signedIn)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_section == _SidebarSection.groups &&
                                  service != null) ...[
                                AppButton.subtle(
                                  key: const Key('groups-create-btn'),
                                  label: context.tr('createGroup'),
                                  icon: AppIcons.add,
                                  onPressed: () => _createGroupDialog(service),
                                ),
                                const SizedBox(width: 8),
                              ],
                              _NewNoteButton(
                                buttonKey: const Key('my-notes-new-btn'),
                                busy: _creatingNote,
                                onPressed: _createNewNote,
                              ),
                            ],
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    bodyContent,
                  ],
                ),
              ),
              const Footer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGroupsOverview(
    BuildContext context,
    MyNotesService service,
    List<CloudProject> projects,
    List<MyNoteSummary> notes,
  ) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    if (projects.isEmpty) {
      return Container(
        key: const Key('groups-empty'),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(appPanelRadius),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.tr('groupsEmpty'), style: text.bodyLarge),
            const SizedBox(height: 12),
            AppButton.primary(
              key: const Key('groups-empty-create-btn'),
              label: context.tr('createGroup'),
              icon: AppIcons.add,
              onPressed: () => _createGroupDialog(service),
            ),
          ],
        ),
      );
    }
    return Column(
      key: const Key('groups-list'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < projects.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          Builder(
            builder: (context) {
              final group = projects[i];
              final count = notes
                  .where((n) => n.projectIds.contains(group.id))
                  .length;
              return Container(
                key: Key('group-card-${group.id}'),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(appPanelRadius),
                  border: Border.all(color: c.border),
                ),
                child: ListTile(
                  leading: AppIcon(AppIcons.group, size: 20, color: c.icon),
                  title: Text(group.name, style: text.titleSmall),
                  subtitle: Text(
                    context.tr('groupNotesCount', {'count': '$count'}),
                    style: text.bodySmall!.copyWith(color: c.textSecondary),
                  ),
                  onTap: () => setState(() {
                    _selectedGroupId = group.id;
                    _page = 0;
                  }),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AppIconButton(
                        key: Key('group-rename-${group.id}'),
                        icon: AppIcons.edit,
                        label: context.tr('renameGroup'),
                        onPressed: () => _renameGroupDialog(service, group),
                      ),
                      AppIconButton(
                        key: Key('group-delete-${group.id}'),
                        icon: AppIcons.delete,
                        label: context.tr('deleteGroup'),
                        onPressed: () => _deleteGroup(service, group),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ],
    );
  }
}

class _WorkspaceTopBar extends StatelessWidget {
  const _WorkspaceTopBar({
    required this.desktop,
    required this.title,
    required this.searchController,
    required this.searchFocus,
    required this.shortcutBadge,
    required this.onSearchChanged,
    required this.onOpenDrawer,
  });

  final bool desktop;
  final String title;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final String shortcutBadge;
  final VoidCallback onSearchChanged;
  final VoidCallback onOpenDrawer;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Container(
      key: const Key('my-notes-top-bar'),
      height: desktop
          ? AsodyaSpacing.workspaceDesktopTopBarHeight
          : AsodyaSpacing.mobileHeaderHeight,
      padding: EdgeInsets.symmetric(horizontal: desktop ? 24 : 12),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: desktop
          ? Row(
              children: [
                Text(
                  title,
                  style: text.titleMedium?.copyWith(
                    color: c.text,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 24),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: _GlobalSearchField(
                        controller: searchController,
                        focusNode: searchFocus,
                        shortcutBadge: shortcutBadge,
                        onChanged: onSearchChanged,
                      ),
                    ),
                  ),
                ),
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: track(
                      'shell.navigation.home',
                      AppBrand(
                        homeLabel: context.tr('home'),
                        showTitle: true,
                        onHome: () => context.go('/v1/home'),
                      ),
                    ),
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  child: AppIconButton.bordered(
                    key: const Key('my-notes-drawer-toggle'),
                    icon: AppIcons.menu,
                    label: context.tr('menu'),
                    onPressed: onOpenDrawer,
                  ),
                ),
              ],
            ),
    );
  }
}

class _GlobalSearchField extends StatelessWidget {
  const _GlobalSearchField({
    required this.controller,
    required this.focusNode,
    required this.shortcutBadge,
    required this.onChanged,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String shortcutBadge;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextField(
      key: const Key('my-notes-search'),
      controller: controller,
      focusNode: focusNode,
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        isDense: true,
        hintText: context.tr('globalSearchHint'),
        filled: true,
        fillColor: c.subtle,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 10,
        ),
        prefixIcon: Padding(
          padding: const EdgeInsets.all(10),
          child: AppIcon(AppIcons.search, size: 16, color: c.iconSecondary),
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 36,
        ),
        suffixIcon: controller.text.isNotEmpty
            ? AppIconButton(
                key: const Key('my-notes-search-clear'),
                icon: AppIcons.close,
                label: context.tr('clear'),
                onPressed: () {
                  controller.clear();
                  onChanged();
                },
              )
            : Padding(
                padding: const EdgeInsets.only(right: 8),
                child: UnconstrainedBox(
                  child: Container(
                    key: const Key('my-notes-search-shortcut'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: c.surface,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: c.border),
                    ),
                    child: Text(
                      shortcutBadge,
                      style: Theme.of(
                        context,
                      ).textTheme.labelSmall!.copyWith(color: c.textSecondary),
                    ),
                  ),
                ),
              ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(appRadius),
          borderSide: BorderSide(color: c.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(appRadius),
          borderSide: BorderSide(color: c.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(appRadius),
          borderSide: BorderSide(color: c.selectionOutline, width: 1.5),
        ),
      ),
    );
  }
}

class _CompactSearchField extends StatelessWidget {
  const _CompactSearchField({
    required this.controller,
    required this.focusNode,
    required this.onChanged,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextField(
      key: const Key('my-notes-search'),
      controller: controller,
      focusNode: focusNode,
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        isDense: true,
        hintText: context.tr('globalSearchHint'),
        filled: true,
        fillColor: c.surface,
        prefixIcon: Padding(
          padding: const EdgeInsets.all(10),
          child: AppIcon(AppIcons.search, size: 16, color: c.iconSecondary),
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 36,
        ),
        suffixIcon: controller.text.isEmpty
            ? null
            : AppIconButton(
                key: const Key('my-notes-search-clear'),
                icon: AppIcons.close,
                label: context.tr('clear'),
                onPressed: () {
                  controller.clear();
                  onChanged();
                },
              ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(appRadius),
          borderSide: BorderSide(color: c.border),
        ),
      ),
    );
  }
}

class _WorkspaceSidebar extends StatelessWidget {
  const _WorkspaceSidebar({
    required this.width,
    required this.collapsed,
    required this.isDrawer,
    required this.accountExpanded,
    required this.section,
    required this.noteCount,
    required this.syncTitle,
    required this.syncDetail,
    required this.syncStatus,
    required this.showPreferences,
    required this.account,
    required this.onToggleCollapsed,
    required this.onToggleAccountExpanded,
    required this.onSelectSection,
    required this.onNavigateRoute,
    required this.onSignOut,
  });

  final double width;
  final bool collapsed;
  final bool isDrawer;
  final bool accountExpanded;
  final _SidebarSection section;
  final int noteCount;
  final String syncTitle;
  final String syncDetail;
  final CloudSyncStatus syncStatus;
  final bool showPreferences;
  final AccountService account;
  final VoidCallback? onToggleCollapsed;
  final VoidCallback? onToggleAccountExpanded;
  final ValueChanged<_SidebarSection> onSelectSection;
  final ValueChanged<String> onNavigateRoute;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final prefs = AppScope.of(context).preferences;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final String accountLabel = account.name.isNotEmpty
        ? account.name
        : account.email;
    final String avatarLetter = accountLabel.isEmpty
        ? 'A'
        : accountLabel.characters.first.toUpperCase();

    return Container(
      key: const Key('my-notes-sidebar'),
      width: width,
      padding: EdgeInsets.fromLTRB(
        collapsed ? 8 : 12,
        isDrawer ? 12 : 10,
        collapsed ? 8 : 12,
        12,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(right: BorderSide(color: c.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isDrawer) ...[
            SizedBox(
              height: AsodyaSpacing.workspaceDesktopTopBarHeight - 12,
              child: Row(
                children: [
                  if (!collapsed)
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(appRadius),
                        onTap: () => onNavigateRoute('/v1/home'),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const AsodyaLogo(
                                AsodyaAppId.annotations,
                                size: 24,
                                excludeFromSemantics: true,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  'Annotations',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.titleSmall?.copyWith(
                                    color: c.text,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  IconButton(
                    key: const Key('my-notes-sidebar-toggle'),
                    tooltip: collapsed ? 'Expand sidebar' : 'Collapse sidebar',
                    onPressed: onToggleCollapsed,
                    icon: AsodyaIcon(
                      collapsed
                          ? AsodyaIcons.chevronRight
                          : AsodyaIcons.chevronLeft,
                      size: 18,
                      color: c.iconSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 12, thickness: 1, color: c.border),
          ],
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                _SidebarItem(
                  key: const Key('bar-my-notes'),
                  icon: AppIcons.fileText,
                  label: context.tr('myNotes'),
                  badge: noteCount > 0 ? '$noteCount' : null,
                  selected: section == _SidebarSection.myNotes,
                  collapsed: collapsed,
                  onTap: () => onSelectSection(_SidebarSection.myNotes),
                ),
                const SizedBox(height: 4),
                _SidebarItem(
                  key: const Key('bar-notes'),
                  icon: AppIcons.search,
                  label: context.tr('notes'),
                  selected: false,
                  collapsed: collapsed,
                  onTap: () => onNavigateRoute('/v1/menu'),
                ),
                const SizedBox(height: 4),
                _SidebarItem(
                  key: const Key('sidebar-instant'),
                  icon: AppIcons.openIn,
                  label: context.tr('barInstant'),
                  selected: false,
                  collapsed: collapsed,
                  onTap: () => onNavigateRoute('/v1/instant'),
                ),
                const SizedBox(height: 4),
                _SidebarItem(
                  key: const Key('sidebar-tasks'),
                  icon: AppIcons.checkmarkCircle,
                  label: context.tr('tasksTitle'),
                  selected: false,
                  collapsed: collapsed,
                  onTap: () => onNavigateRoute('/v1/tasks'),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Divider(height: 1, thickness: 1, color: c.border),
                ),
                _SidebarItem(
                  key: const Key('sidebar-tags'),
                  icon: AppIcons.link,
                  label: context.tr('navTags'),
                  selected: section == _SidebarSection.tags,
                  collapsed: collapsed,
                  onTap: () => onSelectSection(_SidebarSection.tags),
                ),
                const SizedBox(height: 4),
                _SidebarItem(
                  key: const Key('sidebar-groups'),
                  icon: AppIcons.group,
                  label: context.tr('navGroups'),
                  selected: section == _SidebarSection.groups,
                  collapsed: collapsed,
                  onTap: () => onSelectSection(_SidebarSection.groups),
                ),
                const SizedBox(height: 4),
                _SidebarItem(
                  key: const Key('sidebar-published'),
                  icon: AppIcons.cloud,
                  label: context.tr('navPublished'),
                  selected: section == _SidebarSection.published,
                  collapsed: collapsed,
                  onTap: () => onSelectSection(_SidebarSection.published),
                ),
                if (isDrawer && account.signedIn) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Divider(height: 1, thickness: 1, color: c.border),
                  ),
                  _SidebarItem(
                    key: const Key('sidebar-profile'),
                    icon: AppIcons.openIn,
                    label: context.tr('profile'),
                    selected: false,
                    onTap: () => launchUrl(
                      Uri.parse(LandingSettings.profile),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _SidebarItem(
                    key: const Key('sidebar-support'),
                    icon: AppIcons.infoCircle,
                    label: context.tr('support'),
                    selected: false,
                    onTap: () => launchUrl(
                      Uri.parse(LandingSettings.support),
                      mode: LaunchMode.externalApplication,
                    ),
                  ),
                  if (account.isAdmin) ...[
                    const SizedBox(height: 4),
                    _SidebarItem(
                      key: const Key('sidebar-admin'),
                      icon: AppIcons.lock,
                      label: context.tr('admin'),
                      selected: false,
                      onTap: () => launchUrl(
                        Uri.parse(LandingSettings.admin),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  _SidebarItem(
                    key: const Key('sidebar-log-out'),
                    icon: AppIcons.close,
                    label: context.tr('logOut'),
                    selected: false,
                    onTap: () => unawaited(onSignOut()),
                  ),
                ],
                if (isDrawer && showPreferences) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Divider(height: 1, thickness: 1, color: c.border),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                    child: Text(
                      context.tr('preferences').toUpperCase(),
                      style: text.labelSmall?.copyWith(
                        color: c.textSecondary,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  track(
                    'shell.theme.toggle',
                    KeyedSubtree(
                      key: const Key('theme-toggle'),
                      child: AsodyaThemeToggle.drawerRow(
                        lightLabel: context.tr('lightTheme'),
                        darkLabel: context.tr('darkTheme'),
                        onPressed: () => prefs.toggle(dark),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: LanguageSwitch(
                      selected: prefs.locale,
                      onChanged: prefs.language,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (!collapsed) ...[
            const SizedBox(height: 10),
            Container(
              key: const Key('sidebar-cloud-sync'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              decoration: BoxDecoration(
                color: c.subtle,
                borderRadius: BorderRadius.circular(appRadius),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color:
                              syncStatus == CloudSyncStatus.error ||
                                  syncStatus == CloudSyncStatus.offline
                              ? c.danger
                              : syncStatus == CloudSyncStatus.syncing
                              ? c.warning
                              : _greenTint(c).accentText,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          syncTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelSmall!.copyWith(
                            color: c.text,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    syncDetail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ],
          if (!isDrawer && account.signedIn) ...[
            const SizedBox(height: 10),
            Divider(height: 1, thickness: 1, color: c.border),
            const SizedBox(height: 8),
            InkWell(
              key: const Key('my-notes-sidebar-account-trigger'),
              borderRadius: BorderRadius.circular(appRadius),
              onTap: collapsed ? onToggleCollapsed : onToggleAccountExpanded,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 6,
                ),
                child: Row(
                  mainAxisAlignment: collapsed
                      ? MainAxisAlignment.center
                      : MainAxisAlignment.start,
                  children: [
                    AccountAvatar(
                      key: const Key('account-avatar'),
                      letter: avatarLetter,
                      avatarUrl: account.avatarUri,
                      open: accountExpanded,
                      onTap: collapsed
                          ? (onToggleCollapsed ?? () {})
                          : (onToggleAccountExpanded ?? () {}),
                    ),
                    if (!collapsed) ...[
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              accountLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.labelLarge?.copyWith(
                                color: c.text,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (account.email.isNotEmpty)
                              Text(
                                account.email,
                                key: const Key('account-email'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodySmall?.copyWith(
                                  color: c.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                      AsodyaIcon(
                        accountExpanded
                            ? AsodyaIcons.chevronUp
                            : AsodyaIcons.chevronDown,
                        size: 16,
                        color: c.iconSecondary,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (!collapsed && accountExpanded)
              Container(
                key: const Key('my-notes-sidebar-account-panel'),
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: c.subtle,
                  borderRadius: BorderRadius.circular(appRadius),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _SidebarItem(
                      key: const Key('sidebar-profile'),
                      icon: AppIcons.openIn,
                      label: context.tr('profile'),
                      selected: false,
                      onTap: () => launchUrl(
                        Uri.parse(LandingSettings.profile),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                    const SizedBox(height: 2),
                    _SidebarItem(
                      key: const Key('sidebar-support'),
                      icon: AppIcons.infoCircle,
                      label: context.tr('support'),
                      selected: false,
                      onTap: () => launchUrl(
                        Uri.parse(LandingSettings.support),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                    if (account.isAdmin) ...[
                      const SizedBox(height: 2),
                      _SidebarItem(
                        key: const Key('sidebar-admin'),
                        icon: AppIcons.lock,
                        label: context.tr('admin'),
                        selected: false,
                        onTap: () => launchUrl(
                          Uri.parse(LandingSettings.admin),
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                    ],
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6),
                      child: Divider(height: 1),
                    ),
                    track(
                      'shell.theme.toggle',
                      KeyedSubtree(
                        key: const Key('theme-toggle'),
                        child: AsodyaThemeToggle.drawerRow(
                          lightLabel: context.tr('lightTheme'),
                          darkLabel: context.tr('darkTheme'),
                          onPressed: () => prefs.toggle(dark),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    LanguageSwitch(
                      selected: prefs.locale,
                      onChanged: prefs.language,
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6),
                      child: Divider(height: 1),
                    ),
                    _SidebarItem(
                      key: const Key('sidebar-log-out'),
                      icon: AppIcons.close,
                      label: context.tr('logOut'),
                      selected: false,
                      onTap: () => unawaited(onSignOut()),
                    ),
                  ],
                ),
              ),
          ],
          if (!collapsed) ...[
            const SizedBox(height: 8),
            Text(
              Settings.current.footerVersionLabel,
              key: const Key('my-notes-version-footer'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall?.copyWith(color: c.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

typedef _GreenTint = ({
  Color background,
  Color border,
  Color text,
  Color accentText,
  Color badgeBg,
});

_GreenTint _greenTint(AppColors c) => c.isDark
    ? const (
        background: Color(0xFF17290D),
        border: Color(0xFF3A6C17),
        text: Colors.white,
        accentText: Color(0xFF8DFF3E),
        badgeBg: Color(0xFF233E14),
      )
    : const (
        background: Color(0xFFEBF9DE),
        border: Color(0xFF9ED876),
        text: Color(0xFF13220B),
        accentText: Color(0xFF1E5C00),
        badgeBg: Color(0xFFD9F2C2),
      );

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
    this.collapsed = false,
  });

  final AppIconData? icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? badge;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    final text = Theme.of(context).textTheme;
    final Widget item = Material(
      color: selected ? tint.background : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(appRadius),
        side: selected ? BorderSide(color: tint.border) : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: selected ? Colors.transparent : null,
        highlightColor: selected ? Colors.transparent : null,
        overlayColor: selected
            ? const WidgetStatePropertyAll(Colors.transparent)
            : null,
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? tint.background : Colors.transparent,
            borderRadius: BorderRadius.circular(appRadius),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: collapsed ? 8 : 10,
              vertical: 9,
            ),
            child: collapsed
                ? Center(
                    child: icon != null
                        ? AppIcon(
                            icon!,
                            size: 17,
                            color: selected
                                ? tint.accentText
                                : c.iconSecondary,
                          )
                        : const SizedBox.shrink(),
                  )
                : Row(
                    children: [
                      if (icon != null)
                        AppIcon(
                          icon!,
                          size: 17,
                          color: selected
                              ? tint.accentText
                              : c.iconSecondary,
                        ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelLarge!.copyWith(
                            color: selected ? tint.text : c.text,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                      if (badge != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: selected ? tint.badgeBg : c.subtle,
                            borderRadius: BorderRadius.circular(appRadius),
                          ),
                          child: Text(
                            badge!,
                            style: text.labelSmall!.copyWith(
                              color: selected
                                  ? tint.accentText
                                  : c.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ),
      ),
    );
    return collapsed ? Tooltip(message: label, child: item) : item;
  }
}

class _NewNoteButton extends StatelessWidget {
  const _NewNoteButton({
    required this.buttonKey,
    required this.busy,
    required this.onPressed,
  });

  final Key buttonKey;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return FilledButton.icon(
      key: buttonKey,
      onPressed: busy ? null : onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: c.selection,
        foregroundColor: c.onSelection,
        side: BorderSide(color: c.selectionOutline),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(appRadius),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
      icon: AppIcon(AppIcons.add, size: 16, color: c.onSelection),
      label: Text(
        context.tr('newNote'),
        style: Theme.of(context).textTheme.labelLarge!.copyWith(
          color: c.onSelection,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _StatsStrip extends StatelessWidget {
  const _StatsStrip({
    required this.total,
    required this.privateCount,
    required this.publishedCount,
  });

  final int total;
  final int privateCount;
  final int publishedCount;

  String _pct(BuildContext context, int count, {bool compact = false}) {
    final pct = total <= 0 ? 0 : ((count / total) * 100).round();
    return compact ? '$pct%' : context.tr('myNotesOfTotalPct', {'pct': '$pct'});
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      key: const Key('my-notes-stats'),
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 560;
        final tiles = [
          _StatTile(
            key: const Key('my-notes-stat-total'),
            icon: AppIcons.fileText,
            label: context.tr('myNotesTotalCard'),
            count: total,
            compact: compact,
          ),
          _StatTile(
            key: const Key('my-notes-stat-private'),
            icon: AppIcons.lock,
            label: context.tr('notePrivate'),
            count: privateCount,
            subtitle: _pct(context, privateCount, compact: compact),
            compact: compact,
          ),
          _StatTile(
            key: const Key('my-notes-stat-published'),
            icon: AppIcons.cloud,
            label: context.tr('notePublished'),
            count: publishedCount,
            subtitle: _pct(context, publishedCount, compact: compact),
            compact: compact,
          ),
        ];
        return Row(
          children: [
            for (var i = 0; i < tiles.length; i++) ...[
              if (i > 0) SizedBox(width: compact ? 8 : 12),
              Expanded(child: tiles[i]),
            ],
          ],
        );
      },
    );
  }
}

class _StatTile extends StatelessWidget {
  const _StatTile({
    super.key,
    required this.icon,
    required this.label,
    required this.count,
    this.subtitle,
    this.compact = false,
  });

  final AppIconData icon;
  final String label;
  final int count;
  final String? subtitle;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    if (compact) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(appPanelRadius),
          border: Border.all(color: c.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                AppIcon(icon, size: 13, color: c.textSecondary),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelSmall!.copyWith(
                      color: c.textSecondary,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '$count',
                  style: text.titleMedium!.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(
                        color: c.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.subtle,
              borderRadius: BorderRadius.circular(appRadius),
              border: Border.all(color: c.border),
            ),
            child: AppIcon(icon, size: 18, color: c.text),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: text.bodySmall!.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: 2),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      '$count',
                      style: text.titleLarge!.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodySmall!.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NotesToolbar extends StatelessWidget {
  const _NotesToolbar({
    required this.total,
    required this.privateCount,
    required this.publishedCount,
    required this.filter,
    required this.sort,
    required this.gridView,
    required this.onFilterChanged,
    required this.onSortChanged,
    required this.onToggleGridView,
  });

  final int total;
  final int privateCount;
  final int publishedCount;
  final _NotesFilter filter;
  final _NotesSort sort;
  final bool gridView;
  final ValueChanged<_NotesFilter> onFilterChanged;
  final ValueChanged<_NotesSort> onSortChanged;
  final ValueChanged<bool> onToggleGridView;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final pills = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _FilterPill(
          key: const Key('my-notes-filter-all'),
          label: '${context.tr('myNotesFilterAll')} ($total)',
          selected: filter == _NotesFilter.all,
          onPressed: () => onFilterChanged(_NotesFilter.all),
        ),
        _FilterPill(
          key: const Key('my-notes-filter-private'),
          label: '${context.tr('notePrivate')} ($privateCount)',
          selected: filter == _NotesFilter.private,
          onPressed: () => onFilterChanged(_NotesFilter.private),
        ),
        _FilterPill(
          key: const Key('my-notes-filter-published'),
          label: '${context.tr('notePublished')} ($publishedCount)',
          selected: filter == _NotesFilter.published,
          onPressed: () => onFilterChanged(_NotesFilter.published),
        ),
      ],
    );
    final controls = Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DropdownButtonHideUnderline(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(appRadius),
              border: Border.all(color: c.border),
            ),
            child: DropdownButton<_NotesSort>(
              key: const Key('my-notes-sort'),
              value: sort,
              isDense: true,
              dropdownColor: c.surface,
              items: [
                DropdownMenuItem(
                  value: _NotesSort.updatedDesc,
                  child: Text(context.tr('sortByUpdatedDesc')),
                ),
                DropdownMenuItem(
                  value: _NotesSort.createdDesc,
                  child: Text(context.tr('sortByCreatedDesc')),
                ),
                DropdownMenuItem(
                  value: _NotesSort.titleAsc,
                  child: Text(context.tr('sortByTitleAsc')),
                ),
              ],
              onChanged: (next) {
                if (next != null) onSortChanged(next);
              },
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _ViewModeIcon(
                key: const Key('my-notes-view-list'),
                icon: AppIcons.fileText,
                label: context.tr('viewList'),
                selected: !gridView,
                onTap: () => onToggleGridView(false),
              ),
              Container(width: 1, height: 22, color: c.border),
              _ViewModeIcon(
                key: const Key('my-notes-view-grid'),
                icon: AppIcons.position,
                label: context.tr('viewGrid'),
                selected: gridView,
                onTap: () => onToggleGridView(true),
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 680) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: pills),
              const SizedBox(width: 12),
              controls,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [pills, const SizedBox(height: 10), controls],
        );
      },
    );
  }
}

class _ViewModeIcon extends StatelessWidget {
  const _ViewModeIcon({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AppIconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    return Tooltip(
      message: label,
      child: InkWell(
        hoverColor: selected ? Colors.transparent : null,
        highlightColor: selected ? Colors.transparent : null,
        overlayColor: selected
            ? const WidgetStatePropertyAll(Colors.transparent)
            : null,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(7),
          color: selected ? tint.background : Colors.transparent,
          child: AppIcon(
            icon,
            size: 16,
            color: selected ? tint.accentText : c.iconSecondary,
          ),
        ),
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? tint.background : c.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(appRadius),
          side: BorderSide(color: selected ? tint.border : c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          hoverColor: selected ? Colors.transparent : null,
          highlightColor: selected ? Colors.transparent : null,
          overlayColor: selected
              ? const WidgetStatePropertyAll(Colors.transparent)
              : null,
          onTap: onPressed,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: selected ? tint.background : Colors.transparent,
              borderRadius: BorderRadius.circular(appRadius),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelMedium!.copyWith(
                  color: selected ? tint.accentText : c.text,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AlignedNoteRow extends StatelessWidget {
  const _AlignedNoteRow({
    required this.note,
    required this.projectMap,
    required this.expanded,
    required this.onToggleDetails,
    required this.onUpdatePublished,
    required this.onPublishToggle,
    required this.onEditGroupTags,
    required this.onDelete,
  });

  final MyNoteSummary note;
  final Map<String, CloudProject> projectMap;
  final bool expanded;
  final VoidCallback onToggleDetails;
  final VoidCallback onUpdatePublished;
  final VoidCallback onPublishToggle;
  final VoidCallback onEditGroupTags;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    final text = Theme.of(context).textTheme;
    final title = note.title.isEmpty ? context.tr('untitledNote') : note.title;
    final lastEdit = note.provenance?.lastContentEdit;
    final hasCloudSaved = note.updatedAt.millisecondsSinceEpoch > 0;
    final summaryIcon = lastEdit != null
        ? AppIcons.edit
        : (hasCloudSaved ? AppIcons.cloud : AppIcons.edit);
    final editedSummary = lastEdit != null
        ? '${context.tr('noteHistoryEditedShort')} ${_formatStamp(lastEdit.at)}'
        : (hasCloudSaved
              ? '${context.tr('noteHistorySaved')} ${_formatStamp(note.updatedAt)}'
              : '${context.tr('noteHistoryEditedShort')} ${context.tr('noteHistoryUnavailable')}');
    final actor = _activityActor(lastEdit);

    final menuButton = AppMenuButton(
      buttonKey: Key('my-note-more-${note.id}'),
      icon: AppIcons.more,
      label: context.tr('editorMoreActions'),
      entries: [
        AppMenuEntry(
          label: context.tr('open'),
          icon: AppIcons.openIn,
          onSelected: () => context.go(myNotePath(note.id)),
        ),
        if (note.published)
          AppMenuEntry(
            key: Key('my-note-update-published-${note.id}'),
            label: context.tr('updatePublished'),
            icon: AppIcons.upload,
            onSelected: onUpdatePublished,
          ),
        AppMenuEntry(
          label: context.tr(note.published ? 'unpublish' : 'publish'),
          icon: note.published ? AppIcons.lock : AppIcons.openIn,
          onSelected: onPublishToggle,
        ),
        AppMenuEntry(
          label: context.tr('assignGroupAndTags'),
          icon: AppIcons.group,
          onSelected: onEditGroupTags,
        ),
        AppMenuEntry(
          label: context.tr('delete'),
          icon: AppIcons.delete,
          dividerBefore: true,
          onSelected: onDelete,
        ),
      ],
    );

    final metaChips = <Widget>[
      for (final pid in note.projectIds)
        if (projectMap[pid] case final proj?)
          _MetaLabelChip(label: proj.name, isGroup: true),
      for (final tag in note.tags)
        _MetaLabelChip(label: '#$tag', isGroup: false),
    ];

    final detailsButton = _DetailsToggleButton(
      buttonKey: Key('my-note-details-${note.id}'),
      expanded: expanded,
      onPressed: onToggleDetails,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final desktop = constraints.maxWidth >= 820;
        final expandedRowTint = c.isDark
            ? tint.background.withValues(alpha: 0.35)
            : const Color(0xFFFAFCF8);
        return Container(
          decoration: expanded
              ? BoxDecoration(
                  border: Border(
                    left: BorderSide(color: c.selectionOutline, width: 3),
                  ),
                )
              : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Material(
                color: expanded ? expandedRowTint : Colors.transparent,
                child: track(
                  'account.notes.open',
                  InkWell(
                    key: Key('my-note-${note.id}'),
                    hoverColor: c.subtle,
                    onTap: () => context.go(myNotePath(note.id)),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: desktop ? 16 : 14,
                        vertical: desktop ? 14 : 12,
                      ),
                      child: desktop
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Container(
                                  width: 36,
                                  height: 36,
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: note.published
                                        ? tint.background
                                        : c.subtle,
                                    borderRadius: BorderRadius.circular(
                                      appRadius,
                                    ),
                                    border: Border.all(
                                      color: note.published
                                          ? tint.border
                                          : c.border,
                                    ),
                                  ),
                                  child: AppIcon(
                                    AppIcons.fileText,
                                    size: 17,
                                    color: note.published
                                        ? tint.accentText
                                        : c.icon,
                                  ),
                                ),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 4,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: text.titleSmall!.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          ...metaChips,
                                        ],
                                      ),
                                      const SizedBox(height: 5),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 4,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              AppIcon(
                                                summaryIcon,
                                                size: 12,
                                                color: c.iconSecondary,
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                editedSummary,
                                                style: text.bodySmall!.copyWith(
                                                  color: c.textSecondary,
                                                  fontFeatures: const [
                                                    FontFeature.tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                          if (lastEdit != null)
                                            _PlatformChip(
                                              platform: lastEdit.platform,
                                            ),
                                          if (actor != null) ...[
                                            Container(
                                              width: 3,
                                              height: 3,
                                              decoration: BoxDecoration(
                                                color: c.control,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.person_outline_rounded,
                                                  size: 13,
                                                  color: c.iconSecondary,
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  actor,
                                                  style: text.bodySmall!
                                                      .copyWith(
                                                        color: c.textSecondary,
                                                      ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (note.revision != null) ...[
                                      _RevisionPill(
                                        revision: note.revision!,
                                        minWidth: 90,
                                      ),
                                      const SizedBox(width: 10),
                                    ],
                                    _StateChip(
                                      published: note.published,
                                      minWidth: 96,
                                    ),
                                    const SizedBox(width: 10),
                                    detailsButton,
                                    const SizedBox(width: 4),
                                    menuButton,
                                  ],
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  children: [
                                    Expanded(
                                      child: Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          Text(
                                            title,
                                            style: text.titleSmall!.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          ...metaChips,
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    _StateChip(
                                      published: note.published,
                                      compact: constraints.maxWidth < 380,
                                    ),
                                    const SizedBox(width: 2),
                                    menuButton,
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  alignment: WrapAlignment.spaceBetween,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 5,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          editedSummary,
                                          style: text.bodySmall!.copyWith(
                                            color: c.textSecondary,
                                            fontFeatures: const [
                                              FontFeature.tabularFigures(),
                                            ],
                                          ),
                                        ),
                                        if (lastEdit != null)
                                          _PlatformChip(
                                            platform: lastEdit.platform,
                                            compact: true,
                                          ),
                                        if (note.revision != null)
                                          _RevisionPill(
                                            revision: note.revision!,
                                            compact: true,
                                          ),
                                      ],
                                    ),
                                    detailsButton,
                                  ],
                                ),
                              ],
                            ),
                    ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: expanded
                    ? _NoteDetailsDrawer(
                        key: Key('note-history-${note.id}'),
                        note: note,
                        desktopIndent: desktop,
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _NoteDetailsDrawer extends StatelessWidget {
  const _NoteDetailsDrawer({
    super.key,
    required this.note,
    required this.desktopIndent,
  });

  final MyNoteSummary note;
  final bool desktopIndent;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    final text = Theme.of(context).textTheme;
    final origin = note.provenance?.origin;
    final lastEdit = note.provenance?.lastContentEdit;
    final receivedStamp = _formatStampOrUnavailable(context, note.createdAt);
    final savedStamp = note.updatedAt.millisecondsSinceEpoch <= 0
        ? context.tr('noteHistoryUnavailable')
        : _formatStamp(note.updatedAt);

    final cloudCard = _DetailSectionCard(
      header: Row(
        children: [
          AppIcon(AppIcons.cloud, size: 13, color: c.iconSecondary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              context.tr('noteHistoryCloud').toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.labelSmall!.copyWith(
                color: c.textSecondary,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
              ),
            ),
          ),
          if (note.revision != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: tint.background,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: tint.border),
              ),
              child: Text(
                context.tr('noteHistoryRevision', {
                  'revision': '${note.revision}',
                }),
                style: text.labelSmall!.copyWith(
                  color: tint.accentText,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CloudSyncRow(
            icon: AppIcons.upload,
            accent: false,
            label: context.tr('noteHistoryReceived'),
            value: receivedStamp,
          ),
          const SizedBox(height: 10),
          _CloudSyncRow(
            icon: AppIcons.checkmarkCircle,
            accent: note.updatedAt.millisecondsSinceEpoch > 0,
            label: context.tr('noteHistorySaved'),
            value: savedStamp,
          ),
        ],
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: c.subtle,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: EdgeInsets.fromLTRB(
        desktopIndent ? 66 : 14,
        12,
        desktopIndent ? 16 : 14,
        14,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final sideBySide = constraints.maxWidth >= 620;
          final historyWide = sideBySide
              ? (constraints.maxWidth - 12) * (125 / 225) >= 360
              : constraints.maxWidth >= 360;

          final historyCard = _DetailSectionCard(
            header: Row(
              children: [
                AppIcon(AppIcons.clock, size: 13, color: c.iconSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    context.tr('noteHistoryTitle').toUpperCase(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.labelSmall!.copyWith(
                      color: c.textSecondary,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                Tooltip(
                  message: context.tr('noteHistoryHelp'),
                  child: AppIcon(
                    AppIcons.infoCircle,
                    size: 13,
                    color: c.iconSecondary,
                  ),
                ),
              ],
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _HistoryActivityRow(
                  icon: AppIcons.add,
                  accent: false,
                  label: context.tr('noteHistoryCreated'),
                  activity: origin,
                  wide: historyWide,
                ),
                const SizedBox(height: 10),
                _HistoryActivityRow(
                  icon: AppIcons.edit,
                  accent: lastEdit != null,
                  label: context.tr('noteHistoryEdited'),
                  activity: lastEdit,
                  wide: historyWide,
                ),
              ],
            ),
          );

          if (sideBySide) {
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 125, child: historyCard),
                  const SizedBox(width: 12),
                  Expanded(flex: 100, child: cloudCard),
                ],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [historyCard, const SizedBox(height: 10), cloudCard],
          );
        },
      ),
    );
  }
}

class _DetailSectionCard extends StatelessWidget {
  const _DetailSectionCard({required this.header, required this.body});

  final Widget header;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, thickness: 1, color: c.border),
          ),
          body,
        ],
      ),
    );
  }
}

class _HistoryActivityRow extends StatelessWidget {
  const _HistoryActivityRow({
    required this.icon,
    required this.accent,
    required this.label,
    required this.activity,
    required this.wide,
  });

  final AppIconData icon;
  final bool accent;
  final String label;
  final NoteActivity? activity;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    final text = Theme.of(context).textTheme;
    final stamp = activity != null
        ? _formatStamp(activity!.at)
        : context.tr('noteHistoryUnavailable');
    final actor = _activityActor(activity);

    final iconBadge = Container(
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: accent ? tint.background : c.subtle,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: accent ? tint.border : c.border),
      ),
      child: AppIcon(
        icon,
        size: 13,
        color: accent ? tint.accentText : c.iconSecondary,
      ),
    );

    final chips = Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        if (activity != null)
          _PlatformChip(platform: activity!.platform, compact: true),
        if (actor != null) _ActorChip(label: actor),
      ],
    );

    if (wide) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          iconBadge,
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: text.labelSmall!.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: 1),
                Text(
                  stamp,
                  style: text.labelMedium!.copyWith(
                    color: activity != null ? c.text : c.textSecondary,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (activity != null || actor != null) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Align(alignment: Alignment.centerRight, child: chips),
            ),
          ],
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        iconBadge,
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 2,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    label,
                    style: text.labelSmall!.copyWith(color: c.textSecondary),
                  ),
                  Text(
                    stamp,
                    style: text.labelMedium!.copyWith(
                      color: activity != null ? c.text : c.textSecondary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              if (activity != null || actor != null) ...[
                const SizedBox(height: 4),
                chips,
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _CloudSyncRow extends StatelessWidget {
  const _CloudSyncRow({
    required this.icon,
    required this.accent,
    required this.label,
    required this.value,
  });

  final AppIconData icon;
  final bool accent;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    final text = Theme.of(context).textTheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: accent ? tint.background : c.subtle,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: accent ? tint.border : c.border),
          ),
          child: AppIcon(
            icon,
            size: 13,
            color: accent ? tint.accentText : c.iconSecondary,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Wrap(
            spacing: 8,
            runSpacing: 2,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                label,
                style: text.bodySmall!.copyWith(color: c.textSecondary),
              ),
              Text(
                value,
                style: text.labelMedium!.copyWith(
                  color: c.text,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DetailsToggleButton extends StatelessWidget {
  const _DetailsToggleButton({
    required this.buttonKey,
    required this.expanded,
    required this.onPressed,
  });

  final Key buttonKey;
  final bool expanded;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    final label = context.tr('noteHistoryDetails');
    final tooltip = context.tr(
      expanded ? 'noteHistoryHideDetails' : 'noteHistoryDetails',
    );
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        toggled: expanded,
        label: tooltip,
        child: Material(
          color: expanded ? tint.background : c.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(7),
            side: BorderSide(color: expanded ? tint.border : c.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: buttonKey,
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: Theme.of(context).textTheme.labelSmall!.copyWith(
                      color: expanded ? tint.accentText : c.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                  AppIcon(
                    expanded ? AppIcons.chevronUp : AppIcons.chevronDown,
                    size: 12,
                    color: expanded ? tint.accentText : c.iconSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlatformChip extends StatelessWidget {
  const _PlatformChip({required this.platform, this.compact = false});

  final String platform;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 7,
        vertical: compact ? 1.5 : 2,
      ),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            _platformIcon(platform),
            size: compact ? 11 : 12,
            color: c.iconSecondary,
          ),
          const SizedBox(width: 4),
          Text(
            _formatPlatform(platform),
            style: Theme.of(context).textTheme.labelSmall!.copyWith(
              color: c.text,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActorChip extends StatelessWidget {
  const _ActorChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.person_outline_rounded, size: 11, color: c.iconSecondary),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall!.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _RevisionPill extends StatelessWidget {
  const _RevisionPill({
    required this.revision,
    this.minWidth,
    this.compact = false,
  });

  final int revision;
  final double? minWidth;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth ?? 0),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 7 : 9,
          vertical: compact ? 2 : 4,
        ),
        decoration: BoxDecoration(
          color: c.subtle,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppIcon(
              AppIcons.cloud,
              size: compact ? 11 : 12,
              color: c.iconSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              context.tr('noteHistoryRevShort', {'revision': '$revision'}),
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: c.text,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NotesGridView extends StatelessWidget {
  const _NotesGridView({
    required this.notes,
    required this.projectMap,
    required this.expandedNoteIds,
    required this.onToggleDetails,
    required this.onUpdatePublished,
    required this.onPublishToggle,
    required this.onEditGroupTags,
    required this.onDelete,
  });

  final List<MyNoteSummary> notes;
  final Map<String, CloudProject> projectMap;
  final Set<String> expandedNoteIds;
  final ValueChanged<String> onToggleDetails;
  final ValueChanged<MyNoteSummary> onUpdatePublished;
  final ValueChanged<MyNoteSummary> onPublishToggle;
  final ValueChanged<MyNoteSummary> onEditGroupTags;
  final ValueChanged<MyNoteSummary> onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return LayoutBuilder(
      key: const Key('my-notes-grid'),
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 960
            ? 3
            : constraints.maxWidth >= 560
            ? 2
            : 1;
        final cardWidth = (constraints.maxWidth - (cols - 1) * 12) / cols;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final note in notes)
              SizedBox(
                width: cardWidth,
                child: Material(
                  color: c.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(appPanelRadius),
                    side: BorderSide(
                      color: expandedNoteIds.contains(note.id)
                          ? c.selectionOutline
                          : c.border,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      InkWell(
                        key: Key('my-note-${note.id}'),
                        onTap: () => context.go(myNotePath(note.id)),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      note.title.isEmpty
                                          ? context.tr('untitledNote')
                                          : note.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: text.titleSmall!.copyWith(
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _StateChip(
                                    published: note.published,
                                    compact: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    note.provenance?.lastContentEdit != null
                                        ? '${context.tr('noteHistoryEditedShort')} ${_formatStamp(note.provenance!.lastContentEdit!.at)}'
                                        : (note
                                                      .updatedAt
                                                      .millisecondsSinceEpoch >
                                                  0
                                              ? '${context.tr('noteHistorySaved')} ${_formatStamp(note.updatedAt)}'
                                              : '${context.tr('noteHistoryEditedShort')} ${context.tr('noteHistoryUnavailable')}'),
                                    style: text.bodySmall!.copyWith(
                                      color: c.textSecondary,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                  if (note.provenance?.lastContentEdit != null)
                                    _PlatformChip(
                                      platform: note
                                          .provenance!
                                          .lastContentEdit!
                                          .platform,
                                      compact: true,
                                    ),
                                  if (note.revision != null)
                                    _RevisionPill(
                                      revision: note.revision!,
                                      compact: true,
                                    ),
                                ],
                              ),
                              if (note.projectIds.isNotEmpty ||
                                  note.tags.isNotEmpty) ...[
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    for (final pid in note.projectIds)
                                      if (projectMap[pid] case final proj?)
                                        _MetaLabelChip(
                                          label: proj.name,
                                          isGroup: true,
                                        ),
                                    for (final tag in note.tags)
                                      _MetaLabelChip(
                                        label: '#$tag',
                                        isGroup: false,
                                      ),
                                  ],
                                ),
                              ],
                              const SizedBox(height: 10),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  _DetailsToggleButton(
                                    buttonKey: Key(
                                      'my-note-details-${note.id}',
                                    ),
                                    expanded: expandedNoteIds.contains(note.id),
                                    onPressed: () => onToggleDetails(note.id),
                                  ),
                                  AppMenuButton(
                                    buttonKey: Key('my-note-more-${note.id}'),
                                    icon: AppIcons.more,
                                    label: context.tr('editorMoreActions'),
                                    entries: [
                                      AppMenuEntry(
                                        label: context.tr('open'),
                                        icon: AppIcons.openIn,
                                        onSelected: () =>
                                            context.go(myNotePath(note.id)),
                                      ),
                                      if (note.published)
                                        AppMenuEntry(
                                          key: Key(
                                            'my-note-update-published-${note.id}',
                                          ),
                                          label: context.tr('updatePublished'),
                                          icon: AppIcons.upload,
                                          onSelected: () =>
                                              onUpdatePublished(note),
                                        ),
                                      AppMenuEntry(
                                        label: context.tr(
                                          note.published
                                              ? 'unpublish'
                                              : 'publish',
                                        ),
                                        icon: note.published
                                            ? AppIcons.lock
                                            : AppIcons.openIn,
                                        onSelected: () => onPublishToggle(note),
                                      ),
                                      AppMenuEntry(
                                        label: context.tr('assignGroupAndTags'),
                                        icon: AppIcons.group,
                                        onSelected: () => onEditGroupTags(note),
                                      ),
                                      AppMenuEntry(
                                        label: context.tr('delete'),
                                        icon: AppIcons.delete,
                                        dividerBefore: true,
                                        onSelected: () => onDelete(note),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: expandedNoteIds.contains(note.id)
                            ? _NoteDetailsDrawer(
                                key: Key('note-history-${note.id}'),
                                note: note,
                                desktopIndent: false,
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _MetaLabelChip extends StatelessWidget {
  const _MetaLabelChip({required this.label, required this.isGroup});

  final String label;
  final bool isGroup;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isGroup) ...[
            AppIcon(AppIcons.group, size: 11, color: c.textSecondary),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall!.copyWith(color: c.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _TagsStrip extends StatelessWidget {
  const _TagsStrip({
    required this.notes,
    required this.selectedTag,
    required this.onSelectTag,
  });

  final List<MyNoteSummary> notes;
  final String? selectedTag;
  final ValueChanged<String> onSelectTag;

  @override
  Widget build(BuildContext context) {
    final counts = <String, int>{};
    for (final note in notes) {
      for (final t in note.tags) {
        final clean = t.trim().toLowerCase();
        if (clean.isEmpty) continue;
        counts[clean] = (counts[clean] ?? 0) + 1;
      }
    }
    final sorted = counts.keys.toList()..sort();
    if (sorted.isEmpty) {
      return Text(
        context.tr('tagsEmpty'),
        key: const Key('tags-empty'),
        style: Theme.of(
          context,
        ).textTheme.bodyMedium!.copyWith(color: context.colors.textSecondary),
      );
    }
    return Wrap(
      key: const Key('tags-strip'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final tag in sorted)
          _FilterPill(
            key: Key('tag-filter-$tag'),
            label: '#$tag (${counts[tag]})',
            selected: selectedTag == tag,
            onPressed: () => onSelectTag(tag),
          ),
      ],
    );
  }
}

class _SubSectionBackBar extends StatelessWidget {
  const _SubSectionBackBar({required this.label, required this.onBack});

  final String label;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      AppButton.subtle(
        key: const Key('group-back-btn'),
        label: context.tr('navGroups'),
        icon: AppIcons.chevronLeft,
        onPressed: onBack,
      ),
      const SizedBox(width: 10),
      Text(label, style: Theme.of(context).textTheme.titleMedium),
    ],
  );
}

class _PaginationBar extends StatelessWidget {
  const _PaginationBar({
    required this.page,
    required this.totalPages,
    required this.start,
    required this.end,
    required this.totalItems,
    required this.onPageChanged,
  });

  final int page;
  final int totalPages;
  final int start;
  final int end;
  final int totalItems;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final summary = Text(
      context.tr('myNotesShowing', {
        'start': '$start',
        'end': '$end',
        'total': '$totalItems',
      }),
      key: const Key('my-notes-showing'),
      style: text.bodySmall!.copyWith(color: c.textSecondary),
    );
    final controls = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        AppButton(
          key: const Key('my-notes-page-prev'),
          label: context.tr('paginationPrevious'),
          onPressed: page > 0 ? () => onPageChanged(page - 1) : null,
        ),
        for (var i = 0; i < totalPages; i++)
          _PageNumberButton(
            key: Key('my-notes-page-${i + 1}'),
            number: i + 1,
            selected: i == page,
            onPressed: () => onPageChanged(i),
          ),
        AppButton(
          key: const Key('my-notes-page-next'),
          label: context.tr('paginationNext'),
          onPressed: page + 1 < totalPages
              ? () => onPageChanged(page + 1)
              : null,
        ),
      ],
    );
    return Container(
      key: const Key('my-notes-pagination'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 560) {
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [summary, controls],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [summary, const SizedBox(height: 8), controls],
          );
        },
      ),
    );
  }
}

class _PageNumberButton extends StatelessWidget {
  const _PageNumberButton({
    super.key,
    required this.number,
    required this.selected,
    required this.onPressed,
  });

  final int number;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    return Material(
      color: selected ? tint.background : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(appRadius),
        side: BorderSide(color: selected ? tint.border : c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        hoverColor: selected ? Colors.transparent : null,
        highlightColor: selected ? Colors.transparent : null,
        overlayColor: selected
            ? const WidgetStatePropertyAll(Colors.transparent)
            : null,
        onTap: onPressed,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected ? tint.background : Colors.transparent,
            borderRadius: BorderRadius.circular(appRadius),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              '$number',
              style: Theme.of(context).textTheme.labelMedium!.copyWith(
                color: selected ? tint.accentText : c.text,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({
    required this.published,
    this.minWidth,
    this.compact = false,
  });

  final bool published;
  final double? minWidth;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final tint = _greenTint(c);
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth ?? 0),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 3 : 4,
        ),
        decoration: BoxDecoration(
          color: published ? tint.background : c.subtle,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: published ? tint.border : c.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppIcon(
              published ? AppIcons.cloud : AppIcons.lock,
              size: compact ? 11 : 12,
              color: published ? tint.accentText : c.iconSecondary,
            ),
            const SizedBox(width: 5),
            Text(
              context.tr(published ? 'notePublished' : 'notePrivate'),
              style:
                  (compact
                          ? Theme.of(context).textTheme.labelSmall!
                          : Theme.of(context).textTheme.labelMedium!)
                      .copyWith(
                        color: published ? tint.accentText : c.text,
                        fontWeight: FontWeight.w600,
                      ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SignedOut extends StatelessWidget {
  const _SignedOut({required this.returnTo});

  final String returnTo;

  @override
  Widget build(BuildContext context) => Column(
    key: const Key('my-notes-signed-out'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        context.tr('myNotesSignedOut'),
        style: Theme.of(context).textTheme.bodyLarge,
      ),
      const SizedBox(height: 16),
      track(
        'account.notes.sign_in',
        AppButton.primary(
          key: const Key('my-notes-sign-in'),
          label: context.tr('signIn'),
          onPressed: () => signInOrOpen(context, returnTo: returnTo),
        ),
      ),
    ],
  );
}

/// Web route wrapper for `/v1/notes/:id` (including `/v1/notes/new`):
/// checks session state, handles creating a new cloud note cleanly, and opens
/// the full Linux-parity [NoteEditorPage] backed by [WebCloudNoteStore].
class WebNoteEditorPage extends StatefulWidget {
  const WebNoteEditorPage({super.key, required this.noteId});

  final String noteId;

  @override
  State<WebNoteEditorPage> createState() => _WebNoteEditorPageState();
}

class _WebNoteEditorPageState extends State<WebNoteEditorPage> {
  AccountService? _account;
  bool _creating = false;
  Object? _createError;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final account = AppScope.of(context).account;
    if (!identical(account, _account)) {
      _account?.removeListener(_onAccountChanged);
      _account = account;
      _account?.addListener(_onAccountChanged);
      _maybeCreateNew();
    }
  }

  @override
  void dispose() {
    _account?.removeListener(_onAccountChanged);
    super.dispose();
  }

  void _onAccountChanged() {
    if (!mounted) return;
    setState(() {});
    _maybeCreateNew();
  }

  Future<void> _maybeCreateNew() async {
    if (widget.noteId != 'new' || _creating) return;
    final account = _account;
    final store = AppScope.of(context).workspace?.store;
    if (account?.signedIn != true || store is! WebCloudNoteStore) return;
    _creating = true;
    try {
      final created = await store.createCloudNote();
      if (!mounted) return;
      context.go(myNotePath(created.id));
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _createError = error;
          _creating = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final account = scope.account;
    if (account == null) {
      return Scaffold(
        body: Center(
          child: Text(
            context.tr('notFound'),
            key: const Key('my-note-missing'),
          ),
        ),
      );
    }
    return switch (account.status) {
      AccountStatus.checking => const Scaffold(
        key: Key('my-note-checking'),
        body: Center(child: CircularProgressIndicator()),
      ),
      AccountStatus.signedOut => PageShell(
        location: myNotePath(widget.noteId),
        internal: true,
        child: ShellPage(
          child: ContentWidth(
            width: 860,
            child: _SignedOut(returnTo: myNotePath(widget.noteId)),
          ),
        ),
      ),
      AccountStatus.signedIn => () {
        if (widget.noteId == 'new') {
          if (_createError != null) {
            return PageShell(
              location: myNotePath(widget.noteId),
              internal: true,
              child: ShellPage(
                child: LoadError(
                  retry: () {
                    setState(() => _createError = null);
                    _maybeCreateNew();
                  },
                ),
              ),
            );
          }
          return const Scaffold(
            key: Key('my-note-creating'),
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return NoteEditorPage(
          key: ValueKey('web-editor-${widget.noteId}'),
          noteId: widget.noteId,
          workspacePath: AccountService.myNotesPath,
          backLabelKey: 'backToMyNotes',
          contentJobsForTesting: scope.contentJobsAccess,
        );
      }(),
    };
  }
}

class _GroupNameDialog extends StatefulWidget {
  const _GroupNameDialog({
    required this.titleKey,
    required this.inputKey,
    required this.confirmKey,
    required this.onSubmit,
    this.initialValue = '',
  });

  final String titleKey;
  final Key inputKey;
  final Key confirmKey;
  final String initialValue;
  final Future<void> Function(String name) onSubmit;

  @override
  State<_GroupNameDialog> createState() => _GroupNameDialogState();
}

class _GroupNameDialogState extends State<_GroupNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.tr(widget.titleKey)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: widget.inputKey,
            controller: _controller,
            autofocus: true,
            decoration: InputDecoration(hintText: context.tr('groupNameHint')),
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: context.colors.danger)),
          ],
        ],
      ),
      actions: [
        AppButton.subtle(
          label: context.tr('cancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        AppButton.primary(
          key: widget.confirmKey,
          label: context.tr('save'),
          onPressed: _busy
              ? null
              : () async {
                  final name = _controller.text.trim();
                  if (name.isEmpty) return;
                  setState(() {
                    _busy = true;
                    _error = null;
                  });
                  try {
                    await widget.onSubmit(name);
                    if (context.mounted) Navigator.of(context).pop();
                  } on MyNotesError catch (e) {
                    if (mounted) {
                      setState(
                        () => _error = e.message ?? context.tr('cloudFailed'),
                      );
                    }
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
        ),
      ],
    );
  }
}

class _RowGroupTagsDialog extends StatefulWidget {
  const _RowGroupTagsDialog({
    required this.service,
    required this.note,
    required this.projects,
    required this.onSaved,
  });

  final MyNotesService service;
  final MyNoteSummary note;
  final List<CloudProject> projects;
  final VoidCallback onSaved;

  @override
  State<_RowGroupTagsDialog> createState() => _RowGroupTagsDialogState();
}

class _RowGroupTagsDialogState extends State<_RowGroupTagsDialog> {
  final TextEditingController _tagController = TextEditingController();
  late String? _selectedGroup = widget.note.projectIds.firstOrNull;
  late final List<String> _tags = List<String>.of(widget.note.tags);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _tagController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.tr('assignGroupAndTags')),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String?>(
              initialValue: widget.projects.any((p) => p.id == _selectedGroup)
                  ? _selectedGroup
                  : null,
              decoration: InputDecoration(labelText: context.tr('navGroups')),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(context.tr('noGroup')),
                ),
                for (final p in widget.projects)
                  DropdownMenuItem<String?>(value: p.id, child: Text(p.name)),
              ],
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _selectedGroup = v),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in _tags)
                  Chip(
                    label: Text(t),
                    onDeleted: _busy
                        ? null
                        : () => setState(() => _tags.remove(t)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _tagController,
                    decoration: InputDecoration(
                      hintText: context.tr('addTagHint'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AppButton.subtle(
                  label: '+',
                  onPressed: _busy
                      ? null
                      : () {
                          final clean = _tagController.text
                              .trim()
                              .toLowerCase();
                          if (clean.isEmpty || _tags.contains(clean)) return;
                          setState(() {
                            _tags.add(clean);
                            _tagController.clear();
                          });
                        },
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: context.colors.danger)),
            ],
          ],
        ),
      ),
      actions: [
        AppButton.subtle(
          label: context.tr('cancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        AppButton.primary(
          label: context.tr('save'),
          onPressed: _busy
              ? null
              : () async {
                  setState(() {
                    _busy = true;
                    _error = null;
                  });
                  try {
                    await widget.service.patchNoteMetadata(
                      widget.note.id,
                      tags: _tags,
                      ifMatchRevision: widget.note.revision ?? 1,
                    );
                    for (final old in widget.note.projectIds) {
                      if (old != _selectedGroup) {
                        await widget.service.removeNoteFromProject(
                          old,
                          widget.note.id,
                        );
                      }
                    }
                    if (_selectedGroup != null &&
                        !widget.note.projectIds.contains(_selectedGroup)) {
                      await widget.service.assignNoteToProject(
                        _selectedGroup!,
                        widget.note.id,
                      );
                    }
                    if (context.mounted) Navigator.of(context).pop();
                    widget.onSaved();
                  } on MyNotesError catch (e) {
                    if (mounted) setState(() => _error = e.message ?? '$e');
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
        ),
      ],
    );
  }
}

String _day(DateTime time) => time.toIso8601String().split('T').first;

String _formatStamp(DateTime value) {
  final local = value.toLocal();
  return '${_day(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

String _formatStampOrUnavailable(BuildContext context, DateTime? value) =>
    value == null ? context.tr('noteHistoryUnavailable') : _formatStamp(value);

String _formatPlatform(String platform) => switch (platform) {
  'linux' => 'Linux',
  'android' => 'Android',
  'macos' => 'macOS',
  'windows' => 'Windows',
  'ios' => 'iOS',
  'web' => 'Web',
  _ => platform,
};

IconData _platformIcon(String platform) => switch (platform) {
  'web' => Icons.language_rounded,
  'android' || 'ios' => Icons.smartphone_rounded,
  'linux' || 'macos' || 'windows' => Icons.computer_rounded,
  _ => Icons.devices_other_rounded,
};

String? _activityActor(NoteActivity? activity) {
  if (activity == null) return null;
  if (activity.actorName?.trim().isNotEmpty == true) {
    return activity.actorName!.trim();
  }
  if (activity.actorId?.trim().isNotEmpty == true) {
    return activity.actorId!.trim();
  }
  return null;
}
