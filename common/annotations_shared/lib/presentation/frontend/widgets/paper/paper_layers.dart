/// The painted layers of the paper canvas. Each layer repaints only for its
/// own inputs (annotations#26, point 5):
/// - [PaperLayerPainter]: desk, paper and background guides (view, page);
/// - [ContentLayerPainter]: the saved text, ink and blocks (view, document);
/// - [ActiveInkPainter]: the stroke being drawn (view, active stroke only);
/// - [FrameLayerPainter]: hover and selection borders (view, hover,
///   selection, pointer device).
///
/// Content is drawn from the stored values in page units; the canvas is
/// scaled by the view zoom, so a screen size never changes a position.
library;

import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../../../../core/paper_settings.dart';
import '../../../../domain/models/ink.dart';
import '../../../../domain/models/note_document.dart';
import '../../../../domain/services/ink_outline.dart';
import '../../../../domain/services/object_selection.dart';
import '../../../../domain/services/paper_page.dart';
import '../../components/card_layout.dart';
import '../../components/icons.dart';
import '../../components/paper_guides.dart';
import '../../components/tokens.dart';
import '../../handlers/attachment_cache.dart';
import '../../handlers/paper_handler.dart';

/// Paint calls per layer, for the repaint tests and the performance record.
@visibleForTesting
final paperPaintCounts = <String, int>{};

void _count(String layer) =>
    paperPaintCounts[layer] = (paperPaintCounts[layer] ?? 0) + 1;

void _applyView(Canvas canvas, PaperView view) {
  canvas.scale(view.zoom);
  canvas.translate(-view.scroll.dx, -view.scroll.dy);
}

// Paper ------------------------------------------------------------------

class PaperLayerPainter extends CustomPainter {
  PaperLayerPainter({
    required this.view,
    required this.guides,
    required this.width,
    required this.height,
    required this.colors,
    this.settings = const PaperSettings(),
    this.pageMode = PaperPageMode.infinite,
    this.currentPage = 0,
    this.a2SingleHeight = 0,
    this.a2PagesCount = 1,
  });

  final PaperView view;
  final PaperGuides guides;
  final double width, height;
  final PaperColors colors;
  final PaperSettings settings;
  final PaperPageMode pageMode;
  final int currentPage;
  final double a2SingleHeight;
  final int a2PagesCount;

