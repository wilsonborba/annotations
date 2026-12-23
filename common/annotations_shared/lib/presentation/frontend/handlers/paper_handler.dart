/// The flow of one open note on the paper canvas (annotations#26).
///
/// The canvas widgets call this handler; the handler calls the domain: the
/// editor session and its history, the paper page, the object selector and
/// the autosave service. The handler keeps the view (zoom and position),
/// which is never stored and never changes a document position (B1.1).
///
/// Hooks for later issues: [apply] runs every edit of a tool (text #27, pens
/// #28, points #29, erasers #30, selection #32, attachments #34) and saves an
/// accepted result; [select] sets the selection (#32); [activeInk] carries the
/// stroke being drawn (#28, the draw handler); [locked] is read by the view lock
/// (#33).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

import '../../../core/note_limits.dart';
import '../../../core/paper_settings.dart';
import '../../../core/selection_settings.dart';
import '../../../dal/local/quill_text_engine.dart'
    show QuillTextEngine, annotationsTextStyle;
import '../../../domain/models/ink.dart';
import '../../../domain/models/local_note.dart';
import '../../../domain/models/note_document.dart';
import '../../../domain/services/editor_rules.dart';
import '../../../domain/services/ink_outline.dart';
import '../../../domain/services/note_autosave.dart';
import '../../../domain/services/note_history.dart';
import '../../../domain/services/note_views.dart';
import '../../../domain/services/object_selection.dart';
import '../../../domain/services/paper_page.dart';
import '../../../domain/services/rich_paste.dart' show sanitizePlainTextString;
import '../../../domain/services/text_blocks.dart';
import 'attachment_cache.dart';

/// What the notice after Undo or Redo says: the steps back and forward.
@immutable
final class HistoryNotice {
  const HistoryNotice({
    required this.undo,
    required this.back,
    required this.forward,
  });
  final bool undo;
  final int back, forward;
}

typedef TaskCardDryHeightAtPageWidth = double? Function(double pageWidth);

/// Whether [a] and [b] share grid cells, as the editor rules compare
/// collision units: each rectangle widened outward to whole cells, and
/// shared edges are not an overlap.
bool overlapsCells(Rect a, Rect b) {
  final left = math.max(EditorGrid.floor(a.left), EditorGrid.floor(b.left));
  final top = math.max(EditorGrid.floor(a.top), EditorGrid.floor(b.top));
  final right = math.min(EditorGrid.ceil(a.right), EditorGrid.ceil(b.right));
  final bottom = math.min(EditorGrid.ceil(a.bottom), EditorGrid.ceil(b.bottom));
  return right > left && bottom > top;
}

typedef TaskCardMeasurementChanged =
    void Function(
      String id,
      Object owner,
      double width,
      double? height,
      TaskCardDryHeightAtPageWidth? dryHeightAtPageWidth,
    );

final class _TaskCardWidthMeasurement {
  const _TaskCardWidthMeasurement({
    required this.owner,
    required this.width,
    required this.dryHeightAtPageWidth,
  });

  final Object owner;
  final double width;
  final TaskCardDryHeightAtPageWidth dryHeightAtPageWidth;
}

/// What the viewport shows: [scroll] is the page point at the top left of
/// the viewport, [zoom] the screen pixels per page unit.
@immutable
final class PaperView {
  const PaperView({
    required this.zoom,
    required this.scroll,
    required this.size,
  });

  final double zoom;
  final Offset scroll;

  /// The viewport in screen pixels.
  final Size size;

  Offset toScreen(Offset page) => (page - scroll) * zoom;
  Offset toPage(Offset screen) => screen / zoom + scroll;
  Rect rectToScreen(Rect page) =>
      Rect.fromPoints(toScreen(page.topLeft), toScreen(page.bottomRight));

  /// The page area inside the viewport.
  Rect get visiblePage => Rect.fromLTWH(
    scroll.dx,
    scroll.dy,
    size.width / zoom,
    size.height / zoom,
  );

  @override
  bool operator ==(Object other) =>
      other is PaperView &&
      other.zoom == zoom &&
      other.scroll == scroll &&
      other.size == size;

  @override
  int get hashCode => Object.hash(zoom, scroll, size);
}

class PaperHandler extends ChangeNotifier {
  PaperHandler({
    required this.noteId,
    required NoteDocument document,
    required this.autosave,
    String? title,
    this.settings = const PaperSettings(),
    this.selector = const ObjectSelector(
      settings: SelectionSettings(lassoCoverage: 0.5, inkHitRadius: 12),
    ),
    this.textStyle = annotationsTextStyle,
  }) : _title = title,
       session = EditorSession.open(document),
       page = PaperPage(settings: settings);

  /// Opens a saved local note.
  factory PaperHandler.open(
    LocalNote note,
    PaperSaver autosave, {
    PaperSettings settings = const PaperSettings(),
  }) => PaperHandler(
    noteId: note.id,
    document: note.document,
    title: note.title,
    autosave: autosave,
    settings: settings,
  );

  final String noteId;

  // A play request is a user gesture, never part of selection or note history.
  final _playRequests = StreamController<String>.broadcast(sync: true);
  Stream<String> get playRequests => _playRequests.stream;

  Map<String, Object?>? recording(String id) {
    final items = switch (document) {
      PaperDocument d => d.itemsJson,
      TypedDocument d => d.blocks.map((b) => b.toJson()),
      _ => const <Map<String, Object?>>[],
    };
    for (final item in items) {
      if (item['id'] == id && isVoiceCard(item)) return item;
    }
    return null;
  }

