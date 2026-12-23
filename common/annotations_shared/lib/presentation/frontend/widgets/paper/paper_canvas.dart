import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../../../domain/services/object_selection.dart';
import '../../../../domain/services/paper_page.dart' show PaperPageMode;
import '../../components/paper_control.dart';
import '../../components/paper_guides.dart';
import '../../components/tokens.dart';
import '../../handlers/draw_handler.dart';
import '../../handlers/paper_handler.dart';
import 'paper_layers.dart';

/// The long paper page in document coordinates (B1.1). Zoom and pan change
/// only the [PaperHandler.view]; the document positions stay as stored.
///
/// Navigation input: the wheel scrolls (Shift for sideways), Ctrl or Cmd
/// with the wheel zooms at the pointer, a trackpad pans and pinches, touch
/// pans with one finger and pinches with two, Ctrl or Cmd with + and -
/// zooms. A mouse drag and the pen never move the page: they are kept for
/// selection (annotations#32) and writing (annotations#28).
///
/// [input] gets every pointer event of the page (the Draw mode pens and
/// shapes). A stroke in progress blocks navigation (B8).
///
/// [foreground] is the hook for widgets placed on the page by later tools
/// (a live text editor, cards); it gets the current view. [onTap] gets a
/// click or tap on the page that no foreground widget took, in screen
/// pixels of the canvas.
class PaperCanvas extends StatefulWidget {
  final PaperHandler handler;
  final Widget Function(BuildContext context, PaperView view)? foreground;
  final void Function(Offset local, Offset global)? onTap;
  final PaperInput? input;

  /// Keys of the page before its own zoom keys (the selection shortcuts).
  final KeyEventResult Function(KeyEvent event)? onKey;

  /// A wheel at a screen point before the page scrolls: true when a block
  /// took it (a CSV table scrolls inside, annotations#34).
  final bool Function(Offset local, Offset delta)? onWheel;
  final FocusNode? focusNode;

  /// The page rectangle of the currently open text block, including a newly
  /// placed empty block that is not stored in the document layout yet.
  final Rect? Function()? openTextRect;

  /// Let the surrounding public reader scroll when a complete sheet is visible.
  final bool scrollPageAtFit;
  const PaperCanvas({
    this.scrollPageAtFit = false,
    super.key,
    required this.handler,
    this.foreground,
    this.onTap,
    this.input,
    this.onKey,
    this.onWheel,
    this.focusNode,
    this.openTextRect,
  });

  @override
  State<PaperCanvas> createState() => _PaperCanvasState();
}