  @override
  void paint(Canvas canvas, Size size) {
    _count('paper');
    canvas.drawRect(Offset.zero & size, Paint()..color = colors.desk);
    canvas.save();
    _applyView(canvas, view);
    final pageLogic = PaperPage(settings: settings);
    if (pageMode == PaperPageMode.infinite || a2SingleHeight <= 0) {
      final paper = Rect.fromLTWH(0, 0, width, height);
      canvas.drawRect(paper, Paint()..color = colors.paper);
      final visible = view.visiblePage.intersect(paper);
      if (!visible.isEmpty) {
        canvas.clipRect(paper);
        paintGuides(
          canvas,
          guides,
          pageLogic.lines(
            guides,
            width: width,
            left: visible.left,
            top: visible.top,
            right: visible.right,
            bottom: visible.bottom,
          ),
          zoom: view.zoom,
          clip: visible,
          color: colors.guide,
          settings: settings,
        );
      }
      canvas.restore();
      return;
    }

    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / math.max(view.zoom, 0.25)
      ..color = colors.guide.withValues(alpha: 0.45);
    if (pageMode == PaperPageMode.a2Horizontal) {
      final sheet = Rect.fromLTWH(
        0,
        currentPage * a2SingleHeight,
        width,
        a2SingleHeight,
      );
      canvas.drawRect(sheet, Paint()..color = colors.paper);
      final visible = view.visiblePage.intersect(sheet);
      if (!visible.isEmpty) {
        canvas.save();
        canvas.clipRect(sheet);
        paintGuides(
          canvas,
          guides,
          pageLogic.lines(
            guides,
            width: width,
            left: visible.left,
            top: visible.top,
            right: visible.right,
            bottom: visible.bottom,
          ),
          zoom: view.zoom,
          clip: visible,
          color: colors.guide,
          settings: settings,
        );
        canvas.restore();
      }
      canvas.drawRect(sheet, borderPaint);
      canvas.restore();
      return;
    }

    // A2 vertical: draw discrete A2 sheets stacked cleanly in canonical coords.
    final gapPaint = Paint()
      ..color = colors.desk
      ..strokeWidth = 4.0 / math.max(view.zoom, 0.25);
    for (var k = 0; k < a2PagesCount; k++) {
      final sheet = Rect.fromLTWH(0, k * a2SingleHeight, width, a2SingleHeight);
      final visible = view.visiblePage.intersect(sheet);
      if (visible.isEmpty) continue;
      canvas.drawRect(sheet, Paint()..color = colors.paper);
      canvas.save();
      canvas.clipRect(sheet);
      paintGuides(
        canvas,
        guides,
        pageLogic.lines(
          guides,
          width: width,
          left: visible.left,
          top: visible.top,
          right: visible.right,
          bottom: visible.bottom,
        ),
        zoom: view.zoom,
        clip: visible,
        color: colors.guide,
        settings: settings,
      );
      canvas.restore();
      canvas.drawRect(sheet, borderPaint);
      if (k > 0) {
        canvas.drawLine(
          Offset(0, k * a2SingleHeight),
          Offset(width, k * a2SingleHeight),
          gapPaint,
        );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(PaperLayerPainter old) =>
      old.view != view ||
      old.guides != guides ||
      old.width != width ||
      old.height != height ||
      old.pageMode != pageMode ||
      old.currentPage != currentPage ||
      old.a2SingleHeight != a2SingleHeight ||
      old.a2PagesCount != a2PagesCount ||
      old.colors.paper != colors.paper ||
      old.colors.guide != colors.guide;
}

// Content ----------------------------------------------------------------

/// The drawing of one item, prepared once per stored state of the item.
final class _Drawing {
  _Drawing(this.json, this.bounds, this.draw, [this.dispose]);
  final Map<String, Object?> json;

  /// The decoded item it was made from: the same object means unchanged.
  DocumentItem? item;

  /// For cards: the file reads it saw ([AttachmentCache.version]).
  int? files;
  final void Function()? dispose;

  /// The visible area in page units, for culling and borders.
  final Rect bounds;
  final void Function(Canvas canvas) draw;
}

/// Prepared drawings of the items of a document. An item whose stored JSON
/// did not change keeps its paths and text layout, so an edit prepares only
/// the changed items.
class ContentCache {
  ContentCache({required this.textStyle, this.files});

  final TextStyle textStyle;

  /// Stored files of the cards (annotations#34); a finished read draws the
  /// cards again.
  final AttachmentCache? files;
  final _byId = <String, _Drawing>{};
  var _order = <_Drawing>[];
  NoteDocument? _document;
  AppColors? _colors;
  int? _filesVersion;

  /// Prepares [document]; cheap when nothing changed.
  void update(NoteDocument document, AppColors colors) {
    if (identical(document, _document) &&
        identical(colors, _colors) &&
        files?.version == _filesVersion) {
      return;
    }
    _filesVersion = files?.version;
    if (!identical(colors, _colors)) _clear();
    _document = document;
    _colors = colors;
    final items = document is PaperDocument
        ? document.items
        : const <DocumentItem>[];
    final next = <String, _Drawing>{};
    final order = <_Drawing>[];
    final version = files?.version;
    for (final item in items) {
      final id = item.id;
      if (id == null) continue;
      var d = _byId[id];
      final fresh = d != null && d.files != null && d.files != version;
      // The same decoded item is unchanged (annotations#62 keeps unchanged
      // items), so a long note does not copy every item on each edit.
      if (d == null || fresh || !identical(d.item, item)) {
        final json = item.toJson();
        // A changed item gets a new drawing; the loop below releases the
        // old one once.
        if (d == null || fresh || !_sameJson(d.json, json)) {
          d = _prepare(item, json, colors);
        }
        d?.item = item;
      }
      if (d == null) continue;
      next[id] = d;
      order.add(d);
    }
    for (final MapEntry(:key, :value) in _byId.entries) {
      if (!identical(next[key], value)) value.dispose?.call();
    }
    _byId
      ..clear()
      ..addAll(next);
    _order = order;
  }

  void _clear() {
    for (final d in _byId.values) {
      d.dispose?.call();
    }
    _byId.clear();
  }

  /// Releases the text layouts.
  void dispose() {
    _clear();
    _order = [];
  }

  /// The drawn area of [id] in page units, or null.
  Rect? boundsOf(String id) => _byId[id]?.bounds;

  int get length => _order.length;

  /// Draws every item that meets [visible] (page units), in item order,
  /// except [hidden] (the text item open in the live editor).
  void paint(Canvas canvas, Rect visible, {String? hidden, bool? inkOnly}) {
    final skip = hidden == null ? null : _byId[hidden];
    for (final d in _order) {
      final ink = d.item is StrokeItem || d.item is ShapeItem;
      if (inkOnly != null && ink != inkOnly) continue;
      if (!identical(d, skip) && d.bounds.overlaps(visible)) d.draw(canvas);
    }
  }

  _Drawing? _prepare(
    DocumentItem item,
    Map<String, Object?> json,
    AppColors colors,
  ) {
    switch (item) {
      case StrokeItem():
        final outline = strokeOutline(item);
        if (outline == null) return null;
        final path = _path(outline.pieces);
        final paint = Paint()..color = Color(outline.argb);
        return _Drawing(
          json,
          path.getBounds(),
          (canvas) => canvas.drawPath(path, paint),
        );
      case ShapeItem():
        final outline = shapeOutline(item);
        if (outline == null) return null;
        final line = _path(outline.line.pieces);
        final linePaint = Paint()..color = Color(outline.line.argb);
        final fill = outline.fill == null
            ? null
            : (Path()..addPolygon([
                for (final v in outline.fill!) Offset(v.x, v.y),
              ], true));
        final fillPaint = outline.fillArgb == null
            ? null
            : (Paint()..color = Color(outline.fillArgb!));
        var bounds = line.getBounds();
        if (fill != null) bounds = bounds.expandToInclude(fill.getBounds());
        return _Drawing(json, bounds, (canvas) {
          if (fill != null && fillPaint != null) {
            canvas.drawPath(fill, fillPaint);
          }
          canvas.drawPath(line, linePaint);
        });
      case PaperTableItem(:final bounds?):
        final rect = _rect(bounds);
        final count = item.rows.length + (item.header ? 1 : 0);
        final rowHeight = rect.height / count;
        final columnWidth = rect.width / item.columns.length;
        final painters = <String, TextPainter>{};
        TextPainter painter(int r, int c) {
          final key = '$r:$c';
          final known = painters.remove(key);
          if (known != null) {
            painters[key] = known;
            return known;
          }
          final header = item.header && r == 0;
          final spans = header
              ? const <TextSpanValue>[]
              : item.rows[r - (item.header ? 1 : 0)].cells[c].spans;
          final p = TextPainter(
            text: TextSpan(
              style: textStyle.copyWith(
                color: colors.text,
                fontSize: math.min(14, rowHeight * .45),
                fontWeight: header ? FontWeight.bold : FontWeight.normal,
              ),
              text: header ? item.columns[c].name : null,
              children: header
                  ? null
                  : [
                      for (final s in spans)
                        TextSpan(text: s.text, style: _inline(s)),
                    ],
            ),
            textDirection: TextDirection.ltr,
            maxLines: 1,
            ellipsis: '…',
          )..layout(maxWidth: math.max(1, columnWidth - 10));
          painters[key] = p;
          if (painters.length > 512) {
            painters.remove(painters.keys.first)?.dispose();
          }
          return p;
        }
        return _Drawing(
          json,
          rect,
          (canvas) {
            final clip = canvas.getLocalClipBounds().intersect(rect);
            if (clip.isEmpty) return;
            final firstRow = ((clip.top - rect.top) / rowHeight).floor().clamp(
              0,
              count - 1,
            );
            final lastRow = ((clip.bottom - rect.top) / rowHeight)
                .floor()
                .clamp(0, count - 1);
            final firstCol = ((clip.left - rect.left) / columnWidth)
                .floor()
                .clamp(0, item.columns.length - 1);
            final lastCol = ((clip.right - rect.left) / columnWidth)
                .floor()
                .clamp(0, item.columns.length - 1);
            for (var r = firstRow; r <= lastRow; r++) {
              for (var c = firstCol; c <= lastCol; c++) {
                final cell = Rect.fromLTWH(
                  rect.left + c * columnWidth,
                  rect.top + r * rowHeight,
                  columnWidth,
                  rowHeight,
                );
                canvas.drawRect(
                  cell,
                  Paint()
                    ..color = item.header && r == 0
                        ? colors.subtle
                        : colors.surface,
                );
                canvas.drawRect(
                  cell,
                  Paint()
                    ..style = PaintingStyle.stroke
                    ..strokeWidth = .5
                    ..color = colors.iconSecondary,
                );
                final p = painter(r, c);
                canvas.save();
                canvas.clipRect(cell.deflate(3));
                p.paint(
                  canvas,
                  Offset(cell.left + 5, cell.top + (rowHeight - p.height) / 2),
                );
                canvas.restore();
              }
            }
          },
          () {
            for (final p in painters.values) {
              p.dispose();
            }
          },
        );
      case TextItem(:final bounds?, :final spans):
        final rect = _rect(bounds);
        final lines = _textLines(spans, rect.width, colors);
        return _Drawing(
          json,
          rect,
          (canvas) {
            var y = rect.top;
            for (final line in lines) {
              line.paint(canvas, Offset(rect.left, y));
              y += line.height;
            }
          },
          () {
            for (final line in lines) {
              line.dispose();
            }
          },
        );
      case StructuredItem(:final bounds?) when isCardKind(json['kind']):
        final rect = _rect(bounds);
        final card = CardLayout(
          json,
          rect.width,
          CardStyle(text: textStyle, colors: colors),
          files,
          scroll: files?.tableScroll(item.id) ?? Offset.zero,
        );
        return _Drawing(
          json,
          rect,
          (canvas) => card.paint(canvas, rect),
          card.dispose,
        )..files = files?.version;
      case StructuredItem(:final bounds?):
        // A neutral block for kinds without a card yet (tasks, quizzes,
        // Reports).
        final rect = _rect(bounds);
        final icon = _blockIcon(item);
        final fill = Paint()..color = colors.subtle;
        final mark = Paint()..color = colors.iconSecondary;
        return _Drawing(json, rect, (canvas) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(8)),
            fill,
          );
          final side = 24.0.clamp(0.0, rect.shortestSide * 0.6);
          canvas.save();
          canvas.translate(
            rect.center.dx - side / 2,
            rect.center.dy - side / 2,
          );
          canvas.scale(side / 20);
          for (final p in icon.parsed) {
            canvas.drawPath(p, mark);
          }
          canvas.restore();
        });
      default:
        return null;
    }
  }

