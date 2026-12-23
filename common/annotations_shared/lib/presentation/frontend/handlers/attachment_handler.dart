/// Files and links on the paper (annotations#34, B9).
///
/// Adding: the file picker, paste and drag and drop give files and links.
/// A file is first copied into the local store; while it copies, a job
/// shows its name at the place where the card will be, and only a finished
/// copy becomes a card (never "ready" before the file is available). A
/// failed copy offers Retry or Cancel. Adding a file to a local note never
/// uploads it: the store has no network code.
///
/// Placing: the card goes to the first free place at or below the drop or
/// pointer position on the grid; it never covers or pushes a block (B9.2).
///
/// Actions: pictures and files Open, Save a copy, Replace and Remove; links
/// Open, Copy link, Edit link and Remove. Remove changes only the note: the
/// original file on the computer is never touched. Replace keeps the place
/// and the size, and a failure keeps the original.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/note_limits.dart';
import '../../../dal/local/native_open.dart';
import '../../../domain/models/local_note.dart';
import '../../../domain/models/note_document.dart';
import '../../../domain/services/card_content.dart';
import '../../../domain/services/csv_table_layout.dart';
import '../../../domain/services/editor_rules.dart';
import '../../../domain/services/note_history.dart';
import '../../../domain/services/object_selection.dart';
import '../components/card_layout.dart';
import '../components/tokens.dart';
import 'paper_handler.dart';

/// A file to add: a path on this device, or bytes (web, paste).
@immutable
final class AttachmentSource {
  const AttachmentSource.path(String this.path, {required this.name})
    : bytes = null;
  const AttachmentSource.bytes(Uint8List this.bytes, {required this.name})
    : path = null;
  final String? path;
  final Uint8List? bytes;
  final String name;
  String get type => mediaTypeFor(name);
}

enum AttachmentJobState { copying, failed }

/// A file that is being copied, or whose copy failed.
final class AttachmentJob {
  AttachmentJob._(this.source, this.at, this.replacing);
  final AttachmentSource source;

  /// Where the card goes, in page units.
  final Offset at;

  /// The item that the file replaces, or null for a new card.
  final String? replacing;
  AttachmentJobState state = AttachmentJobState.copying;
  bool cancelled = false;
}

/// What a link card knows from the server (annotations_api#28): title,
/// site name, description. Null when there is no preview.
typedef LinkPreviewSource = Future<Map<String, Object?>?> Function(String url);

class AttachmentHandler extends ChangeNotifier {
  AttachmentHandler({
    required this.paper,
    this.preview,
    String Function()? newId,
    this.pickFiles,
    this.saveLocation,
    this.launch,
    this.openFile,
  }) : newId = newId ?? _randomId;

  final PaperHandler paper;

  /// Link previews from the server for cloud notes; null keeps links local.
  final LinkPreviewSource? preview;
  final String Function() newId;

  /// The file picker and the save dialog; the defaults are the system ones.
  final Future<List<fs.XFile>> Function()? pickFiles;
  final Future<String?> Function(String suggestedName)? saveLocation;

  /// Opens a link or a file with the system; the default is url_launcher.
  final Future<bool> Function(Uri uri)? launch;

  /// Opens a stored file in a device app. The default is Android's standard
  /// open request on Android (annotations#89), and [launch] elsewhere.
  final Future<bool> Function(LocalAttachment file)? openFile;

  final jobs = ValueNotifier<List<AttachmentJob>>(const []);

