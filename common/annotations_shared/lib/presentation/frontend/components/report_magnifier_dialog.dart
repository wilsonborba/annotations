import 'package:flutter/material.dart';
import '../../../domain/models/reports_embed_data.dart';
import 'reports_embed_card.dart';
import 'scope.dart';

/// A separate reading surface; magnification never changes a note, card frame
/// or ink/export coordinates. Canvas gestures cannot update this controller.
class ReportMagnifierDialog extends StatefulWidget {
  const ReportMagnifierDialog({
    super.key,
    required this.data,
    required this.snapshot,
  });
  final ReportsEmbedData data;
  final bool snapshot;
  static const minScale = .5, maxScale = 3.0, step = .25;
  @override
  State<ReportMagnifierDialog> createState() => _ReportMagnifierDialogState();
}

class _ReportMagnifierDialogState extends State<ReportMagnifierDialog> {
  final _transform = TransformationController();
  double _scale = 1;
  void _set(double value) {
    setState(() {
      _scale = value.clamp(
        ReportMagnifierDialog.minScale,
        ReportMagnifierDialog.maxScale,
      );
      _transform.value = Matrix4.diagonal3Values(_scale, _scale, 1);
    });
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
    child: SizedBox(
      width: 1100,
      height: 760,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: LayoutBuilder(
              builder: (context, box) {
                final title = Text(
                  context.tr('reportsViewerTitle'),
                  style: Theme.of(context).textTheme.titleMedium,
                );
                final close = IconButton(
                  key: const Key('report-content-close'),
                  tooltip: context.tr('close'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                );
                final controls = <Widget>[
                  IconButton(
                    key: const Key('report-content-minus'),
                    tooltip: context.tr('reportsContentSmaller'),
                    onPressed: _scale <= ReportMagnifierDialog.minScale
                        ? null
                        : () => _set(_scale - ReportMagnifierDialog.step),
                    icon: const Icon(Icons.remove),
                  ),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      '${(_scale * 100).round()}%',
                      key: const Key('report-content-scale'),
                    ),
                  ),
                  IconButton(
                    key: const Key('report-content-plus'),
                    tooltip: context.tr('reportsContentLarger'),
                    onPressed: _scale >= ReportMagnifierDialog.maxScale
                        ? null
                        : () => _set(_scale + ReportMagnifierDialog.step),
                    icon: const Icon(Icons.add),
                  ),
                  IconButton(
                    key: const Key('report-content-reset'),
                    tooltip: context.tr('reportsContentReset'),
                    onPressed: () => _set(1),
                    icon: const Icon(Icons.restart_alt),
                  ),
                ];
                if (box.maxWidth < 420) {
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(child: title),
                          close,
                        ],
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: controls,
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: title),
                    ...controls,
                    close,
                  ],
                );
              },
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final viewport = Size(box.maxWidth, box.maxHeight);
                return ClipRect(
                  child: InteractiveViewer(
                    transformationController: _transform,
                    scaleEnabled: false,
                    constrained: false,
                    minScale: ReportMagnifierDialog.minScale,
                    maxScale: ReportMagnifierDialog.maxScale,
                    child: IgnorePointer(
                      child: SizedBox(
                        width: viewport.width,
                        height: viewport.height,
                        child: ReportsEmbedCard(
                          data: widget.data,
                          loading: false,
                          snapshot: widget.snapshot,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