  bool playRecording(String id) {
    if (isDisposed || !_playRequests.hasListener || recording(id) == null) {
      return false;
    }
    _playRequests.add(id);
    return true;
  }

  /// The note title (annotations#35: the phone editor renames it).
  String? get title => _title;
  String? _title;

  /// Sets the title and saves it with the note; no history step.
  void rename(String value) {
    final next = value.trim().isEmpty ? null : value.trim();
    if (next == _title) return;
    _title = next;
    _changed();
  }

  final PaperSaver autosave;
  final PaperSettings settings;
  final ObjectSelector selector;
  final PaperPage page;
  final EditorSession session;

  /// False while a shared room is disconnected or expired. All document
  /// mutation entry points use this gate, including actions from an open menu.
  bool editingEnabled = true;

  /// The paragraph style of text items: the style that the text engine
  /// measures with, so drawn text has the stored block size.
  final TextStyle textStyle;

  /// The stored files that cards show (annotations#34).
  late final files = AttachmentCache(autosave.files);

  /// The view, null until the canvas has its size.
  final view = ValueNotifier<PaperView?>(null);

  /// The unit under a hovering mouse or pen; never set by touch.
  final hover = ValueNotifier<String?>(null);

  /// The selected units. Only the selection border is drawn here; the
  /// gestures come with annotations#32.
  final selection = ValueNotifier(ObjectSelection.empty);

  /// The device of the last pointer on the page. Handles are larger for
  /// touch, and touch has no hover.
  final pointer = ValueNotifier(PointerDeviceKind.mouse);

  /// The outline of the stroke being drawn. Only the active stroke layer
  /// listens to it, so drawing repaints nothing else.
  final activeInk = ValueNotifier<InkOutline?>(null);

  /// A background shown while its control is dragged, not saved yet.
  final preview = ValueNotifier<PaperGuides?>(null);

  /// The view lock (B8, annotations#33): page position and zoom stay as
  /// they are for every input kind; writing and editing go on. It starts
  /// unlocked and ends with the editor.
  bool get locked => _locked;
  bool _lockEditingControls = true;
  bool get lockEditingControls => _lockEditingControls;
  set lockEditingControls(bool value) {
    if (_lockEditingControls == value) return;
    _lockEditingControls = value;
    notifyListeners();
  }

  bool get controlsLocked => locked && lockEditingControls;
  bool _locked = false;
  set locked(bool value) {
    if (value == _locked) return;
    _locked = value;
    notifyListeners();
  }

  /// Fingers move and zoom the page (B8). Off: one finger does not pan and
  /// two fingers do not pinch; the pen, the mouse and the toolbar stay.
  bool get fingerNavigation => _fingerNavigation;
  bool _fingerNavigation = true;
  set fingerNavigation(bool value) {
    if (value == _fingerNavigation) return;
    _fingerNavigation = value;
    notifyListeners();
  }

  /// True while a selection gesture holds the page: a touch and hold, a
  /// move or a resize (annotations#32).
  bool holding = false;

  /// Navigation never starts during an active ink stroke (B8).
  bool get navigationBlocked => locked || holding || activeInk.value != null;

  /// The notice after Undo or Redo (B2 G2), cleared after
  /// [PaperSettings.historyNotice].
  final historyNotice = ValueNotifier<HistoryNotice?>(null);
  Timer? _noticeTimer;

  void _notice(bool undo) {
    if (session case final NotesEditor notes) {
      _noticeTimer?.cancel();
      historyNotice.value = HistoryNotice(
        undo: undo,
        back: notes.stepsBack,
        forward: notes.stepsForward,
      );
      _noticeTimer = Timer(settings.historyNotice, () {
        historyNotice.value = null;
      });
    }
  }

  SelectionTool _tool = SelectionTool.type;

  /// The editing mode of this editor: Type or Draw (B5). It decides which
  /// objects a pointer reaches. Local state of this editor, never note
  /// data: each Instant participant keeps their own mode. Editing starts in
  /// Type mode; the draw handler switches it.
  SelectionTool get tool => _tool;
  set tool(SelectionTool value) {
    if (controlsLocked || value == _tool) return;
    _tool = value;
    hover.value = null;
    notifyListeners();
  }

  ValueListenable<SaveState> get saveState => autosave.state;

  NoteDocument get document => session.document;

  PaperDocument? get _paper =>
      document is PaperDocument ? document as PaperDocument : null;

  /// The stored page width, never the screen width.
  double get pageWidth => _paper?.page.width.toDouble() ?? 0;

  double? _height;
  DocumentLayout? _layout;
  PaperPageMode _pageMode = PaperPageMode.infinite;
  int _currentPage = 0;
  int _extraMinPages = 1;

  /// Optional callback invoked when [setPageMode] changes the active page mode.
  ValueChanged<PaperPageMode>? onPageModeChanged;

  /// Active visual page presentation mode (`infinite`, `a2Vertical`, `a2Horizontal`).
  PaperPageMode get pageMode => _pageMode;

  /// 0-based active sheet index when browsing discrete A2 pages.
  int get currentPage => _currentPage;

  /// Minimum sheet count requested via [addA2Page].
  int get extraMinPages => _extraMinPages;

  /// Height of a single ISO 216 A2 sheet in page units for [pageWidth].
  double get a2SinglePageHeight =>
      pageWidth <= 0 ? 0.0 : a2PageHeight(pageWidth);

