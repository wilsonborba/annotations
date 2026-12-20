/// The flow of typed text blocks on the paper canvas (annotations#27).
///
/// The widgets call this handler; the handler calls the domain: the text
/// blocks service for the free place of a new block, the text item binding
/// for every committed change (type C guard of the editor rules and the one
/// history) and the preferences for the space limit message. The live editor
/// is the text engine adapter (Flutter Quill, annotations#23).
///
/// Space limit feedback (B2.3): a rejected input that does not fit sets
/// [limited] (red block border) and adds one [shakes] tick (the brief
/// shake). The message covers the block area while [messageShown]; OK hides
/// it, Don't show this message again turns it off on this device. The text
/// and the neighbors never change: the rejected input stays in
/// [GuardedQuillController.lastRejection].
library;

import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_quill/flutter_quill.dart'
    show ChangeSource, QuillEditorState, QuillRawEditorState;

import '../../../core/note_limits.dart';
import '../../../dal/local/quill_text_engine.dart';
import '../../../dal/local/text_engine.dart';
import '../../../domain/models/ink.dart';
import '../../../domain/models/note_document.dart';
import '../../../domain/services/editor_rules.dart';
import '../../../domain/services/note_history.dart';
import '../../../domain/services/object_selection.dart';
import '../../../domain/services/preferences.dart';
import '../../../domain/services/text_blocks.dart';
import '../../../domain/services/text_editing.dart';
import 'paper_handler.dart';

/// Space rules whose rejection is the space limit of a text block.
const _spaceRules = {
  EditorRule.blockOverlap,
  EditorRule.groupOverlap,
  EditorRule.pageBounds,
};

class TextHandler extends ChangeNotifier {
  TextHandler({
    required this.paper,
    required this.preferences,
    this.blocks = const TextBlocks(),
    String Function()? newId,
  }) : newId = newId ?? _randomId {
    _lastViewSize = paper.view.value?.size;
    _lastKeyboardInset = paper.keyboardBottomInset;
    paper.addListener(_paperChanged);
    paper.view.addListener(_viewChanged);
    paper.registerBeforeFlush(_commitPendingComposition);
  }

  final PaperHandler paper;
  final Preferences preferences;
  final TextBlocks blocks;
  final String Function() newId;

  /// The engine that measures and lays out text: the paper text style.
  late final engine = QuillTextEngine(style: paper.textStyle);

  /// The id of the text item in the live editor, or null.
  String? get editing => _binding?.itemId;

  GuardedQuillController? _controller;
  TextItemBinding? _binding;
  final editorKey = GlobalKey<QuillEditorState>();
  final focus = FocusNode(debugLabel: 'text block');
  final scroll = ScrollController();

  /// The live editor controller while a block is open.
  GuardedQuillController? get controller => _controller;

  /// True after a blocked input until the next accepted change, OK or the
  /// end of editing: the block border is red.
  bool limited = false;

  /// True while the space limit message covers the block.
  bool messageShown = false;

  /// One tick per blocked input; the editor shakes the block on a new tick
  /// unless a shake is running. Reduced motion does not stop it
  /// (annotations#60).
  final shakes = ValueNotifier(0);

  Rect? _resizePreview;
  bool _resizeValid = true;
  EditDecision? _resizeDecision;
  ResizeAnchor? _resizeAnchor;
  Rect? _resizeStartRect;
  TextBlockPlace? _resizePlace;

  Size? _lastViewSize;
  double _lastKeyboardInset = 0;

  Rect? get resizePreview => _resizePreview;
  bool get resizeValid => _resizeValid;

  void _paperChanged() {
    final keyboard = paper.keyboardBottomInset;
    final keyboardChanged = keyboard != _lastKeyboardInset;
    _lastKeyboardInset = keyboard;
    if (_binding != null && _resizePreview == null) {
      if (keyboardChanged && keyboard > 0) revealBlock();
      notifyListeners();
    }
  }

  void _viewChanged() {
    final nextSize = paper.view.value?.size;
    if (nextSize == _lastViewSize) return;
    _lastViewSize = nextSize;
    if (nextSize != null && _binding != null && _resizePreview == null) {
      revealBlock();
    }
  }

  /// Scrolls the viewport so the active text block stays clear of docked
  /// toolbars and the on-screen keyboard.
  void revealBlock() {
    final openRect = block;
    if (openRect != null) paper.revealRect(openRect);
  }

