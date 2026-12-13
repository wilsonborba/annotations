import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../../domain/services/csv_table_layout.dart';
import '../../components/paper_control.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../handlers/attachment_handler.dart';
import '../../handlers/paper_handler.dart';
import '../../handlers/selection_handler.dart';

/// Interactive column-width and row-height resize dividers rendered over the
/// single selected `csv_table` card when the page is editable.
class CsvTableResizeOverlay extends StatefulWidget {
  const CsvTableResizeOverlay({
    super.key,
    required this.selection,
    required this.view,
  });

  final SelectionHandler selection;
  final PaperView view;

  @override
  State<CsvTableResizeOverlay> createState() => _CsvTableResizeOverlayState();
}

class _CsvTableResizeOverlayState extends State<CsvTableResizeOverlay> {
  static const double _colHitWidth = 14.0;
  static const double _rowHitHeight = 12.0;

  String? _activeItemId;
  bool? _draggingColumn;
  int? _activeIndex;
  double? _dragStartValue;
  double? _dragCurrentValue;
  double _dragAccumDelta = 0.0;
  int? _hoverCol;
  int? _hoverRow;

  @override
  void dispose() {
    final activeId = _activeItemId;
    if (activeId != null) {
      widget.selection.attachments?.paper.files.clearTablePreview(activeId);
    }
    super.dispose();
  }

  void _clearDragState({bool clearPreview = false}) {
    final activeId = _activeItemId;
    if (clearPreview && activeId != null) {
      widget.selection.attachments?.paper.files.clearTablePreview(activeId);
    }
    setState(() {
      _activeItemId = null;
      _draggingColumn = null;
      _activeIndex = null;
      _dragStartValue = null;
      _dragCurrentValue = null;
      _dragAccumDelta = 0.0;
    });
  }

  void _startColDrag(String id, int col, double startWidth) {
    setState(() {
      _activeItemId = id;
      _draggingColumn = true;
      _activeIndex = col;
      _dragStartValue = startWidth;
      _dragCurrentValue = startWidth;
      _dragAccumDelta = 0.0;
    });
    widget.selection.attachments?.paper.files.setTablePreview(
      id,
      columns: {col: startWidth},
    );
  }

  void _updateColDrag(String id, int col, double deltaScreenDx, double zoom) {
    if (_activeItemId != id || _draggingColumn != true || _activeIndex != col) {
      return;
    }
    final start = _dragStartValue;
    if (start == null) return;
    _dragAccumDelta += deltaScreenDx / zoom;
    final next = (start + _dragAccumDelta)
        .clamp(minCsvColumnWidth, maxCsvColumnWidth)
        .toDouble();
    setState(() => _dragCurrentValue = next);
    widget.selection.attachments?.paper.files.setTablePreview(
      id,
      columns: {col: next},
    );
  }

  void _endColDrag(String id, int col) {
    final value = _dragCurrentValue;
    final matching =
        _activeItemId == id && _draggingColumn == true && _activeIndex == col;
    _clearDragState(clearPreview: !matching);
    if (matching && value != null) {
      widget.selection.attachments?.setCsvColumnWidth(id, col, value);
    }
  }

  void _startRowDrag(String id, int row, double startHeight) {
    setState(() {
      _activeItemId = id;
      _draggingColumn = false;
      _activeIndex = row;
      _dragStartValue = startHeight;
      _dragCurrentValue = startHeight;
      _dragAccumDelta = 0.0;
    });
    widget.selection.attachments?.paper.files.setTablePreview(
      id,
      rows: {row: startHeight},
    );
  }

  void _updateRowDrag(String id, int row, double deltaScreenDy, double zoom) {
    if (_activeItemId != id ||
        _draggingColumn != false ||
        _activeIndex != row) {
      return;
    }
    final start = _dragStartValue;
    if (start == null) return;
    _dragAccumDelta += deltaScreenDy / zoom;
    final next = (start + _dragAccumDelta)
        .clamp(minCsvRowHeight, maxCsvRowHeight)
        .toDouble();
    setState(() => _dragCurrentValue = next);
    widget.selection.attachments?.paper.files.setTablePreview(
      id,
      rows: {row: next},
    );
  }

