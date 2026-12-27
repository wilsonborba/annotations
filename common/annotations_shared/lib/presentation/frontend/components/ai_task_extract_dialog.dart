/// In-note AI task proposal extraction modal and Quill selection context menu
/// helper (`POST /tasks/ai-extract`, apply/discard synchronized with Tasks).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/landing_settings.dart';
import '../../../domain/services/note_text_selection.dart';
import '../../../domain/services/task_card_service.dart';
import 'controls.dart';
import 'scope.dart';
import 'tokens.dart';

/// Builds a Quill text-selection / right-click context menu that appends an
/// "AI Generate tasks" action alongside the standard Cut/Copy/Paste buttons.
Widget buildQuillAiTaskContextMenu(
  BuildContext context,
  QuillRawEditorState rawEditorState,
  QuillController controller,
  Future<void> Function(BuildContext context, String text)? onExtractAiTasks,
) {
  final items = List<ContextMenuButtonItem>.of(
    rawEditorState.contextMenuButtonItems,
  );
  if (onExtractAiTasks != null) {
    final candidate = extractQuillSelectionOrLine(
      controller.document.toPlainText(),
      controller.selection,
    );
    if (candidate != null && candidate.isNotEmpty) {
      items.add(
        ContextMenuButtonItem(
          label: context.tr('tasksAiGenerateAction'),
          onPressed: () {
            ContextMenuController.removeAny();
            unawaited(onExtractAiTasks(context, candidate));
          },
        ),
      );
    }
  }
  return AdaptiveTextSelectionToolbar.buttonItems(
    anchors: rawEditorState.contextMenuAnchors,
    buttonItems: items,
  );
}

/// Opens the in-note AI task generation modal, immediately calling
/// `POST /tasks/ai-extract` for [initialText] so the owner can review, select,
/// apply, or discard the proposed tasks without leaving the note.
Future<bool> showAiTaskExtractDialog(
  BuildContext context, {
  required TaskCardService service,
  required String initialText,
  String? sourceNoteId,
}) async {
  return await showAppDialog<bool>(
        context,
        (_) => AiTaskExtractDialog(
          service: service,
          initialText: initialText,
          sourceNoteId: sourceNoteId,
        ),
      ) ??
      false;
}

class AiTaskExtractDialog extends StatefulWidget {
  const AiTaskExtractDialog({
    super.key,
    required this.service,
    required this.initialText,
    this.sourceNoteId,
  });

  final TaskCardService service;
  final String initialText;
  final String? sourceNoteId;

  @override
  State<AiTaskExtractDialog> createState() => _AiTaskExtractDialogState();
}

class _AiTaskExtractDialogState extends State<AiTaskExtractDialog> {
  late final TextEditingController _input = TextEditingController(
    text: widget.initialText.trim(),
  );
  AiTaskDraft? _draft;
  Set<int> _selected = <int>{};
  bool _extracting = false;
  bool _busy = false;
  bool _applied = false;
  String? _errorKey;

  @override
  void initState() {
    super.initState();
    if (_input.text.trim().isNotEmpty) {
      unawaited(_runExtract());
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _runExtract() async {
    final text = _input.text.trim();
    if (text.isEmpty || _extracting || _busy) return;
    setState(() {
      _extracting = true;
      _errorKey = null;
      _draft = null;
      _selected = <int>{};
    });
    try {
      final created = await widget.service.extractAiTaskDraft(
        selectionText: text,
        sourceNoteId: widget.sourceNoteId,
      );
      if (!mounted) return;
      setState(() {
        _draft = created;
        _selected = {for (var i = 0; i < created.items.length; i++) i};
        _extracting = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _extracting = false;
        _errorKey = 'tasksAiDraftFailed';
      });
    }
  }

  Future<void> _applyDraft() async {
    final draft = _draft;
    if (draft == null || _busy || _selected.isEmpty) return;
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    try {
      final indices = _selected.toList()..sort();
      await widget.service.applyAiTaskDraft(
        draft.draftId,
        selectedIndices: indices.length == draft.items.length ? null : indices,
      );
      if (!mounted) return;
      _applied = true;
      showAppToast(context, context.tr('tasksAiDraftApplied'));
      Navigator.of(context).pop(true);
    } on Object {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorKey = 'tasksAiDraftFailed';
      });
    }
  }