  /// The text of a text item, one painter per line, the way the text engine
  /// measures it (one paragraph style with its strut on every line).
  List<TextPainter> _textLines(
    List<TextSpanValue> spans,
    double width,
    AppColors colors,
  ) {
    // A span without a stored color takes the text color of the mode; a
    // stored color is drawn as it is in both modes (B4.4).
    final base = textStyle.copyWith(color: colors.text);
    final lines = <List<InlineSpan>>[[]];
    for (final span in spans) {
      final parts = span.text.split('\n');
      for (final (i, part) in parts.indexed) {
        if (i > 0) lines.add([]);
        if (part.isNotEmpty) {
          lines.last.add(TextSpan(text: part, style: _inline(span)));
        }
      }
    }
    return [
      for (final line in lines)
        TextPainter(
          text: TextSpan(style: base, children: line),
          textDirection: TextDirection.ltr,
          strutStyle: StrutStyle.fromTextStyle(textStyle),
          textScaler: TextScaler.noScaling,
        )..layout(maxWidth: width),
    ];
  }

  TextStyle _inline(TextSpanValue span) {
    var style = const TextStyle();
    if (span.bold == true) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    if (span.italic == true) {
      style = style.merge(const TextStyle(fontStyle: FontStyle.italic));
    }
    if (span.strikethrough == true) {
      style = style.merge(
        const TextStyle(decoration: TextDecoration.lineThrough),
      );
    }
    if (span.size case final size?) {
      style = style.merge(TextStyle(fontSize: size.toDouble()));
    }
    if (span.color case final color?) {
      style = style.merge(TextStyle(color: Color(colorArgb(color, 1))));
    }
    return style;
  }
}

