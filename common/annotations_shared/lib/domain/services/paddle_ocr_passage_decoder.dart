import 'transcription_draft_service.dart';
import 'original_item_to_typed.dart';

/// Maps recognized `note-typed` block output onto ordered review passages
/// while preserving structured items and keeping item provenance traceable.
List<TranscriptionPassage> decodePaddleOcrPassages(
  Map<String, Object?> resultDocument,
  List<Map<String, dynamic>> selectedSourceItems,
) {
  final ordered = TranscriptionDraftService.orderForTyped(selectedSourceItems);
  if (ordered.isEmpty) return const [];

  final blockTexts = _extractBlockTexts(resultDocument);
  final nonInk = <Map<String, dynamic>>[];
  final ink = <Map<String, dynamic>>[];
  for (final item in ordered) {
    final kind = '${item['kind'] ?? ''}';
    if (kind == 'stroke' || kind == 'shape' || kind == 'group') {
      ink.add(item);
    } else {
      nonInk.add(item);
    }
  }

  final passages = <TranscriptionPassage>[];
  for (final item in nonInk) {
    passages.add(_preservedOrTextPassage(item));
  }

  if (ink.isNotEmpty) {
    final clusters = _clusterInkItems(ink);
    if (blockTexts.length == clusters.length && blockTexts.isNotEmpty) {
      for (var i = 0; i < clusters.length; i++) {
        passages.add(_inkPassageFromCluster(clusters[i], blockTexts[i]));
      }
    } else {
      final combined = blockTexts.join('\n').trim();
      passages.add(_inkPassageFromCluster(ink, combined));
    }
  }

  passages.sort((a, b) {
    final cy = a.y.compareTo(b.y);
    return cy != 0 ? cy : a.x.compareTo(b.x);
  });
  return List.unmodifiable(passages);
}

List<String> _extractBlockTexts(Map<String, Object?> doc) {
  final rawBlocks = doc['blocks'];
  if (rawBlocks is! List) return const [];
  final out = <String>[];
  for (final block in rawBlocks) {
    if (block is! Map) continue;
    final spans = block['spans'];
    if (spans is List) {
      final text = spans
          .whereType<Map>()
          .map((s) => '${s['text'] ?? ''}')
          .join()
          .trim();
      if (text.isNotEmpty) out.add(text);
    }
  }
  return out;
}

TranscriptionPassage _preservedOrTextPassage(Map<String, dynamic> item) {
  final id = '${item['id']}';
  final kind = '${item['kind'] ?? ''}';
  final x = _itemX(item);
  final y = _itemY(item);
  final hash = TranscriptionDraftService.hashPart(item);
  switch (kind) {
    case 'text':
      final spans = item['spans'];
      final text = spans is List
          ? spans.whereType<Map>().map((s) => '${s['text'] ?? ''}').join()
          : '${item['text'] ?? ''}';
      return TranscriptionPassage(
        partId: id,
        sourceItemIds: [id],
        sourceHash: hash,
        y: y,
        x: x,
        kind: TranscriptionPassageKind.text,
        text: text,
        feedbackAccepted: true,
      );
    case 'table':
      return TranscriptionPassage(
        partId: id,
        sourceItemIds: [id],
        sourceHash: hash,
        y: y,
        x: x,
        kind: TranscriptionPassageKind.table,
        text: '',
        feedbackAccepted: true,
        preservedData: {...item, 'typed_blocks': originalItemToTyped(item)},
      );
    case 'image':
      return TranscriptionPassage(
        partId: id,
        sourceItemIds: [id],
        sourceHash: hash,
        y: y,
        x: x,
        kind: TranscriptionPassageKind.image,
        text: '',
        feedbackAccepted: true,
        preservedData: {...item, 'typed_blocks': originalItemToTyped(item)},
      );
    default:
      return TranscriptionPassage(
        partId: id,
        sourceItemIds: [id],
        sourceHash: hash,
        y: y,
        x: x,
        kind: TranscriptionPassageKind.card,
        text: '',
        feedbackAccepted: true,
        preservedData: {...item, 'typed_blocks': originalItemToTyped(item)},
      );
  }
}

