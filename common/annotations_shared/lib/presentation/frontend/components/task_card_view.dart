import 'package:flutter/material.dart';

import '../../../domain/services/task_card_service.dart';
import 'paper_control.dart';
import 'scope.dart';
import 'theme.dart';
import 'tokens.dart';

/// Visual styling metadata (icon, label key, and badge colors) for [status].
({IconData icon, String labelKey, Color bg, Color fg, Color border})
taskStatusStyle(AppColors c, TaskStatus status) {
  return switch (status) {
    TaskStatus.idea => (
      icon: Icons.lightbulb_outline,
      labelKey: 'taskStatusIdea',
      bg: c.isDark ? const Color(0xFF112638) : const Color(0xFFE0F2FE),
      fg: c.isDark ? const Color(0xFFBAE6FD) : const Color(0xFF0C4A6E),
      border: c.isDark ? const Color(0xFF1E4E6D) : const Color(0xFF7DD3FC),
    ),
    TaskStatus.open => (
      icon: Icons.radio_button_unchecked,
      labelKey: 'taskOpen',
      bg: c.subtle,
      fg: c.textSecondary,
      border: c.border,
    ),
    TaskStatus.inProgress => (
      icon: Icons.timelapse,
      labelKey: 'taskInProgress',
      bg: c.isDark ? const Color(0xFF231338) : const Color(0xFFF4EAFF),
      fg: c.isDark ? const Color(0xFFD58BFF) : c.accent,
      border: c.isDark ? const Color(0xFF5D2A9E) : const Color(0xFFD4AEFF),
    ),
    TaskStatus.completed => (
      icon: Icons.check_circle_outline,
      labelKey: 'taskCompleted',
      bg: c.isDark ? const Color(0xFF17290D) : const Color(0xFFEBF9DE),
      fg: c.isDark ? const Color(0xFF8DFF3E) : const Color(0xFF1E5C00),
      border: c.isDark ? const Color(0xFF3A6C17) : const Color(0xFF9ED876),
    ),
    TaskStatus.cancelled => (
      icon: Icons.cancel_outlined,
      labelKey: 'taskCancelled',
      bg: c.isDark ? const Color(0xFF34141B) : const Color(0xFFFFEBEE),
      fg: c.isDark ? const Color(0xFFFF7A93) : const Color(0xFFB00020),
      border: c.isDark ? const Color(0xFF7D2436) : const Color(0xFFF5B7C1),
    ),
  };
}

/// Shows authorized live or saved task details without copying them into the note.
/// Text wraps at the card width, so a narrow card grows downward. The status
/// is a label; [onOpen] adds the Open button (annotations#88). A press on a
/// button never selects or moves the card on the page.
class TaskCardView extends StatelessWidget {
  const TaskCardView({
    super.key,
    required this.task,
    this.loading = false,
    this.restricted = false,
    this.unavailable = false,
    this.onRetry,
    this.onOpen,
  });

  final TaskSummary? task;
  final bool loading;
  final bool restricted;
  final bool unavailable;
  final VoidCallback? onRetry;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final content = restricted || unavailable
        ? _placeholder(context)
        : loading && task == null
        ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
        : task == null
        ? _placeholder(context)
        : _task(context, task!);
    return Material(
      color: colors.surface,
      child: Container(
        constraints: const BoxConstraints(minHeight: 112),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).dividerColor),
          borderRadius: BorderRadius.circular(8),
        ),
        child: content,
      ),
    );
  }

  Widget _task(BuildContext context, TaskSummary task) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Icon(Icons.checklist, size: 18, color: colors.primary),
            Text(
              task.title,
              softWrap: true,
              style: Theme.of(
                context,
              ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        if (task.dueDate != null && task.dueDate!.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '${context.tr('taskDue')}: ${task.dueDate}',
              softWrap: true,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        if (task.description != null && task.description!.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              task.description!,
              softWrap: true,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              // A status pill, not a button.
              () {
                final c = context.colors;
                final style = taskStatusStyle(c, task.status);
                return Container(
                  key: const Key('task-card-status'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: style.bg,
                    borderRadius: BorderRadius.circular(appRadius),
                    border: Border.all(color: style.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(style.icon, size: 15, color: style.fg),
                      const SizedBox(width: 6),
                      Text(
                        context.tr(style.labelKey),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: style.fg,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                );
              }(),
              if (onOpen != null)
                PaperControl(
                  child: OutlinedButton.icon(
                    key: const Key('task-card-open'),
                    onPressed: onOpen,
                    icon: const Icon(Icons.open_in_full, size: 16),
                    label: Text(context.tr('cardOpen')),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _placeholder(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          restricted ? Icons.lock_outline : Icons.checklist,
          size: 20,
          color: Theme.of(context).hintColor,
        ),
        const SizedBox(height: 6),
        Text(
          context.tr(
            restricted
                ? 'taskRestricted'
                : unavailable
                ? 'taskUnavailable'
                : 'taskLoading',
          ),
          textAlign: TextAlign.center,
          softWrap: true,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (onRetry != null && !restricted)
          PaperControl(
            child: TextButton(
              key: const Key('task-retry'),
              onPressed: onRetry,
              child: Text(context.tr('taskRetry')),
            ),
          ),
      ],
    ),
  );
}