  Future<void> _discardDraft() async {
    final draft = _draft;
    if (draft == null || _busy) return;
    setState(() {
      _busy = true;
      _errorKey = null;
    });
    try {
      await widget.service.discardAiTaskDraft(draft.draftId);
      if (!mounted) return;
      showAppToast(context, context.tr('tasksAiDraftDiscarded'));
      Navigator.of(context).pop(false);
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
    final draft = _draft;
    return AlertDialog(
      key: const Key('note-ai-task-extract-dialog'),
      title: Row(
        children: [
          Expanded(child: Text(context.tr('tasksAiGenerateAction'))),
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
                key: const Key('note-ai-task-source-input'),
                controller: _input,
                enabled: !_extracting && !_busy,
                minLines: 2,
                maxLines: 5,
                decoration: InputDecoration(
                  labelText: context.tr('tasksAiExtractAction'),
                  hintText: context.tr('tasksAiExtractHint'),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              if (_extracting)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text(
                          context.tr('tasksAiExtracting'),
                          key: const Key('note-ai-task-extracting'),
                          style: text.bodyMedium?.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (_errorKey != null) ...[
                Text(
                  context.tr(_errorKey!),
                  key: const Key('note-ai-task-error'),
                  style: TextStyle(color: c.danger),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: AppButton.primary(
                    key: const Key('note-ai-task-retry'),
                    label: context.tr('taskRetry'),
                    onPressed: !_extracting &&
                            !_busy &&
                            _input.text.trim().isNotEmpty
                        ? _runExtract
                        : null,
                  ),
                ),
              ],
              if (draft != null) ...[
                const SizedBox(height: 6),
                Divider(height: 1, color: c.border),
                const SizedBox(height: 10),
                Text(
                  context.tr('tasksAiReviewHint'),
                  style: text.labelLarge?.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < draft.items.length; i++)
                  CheckboxListTile(
                    key: Key('note-ai-task-item-$i'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _selected.contains(i),
                    onChanged: _busy
                        ? null
                        : (checked) {
                            setState(() {
                              if (checked == true) {
                                _selected.add(i);
                              } else {
                                _selected.remove(i);
                              }
                            });
                          },
                    title: Text(
                      draft.items[i].title,
                      style: text.bodyMedium,
                    ),
                    subtitle: _subtitleFor(draft.items[i], text, c),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    AppButton.primary(
                      key: const Key('note-ai-task-apply'),
                      label: context.tr('tasksAiDraftApply'),
                      onPressed:
                          !_busy && _selected.isNotEmpty ? _applyDraft : null,
                    ),
                    AppButton(
                      key: const Key('note-ai-task-discard'),
                      label: context.tr('tasksAiDraftDiscard'),
                      onPressed: _busy ? null : _discardDraft,
                    ),
                    AppButton.subtle(
                      key: const Key('note-ai-task-open-external'),
                      label: context.tr('tasksOpenExternal'),
                      onPressed: () => launchUrl(
                        LandingSettings.tasksUri(draftId: draft.draftId),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                  ],
                ),
              ] else if (!_extracting && _errorKey == null) ...[
                Align(
                  alignment: Alignment.centerRight,
                  child: AppButton.primary(
                    key: const Key('note-ai-task-submit'),
                    label: context.tr('tasksAiExtractSubmit'),
                    onPressed: !_busy && _input.text.trim().isNotEmpty
                        ? _runExtract
                        : null,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        AppButton.subtle(
          key: const Key('note-ai-task-close'),
          label: context.tr('close'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(_applied),
        ),
      ],
    );
  }

  Widget? _subtitleFor(
    AiTaskDraftItem item,
    TextTheme text,
    AppColors c,
  ) {
    final parts = <String>[
      if ((item.description ?? '').trim().isNotEmpty) item.description!.trim(),
      if ((item.suggestedStartDate ?? '').trim().isNotEmpty)
        item.suggestedStartDate!.trim(),
      if ((item.suggestedDueDate ?? '').trim().isNotEmpty)
        'Due ${item.suggestedDueDate!.trim()}',
    ];
    if (parts.isEmpty) return null;
    return Text(
      parts.join(' · '),
      style: text.bodySmall?.copyWith(color: c.textSecondary),
    );
  }
}