  static String _randomId() {
    final r = math.Random.secure();
    return [
      for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16),
    ].map((h) => h.padLeft(2, '0')).join();
  }

  CardStyle get _style =>
      CardStyle(text: paper.textStyle, colors: AppColors.light);

  /// Where a new card goes without a drop point: the last pointer position
  /// on the page, or near the top left of the visible page.
  Offset defaultPlace([Offset? at]) {
    if (at != null) return at;
    final v = paper.view.value;
    return v == null
        ? const Offset(24, 24)
        : v.visiblePage.topLeft + const Offset(24, 24);
  }

  // Adding ---------------------------------------------------------------

  Future<AttachmentSource> _sourceForPickedFile(fs.XFile f) async {
    final fallbackName = f.path.isEmpty
        ? 'attachment'
        : f.path.split(RegExp(r'[/\\]')).last;
    final name = f.name.isNotEmpty ? f.name : fallbackName;
    if (kIsWeb || f.path.isEmpty || f.path.startsWith('content://')) {
      return AttachmentSource.bytes(await f.readAsBytes(), name: name);
    }
    return AttachmentSource.path(f.path, name: name);
  }

  /// Opens the file picker and adds the chosen files at [at].
  Future<void> pick({Offset? at}) async {
    if (!paper.editingEnabled) return;
    final files = await (pickFiles ?? fs.openFiles)();
    if (!paper.editingEnabled) return;
    var place = defaultPlace(at);
    for (final f in files) {
      add(await _sourceForPickedFile(f), place);
      place += const Offset(0, 16);
    }
  }

  Future<bool> addVoiceRecording(
    Uint8List bytes,
    String name,
    String type, {
    required Map<String, Object?> recording,
    bool Function(String id, String fileId)? addTyped,
  }) async {
    bool writable() =>
        !paper.isDisposed &&
        paper.editingEnabled &&
        !paper.controlsLocked &&
        paper.hasHistory;
    if (!writable()) return false;
    final store = paper.autosave.files;
    final file = await store.importBytes(bytes, name: name, type: type);
    var accepted = false;
    try {
      if (!writable()) return false;
      final id = 'voice-${newId()}';
      paper.files.remember(file);
      if (addTyped != null) {
        accepted = addTyped(id, file.id);
      } else {
        final item = await _itemFor(file);
        if (!writable()) return false;
        item['id'] = id;
        item.addAll(recording);
        accepted = _placeNew(item, defaultPlace(null));
      }
      return accepted;
    } finally {
      if (!accepted) await store.discardAttachment(file.id);
    }
  }

  /// Copies [source] into the store and adds its card at [at]. The job
  /// shows until the card is there or the user cancels.
  void add(AttachmentSource source, Offset at, {String? replacing}) {
    if (!paper.editingEnabled) return;
    final job = AttachmentJob._(source, at, replacing);
    jobs.value = [...jobs.value, job];
    unawaited(_run(job));
  }

  Future<void> _run(AttachmentJob job) async {
    final store = paper.autosave.files;
    LocalAttachment? stored;
    try {
      final s = job.source;
      stored = s.bytes != null
          ? await store.importBytes(s.bytes!, name: s.name, type: s.type)
          : await store.importFile(s.path!, type: s.type);
      if (job.cancelled || !paper.editingEnabled) {
        await store.discardAttachment(stored.id);
        return;
      }
      paper.files.remember(stored);
      final item = await _itemFor(stored);
      if (!paper.editingEnabled) {
        await store.discardAttachment(stored.id);
        return;
      }
      final placed = job.replacing == null
          ? _placeNew(item, job.at)
          : _replace(job.replacing!, item);
      if (!placed) {
        await store.discardAttachment(stored.id);
        _fail(job);
        return;
      }
      _finish(job);
    } on Object {
      if (stored != null) await store.discardAttachment(stored.id);
      if (!job.cancelled) _fail(job);
    }
  }

  void _fail(AttachmentJob job) {
    job.state = AttachmentJobState.failed;
    jobs.value = [...jobs.value];
    notifyListeners();
  }

  void _finish(AttachmentJob job) {
    jobs.value = [
      for (final j in jobs.value)
        if (!identical(j, job)) j,
    ];
    notifyListeners();
  }

  /// Copies the file of a failed job again.
  void retry(AttachmentJob job) {
    if (!paper.editingEnabled) return;
    job.state = AttachmentJobState.copying;
    job.cancelled = false;
    jobs.value = [...jobs.value];
    unawaited(_run(job));
  }

  /// Drops a job: a copy that is still running is discarded when it ends.
  void cancel(AttachmentJob job) {
    job.cancelled = true;
    _finish(job);
  }

  /// The card JSON of a stored file, without its place.
  Future<Map<String, Object?>> _itemFor(LocalAttachment file) async {
    final kind = cardKindFor(file.type);
    final id = newId();
    final store = paper.autosave.files;
    switch (kind) {
      case 'image':
        var (w, h) = (320.0, 240.0);
        final bytes = await store.readAttachment(file.id);
        if (bytes != null) {
          final codec = await ui.instantiateImageCodec(bytes);
          final frame = await codec.getNextFrame();
          w = frame.image.width.toDouble();
          h = frame.image.height.toDouble();
          frame.image.dispose();
          codec.dispose();
        }
        final width = _gridWidth(math.min(w, 400));
        return {
          'id': id,
          'kind': 'image',
          'width': width,
          'height': _round(width * h / math.max(w, 1)),
          'file_id': file.id,
        };
      case 'pdf_preview':
        final bytes = await store.readAttachment(file.id);
        final info = bytes == null ? null : pdfInfo(bytes);
        final width = _gridWidth(240);
        final ratio = info == null ? 842 / 595 : info.height / info.width;
        return {
          'id': id,
          'kind': 'pdf_preview',
          'width': width,
          'height': _round(width * ratio),
          'file_id': file.id,
        };
      case 'csv_table':
        return {
          'id': id,
          'kind': 'csv_table',
          'width': _gridWidth(480),
          'height': 240,
          'file_id': file.id,
        };
      default:
        final item = <String, Object?>{
          'id': id,
          'kind': 'file_card',
          'width': _gridWidth(320),
          'file_id': file.id,
        };
        item['height'] = _measure(item);
        return item;
    }
  }

  /// A width on the grid that fits the page.
  int _gridWidth(num width) {
    final page = EditorGrid.floor(paper.pageWidth);
    return math.max(EditorGrid.cell, math.min(EditorGrid.round(width), page));
  }

  num _round(num v) => (v * 100).round() / 100;

  /// Places an already-prepared structured card using the same snapping,
  /// free-space search, overlap validation and history path as imported
  /// attachments. The caller must have completed any required owner-scoped
  /// creation before invoking this method.
  bool addStructuredCard(Map<String, Object?> item, {Offset? at}) {
    if (!paper.editingEnabled ||
        item['id'] is! String ||
        item['kind'] is! String ||
        item['width'] is! num ||
        item['height'] is! num) {
      return false;
    }
    final normalized = {...item, 'width': _gridWidth(item['width'] as num)};
    return _placeNew(normalized, defaultPlace(at));
  }

  num _measure(Map<String, Object?> item) =>
      measureCard(
        item,
        (item['width'] as num).toDouble(),
        _style,
        paper.files,
      ) ??
      (item['height'] as num? ?? 80);

  /// Adds [item] at the first free grid place at or below [at]. False when
  /// no place is found in a long stretch of the page.
  ///
  /// The editor rules let a new object cover drawings and the wrapped part
  /// of a task card (annotations#72), so the search first looks for a place
  /// clear of them. When there is none, the first place that the rules
  /// accept is used, as before.
  bool _placeNew(Map<String, Object?> item, Offset at) {
    final obstacles = paper.placementObstacles();
    if (obstacles.isNotEmpty) {
      if (_placeAt(item, at, obstacles) case final bool placed) return placed;
    }
    return _placeAt(item, at, const []) ?? false;
  }

  /// [_placeNew] with [obstacles] kept one free cell away. Null when no
  /// place is found; else whether the add was accepted.
  bool? _placeAt(Map<String, Object?> item, Offset at, List<Rect> obstacles) {
    final width = item['width'] as num;
    final x = EditorGrid.floor(
      at.dx.clamp(0, math.max(0, paper.pageWidth - width)),
    );
    final y0 = EditorGrid.floor(math.max(0, at.dy));
    NoteDocument upgrade(NoteDocument document) =>
        item['kind'] == 'reports_embed' &&
            const [
              'period_field',
              'period_from',
              'period_to',
            ].any(item.containsKey) &&
            document.schema.family == DocumentFamily.original &&
            document.schema.version < 3
        ? NoteDocument.fromJson(
            document.toJson(),
            schema: DocumentSchema('note-original', 3),
          )
        : document;
    final document = upgrade(paper.document);
    for (var step = 0; step < 2000; step++) {
      final y = y0 + step * EditorGrid.cell;
      final candidate = {...item, 'x': x, 'y': y};
      // A free cell around a new card, so cards do not touch (a probe
      // only: the card itself keeps its size).
      const gap = EditorGrid.cell;
      final room = {
        ...item,
        'x': math.max(0, x - gap),
        'y': math.max(0, y - gap),
        'width': math.min(
          (item['width'] as num) + 2 * gap,
          EditorGrid.floor(paper.pageWidth),
        ),
        'height': (item['height'] as num) + 2 * gap,
      };
      if (obstacles.isNotEmpty) {
        final area = Rect.fromLTWH(
          (room['x'] as num).toDouble(),
          (room['y'] as num).toDouble(),
          (room['width'] as num).toDouble(),
          (room['height'] as num).toDouble(),
        );
        if (obstacles.any((o) => overlapsCells(area, o))) continue;
      }
      final probe = paper.session.rules.check(document, {
        'op': 'add',
        'item': room,
      });
      final d = probe.accepted
          ? paper.session.rules.check(document, {
              'op': 'add',
              'item': candidate,
            })
          : probe;
      if (d.accepted) {
        final decision = paper.apply(
          HistoryCommand(CommandKind.card),
          (rules, doc) =>
              rules.check(upgrade(doc), {'op': 'add', 'item': candidate}),
        );
        if (decision.accepted) {
          paper.select(ObjectSelection([candidate['id'] as String]));
          paper.revealRect(
            Rect.fromLTWH(
              (candidate['x'] as num).toDouble(),
              (candidate['y'] as num).toDouble(),
              (candidate['width'] as num).toDouble(),
              (candidate['height'] as num? ?? 80).toDouble(),
            ),
          );
        }
        return decision.accepted;
      }
      if (d.error?.rule != EditorRule.blockOverlap &&
          d.error?.rule != EditorRule.groupOverlap) {
        return false;
      }
    }
    return null;
  }

  /// Puts [item] where [id] is, with its place and size (B9.4); with
  /// [keepSize] false only the place is kept.
  bool _replace(String id, Map<String, Object?> item, {bool keepSize = true}) {
    final old = _json(id);
    if (old == null) return false;
    final next = {
      ...item,
      'id': id,
      for (final k in [
        'x',
        'y',
        if (keepSize) ...['width', 'height'],
      ])
        k: old[k],
    };
    final op = next['kind'] == old['kind']
        ? {'op': 'replace', 'item': next}
        : {
            'op': 'batch',
            'steps': [
              {'op': 'delete', 'id': id},
              {'op': 'add', 'item': next},
            ],
          };
    return paper
        .apply(
          HistoryCommand(CommandKind.card),
          (rules, doc) => rules.check(doc, op),
        )
        .accepted;
  }

  Map<String, Object?>? _json(String id) {
    final d = paper.document;
    final items = d is PaperDocument
        ? d.itemsJson
        : d is TypedDocument
        ? d.blocks.map((block) => block.toJson())
        : const <Map<String, Object?>>[];
    for (final it in items) {
      if (it['id'] == id) return it;
    }
    return null;
  }

  /// Adds a link card (a YouTube card for YouTube links) at [at]. False
  /// when [text] is not one web link or no place was found.
  Future<bool> addLink(String text, {Offset? at}) async {
    if (!paper.editingEnabled) return false;
    final url = normalizeWebLinkInput(text);
    if (url == null) return false;
    final item = await _linkItem(newId(), url);
    return _placeNew(item, defaultPlace(at));
  }

  Future<Map<String, Object?>> _linkItem(String id, String url) async {
    final youtube = isYoutubeUrl(url);
    Map<String, Object?>? data;
    if (preview case final p?) {
      try {
        data = await p(url);
      } on Object {
        data = null;
      }
    }
    String? text(String key) {
      final v = data?[key];
      return v is String && v.trim().isNotEmpty ? v.trim() : null;
    }

    final description = text('description');
    final kind = youtube
        ? 'youtube_card'
        : description != null
        ? 'website_card'
        : 'link_card';
    final item = <String, Object?>{
      'id': id,
      'kind': kind,
      'width': _gridWidth(kind == 'link_card' ? 320 : 400),
      'url': url,
      'title': ?text('title'),
      if (!youtube && text('site_name') != null) 'site_name': text('site_name'),
      if (kind == 'website_card') 'description': description,
    };
    item['height'] = _measure(item);
    return item;
  }

  /// Adds dropped (or pasted) files and links at [at] (page units).
  Future<void> drop(List<String> paths, List<String> texts, Offset at) async {
    if (!paper.editingEnabled) return;
    var place = at;
    for (final path in paths) {
      final name = path.split(RegExp(r'[/\\]')).lastWhere((s) => s.isNotEmpty);
      add(AttachmentSource.path(path, name: name), place);
      place += const Offset(0, 16);
    }
    for (final text in texts) {
      if (await addLink(text, at: place)) place += const Offset(0, 16);
    }
  }

  /// A wheel over a CSV table scrolls the table (internal scrolling).
  /// True when the table took it.
  bool wheel(Offset screen, Offset delta) {
    final v = paper.view.value, d = paper.document;
    if (v == null || d is! PaperDocument) return false;
    final p = v.toPage(screen);
    for (final it in d.itemsJson.reversed) {
      if (it['kind'] != 'csv_table') continue;
      final r = Rect.fromLTWH(
        (it['x'] as num).toDouble(),
        (it['y'] as num).toDouble(),
        (it['width'] as num).toDouble(),
        (it['height'] as num).toDouble(),
      );
      if (!r.contains(p)) continue;
      return paper.files.scrollTable(
        it['id'] as String,
        it['file_id'] as String,
        r.size,
        delta / v.zoom,
        layout: CsvTableLayout.fromItem(it),
      );
    }
    return false;
  }

  /// Whether [id] refers to a `csv_table` item in the current document.
  bool isCsvTable(String id) => _json(id)?['kind'] == 'csv_table';

  /// Raw JSON of the attachment item [id], or null if missing.
  Map<String, Object?>? attachmentItem(String id) => _json(id);

  static const _xlsxMime =
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

  /// Whether [id] refers to a `file_card` holding an `.xlsx` workbook.
  bool isExcelFile(String id) {
    final it = _json(id);
    if (it == null || it['kind'] != 'file_card') return false;
    final fileId = it['file_id'] as String?;
    if (fileId == null || fileId.isEmpty) return false;
    final info = paper.files.info(fileId);
    if (info == null) return false;
    final mime = info.type.split(';').first.trim().toLowerCase();
    return info.name.toLowerCase().endsWith('.xlsx') || mime == _xlsxMime;
  }

  /// Whether [id] is a CSV or Excel attachment editable in `ChartTablePage`.
  bool isEditableTableAttachment(String id) =>
      isCsvTable(id) || isExcelFile(id);

  /// Raw JSON of the `csv_table` item [id], or null if missing/other kind.
  Map<String, Object?>? csvTableItem(String id) {
    final it = _json(id);
    return it != null && it['kind'] == 'csv_table' ? it : null;
  }

  /// Whether `csv_table` [id] has any persisted custom column or row sizes.
  bool hasCustomCsvSizes(String id) {
    final it = csvTableItem(id);
    if (it == null) return false;
    final layout = CsvTableLayout.fromItem(it);
    return layout.columnWidths.isNotEmpty || layout.rowHeights.isNotEmpty;
  }

  static bool _sameSizeMaps(Object? a, Object? b) {
    if (a == null && b == null) return true;
    if (a is! Map || b is! Map || a.length != b.length) return false;
    for (final entry in a.entries) {
      final bv = b[entry.key];
      if (entry.value is! num || bv is! num) return false;
      if (((entry.value as num).toDouble() - bv.toDouble()).abs() >= 0.05) {
        return false;
      }
    }
    return true;
  }

  bool _commitCsvTableSizes(
    String id, {
    required Map<int, double> columnWidths,
    required Map<int, double> rowHeights,
  }) {
    if (!paper.editingEnabled) return false;
    final old = csvTableItem(id);
    if (old == null) return false;
    final next = Map<String, Object?>.of(old);
    final colsJson = CsvTableLayout.serializeSizes(
      columnWidths,
      defaultValue: defaultCsvColumnWidth,
      min: minCsvColumnWidth,
      max: maxCsvColumnWidth,
    );
    final rowsJson = CsvTableLayout.serializeSizes(
      rowHeights,
      defaultValue: defaultCsvRowHeight,
      min: minCsvRowHeight,
      max: maxCsvRowHeight,
    );
    if (colsJson == null) {
      next.remove('column_widths');
    } else {
      next['column_widths'] = colsJson;
    }
    if (rowsJson == null) {
      next.remove('row_heights');
    } else {
      next['row_heights'] = rowsJson;
    }
    if (_sameSizeMaps(old['column_widths'], next['column_widths']) &&
        _sameSizeMaps(old['row_heights'], next['row_heights'])) {
      paper.files.clearTablePreview(id);
      return false;
    }
    final accepted = paper
        .apply(
          HistoryCommand(CommandKind.resize),
          (rules, doc) => rules.check(doc, {'op': 'replace', 'item': next}),
        )
        .accepted;
    paper.files.clearTablePreview(id);
    if (accepted) {
      final fileId = old['file_id'] as String?;
      final w = (old['width'] as num?)?.toDouble();
      final h = (old['height'] as num?)?.toDouble();
      if (fileId != null && w != null && h != null) {
        paper.files.clampTableScroll(
          id,
          fileId,
          Size(math.max(0.0, w - 2.0), math.max(0.0, h - 2.0)),
          CsvTableLayout.fromItem(next),
        );
      }
    }
    return accepted;
  }

  /// Persists a custom width for column [col] of CSV table [id].
  bool setCsvColumnWidth(String id, int col, double width) {
    if (col < 0 || col > 100000 || !width.isFinite) return false;
    final old = csvTableItem(id);
    if (old == null) return false;
    final current = CsvTableLayout.fromItem(old);
    final nextCols = Map<int, double>.of(current.columnWidths)
      ..[col] = width.clamp(minCsvColumnWidth, maxCsvColumnWidth).toDouble();
    return _commitCsvTableSizes(
      id,
      columnWidths: nextCols,
      rowHeights: current.rowHeights,
    );
  }

  /// Persists a custom height for row [row] (0 is header) of CSV table [id].
  bool setCsvRowHeight(String id, int row, double height) {
    if (row < 0 || row > 100000 || !height.isFinite) return false;
    final old = csvTableItem(id);
    if (old == null) return false;
    final current = CsvTableLayout.fromItem(old);
    final nextRows = Map<int, double>.of(current.rowHeights)
      ..[row] = height.clamp(minCsvRowHeight, maxCsvRowHeight).toDouble();
    return _commitCsvTableSizes(
      id,
      columnWidths: current.columnWidths,
      rowHeights: nextRows,
    );
  }

  /// Atomically replaces custom column widths and row heights on CSV table [id].
  bool setCsvTableSizes(
    String id, {
    Map<int, double>? columnWidths,
    Map<int, double>? rowHeights,
  }) {
    final old = csvTableItem(id);
    if (old == null) return false;
    final current = CsvTableLayout.fromItem(old);
    return _commitCsvTableSizes(
      id,
      columnWidths: columnWidths ?? current.columnWidths,
      rowHeights: rowHeights ?? current.rowHeights,
    );
  }

  /// Resets all custom column widths and row heights on CSV table [id].
  bool resetCsvTableSizes(String id) =>
      _commitCsvTableSizes(id, columnWidths: const {}, rowHeights: const {});

  double _measureAutoFitColumnWidth(List<List<String>> rows, int col) {
    var maxTextWidth = 0.0;
    final limit = math.min(rows.length, maxCsvSizedEntries);
    for (var r = 0; r < limit; r++) {
      final cells = rows[r];
      if (col >= cells.length) continue;
      final text = cells[col];
      if (text.isEmpty) continue;
      final p = TextPainter(
        text: TextSpan(
          text: text,
          style: (r == 0 ? _style.title : _style.secondary).copyWith(
            fontSize: 13,
          ),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout();
      if (p.width > maxTextWidth) maxTextWidth = p.width;
      p.dispose();
    }
    return (maxTextWidth + 2 * csvCellPadX + 4.0)
        .clamp(minCsvColumnWidth, maxCsvColumnWidth)
        .toDouble();
  }

  double _measureAutoFitRowHeight(
    List<List<String>> rows,
    int row,
    CsvTableLayout layout,
  ) {
    var maxTextHeight = 0.0;
    final cells = rows[row];
    for (var col = 0; col < cells.length; col++) {
      final text = cells[col];
      final avail = math.max(1.0, layout.columnWidth(col) - 2 * csvCellPadX);
      final p = TextPainter(
        text: TextSpan(
          text: text.isEmpty ? ' ' : text,
          style: (row == 0 ? _style.title : _style.secondary).copyWith(
            fontSize: 13,
          ),
        ),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      )..layout(maxWidth: avail);
      if (p.height > maxTextHeight) maxTextHeight = p.height;
      p.dispose();
    }
    return (maxTextHeight + 2 * csvCellPadY + 4.0)
        .clamp(minCsvRowHeight, maxCsvRowHeight)
        .toDouble();
  }

  /// Computes the auto-fit column width for [col] of CSV table [id] without committing.
  double? measureCsvAutoFitColumnWidth(String id, int col) {
    final old = csvTableItem(id);
    if (old == null || col < 0 || col > 100000) return null;
    final rows = paper.files.csv(old['file_id'] as String? ?? '');
    if (rows == null || rows.isEmpty) return null;
    return _measureAutoFitColumnWidth(rows, col);
  }

  /// Computes the auto-fit row height for [row] of CSV table [id] without committing.
  double? measureCsvAutoFitRowHeight(
    String id,
    int row, {
    Map<int, double>? columnWidths,
  }) {
    final old = csvTableItem(id);
    if (old == null || row < 0 || row > 100000) return null;
    final rows = paper.files.csv(old['file_id'] as String? ?? '');
    if (rows == null || row >= rows.length) return null;
    final layout = columnWidths != null
        ? CsvTableLayout(columnWidths: columnWidths)
        : CsvTableLayout.fromItem(old);
    return _measureAutoFitRowHeight(rows, row, layout);
  }

  /// Auto-fits column [col] of CSV table [id] to its widest cell content.
  bool autoFitCsvColumn(String id, int col) {
    final old = csvTableItem(id);
    if (old == null || col < 0 || col > 100000) return false;
    final rows = paper.files.csv(old['file_id'] as String? ?? '');
    if (rows == null || rows.isEmpty) return false;
    return setCsvColumnWidth(id, col, _measureAutoFitColumnWidth(rows, col));
  }

  /// Auto-fits row [row] of CSV table [id] to its tallest wrapped cell.
  bool autoFitCsvRow(String id, int row) {
    final old = csvTableItem(id);
    if (old == null || row < 0 || row > 100000) return false;
    final rows = paper.files.csv(old['file_id'] as String? ?? '');
    if (rows == null || row >= rows.length) return false;
    final layout = CsvTableLayout.fromItem(old);
    return setCsvRowHeight(
      id,
      row,
      _measureAutoFitRowHeight(rows, row, layout),
    );
  }

  /// Auto-fits all visible/loaded columns and rows of CSV table [id] atomically.
  bool autoFitCsvTable(String id) {
    final old = csvTableItem(id);
    if (old == null) return false;
    final rows = paper.files.csv(old['file_id'] as String? ?? '');
    if (rows == null || rows.isEmpty) return false;
    final columnCount = rows.fold<int>(0, (n, r) => math.max(n, r.length));
    final colLimit = math.min(columnCount, maxCsvSizedEntries);
    final nextCols = <int, double>{};
    for (var col = 0; col < colLimit; col++) {
      nextCols[col] = _measureAutoFitColumnWidth(rows, col);
    }
    final fittedLayout = CsvTableLayout(columnWidths: nextCols);
    final rowLimit = math.min(rows.length, maxCsvSizedEntries);
    final nextRows = <int, double>{};
    for (var row = 0; row < rowLimit; row++) {
      nextRows[row] = _measureAutoFitRowHeight(rows, row, fittedLayout);
    }
    return _commitCsvTableSizes(
      id,
      columnWidths: nextCols,
      rowHeights: nextRows,
    );
  }

  // Actions --------------------------------------------------------------

  /// The kind of the one selected card, or null.
  String? cardKind(String id) {
    final kind = _json(id)?['kind'];
    return isCardKind(kind) ? kind as String : null;
  }

  bool isLink(String id) => const {
    'link_card',
    'website_card',
    'youtube_card',
  }.contains(cardKind(id));

  Future<bool> _launch(Uri uri) async {
    try {
      return await (launch ??
          (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
    } on Object {
      return false;
    }
  }

  /// Opens a web link with the system browser.
  Future<bool> launchLink(String url) => _launch(Uri.parse(url));

  /// Opens the link, or the stored copy of the file with the system.
  Future<bool> open(String id) async {
    final it = _json(id);
    if (it == null || it['restricted'] == true) return false;
    if (paper.playRecording(id)) return true;
    if (it['url'] case final String url) return _launch(Uri.parse(url));
    final fileId = it['file_id'] as String?;
    final file = fileId == null
        ? null
        : await paper.autosave.files.attachment(fileId);
    if (file == null) return false;
    if (file.path.isEmpty) {
      return kIsWeb ? saveCopy(id) : false;
    }
    if (openFile case final opener?) return opener(file);
    // Android does not open a file:// link in another app.
    if (NativeOpen.supported) return NativeOpen().open(file);
    return _launch(Uri.file(file.path));
  }

  /// Saves a copy of the stored file where the user chooses.
  Future<bool> saveCopy(String id) async {
    final fileId = _json(id)?['file_id'] as String?;
    if (fileId == null) return false;
    final store = paper.autosave.files;
    final file = await store.attachment(fileId);
    final bytes = await store.readAttachment(fileId);
    if (file == null || bytes == null) return false;
    if (kIsWeb) {
      await fs.XFile.fromData(
        bytes,
        name: file.name,
        mimeType: file.type,
      ).saveTo(file.name);
      return true;
    }
    final path = await (saveLocation ?? _saveLocation)(file.name);
    if (path == null) return false;
    await fs.XFile.fromData(bytes, name: file.name).saveTo(path);
    return true;
  }

  static Future<String?> _saveLocation(String name) async =>
      (await fs.getSaveLocation(suggestedName: name))?.path;

  /// Picks one file and puts it where [id] is.
  Future<void> replace(String id) async {
    if (!paper.editingEnabled) return;
    final it = _json(id);
    if (it == null) return;
    final files = await (pickFiles ?? fs.openFiles)();
    if (files.isEmpty) return;
    final source = await _sourceForPickedFile(files.first);
    if (!paper.editingEnabled) return;
    add(
      source,
      Offset((it['x'] as num).toDouble(), (it['y'] as num).toDouble()),
      replacing: id,
    );
  }

  /// Replaces the backing bytes of attachment [id] in place, keeping layout.
  Future<bool> replaceAttachmentBytes(
    String id,
    Uint8List bytes, {
    required String name,
    required String type,
  }) async {
    if (!paper.editingEnabled) return false;
    final old = _json(id);
    if (old == null) return false;
    final file = await paper.autosave.files.importBytes(
      bytes,
      name: name,
      type: type,
    );
    if (!paper.editingEnabled) {
      await paper.autosave.files.discardAttachment(file.id);
      return false;
    }
    paper.files.remember(file);
    final replaced = _replace(id, {...old, 'file_id': file.id}, keepSize: true);
    if (!replaced) {
      await paper.autosave.files.discardAttachment(file.id);
      return false;
    }
    paper.files.reload(file.id);
    await paper.autosave.flush();
    return true;
  }

  /// Removes the card from the note (after the user confirmed). The file
  /// on the computer stays; other notes keep their copies.
  bool remove(String id) =>
      paper.editingEnabled &&
      paper
          .apply(
            HistoryCommand(CommandKind.remove),
            (rules, doc) => rules.remove(doc, [id]),
          )
          .accepted;

  Future<void> copyLink(String id) async {
    if (_json(id)?['url'] case final String url) {
      await Clipboard.setData(ClipboardData(text: url));
    }
  }

  /// The link and title of the link card [id], or null for another card.
  ({String url, String? title})? linkOf(String id) {
    final it = _json(id);
    if (!isLink(id) || it?['url'] is! String) return null;
    final title = it!['title'];
    return (url: it['url'] as String, title: title is String ? title : null);
  }

  /// Gives the link card [id] the link [text]. A taller card that would
  /// overlap a block is rejected (type C). False when nothing changed.
  /// With [title] the card shows that title (empty: none) instead of the
  /// title of the page (annotations#88).
  Future<bool> editLink(String id, String text, {String? title}) async {
    if (!paper.editingEnabled) return false;
    final old = _json(id);
    final url = normalizeWebLinkInput(text);
    if (old == null || url == null) return false;
    final fresh = await _linkItem(id, url);
    final next = {
      ...fresh,
      'x': old['x'],
      'y': old['y'],
      'width': old['width'],
    };
    if (title != null) {
      if (title.trim().isEmpty) {
        next.remove('title');
      } else {
        next['title'] = title.trim();
      }
    }
    next['height'] = _measure(next);
    return _replace(id, next, keepSize: false);
  }

  @override
  void dispose() {
    jobs.dispose();
    super.dispose();
  }
}
