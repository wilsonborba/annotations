import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/landing_settings.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/browser_session_client.dart';
import '../../../../domain/services/account_service.dart';
import '../../../../domain/services/installed_account.dart';
import '../../../../domain/services/task_card_service.dart';
import '../../components/account_menu.dart';
import '../../components/ai_task_extract_dialog.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/task_card_view.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';

/// Opens [TasksWorkspacePage] in picker mode and returns the selected task
/// when the user chooses `Add to note`, or null on cancel / scope change.
Future<TaskSummary?> showTasksWorkspaceScreen(
  BuildContext context, {
  required TaskCardService service,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) {
  if (isOwnerScopeCurrent?.call() == false) return Future.value(null);
  return Navigator.of(context).push<TaskSummary?>(
    MaterialPageRoute(
      builder: (_) => TasksWorkspacePage(
        service: service,
        pickerMode: true,
        isOwnerScopeCurrent: isOwnerScopeCurrent,
        ownerScopeRevision: ownerScopeRevision,
        expectedOwnerScopeRevision: expectedOwnerScopeRevision,
      ),
    ),
  );
}

/// Full-screen Tasks workspace supporting standalone management (`/v1/tasks` on
/// Linux/Android, `/v1/tasks` on Web) and picker mode from the note editor.
class TasksWorkspacePage extends StatefulWidget {
  const TasksWorkspacePage({
    super.key,
    this.service,
    this.pickerMode = false,
    this.isOwnerScopeCurrent,
    this.ownerScopeRevision,
    this.expectedOwnerScopeRevision,
    this.onBack,
  });

  final TaskCardService? service;
  final bool pickerMode;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;
  final VoidCallback? onBack;

  @override
  State<TasksWorkspacePage> createState() => _TasksWorkspacePageState();
}

class _TasksWorkspacePageState extends State<TasksWorkspacePage> {
  static const int _pageSize = 20;
  static const double _splitBreakpoint = 900.0;

  final TextEditingController _search = TextEditingController();
  Timer? _searchDebounce;

  TaskCardService? _resolvedService;
  InstalledAccount? _installed;
  AccountService? _browserAccount;
  bool _signedOut = false;

  TaskStatus? _statusFilter;
  String _appliedQuery = '';

  final List<String?> _cursorHistory = [null];
  int _pageIndex = 0;
  String? _nextCursor;

  List<TaskSummary> _tasks = const [];
  bool _loading = true;
  Object? _loadError;
  int _loadGeneration = 0;

  TaskSummary? _selected;
  bool _creating = false;

  bool get _scopeCurrent => widget.isOwnerScopeCurrent?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(_onScopeRevisionChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.service != null) {
      if (!identical(_resolvedService, widget.service)) {
        _resolvedService = widget.service;
        _signedOut = false;
        _reloadFromFirstPage();
      }
      return;
    }
    final scope = AppScope.of(context);
    final installed = scope.installed;
    final browserAccount = installed == null ? scope.account : null;
    if (!identical(_installed, installed)) {
      _installed?.removeListener(_onAuthChanged);
      _installed = installed;
      _installed?.addListener(_onAuthChanged);
    }
    if (!identical(_browserAccount, browserAccount)) {
      _browserAccount?.removeListener(_onAuthChanged);
      _browserAccount = browserAccount;
      _browserAccount?.addListener(_onAuthChanged);
    }
    _bindScopeService(scope);
  }

  void _bindScopeService(AppScope scope) {
    final base = scope.service.api.base;
    if (_installed != null) {
      final installed = _installed!;
      if (!installed.signedIn) {
        setState(() {
          _resolvedService = null;
          _signedOut = true;
          _loading = false;
          _tasks = const [];
        });
        return;
      }
      _resolvedService = TaskCardService(
        ApiAdapter(
          client: SessionClient(installed, installed.client),
          base: base,
        ),
      );
      _signedOut = false;
      _reloadFromFirstPage();
      return;
    }
    if (_browserAccount != null) {
      final account = _browserAccount!;
      if (!account.signedIn) {
        setState(() {
          _resolvedService = null;
          _signedOut = true;
          _loading = false;
          _tasks = const [];
        });
        return;
      }
      _resolvedService = TaskCardService(
        ApiAdapter(
          client: BrowserSessionClient(
            account,
            scope.myNotes?.client ?? account.httpClient,
          ),
          base: base,
        ),
      );
      _signedOut = false;
      _reloadFromFirstPage();
      return;
    }
    setState(() {
      _resolvedService = null;
      _signedOut = true;
      _loading = false;
    });
  }

  void _onAuthChanged() {
    if (!mounted || widget.service != null) return;
    _bindScopeService(AppScope.of(context));
  }

  void _onScopeRevisionChanged() {
    if (widget.ownerScopeRevision?.value == widget.expectedOwnerScopeRevision &&
        _scopeCurrent) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.pickerMode) Navigator.of(context).pop(null);
    });
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(_onScopeRevisionChanged);
    _installed?.removeListener(_onAuthChanged);
    _browserAccount?.removeListener(_onAuthChanged);
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _reloadFromFirstPage() {
    _cursorHistory
      ..clear()
      ..add(null);
    _pageIndex = 0;
    _nextCursor = null;
    unawaited(_loadCurrentPage());
  }

  Future<void> _loadCurrentPage() async {
    final service = _resolvedService;
    if (service == null || !_scopeCurrent) return;
    final gen = ++_loadGeneration;
    final cursor = _cursorHistory[_pageIndex];
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final page = await service.listOwnTaskPage(
        cursor: cursor,
        limit: _pageSize,
        query: _appliedQuery.isEmpty ? null : _appliedQuery,
        status: _statusFilter,
      );
      if (!mounted || gen != _loadGeneration || !_scopeCurrent) return;
      setState(() {
        _tasks = page.items;
        _nextCursor = page.nextCursor;
        _loading = false;
        if (_selected != null) {
          final match = page.items
              .where((t) => t.taskId == _selected!.taskId)
              .firstOrNull;
          _selected =
              match ?? (page.items.isNotEmpty ? page.items.first : null);
        } else if (!_creating && page.items.isNotEmpty) {
          _selected = page.items.first;
        }
      });
    } catch (error) {
      if (!mounted || gen != _loadGeneration) return;
      setState(() {
        _loading = false;
        _loadError = error;
      });
    }
  }

  void _onSearchChanged(String raw) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final trimmed = raw.trim();
      if (trimmed == _appliedQuery) return;
      _appliedQuery = trimmed;
      _reloadFromFirstPage();
    });
    setState(() {});
  }

  void _submitSearch(String raw) {
    _searchDebounce?.cancel();
    _appliedQuery = raw.trim();
    _reloadFromFirstPage();
  }

  void _setStatusFilter(TaskStatus? next) {
    if (_statusFilter == next) return;
    _statusFilter = next;
    _reloadFromFirstPage();
  }

  void _clearFilters() {
    _searchDebounce?.cancel();
    _search.clear();
    _appliedQuery = '';
    _statusFilter = null;
    _reloadFromFirstPage();
  }

  void _goToPreviousPage() {
    if (_pageIndex <= 0 || _loading) return;
    setState(() => _pageIndex--);
    unawaited(_loadCurrentPage());
  }

  void _goToNextPage() {
    final next = _nextCursor;
    if (next == null || next.isEmpty || _loading) return;
    if (_cursorHistory.length <= _pageIndex + 1) {
      _cursorHistory.add(next);
    } else {
      _cursorHistory[_pageIndex + 1] = next;
    }
    setState(() => _pageIndex++);
    unawaited(_loadCurrentPage());
  }

  void _handleBack() {
    if (widget.onBack != null) {
      widget.onBack!();
      return;
    }
    if (widget.pickerMode) {
      Navigator.of(context).pop(null);
      return;
    }
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      if (router.canPop()) {
        router.pop();
      } else {
        final scope = AppScope.of(context);
        router.go(
          scope.installed != null ? '/v1/write' : AccountService.myNotesPath,
        );
      }
      return;
    }
    Navigator.of(context).maybePop();
  }

  Future<void> _openAiDrafts() async {
    final service = _resolvedService;
    if (service == null) return;
    final applied = await showDialog<bool>(
      context: context,
      builder: (_) => _AiTaskDraftsDialog(service: service),
    );
    if (applied == true && mounted) {
      _reloadFromFirstPage();
    }
  }

  Future<void> _openCreate(bool splitLayout) async {
    if (splitLayout) {
      setState(() {
        _creating = true;
        _selected = null;
      });
      return;
    }
    await _openMobileEditorModal(creating: true, task: null);
  }

  Future<void> _openTask(TaskSummary task, bool splitLayout) async {
    if (splitLayout) {
      setState(() {
        _creating = false;
        _selected = task;
      });
      return;
    }
    await _openMobileEditorModal(creating: false, task: task);
  }

  Future<void> _openMobileEditorModal({
    required bool creating,
    required TaskSummary? task,
  }) async {
    final service = _resolvedService;
    if (service == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom + 20,
        ),
        child: SingleChildScrollView(
          child: _TaskInspectorForm(
            key: const Key('tasks-mobile-editor'),
            service: service,
            creating: creating,
            task: task,
            pickerMode: widget.pickerMode,
            onCancel: () => Navigator.of(sheetContext).pop(),
            onSaved: (saved, wasNew) {
              if (!mounted) return;
              _applySavedTask(saved, wasNew: wasNew);
              Navigator.of(sheetContext).pop();
            },
            onDeleted: (deletedId) {
              if (!mounted) return;
              _applyDeletedTask(deletedId);
              Navigator.of(sheetContext).pop();
            },
            onSelectForNote: widget.pickerMode
                ? (picked) {
                    Navigator.of(sheetContext).pop();
                    if (mounted && _scopeCurrent) {
                      Navigator.of(context).pop(picked);
                    }
                  }
                : null,
          ),
        ),
      ),
    );
  }

  void _applySavedTask(TaskSummary saved, {required bool wasNew}) {
    setState(() {
      _creating = false;
      _selected = saved;
      final matchesFilter =
          (_statusFilter == null || saved.status == _statusFilter) &&
          (_appliedQuery.isEmpty ||
              saved.title.toLowerCase().contains(_appliedQuery.toLowerCase()) ||
              (saved.description ?? '').toLowerCase().contains(
                _appliedQuery.toLowerCase(),
              ));
      if (wasNew) {
        if (matchesFilter && _pageIndex == 0) {
          _tasks = [saved, ..._tasks.where((t) => t.taskId != saved.taskId)];
        }
      } else {
        if (matchesFilter) {
          _tasks = [
            for (final t in _tasks)
              if (t.taskId == saved.taskId) saved else t,
          ];
        } else {
          _tasks = _tasks.where((t) => t.taskId != saved.taskId).toList();
        }
      }
    });
  }

  void _applyDeletedTask(String taskId) {
    setState(() {
      _tasks = _tasks.where((t) => t.taskId != taskId).toList();
      if (_selected?.taskId == taskId) {
        _selected = _tasks.isNotEmpty ? _tasks.first : null;
      }
    });
    if (_tasks.isEmpty && _pageIndex > 0) {
      _pageIndex--;
      unawaited(_loadCurrentPage());
    }
  }

  Future<void> _quickUpdateStatus(TaskSummary task, TaskStatus status) async {
    final service = _resolvedService;
    if (service == null || task.status == status) return;
    try {
      final saved = await service.updateTask(task.taskId, {
        'status': status.apiValue,
      });
      if (!mounted) return;
      _applySavedTask(saved, wasNew: false);
    } on Object {
      if (!mounted) return;
      showAppToast(
        context,
        context.tr('taskSaveFailed'),
        tone: AppToastTone.danger,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      key: const Key('tasks-workspace-page'),
      backgroundColor: c.page,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final splitLayout = width >= _splitBreakpoint;
            final horizontalPad = width >= 720 ? 32.0 : 16.0;
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1320),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontalPad,
                    vertical: 20,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(context, c, text, splitLayout, width < 520),
                      const SizedBox(height: 16),
                      if (_signedOut)
                        Expanded(child: _buildSignedOut(context, c, text))
                      else ...[
                        _buildFilterBar(context, c, width),
                        const SizedBox(height: 16),
                        Expanded(
                          child: splitLayout
                              ? Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      flex: 3,
                                      child: _buildListPane(
                                        context,
                                        c,
                                        text,
                                        splitLayout,
                                      ),
                                    ),
                                    const SizedBox(width: 20),
                                    Expanded(
                                      flex: 2,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minWidth: 360,
                                        ),
                                        child: _buildInspectorPane(
                                          context,
                                          c,
                                          text,
                                        ),
                                      ),
                                    ),
                                  ],
                                )
                              : _buildListPane(context, c, text, splitLayout),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppColors c,
    TextTheme text,
    bool splitLayout,
    bool compact,
  ) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIconButton.navigation(
              key: const Key('tasks-back'),
              icon: AppIcons.chevronLeft,
              label: context.tr('back'),
              onPressed: _handleBack,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.tr('tasksTitle'),
                    style: (compact ? text.titleLarge : text.headlineSmall)
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (!compact)
                    Text(
                      context.tr('tasksSubtitle'),
                      style: text.bodySmall?.copyWith(color: c.textSecondary),
                    ),
                ],
              ),
            ),
          ],
        ),
        if (!_signedOut)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              AppButton(
                key: const Key('tasks-ai-drafts-button'),
                label: context.tr('tasksAiDrafts'),
                icon: AppIcons.fileText,
                onPressed: _openAiDrafts,
              ),
              AppButton(
                key: const Key('tasks-open-external'),
                label: context.tr('tasksOpenExternal'),
                icon: AppIcons.openIn,
                onPressed: () => launchUrl(
                  LandingSettings.tasksUri(),
                  mode: LaunchMode.externalApplication,
                ),
              ),
              AppButton.primary(
                key: const Key('tasks-new-button'),
                label: context.tr('taskCreateTitle'),
                icon: AppIcons.add,
                onPressed: () => _openCreate(splitLayout),
              ),
            ],
          ),
      ],
    );
  }

  Widget _buildSignedOut(BuildContext context, AppColors c, TextTheme text) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(appPanelRadius),
          border: Border.all(color: c.border),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.checklist, size: 32, color: c.accent),
            const SizedBox(height: 12),
            Text(
              context.tr('tasksSignInRequired'),
              style: text.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            AppButton.primary(
              key: const Key('tasks-sign-in'),
              label: context.tr('signIn'),
              onPressed: () {
                if (_installed != null) {
                  context.go('/v1/sign-in');
                } else {
                  signInOrOpen(context, returnTo: '/v1/tasks');
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterBar(BuildContext context, AppColors c, double width) {
    final searchField = TextField(
      key: const Key('tasks-search-input'),
      controller: _search,
      textInputAction: TextInputAction.search,
      onChanged: _onSearchChanged,
      onSubmitted: _submitSearch,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: c.surface,
        hintText: context.tr('tasksSearchHint'),
        prefixIcon: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 10),
          child: AppIcon(AppIcons.search, size: 16),
        ),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 36,
        ),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                key: const Key('tasks-search-clear'),
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  _search.clear();
                  _submitSearch('');
                },
              ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(appRadius),
          borderSide: BorderSide(color: c.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(appRadius),
          borderSide: BorderSide(color: c.border),
        ),
      ),
    );

    final chips = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _StatusFilterChip(
            key: const Key('tasks-filter-all'),
            label: context.tr('tasksAllStatuses'),
            selected: _statusFilter == null,
            onTap: () => _setStatusFilter(null),
          ),
          for (final status in TaskStatus.values) ...[
            const SizedBox(width: 8),
            _StatusFilterChip(
              key: Key('tasks-filter-${status.apiValue}'),
              label: context.tr(_workspaceStatusLabelKey(status)),
              selected: _statusFilter == status,
              onTap: () => _setStatusFilter(status),
            ),
          ],
        ],
      ),
    );

    if (width >= 960) {
      return Row(
        children: [
          SizedBox(width: 320, child: searchField),
          const SizedBox(width: 16),
          Expanded(child: chips),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [searchField, const SizedBox(height: 10), chips],
    );
  }

  static String _workspaceStatusLabelKey(TaskStatus status) => switch (status) {
    TaskStatus.idea => 'taskStatusIdea',
    TaskStatus.open => 'taskStatusOpen',
    TaskStatus.inProgress => 'taskInProgress',
    TaskStatus.completed => 'taskCompleted',
    TaskStatus.cancelled => 'taskCancelled',
  };

  Widget _buildListPane(
    BuildContext context,
    AppColors c,
    TextTheme text,
    bool splitLayout,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _loadError != null
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(context.tr('error'), style: text.titleMedium),
                          const SizedBox(height: 12),
                          AppButton(
                            key: const Key('tasks-retry'),
                            label: context.tr('retry'),
                            onPressed: _loadCurrentPage,
                          ),
                        ],
                      ),
                    ),
                  )
                : _tasks.isEmpty
                ? Center(
                    key: const Key('tasks-empty-state'),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.checklist,
                            size: 32,
                            color: c.iconSecondary,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            context.tr('tasksEmpty'),
                            style: text.titleSmall,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            context.tr('tasksEmptySub'),
                            style: text.bodySmall?.copyWith(
                              color: c.textSecondary,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          if (_appliedQuery.isNotEmpty ||
                              _statusFilter != null) ...[
                            const SizedBox(height: 14),
                            AppButton(
                              key: const Key('tasks-clear-filters'),
                              label: context.tr('tasksClearFilters'),
                              onPressed: _clearFilters,
                            ),
                          ],
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.all(8),
                    itemCount: _tasks.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: c.border),
                    itemBuilder: (context, index) {
                      final task = _tasks[index];
                      final selected =
                          splitLayout &&
                          !_creating &&
                          _selected?.taskId == task.taskId;
                      return _TaskListRow(
                        key: Key('tasks-row-${task.taskId}'),
                        task: task,
                        selected: selected,
                        pickerMode: widget.pickerMode,
                        compact: !splitLayout,
                        onTap: () => _openTask(task, splitLayout),
                        onQuickStatus: (status) =>
                            _quickUpdateStatus(task, status),
                        onSelectForNote: widget.pickerMode
                            ? () {
                                if (_scopeCurrent) {
                                  Navigator.of(context).pop(task);
                                }
                              }
                            : null,
                      );
                    },
                  ),
          ),
          _buildPaginationBar(context, c, text),
        ],
      ),
    );
  }

  Widget _buildPaginationBar(
    BuildContext context,
    AppColors c,
    TextTheme text,
  ) {
    final hasPrev = _pageIndex > 0 && !_loading;
    final hasNext = _nextCursor != null && _nextCursor!.isNotEmpty && !_loading;
    return Container(
      key: const Key('tasks-pagination-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          AppButton(
            key: const Key('tasks-page-prev'),
            label: context.tr('tasksPrevious'),
            icon: AppIcons.chevronLeft,
            onPressed: hasPrev ? _goToPreviousPage : null,
          ),
          Text(
            context.tr('tasksPageLabel', {'page': '${_pageIndex + 1}'}),
            key: const Key('tasks-page-indicator'),
            style: text.labelLarge?.copyWith(color: c.textSecondary),
          ),
          AppButton(
            key: const Key('tasks-page-next'),
            label: context.tr('tasksNext'),
            trailingIcon: AppIcons.chevronRight,
            onPressed: hasNext ? _goToNextPage : null,
          ),
        ],
      ),
    );
  }

  Widget _buildInspectorPane(
    BuildContext context,
    AppColors c,
    TextTheme text,
  ) {
    final service = _resolvedService;
    return Container(
      key: const Key('tasks-inspector-pane'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: service == null || (!_creating && _selected == null)
          ? Center(
              child: Text(
                context.tr('tasksEmptySub'),
                style: text.bodyMedium?.copyWith(color: c.textSecondary),
                textAlign: TextAlign.center,
              ),
            )
          : SingleChildScrollView(
              child: _TaskInspectorForm(
                key: ValueKey(
                  _creating ? 'new-task' : 'edit-${_selected!.taskId}',
                ),
                service: service,
                creating: _creating,
                task: _selected,
                pickerMode: widget.pickerMode,
                onCancel: _creating
                    ? () => setState(() {
                        _creating = false;
                        _selected = _tasks.isNotEmpty ? _tasks.first : null;
                      })
                    : null,
                onSaved: (saved, wasNew) =>
                    _applySavedTask(saved, wasNew: wasNew),
                onDeleted: _applyDeletedTask,
                onSelectForNote: widget.pickerMode
                    ? (picked) {
                        if (_scopeCurrent) Navigator.of(context).pop(picked);
                      }
                    : null,
              ),
            ),
    );
  }
}