Rect _rect(ItemBounds b) => Rect.fromLTWH(
  b.x.toDouble(),
  b.y.toDouble(),
  b.width.toDouble(),
  b.height.toDouble(),
);

Path _path(List<List<InkVec>> pieces) {
  final path = Path()..fillType = ui.PathFillType.nonZero;
  for (final piece in pieces) {
    path.addPolygon([for (final v in piece) Offset(v.x, v.y)], true);
  }
  return path;
}

AppIconData _blockIcon(DocumentItem item) => switch (item) {
  // A card the reader may not open keeps its space and shows a lock (#40).
  _ when item.toJson()['restricted'] == true => AppIcons.lock,
  ImageItem() => AppIcons.image,
  YoutubeCard() => AppIcons.video,
  LinkCard() => AppIcons.link,
  FileCard() => AppIcons.file,
  _ => AppIcons.fileText,
};

bool _sameJson(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !_sameJson(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_sameJson(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

class ContentLayerPainter extends CustomPainter {
  ContentLayerPainter({
    required this.view,
    required this.cache,
    required this.document,
    required this.filesVersion,
    this.hidden,
    this.inkOnly,
    this.pageClip,
  });

  final PaperView view;
  final ContentCache cache;

  /// The document state that [cache] prepared; a new state repaints.
  final NoteDocument document;

  /// The attachment cache version, so newly decoded images repaint.
  final int filesVersion;

  /// The item that the live text editor draws instead.
  final String? hidden;
  final bool? inkOnly;

  /// Optional clip rect in page coordinates (used by `a2Horizontal` mode).
  final Rect? pageClip;

  @override
  void paint(Canvas canvas, Size size) {
    _count('content');
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    _applyView(canvas, view);
    final clip = pageClip;
    if (clip != null) {
      canvas.clipRect(clip);
    }
    cache.paint(
      canvas,
      clip == null ? view.visiblePage : view.visiblePage.intersect(clip),
      hidden: hidden,
      inkOnly: inkOnly,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(ContentLayerPainter old) =>
      old.view != view ||
      !identical(old.document, document) ||
      old.filesVersion != filesVersion ||
      old.inkOnly != inkOnly ||
      old.hidden != hidden ||
      old.pageClip != pageClip;
}

// Active stroke ----------------------------------------------------------

/// The stroke being drawn. It listens to its own notifier, so a new sample
/// repaints this layer and nothing else.
class ActiveInkPainter extends CustomPainter {
  ActiveInkPainter({required this.view, required this.ink})
    : super(repaint: ink);

  final PaperView view;
  final ValueListenable<InkOutline?> ink;

  @override
  void paint(Canvas canvas, Size size) {
    _count('active');
    final outline = ink.value;
    if (outline == null) return;
    canvas.save();
    _applyView(canvas, view);
    canvas.drawPath(
      _path(outline.pieces),
      Paint()..color = Color(outline.argb),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(ActiveInkPainter old) =>
      old.view != view || old.ink != ink;
}

// Borders ----------------------------------------------------------------

/// Borders appear only for the hovered unit (mouse or pen) and the selected
/// units. Normal reading and writing show no border (owner basis B1-B2).
class FrameLayerPainter extends CustomPainter {
  FrameLayerPainter({
    required this.view,
    required this.hover,
    required this.selection,
    required this.pointer,
    required this.handler,
    required this.cache,
    required this.document,
    required this.colors,
    this.settings = const PaperSettings(),
  }) : super(repaint: Listenable.merge([hover, selection, pointer, handler]));

  /// The document state of [cache]; a new state moves the borders.
  final NoteDocument document;

  final PaperView view;
  final ValueListenable<String?> hover;
  final ValueListenable<ObjectSelection> selection;
  final ValueListenable<PointerDeviceKind> pointer;
  final PaperHandler handler;
  final ContentCache cache;
  final AppColors colors;
  final PaperSettings settings;

  /// The screen rectangle of the border around the unit [id].
  Rect? frameOf(String id) {
    final layout = handler.layout;
    if (layout == null) return null;
    Rect? area;
    for (final m in layout.withDescendants(id)) {
      final b = cache.boundsOf(m);
      if (b != null) area = area == null ? b : area.expandToInclude(b);
    }
    final measured = handler.measuredTaskCardBoundsWithin(id);
    if (measured != null) {
      area = area == null ? measured : area.expandToInclude(measured);
    }
    if (area == null) return null;
    return view.rectToScreen(area).inflate(settings.framePadding);
  }

  @override
  void paint(Canvas canvas, Size size) {
    _count('frame');
    final selected = selection.value;
    final hovered = hover.value;
    if (hovered != null && !selected.contains(hovered)) {
      final r = frameOf(hovered);
      if (r != null) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r, const Radius.circular(4)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = colors.control,
        );
      }
    }
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = colors.selectionOutline;
    final touch = pointer.value == PointerDeviceKind.touch;
    final side = touch ? settings.touchHandle : settings.mouseHandle;
    for (final id in selected.ids) {
      final r = frameOf(id);
      if (r == null) continue;
      canvas.drawRRect(
        RRect.fromRectAndRadius(r, const Radius.circular(4)),
        border,
      );
      // Handles only for one selected unit: resize acts on one object.
      if (selected.ids.length != 1) continue;
      for (final corner in [
        r.topLeft,
        r.topRight,
        r.bottomLeft,
        r.bottomRight,
      ]) {
        final h = Rect.fromCenter(center: corner, width: side, height: side);
        final rr = RRect.fromRectAndRadius(h, const Radius.circular(2));
        canvas.drawRRect(rr, Paint()..color = colors.selection);
        canvas.drawRRect(
          rr,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = colors.selectionOutline,
        );
      }
    }
  }

  @override
  bool shouldRepaint(FrameLayerPainter old) =>
      old.view != view ||
      old.hover != hover ||
      old.selection != selection ||
      old.cache != cache ||
      !identical(old.document, document) ||
      old.colors != colors;
}
