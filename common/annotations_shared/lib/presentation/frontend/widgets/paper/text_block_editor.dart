/// The live editor of the open text block and its space limit feedback
/// (annotations#27, B2.3).
///
/// The editor is laid out in page units at the stored block width and
/// scaled by the view zoom, so the rendered height is the measured height
/// that the editor rules store. The red border, the shake and the message
/// stay inside the block area on screen: they never change the document,
/// the page length or a neighbor.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';

import '../../../../dal/local/quill_text_engine.dart';
import '../../../../domain/services/editor_rules.dart' show ResizeAnchor;
import '../../components/ai_task_extract_dialog.dart';
import '../../components/controls.dart';
import '../../components/paper_control.dart';
import '../../components/scope.dart';
import '../../components/tokens.dart';
import '../../handlers/paper_handler.dart';
import '../../handlers/text_handler.dart';

class TextBlockLayer extends StatelessWidget {
  final TextHandler text;
  final PaperView view;
  final Future<void> Function(BuildContext context, String text)?
  onExtractAiTasks;
  const TextBlockLayer({
    super.key,
    required this.text,
    required this.view,
    this.onExtractAiTasks,
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: text,
    builder: (context, _) {
      final controller = text.controller;
      final block = text.block;
      if (controller == null || block == null) return const SizedBox.shrink();
      final c = context.colors;
      final settings = text.paper.settings;
      final pad = settings.framePadding;
      final screen = view.rectToScreen(block);
      // The editor draws the text in the mode color, like the content layer;
      // a color does not change the layout.
      final styles = QuillTextEngine(
        style: text.engine.style.copyWith(color: c.text),
      ).styles;
      final touch = text.paper.pointer.value == PointerDeviceKind.touch;
      final handleSide = (touch ? settings.touchHandle : settings.mouseHandle)
          .toDouble();
      final hitSide = math.max(handleSide + 12.0, touch ? 32.0 : 20.0);
      Offset? localInLayer(Offset global) {
        final box = context.findRenderObject();
        return box is RenderBox ? box.globalToLocal(global) : null;
      }

      Widget cornerHandle(
        String suffix,
        int dx,
        int dy,
        ResizeAnchor anchor,
        MouseCursor cursor,
      ) => Positioned(
        key: Key('text-block-resize-pos-$suffix'),
        left: dx < 0 ? screen.left - hitSide : screen.right,
        top: dy < 0 ? screen.top - hitSide : screen.bottom,
        width: hitSide,
        height: hitSide,
        child: PaperControl(
          child: MouseRegion(
            cursor: cursor,
            child: GestureDetector(
              key: Key('text-block-resize-handle-$suffix'),
              behavior: HitTestBehavior.opaque,
              onPanStart: (details) {
                text.startResize(anchor);
                final local = localInLayer(details.globalPosition);
                if (local != null) text.updateResize(view.toPage(local));
              },
              onPanUpdate: (details) {
                final local = localInLayer(details.globalPosition);
                if (local != null) text.updateResize(view.toPage(local));
              },
              onPanEnd: (_) => text.endResize(),
              onPanCancel: text.cancelResize,
              child: Padding(
                padding: EdgeInsets.only(
                  left: dx > 0 ? pad : 0,
                  right: dx < 0 ? pad : 0,
                  top: dy > 0 ? pad : 0,
                  bottom: dy < 0 ? pad : 0,
                ),
                child: Align(
                  alignment: Alignment(-dx.toDouble(), -dy.toDouble()),
                  child: Container(
                    width: handleSide,
                    height: handleSide,
                    decoration: BoxDecoration(
                      color: c.selection,
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(color: c.selectionOutline),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final preview = text.resizePreview;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            key: const Key('text-block-editor-pos'),
            left: screen.left - pad,
            top: screen.top - pad,
            width: screen.width + 2 * pad,
            child: _Shake(
              key: const Key('text-limit-shake'),
              ticks: text.shakes,
              duration: settings.limitShake,
              distance: settings.limitShakeDistance,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Padding(
                    padding: EdgeInsets.all(pad),
                    child: SizedBox(
                      width: screen.width,
                      child: FittedBox(
                        fit: BoxFit.fitWidth,
                        alignment: Alignment.topLeft,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minWidth: block.width,
                            maxWidth: block.width,
                            minHeight: block.height,
                          ),
                          child: _editorTheme(
                            context,
                            QuillEditor(
                              key: text.editorKey,
                              controller: controller,
                              focusNode: text.focus,
                              scrollController: text.scroll,
                              config: QuillEditorConfig(
                                autoFocus: true,
                                detectWordBoundary: false,
                                customStyles: styles,
                                scrollable: false,
                                padding: EdgeInsets.zero,
                                // The page decides when a block closes: a click
                                // elsewhere on the page or a new block.
                                onTapOutside: (_, _) {},
                                contextMenuBuilder: onExtractAiTasks == null
                                    ? null
                                    : (menuContext, rawEditorState) =>
                                          buildQuillAiTaskContextMenu(
                                            menuContext,
                                            rawEditorState,
                                            controller,
                                            onExtractAiTasks,
                                          ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (text.limited)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          key: const Key('text-limit-border'),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(color: c.danger, width: 1.5),
                          ),
                        ),
                      ),
                    )
                  else if (text.paper.editingEnabled)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          key: const Key('text-block-active-frame'),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: c.selectionOutline.withValues(alpha: 0.45),
                              width: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Positioned.fill(
            key: const Key('text-block-resize-preview-slot'),
            child: IgnorePointer(
              child: preview == null
                  ? const SizedBox.shrink()
                  : Stack(
                      children: [
                        Positioned.fromRect(
                          rect: view.rectToScreen(preview).inflate(pad),
                          child: DecoratedBox(
                            key: const Key('text-block-resize-preview'),
                            decoration: BoxDecoration(
                              color: (text.resizeValid ? c.selection : c.danger)
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: text.resizeValid
                                    ? c.selectionOutline
                                    : c.danger,
                                width: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          if (text.paper.editingEnabled) ...[
            cornerHandle(
              'tl',
              -1,
              -1,
              ResizeAnchor.bottomRight,
              SystemMouseCursors.resizeUpLeftDownRight,
            ),
            cornerHandle(
              'tr',
              1,
              -1,
              ResizeAnchor.bottomLeft,
              SystemMouseCursors.resizeUpRightDownLeft,
            ),
            cornerHandle(
              'bl',
              -1,
              1,
              ResizeAnchor.topRight,
              SystemMouseCursors.resizeUpRightDownLeft,
            ),
            cornerHandle(
              'br',
              1,
              1,
              ResizeAnchor.topLeft,
              SystemMouseCursors.resizeUpLeftDownRight,
            ),
          ],
          // The message is a temporary overlay anchored at the block (Hippo
          // beba260d): it covers the block area and, when the block is too
          // small for readable text, it extends over the paper below and to
          // the right. It never takes page space or moves a neighbor.
          if (text.messageShown)
            Positioned(
              left: screen.left,
              top: screen.top,
              width: math.max(screen.width, settings.limitMessageMinWidth),
              child: _Shake(
                ticks: text.shakes,
                duration: settings.limitShake,
                distance: settings.limitShakeDistance,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: screen.height),
                  child: SpaceLimitMessage(
                    onOk: text.ok,
                    onDontShowAgain: text.dontShowAgain,
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// The selection mark of note text: the selection green, see-through enough
/// that the selected text stays readable (H7 colors rule 3).
Widget _editorTheme(BuildContext context, Widget child) {
  final c = context.colors;
  final theme = Theme.of(context);
  return Theme(
    data: theme.copyWith(
      textSelectionTheme: theme.textSelectionTheme.copyWith(
        selectionColor: c.selection.withValues(alpha: 0.4),
        cursorColor: c.text,
      ),
    ),
    child: child,
  );
}

/// The short space limit message on a solid surface. It covers the text and
/// never deletes it, and its text keeps the normal UI size (never scaled
/// down).
class SpaceLimitMessage extends StatelessWidget {
  final VoidCallback onOk;
  final VoidCallback onDontShowAgain;
  const SpaceLimitMessage({
    super.key,
    required this.onOk,
    required this.onDontShowAgain,
  });

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = Theme.of(
      context,
    ).textTheme.bodyMedium?.copyWith(color: c.text);
    final message = Text(
      context.tr('spaceLimit'),
      key: const Key('text-limit-text'),
      style: style,
    );
    final ok = AppButton.primary(
      key: const Key('text-limit-ok'),
      label: context.tr('ok'),
      onPressed: onOk,
    );
    final never = AppButton.subtle(
      key: const Key('text-limit-never'),
      label: context.tr('dontShowAgain'),
      onPressed: onDontShowAgain,
    );
    return Semantics(
      key: const Key('text-limit-message'),
      liveRegion: true,
      container: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          border: Border.all(color: c.border),
        ),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              message,
              const SizedBox(height: 6),
              Wrap(spacing: 4, runSpacing: 4, children: [ok, never]),
            ],
          ),
        ),
      ),
    );
  }
}

/// A brief sideways shake on each new tick. A tick during a shake does not
/// start it again (no repeated movement on a held key). It plays also with
/// reduced motion (owner decision, annotations#60).
class _Shake extends StatefulWidget {
  final ValueListenable<int> ticks;
  final Duration duration;
  final double distance;
  final Widget child;
  const _Shake({
    super.key,
    required this.ticks,
    required this.duration,
    required this.distance,
    required this.child,
  });

  @override
  State<_Shake> createState() => _ShakeState();
}

class _ShakeState extends State<_Shake> with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );

  @override
  void initState() {
    super.initState();
    widget.ticks.addListener(_tick);
  }

  @override
  void didUpdateWidget(_Shake old) {
    super.didUpdateWidget(old);
    if (old.ticks != widget.ticks) {
      old.ticks.removeListener(_tick);
      widget.ticks.addListener(_tick);
    }
  }

  void _tick() {
    // The shake always plays, also with reduced motion (annotations#60).
    if (!mounted) return;
    if (!controller.isAnimating) controller.forward(from: 0);
  }

  @override
  void dispose() {
    widget.ticks.removeListener(_tick);
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    child: widget.child,
    builder: (context, child) {
      final t = controller.value;
      final dx = controller.isAnimating
          ? math.sin(t * math.pi * 6) * widget.distance * (1 - t)
          : 0.0;
      return Transform.translate(offset: Offset(dx, 0), child: child);
    },
  );
}