class _StatusFilterChip extends StatelessWidget {
  const _StatusFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.selection : c.surface,
      borderRadius: BorderRadius.circular(appRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(appRadius),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: selected ? c.selectionOutline : c.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? c.onSelection : c.text,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}

class _TaskListRow extends StatelessWidget {
  const _TaskListRow({
    super.key,
    required this.task,
    required this.selected,
    required this.pickerMode,
    required this.compact,
    required this.onTap,
    required this.onQuickStatus,
    this.onSelectForNote,
  });

  final TaskSummary task;
  final bool selected;
  final bool pickerMode;
  final bool compact;
  final VoidCallback onTap;
  final ValueChanged<TaskStatus> onQuickStatus;
  final VoidCallback? onSelectForNote;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final style = taskStatusStyle(c, task.status);
    final statusLabel = context.tr(
      _TasksWorkspacePageState._workspaceStatusLabelKey(task.status),
    );
    final desc = (task.description ?? '').trim();
    final due = (task.dueDate ?? '').trim();
    return Material(
      color: selected ? c.subtle : Colors.transparent,
      borderRadius: BorderRadius.circular(appRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(appRadius),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: selected
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(appRadius),
                  border: Border.all(color: c.selectionOutline),
                )
              : null,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(style.icon, size: 20, color: style.fg),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.title,
                      style: text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (desc.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        desc,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall?.copyWith(color: c.textSecondary),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: style.bg,
                            borderRadius: BorderRadius.circular(appRadius),
                            border: Border.all(color: style.border),
                          ),
                          child: Text(
                            statusLabel,
                            style: text.labelSmall?.copyWith(
                              color: style.fg,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (due.isNotEmpty)
                          Text(
                            '${context.tr('taskDue')}: $due',
                            style: text.labelSmall?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    if (compact && pickerMode && onSelectForNote != null) ...[
                      const SizedBox(height: 10),
                      AppButton(
                        key: Key('tasks-select-${task.taskId}'),
                        label: context.tr('taskAddCard'),
                        onPressed: onSelectForNote,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  PopupMenuButton<TaskStatus>(
                    key: Key('tasks-quick-status-${task.taskId}'),
                    tooltip: context.tr('taskCreateStatus'),
                    icon: const Icon(Icons.more_horiz, size: 20),
                    onSelected: onQuickStatus,
                    itemBuilder: (context) => [
                      for (final s in TaskStatus.values)
                        PopupMenuItem(
                          value: s,
                          child: Text(
                            context.tr(
                              _TasksWorkspacePageState._workspaceStatusLabelKey(
                                s,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (!compact && pickerMode && onSelectForNote != null) ...[
                    const SizedBox(height: 4),
                    AppButton(
                      key: Key('tasks-select-${task.taskId}'),
                      label: context.tr('taskAddCard'),
                      onPressed: onSelectForNote,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskInspectorForm extends StatefulWidget {
  const _TaskInspectorForm({
    super.key,
    required this.service,
    required this.creating,
    required this.task,
    required this.pickerMode,
    this.onCancel,
    required this.onSaved,
    required this.onDeleted,
    this.onSelectForNote,
  });

  final TaskCardService service;
  final bool creating;
  final TaskSummary? task;
  final bool pickerMode;
  final VoidCallback? onCancel;
  final void Function(TaskSummary saved, bool wasNew) onSaved;
  final ValueChanged<String> onDeleted;
  final ValueChanged<TaskSummary>? onSelectForNote;

  @override
  State<_TaskInspectorForm> createState() => _TaskInspectorFormState();
}

class _TaskInspectorFormState extends State<_TaskInspectorForm> {
  late final TextEditingController _title = TextEditingController(
    text: widget.creating ? '' : (widget.task?.title ?? ''),
  );
  late final TextEditingController _description = TextEditingController(
    text: widget.creating ? '' : (widget.task?.description ?? ''),
  );
  late final TextEditingController _dueDate = TextEditingController(
    text: widget.creating ? '' : (widget.task?.dueDate ?? ''),
  );
  late TaskStatus _status = widget.creating
      ? TaskStatus.open
      : (widget.task?.status ?? TaskStatus.open);

  bool _saving = false;
  bool _deleting = false;
  String? _errorKey;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _dueDate.dispose();
    super.dispose();
  }

  static bool _validDate(String value) {
    if (value.isEmpty) return true;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
    final month = int.tryParse(value.substring(5, 7)) ?? 0;
    final day = int.tryParse(value.substring(8, 10)) ?? 0;
    return month >= 1 && month <= 12 && day >= 1 && day <= 31;
  }

  bool get _busy => _saving || _deleting;

  bool get _canSubmit =>
      !_busy &&
      _title.text.trim().isNotEmpty &&
      _validDate(_dueDate.text.trim());

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final title = _title.text.trim();
    final desc = _description.text.trim();
    final due = _dueDate.text.trim();
    setState(() {
      _saving = true;
      _errorKey = null;
    });
    try {
      if (widget.creating) {
        final created = await widget.service.createTask(
          title: title,
          description: desc.isEmpty ? null : desc,
          dueDate: due.isEmpty ? null : due,
          status: _status,
          isInstant: false,
        );
        if (!mounted) return;
        widget.onSaved(created, true);
        return;
      }
      final existing = widget.task!;
      final patch = <String, Object?>{
        if (title != existing.title) 'title': title,
        if (desc != (existing.description ?? '').trim())
          'description': desc.isEmpty ? null : desc,
        if (due != (existing.dueDate ?? '').trim())
          'due_date': due.isEmpty ? null : due,
        if (_status != existing.status) 'status': _status.apiValue,
      };
      final saved = patch.isEmpty
          ? existing
          : await widget.service.updateTask(existing.taskId, patch);
      if (!mounted) return;
      widget.onSaved(saved, false);
    } on Object {
      if (mounted) {
        setState(() => _errorKey = 'taskSaveFailed');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmDelete() async {
    final existing = widget.task;
    if (existing == null || _busy) return;
    final ok = await showAppDialog<bool>(
      context,
      (context) => AppDialog(
        key: const Key('tasks-delete-confirm-dialog'),
        title: context.tr('taskDeleteConfirmTitle'),
        content: Text(context.tr('taskDeleteConfirmBody')),
        actions: [
          AppButton(
            key: const Key('tasks-delete-cancel'),
            label: context.tr('cancel'),
            onPressed: () => Navigator.pop(context, false),
          ),
          AppButton.danger(
            key: const Key('tasks-delete-confirm'),
            label: context.tr('taskDelete'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _deleting = true;
      _errorKey = null;
    });
    try {
      await widget.service.deleteTask(existing.taskId);
      if (!mounted) return;
      widget.onDeleted(existing.taskId);
    } on Object {
      if (mounted) {
        setState(() {
          _deleting = false;
          _errorKey = 'taskDeleteFailed';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Column(
      key: const Key('tasks-editor-form'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.tr(widget.creating ? 'taskCreateTitle' : 'taskEdit'),
          style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 16),
        TextField(
          key: const Key('tasks-editor-title'),
          controller: _title,
          enabled: !_busy,
          maxLength: 255,
          decoration: InputDecoration(labelText: context.tr('noteTitle')),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('tasks-editor-description'),
          controller: _description,
          enabled: !_busy,
          maxLength: 10000,
          maxLines: 3,
          decoration: InputDecoration(
            labelText: context.tr('taskCreateDescription'),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('tasks-editor-due'),
          controller: _dueDate,
          enabled: !_busy,
          decoration: InputDecoration(
            labelText: context.tr('taskCreateDueDate'),
            hintText: 'YYYY-MM-DD',
            errorText: _validDate(_dueDate.text.trim())
                ? null
                : context.tr('taskCreateInvalidDueDate'),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 12),
        Text(context.tr('taskCreateStatus'), style: text.labelMedium),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final status in TaskStatus.values)
              () {
                final selected = _status == status;
                final style = taskStatusStyle(c, status);
                return ChoiceChip(
                  key: Key('tasks-editor-status-${status.apiValue}'),
                  selected: selected,
                  showCheckmark: false,
                  avatar: Icon(
                    style.icon,
                    size: 16,
                    color: selected ? c.onSelection : style.fg,
                  ),
                  label: Text(
                    context.tr(
                      _TasksWorkspacePageState._workspaceStatusLabelKey(status),
                    ),
                  ),
                  selectedColor: c.selection,
                  labelStyle: TextStyle(
                    color: selected ? c.onSelection : c.text,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                  side: BorderSide(
                    color: selected ? c.selectionOutline : c.border,
                  ),
                  onSelected: _busy
                      ? null
                      : (_) => setState(() => _status = status),
                );
              }(),
          ],
        ),
        if (_errorKey != null) ...[
          const SizedBox(height: 12),
          Text(
            context.tr(_errorKey!),
            key: const Key('tasks-editor-error'),
            style: TextStyle(color: c.danger),
          ),
        ],
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.end,
          children: [
            if (!widget.creating && widget.task != null)
              AppButton.danger(
                key: const Key('tasks-editor-delete'),
                label: context.tr('taskDelete'),
                onPressed: _busy ? null : _confirmDelete,
              ),
            if (widget.onCancel != null)
              AppButton(
                key: const Key('tasks-editor-cancel'),
                label: context.tr('cancel'),
                onPressed: _busy ? null : widget.onCancel,
              ),
            if (!widget.creating &&
                widget.pickerMode &&
                widget.task != null &&
                widget.onSelectForNote != null)
              AppButton(
                key: const Key('tasks-editor-add-to-note'),
                label: context.tr('taskAddCard'),
                onPressed: _busy
                    ? null
                    : () => widget.onSelectForNote!(widget.task!),
              ),
            AppButton.primary(
              key: const Key('tasks-editor-submit'),
              label: context.tr(
                widget.creating ? 'taskCreateActionSubmit' : 'save',
              ),
              onPressed: _canSubmit ? _submit : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// Review and create synchronized `tasks_api` AI task drafts (`POST /tasks/ai-extract`,
/// `GET /tasks/drafts`, `POST /tasks/drafts/{id}/apply`, `POST /tasks/drafts/{id}/discard`).
class _AiTaskDraftsDialog extends StatefulWidget {
  const _AiTaskDraftsDialog({required this.service});

  final TaskCardService service;

  @override
  State<_AiTaskDraftsDialog> createState() => _AiTaskDraftsDialogState();
}

class _AiTaskDraftsDialogState extends State<_AiTaskDraftsDialog> {
  final TextEditingController _input = TextEditingController();
  List<AiTaskDraft> _drafts = const [];
  bool _loading = true;
  bool _busy = false;
  bool _extracting = false;
  bool _appliedAny = false;
  String? _errorKey;
  AiTaskExtractProgress? _progress;
  AiTaskExtractCancelToken? _cancelToken;
  Timer? _elapsedTimer;
  int _elapsedSeconds = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDrafts());
  }

  @override
  void dispose() {
    _cancelToken?.cancel();
    _elapsedTimer?.cancel();
    _input.dispose();
    super.dispose();
  }

  Future<void> _loadDrafts({bool showToast = false}) async {
    setState(() {
      _loading = true;
      _errorKey = null;
    });
    try {
      final drafts = await widget.service.listAiTaskDrafts(
        status: 'pending_review',
      );
      if (!mounted) return;
      setState(() {
        _drafts = drafts;
        _loading = false;
      });
      if (showToast) {
        showAppToast(context, context.tr('tasksAiDraftsRefreshed'));
      }
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorKey = 'tasksAiDraftFailed';
      });
    }
  }

  void _cancelExtract() {
    _cancelToken?.cancel();
    _elapsedTimer?.cancel();
    if (mounted) {
      setState(() {
        _busy = false;
        _extracting = false;
        _progress = null;
      });
    }
  }

  Future<void> _extractDraft() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    _cancelToken?.cancel();
    _elapsedTimer?.cancel();
    final token = AiTaskExtractCancelToken();
    _cancelToken = token;
    setState(() {
      _busy = true;
      _extracting = true;
      _errorKey = null;
      _elapsedSeconds = 0;
      _progress = const AiTaskExtractProgress(
        stage: 'safety_check',
        label: 'Checking request safety...',
      );
    });
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_extracting) return;
      setState(() => _elapsedSeconds += 1);
    });
    try {
      final created = await widget.service.extractAiTaskDraftStream(
        selectionText: text,
        cancelToken: token,
        onProgress: (progress) {
          if (!mounted || token.isCancelled) return;
          setState(() => _progress = progress);
        },
      );
      if (!mounted || token.isCancelled) return;
      _elapsedTimer?.cancel();
      _input.clear();
      setState(() {
        _drafts = [created, ..._drafts.where((d) => d.draftId != created.draftId)];
        _busy = false;
        _extracting = false;
        _progress = null;
      });
    } on AiTaskExtractCancelledException {
      _elapsedTimer?.cancel();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _extracting = false;
        _progress = null;
      });
    } on Object {
      _elapsedTimer?.cancel();
      if (!mounted || token.isCancelled) return;
      setState(() {
        _busy = false;
        _extracting = false;
        _progress = null;
        _errorKey = 'tasksAiDraftFailed';
      });
    }
  }

  Future<void> _applyDraft(AiTaskDraft draft) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    try {
      await widget.service.applyAiTaskDraft(draft.draftId);
      if (!mounted) return;
      _appliedAny = true;
      setState(() {
        _drafts = _drafts.where((d) => d.draftId != draft.draftId).toList();
        _busy = false;
      });
      showAppToast(context, context.tr('tasksAiDraftApplied'));
    } on Object {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorKey = 'tasksAiDraftFailed';
      });
    }
  }

  Future<void> _discardDraft(AiTaskDraft draft) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    try {
      await widget.service.discardAiTaskDraft(draft.draftId);
      if (!mounted) return;
      setState(() {
        _drafts = _drafts.where((d) => d.draftId != draft.draftId).toList();
        _busy = false;
      });
      showAppToast(context, context.tr('tasksAiDraftDiscarded'));
    } on Object {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorKey = 'tasksAiDraftFailed';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return AlertDialog(
      key: const Key('tasks-ai-drafts-dialog'),
      title: Row(
        children: [
          Expanded(child: Text(context.tr('tasksAiDrafts'))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: c.subtle,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: c.border),
            ),
            child: Text(
              context.tr('tasksAiOutputBadge'),
              style: text.labelSmall?.copyWith(color: c.textSecondary),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('tasks-ai-extract-input'),
                controller: _input,
                enabled: !_busy,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: context.tr('tasksAiExtractAction'),
                  hintText: context.tr('tasksAiExtractHint'),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    AppButton(
                      key: const Key('tasks-ai-drafts-refresh'),
                      label: context.tr('tasksAiDraftsRefresh'),
                      onPressed: !_busy && !_loading
                          ? () => _loadDrafts(showToast: true)
                          : null,
                    ),
                    AppButton.primary(
                      key: const Key('tasks-ai-extract-submit'),
                      label: context.tr('tasksAiExtractSubmit'),
                      onPressed: !_busy && _input.text.trim().isNotEmpty
                          ? _extractDraft
                          : null,
                    ),
                  ],
                ),
              ),
              if (_extracting)
                AiTaskExtractProgressCard(
                  key: const Key('tasks-ai-extract-progress'),
                  progress: _progress,
                  elapsedSeconds: _elapsedSeconds,
                  onCancel: _cancelExtract,
                ),
              if (_errorKey != null) ...[
                const SizedBox(height: 10),
                Text(
                  context.tr(_errorKey!),
                  key: const Key('tasks-ai-drafts-error'),
                  style: TextStyle(color: c.danger),
                ),
              ],
              const SizedBox(height: 16),
              Divider(height: 1, color: c.border),
              const SizedBox(height: 12),
              if (_loading)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (_drafts.isEmpty)
                Text(
                  context.tr('tasksAiDraftsEmpty'),
                  key: const Key('tasks-ai-drafts-empty'),
                  style: text.bodyMedium?.copyWith(color: c.textSecondary),
                )
              else
                for (final draft in _drafts)
                  Container(
                    key: Key('tasks-ai-draft-${draft.draftId}'),
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.subtle,
                      borderRadius: BorderRadius.circular(appRadius),
                      border: Border.all(color: c.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if ((draft.sourceExcerpt ?? '').trim().isNotEmpty) ...[
                          Text(
                            draft.sourceExcerpt!.trim(),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                        for (final item in draft.items)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.check_box_outline_blank,
                                  size: 16,
                                  color: c.iconSecondary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    item.suggestedDueDate != null
                                        ? '${item.title} (${item.suggestedDueDate})'
                                        : item.title,
                                    style: text.bodyMedium,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            AppButton.primary(
                              key: Key('tasks-ai-draft-apply-${draft.draftId}'),
                              label: context.tr('tasksAiDraftApply'),
                              onPressed: _busy ? null : () => _applyDraft(draft),
                            ),
                            AppButton(
                              key: Key(
                                'tasks-ai-draft-discard-${draft.draftId}',
                              ),
                              label: context.tr('tasksAiDraftDiscard'),
                              onPressed: _busy
                                  ? null
                                  : () => _discardDraft(draft),
                            ),
                            AppButton.subtle(
                              key: Key('tasks-ai-draft-open-${draft.draftId}'),
                              label: context.tr('tasksOpenExternal'),
                              onPressed: () => launchUrl(
                                LandingSettings.tasksUri(
                                  draftId: draft.draftId,
                                ),
                                mode: LaunchMode.externalApplication,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        AppButton(
          key: const Key('tasks-ai-drafts-close'),
          label: context.tr('close'),
          onPressed: () => Navigator.of(context).pop(_appliedAny),
        ),
      ],
    );
  }
}