  /// Total A2 sheet count covering all content and user-added blank pages.
  int get a2PagesCount {
    if (pageWidth <= 0) return math.max(1, _extraMinPages);
    return a2PageCount(
      page.contentBottom(document),
      pageWidth,
      minPages: _extraMinPages,
    );
  }

  /// Vertical `(minY, maxY)` range in page units when viewing a single sheet
  /// horizontally, or null in continuous modes.
  ({double minY, double maxY})? get activePageRange {
    if (_pageMode != PaperPageMode.a2Horizontal) return null;
    final single = a2SinglePageHeight;
    if (single <= 0) return null;
    final top = _currentPage * single;
    return (minY: top, maxY: top + single);
  }

  /// The page length for the current content (not stored).
  double get pageHeight {
    if (_pageMode == PaperPageMode.infinite) {
      return _height ??= page.pageHeight(document, pageWidth);
    }
    return a2PagesCount * a2SinglePageHeight;
  }

  /// Switches the visual page layout mode losslessly (coordinates never change).
  void setPageMode(
    PaperPageMode mode, {
    bool preserveViewportPage = true,
    bool notifyExternal = true,
  }) {
    if (_pageMode == mode) return;
    final single = a2SinglePageHeight;
    if (mode == PaperPageMode.a2Horizontal &&
        preserveViewportPage &&
        single > 0) {
      final v = view.value;
      final topInset = v != null
          ? (settings.deskMargin + _insets.top) / v.zoom
          : 0.0;
      final sampleY = ((v?.scroll.dy ?? 0) + topInset + 1.0).clamp(
        0.0,
        double.infinity,
      );
      _currentPage = (sampleY / single).floor().clamp(
        0,
        math.max(0, a2PagesCount - 1),
      );
    }
    _pageMode = mode;
    _height = null;
    _currentPage = _currentPage.clamp(0, math.max(0, a2PagesCount - 1)).toInt();
    final v = view.value;
    if (v != null && !_locked) {
      view.value = _clamped(v.scroll, v.zoom, v.size);
    }
    if (notifyExternal) onPageModeChanged?.call(mode);
    notifyListeners();
  }

  /// Navigates to 0-based A2 sheet [index].
  void goToPage(int index) {
    final total = a2PagesCount;
    final target = index.clamp(0, math.max(0, total - 1)).toInt();
    _currentPage = target;
    final v = view.value;
    final single = a2SinglePageHeight;
    if (v != null && single > 0 && !_locked) {
      final topInset = (settings.deskMargin + _insets.top) / v.zoom;
      view.value = _clamped(
        Offset(v.scroll.dx, target * single - topInset),
        v.zoom,
        v.size,
      );
    }
    notifyListeners();
  }

  /// Moves to the next A2 sheet if available.
  void nextPage() {
    if (_currentPage < a2PagesCount - 1) goToPage(_currentPage + 1);
  }

  /// Moves to the previous A2 sheet if available.
  void previousPage() {
    if (_currentPage > 0) goToPage(_currentPage - 1);
  }

  /// Appends a new blank A2 sheet and navigates to it.
  void addA2Page() {
    _extraMinPages = math.max(_extraMinPages, a2PagesCount) + 1;
    _height = null;
    goToPage(a2PagesCount - 1);
  }

  /// The layout of the current document state, kept for hover.
  DocumentLayout? get layout => _layout ??= DocumentLayout.of(document);

  final _measuredTaskCardHeights = <String, Size>{};
  final _taskCardWidthMeasurements = <String, _TaskCardWidthMeasurement>{};
  bool _taskCardMeasurementNotificationPending = false;
  bool _disposed = false;
  bool get isDisposed => _disposed;
  final lifetimeRevision = ValueNotifier<int>(0);

  /// Records the natural, current layout of an owner task card in page units.
  /// Task details stay remote; only transient geometry is retained here so
  /// selection follows a card after its authorized summary loads.
  void reportTaskCardMeasurement(
    String id,
    Object owner,
    double width,
    double? height,
    TaskCardDryHeightAtPageWidth? dryHeightAtPageWidth,
  ) {
    if (height == null || dryHeightAtPageWidth == null) {
      _unregisterTaskCardMeasurement(id, owner);
      return;
    }
    final layout = this.layout;
    final rect = layout?.rectOf(id);
    if (layout?.kindOf(id) != 'task_card' ||
        rect == null ||
        !width.isFinite ||
        !height.isFinite ||
        width <= 0 ||
        height <= 0 ||
        (rect.width - width).abs() > 0.01) {
      _unregisterTaskCardMeasurement(id, owner);
      return;
    }
    final next = Size(width, height);
    final changed = _measuredTaskCardHeights[id] != next;
    _measuredTaskCardHeights[id] = next;
    _taskCardWidthMeasurements[id] = _TaskCardWidthMeasurement(
      owner: owner,
      width: width,
      dryHeightAtPageWidth: dryHeightAtPageWidth,
    );
    if (changed) _notifyTaskCardMeasurementChanged();
  }

  void _unregisterTaskCardMeasurement(String id, Object owner) {
    if (!identical(_taskCardWidthMeasurements[id]?.owner, owner)) return;
    _taskCardWidthMeasurements.remove(id);
    if (_measuredTaskCardHeights.remove(id) != null) {
      _notifyTaskCardMeasurementChanged(defer: true);
    }
  }