  // Opening and closing ---------------------------------------------------

  /// A click or tap on the page at [screen] that no editor took. In Type
  /// mode it keeps focus when tapping the already open block, or otherwise
  /// ends the open block, opens the text block there, or starts a new block
  /// on empty paper. [global] places the cursor in a block.
  void tapAt(Offset screen, {Offset? global}) {
    if (!paper.editingEnabled) return;
    final view = paper.view.value;
    if (view == null || paper.tool != SelectionTool.type) return;
    if (paper.document is! PaperDocument) return;
    final p = view.toPage(screen);
    final point = InkVec(p.dx, p.dy);
    final layout = paper.layout;
    if (layout == null) return;
    final openId = editing;
    final openRect = block;
    if (openId != null &&
        ((openRect?.contains(p) ?? false) ||
            blocks.textAt(layout, point) == openId)) {
      if (!focus.hasFocus) focus.requestFocus();
      if (global != null && editorKey.currentState == null) {
        _placeCursor(global);
      }
      return;
    }
    end();
    final id = blocks.textAt(layout, point);
    if (id != null) {
      _open(id, null, cursorGlobal: global);
      return;
    }
    if (!blocks.isEmptyPaper(layout, point)) return;
    final created = newId();
    final place = blocks.place(
      paper.session.rules,
      paper.document,
      id: created,
      x: p.dx,
      y: p.dy,
      width: paper.settings.textBlockWidth,
      minWidth: paper.settings.minTextBlockWidth,
      lineHeight: (width) => engine.measureHeight(const [], width),
    );
    if (place != null) _open(created, place);
  }

  void _open(String id, TextBlockPlace? place, {Offset? cursorGlobal}) {
    final binding = _binding = TextItemBinding(
      paper.session,
      id,
      engine,
      place: place,
    );
    _controller = GuardedQuillController(
      engine: engine,
      binding: _PaperBinding(binding, this),
      onRejected: _rejected,
    )..composingRange = quillComposingRange(editorKey);
    final end = binding.spans.fold<int>(
      0,
      (n, s) => n + (s['text'] as String).length,
    );
    _controller!.updateSelection(
      TextSelection.collapsed(offset: end),
      ChangeSource.local,
    );
    focus.addListener(_focusChanged);
    paper.editingText = id;
    notifyListeners();
    // Request focus synchronously inside the user-activation turn so iPadOS
    // Safari opens the virtual keyboard; keep a post-frame fallback.
    focus.requestFocus();
    _afterFrame(() {
      if (editing != id) return;
      if (!focus.hasFocus) focus.requestFocus();
      if (cursorGlobal != null) _applyCursor(cursorGlobal);
      revealBlock();
    });
  }

  void _applyCursor(Offset global) {
    final c = _controller;
    final offset = quillOffsetAt(editorKey, global);
    if (c == null || offset == null) return;
    c.updateSelection(
      TextSelection.collapsed(offset: offset),
      ChangeSource.local,
    );
  }

  void _placeCursor(Offset global) => _afterFrame(() => _applyCursor(global));

  /// Closes the open block. An open IME composition is committed first.
  void end() {
    final c = _controller;
    if (c == null) return;
    _clearResize();
    c.commitComposition();
    // Close the text input connection while the editor is still mounted so
    // flutter_quill does not fire setState on a defunct element when clearing
    // an active IME composing range during dispose.
    final editable = editorKey.currentState?.editableTextKey.currentState;
    if (editable is QuillRawEditorState && editable.mounted) {
      editable.closeConnectionIfNeeded();
    }
    focus.removeListener(_focusChanged);
    _controller = null;
    _binding = null;
    limited = false;
    messageShown = false;
    paper.editingText = null;
    notifyListeners();
    // The editor leaves the tree in the next frame; then the controller
    // can go.
    _afterFrame(c.dispose);
  }

  // Quill does not report a composition that ends without a text change.
  void _focusChanged() {
    if (!focus.hasFocus) _controller?.commitComposition();
  }

  // Geometry --------------------------------------------------------------

