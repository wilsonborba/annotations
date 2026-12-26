import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/landing_settings.dart';
import '../../../domain/services/task_card_service.dart';
import 'controls.dart';
import 'scope.dart';
import 'task_card_view.dart';
import 'theme.dart';
import 'tokens.dart';

/// Saves [changes] (`title`, `description`, `due_date`, `status`) of the
/// task [taskId] and returns the saved task; throws when it is not saved.
typedef UpdateOwnerTask =
    Future<TaskSummary> Function(String taskId, Map<String, Object?> changes);

/// Deletes the task; throws when deletion fails.
typedef DeleteOwnerTask = Future<void> Function();

/// Opens the task of a card (annotations#88): its title, status, due date
/// and description. With [update] the owner can edit it and change its
/// status; with [onDelete] the owner can confirm permanent deletion.
/// Returns the saved task when it changed, else null.
Future<TaskSummary?> showTaskDialog(
  BuildContext context, {
  required TaskSummary task,
  UpdateOwnerTask? update,
  DeleteOwnerTask? onDelete,
}) => showDialog<TaskSummary>(
  context: context,
  builder: (_) => _TaskDialog(task: task, update: update, onDelete: onDelete),
);

class _TaskDialog extends StatefulWidget {
  const _TaskDialog({required this.task, required this.update, this.onDelete});

  final TaskSummary task;
  final UpdateOwnerTask? update;
  final DeleteOwnerTask? onDelete;

  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late TaskSummary _task = widget.task;
  TaskSummary? _saved;
  bool _editing = false;
  bool _saving = false;
  bool _deleting = false;
  String? _errorKey;
  late final _title = TextEditingController();
  late final _description = TextEditingController();
  late final _dueDate = TextEditingController();
  TaskStatus _status = TaskStatus.open;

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

  bool get _canSave =>
      !_busy &&
      _title.text.trim().isNotEmpty &&
      _validDate(_dueDate.text.trim());

  void _edit() => setState(() {
    _title.text = _task.title;
    _description.text = _task.description ?? '';
    _dueDate.text = _task.dueDate ?? '';
    _status = _task.status;
    _errorKey = null;
    _editing = true;
  });

  /// Only the changed fields go to the API.
  Map<String, Object?> get _changes {
    final title = _title.text.trim();
    final description = _description.text.trim();
    final due = _dueDate.text.trim();
    return {
      if (title != _task.title) 'title': title,
      if (description != (_task.description ?? '').trim())
        'description': description.isEmpty ? null : description,
      if (due != (_task.dueDate ?? '').trim())
        'due_date': due.isEmpty ? null : due,
      if (_status != _task.status) 'status': _status.apiValue,
    };
  }

