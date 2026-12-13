/// What the selection gestures show on the page (annotations#32): the
/// proposed position or size while dragging (red when the drop would be
/// rejected), the selection box or lasso, and for touch a small menu near
/// the selection.
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/paper_control.dart';
import '../../components/scope.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../handlers/paper_handler.dart';
import '../../handlers/selection_handler.dart';
import 'attachment_layer.dart';
import 'csv_table_resize_overlay.dart';

class SelectionLayer extends StatelessWidget {
  final SelectionHandler selection;
  final PaperView view;
  const SelectionLayer({
    super.key,
    required this.selection,
    required this.view,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              key: const Key('selection-layer'),
              painter: _SelectionPainter(
                view: view,
                proposal: selection.proposal,
                band: selection.band,
                colors: c,
                padding: selection.paper.settings.framePadding,
              ),
            ),
          ),
        ),
        CsvTableResizeOverlay(selection: selection, view: view),
        ListenableBuilder(
          listenable: Listenable.merge([
            selection,
            selection.paper.pointer,
            selection.paper,
          ]),
          builder: (context, _) => selection.menuShown
              ? _menu(context)
              : selection.cardBarShown
              ? _cardBar(context)
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  /// Open and Edit link next to the one selected card, for a mouse or a
  /// pen (annotations#88).
  Widget _cardBar(BuildContext context) {
    final id = selection.cardTarget;
    final files = selection.attachments;
    final r = id == null ? null : selection.paper.layout?.rectOf(id);
    if (id == null || files == null || r == null) {
      return const SizedBox.shrink();
    }
    return _near(
      view.rectToScreen(
        Rect.fromLTRB(
          r.left.toDouble(),
          r.top.toDouble(),
          r.right.toDouble(),
          r.bottom.toDouble(),
        ),
      ),
      CardBar(attachments: files, id: id),
    );
  }

  /// The touch menu above the selection, or below it near the top.
  Widget _menu(BuildContext context) {
    Rect? bounds;
    if (selection.selection.isNotEmpty) {
      for (final id in selection.selection.ids) {
        final r = selection.paper.layout?.rectOf(id);
        if (r == null) continue;
        final s = view.rectToScreen(
          Rect.fromLTRB(
            r.left.toDouble(),
            r.top.toDouble(),
            r.right.toDouble(),
            r.bottom.toDouble(),
          ),
        );
        bounds = bounds == null ? s : bounds.expandToInclude(s);
      }
    } else if (selection.emptyMenuPage case final page?) {
      final pt = view.toScreen(page);
      bounds = Rect.fromCenter(center: pt, width: 1, height: 1);
    }
    if (bounds == null) return const SizedBox.shrink();
    return _near(bounds, SelectionMenu(selection: selection));
  }

  /// [child] out of the room of a docked toolbar: above [bounds] when it
  /// fits there, else below it.
  Widget _near(Rect bounds, Widget child) => Positioned.fill(
    child: CustomSingleChildLayout(
      delegate: _NearSelection(
        bounds: bounds,
        insets: selection.paper.toolbarInsets,
      ),
      child: child,
    ),
  );
}

/// Centers a menu over the selection, above it when it fits there, else
/// below it, and keeps it out of the room of a docked toolbar. Only the
/// menu takes presses; the rest of the page stays the page.
class _NearSelection extends SingleChildLayoutDelegate {
  _NearSelection({required this.bounds, required this.insets});

  final Rect bounds;
  final EdgeInsets insets;

  static const _gap = 12.0, _margin = 8.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0, constraints.maxWidth - insets.horizontal - 2 * _margin),
          constraints.maxHeight,
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size child) {
    final minTop = insets.top + _margin;
    final maxTop = math.max(
      minTop,
      size.height - insets.bottom - child.height - _margin,
    );
    final above = bounds.top - child.height - _gap >= minTop;
    final top = above ? bounds.top - child.height - _gap : bounds.bottom + _gap;
    final minLeft = insets.left + _margin;
    final maxLeft = math.max(
      minLeft,
      size.width - insets.right - child.width - _margin,
    );
    return Offset(
      (bounds.center.dx - child.width / 2).clamp(minLeft, maxLeft),
      top.clamp(minTop, maxTop),
    );
  }

  @override
  bool shouldRelayout(_NearSelection old) =>
      old.bounds != bounds || old.insets != insets;
}

/// The object actions near the selection on touch (B2 G1).
class SelectionMenu extends StatelessWidget {
  final SelectionHandler selection;
  const SelectionMenu({super.key, required this.selection});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final card = selection.cardTarget;
    final files = selection.attachments;
    // A press on the menu is not a press on the page (annotations#88).
    return PaperControl(
      child: Container(
        key: const Key('selection-menu'),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(appPanelRadius),
          border: Border.all(color: c.border),
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (card != null && files != null)
              ...cardActions(context, files, card),
            ...selectionActions(context, selection),
          ],
        ),
      ),
    );
  }
}