  void _notifyTaskCardMeasurementChanged({bool defer = false}) {
    if (_disposed) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (!defer && phase == SchedulerPhase.idle) {
      notifyListeners();
      return;
    }
    if (_taskCardMeasurementNotificationPending) return;
    _taskCardMeasurementNotificationPending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _taskCardMeasurementNotificationPending = false;
      if (!_disposed) notifyListeners();
    });
    if ((defer && phase == SchedulerPhase.idle) ||
        phase == SchedulerPhase.postFrameCallbacks) {
      SchedulerBinding.instance.scheduleFrame();
    }
  }

  /// Measures a rendered task card at a proposed page width using only its
  /// transient render geometry. Task details stay in the widget/auth scope.
  double? taskCardHeightAtWidth(String id, double pageWidth, double zoom) {
    if (!pageWidth.isFinite || pageWidth <= 0 || !zoom.isFinite || zoom <= 0) {
      return null;
    }
    final layout = this.layout;
    final rect = layout?.rectOf(id);
    final current = _measuredTaskCardHeights[id];
    final measurement = _taskCardWidthMeasurements[id];
    if (layout?.kindOf(id) != 'task_card' ||
        rect == null ||
        current == null ||
        measurement == null ||
        (rect.width - current.width).abs() > 0.01 ||
        (rect.width - measurement.width).abs() > 0.01) {
      return null;
    }
    try {
      final pageHeight = measurement.dryHeightAtPageWidth(pageWidth);
      if (pageHeight == null || !pageHeight.isFinite || pageHeight <= 0) {
        return null;
      }
      final height = pageHeight;
      return height.isFinite && height > 0 ? height : null;
    } on FlutterError {
      return null;
    } on UnsupportedError {
      return null;
    }
  }

  /// The task card's current painted bounds, or null when it has not yet
  /// reported a measurement for its current width.
  Rect? measuredTaskCardBoundsOf(String id) {
    final layout = this.layout;
    if (layout?.kindOf(id) != 'task_card') return null;
    final rect = layout?.rectOf(id);
    final measurement = _measuredTaskCardHeights[id];
    if (rect == null ||
        measurement == null ||
        (rect.width - measurement.width).abs() > 0.01) {
      return null;
    }
    final height = math.max(rect.height, measurement.height);
    return Rect.fromLTWH(
      rect.left.toDouble(),
      rect.top.toDouble(),
      rect.width.toDouble(),
      height.toDouble(),
    );
  }

  /// The measured task-card portions inside a selected unit. Groups may
  /// contain task cards whose natural height extends their stored group rect.
  Rect? measuredTaskCardBoundsWithin(String id) {
    final layout = this.layout;
    if (layout?.kindOf(id) == 'task_card') {
      return measuredTaskCardBoundsOf(id);
    }
    if (layout?.kindOf(id) != 'group') return null;
    Rect? area;
    for (final member in layout!.withDescendants(id)) {
      final measured = measuredTaskCardBoundsOf(member);
      if (measured != null) {
        area = area == null ? measured : area.expandToInclude(measured);
      }
    }
    return area;
  }

  /// The areas that a new object keeps clear of although the editor rules
  /// let it cover them (annotations#72): every top-level drawing, and every
  /// measured task card with the part that wraps past its stored frame.
  List<Rect> placementObstacles() {
    final layout = this.layout;
    if (layout == null) return const [];
    return [
      for (final unit in layout.units)
        if (layout.isDrawing(unit))
          ?_pageRectOf(layout.rectOf(unit))
        else
          ?measuredTaskCardBoundsWithin(unit),
    ];
  }

  /// Whether moving the units of [ids] by [dx], [dy] puts a task card that
  /// wraps past its stored frame over another object, or an object over such
  /// a card (annotations#72). The editor rules see only the stored frames and
  /// decide every other overlap. Drawings never collide.
  bool moveCoversWrappedTaskCard(Iterable<String> ids, num dx, num dy) {
    final layout = this.layout;
    if (layout == null || _measuredTaskCardHeights.isEmpty) return false;
    final moved = {for (final id in ids) ?layout.unitOf(id)};
    final shift = Offset(dx.toDouble(), dy.toDouble());
    ({Rect stored, Rect shown})? frameOf(String unit, Offset by) {
      if (layout.isDrawing(unit)) return null;
      final stored = _pageRectOf(layout.rectOf(unit));
      if (stored == null) return null;
      final measured = measuredTaskCardBoundsWithin(unit);
      final shown = measured == null
          ? stored
          : stored.expandToInclude(measured);
      return (stored: stored.shift(by), shown: shown.shift(by));
    }

    final others = [
      for (final unit in layout.units)
        if (!moved.contains(unit)) ?frameOf(unit, Offset.zero),
    ];
    for (final unit in moved) {
      final a = frameOf(unit, shift);
      if (a == null) continue;
      for (final b in others) {
        if (a.shown == a.stored && b.shown == b.stored) continue;
        if (overlapsCells(a.shown, b.shown)) return true;
      }
    }
    return false;
  }

  static Rect? _pageRectOf(EditorRect? r) => r == null
      ? null
      : Rect.fromLTRB(
          r.left.toDouble(),
          r.top.toDouble(),
          r.right.toDouble(),
          r.bottom.toDouble(),
        );

  /// Uses the visible task-card geometry for pointer hit testing while
  /// retaining the document layout for every other object.
  String? hitAt(InkVec point, SelectionTool selectionTool) {
    final layout = this.layout;
    if (layout == null) return null;
    return selector.hitIn(
      layout,
      point,
      selectionTool,
      hitTestOverride: selectionTool == SelectionTool.type
          ? (id, at) => measuredTaskCardBoundsOf(
              id,
            )?.contains(Offset(at.x.toDouble(), at.y.toDouble()))
          : null,
    );
  }

  /// The stored background, or [PaperGuides.blank] for a kind unknown to
  /// this app.
  PaperGuides get storedGuides => page.guidesOf(document) ?? PaperGuides.blank;

  /// The background to draw: the preview while a control is dragged.
  PaperGuides get guides => preview.value ?? storedGuides;

  // Edits ----------------------------------------------------------------

  /// Runs one edit of a tool. An accepted result becomes the document (one
  /// Undo step in Notes) and goes to autosave; a rejected one changes
  /// nothing and keeps its operation in the decision.
  EditDecision apply(HistoryCommand command, EditBuilder edit) {
    if (!editingEnabled) {
      return session.rules.rejectEditor(document, 'editing_disabled');
    }
    final s = session;
    final decision = switch (s) {
      NotesEditor() => s.apply(command, edit),
      InstantEditor() => s.apply(edit),
    };
    if (decision.accepted) _changed();
    return decision;
  }

  /// Notes Undo and Redo (B2 G2); Instant has neither.
  bool get hasHistory => session is NotesEditor;
  bool get canUndo => switch (session) {
    final NotesEditor notes => notes.canUndo,
    _ => false,
  };
  bool get canRedo => switch (session) {
    final NotesEditor notes => notes.canRedo,
    _ => false,
  };

  void undo() {
    if (session case final NotesEditor notes when notes.undo().moved) {
      _changed();
    }
    _notice(true);
  }

  void redo() {
    if (session case final NotesEditor notes when notes.redo().moved) {
      _changed();
    }
    _notice(false);
  }

  /// Keeps an edit that a tool committed to [session] itself: the live text
  /// editor commits through its text binding (annotations#27).
  void edited() {
    if (editingEnabled) _changed();
  }

  static String _contentJobItemId(String jobId) {
    final encoded =
        'content-job-${base64Url.encode(utf8.encode(jobId)).replaceAll('=', '')}';
    if (utf8.encode(encoded).length <= 64) return encoded;
    final digest = base64Url
        .encode(sha256.convert(utf8.encode(jobId)).bytes)
        .replaceAll('=', '');
    return 'content-job-$digest';
  }

  /// Inserts a reviewed content-job result as one ordinary text item.
  /// Repeating the same job is idempotent by its stable local item id.
  bool insertContentJobText(String jobId, String text) =>
      insertTextPart(_contentJobItemId(jobId), text);

  bool insertTextPart(String id, String text) {
    final paper = _paper;
    final cleanText = sanitizePlainTextString(text);
    if (!editingEnabled || paper == null || cleanText.trim().isEmpty) {
      return false;
    }
    final layout = DocumentLayout.of(document);
    if (layout?.ids.contains(id) == true) return true;
    final pageBottom = layout?.boundsOf(layout.units)?.bottom ?? 0;
    final engine = QuillTextEngine(style: textStyle);
    final width = math.min(settings.textBlockWidth, paper.page.width);
    final place = const TextBlocks().place(
      session.rules,
      document,
      id: id,
      x: 0,
      y: pageBottom + 24,
      width: width,
      minWidth: settings.minTextBlockWidth,
      lineHeight: (w) => engine.measureHeight(const [], w),
    );
    if (place == null) return false;
    final spans = <Map<String, Object?>>[
      {'text': cleanText},
    ];
    final height = engine.measureHeight(spans, place.width);
    final item = <String, Object?>{
      'id': id,
      'kind': 'text',
      'x': place.x,
      'y': place.y,
      'width': place.width,
      'height': height,
      'spans': spans,
    };
    final accepted = apply(
      HistoryCommand(CommandKind.paste),
      (rules, current) => rules.check(current, {'op': 'add', 'item': item}),
    ).accepted;
    if (accepted) {
      revealRect(
        Rect.fromLTWH(
          place.x.toDouble(),
          place.y.toDouble(),
          place.width.toDouble(),
          height.toDouble(),
        ),
      );
    }
    return accepted;
  }

  /// Replace only the subtitle data on the same revision of the recording.
  bool saveVoiceCues(
    Map<String, Object?> expected,
    List<Map<String, Object?>> cues,
  ) {
    if (isDisposed || !editingEnabled || !hasHistory || controlsLocked) {
      return false;
    }
    final data = document.toJson();
    final key = document is TypedDocument ? 'blocks' : 'items';
    final items = data[key] as List;
    final index = items.indexWhere((item) => item['id'] == expected['id']);
    if (index < 0) return false;
    final old = items[index] as Map<String, Object?>;
    if (old['restricted'] == true ||
        old['file_id'] != expected['file_id'] ||
        old['voice_cues'] is! List ||
        jsonEncode(old['voice_cues']) != jsonEncode(expected['voice_cues'])) {
      return false;
    }
    // The editor can correct words; it cannot change model timestamps.
    final original = old['voice_cues'] as List;
    if (original.isNotEmpty) {
      if (original.length != cues.length) return false;
      for (var i = 0; i < original.length; i++) {
        final part = original[i];
        if (part is! Map ||
            part['start_ms'] != cues[i]['start_ms'] ||
            part['end_ms'] != cues[i]['end_ms']) {
          return false;
        }
      }
    }
    if (jsonEncode(original) == jsonEncode(cues)) return true;
    final replacement = {...old, 'voice_cues': cues};
    return apply(HistoryCommand(CommandKind.card), (rules, doc) {
      if (doc is PaperDocument) {
        return rules.check(doc, {'op': 'replace', 'item': replacement});
      }
      return rules.check(
        NoteDocument.fromJson({
          ...data,
          key: [...items.take(index), replacement, ...items.skip(index + 1)],
        }, schema: doc.schema),
      );
    }).accepted;
  }

  /// Persist one standalone table; repeated local-save retries replace its stable ID.
  Future<void> saveStandaloneTable(
    Map<String, Object?> proposed, {
    bool placeAtEnd = false,
  }) async {
    if (_disposed ||
        !editingEnabled ||
        session is! NotesEditor ||
        document is! OriginalDocument) {
      throw const FormatException('tableScopeExpired');
    }
    final paper = document as OriginalDocument;
    final id = proposed['id'];
    final existing = paper.itemsJson
        .where((item) => item['id'] == id)
        .firstOrNull;
    final obstacles = <Rect>[
      for (final unit in layout?.units ?? <String>[])
        if (unit != id)
          if (layout!.rectOf(unit) case final rect?)
            Rect.fromLTRB(
              rect.left.toDouble(),
              rect.top.toDouble(),
              rect.right.toDouble(),
              rect.bottom.toDouble(),
            ),
      ...placementObstacles(),
    ];
    final width =
        existing?['width'] as num? ??
        EditorGrid.floor(math.min(800, paper.page.width));
    final height = EditorGrid.ceil(proposed['height'] as num);
    final x = existing?['x'] as num? ?? 0;
    var y =
        existing?['y'] as num? ??
        EditorGrid.ceil(math.max(0, view.value?.visiblePage.top ?? 0));
    if (placeAtEnd) {
      y = EditorGrid.ceil(
        obstacles.fold<double>(
              0,
              (bottom, rect) => math.max(bottom, rect.bottom),
            ) +
            24,
      );
    }
    if (existing == null || placeAtEnd) {
      // Find a free position from the visible page downwards. Paper grows
      // with content; a large import does not have to fit in the viewport.
      // Existing content, including ink and wrapped cards, never moves.
      for (var attempt = 0; attempt <= obstacles.length; attempt++) {
        final area = Rect.fromLTWH(
          x.toDouble(),
          y.toDouble(),
          width.toDouble(),
          height.toDouble(),
        );
        final overlaps = obstacles
            .where((rect) => overlapsCells(area, rect))
            .toList();
        if (overlaps.isEmpty) break;
        y = EditorGrid.ceil(
          overlaps.fold<double>(
                y.toDouble(),
                (bottom, rect) => math.max(bottom, rect.bottom),
              ) +
              24,
        );
      }
    }
    final item = <String, Object?>{
      ...proposed,
      'x': x,
      'y': y,
      'width': width,
      'height': height,
    };
    final decision = apply(HistoryCommand(CommandKind.paste), (rules, current) {
      final upgraded = current.schema.version >= 2
          ? current
          : NoteDocument.fromJson(
              current.toJson(),
              schema: DocumentSchema('note-original', 2),
            );
      return rules.check(
        upgraded,
        existing == null
            ? {'op': 'add', 'item': item}
            : {'op': 'replace', 'item': item},
      );
    });
    if (!decision.accepted) {
      throw FormatException(
        decision.error?.rule == EditorRule.documentSchema
            ? 'tableInvalidData'
            : 'tablePlacementRejected',
        '${decision.error?.rule}/${decision.error?.code}',
      );
    }
    await autosave.flush();
    if (_disposed || autosave.state.value != SaveState.saved) {
      throw const FormatException('tableSaveFailed');
    }
  }

  String? _editingText;

  /// The text item open in the live editor. The content layer leaves it
  /// out, so its text is drawn once.
  String? get editingText => _editingText;
  set editingText(String? id) {
    if (id == _editingText) return;
    _editingText = id;
    notifyListeners();
  }

  /// Picks a background. A pattern keeps the spacing and visibility that
  /// the current background has; blank removes them.
  EditDecision pickPattern(PaperPattern pattern) {
    final current = storedGuides;
    return setGuides(
      PaperGuides.pick(
        pattern,
        from: current.pattern == PaperPattern.blank ? null : current,
        settings: settings,
      ),
    );
  }

  /// Shows [guides] without saving, while a control is dragged.
  void previewGuides(PaperGuides guides) => preview.value = guides;

  /// Saves the background [guides] as one page change.
  EditDecision setGuides(PaperGuides guides) {
    preview.value = null;
    if (!editingEnabled) {
      return session.rules.rejectEditor(document, 'editing_disabled');
    }
    if (guides == storedGuides) {
      notifyListeners();
      return session.rules.check(document);
    }
    final decision = page.setGuides(session, guides);
    if (decision.accepted) _changed();
    return decision;
  }

  /// Sets the selection (annotations#32 calls it from its gestures).
  void select(ObjectSelection value) =>
      selection.value = selector.prune(document, value);

  void _changed() {
    _height = null;
    _layout = null;
    _currentPage = _currentPage.clamp(0, math.max(0, a2PagesCount - 1)).toInt();
    selection.value = selector.prune(document, selection.value);
    if (hover.value != null && layout?.unitOf(hover.value!) == null) {
      hover.value = null;
    }
    autosave.edited(
      LocalNoteDraft(
        id: noteId,
        schema: document.schema,
        document: document,
        title: title,
      ),
    );
    final v = view.value;
    // A locked view never follows an edit (B8).
    if (v != null && !_locked) view.value = _clamped(v.scroll, v.zoom, v.size);
    notifyListeners();
  }

  /// Shows a room document that came from the server (annotations#44).
  /// Returns false while a gesture holds the page or a stroke is being
  /// drawn: the caller tries again later, so an unfinished gesture is never
  /// mixed with a shared change. Not a local edit: nothing is shared back.
  bool receive(InstantRoomDocument next, {bool force = false}) {
    if (!force && (holding || activeInk.value != null)) return false;
    if (force) {
      holding = false;
      activeInk.value = null;
      preview.value = null;
    }
    final editor = session;
    if (editor is! InstantEditor) return false;
    editor.receive(next);
    _height = null;
    _layout = null;
    _currentPage = _currentPage.clamp(0, math.max(0, a2PagesCount - 1)).toInt();
    selection.value = selector.prune(document, selection.value);
    if (hover.value != null && layout?.unitOf(hover.value!) == null) {
      hover.value = null;
    }
    notifyListeners();
    return true;
  }

  /// Saves again after a failure.
  Future<void> retrySave() => autosave.retry();

  final List<VoidCallback> _beforeFlush = [];

  /// Registers a callback that commits pending UI/editor state before flush.
  void registerBeforeFlush(VoidCallback callback) {
    if (!_beforeFlush.contains(callback)) _beforeFlush.add(callback);
  }

  /// Unregisters a previously registered pre-flush callback.
  void unregisterBeforeFlush(VoidCallback callback) {
    _beforeFlush.remove(callback);
  }

  /// Commits pending editor buffers and flushes autosave.
  Future<void> flushAll() async {
    for (final callback in List<VoidCallback>.of(_beforeFlush)) {
      callback();
    }
    await autosave.flush();
  }

  /// Saves the pending edit before the note closes.
  Future<void> close() => flushAll();

  // View -----------------------------------------------------------------

  /// The zoom that shows the whole page width, at most 1.
  double fitZoom(Size size) =>
      ((size.width - 2 * settings.deskMargin - _insets.horizontal) /
              math.max(pageWidth, 1))
          .clamp(settings.minZoom, 1.0);

  /// The view for a viewport of [size]. The first size shows the top of the
  /// page at the fit zoom. A later size (window resize, rotation) keeps the
  /// zoom and the page point at the center (B8). Content never moves.
  /// Screen space that a docked toolbar takes at the edges (annotations#31).
  /// The page keeps clear of it, so every part of the page stays reachable.
  EdgeInsets get toolbarInsets => _insets;
  EdgeInsets _insets = EdgeInsets.zero;
  Size? _toolbarInsetsSize;
  set toolbarInsets(EdgeInsets value) {
    final before = _insets;
    final v = view.value;
    _insets = value;
    // A locked paper stays where it is (B8): only the toolbar moves.
    if (v == null) return;
    final previousSize = _toolbarInsetsSize;
    final resized = previousSize != null && previousSize != v.size;
    _toolbarInsetsSize = v.size;
    if (value == before) return;
    // layoutView already preserves the central page point after a resize. Do
    // not apply a second translation for the new toolbar extent.
    if (_locked || resized) return;
    // The page moves by the room the toolbar takes or gives back.
    final shift = Offset(value.left - before.left, value.top - before.top);
    view.value = _clamped(v.scroll - shift / v.zoom, v.zoom, v.size);
  }

  PaperView viewFor(Size size) {
    final v = view.value;
    if (v == null) {
      final zoom = fitZoom(size);
      final minY = activePageRange?.minY ?? 0.0;
      return _clamped(
        Offset(0, minY - (settings.deskMargin + _insets.top) / zoom),
        zoom,
        size,
      );
    }
    if (v.size == size) return v;
    final center = v.scroll + Offset(v.size.width, v.size.height) / 2 / v.zoom;
    return _clamped(
      center - Offset(size.width, size.height) / 2 / v.zoom,
      v.zoom,
      size,
    );
  }

  /// Gives the view its viewport (see [viewFor]).
  void layoutView(Size size) => view.value = viewFor(size);

  /// Sets the zoom; the page point under [focal] (screen) stays in place.
  void zoomTo(double zoom, {Offset? focal}) {
    final v = view.value;
    if (v == null || navigationBlocked) return;
    final z = zoom.clamp(settings.minZoom, settings.maxZoom);
    final f = focal ?? Offset(v.size.width, v.size.height) / 2;
    final point = v.toPage(f);
    view.value = _clamped(point - f / z, z, v.size);
  }

  void zoomBy(double factor, {Offset? focal}) {
    final v = view.value;
    if (v != null) zoomTo(v.zoom * factor, focal: focal);
  }

  void zoomIn() => zoomBy(settings.zoomStep);
  void zoomOut() => zoomBy(1 / settings.zoomStep);

  bool get canZoomIn => (view.value?.zoom ?? 0) < settings.maxZoom - 1e-9;
  bool get canZoomOut => (view.value?.zoom ?? 0) > settings.minZoom + 1e-9;

  /// Moves the view by [delta] screen pixels (positive moves the page up and
  /// left, as a scroll does). Returns false at the page edge.
  bool scrollBy(Offset delta) {
    final v = view.value;
    if (v == null || navigationBlocked) return false;
    final next = _clamped(v.scroll + delta / v.zoom, v.zoom, v.size);
    if (next == v) return false;
    view.value = next;
    return true;
  }

  /// Height of the software keyboard covering the bottom of the viewport in
  /// screen pixels (used by [revealRect] and scroll clamping so active text
  /// stays reachable on iPadOS/mobile browsers).
  double _keyboardBottomInset = 0;
  double get keyboardBottomInset => _keyboardBottomInset;
  set keyboardBottomInset(double value) {
    final next = value > 0 && value.isFinite ? value : 0.0;
    if (next == _keyboardBottomInset) return;
    _keyboardBottomInset = next;
    final v = view.value;
    if (v != null && !_locked) {
      view.value = _clamped(v.scroll, v.zoom, v.size);
    }
    notifyListeners();
  }

  /// Scrolls the viewport smoothly so [rect] (in page units) is visible inside
  /// the safe area clear of docked toolbars and any software keyboard.
  /// Respects view lock (`_locked`).
  void revealRect(Rect rect, {EdgeInsets? safeInsets}) {
    final v = view.value;
    if (v == null || _locked) return;
    if (_pageMode == PaperPageMode.a2Horizontal && a2SinglePageHeight > 0) {
      final targetPage = (rect.top / a2SinglePageHeight)
          .floor()
          .clamp(0, math.max(0, a2PagesCount - 1))
          .toInt();
      if (targetPage != _currentPage) {
        _currentPage = targetPage;
      }
    }
    final insets =
        safeInsets ??
        EdgeInsets.fromLTRB(
          _insets.left,
          _insets.top,
          _insets.right,
          _insets.bottom + _keyboardBottomInset,
        );
    final rawLeft = v.scroll.dx + insets.left / v.zoom;
    final rawTop = v.scroll.dy + insets.top / v.zoom;
    final rawRight = v.scroll.dx + (v.size.width - insets.right) / v.zoom;
    final rawBottom = v.scroll.dy + (v.size.height - insets.bottom) / v.zoom;
    final hasSafeArea = rawRight > rawLeft && rawBottom > rawTop;
    final visible = hasSafeArea
        ? Rect.fromLTRB(rawLeft, rawTop, rawRight, rawBottom)
        : v.visiblePage;
    const margin = 24.0;
    var dx = 0.0;
    var dy = 0.0;
    if (rect.width + 2 * margin > visible.width) {
      if (rect.left - margin < visible.left) {
        dx = rect.left - margin - visible.left;
      }
    } else if (rect.left - margin < visible.left) {
      dx = rect.left - margin - visible.left;
    } else if (rect.right + margin > visible.right) {
      dx = rect.right + margin - visible.right;
    }
    if (rect.height + 2 * margin > visible.height) {
      if (rect.bottom + margin > visible.bottom) {
        dy = rect.bottom + margin - visible.bottom;
      }
    } else if (rect.top - margin < visible.top) {
      dy = rect.top - margin - visible.top;
    } else if (rect.bottom + margin > visible.bottom) {
      dy = rect.bottom + margin - visible.bottom;
    }
    if (dx == 0 && dy == 0) return;
    final next = _clamped(v.scroll + Offset(dx, dy), v.zoom, v.size);
    if (next != v) view.value = next;
  }

  PaperView _clamped(Offset scroll, double zoom, Size size) {
    final d = settings.deskMargin;
    final left = (d + _insets.left) / zoom, right = (d + _insets.right) / zoom;
    final top = (d + _insets.top) / zoom,
        bottom = (d + _insets.bottom + _keyboardBottomInset) / zoom;
    final vw = size.width / zoom, vh = size.height / zoom;
    final w = pageWidth;
    final range = activePageRange;
    final minY = range?.minY ?? 0.0;
    final maxY = range?.maxY ?? pageHeight;
    final double x = w + left + right <= vw
        ? -(left + (vw - left - right - w) / 2)
        : scroll.dx.clamp(-left, w + right - vw);
    final double y = scroll.dy.clamp(
      minY - top,
      math.max(minY - top, maxY + bottom - vh),
    );
    return PaperView(zoom: zoom, scroll: Offset(x, y), size: size);
  }

  // Pointer --------------------------------------------------------------

  /// A hovering pointer at [screen]. Touch never hovers.
  void hoverAt(Offset screen, PointerDeviceKind kind) {
    pointer.value = kind;
    final v = view.value;
    final l = layout;
    if (v == null || l == null || kind == PointerDeviceKind.touch) {
      hover.value = null;
      return;
    }
    final p = v.toPage(screen);
    hover.value = hitAt(InkVec(p.dx, p.dy), tool);
  }

  void endHover() => hover.value = null;

  /// Records the device of a pointer that touches the page.
  void pointerDown(PointerDeviceKind kind) {
    pointer.value = kind;
    if (kind == PointerDeviceKind.touch) hover.value = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _beforeFlush.clear();
    lifetimeRevision.value++;
    unawaited(_playRequests.close());
    lifetimeRevision.dispose();
    _taskCardWidthMeasurements.clear();
    _measuredTaskCardHeights.clear();
    view.dispose();
    hover.dispose();
    selection.dispose();
    pointer.dispose();
    activeInk.dispose();
    preview.dispose();
    _noticeTimer?.cancel();
    historyNotice.dispose();
    files.dispose();
    super.dispose();
  }
}