  Future<void> _save(Map<String, Object?> changes) async {
    final update = widget.update;
    if (update == null) return;
    if (changes.isEmpty) {
      setState(() => _editing = false);
      return;
    }
    setState(() {
      _saving = true;
      _errorKey = null;
    });
    try {
      final saved = await update(_task.taskId, changes);
      if (!mounted) return;
      setState(() {
        _task = saved;
        _saved = saved;
        _editing = false;
      });
    } on Object {
      if (mounted) setState(() => _errorKey = 'taskSaveFailed');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmDelete() async {
    final onDelete = widget.onDelete;
    if (onDelete == null || _busy) return;
    final confirmed = await showAppDialog<bool>(
      context,
      (context) => AppDialog(
        key: const Key('task-dialog-delete-confirm-dialog'),
        title: context.tr('taskDeleteConfirmTitle'),
        content: Text(context.tr('taskDeleteConfirmBody')),
        actions: [
          AppButton(
            key: const Key('task-dialog-delete-cancel'),
            label: context.tr('cancel'),
            onPressed: () => Navigator.pop(context, false),
          ),
          AppButton.danger(
            key: const Key('task-dialog-delete-confirm'),
            label: context.tr('taskDelete'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _deleting = true;
      _errorKey = null;
    });
    try {
      await onDelete();
      if (!mounted) return;
      Navigator.of(context).pop();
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
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final update = widget.update;
    return AlertDialog(
      key: const Key('task-dialog'),
      insetPadding: narrow
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Text(
        _editing ? context.tr('taskEdit') : _task.title,
        key: const Key('task-dialog-title'),
      ),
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
              if (_editing) ..._fields(context) else ..._details(context),
              if (_errorKey != null) ...[
                const SizedBox(height: 12),
                Text(
                  context.tr(_errorKey!),
                  key: const Key('task-dialog-error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: _editing
          ? [
              TextButton(
                key: const Key('task-dialog-cancel'),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _editing = false;
                        _errorKey = null;
                      }),
                child: Text(context.tr('cancel')),
              ),
              FilledButton(
                key: const Key('task-dialog-save'),
                onPressed: _canSave ? () => _save(_changes) : null,
                child: Text(context.tr('save')),
              ),
            ]
          : [
              TextButton(
                key: const Key('task-dialog-open-in-tasks'),
                onPressed: _busy
                    ? null
                    : () => launchUrl(
                        LandingSettings.tasksUri(taskId: _task.taskId),
                        mode: LaunchMode.externalApplication,
                      ),
                child: Text(context.tr('tasksOpenExternal')),
              ),
              if (widget.onDelete != null)
                TextButton(
                  key: const Key('task-dialog-delete'),
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: _busy ? null : _confirmDelete,
                  child: Text(context.tr('taskDelete')),
                ),
              if (update != null) ...[
                TextButton(
                  key: const Key('task-dialog-edit'),
                  onPressed: _busy ? null : _edit,
                  child: Text(context.tr('edit')),
                ),
                TextButton(
                  key: const Key('task-dialog-status'),
                  onPressed: _busy
                      ? null
                      : () => _save({
                          'status': _task.completed ? 'open' : 'completed',
                        }),
                  child: Text(
                    context.tr(
                      _task.completed ? 'taskMarkToDo' : 'taskMarkDone',
                    ),
                  ),
                ),
              ],
              FilledButton(
                key: const Key('task-dialog-close'),
                onPressed: _busy
                    ? null
                    : () => Navigator.of(context).pop(_saved),
                child: Text(context.tr('close')),
              ),
            ],
    );
  }

  List<Widget> _details(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final c = context.colors;
    final style = taskStatusStyle(c, _task.status);
    final description = (_task.description ?? '').trim();
    final due = (_task.dueDate ?? '').trim();
    return [
      Wrap(
        key: const Key('task-dialog-status-label'),
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: style.bg,
              borderRadius: BorderRadius.circular(appRadius),
              border: Border.all(color: style.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(style.icon, size: 16, color: style.fg),
                const SizedBox(width: 6),
                Text(
                  context.tr(style.labelKey),
                  style: text.bodyMedium?.copyWith(
                    color: style.fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (due.isNotEmpty)
            Text('${context.tr('taskDue')}: $due', style: text.bodyMedium),
        ],
      ),
      const SizedBox(height: 16),
      SelectableText(
        description.isEmpty ? context.tr('taskNoDescription') : description,
        key: const Key('task-dialog-description'),
        style: description.isEmpty
            ? text.bodyMedium?.copyWith(color: colors.outline)
            : text.bodyMedium,
      ),
    ];
  }

  List<Widget> _fields(BuildContext context) {
    final c = context.colors;
    return [
      TextField(
        key: const Key('task-dialog-title-field'),
        controller: _title,
        enabled: !_busy,
        maxLength: 255,
        decoration: InputDecoration(labelText: context.tr('noteTitle')),
        onChanged: (_) => setState(() {}),
      ),
      TextField(
        key: const Key('task-dialog-description-field'),
        controller: _description,
        enabled: !_busy,
        maxLength: 10000,
        maxLines: 3,
        decoration: InputDecoration(
          labelText: context.tr('taskCreateDescription'),
        ),
      ),
      TextField(
        key: const Key('task-dialog-due-field'),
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
      Text(
        context.tr('taskCreateStatus'),
        style: Theme.of(context).textTheme.labelMedium,
      ),
      const SizedBox(height: 8),
      Wrap(
        key: const Key('task-dialog-status-field'),
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final status in TaskStatus.values)
            () {
              final selected = _status == status;
              final style = taskStatusStyle(c, status);
              return ChoiceChip(
                key: Key('task-dialog-status-${status.apiValue}'),
                selected: selected,
                showCheckmark: false,
                avatar: Icon(
                  style.icon,
                  size: 16,
                  color: selected ? c.onSelection : style.fg,
                ),
                label: Text(context.tr(style.labelKey)),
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
    ];
  }
}
