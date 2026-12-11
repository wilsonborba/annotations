import 'package:flutter/material.dart';

import '../../components/scope.dart';
import '../../components/controls.dart';
import '../../handlers/paper_handler.dart';

/// Accessible resource actions in the own browser reader. The strip is outside
/// the paper, so it never covers ink or changes saved block/capture geometry.
class ReaderResources extends StatefulWidget {
  const ReaderResources({
    super.key,
    required this.paper,
    required this.onOpen,
    this.isFileFailed,
    this.onRetryFile,
  });
  final PaperHandler paper;
  final Future<void> Function(String itemId) onOpen;
  final bool Function(String fileId)? isFileFailed;
  final Future<void> Function(String fileId)? onRetryFile;

  @override
  State<ReaderResources> createState() => _ReaderResourcesState();
}

class _ReaderResourcesState extends State<ReaderResources> {
  final _scroll = ScrollController();
  final _opening = <String>{};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _open(String id) async {
    if (widget.paper.locked || !_opening.add(id)) return;
    setState(() {});
    try {
      await widget.onOpen(id);
    } on Object {
      if (mounted) {
        showAppToast(
          context,
          context.tr('cardOpenFailed'),
          tone: AppToastTone.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _opening.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.paper, widget.paper.files]),
    builder: (context, _) {
      final document = widget.paper.document.toJson();
      final raw = document['items'] ?? document['blocks'];
      final items = raw is List
          ? raw
                .whereType<Map>()
                .where(
                  (item) =>
                      item['restricted'] != true &&
                      (item['file_id'] is String || item['url'] is String),
                )
                .toList()
          : const <Map>[];
      if (items.isEmpty) return const SizedBox.shrink();
      return Padding(
        key: const Key('reader-resources'),
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.tr('readerResources'),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 144),
              child: Scrollbar(
                controller: _scroll,
                child: ListView(
                  controller: _scroll,
                  primary: false,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [for (final item in items) _row(context, item)],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _row(BuildContext context, Map item) {
    final id = item['id'] as String;
    final fileId = item['file_id'] as String?;
    final info = fileId == null ? null : widget.paper.files.info(fileId);
    final fileLoading = fileId != null && widget.paper.files.isLoading(fileId);
    final fileFailed =
        fileId != null &&
        !fileLoading &&
        (widget.isFileFailed?.call(fileId) ?? false);
    final url = item['url'] as String?;
    final caption = (item['title'] as String?)?.trim();
    final label = fileId != null
        ? (info?.name.trim().isNotEmpty == true
              ? info!.name
              : context.tr(
                  fileLoading
                      ? 'readerFileLoading'
                      : fileFailed
                      ? 'readerFileLoadFailed'
                      : 'readerFileUnavailable',
                ))
        : (caption?.isNotEmpty == true ? caption! : url ?? '');
    return Row(
      key: Key('reader-resource-$id'),
      children: [
        Icon(
          fileId != null ? Icons.insert_drive_file_outlined : Icons.link,
          size: 18,
          color: fileFailed ? Theme.of(context).colorScheme.error : null,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Tooltip(
            message: label,
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ),
        const SizedBox(width: 8),
        if (fileFailed && widget.onRetryFile != null)
          TextButton(
            key: Key('reader-resource-retry-$id'),
            onPressed: _opening.contains(id)
                ? null
                : () async {
                    setState(() => _opening.add(id));
                    try {
                      await widget.onRetryFile!(fileId);
                    } finally {
                      if (mounted) setState(() => _opening.remove(id));
                    }
                  },
            child: Text(context.tr('retry')),
          )
        else
          Tooltip(
            message:
                '${context.tr(fileId == null ? 'cardOpen' : 'readerPreview')} · $label',
            child: TextButton(
              key: Key('reader-resource-open-$id'),
              onPressed:
                  widget.paper.locked ||
                      _opening.contains(id) ||
                      (fileId != null && info == null)
                  ? null
                  : () => _open(id),
              child: Text(
                context.tr(fileId == null ? 'cardOpen' : 'readerPreview'),
              ),
            ),
          ),
      ],
    );
  }
}
