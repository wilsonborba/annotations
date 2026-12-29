import 'package:flutter/material.dart';

import '../../../../domain/models/note_document.dart';
import '../../../../domain/services/draw_tools.dart';
import '../../../../domain/services/note_history.dart' show NotesEditor;
import '../../../../domain/services/note_text_selection.dart';
import '../../components/controls.dart';
import '../../components/draw_controls.dart';
import '../../components/icons.dart';
import '../../components/paper_controls.dart';
import '../../components/scope.dart';
import '../../components/standalone_table_editor.dart';
import '../../components/text_tools.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../handlers/attachment_handler.dart';
import '../../handlers/draw_handler.dart';
import '../../handlers/paper_handler.dart';
import '../../handlers/point_edit_handler.dart';
import '../../handlers/selection_handler.dart';
import '../../handlers/text_handler.dart';
import 'attachment_layer.dart';
import 'point_edit_layer.dart';
import 'selection_layer.dart';
import '../voice_note.dart';

/// Full-screen options page for narrow mobile screens so the writing,
/// drawing and attachment canvas stays uncluttered.
class MobilePaperOptionsPage extends StatelessWidget {
  const MobilePaperOptionsPage({
    super.key,
    required this.paper,
    required this.draw,
    required this.text,
    required this.points,
    required this.selection,
    required this.attachments,
    required this.typedOnly,
    this.allowHandwriting = true,
    required this.focusMode,
    required this.onToggleFocus,
    this.roomActions,
    this.onAddReport,
    this.onAddTaskCard,
    this.onExtractAiTasks,
    this.onCreateReport,
    this.autoSyncAvailable = false,
    this.autoSyncEnabled = false,
    this.onAutoSyncChanged,
  });

