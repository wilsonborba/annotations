import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../../../../core/platform_profile.dart';
import '../../../../domain/services/object_selection.dart' show SelectionTool;
import '../../../../domain/services/draw_tools.dart' show DrawTool;
import '../../../../domain/services/paper_page.dart' show PaperPageMode;
import '../../components/task_dialog.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/paper_controls.dart';
import '../../components/save_state.dart';
import '../../components/scope.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../../../domain/models/toolbar_placement.dart';
import '../../../../domain/services/reports_embed_source.dart';
import '../../../../domain/services/quiz_card_service.dart';
import '../../../../domain/services/task_card_service.dart';
import '../../../../dal/local/dropped_files.dart';
import '../../../../dal/local/web_paste_listener.dart';
import '../../handlers/attachment_handler.dart';
import '../../handlers/draw_handler.dart';
import '../../handlers/paper_handler.dart';
import '../../handlers/point_edit_handler.dart';
import '../../handlers/selection_handler.dart';
import '../../handlers/text_handler.dart';
import 'attachment_layer.dart';
import 'draw_toolbar.dart';
import 'eraser_layer.dart';
import 'mobile_paper_options_page.dart';
import 'paper_canvas.dart';
import 'paper_toolbar.dart';
import 'point_edit_layer.dart';
import 'selection_layer.dart';
import 'text_block_editor.dart';
import 'note_embedded_cards_layer.dart';

/// The writing surface of one note: the paper canvas with its status panel
/// (save state, paper background and zoom). The same screen serves phones
/// and desktops: a screen size changes only the view (B1.1).
///
/// Type mode (annotations#27): a click on the page opens or starts a text
/// block through the [TextHandler]; while a block is open, its text tools
/// show at the top, where the toolbar starts (B7 rule 1).
///
/// Type and Draw (annotations#28): editing starts in Type mode and the
/// mode switch stays visible at the top center. Draw mode shows the pens
/// and the shapes next to it; Type mode shows the text tools there while a
/// block is open. This is the temporary place until the toolbar
/// (annotations#31) takes these controls.
///
/// The toolbar (annotations#31) and the corner view lock (annotations#33)
/// come later; [foreground] passes their page widgets to the canvas.
class PaperScreen extends StatefulWidget {
  final PaperHandler handler;
  final Widget Function(BuildContext context, PaperView view)? foreground;

  /// The text flow; the screen makes one with the app preferences when null.
  final TextHandler? text;

  /// The modes and drawing tools; the screen makes one when null.
  final DrawHandler? draw;

  /// Point editing of one drawing; the screen makes one when null.
  final PointEditHandler? points;

  /// Selection, move, resize and the object actions; made when null.
  final SelectionHandler? selection;

  /// Focus started or ended (B8): the host hides its own navigation while
  /// Focus is on.
  final ValueChanged<bool>? onFocusChanged;
  final ValueChanged<bool>? onLockChanged;

  /// Files and links (annotations#34); made when null.
  final AttachmentHandler? attachments;

  /// Link previews from the server for cloud notes; local notes have none.
  final LinkPreviewSource? linkPreview;

  /// Auth-scoped Reports source for live/snapshot note cards.
  final ReportsEmbedSource? reportsSource;
  final String? trustedReportsAccountId;
  final bool publicProjection;
  final String reportsLanguage;
  final Future<void> Function(
    BuildContext context,
    PaperHandler handler,
    AttachmentHandler attachments,
  )?
  onAddReport;
  final Future<void> Function(
    BuildContext context,
    PaperHandler handler,
    AttachmentHandler attachments,
  )?
  onAddTaskCard;
  final Future<void> Function(BuildContext context, String text)?
  onExtractAiTasks;
  final Future<void> Function(
    BuildContext context,
    PaperHandler handler,
    AttachmentHandler attachments,
  )?
  onCreateReport;

  /// Loads one account-authorized task by its saved reference.
  final Future<TaskSummary?> Function(String taskId)? loadTaskCard;

  /// Saves the changes of a task from its card dialog; null reads only.
  final UpdateOwnerTask? updateTaskCard;

  /// Deletes the task and removes its card from the note.
  final Future<void> Function(String cardId, String taskId)? deleteTaskCard;
  final Future<QuizSummary?> Function(String quizId)? loadQuizCard;

  /// Replaces the save state in the status panel: an Instant room shows its
  /// sharing state there (annotations#44).
  final Widget? status;

  /// Simple typed controls (A2 matrix, phones and the phone browser in an
  /// Instant room): a tap types; every object stays visible, but there is
  /// no drawing, selection, move, resize, point editing, adding of files or
  /// change of the paper background.
  final bool typedOnly;

  /// Allows freehand drawing, shapes, erasers and point editing. False hides
  /// handwriting tools while keeping typing, cards, files, reports and tasks.
  final bool allowHandwriting;

  /// Disables document editing while an Instant room is disconnected.
  final bool readOnly;

  /// Uses a single compact header + full-screen options page on narrow screens.
  final bool compactMobileOptions;