  /// The page rectangle of the open block: the stored item, or the place
  /// and one empty line for a new block.
  Rect? get block {
    final binding = _binding;
    if (binding == null) return null;
    final item = binding.stored;
    if (item != null) {
      final b = item.bounds!;
      return Rect.fromLTWH(
        b.x.toDouble(),
        b.y.toDouble(),
        b.width.toDouble(),
        b.height.toDouble(),
      );
    }
    final place = binding.place!;
    return Rect.fromLTWH(
      place.x.toDouble(),
      place.y.toDouble(),
      place.width.toDouble(),
      engine.measureHeight(const [], place.width).toDouble(),
    );
  }

  /// The page rectangle currently covered by the live editor, including any
  /// uncommitted lines that wrap beyond the stored block height.
  Rect? get renderedBlock {
    final rect = block;
    if (rect == null) return null;
    final box = editorKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.size.height > rect.height) {
      return Rect.fromLTWH(rect.left, rect.top, rect.width, box.size.height);
    }
    return rect;
  }

  // Active corner resize --------------------------------------------------

  void startResize(ResizeAnchor anchor) {
    final current = block;
    if (!paper.editingEnabled || _controller == null || current == null) return;
    _resizeAnchor = anchor;
    _resizeStartRect = current;
    _resizePreview = current;
    _resizeValid = true;
    _resizeDecision = null;
    _resizePlace = null;
    paper.holding = true;
    notifyListeners();
  }

  void updateResize(Offset page) {
    final start = _resizeStartRect;
    final anchor = _resizeAnchor;
    final binding = _binding;
    if (start == null || anchor == null || binding == null) return;
    final fixed = switch (anchor) {
      ResizeAnchor.topLeft => start.topLeft,
      ResizeAnchor.topRight => start.topRight,
      ResizeAnchor.bottomLeft => start.bottomLeft,
      ResizeAnchor.bottomRight => start.bottomRight,
    };
    final pageWidth = paper.pageWidth.toDouble();
    final minWidth = paper.settings.minTextBlockWidth.toDouble();
    final rawWidth = (page.dx - fixed.dx).abs().clamp(minWidth, pageWidth);
    final snappedWidth = EditorGrid.round(rawWidth);
    final item = binding.stored;
    if (item != null) {
      final measured = engine.measureHeight(binding.spans, snappedWidth);
      final decision = paper.session.rules.resize(
        paper.document,
        binding.itemId,
        width: snappedWidth,
        anchor: anchor,
        measuredHeight: measured,
        effectiveFontSize: (_, _) => paper.textStyle.fontSize,
      );
      _resizeDecision = decision;
      if (decision.accepted) {
        final r = DocumentLayout.of(decision.document)?.rectOf(binding.itemId);
        _resizePreview = r != null
            ? Rect.fromLTRB(
                r.left.toDouble(),
                r.top.toDouble(),
                r.right.toDouble(),
                r.bottom.toDouble(),
              )
            : start;
        _resizeValid = true;
      } else {
        final left =
            (fixed.dx == start.left ? fixed.dx : fixed.dx - snappedWidth).clamp(
              0.0,
              math.max(0.0, pageWidth - snappedWidth),
            );
        _resizePreview = Rect.fromLTWH(
          left.toDouble(),
          start.top,
          snappedWidth.toDouble(),
          measured.toDouble(),
        );
        _resizeValid = false;
      }
    } else if (binding.place case final place?) {
      final rawLeft = fixed.dx == start.left
          ? fixed.dx
          : fixed.dx - snappedWidth;
      final clampedLeft = EditorGrid.floor(
        rawLeft.clamp(0.0, math.max(0.0, pageWidth - snappedWidth)),
      );
      final measured = engine.measureHeight(const [], snappedWidth);
      final decision = paper.session.rules.check(paper.document, {
        'op': 'add',
        'item': {
          'id': binding.itemId,
          'kind': 'text',
          'x': clampedLeft,
          'y': place.y,
          'width': snappedWidth,
          'height': measured,
          'spans': const <Object>[],
        },
      });
      _resizeValid = decision.accepted;
      _resizePlace = decision.accepted
          ? TextBlockPlace(clampedLeft, place.y, snappedWidth)
          : null;
      _resizePreview = Rect.fromLTWH(
        clampedLeft.toDouble(),
        place.y.toDouble(),
        snappedWidth.toDouble(),
        measured.toDouble(),
      );
    }
    notifyListeners();
  }

  void endResize() {
    final binding = _binding;
    final valid = _resizeValid;
    final decision = _resizeDecision;
    final nextPlace = _resizePlace;
    _clearResize();
    if (binding != null && valid) {
      if (decision != null && decision.accepted) {
        paper.apply(HistoryCommand(CommandKind.resize), (_, _) => decision);
      } else if (nextPlace != null && binding.place != null) {
        binding.place = nextPlace;
      }
    }
    notifyListeners();
    if (_controller != null) {
      _afterFrame(focus.requestFocus);
    }
  }

  void cancelResize() {
    if (_resizePreview == null && _resizeAnchor == null) return;
    _clearResize();
    notifyListeners();
  }

  void _clearResize() {
    _resizePreview = null;
    _resizeValid = true;
    _resizeDecision = null;
    _resizeAnchor = null;
    _resizeStartRect = null;
    _resizePlace = null;
    paper.holding = false;
  }

  // Space limit -----------------------------------------------------------

  void _rejected(TextCommit rejection) {
    final error = rejection.error;
    if (error is! EditorRuleError || !_spaceRules.contains(error.code)) {
      return;
    }
    limited = true;
    messageShown = preferences.spaceLimitMessage;
    shakes.value++;
    notifyListeners();
  }

  /// OK: the message goes and the text shows again.
  void ok() {
    messageShown = false;
    notifyListeners();
    focus.requestFocus();
  }

  /// Don't show this message again: later blocked input keeps the red
  /// border and the shake without the message.
  void dontShowAgain() {
    preferences.hideSpaceLimitMessage();
    ok();
  }

  void _accepted() {
    if (!paper.editingEnabled) return;
    if (limited || messageShown) {
      limited = false;
      messageShown = false;
    }
    paper.edited();
    revealBlock();
    notifyListeners();
  }

  // Text tools ------------------------------------------------------------

  /// The formatting of the selection, in the stored span fields.
  Map<String, Object?> get format =>
      _controller?.selectionFormat ?? const <String, Object?>{};

  /// Applies [format] to the selection only, as one formatting change that
  /// the type C guard checks (a larger size may not fit).
  void apply(TextFormat format) {
    if (!paper.editingEnabled) return;
    final c = _controller;
    if (c == null) return;
    c.formatSelectionWith(format);
    notifyListeners();
    focus.requestFocus();
  }

  void toggle(String field) {
    final on = format[field] == true;
    apply(switch (field) {
      'bold' => TextFormat.bold(!on),
      'italic' => TextFormat.italic(!on),
      _ => TextFormat.strikethrough(!on),
    });
  }

  /// A size of the Size tool; the base size removes the stored size.
  void size(num value) =>
      apply(TextFormat.size(value == paper.textStyle.fontSize ? null : value));

  /// A color of the Color tool as #RRGGBBAA; null is Automatic.
  void color(String? value) => apply(TextFormat.color(value));

  void _afterFrame(VoidCallback callback) {
    SchedulerBinding.instance.addPostFrameCallback((_) => callback());
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _commitPendingComposition() => _controller?.commitComposition();

  @override
  void dispose() {
    paper.unregisterBeforeFlush(_commitPendingComposition);
    paper.view.removeListener(_viewChanged);
    paper.removeListener(_paperChanged);
    _clearResize();
    final c = _controller;
    _controller = null;
    focus.removeListener(_focusChanged);
    c?.dispose();
    focus.dispose();
    scroll.dispose();
    shakes.dispose();
    super.dispose();
  }
}

/// The text binding of the open block. An accepted change, Undo and Redo
/// reach the paper (autosave, page length, repaint).
final class _PaperBinding implements TextBinding {
  _PaperBinding(this._inner, this._handler);
  final TextItemBinding _inner;
  final TextHandler _handler;

  @override
  TextSpans get spans => _inner.spans;

  @override
  TextCommit commit(TextChange change) {
    final result = _inner.commit(change);
    if (result.accepted) _handler._accepted();
    return result;
  }

  @override
  bool undo() {
    final moved = _inner.undo();
    if (moved) _handler._accepted();
    return moved;
  }

  @override
  bool redo() {
    final moved = _inner.redo();
    if (moved) _handler._accepted();
    return moved;
  }

  @override
  bool get canUndo => _inner.canUndo;

  @override
  bool get canRedo => _inner.canRedo;
}

final _random = math.Random.secure();

String _randomId() =>
    'text-${List.generate(12, (_) => _random.nextInt(36).toRadixString(36)).join()}';