  void _endRowDrag(String id, int row) {
    final value = _dragCurrentValue;
    final matching =
        _activeItemId == id && _draggingColumn == false && _activeIndex == row;
    _clearDragState(clearPreview: !matching);
    if (matching && value != null) {
      widget.selection.attachments?.setCsvRowHeight(id, row, value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.selection;
    final listenables = <Listenable>[
      s,
      s.paper,
      s.paper.view,
      s.paper.files,
      ?s.attachments,
    ];
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final attachments = s.attachments;
        if (attachments == null ||
            s.selection.ids.length != 1 ||
            s.isDragging ||
            !s.paper.editingEnabled ||
            s.paper.controlsLocked ||
            s.paper.editingText != null) {
          return const SizedBox.shrink();
        }
        final id = s.selection.ids.first;
        final item = attachments.csvTableItem(id);
        final rect = s.paper.layout?.rectOf(id);
        if (item == null || rect == null) {
          return const SizedBox.shrink();
        }
        final rows = s.paper.files.csv(item['file_id'] as String? ?? '');
        if (rows == null || rows.isEmpty) {
          return const SizedBox.shrink();
        }

        final view = s.paper.view.value ?? widget.view;
        final zoom = view.zoom <= 0 ? 1.0 : view.zoom;
        final pageRect = Rect.fromLTRB(
          rect.left.toDouble(),
          rect.top.toDouble(),
          rect.right.toDouble(),
          rect.bottom.toDouble(),
        );
        final contentRect = pageRect.deflate(1);
        final screenRect = view.rectToScreen(contentRect);
        if (screenRect.width <= 0 || screenRect.height <= 0) {
          return const SizedBox.shrink();
        }

        final colOverrides =
            _activeItemId == id &&
                _draggingColumn == true &&
                _activeIndex != null &&
                _dragCurrentValue != null
            ? {_activeIndex!: _dragCurrentValue!}
            : s.paper.files.tableColumnPreview(id);
        final rowOverrides =
            _activeItemId == id &&
                _draggingColumn == false &&
                _activeIndex != null &&
                _dragCurrentValue != null
            ? {_activeIndex!: _dragCurrentValue!}
            : s.paper.files.tableRowPreview(id);
        final layout = CsvTableLayout.fromItem(
          item,
          columnOverrides: colOverrides,
          rowOverrides: rowOverrides,
        );
        final scroll = s.paper.files.tableScroll(id);
        final columnCount = rows.fold<int>(
          0,
          (n, row) => math.max(n, row.length),
        );
        final c = context.colors;

        final headerScreenHeight = math.min(
          screenRect.height,
          layout.headerHeight * zoom,
        );

        final rowDividers = <Widget>[];
        // Row 0 sticky header bottom divider.
        final headerBottomScreenY = screenRect.top + layout.headerHeight * zoom;
        if (headerBottomScreenY >= screenRect.top + 4 &&
            headerBottomScreenY <= screenRect.bottom + 4) {
          rowDividers.add(
            _buildRowDivider(
              id: id,
              row: 0,
              screenRect: screenRect,
              screenY: headerBottomScreenY,
              currentHeight: layout.rowHeight(0),
              zoom: zoom,
              accent: c.accent,
              attachments: attachments,
            ),
          );
        }
        // Body row bottom dividers (rows 1..N-1).
        var bodyTopPage = layout.headerHeight - scroll.dy;
        for (var r = 1; r < rows.length; r++) {
          final rh = layout.rowHeight(r);
          final bottomPage = bodyTopPage + rh;
          bodyTopPage = bottomPage;
          final screenY = screenRect.top + bottomPage * zoom;
          if (screenY > screenRect.bottom + 4) break;
          if (screenY < headerBottomScreenY + 4) continue;
          rowDividers.add(
            _buildRowDivider(
              id: id,
              row: r,
              screenRect: screenRect,
              screenY: screenY,
              currentHeight: rh,
              zoom: zoom,
              accent: c.accent,
              attachments: attachments,
            ),
          );
        }

        final colDividers = <Widget>[];
        var colRightPage = -scroll.dx;
        for (var col = 0; col < columnCount; col++) {
          final cw = layout.columnWidth(col);
          colRightPage += cw;
          final screenX = screenRect.left + colRightPage * zoom;
          if (screenX > screenRect.right + 4) break;
          if (screenX < screenRect.left + 4) continue;
          colDividers.add(
            _buildColDivider(
              id: id,
              col: col,
              screenRect: screenRect,
              headerHeight: headerScreenHeight,
              screenX: screenX,
              currentWidth: cw,
              zoom: zoom,
              accent: c.accent,
              attachments: attachments,
            ),
          );
        }

        Widget? pill;
        if (_activeItemId == id &&
            _activeIndex != null &&
            _dragCurrentValue != null) {
          final label = '${_dragCurrentValue!.round()} px';
          double pillLeft;
          double pillTop;
          if (_draggingColumn == true) {
            final edgeX =
                screenRect.left +
                (layout.columnRight(_activeIndex!) - scroll.dx) * zoom;
            pillLeft = edgeX - 24;
            pillTop = math.max(8.0, screenRect.top - 28);
          } else {
            final r = _activeIndex!;
            final pageEdgeY = r == 0
                ? layout.headerHeight
                : layout.headerHeight +
                      layout.bodyRowTop(r) +
                      layout.rowHeight(r) -
                      scroll.dy;
            pillLeft = math.max(8.0, screenRect.left + 8);
            pillTop = math.max(8.0, screenRect.top + pageEdgeY * zoom - 28);
          }
          pill = Positioned(
            left: pillLeft,
            top: pillTop,
            child: IgnorePointer(
              child: Container(
                key: const Key('csv-resize-pill'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: c.inverse,
                  borderRadius: BorderRadius.circular(appRadius),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    color: c.onInverse,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          );
        }

        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [...rowDividers, ...colDividers, ?pill],
        );
      },
    );
  }

  Widget _buildColDivider({
    required String id,
    required int col,
    required Rect screenRect,
    required double headerHeight,
    required double screenX,
    required double currentWidth,
    required double zoom,
    required Color accent,
    required AttachmentHandler attachments,
  }) {
    final active =
        _activeItemId == id && _draggingColumn == true && _activeIndex == col;
    final highlighted = active || _hoverCol == col;
    final lineHeight = active ? screenRect.height : headerHeight;
    return Positioned(
      left: screenX - _colHitWidth / 2,
      top: screenRect.top,
      width: _colHitWidth,
      height: lineHeight,
      child: PaperControl(
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          onEnter: (_) => setState(() => _hoverCol = col),
          onExit: (_) {
            if (_hoverCol == col) setState(() => _hoverCol = null);
          },
          child: GestureDetector(
            key: Key('csv-col-resize-$col'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onDoubleTap: () => attachments.autoFitCsvColumn(id, col),
            onHorizontalDragStart: (_) => _startColDrag(id, col, currentWidth),
            onHorizontalDragUpdate: (d) =>
                _updateColDrag(id, col, d.delta.dx, zoom),
            onHorizontalDragEnd: (_) => _endColDrag(id, col),
            onHorizontalDragCancel: () => _clearDragState(clearPreview: true),
            child: Align(
              alignment: Alignment.topCenter,
              child: Container(
                width: highlighted ? 2 : 0,
                height: lineHeight,
                color: highlighted ? accent : Colors.transparent,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRowDivider({
    required String id,
    required int row,
    required Rect screenRect,
    required double screenY,
    required double currentHeight,
    required double zoom,
    required Color accent,
    required AttachmentHandler attachments,
  }) {
    final active =
        _activeItemId == id && _draggingColumn == false && _activeIndex == row;
    final highlighted = active || _hoverRow == row;
    return Positioned(
      left: screenRect.left,
      top: screenY - _rowHitHeight / 2,
      width: screenRect.width,
      height: _rowHitHeight,
      child: PaperControl(
        child: MouseRegion(
          cursor: SystemMouseCursors.resizeRow,
          onEnter: (_) => setState(() => _hoverRow = row),
          onExit: (_) {
            if (_hoverRow == row) setState(() => _hoverRow = null);
          },
          child: GestureDetector(
            key: Key('csv-row-resize-$row'),
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onDoubleTap: () => attachments.autoFitCsvRow(id, row),
            onVerticalDragStart: (_) => _startRowDrag(id, row, currentHeight),
            onVerticalDragUpdate: (d) =>
                _updateRowDrag(id, row, d.delta.dy, zoom),
            onVerticalDragEnd: (_) => _endRowDrag(id, row),
            onVerticalDragCancel: () => _clearDragState(clearPreview: true),
            child: Center(
              child: Container(
                width: screenRect.width,
                height: highlighted ? 2 : 0,
                color: highlighted ? accent : Colors.transparent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