/// The buttons of the object actions, for the touch menu and the toolbar.
List<Widget> selectionActions(
  BuildContext context,
  SelectionHandler selection,
) {
  if (selection.selection.isEmpty) {
    return [
      AppButton(
        key: const Key('selection-paste'),
        label: context.tr('selectionPaste'),
        onPressed: () async {
          await selection.paste();
          selection.dismissEmptyMenu();
        },
      ),
      AppButton(
        key: const Key('selection-select-all'),
        label: context.tr('selectionSelectAll'),
        onPressed: selection.selectAll,
      ),
    ];
  }
  return [
    AppIconButton(
      key: const Key('selection-copy'),
      icon: AppIcons.copy,
      label: context.tr('selectionCopy'),
      onPressed: selection.copy,
    ),
    AppIconButton(
      key: const Key('selection-cut'),
      icon: AppIcons.cut,
      label: context.tr('selectionCut'),
      onPressed: selection.cut,
    ),
    AppButton(
      key: const Key('selection-paste'),
      label: context.tr('selectionPaste'),
      onPressed: selection.paste,
    ),
    AppIconButton(
      key: const Key('selection-duplicate'),
      icon: AppIcons.duplicate,
      label: context.tr('selectionDuplicate'),
      onPressed: selection.duplicate,
    ),
    if (selection.canGroup)
      AppButton(
        key: const Key('selection-group'),
        icon: AppIcons.group,
        label: context.tr('selectionGroup'),
        onPressed: selection.group,
      ),
    if (selection.canUngroup)
      AppButton(
        key: const Key('selection-ungroup'),
        label: context.tr('selectionUngroup'),
        onPressed: selection.ungroup,
      ),
    AppIconButton(
      key: const Key('selection-delete'),
      icon: AppIcons.delete,
      label: context.tr('selectionDelete'),
      onPressed: selection.delete,
    ),
  ];
}

class _SelectionPainter extends CustomPainter {
  _SelectionPainter({
    required this.view,
    required this.proposal,
    required this.band,
    required this.colors,
    required this.padding,
  }) : super(repaint: Listenable.merge([proposal, band]));

  final PaperView view;
  final ValueNotifier<SelectionProposal?> proposal;
  final ValueNotifier<SelectionBand?> band;
  final AppColors colors;
  final double padding;

  @override
  void paint(Canvas canvas, Size size) {
    if (proposal.value case final p?) {
      final color = p.valid ? colors.selectionOutline : colors.danger;
      final fill = Paint()..color = color.withValues(alpha: 0.12);
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = p.valid ? 1.5 : 2.5
        ..color = color;
      for (final f in p.frames) {
        final r = RRect.fromRectAndRadius(
          view.rectToScreen(f).inflate(padding),
          const Radius.circular(4),
        );
        canvas
          ..drawRRect(r, fill)
          ..drawRRect(r, line);
      }
    }
    if (band.value case final b?) {
      final fill = Paint()
        ..color = colors.selectionOutline.withValues(alpha: 0.10);
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = colors.selectionOutline;
      if (b.lasso) {
        final path = Path();
        for (final (i, p) in b.points.indexed) {
          final s = view.toScreen(p);
          i == 0 ? path.moveTo(s.dx, s.dy) : path.lineTo(s.dx, s.dy);
        }
        path.close();
        canvas
          ..drawPath(path, fill)
          ..drawPath(path, line);
      } else {
        final r = Rect.fromPoints(
          view.toScreen(b.points.first),
          view.toScreen(b.points.last),
        );
        canvas
          ..drawRect(r, fill)
          ..drawRect(r, line);
      }
    }
  }

  @override
  bool shouldRepaint(_SelectionPainter old) =>
      old.view != view ||
      old.proposal != proposal ||
      old.band != band ||
      old.colors != colors;
}

/// The short notice after Undo or Redo with the steps back and forward
/// (B2 G2). It shows for [PaperSettings.historyNotice], then disappears.
class HistoryNoticeView extends StatelessWidget {
  final PaperHandler paper;
  const HistoryNoticeView({super.key, required this.paper});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: paper.historyNotice,
    builder: (context, notice, _) {
      if (notice == null) return const SizedBox.shrink();
      final c = context.colors;
      String steps(int n, String one, String many) =>
          n == 1 ? context.tr(one) : context.tr(many).replaceAll('{n}', '$n');
      final text =
          '${context.tr(notice.undo ? 'undo' : 'redo')}: '
          '${steps(notice.back, 'historyStepBack', 'historyStepsBack')}, '
          '${steps(notice.forward, 'historyStepForward', 'historyStepsForward')}';
      return Semantics(
        liveRegion: true,
        child: Container(
          key: const Key('history-notice'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: BoxDecoration(
            color: c.inverse,
            borderRadius: BorderRadius.circular(appPanelRadius),
          ),
          child: Text(text, style: TextStyle(color: c.onInverse, fontSize: 14)),
        ),
      );
    },
  );
}