  /// Extra actions displayed at the top of [MobilePaperOptionsPage].
  final Widget? mobileRoomOptions;
  final bool autoSyncAvailable;
  final bool autoSyncEnabled;
  final ValueChanged<bool>? onAutoSyncChanged;
  const PaperScreen({
    super.key,
    required this.handler,
    this.foreground,
    this.text,
    this.draw,
    this.points,
    this.selection,
    this.onFocusChanged,
    this.onLockChanged,
    this.attachments,
    this.linkPreview,
    this.reportsSource,
    this.trustedReportsAccountId,
    this.publicProjection = false,
    this.reportsLanguage = 'en',
    this.onAddReport,
    this.onAddTaskCard,
    this.onExtractAiTasks,
    this.onCreateReport,
    this.loadTaskCard,
    this.updateTaskCard,
    this.deleteTaskCard,
    this.loadQuizCard,
    this.status,
    this.typedOnly = false,
    this.allowHandwriting = true,
    this.readOnly = false,
    this.compactMobileOptions = false,
    this.mobileRoomOptions,
    this.autoSyncAvailable = false,
    this.autoSyncEnabled = false,
    this.onAutoSyncChanged,
  });

  @override
  State<PaperScreen> createState() => _PaperScreenState();
}

class _PaperScreenState extends State<PaperScreen> {
  TextHandler? _own;
  DrawHandler? _ownDraw;
  PointEditHandler? _ownPoints;
  SelectionHandler? _ownSelection;
  AttachmentHandler? _ownAttachments;

  ToolbarPlacement? _placement;
  final GlobalKey _toolbarSizeKey = GlobalKey();
  bool _toolbarMeasurementScheduled = false;
  EdgeInsets _measuredToolbarInsets = EdgeInsets.zero;
  bool? _statusOptionsExpanded;

  /// Focus leaves only the canvas, Exit Focus and the movable page lock.
  /// It keeps the current tool and does not activate lock automatically.
  bool _focus = false;
  Offset? _lockFraction;
  bool _lastLocked = false;
  bool _lastControlsLocked = false;
  final FocusNode _canvasFocus = FocusNode(debugLabel: 'paper-canvas');
  VoidCallback? _webPasteUnsubscribe;

  @override
  void initState() {
    super.initState();
    widget.handler.editingEnabled = !widget.readOnly;
    _lastLocked = widget.handler.locked;
    _lastControlsLocked = widget.handler.controlsLocked;
    widget.handler.addListener(_lockChanged);
    _webPasteUnsubscribe = subscribeWebPaste(_handleWebPaste);
  }

  bool _handleWebPaste(String plainText) {
    if (!mounted ||
        widget.readOnly ||
        widget.handler.locked ||
        !widget.handler.editingEnabled) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (text.focus.hasFocus) {
      return text.controller?.paste(plainText) ?? false;
    }
    if (_canvasFocus.hasFocus && !widget.typedOnly) {
      selection.pastePlainText(plainText);
      return true;
    }
    return false;
  }

  void _lockChanged() {
    final locked = widget.handler.locked;
    final controls = widget.handler.controlsLocked;
    if (locked == _lastLocked && controls == _lastControlsLocked) return;
    _lastLocked = locked;
    _lastControlsLocked = controls;
    if (mounted) setState(() {});
    widget.onLockChanged?.call(locked);
  }

