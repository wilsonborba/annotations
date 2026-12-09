import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../domain/services/task_card_service.dart';
import 'scope.dart';

/// Saves [changes] (`title`, `description`, `due_date`, `status`) of the
/// task [taskId] and returns the saved task; throws when it is not saved.
typedef UpdateOwnerTask =
    Future<TaskSummary> Function(String taskId, Map<String, Object?> changes);

/// Opens the task of a card (annotations#88): its title, status, due date
/// and description. With [update] the owner can edit it and change its
/// status; without it the dialog only reads. Returns the saved task when it
/// changed, else null.
Future<TaskSummary?> showTaskDialog(
  BuildContext context, {
  required TaskSummary task,
  UpdateOwnerTask? update,
}) => showDialog<TaskSummary>(
  context: context,
  builder: (_) => _TaskDialog(task: task, update: update),
);

class _TaskDialog extends StatefulWidget {
  const _TaskDialog({required this.task, required this.update});

  final TaskSummary task;
  final UpdateOwnerTask? update;

  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late TaskSummary _task = widget.task;
  TaskSummary? _saved;
  bool _editing = false;
  bool _saving = false;
  bool _failed = false;
  late final _title = TextEditingController();
  late final _description = TextEditingController();
  late final _dueDate = TextEditingController();
  bool _completed = false;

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

  bool get _canSave =>
      !_saving &&
      _title.text.trim().isNotEmpty &&
      _validDate(_dueDate.text.trim());

  void _edit() => setState(() {
    _title.text = _task.title;
    _description.text = _task.description ?? '';
    _dueDate.text = _task.dueDate ?? '';
    _completed = _task.completed;
    _failed = false;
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
      if (_completed != _task.completed)
        'status': _completed ? 'completed' : 'open',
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
      _failed = false;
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
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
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
              if (_failed) ...[
                const SizedBox(height: 12),
                Text(
                  context.tr('taskSaveFailed'),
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
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        _editing = false;
                        _failed = false;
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
              if (update != null) ...[
                TextButton(
                  key: const Key('task-dialog-edit'),
                  onPressed: _saving ? null : _edit,
                  child: Text(context.tr('edit')),
                ),
                TextButton(
                  key: const Key('task-dialog-status'),
                  onPressed: _saving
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
                onPressed: () => Navigator.of(context).pop(_saved),
                child: Text(context.tr('close')),
              ),
            ],
    );
  }

  List<Widget> _details(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final description = (_task.description ?? '').trim();
    final due = (_task.dueDate ?? '').trim();
    return [
      Row(
        key: const Key('task-dialog-status-label'),
        children: [
          Icon(
            _task.completed
                ? Icons.check_circle_outline
                : Icons.radio_button_unchecked,
            size: 18,
            color: _task.completed ? colors.primary : colors.outline,
          ),
          const SizedBox(width: 8),
          Text(
            context.tr(_task.completed ? 'taskCompleted' : 'taskOpen'),
            style: text.bodyMedium,
          ),
          if (due.isNotEmpty) ...[
            const SizedBox(width: 16),
            Text('${context.tr('taskDue')}: $due', style: text.bodyMedium),
          ],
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

  List<Widget> _fields(BuildContext context) => [
    TextField(
      key: const Key('task-dialog-title-field'),
      controller: _title,
      enabled: !_saving,
      maxLength: 255,
      decoration: InputDecoration(labelText: context.tr('noteTitle')),
      onChanged: (_) => setState(() {}),
    ),
    TextField(
      key: const Key('task-dialog-description-field'),
      controller: _description,
      enabled: !_saving,
      maxLength: 10000,
      maxLines: 3,
      decoration: InputDecoration(
        labelText: context.tr('taskCreateDescription'),
      ),
    ),
    TextField(
      key: const Key('task-dialog-due-field'),
      controller: _dueDate,
      enabled: !_saving,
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
    DropdownButtonFormField<bool>(
      key: const Key('task-dialog-status-field'),
      isExpanded: true,
      initialValue: _completed,
      decoration: InputDecoration(labelText: context.tr('taskCreateStatus')),
      items: [
        DropdownMenuItem(value: false, child: Text(context.tr('taskOpen'))),
        DropdownMenuItem(value: true, child: Text(context.tr('taskCompleted'))),
      ],
      onChanged: _saving
          ? null
          : (value) => setState(() => _completed = value ?? false),
    ),
  ];
}
