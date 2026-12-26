import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../dal/remote/api_adapter.dart';
import '../../../domain/services/task_card_service.dart';
import 'scope.dart';
import 'task_card_view.dart';
import 'tokens.dart';

typedef CreateOwnerTask =
    Future<TaskSummary> Function({
      required String title,
      String? description,
      String? dueDate,
      required bool completed,
    });

typedef CreateOwnerTaskWithStatus =
    Future<TaskSummary> Function({
      required String title,
      String? description,
      String? dueDate,
      required TaskStatus status,
    });

/// Lets a note owner attach one of their existing tasks to the current note.
/// The caller loads tasks with its trusted session and owns persistence.
Future<TaskSummary?> showTaskCardPicker(
  BuildContext context, {
  required List<TaskSummary> tasks,
  String? nextCursor,
  CreateOwnerTask? createTask,
  CreateOwnerTaskWithStatus? createTaskWithStatus,
  Future<TaskSummaryPage> Function({String? cursor})? loadTaskPage,
  Future<TaskSummary?> Function()? onOpenFullScreen,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) async {
  if (isOwnerScopeCurrent?.call() == false) return null;
  return showDialog<TaskSummary>(
    context: context,
    builder: (dialogContext) => _TaskCardPickerDialog(
      tasks: tasks,
      nextCursor: nextCursor,
      createTask: createTask,
      createTaskWithStatus: createTaskWithStatus,
      loadTaskPage: loadTaskPage,
      onOpenFullScreen: onOpenFullScreen,
      isOwnerScopeCurrent: isOwnerScopeCurrent,
      ownerScopeRevision: ownerScopeRevision,
      expectedOwnerScopeRevision: expectedOwnerScopeRevision,
    ),
  );
}

class _TaskCardPickerDialog extends StatefulWidget {
  const _TaskCardPickerDialog({
    required this.tasks,
    required this.nextCursor,
    required this.createTask,
    this.createTaskWithStatus,
    required this.loadTaskPage,
    this.onOpenFullScreen,
    required this.isOwnerScopeCurrent,
    required this.ownerScopeRevision,
    required this.expectedOwnerScopeRevision,
  });

  final List<TaskSummary> tasks;
  final String? nextCursor;
  final CreateOwnerTask? createTask;
  final CreateOwnerTaskWithStatus? createTaskWithStatus;
  final Future<TaskSummaryPage> Function({String? cursor})? loadTaskPage;
  final Future<TaskSummary?> Function()? onOpenFullScreen;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;

  @override
  State<_TaskCardPickerDialog> createState() => _TaskCardPickerDialogState();
}

class _TaskCardPickerDialogState extends State<_TaskCardPickerDialog> {
  late List<TaskSummary> _tasks;
  String? _nextCursor;
  bool _loadingMore = false;
  int _pageGeneration = 0;

  bool get _scopeIsCurrent => widget.isOwnerScopeCurrent?.call() ?? true;

  Future<void> _createTask() async {
    final create = widget.createTask;
    final createWithStatus = widget.createTaskWithStatus;
    if ((create == null && createWithStatus == null) || !_scopeIsCurrent) {
      return;
    }
    final task = await showDialog<TaskSummary>(
      context: context,
      builder: (context) => _TaskCreateDialog(
        createTask: create,
        createTaskWithStatus: createWithStatus,
        loadTaskPage: widget.loadTaskPage,
        isOwnerScopeCurrent: widget.isOwnerScopeCurrent,
        ownerScopeRevision: widget.ownerScopeRevision,
        expectedOwnerScopeRevision: widget.expectedOwnerScopeRevision,
      ),
    );
    if (!mounted || !_scopeIsCurrent || task == null) return;
    Navigator.of(context).pop(task);
  }

  Future<void> _openFullScreen() async {
    final openFull = widget.onOpenFullScreen;
    if (openFull == null || !_scopeIsCurrent) return;
    final picked = await openFull();
    if (!mounted || !_scopeIsCurrent || picked == null) return;
    Navigator.of(context).pop(picked);
  }

  @override
  void initState() {
    super.initState();
    _tasks = List<TaskSummary>.of(widget.tasks);
    _nextCursor = widget.nextCursor;
    widget.ownerScopeRevision?.addListener(_scopeChanged);
  }

  String? _pageError;

  Future<void> _loadMore() async {
    final loadPage = widget.loadTaskPage;
    final cursor = _nextCursor;
    if (loadPage == null ||
        cursor == null ||
        _loadingMore ||
        !_scopeIsCurrent) {
      return;
    }
    final generation = ++_pageGeneration;
    setState(() {
      _loadingMore = true;
      _pageError = null;
    });
    try {
      final page = await loadPage(cursor: cursor);
      if (!mounted ||
          !_scopeIsCurrent ||
          generation != _pageGeneration ||
          cursor != _nextCursor) {
        return;
      }
      final known = _tasks.map((task) => task.taskId).toSet();
      setState(() {
        _tasks = [
          ..._tasks,
          for (final task in page.items)
            if (known.add(task.taskId)) task,
        ];
        _nextCursor = page.nextCursor;
      });
    } on Object {
      if (mounted && _scopeIsCurrent && generation == _pageGeneration) {
        setState(() => _pageError = context.tr('taskLoadMoreFailed'));
      }
    } finally {
      if (mounted && generation == _pageGeneration) {
        setState(() => _loadingMore = false);
      }
    }
  }

  void _scopeChanged() {
    if (widget.ownerScopeRevision?.value == widget.expectedOwnerScopeRevision &&
        _scopeIsCurrent) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(_scopeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return AlertDialog(
      insetPadding: narrow
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Text(context.tr('taskAddToNote')),
      content: SizedBox(
        width: math.min(
          420.0,
          math.max(240.0, MediaQuery.sizeOf(context).width - 80),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.onOpenFullScreen != null) ...[
              OutlinedButton.icon(
                key: const Key('task-picker-open-full'),
                onPressed: _scopeIsCurrent ? _openFullScreen : null,
                icon: const Icon(Icons.open_in_new, size: 18),
                label: Text(context.tr('taskOpenFullScreen')),
              ),
              const SizedBox(height: 8),
            ],
            if (_pageError != null)
              Text(_pageError!, key: const Key('task-load-more-error')),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: _tasks.isEmpty
                  ? Text(context.tr('taskPickerEmpty'))
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: _tasks.length,
                      itemBuilder: (context, index) {
                        final task = _tasks[index];
                        final style = taskStatusStyle(
                          context.colors,
                          task.status,
                        );
                        return ListTile(
                          key: Key('task-choice-${task.taskId}'),
                          leading: Icon(style.icon, size: 18, color: style.fg),
                          title: Text(task.title),
                          subtitle: Text(context.tr(style.labelKey)),
                          onTap: _scopeIsCurrent
                              ? () => Navigator.of(context).pop(task)
                              : null,
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (_nextCursor != null)
          TextButton(
            key: const Key('task-load-more'),
            onPressed: _loadingMore ? null : _loadMore,
            child: Text(
              _loadingMore
                  ? context.tr('taskLoadingMore')
                  : context.tr('taskLoadMore'),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.tr('cancel')),
        ),
        if (widget.createTask != null || widget.createTaskWithStatus != null)
          FilledButton.tonalIcon(
            key: const Key('task-create-open'),
            onPressed: _scopeIsCurrent ? _createTask : null,
            icon: const Icon(Icons.add),
            label: Text(context.tr('taskCreateAction')),
          ),
      ],
    );
  }
}

class _TaskCreateDialog extends StatefulWidget {
  const _TaskCreateDialog({
    required this.createTask,
    this.createTaskWithStatus,
    required this.loadTaskPage,
    required this.isOwnerScopeCurrent,
    required this.ownerScopeRevision,
    required this.expectedOwnerScopeRevision,
  });

  final CreateOwnerTask? createTask;
  final CreateOwnerTaskWithStatus? createTaskWithStatus;
  final Future<TaskSummaryPage> Function({String? cursor})? loadTaskPage;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;

  @override
  State<_TaskCreateDialog> createState() => _TaskCreateDialogState();
}

class _TaskCreateDialogState extends State<_TaskCreateDialog> {
  final _title = TextEditingController();
  final _description = TextEditingController();
  final _dueDate = TextEditingController();
  TaskStatus _status = TaskStatus.open;
  bool _saving = false;
  bool _uncertain = false;
  bool _checking = false;
  List<TaskSummary>? _checkedTasks;
  String? _checkedNextCursor;
  String? _error;
  bool _checkingMore = false;
  int _checkGeneration = 0;

  bool get _scopeIsCurrent => widget.isOwnerScopeCurrent?.call() ?? true;
  bool get _fieldsEnabled => !_saving && !_uncertain;
  bool get _canCreate =>
      _fieldsEnabled &&
      _scopeIsCurrent &&
      _title.text.trim().isNotEmpty &&
      _validDate(_dueDate.text.trim());
  bool get _canRetryCreate =>
      _uncertain &&
      _checkedTasks != null &&
      !_saving &&
      !_checking &&
      !_checkingMore &&
      _scopeIsCurrent &&
      _title.text.trim().isNotEmpty &&
      _validDate(_dueDate.text.trim());

  bool _validDate(String value) {
    if (value.isEmpty) return true;
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
    final month = int.tryParse(value.substring(5, 7)) ?? 0;
    final day = int.tryParse(value.substring(8, 10)) ?? 0;
    return month >= 1 && month <= 12 && day >= 1 && day <= 31;
  }

  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(_scopeChanged);
  }

  void _scopeChanged() {
    if (widget.ownerScopeRevision?.value == widget.expectedOwnerScopeRevision &&
        _scopeIsCurrent) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _create() async {
    if (!_canCreate && !_canRetryCreate) return;
    final title = _title.text.trim();
    final description = _description.text.trim();
    final dueDate = _dueDate.text.trim();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final created = widget.createTaskWithStatus != null
          ? await widget.createTaskWithStatus!(
              title: title,
              description: description.isEmpty ? null : description,
              dueDate: dueDate.isEmpty ? null : dueDate,
              status: _status,
            )
          : await widget.createTask!(
              title: title,
              description: description.isEmpty ? null : description,
              dueDate: dueDate.isEmpty ? null : dueDate,
              completed: _status == TaskStatus.completed,
            );
      if (!mounted || !_scopeIsCurrent) return;
      if (created.taskId.trim().isEmpty) {
        throw const FormatException('Task service returned no task ID.');
      }
      Navigator.of(context).pop(created);
    } on ApiError catch (error) {
      if (!mounted || !_scopeIsCurrent) return;
      final rejected = error.status == 400 || error.status == 422;
      setState(() {
        _error = rejected ? context.tr('taskCreateFailed') : null;
        // Task API validation errors happen before tasks_api creation. Transport,
        // service and other failures may have happened after the POST.
        _uncertain = !rejected;
        _checkedTasks = null;
        _checkedNextCursor = null;
      });
    } on Object {
      if (!mounted || !_scopeIsCurrent) return;
      setState(() {
        _error = null;
        _uncertain = true;
        _checkedTasks = null;
        _checkedNextCursor = null;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _checkTasks() async {
    final loadPage = widget.loadTaskPage;
    if (loadPage == null ||
        _checking ||
        _checkingMore ||
        _saving ||
        !_scopeIsCurrent) {
      return;
    }
    final generation = ++_checkGeneration;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final page = await loadPage();
      if (!mounted || !_scopeIsCurrent || generation != _checkGeneration) {
        return;
      }
      setState(() {
        _checkedTasks = page.items;
        _checkedNextCursor = page.nextCursor;
      });
    } on Object {
      if (!mounted || !_scopeIsCurrent) return;
      setState(() => _error = context.tr('taskCreateCheckFailed'));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _loadMoreCheckedTasks() async {
    final loadPage = widget.loadTaskPage;
    final cursor = _checkedNextCursor;
    if (loadPage == null ||
        cursor == null ||
        _checkingMore ||
        _saving ||
        !_scopeIsCurrent) {
      return;
    }
    final generation = ++_checkGeneration;
    setState(() {
      _checkingMore = true;
      _error = null;
    });
    try {
      final page = await loadPage(cursor: cursor);
      if (!mounted ||
          !_scopeIsCurrent ||
          generation != _checkGeneration ||
          cursor != _checkedNextCursor) {
        return;
      }
      final known = (_checkedTasks ?? const <TaskSummary>[])
          .map((task) => task.taskId)
          .toSet();
      setState(() {
        _checkedTasks = [
          ...?_checkedTasks,
          for (final task in page.items)
            if (known.add(task.taskId)) task,
        ];
        _checkedNextCursor = page.nextCursor;
      });
    } on Object {
      if (mounted && _scopeIsCurrent && generation == _checkGeneration) {
        setState(() => _error = context.tr('taskCreateCheckFailed'));
      }
    } finally {
      if (mounted && generation == _checkGeneration) {
        setState(() => _checkingMore = false);
      }
    }
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(_scopeChanged);
    _title.dispose();
    _description.dispose();
    _dueDate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return AlertDialog(
      insetPadding: narrow
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Text(context.tr('taskCreateTitle')),
      content: SizedBox(
        width: math.min(
          440.0,
          math.max(240.0, MediaQuery.sizeOf(context).width - 80),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('task-create-title'),
                controller: _title,
                enabled: _fieldsEnabled,
                maxLength: 255,
                decoration: InputDecoration(labelText: context.tr('noteTitle')),
                onChanged: (_) => setState(() {}),
              ),
              TextField(
                key: const Key('task-create-description'),
                controller: _description,
                enabled: _fieldsEnabled,
                maxLength: 10000,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: context.tr('taskCreateDescription'),
                ),
              ),
              TextField(
                key: const Key('task-create-due-date'),
                controller: _dueDate,
                enabled: _fieldsEnabled,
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
              DropdownButtonFormField<TaskStatus>(
                key: const Key('task-create-status'),
                isExpanded: true,
                initialValue: _status,
                decoration: InputDecoration(
                  labelText: context.tr('taskCreateStatus'),
                ),
                items: [
                  for (final status in TaskStatus.values)
                    DropdownMenuItem(
                      value: status,
                      child: Text(
                        context.tr(
                          taskStatusStyle(context.colors, status).labelKey,
                        ),
                      ),
                    ),
                ],
                onChanged: !_fieldsEnabled
                    ? null
                    : (value) =>
                          setState(() => _status = value ?? TaskStatus.open),
              ),
              if (_uncertain) ...[
                const SizedBox(height: 12),
                Text(
                  context.tr('taskCreateOutcomeUnknown'),
                  key: const Key('task-create-uncertain'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                if (_checkedTasks case final tasks?) ...[
                  const SizedBox(height: 12),
                  if (tasks.isEmpty)
                    Text(context.tr('taskPickerEmpty'))
                  else
                    SizedBox(
                      height: 220,
                      child: ListView.builder(
                        itemCount: tasks.length,
                        itemBuilder: (context, index) {
                          final task = tasks[index];
                          return ListTile(
                            key: Key('task-create-found-${task.taskId}'),
                            title: Text(task.title),
                            subtitle: Text(
                              task.dueDate == null || task.dueDate!.isEmpty
                                  ? context.tr(
                                      taskStatusStyle(
                                        context.colors,
                                        task.status,
                                      ).labelKey,
                                    )
                                  : '${context.tr('taskDue')}: ${task.dueDate}',
                            ),
                            onTap: _scopeIsCurrent && !_saving
                                ? () => Navigator.of(context).pop(task)
                                : null,
                          );
                        },
                      ),
                    ),
                ],
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  key: const Key('task-create-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('cancel')),
        ),
        if (_uncertain && _checkedTasks == null && widget.loadTaskPage != null)
          OutlinedButton(
            key: const Key('task-create-check-existing'),
            onPressed: _checking ? null : _checkTasks,
            child: Text(
              _checking
                  ? context.tr('taskCreateChecking')
                  : context.tr('taskCreateCheckExisting'),
            ),
          ),
        if (_uncertain && _checkedTasks != null)
          OutlinedButton(
            key: const Key('task-create-check-again'),
            onPressed: _checking || _checkingMore || _saving
                ? null
                : _checkTasks,
            child: Text(context.tr('taskCreateCheckExisting')),
          ),
        if (_uncertain && _checkedNextCursor != null)
          TextButton(
            key: const Key('task-create-load-more'),
            onPressed: _checkingMore || _saving ? null : _loadMoreCheckedTasks,
            child: Text(
              _checkingMore
                  ? context.tr('taskLoadingMore')
                  : context.tr('taskLoadMore'),
            ),
          ),
        if (_uncertain && _checkedTasks != null)
          FilledButton(
            key: const Key('task-create-confirm-retry'),
            onPressed: _canRetryCreate ? _create : null,
            child: Text(context.tr('taskCreateAgain')),
          ),
        if (!_uncertain)
          FilledButton(
            key: const Key('task-create-submit'),
            onPressed: _canCreate ? _create : null,
            child: Text(
              _saving
                  ? context.tr('taskCreateSaving')
                  : context.tr('taskCreateActionSubmit'),
            ),
          ),
      ],
    );
  }
}