  @override
  void didUpdateWidget(PaperScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handler != widget.handler) {
      oldWidget.handler.removeListener(_lockChanged);
      widget.handler.addListener(_lockChanged);
      _lastLocked = widget.handler.locked;
      _lastControlsLocked = widget.handler.controlsLocked;
    }
    widget.handler.editingEnabled = !widget.readOnly;
    draw.allowDrawing = widget.allowHandwriting;
    if (!oldWidget.readOnly && widget.readOnly) {
      text.end();
      text.focus.unfocus();
    }
  }

  EdgeInsets _normalInsetsBeforeFocus = EdgeInsets.zero;

  void _setFocus(bool on) {
    if (on == _focus || widget.handler.locked) return;
    // Hiding chrome changes the viewport, but must not translate the note as
    // if the user had moved the toolbar. layoutView preserves its center.
    final view = widget.handler.view.value;
    if (on) _normalInsetsBeforeFocus = widget.handler.toolbarInsets;
    widget.handler.toolbarInsets = on
        ? EdgeInsets.zero
        : _normalInsetsBeforeFocus;
    if (view != null) widget.handler.view.value = view;
    setState(() => _focus = on);
    widget.onFocusChanged?.call(on);
  }

  /// The toolbar position while its move handle drags it (local offset).
  Offset? _dragAt;

  ToolbarPlacement get placement =>
      _placement ?? AppScope.of(context).preferences.toolbar;

  void _place(ToolbarPlacement value) {
    setState(() {
      _placement = value;
      _dragAt = null;
    });
    AppScope.of(context).preferences.saveToolbar(value);
  }

  /// The side of the corner lock control.
  static const _lockSide = 62.0;

  /// The margin between the toolbar and the screen edges.
  static const _margin = 12.0;

  /// A drop this close to an edge docks the toolbar there.
  static const _dock = 56.0;

  Offset _local(Offset global) {
    final box = context.findRenderObject() as RenderBox?;
    return box == null ? global : box.globalToLocal(global);
  }

  void _drop(Offset global, Size size) {
    final p = _local(global);
    final edge = p.dy < _dock
        ? ToolbarEdge.top
        : p.dy > size.height - _dock
        ? ToolbarEdge.bottom
        : p.dx < _dock
        ? ToolbarEdge.left
        : p.dx > size.width - _dock
        ? ToolbarEdge.right
        : ToolbarEdge.floating;
    _place(
      edge == ToolbarEdge.floating
          ? placement.floating(p.dx / size.width, p.dy / size.height)
          : placement.docked(edge),
    );
  }

  void _scheduleToolbarMeasurement() {
    if (_toolbarMeasurementScheduled) return;
    _toolbarMeasurementScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _toolbarMeasurementScheduled = false;
      if (!mounted) return;
      final renderObject = _toolbarSizeKey.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return;
      // Read the actual wrap extent after layout. The toolbar stays where it
      // was placed while the paper's safe area follows width and text scale.
      final insets = _insetsFor(placement, renderObject.size);
      widget.handler.toolbarInsets = insets;
      if (_measuredToolbarInsets != insets) {
        setState(() => _measuredToolbarInsets = insets);
      }
    });
  }

  /// The toolbar at its placement, inside the screen. A keyboard that would
  /// cover it moves it up; the stored placement stays, so it comes back
  /// (B7 rule 8).
  /// Keep the paper clear of the measured toolbar and its existing margins.
  EdgeInsets _insetsFor(ToolbarPlacement p, Size toolbarSize) {
    if (p.edge == ToolbarEdge.floating) return EdgeInsets.zero;
    final extent = p.edge.vertical ? toolbarSize.width : toolbarSize.height;
    final room = extent + 2 * _margin;
    return switch (p.edge) {
      ToolbarEdge.top => EdgeInsets.only(top: room),
      ToolbarEdge.bottom => EdgeInsets.only(bottom: room),
      ToolbarEdge.left => EdgeInsets.only(left: room),
      ToolbarEdge.right => EdgeInsets.only(right: room),
      ToolbarEdge.floating => EdgeInsets.zero,
    };
  }

  Widget _toolbar(
    BuildContext context,
    Size size, {
    required bool compactFullWriter,
  }) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final p = placement;
    final vertical = p.edge.vertical;
    final bar = PaperToolbar(
      key: _toolbarSizeKey,
      paper: widget.handler,
      draw: draw,
      text: text,
      points: points,
      selection: widget.typedOnly ? null : selection,
      attachments: widget.typedOnly ? null : attachments,
      onAddReport: widget.onAddReport == null
          ? null
          : () => widget.onAddReport!(context, widget.handler, attachments),
      onAddTaskCard: widget.onAddTaskCard == null
          ? null
          : () => widget.onAddTaskCard!(context, widget.handler, attachments),
      onExtractAiTasks: widget.onExtractAiTasks,
      onCreateReport: widget.onCreateReport == null
          ? null
          : () => widget.onCreateReport!(context, widget.handler, attachments),
      typedOnly: widget.typedOnly,
      allowHandwriting: widget.allowHandwriting,
      placement: p,
      onPlacement: _place,
      onDrag: (g) => setState(() => _dragAt = _local(g)),
      onDrop: (g) => _drop(g, size),
      onExitFocus: _focus ? () => _setFocus(false) : null,
      extent: (vertical ? size.height : size.width) - 2 * _margin,
      compactFullWriter: compactFullWriter,
    );
    _scheduleToolbarMeasurement();
    final drag = _dragAt;
    final Alignment align;
    if (drag != null) {
      align = Alignment(
        (drag.dx / size.width * 2 - 1).clamp(-1.0, 1.0),
        (drag.dy / size.height * 2 - 1).clamp(-1.0, 1.0),
      );
    } else {
      align = switch (p.edge) {
        ToolbarEdge.top => Alignment.topCenter,
        ToolbarEdge.bottom => Alignment.bottomCenter,
        ToolbarEdge.left => Alignment.centerLeft,
        ToolbarEdge.right => Alignment.centerRight,
        ToolbarEdge.floating => Alignment(p.x * 2 - 1, p.y * 2 - 1),
      };
    }
    final lowHalf = align.y > 0;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        _margin,
        _margin,
        _margin,
        _margin + (keyboard > 0 && lowHalf ? keyboard : 0),
      ),
      child: Align(
        key: const Key('toolbar-place'),
        alignment: align,
        child: IgnorePointer(
          ignoring: widget.readOnly || widget.handler.controlsLocked,
          child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) {
              _scheduleToolbarMeasurement();
              return false;
            },
            child: SizeChangedLayoutNotifier(child: bar),
          ),
        ),
      ),
    );
  }

  bool _isCompactFullWriter(BuildContext context, double availableWidth) =>
      AppScope.of(context).workspace?.profile == PlatformProfile.fullWriter &&
      availableWidth < narrowToolbarExtent;

  TextHandler get text => widget.text ?? _own!;
  DrawHandler get draw => widget.draw ?? _ownDraw!;
  PointEditHandler get points => widget.points ?? _ownPoints!;
  SelectionHandler get selection => widget.selection ?? _ownSelection!;
  AttachmentHandler get attachments => widget.attachments ?? _ownAttachments!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final preferences = AppScope.of(context).preferences;
    widget.handler.fingerNavigation = preferences.fingerNavigation;
    widget.handler.lockEditingControls = preferences.lockEditingControls;
    if (widget.text == null && _own == null) {
      _own = TextHandler(paper: widget.handler, preferences: preferences);
    }
    if (widget.draw == null && _ownDraw == null) {
      _ownDraw = DrawHandler(
        paper: widget.handler,
        preferences: preferences,
        onDrawMode: () => text.end(),
      );
    }
    draw.allowDrawing = widget.allowHandwriting;
    if (widget.points == null && _ownPoints == null) {
      _ownPoints = PointEditHandler(draw: draw);
    }
    if (widget.attachments == null && _ownAttachments == null) {
      _ownAttachments = AttachmentHandler(
        paper: widget.handler,
        preview: widget.linkPreview,
      );
    }
    if (widget.selection == null && _ownSelection == null) {
      _ownSelection = SelectionHandler(
        paper: widget.handler,
        text: text,
        draw: draw,
        next: points,
        attachments: attachments,
        confirmRemove: () => confirmRemove(context),
      );
    }
  }

  @override
  void dispose() {
    _webPasteUnsubscribe?.call();
    _webPasteUnsubscribe = null;
    _canvasFocus.dispose();
    widget.handler.removeListener(_lockChanged);
    _ownSelection?.dispose();
    _ownAttachments?.dispose();
    _ownPoints?.dispose();
    _own?.dispose();
    _ownDraw?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    if (widget.handler.keyboardBottomInset != keyboard) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.handler.keyboardBottomInset = keyboard;
      });
    }
    return LayoutBuilder(
    builder: (context, constraints) {
      final shortestSide = MediaQuery.sizeOf(context).shortestSide;
      final compact =
          widget.compactMobileOptions &&
          (constraints.maxWidth < narrowToolbarExtent ||
              shortestSide < narrowToolbarExtent);
      if (_focus) widget.handler.toolbarInsets = EdgeInsets.zero;
      final surface = _focus
          ? _paperSurface(context)
          : compact
          ? _buildCompactMobileScreen(context)
          : _buildPaperScreen(
              context,
              _isCompactFullWriter(context, constraints.maxWidth),
            );
      final size = constraints.biggest;
      final insets = compact ? EdgeInsets.zero : _measuredToolbarInsets;
      final maxX = (size.width - _lockSide).clamp(0.0, double.infinity);
      final maxY = (size.height - _lockSide).clamp(0.0, double.infinity);
      final saved =
          _lockFraction ?? AppScope.of(context).preferences.pageLockPosition;
      final at = saved == null
          ? Offset(
              _margin + insets.left,
              size.height - _margin - _lockSide - insets.bottom,
            )
          : Offset(saved.dx * maxX, saved.dy * maxY);
      final x = at.dx.clamp(0.0, maxX), y = at.dy.clamp(0.0, maxY);
      final canMove = !widget.handler.locked && !_focus;
      final lock = SizedBox(
        width: _lockSide,
        height: _lockSide,
        child: ViewLockButton(handler: widget.handler),
      );
      return Stack(
        fit: StackFit.expand,
        children: [
          surface,
          if (_focus)
            Positioned(
              left: _margin,
              bottom: _margin,
              child: Material(
                color: context.colors.surface,
                borderRadius: BorderRadius.circular(appPanelRadius),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIconButton(
                      key: const Key('toolbar-exit-focus'),
                      icon: AppIcons.collapse,
                      label: context.tr('exitFocus'),
                      onPressed: widget.handler.locked
                          ? null
                          : () => _setFocus(false),
                    ),
                    const SizedBox(width: 4),
                    lock,
                  ],
                ),
              ),
            )
          else
            Positioned(
              key: const Key('floating-view-lock'),
              left: x,
              top: y,
              child: GestureDetector(
                supportedDevices: const {
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.touch,
                  PointerDeviceKind.trackpad,
                },
                onPanStart: canMove
                    ? (_) {
                        if (widget.handler.activeInk.value != null) return;
                        _lockFraction = Offset(
                          maxX == 0 ? 0 : x / maxX,
                          maxY == 0 ? 0 : y / maxY,
                        );
                      }
                    : null,
                onPanUpdate: canMove
                    ? (event) {
                        if (widget.handler.locked ||
                            _focus ||
                            widget.handler.activeInk.value != null) {
                          return;
                        }
                        setState(() {
                          final old =
                              _lockFraction ??
                              Offset(
                                maxX == 0 ? 0 : x / maxX,
                                maxY == 0 ? 0 : y / maxY,
                              );
                          final nextX = (old.dx * maxX + event.delta.dx).clamp(
                            0.0,
                            maxX,
                          );
                          final nextY = (old.dy * maxY + event.delta.dy).clamp(
                            0.0,
                            maxY,
                          );
                          _lockFraction = Offset(
                            maxX == 0 ? 0 : nextX / maxX,
                            maxY == 0 ? 0 : nextY / maxY,
                          );
                        });
                      }
                    : null,
                onPanEnd: canMove
                    ? (_) {
                        final value = _lockFraction;
                        if (value != null) {
                          AppScope.of(
                            context,
                          ).preferences.savePageLockPosition(value);
                        }
                      }
                    : null,
                child: Semantics(
                  hint: canMove ? context.tr('moveLockHint') : null,
                  child: lock,
                ),
              ),
            ),
        ],
      );
    },
  );
  }

  void _openMobileOptions(BuildContext context) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MobilePaperOptionsPage(
          paper: widget.handler,
          draw: draw,
          text: text,
          points: points,
          selection: widget.typedOnly ? null : selection,
          attachments: attachments,
          typedOnly: widget.typedOnly,
          allowHandwriting: widget.allowHandwriting,
          focusMode: _focus,
          onToggleFocus: () => _setFocus(!_focus),
          roomActions: widget.mobileRoomOptions,
          onAddReport: widget.onAddReport == null
              ? null
              : () => widget.onAddReport!(context, widget.handler, attachments),
          onAddTaskCard: widget.onAddTaskCard == null
              ? null
              : () =>
                    widget.onAddTaskCard!(context, widget.handler, attachments),
          onExtractAiTasks: widget.onExtractAiTasks,
          onCreateReport: widget.onCreateReport == null
              ? null
              : () => widget.onCreateReport!(
                  context,
                  widget.handler,
                  attachments,
                ),
          autoSyncAvailable: widget.autoSyncAvailable,
          autoSyncEnabled: widget.autoSyncEnabled,
          onAutoSyncChanged: widget.onAutoSyncChanged,
        ),
      ),
    );
  }

  Widget _buildCompactMobileScreen(BuildContext context) {
    final c = context.colors;
    widget.handler.toolbarInsets = EdgeInsets.zero;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: const Key('paper-compact-bar'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: c.surface,
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: ListenableBuilder(
            listenable: Listenable.merge([draw, widget.handler]),
            builder: (context, _) => IgnorePointer(
              ignoring: widget.handler.controlsLocked,
              child: Row(
                children: [
                  if (!widget.typedOnly && widget.allowHandwriting)
                    AppIconButton(
                      key: const Key('mobile-mode-toggle'),
                      icon: draw.isDrawMode ? AppIcons.type : AppIcons.roundPen,
                      label: context.tr(
                        draw.isDrawMode ? 'modeType' : 'modeDraw',
                      ),
                      selected: draw.isDrawMode,
                      onPressed: widget.readOnly
                          ? null
                          : () => draw.setMode(
                              draw.isDrawMode
                                  ? SelectionTool.type
                                  : SelectionTool.draw,
                            ),
                    ),
                  if (!widget.typedOnly &&
                      widget.allowHandwriting &&
                      draw.isDrawMode)
                    DrawToolButton(draw: draw, tool: draw.tools.active),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Container(
                          key: const Key('paper-status'),
                          child:
                              widget.status ??
                              SaveStateIndicator(
                                state: widget.handler.saveState,
                                onRetry: widget.handler.retrySave,
                              ),
                        ),
                      ),
                    ),
                  ),
                  if (_focus)
                    AppIconButton(
                      key: const Key('toolbar-exit-focus'),
                      icon: AppIcons.collapse,
                      label: context.tr('exitFocus'),
                      onPressed: () => _setFocus(false),
                    ),
                  if (!widget.typedOnly &&
                      !widget.readOnly &&
                      (widget.onAddReport != null ||
                          widget.onAddTaskCard != null ||
                          widget.onCreateReport != null))
                    AddMenu(
                      attachments: attachments,
                      onAddReport: widget.onAddReport == null
                          ? null
                          : () => widget.onAddReport!(
                              context,
                              widget.handler,
                              attachments,
                            ),
                      onAddTaskCard: widget.onAddTaskCard == null
                          ? null
                          : () => widget.onAddTaskCard!(
                              context,
                              widget.handler,
                              attachments,
                            ),
                      onCreateReport: widget.onCreateReport == null
                          ? null
                          : () => widget.onCreateReport!(
                              context,
                              widget.handler,
                              attachments,
                            ),
                    ),
                  if (!widget.typedOnly)
                    AppIconButton(
                      key: const Key('mobile-attach-file'),
                      icon: AppIcons.upload,
                      label: context.tr('addFile'),
                      onPressed: widget.readOnly
                          ? null
                          : () => attachments.pick(),
                    ),
                  const SizedBox(width: 4),
                  // The same icon as the toolbar position menu on larger
                  // screens (annotations#70).
                  AppIconButton(
                    key: const Key('mobile-options-screen'),
                    icon: AppIcons.position,
                    label: context.tr('toolbarAndPageOptions'),
                    onPressed: () => _openMobileOptions(context),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _paperSurface(context),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 16,
                  child: IgnorePointer(
                    child: Center(
                      child: HistoryNoticeView(paper: widget.handler),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _paperSurface(BuildContext context) => _droppable(
    enabled: !widget.typedOnly && !widget.readOnly,
    formats: dropFormats,
    hitTestBehavior: HitTestBehavior.opaque,
    onDropOver: (_) => DropOperation.copy,
    onPerformDrop: (event) async {
      final view = widget.handler.view.value;
      if (view == null) return;
      final dropped = await readDropped([
        for (final item in event.session.items) ?item.dataReader,
      ]);
      await attachments.drop(
        dropped.paths,
        dropped.texts,
        view.toPage(event.position.local),
      );
    },
    child: IgnorePointer(
      ignoring: widget.readOnly,
      child: PaperCanvas(
        handler: widget.handler,
        focusNode: _canvasFocus,
        openTextRect: () => text.renderedBlock,
        onTap: widget.typedOnly
            ? (local, global) => text.tapAt(local, global: global)
            : selection.tap,
        input: widget.typedOnly ? null : selection,
        onKey: widget.readOnly
            ? (_) => KeyEventResult.handled
            : widget.typedOnly
            ? null
            : selection.key,
        onWheel: attachments.wheel,
        foreground: (context, view) => Stack(
          fit: StackFit.expand,
          children: [
            TextBlockLayer(
              text: text,
              view: view,
              onExtractAiTasks: widget.onExtractAiTasks,
            ),
            if (!widget.typedOnly) ...[
              if (widget.allowHandwriting) ...[
                EraserLayer(draw: draw, view: view),
                PointEditLayer(points: points, view: view),
              ],
            ],
            if (widget.reportsSource != null ||
                widget.loadTaskCard != null ||
                widget.loadQuizCard != null ||
                widget.publicProjection)
              ListenableBuilder(
                listenable: Listenable.merge([draw, points, widget.handler]),
                builder: (context, child) => IgnorePointer(
                  // Draw Select routes page gestures to object selection;
                  // explicit controls still own their presses. Ink, erasing
                  // and point editing continue through the card surface.
                  ignoring:
                      widget.handler.locked ||
                      points.active ||
                      (widget.handler.tool == SelectionTool.draw &&
                          draw.tools.active != DrawTool.select),
                  child: child,
                ),
                child: NoteEmbeddedCardsLayer(
                  document: widget.handler.document,
                  view: view,
                  reportsSource: widget.reportsSource,
                  trustedAccountId: widget.trustedReportsAccountId,
                  publicProjection: widget.publicProjection,
                  language: widget.reportsLanguage,
                  loadTask: widget.loadTaskCard,
                  updateTask: widget.updateTaskCard,
                  deleteTask: widget.deleteTaskCard,
                  loadQuiz: widget.loadQuizCard,
                  onTaskCardMeasurementChanged:
                      widget.handler.reportTaskCardMeasurement,
                  visiblePageRange: widget.handler.activePageRange,
                ),
              ),
            // Floating selection actions must paint and receive presses above
            // opaque live cards. Outside those controls the layer ignores input.
            if (!widget.typedOnly)
              SelectionLayer(
                selection: selection,
                view: view,
                onExtractAiTasks: widget.onExtractAiTasks,
              ),
            // Failed-copy Retry/Cancel remain reachable above selected-card
            // actions and live card surfaces while an import is pending.
            if (!widget.typedOnly)
              AttachmentJobsLayer(attachments: attachments, view: view),
            if (widget.foreground != null) widget.foreground!(context, view),
          ],
        ),
      ),
    ),
  );

  Widget _buildPaperScreen(BuildContext context, bool compactFullWriter) {
    final p = placement;
    final bottomClearance =
        p.edge == ToolbarEdge.bottom && _measuredToolbarInsets.bottom > 0
        ? _measuredToolbarInsets.bottom
        : 12.0;
    final leftClearance =
        p.edge == ToolbarEdge.left && _measuredToolbarInsets.left > 0
        ? _measuredToolbarInsets.left
        : 12.0;
    final rightClearance =
        p.edge == ToolbarEdge.right && _measuredToolbarInsets.right > 0
        ? _measuredToolbarInsets.right
        : 12.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        _paperSurface(context),
        Positioned.fill(
          child: LayoutBuilder(
            builder: (context, box) => ListenableBuilder(
              listenable: Listenable.merge([
                draw,
                text,
                points,
                widget.handler,
                widget.handler.selection,
                selection,
              ]),
              builder: (context, _) => _toolbar(
                context,
                box.biggest,
                compactFullWriter: compactFullWriter,
              ),
            ),
          ),
        ),
        // Right of the corner lock; clears docked bottom/side toolbars.
        if (!_focus)
          ListenableBuilder(
            listenable: widget.handler,
            builder: (context, _) {
              if (widget.handler.pageMode == PaperPageMode.infinite ||
                  widget.typedOnly) {
                return const SizedBox.shrink();
              }
              final narrow =
                  compactFullWriter || MediaQuery.sizeOf(context).width < 720;
              return Positioned(
                left: narrow ? null : leftClearance + _lockSide + 12,
                right: narrow ? rightClearance : null,
                bottom: narrow ? bottomClearance + 58 : bottomClearance,
                child: IgnorePointer(
                  ignoring: widget.handler.controlsLocked,
                  child: Opacity(
                    opacity: widget.handler.controlsLocked ? 0.45 : 1,
                    child: _PaperA2Pager(handler: widget.handler),
                  ),
                ),
              );
            },
          ),
        if (!_focus)
          Positioned(
            left: leftClearance + _lockSide + 8,
            right: rightClearance,
            bottom: bottomClearance,
            child: Align(
              alignment: Alignment.bottomRight,
              child: IgnorePointer(
                ignoring: widget.handler.controlsLocked,
                child: Opacity(
                  opacity: widget.handler.controlsLocked ? 0.45 : 1,
                  child: PaperStatusPanel(
                    handler: widget.handler,
                    onFocus: () => _setFocus(true),
                    status: widget.status,
                    background: !widget.typedOnly && !widget.readOnly,
                    compact: compactFullWriter,
                    expanded: _statusOptionsExpanded ?? !compactFullWriter,
                    onExpandedChanged: (expanded) => setState(() {
                      _statusOptionsExpanded = expanded;
                    }),
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: bottomClearance + 60,
          child: IgnorePointer(
            child: Center(child: HistoryNoticeView(paper: widget.handler)),
          ),
        ),
      ],
    );
  }
}

/// A solid panel at the bottom right: Saving, Saved or Not saved with Retry;
/// the Paper button; Zoom out, the zoom level and Zoom in.
class PaperStatusPanel extends StatelessWidget {
  final PaperHandler handler;

  /// Starts Focus; the Focus button shows when it is set.
  final VoidCallback? onFocus;

  /// Shown instead of the save state (an Instant room's sharing state).
  final Widget? status;

  /// The Paper button; false where backgrounds are display only.
  final bool background;
  final bool compact;
  final bool expanded;
  final ValueChanged<bool>? onExpandedChanged;
  const PaperStatusPanel({
    super.key,
    required this.handler,
    this.onFocus,
    this.status,
    this.background = true,
    this.compact = false,
    this.expanded = true,
    this.onExpandedChanged,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget divider() => Container(
      width: 1,
      height: 20,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: c.border,
    );
    final children = <Widget>[
      status ??
          SaveStateIndicator(
            state: handler.saveState,
            onRetry: handler.retrySave,
          ),
    ];
    if (compact && !expanded) {
      if (onFocus case final onFocus?) {
        children.addAll([
          divider(),
          AppButton(
            key: const Key('focus-start'),
            label: context.tr('focus'),
            onPressed: handler.locked ? null : onFocus,
          ),
        ]);
      }
      children.add(_optionsToggle(context));
    } else {
      // Instant's longer Shared/Retry status can fill a phone row. Keep the
      // separator with the controls instead of stranding it after Retry when
      // Wrap moves the controls to the next row.
      if (status == null) children.add(divider());
      if (background) {
        children.add(
          ListenableBuilder(
            listenable: Listenable.merge([handler, handler.preview]),
            builder: (context, _) => PaperBackgroundButton(
              guides: handler.guides,
              settings: handler.settings,
              onPick: handler.pickPattern,
              onPreview: handler.previewGuides,
              onCommit: handler.setGuides,
              pageMode: handler.pageMode,
              onPageMode: handler.setPageMode,
            ),
          ),
        );
      }
      children.add(
        ListenableBuilder(
          listenable: Listenable.merge([handler.view, handler]),
          builder: (context, _) => ZoomControls(
            zoom: handler.view.value?.zoom ?? 1,
            onZoomIn: handler.canZoomIn && !handler.locked
                ? handler.zoomIn
                : null,
            onZoomOut: handler.canZoomOut && !handler.locked
                ? handler.zoomOut
                : null,
          ),
        ),
      );
      children.add(FingerSettingsButton(handler: handler));
      if (onFocus case final onFocus?) {
        children.add(
          AppButton(
            key: const Key('focus-start'),
            label: context.tr('focus'),
            onPressed: handler.locked ? null : onFocus,
          ),
        );
      }
      if (compact) children.add(_optionsToggle(context));
    }
    return Container(
      key: const Key('paper-status'),
      padding: const EdgeInsets.fromLTRB(12, 2, 2, 2),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      ),
    );
  }

  Widget _optionsToggle(BuildContext context) => AppIconButton(
    key: Key(
      expanded
          ? 'paper-status-options-collapse'
          : 'paper-status-options-expand',
    ),
    icon: expanded ? AppIcons.collapse : AppIcons.expand,
    label: context.tr(expanded ? 'viewControlsHide' : 'viewControlsShow'),
    onPressed: onExpandedChanged == null
        ? null
        : () => onExpandedChanged!(!expanded),
  );
}

class _PaperA2Pager extends StatelessWidget {
  const _PaperA2Pager({required this.handler});

  final PaperHandler handler;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([handler, handler.view]),
      builder: (context, _) {
        final total = handler.a2PagesCount;
        final current = handler.currentPage.clamp(0, math.max(0, total - 1));
        final locked = handler.locked;
        return Container(
          key: const Key('paper-a2-pager'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(appPanelRadius),
            border: Border.all(color: c.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIconButton(
                key: const Key('paper-a2-prev'),
                icon: AppIcons.chevronLeft,
                label: context.tr('paperPreviousPage'),
                onPressed: current > 0 && !locked ? handler.previousPage : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  context.tr('paperPageBadge', {
                    'current': '${current + 1}',
                    'total': '$total',
                  }),
                  key: const Key('paper-a2-label'),
                  style: text.labelMedium,
                ),
              ),
              AppIconButton(
                key: const Key('paper-a2-next'),
                icon: AppIcons.chevronRight,
                label: context.tr('paperNextPage'),
                onPressed: current < total - 1 && !locked
                    ? handler.nextPage
                    : null,
              ),
              AppIconButton(
                key: const Key('paper-a2-add'),
                icon: AppIcons.add,
                label: context.tr('paperAddPage'),
                onPressed: !locked && handler.editingEnabled
                    ? handler.addA2Page
                    : null,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The corner lock (B8): a tap, a click or the keyboard locks or unlocks
/// the page position and zoom. It shows in Focus too.
class ViewLockButton extends StatelessWidget {
  final PaperHandler handler;
  const ViewLockButton({super.key, required this.handler});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: handler,
    builder: (context, _) {
      final c = context.colors;
      final locked = handler.locked;
      return Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(appPanelRadius),
          border: Border.all(color: c.border),
        ),
        padding: const EdgeInsets.all(2),
        child: AppIconButton(
          key: const Key('view-lock'),
          icon: locked ? AppIcons.lock : AppIcons.lockOpen,
          label: context.tr(locked ? 'unlockView' : 'lockView'),
          selected: locked,
          onPressed: () => handler.locked = !locked,
        ),
      );
    },
  );
}

/// The finger settings (B8): finger navigation (on at first) and finger
/// drawing (off at first), kept on this device.
class FingerSettingsButton extends StatelessWidget {
  final PaperHandler handler;
  const FingerSettingsButton({super.key, required this.handler});

  @override
  Widget build(BuildContext context) {
    final preferences = AppScope.of(context).preferences;
    return ListenableBuilder(
      listenable: preferences,
      builder: (context, _) => AppMenuButton(
        key: const Key('finger-settings'),
        icon: AppIcons.hand,
        label: context.tr('inputAndLockSettings'),
        entries: [
          AppMenuEntry(
            key: const Key('lock-editing-controls'),
            label: context.tr('lockEditingControls'),
            checked: preferences.lockEditingControls,
            onSelected: () {
              final value = !preferences.lockEditingControls;
              handler.lockEditingControls = value;
              preferences.setLockEditingControls(value);
            },
          ),
          AppMenuEntry(
            key: const Key('finger-navigation'),
            label: context.tr('fingerNavigation'),
            checked: preferences.fingerNavigation,
            onSelected: () {
              final on = !preferences.fingerNavigation;
              handler.fingerNavigation = on;
              preferences.setFingerNavigation(on);
            },
          ),
          AppMenuEntry(
            key: const Key('finger-drawing'),
            label: context.tr('fingerDrawing'),
            checked: preferences.fingerDrawing,
            onSelected: () =>
                preferences.setFingerDrawing(!preferences.fingerDrawing),
          ),
        ],
      ),
    );
  }
}

/// Drag and drop of files and links needs the native drop plugin. Widget
/// tests have no native plugins, so the region is left out there.
Widget _droppable({
  bool enabled = true,
  required List<DataFormat> formats,
  required HitTestBehavior hitTestBehavior,
  required DropOperation Function(DropOverEvent) onDropOver,
  required Future<void> Function(PerformDropEvent) onPerformDrop,
  required Widget child,
}) {
  final binding = WidgetsBinding.instance.runtimeType.toString();
  if (!enabled || binding.contains('TestWidgetsFlutterBinding')) return child;
  return DropRegion(
    formats: formats,
    hitTestBehavior: hitTestBehavior,
    onDropOver: onDropOver,
    onPerformDrop: onPerformDrop,
    child: child,
  );
}