class _PaperCanvasState extends State<PaperCanvas>
    with SingleTickerProviderStateMixin {
  PaperHandler get handler => widget.handler;
  late final cache = ContentCache(
    textStyle: handler.textStyle,
    files: handler.files,
  );
  late final Ticker _fling;
  FrictionSimulation? _flingX, _flingY;
  Offset _flingLast = Offset.zero;
  Offset? _lastFocal;
  double _lastScale = 1;

  /// True when a stroke blocked this gesture: it ends without momentum.
  bool _blocked = false;

  /// True for a finger gesture while finger navigation is off.
  bool _fingerOff = false;

  /// True for a single-finger touch gesture started inside the open text block.
  bool _inTextBlock = false;
  final Set<int> _activeTouches = <int>{};

  bool _isInsideOpenText(Offset local) {
    final openId = handler.editingText;
    final view = handler.view.value;
    if (openId == null || view == null) return false;
    final rect = widget.openTextRect?.call() ?? _layoutRectOf(openId);
    if (rect == null) return false;
    final padPage = handler.settings.framePadding / view.zoom;
    return rect.inflate(padPage).contains(view.toPage(local));
  }

  Rect? _layoutRectOf(String id) {
    final r = handler.layout?.rectOf(id);
    return r == null
        ? null
        : Rect.fromLTRB(
            r.left.toDouble(),
            r.top.toDouble(),
            r.right.toDouble(),
            r.bottom.toDouble(),
          );
  }

  @override
  void initState() {
    super.initState();
    _fling = createTicker(_flingTick);
    handler.addListener(_documentChanged);
    handler.files.addListener(_documentChanged);
  }

  @override
  void didUpdateWidget(PaperCanvas old) {
    super.didUpdateWidget(old);
    if (old.handler != handler) {
      old.handler.removeListener(_documentChanged);
      handler.addListener(_documentChanged);
    }
  }

  @override
  void dispose() {
    _activeTouches.clear();
    handler.removeListener(_documentChanged);
    handler.files.removeListener(_documentChanged);
    _fling.dispose();
    cache.dispose();
    super.dispose();
  }

  void _documentChanged() => setState(() {});

  // Navigation ----------------------------------------------------------

  bool get _scrollOuterPage {
    final v = handler.view.value;
    return widget.scrollPageAtFit &&
        v != null &&
        (handler.locked || v.zoom <= handler.fitZoom(v.size) + 0.0001);
  }

  void _signal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (_scrollOuterPage &&
        !HardwareKeyboard.instance.isControlPressed &&
        !HardwareKeyboard.instance.isMetaPressed) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      final scroll = e as PointerScrollEvent;
      final keys = HardwareKeyboard.instance;
      if (!keys.isControlPressed &&
          !keys.isMetaPressed &&
          (widget.onWheel?.call(scroll.localPosition, scroll.scrollDelta) ??
              false)) {
        return;
      }
      if (keys.isControlPressed || keys.isMetaPressed) {
        handler.zoomBy(
          math.exp(-scroll.scrollDelta.dy * handler.settings.wheelZoomRate),
          focal: scroll.localPosition,
        );
      } else if (keys.isShiftPressed) {
        handler.scrollBy(Offset(scroll.scrollDelta.dy, scroll.scrollDelta.dx));
      } else {
        handler.scrollBy(scroll.scrollDelta);
      }
    });
  }

  void _scaleStart(ScaleStartDetails d) {
    _fling.stop();
    _fingerOff = d.kind == PointerDeviceKind.touch && !handler.fingerNavigation;
    _lastFocal = d.localFocalPoint;
    _lastScale = 1;
    _blocked = handler.navigationBlocked;
    _inTextBlock =
        d.kind == PointerDeviceKind.touch &&
        d.pointerCount < 2 &&
        _activeTouches.length < 2 &&
        _isInsideOpenText(d.localFocalPoint);
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    if (_fingerOff) return;
    if (handler.navigationBlocked) {
      _blocked = true;
      return;
    }
    if (_blocked) {
      // Allow two fingers to take over after cancelling a finger stroke or
      // selection drag (which clears navigationBlocked).
      if (d.pointerCount >= 2) {
        _blocked = false;
        _lastFocal = d.localFocalPoint;
        _lastScale = d.scale > 0 ? d.scale : 1;
      }
      return;
    }
    if (_inTextBlock && d.pointerCount < 2) return;
    final last = _lastFocal ?? d.localFocalPoint;
    if (d.scale != _lastScale && d.scale > 0) {
      handler.zoomBy(d.scale / _lastScale, focal: d.localFocalPoint);
      _lastScale = d.scale;
    }
    handler.scrollBy(last - d.localFocalPoint);
    _lastFocal = d.localFocalPoint;
  }

  void _scaleEnd(ScaleEndDetails d) {
    _lastFocal = null;
    final inText = _inTextBlock;
    _inTextBlock = false;
    final v = d.velocity.pixelsPerSecond;
    if (_fingerOff ||
        inText ||
        d.pointerCount > 1 ||
        _activeTouches.length > 1 ||
        handler.navigationBlocked ||
        _blocked) {
      return;
    }
    if (handler.pageMode == PaperPageMode.a2Horizontal &&
        v.dx.abs() > 650 &&
        v.dx.abs() > v.dy.abs() * 1.6) {
      if (v.dx < 0) {
        handler.nextPage();
      } else {
        handler.previousPage();
      }
      return;
    }
    if (v.distance < 50) return;
    final friction = handler.settings.flingFriction;
    _flingX = FrictionSimulation(friction, 0, -v.dx);
    _flingY = FrictionSimulation(friction, 0, -v.dy);
    _flingLast = Offset.zero;
    _fling.start();
  }

  void _flingTick(Duration elapsed) {
    final t = elapsed.inMicroseconds / 1e6;
    final x = _flingX!, y = _flingY!;
    final now = Offset(x.x(t), y.x(t));
    final moved = handler.scrollBy(now - _flingLast);
    _flingLast = now;
    if (!moved || (x.isDone(t) && y.isDone(t))) _fling.stop();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (widget.onKey?.call(event) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final key = event.logicalKey;
    if (handler.pageMode != PaperPageMode.infinite &&
        handler.editingText == null &&
        !keys.isControlPressed &&
        !keys.isMetaPressed) {
      if (key == LogicalKeyboardKey.pageDown ||
          (keys.isAltPressed && key == LogicalKeyboardKey.arrowRight)) {
        handler.nextPage();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.pageUp ||
          (keys.isAltPressed && key == LogicalKeyboardKey.arrowLeft)) {
        handler.previousPage();
        return KeyEventResult.handled;
      }
    }
    if (!keys.isControlPressed && !keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.equal ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd) {
      handler.zoomIn();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract) {
      handler.zoomOut();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Layers --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final paper = PaperColors.of(c);
    cache.update(handler.document, c);
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        // A new viewport paints at once with its view; the handler takes it
        // after the frame, so no listener changes during layout.
        if (handler.view.value?.size != size) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) handler.layoutView(size);
          });
        }
        return Focus(
          focusNode: widget.focusNode,
          autofocus: handler.editingText == null,
          onKeyEvent: _key,
          child: MouseRegion(
            // Draw mode shows a precise pointer over the page.
            cursor: handler.tool == SelectionTool.draw
                ? SystemMouseCursors.precise
                : MouseCursor.defer,
            onHover: (e) => handler.hoverAt(e.localPosition, e.kind),
            onExit: (_) => handler.endHover(),
            child: Listener(
              // A press on a control on the page, such as the Open button
              // of a card, never reaches the page input (annotations#88).
              onPointerDown: (e) {
                if (e.kind == PointerDeviceKind.touch) {
                  _activeTouches.add(e.pointer);
                }
                if (PaperControl.claimed(e.pointer)) return;
                handler.pointerDown(e.kind);
                widget.input?.pointerDown(e);
              },
              onPointerMove: (e) {
                if (!PaperControl.claimed(e.pointer)) {
                  widget.input?.pointerMove(e);
                }
              },
              onPointerUp: (e) {
                _activeTouches.remove(e.pointer);
                if (!PaperControl.claimed(e.pointer)) {
                  widget.input?.pointerUp(e);
                }
              },
              onPointerCancel: (e) {
                _activeTouches.remove(e.pointer);
                if (!PaperControl.claimed(e.pointer)) {
                  widget.input?.pointerCancel(e);
                }
              },
              onPointerSignal: _signal,
              child: RawGestureDetector(
                gestures: {
                  _PaperScaleGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        _PaperScaleGestureRecognizer
                      >(
                        () => _PaperScaleGestureRecognizer(
                          isInsideOpenText: _isInsideOpenText,
                          scrollOuterPage: () => _scrollOuterPage,
                          hasActiveTouch: () => _activeTouches.isNotEmpty,
                          supportedDevices: const {
                            PointerDeviceKind.touch,
                            PointerDeviceKind.trackpad,
                          },
                        ),
                        (r) => r
                          ..onStart = _scaleStart
                          ..onUpdate = _scaleUpdate
                          ..onEnd = _scaleEnd,
                      ),
                  _PaperTapGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        _PaperTapGestureRecognizer
                      >(
                        () => _PaperTapGestureRecognizer(
                          isInsideOpenText: _isInsideOpenText,
                        ),
                        (r) => r.onTapUp = widget.onTap == null
                            ? null
                            : (d) => widget.onTap!(
                                d.localPosition,
                                d.globalPosition,
                              ),
                      ),
                },
                child: ValueListenableBuilder(
                  valueListenable: handler.view,
                  builder: (context, view, _) => _layers(
                    context,
                    view != null && view.size == size
                        ? view
                        : handler.viewFor(size),
                    paper,
                    c,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _layers(
    BuildContext context,
    PaperView view,
    PaperColors paper,
    AppColors c,
  ) {
    Widget layer(String key, CustomPainter painter) => RepaintBoundary(
      key: Key('paper-layer-$key'),
      child: CustomPaint(painter: painter, size: view.size),
    );
    final activeRange = handler.activePageRange;
    final pageClip = activeRange == null
        ? null
        : Rect.fromLTRB(
            0,
            activeRange.minY,
            handler.pageWidth,
            activeRange.maxY,
          );
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          layer(
            'paper',
            PaperLayerPainter(
              view: view,
              guides: handler.guides,
              width: handler.pageWidth,
              height: handler.pageHeight,
              colors: paper,
              settings: handler.settings,
              pageMode: handler.pageMode,
              currentPage: handler.currentPage,
              a2SingleHeight: handler.a2SinglePageHeight,
              a2PagesCount: handler.a2PagesCount,
            ),
          ),
          layer(
            'content',
            ContentLayerPainter(
              view: view,
              cache: cache,
              document: handler.document,
              filesVersion: cache.files?.version ?? 0,
              hidden: handler.editingText,
              inkOnly: false,
              pageClip: pageClip,
            ),
          ),
          if (widget.foreground != null) widget.foreground!(context, view),
          // Stored ink shares the active stroke's plane above live cards. It
          // never claims a pointer; page input remains responsible for writing.
          IgnorePointer(
            child: layer(
              'ink',
              ContentLayerPainter(
                view: view,
                cache: cache,
                document: handler.document,
                filesVersion: cache.files?.version ?? 0,
                inkOnly: true,
                pageClip: pageClip,
              ),
            ),
          ),
          // The layers above the foreground only draw; pointers reach the
          // live editor and its message below them.
          IgnorePointer(
            child: layer(
              'active',
              ActiveInkPainter(view: view, ink: handler.activeInk),
            ),
          ),
          IgnorePointer(
            child: layer(
              'frame',
              FrameLayerPainter(
                view: view,
                hover: handler.hover,
                selection: handler.selection,
                pointer: handler.pointer,
                handler: handler,
                cache: cache,
                document: handler.document,
                colors: c,
                settings: handler.settings,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Keeps single-finger touch taps inside the open text block out of the
/// canvas gesture arena so the live QuillEditor keeps cursor placement and
/// text selection on iPadOS/touch browsers.
final class _PaperTapGestureRecognizer extends TapGestureRecognizer {
  _PaperTapGestureRecognizer({required this.isInsideOpenText});

  final bool Function(Offset localPosition) isInsideOpenText;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.touch &&
        isInsideOpenText(event.localPosition)) {
      return;
    }
    super.addAllowedPointer(event);
  }
}

/// Keeps single-finger touch interactions inside the open text block out of
/// ScaleGestureRecognizer so QuillEditor owns taps, word selection, long-press
/// and handle drags, while keeping two-finger pinch/pan navigation active.
final class _PaperScaleGestureRecognizer extends ScaleGestureRecognizer {
  _PaperScaleGestureRecognizer({
    required this.isInsideOpenText,
    required this.hasActiveTouch,
    required this.scrollOuterPage,
    super.supportedDevices,
  });

  final bool Function(Offset localPosition) isInsideOpenText;
  final bool Function() hasActiveTouch;
  final bool Function() scrollOuterPage;
  final Set<int> _activeTouchPointers = <int>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    final hasOtherTouch = _activeTouchPointers.isNotEmpty || hasActiveTouch();
    if (event.kind == PointerDeviceKind.touch &&
        isInsideOpenText(event.localPosition) &&
        !hasOtherTouch) {
      return;
    }
    if (event.kind == PointerDeviceKind.touch) {
      _activeTouchPointers.add(event.pointer);
    }
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    // Stay in the arena for a pinch, but let the enclosing vertical scroll
    // win a one-finger drag before the paper starts panning.
    if (event is PointerMoveEvent &&
        event.kind == PointerDeviceKind.touch &&
        _activeTouchPointers.length == 1 &&
        scrollOuterPage()) {
      return;
    }
    super.handleEvent(event);
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _activeTouchPointers.remove(event.pointer);
    }
  }

  @override
  void rejectGesture(int pointer) {
    _activeTouchPointers.remove(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _activeTouchPointers.clear();
    super.didStopTrackingLastPointer(pointer);
  }

  @override
  void dispose() {
    _activeTouchPointers.clear();
    super.dispose();
  }
}