  final PaperHandler paper;
  final DrawHandler draw;
  final TextHandler text;
  final PointEditHandler points;
  final SelectionHandler? selection;
  final AttachmentHandler? attachments;
  final bool typedOnly;
  final bool allowHandwriting;
  final bool focusMode;
  final VoidCallback onToggleFocus;
  final Widget? roomActions;
  final VoidCallback? onAddReport;
  final VoidCallback? onAddTaskCard;
  final Future<void> Function(BuildContext context, String text)?
  onExtractAiTasks;
  final VoidCallback? onCreateReport;
  final bool autoSyncAvailable;
  final bool autoSyncEnabled;
  final ValueChanged<bool>? onAutoSyncChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final preferences = AppScope.of(context).preferences;
    return Scaffold(
      key: const Key('mobile-options-page'),
      appBar: AppBar(
        title: Text(context.tr('toolbarAndPageOptions')),
        leading: IconButton(
          key: const Key('mobile-options-close'),
          tooltip: context.tr('close'),
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([
            paper,
            paper.view,
            paper.preview,
            paper.selection,
            draw,
            text,
            points,
            preferences,
            ?selection,
          ]),
          builder: (context, _) => ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (roomActions != null) ...[
                roomActions!,
                const SizedBox(height: 16),
              ],
              if (!typedOnly && (allowHandwriting || paper.hasHistory)) ...[
                _SectionCard(
                  // Without handwriting this card holds only Undo and Redo.
                  title: context.tr(allowHandwriting ? 'editMode' : 'edit'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (allowHandwriting)
                        ModeSwitch(
                          mode: draw.mode,
                          onChanged: draw.setMode,
                          axis: Axis.horizontal,
                        ),
                      if (paper.hasHistory) ...[
                        if (allowHandwriting) const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            AppButton(
                              key: const Key('mobile-opt-undo'),
                              label: context.tr('undo'),
                              icon: AppIcons.undo,
                              onPressed: paper.canUndo
                                  ? () {
                                      text.end();
                                      paper.undo();
                                    }
                                  : null,
                            ),
                            AppButton(
                              key: const Key('mobile-opt-redo'),
                              label: context.tr('redo'),
                              icon: AppIcons.redo,
                              onPressed: paper.canRedo
                                  ? () {
                                      text.end();
                                      paper.redo();
                                    }
                                  : null,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (!typedOnly && allowHandwriting && draw.isDrawMode) ...[
                _SectionCard(
                  title: context.tr('drawTools'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final tool in DrawTool.values)
                            draw.tools.active == tool
                                ? AppButton.primary(
                                    key: Key('mobile-opt-tool-${tool.name}'),
                                    label: drawToolLabel(context, tool),
                                    icon: drawToolIcon(tool),
                                    onPressed: () => draw.selectTool(tool),
                                  )
                                : AppButton(
                                    key: Key('mobile-opt-tool-${tool.name}'),
                                    label: drawToolLabel(context, tool),
                                    icon: drawToolIcon(tool),
                                    onPressed: () => draw.selectTool(tool),
                                  ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (draw.tools.active == DrawTool.eraser)
                        EraserSettingsPanel(
                          eraser: draw.tools.eraser,
                          dangerous: draw.dangerous,
                          warning: draw.dangerWarning,
                          instant: draw.paper.session is! NotesEditor,
                          settings: draw.settings,
                          onMode: (mode) => draw.setEraser(mode: mode),
                          onRadius: (radius, done) =>
                              draw.setEraser(radius: radius, done: done),
                          onDangerous: draw.setDangerous,
                          onCloseWarning: draw.closeDangerWarning,
                        )
                      else if (draw.tools.active != DrawTool.select)
                        ToolSettingsPanel(
                          tool: draw.tools.active,
                          style: draw.style,
                          selection: draw.editsSelection,
                          showsTipAngle: draw.showsTipAngle,
                          maxWidth: draw.maxWidth,
                          shape: draw.tools.active == DrawTool.shapes
                              ? draw.previewShape
                              : null,
                          onShape:
                              draw.tools.active == DrawTool.shapes &&
                                  !draw.editsSelection
                              ? draw.selectShape
                              : null,
                          onChange: (change, done) =>
                              draw.change(change, done: done),
                          onEditAsPath:
                              draw.tools.active == DrawTool.shapes &&
                                  draw.pathTarget != null
                              ? draw.editAsPath
                              : null,
                          onApplyStyle:
                              draw.tools.active.pen != null &&
                                  draw.selectedStrokeIds.isNotEmpty
                              ? () => draw.applyPenStyle(draw.tools.active)
                              : null,
                          settings: draw.settings,
                        ),
                      if (points.active) ...[
                        const SizedBox(height: 12),
                        PointEditPanel(
                          points: points,
                          axis: Axis.horizontal,
                          bare: true,
                        ),
                      ] else if (points.selectedTarget case final id?) ...[
                        const SizedBox(height: 12),
                        AppButton(
                          label: context.tr('editPoints'),
                          icon: AppIcons.path,
                          onPressed: () {
                            points.start(id);
                            Navigator.of(context).pop();
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (text.controller case final controller?) ...[
                _SectionCard(
                  title: context.tr('textTools'),
                  child: ListenableBuilder(
                    listenable: controller,
                    builder: (context, _) => TextTools(
                      format: text.format,
                      baseSize: paper.textStyle.fontSize ?? 16,
                      settings: paper.settings,
                      onToggle: text.toggle,
                      onSize: text.size,
                      onColor: text.color,
                      axis: Axis.horizontal,
                      bare: true,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (!typedOnly && selection != null) ...[
                _SectionCard(
                  title: context.tr('selectTool'),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (selection!.selection.isNotEmpty) ...[
                        ...selectionActions(context, selection!),
                        if (onExtractAiTasks != null)
                          if (extractSelectedTextCards(
                                paper.document,
                                selection!.selection.ids,
                              )
                              case final selectedText?)
                            AppButton(
                              key: const Key('mobile-opt-ai-tasks'),
                              icon: AppIcons.checkmarkCircle,
                              label: context.tr('tasksAiGenerateAction'),
                              onPressed: () {
                                Navigator.of(context).pop();
                                onExtractAiTasks!(context, selectedText);
                              },
                            ),
                        if (attachments != null &&
                            selection!.sizeTarget != null &&
                            attachments!.cardKind(selection!.sizeTarget!) !=
                                null)
                          CardMenu(
                            attachments: attachments!,
                            id: selection!.sizeTarget!,
                          ),
                      ] else ...[
                        AppButton(
                          key: const Key('mobile-opt-paste'),
                          label: context.tr('selectionPaste'),
                          onPressed: () {
                            Navigator.of(context).pop();
                            selection!.paste();
                          },
                        ),
                        AppButton(
                          key: const Key('mobile-opt-select-all'),
                          label: context.tr('selectionSelectAll'),
                          onPressed: () {
                            Navigator.of(context).pop();
                            selection!.selectAll();
                          },
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (attachments case final files?) ...[
                _SectionCard(
                  title: context.tr('addMenu'),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      AppButton(
                        key: const Key('mobile-opt-add-file'),
                        label: context.tr('addFile'),
                        icon: AppIcons.upload,
                        onPressed: () {
                          Navigator.of(context).pop();
                          files.pick();
                        },
                      ),
                      if (paper.hasHistory && paper.editingEnabled)
                        AppButton(
                          key: const Key('mobile-opt-add-voice'),
                          icon: AppIcons.microphone,
                          label: context.tr('recordVoiceNote'),
                          onPressed: () async {
                            await recordVoiceNote(context, files);
                            if (context.mounted) Navigator.of(context).pop();
                          },
                        ),
                      AppButton(
                        key: const Key('mobile-opt-add-link'),
                        label: context.tr('addLink'),
                        icon: AppIcons.link,
                        onPressed: () async {
                          final url = await askLink(context);
                          if (url != null) {
                            final added = await files.addLink(url);
                            if (!context.mounted) return;
                            if (added) {
                              Navigator.of(context).pop();
                            } else {
                              showAppToast(context, context.tr('spaceLimit'));
                            }
                          }
                        },
                      ),
                      if (onAddReport != null)
                        AppButton(
                          label: context.tr('reportsAddReport'),
                          icon: AppIcons.paper,
                          onPressed: () {
                            Navigator.of(context).pop();
                            onAddReport!();
                          },
                        ),
                      if (onAddTaskCard != null)
                        AppButton(
                          label: context.tr('taskAddToNote'),
                          icon: AppIcons.checkmarkCircle,
                          onPressed: () {
                            Navigator.of(context).pop();
                            onAddTaskCard!();
                          },
                        ),
                      if (paper.editingEnabled &&
                          paper.hasHistory &&
                          paper.document is OriginalDocument)
                        AppButton(
                          key: const Key('mobile-opt-insert-table'),
                          label: context.tr('tableInsert'),
                          icon: AppIcons.table,
                          onPressed: () {
                            Navigator.of(context).pop();
                            editStandaloneTable(context, paper);
                          },
                        ),
                      if (onCreateReport != null)
                        AppButton(
                          label: context.tr('reportsCreateFromTable'),
                          icon: AppIcons.table,
                          onPressed: () {
                            Navigator.of(context).pop();
                            onCreateReport!();
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
              ],
              _SectionCard(
                title: context.tr('paper'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    PaperBackgroundPanel(
                      guides: paper.guides,
                      settings: paper.settings,
                      onPick: paper.pickPattern,
                      onPreview: paper.previewGuides,
                      onCommit: paper.setGuides,
                      pageMode: paper.pageMode,
                      onPageMode: paper.setPageMode,
                    ),
                    const Divider(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          context.tr('zoomLevel'),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        ZoomControls(
                          zoom: paper.view.value?.zoom ?? 1,
                          onZoomIn: paper.canZoomIn && !paper.locked
                              ? paper.zoomIn
                              : null,
                          onZoomOut: paper.canZoomOut && !paper.locked
                              ? paper.zoomOut
                              : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        context.tr(paper.locked ? 'unlockView' : 'lockView'),
                      ),
                      value: paper.locked,
                      onChanged: (v) => paper.locked = v,
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr('fingerNavigation')),
                      value: preferences.fingerNavigation,
                      onChanged: (on) {
                        paper.fingerNavigation = on;
                        preferences.setFingerNavigation(on);
                      },
                    ),
                    if (allowHandwriting)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(context.tr('fingerDrawing')),
                        value: preferences.fingerDrawing,
                        onChanged: preferences.setFingerDrawing,
                      ),
                    if (autoSyncAvailable && onAutoSyncChanged != null)
                      _AutoSyncOptionSwitch(
                        initialValue: autoSyncEnabled,
                        onChanged: onAutoSyncChanged!,
                      ),
                    const SizedBox(height: 8),
                    AppButton(
                      key: const Key('mobile-opt-focus'),
                      label: context.tr(focusMode ? 'exitFocus' : 'focus'),
                      icon: AppIcons.expand,
                      onPressed: () {
                        onToggleFocus();
                        Navigator.of(context).pop();
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text('', style: TextStyle(color: c.textSecondary, fontSize: 1)),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _AutoSyncOptionSwitch extends StatefulWidget {
  const _AutoSyncOptionSwitch({
    required this.initialValue,
    required this.onChanged,
  });

  final bool initialValue;
  final ValueChanged<bool> onChanged;

  @override
  State<_AutoSyncOptionSwitch> createState() => _AutoSyncOptionSwitchState();
}

class _AutoSyncOptionSwitchState extends State<_AutoSyncOptionSwitch> {
  late bool _value = widget.initialValue;

  @override
  void didUpdateWidget(_AutoSyncOptionSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue) {
      _value = widget.initialValue;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SwitchListTile(
      key: const Key('mobile-opt-auto-sync'),
      contentPadding: EdgeInsets.zero,
      title: Text(context.tr('autoSync')),
      subtitle: Text(
        context.tr('autoSyncSubtitle'),
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: c.textSecondary),
      ),
      value: _value,
      onChanged: (next) {
        setState(() => _value = next);
        widget.onChanged(next);
      },
    );
  }
}
