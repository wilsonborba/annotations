import 'package:flutter/material.dart';
import 'package:reports_view/reports_view.dart';

import '../../../domain/models/reports_embed_data.dart';
import 'paper_control.dart';
import 'scope.dart';

/// Displays an authorized Reports page in the bounds of a note card.
/// Access states never show report metadata or values.
class ReportsEmbedCard extends StatelessWidget {
  const ReportsEmbedCard({
    super.key,
    required this.data,
    required this.loading,
    required this.snapshot,
    this.onRetry,
    this.onSignIn,
    this.onOpen,
    this.onRefresh,
    this.updatedAt,
  });

  final ReportsEmbedData? data;
  final bool loading;
  final bool snapshot;
  final VoidCallback? onRetry;
  final VoidCallback? onSignIn;
  final VoidCallback? onOpen;

  /// Loads the live data again now; null hides the button.
  final VoidCallback? onRefresh;

  /// When the card last got its live data (annotations#90).
  final DateTime? updatedAt;

  static const _palette = ReportPalette(
    canvas: Color(0xFFFFFFFF),
    surface: Color(0xFFF4F4F5),
    surfaceAlt: Color(0xFFE9E9EC),
    border: Color(0xFFE4E4E7),
    textPrimary: Color(0xFF1E1E1E),
    textMuted: Color(0xFF52525B),
    accent: Color(0xFF7C3AED),
    onAccent: Color(0xFFFFFFFF),
    positive: Color(0xFF16A34A),
    warning: Color(0xFFCA8A04),
    negative: Color(0xFFDC2626),
    info: Color(0xFF0891B2),
    caution: Color(0xFFEA580C),
    series: [
      Color(0xFFEB6834),
      Color(0xFF0F9FA8),
      Color(0xFF008300),
      Color(0xFFE87BA4),
      Color(0xFFEDA100),
      Color(0xFFE34948),
      Color(0xFF6250D6),
      Color(0xFF1BAF7A),
    ],
    other: Color(0xFFA8A8A8),
    highlight: Color(0xFF16A34A),
  );

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final reportTheme = _palette.toTheme(brightness);
    final d = data;
    final readable = d?.canRender == true;
    final header = _header(context, d, readable);
    final body = readable
        ? _ReportsChart(
            data: d!,
            preview:
                !snapshot &&
                onOpen != null &&
                d.state == ReportsEmbedState.readable,
          )
        : _status(context, d);
    return Theme(
      data: reportTheme,
      child: Material(
        color: _palette.canvas,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border.fromBorderSide(
                BorderSide(color: Color(0xFFE4E4E7)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                Expanded(child: body),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, ReportsEmbedData? d, bool readable) {
    final label = context.tr(snapshot ? 'reportsSnapshot' : 'reportsLive');
    final stamp = snapshot && d?.capturedAt != null
        ? context.tr('reportsCaptured', {'date': _date(d!.capturedAt!)})
        : null;
    final offline = d?.state == ReportsEmbedState.offline;
    final updated = !snapshot && !offline && readable && updatedAt != null
        ? context.tr('reportsUpdated', {'time': _time(updatedAt!)})
        : null;
    return Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      color: _palette.surface,
      child: Row(
        children: [
          Expanded(
            child: Text(
              [
                if (readable) label else _stateTitle(context, d),
                if (readable && stamp != null) stamp,
                ?updated,
                if (offline) context.tr('reportsOffline'),
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: _palette.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (offline && d?.cachedAt != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                context.tr('reportsLastSaved', {'date': _date(d!.cachedAt!)}),
                style: Theme.of(
                  context,
                ).textTheme.labelSmall?.copyWith(color: _palette.textMuted),
              ),
            ),
          if (readable && !snapshot && onRefresh != null)
            PaperControl(
              child: IconButton(
                key: const Key('reports-refresh'),
                tooltip: context.tr('reportsRefresh'),
                visualDensity: VisualDensity.compact,
                onPressed: loading ? null : onRefresh,
                icon: loading
                    ? const SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 16),
              ),
            ),
          if (readable && onOpen != null)
            PaperControl(
              child: IconButton(
                key: const Key('reports-open-in-reports'),
                tooltip: context.tr('reportsOpen'),
                visualDensity: VisualDensity.compact,
                onPressed: onOpen,
                icon: const Icon(Icons.open_in_new, size: 16),
              ),
            ),
        ],
      ),
    );
  }

  Widget _status(BuildContext context, ReportsEmbedData? d) {
    final state = d?.state;
    final message = switch (state) {
      ReportsEmbedState.restricted => context.tr('reportsRestricted'),
      ReportsEmbedState.signInRequired => context.tr('reportsSignInRequired'),
      ReportsEmbedState.unavailable => context.tr('reportsUnavailable'),
      ReportsEmbedState.offline => context.tr('reportsOfflineUnavailable'),
      ReportsEmbedState.readable || null => context.tr('reportsLoading'),
    };
    // Sign-in and permission states also open the report in the browser.
    final gated =
        state == ReportsEmbedState.signInRequired ||
        state == ReportsEmbedState.restricted;
    final action = state == ReportsEmbedState.signInRequired
        ? onSignIn
        : (state == ReportsEmbedState.restricted ? null : onRetry);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (loading || state == null)
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else if (state == ReportsEmbedState.restricted)
              const Icon(Icons.lock_outline, size: 20)
            else
              const Icon(Icons.insert_chart_outlined, size: 20),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
            Wrap(
              alignment: WrapAlignment.center,
              children: [
                if (action != null)
                  PaperControl(
                    child: TextButton.icon(
                      key: const Key('reports-retry'),
                      onPressed: action,
                      icon: Icon(
                        state == ReportsEmbedState.signInRequired
                            ? Icons.login
                            : Icons.refresh,
                        size: 15,
                      ),
                      label: Text(
                        state == ReportsEmbedState.signInRequired
                            ? context.tr('reportsSignIn')
                            : context.tr('reportsRetry'),
                        maxLines: 1,
                      ),
                    ),
                  ),
                if (gated && onOpen != null)
                  PaperControl(
                    child: TextButton.icon(
                      key: const Key('reports-open-from-status'),
                      onPressed: onOpen,
                      icon: const Icon(Icons.open_in_new, size: 15),
                      label: Text(context.tr('reportsOpen'), maxLines: 1),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _stateTitle(BuildContext context, ReportsEmbedData? d) => 'Reports';

  String _date(DateTime at) => at.toLocal().toIso8601String().split('T').first;

  /// The time of [at]; with its date when it is not today.
  String _time(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final time = '${two(local.hour)}:${two(local.minute)}';
    final today =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    return today ? time : '${_date(local)} $time';
  }
}

/// The chart of a card, built once for its data. The page rebuilds its
/// cards on each edit, scroll and zoom; a card with the same data keeps its
/// chart, so a large dataset does not block each frame (annotations#79).
/// Theme and language changes still reach the chart through its context.
class _ReportsChart extends StatefulWidget {
  const _ReportsChart({required this.data, required this.preview});

  final ReportsEmbedData data;
  final bool preview;

  @override
  State<_ReportsChart> createState() => _ReportsChartState();
}

class _ReportsChartState extends State<_ReportsChart> {
  late Widget _chart;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _chart = _buildChart();
  }

  @override
  void didUpdateWidget(_ReportsChart old) {
    super.didUpdateWidget(old);
    if (!identical(old.data, widget.data) || old.preview != widget.preview) {
      _chart = _buildChart();
    }
  }

  Widget _buildChart() {
    final data = widget.data;
    final page = data.page!;
    final descriptor = page.descriptor;
    final slot = Slot(descriptor.datasetId);
    final title = descriptor.title.trim().isEmpty
        ? descriptor.datasetId
        : descriptor.title;
    final meta = descriptor.meta;
    final source = meta?.source.trim() ?? '';
    final selectedPeriod = data.reference?.period;
    final dates = [selectedPeriod?.from ?? meta?.periodStart, selectedPeriod?.to ?? meta?.periodEnd].nonNulls
        .map((date) => date.trim())
        .where((date) => date.isNotEmpty)
        .toSet();
    final period = data.reportView?.period;
    if (dates.isEmpty && period != null) {
      dates.addAll(
        [
          period.start,
          period.end,
        ].map((date) => date.trim()).where((date) => date.isNotEmpty),
      );
    }
    final visual = VisualChooser.resolve(page, slot);
    final limit = widget.preview ? VisualChooser.previewLimit(visual) : null;
    final count = page.totalRows > page.rows.length
        ? page.totalRows
        : page.rows.length;
    final tier = meta?.tier ?? descriptor.dataTier;
    final labels = [
      if (tier == 'sample') context.tr('reportsSample'),
      if (tier == 'real') context.tr('reportsReal'),
      if (tier == 'hybrid') context.tr('reportsHybrid'),
      if (source.isNotEmpty) source,
      if (dates.isNotEmpty) dates.join(' – '),
      if (limit != null && count > limit && visual != Visual.map)
        context.tr('reportsPreviewRows', {
          'shown': '${page.rows.length.clamp(0, limit)}',
          'total': '$count',
        }),
    ];
    final text = Theme.of(context).textTheme;
    return Semantics(
      key: const Key('reports-chart-body'),
      label: ChartFrame.semanticsSummary(page, title: title),
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.titleSmall,
            ),
            if (descriptor.description.trim().isNotEmpty)
              Text(
                descriptor.description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall,
              ),
            if (labels.isNotEmpty)
              Text(
                labels.join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: text.labelSmall,
              ),
            Expanded(
              child: ChartFrame.body(
                state: page.rows.isEmpty
                    ? ChartFrameState.empty
                    : ChartFrameState.ready,
                child: LayoutBuilder(
                  builder: (context, box) => VisualChooser.build(
                    page,
                    slot,
                    full: !widget.preview,
                    height: box.maxHeight,
                    frame: box.maxWidth,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _chart;
}