TranscriptionPassage _inkPassageFromCluster(
  List<Map<String, dynamic>> cluster,
  String text,
) {
  final ids = [for (final item in cluster) '${item['id']}'];
  final minY = cluster.map(_itemY).reduce((a, b) => a < b ? a : b);
  final minX = cluster.map(_itemX).reduce((a, b) => a < b ? a : b);
  final hash = cluster.map(TranscriptionDraftService.hashPart).join('|');
  final trimmed = text.trim();
  return TranscriptionPassage(
    partId: ids.first,
    sourceItemIds: ids,
    sourceHash: hash,
    y: minY,
    x: minX,
    kind: trimmed.isEmpty
        ? TranscriptionPassageKind.inkFallback
        : TranscriptionPassageKind.text,
    text: trimmed,
    uncertain: trimmed.isEmpty,
  );
}

List<List<Map<String, dynamic>>> _clusterInkItems(
  List<Map<String, dynamic>> items,
) {
  final bounds = [for (final item in items) _boundsFor(item)];
  final heights = [for (final b in bounds) (b.$4 - b.$2).clamp(4.0, 1e6)]
    ..sort();
  final medianH = heights[heights.length ~/ 2].clamp(10.0, 1e6);

  final clusters = <List<Map<String, dynamic>>>[];
  final ranges = <(double, double)>[];

  for (var i = 0; i < items.length; i++) {
    final (_, minY, _, maxY) = bounds[i];
    var match = -1;
    for (var j = 0; j < ranges.length; j++) {
      final (lyMin, lyMax) = ranges[j];
      if (minY <= lyMax + medianH * 0.35 && maxY >= lyMin - medianH * 0.35) {
        match = j;
        break;
      }
    }
    if (match >= 0) {
      ranges[match] = (
        ranges[match].$1 < minY ? ranges[match].$1 : minY,
        ranges[match].$2 > maxY ? ranges[match].$2 : maxY,
      );
      clusters[match].add(items[i]);
    } else {
      ranges.add((minY, maxY));
      clusters.add([items[i]]);
    }
  }
  return clusters;
}

(double, double, double, double) _boundsFor(Map<String, dynamic> item) {
  final minX = _itemX(item);
  final minY = _itemY(item);
  final w = (item['width'] as num?)?.toDouble() ?? 10.0;
  final h = (item['height'] as num?)?.toDouble() ?? 20.0;
  return (minX, minY, minX + w, minY + h);
}

double _itemX(Map<String, dynamic> item) {
  final x = (item['x'] as num?)?.toDouble();
  if (x != null) return x;
  final nodes = item['nodes'] as List?;
  if (nodes != null && nodes.isNotEmpty && nodes.first is Map) {
    final nx = ((nodes.first as Map)['x'] as num?)?.toDouble();
    if (nx != null) return nx / 100.0;
  }
  final center = item['center'];
  if (center is Map && center['x'] is num) {
    return (center['x'] as num).toDouble();
  }
  final pts = item['points'] as List?;
  if (pts != null && pts.isNotEmpty && pts.first is Map) {
    return ((pts.first as Map)['x'] as num?)?.toDouble() ?? 0.0;
  }
  return 0.0;
}

double _itemY(Map<String, dynamic> item) {
  final y = (item['y'] as num?)?.toDouble();
  if (y != null) return y;
  final nodes = item['nodes'] as List?;
  if (nodes != null && nodes.isNotEmpty && nodes.first is Map) {
    final ny = ((nodes.first as Map)['y'] as num?)?.toDouble();
    if (ny != null) return ny / 100.0;
  }
  final center = item['center'];
  if (center is Map && center['y'] is num) {
    return (center['y'] as num).toDouble();
  }
  final pts = item['points'] as List?;
  if (pts != null && pts.isNotEmpty && pts.first is Map) {
    return ((pts.first as Map)['y'] as num?)?.toDouble() ?? 0.0;
  }
  return 0.0;
}
