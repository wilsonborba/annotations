import 'dart:convert';
import 'dart:io';

import 'dart:typed_data';

import 'package:annotations_shared/core/local_store_settings.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/csv_table_layout.dart';
import 'package:annotations_shared/domain/services/editor_rules.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/pdf_export_mapper.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_cache.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/pdf_page_renderer.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'attachment_fixtures.dart';
import 'design_goldens_test.dart' show loadAppFonts;
import 'paper_canvas_test.dart' show desktop, host, setWindow, studyNote;

Map<String, Object?>? _item(PaperHandler h, String id) {
  for (final it in (h.document as PaperDocument).itemsJson) {
    if (it['id'] == id) return it;
  }
  return null;
}

List<Map<String, Object?>> _cards(PaperHandler h, String kind) => [
  for (final it in (h.document as PaperDocument).itemsJson)
    if (it['kind'] == kind) it,
];

void main() {
  late Directory pdfCache;
  setUpAll(() async {
    pdfCache = usePdfiumInTests();
    await loadAppFonts();
  });
  tearDownAll(() => pdfCache.deleteSync(recursive: true));
  setUp(() {
    AttachmentCache.defaultPdfPageRenderer = (_, _) async => null;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => AttachmentCache.defaultPdfPageRenderer = renderFirstPdfPage);

  group('schema validation and model parity', () {
    final originalSchema = DocumentSchema('note-original', 1);
    final typedSchema = DocumentSchema('note-typed', 1);
    final instantSchema = DocumentSchema('instant-room', 1);
    final rules = EditorRules();

    Map<String, Object?> originalDoc(Map<String, Object?> item) => {
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [item],
    };

    test('accepts valid column_widths and row_heights across families', () {
      final csvPaper = {
        'id': 'c1',
        'kind': 'csv_table',
        'file_id': 'f1',
        'x': 16,
        'y': 16,
        'width': 480,
        'height': 240,
        'column_widths': {'0': 48.0, '1': 800.0},
        'row_heights': {'0': 22.0, '2': 400.0},
      };
      final parsedOriginal = NoteDocument.fromJson(
        originalDoc(csvPaper),
        schema: originalSchema,
      );
      expect(parsedOriginal, isA<PaperDocument>());
      final card =
          (parsedOriginal as PaperDocument).items.single as CsvTableCard;
      expect(card.columnWidths, {0: 48.0, 1: 800.0});
      expect(card.rowHeights, {0: 22.0, 2: 400.0});
      expect(() => card.columnWidths[9] = 100, throwsUnsupportedError);
      expect(
        rules.check(parsedOriginal, {
          'op': 'replace',
          'item': csvPaper,
        }).accepted,
        isTrue,
      );

      final parsedInstant = NoteDocument.fromJson(
        originalDoc(csvPaper),
        schema: instantSchema,
      );
      expect(parsedInstant, isA<PaperDocument>());
      expect(parsedInstant.schema.family, DocumentFamily.instant);

      final parsedTyped = NoteDocument.fromJson({
        'blocks': [
          {
            'id': 'c2',
            'kind': 'csv_table',
            'file_id': 'f1',
            'column_widths': {'0': 180.5},
            'row_heights': {'0': 44.0},
          },
        ],
      }, schema: typedSchema);
      final typedCard =
          (parsedTyped as TypedDocument).blocks.single as CsvTableCard;
      expect(typedCard.columnWidths, {0: 180.5});
      expect(typedCard.rowHeights, {0: 44.0});
    });

    test('rejects invalid csv_table size maps with backend codes', () {
      final validBase = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': const <Object?>[],
      }, schema: originalSchema);

      void expectFormatError(Map<String, Object?> item, String expectedCode) {
        final decision = rules.check(validBase, {'op': 'add', 'item': item});
        expect(decision.accepted, isFalse);
        expect(decision.error?.code, expectedCode);
      }

      Map<String, Object?> baseCsv(Map<String, Object?> extra) => {
        'id': 'c1',
        'kind': 'csv_table',
        'file_id': 'f1',
        'x': 16,
        'y': 16,
        'width': 480,
        'height': 240,
        ...extra,
      };

      expectFormatError(
        baseCsv({
          'column_widths': {'0': 47.9},
        }),
        'out_of_range',
      );
      expectFormatError(
        baseCsv({
          'column_widths': {'0': 800.1},
        }),
        'out_of_range',
      );
      expectFormatError(
        baseCsv({
          'row_heights': {'0': 21.9},
        }),
        'out_of_range',
      );
      expectFormatError(
        baseCsv({
          'row_heights': {'0': 400.1},
        }),
        'out_of_range',
      );
      expectFormatError(
        baseCsv({
          'column_widths': {'0': 0},
        }),
        'invalid_size',
      );
      expect(
        () => NoteDocument.fromJson(
          originalDoc(
            baseCsv({
              'column_widths': {'0': double.nan},
            }),
          ),
          schema: originalSchema,
        ),
        throwsA(
          isA<DocumentFormatException>().having(
            (e) => e.code,
            'code',
            'invalid_json',
          ),
        ),
      );
      expectFormatError(
        baseCsv({
          'column_widths': {'01': 120},
        }),
        'invalid_type',
      );
      expectFormatError(
        baseCsv({
          'column_widths': {'-1': 120},
        }),
        'invalid_type',
      );
      expectFormatError(
        baseCsv({
          'column_widths': {'100001': 120},
        }),
        'invalid_type',
      );
      expectFormatError(baseCsv({'column_widths': null}), 'invalid_type');
      expectFormatError(
        baseCsv({
          'column_widths': {for (var i = 0; i < 513; i++) '$i': 120.0},
        }),
        'invalid_count',
      );
      expectFormatError({
        'id': 'f1',
        'kind': 'file_card',
        'file_id': 'file1',
        'x': 16,
        'y': 16,
        'width': 320,
        'height': 80,
        'column_widths': {'0': 140},
      }, 'unknown_field');
      expectFormatError({
        'id': 'p1',
        'kind': 'pdf_preview',
        'file_id': 'file1',
        'x': 16,
        'y': 16,
        'width': 240,
        'height': 320,
        'row_heights': {'0': 40},
      }, 'unknown_field');
    });
  });

  group('CsvTableLayout geometry', () {
    test(
      'computes cumulative widths, heights, scroll bounds, and serialization',
      () {
        final layout = CsvTableLayout.fromItem({
          'column_widths': {'0': 80.0, '2': 240.0},
          'row_heights': {'0': 40.0, '1': 56.0},
        });
        expect(layout.columnWidth(0), 80.0);
        expect(layout.columnWidth(1), defaultCsvColumnWidth);
        expect(layout.columnWidth(2), 240.0);
        expect(layout.columnLeft(0), 0.0);
        expect(layout.columnLeft(1), 80.0);
        expect(layout.columnLeft(2), 200.0);
        expect(layout.columnRight(2), 440.0);
        expect(layout.totalWidth(3), 440.0);

        expect(layout.headerHeight, 40.0);
        expect(layout.bodyRowTop(1), 0.0);
        expect(layout.bodyRowTop(2), 56.0);
        expect(layout.totalHeight(3), 40.0 + 56.0 + defaultCsvRowHeight);

        final maxScroll = layout.maxScroll(const [
          ['A', 'B', 'C'],
          ['1', '2', '3'],
          ['4', '5', '6'],
        ], const Size(300, 90));
        expect(maxScroll.dx, closeTo(140.0, 0.01));
        expect(maxScroll.dy, closeTo(34.0, 0.01));

        expect(
          CsvTableLayout.serializeSizes(
            const {2: 240.04, 0: 120.0, 1: 47.0},
            defaultValue: defaultCsvColumnWidth,
            min: minCsvColumnWidth,
            max: maxCsvColumnWidth,
          ),
          {'1': 48.0, '2': 240.0},
        );
        expect(
          CsvTableLayout.serializeSizes(
            const {0: 120.0},
            defaultValue: defaultCsvColumnWidth,
            min: minCsvColumnWidth,
            max: maxCsvColumnWidth,
          ),
          isNull,
        );
      },
    );
  });

  group('CSV table resizing and PDF export', () {
    late Directory dir;
    late FileStore store;
    late PaperHandler paper;
    late AttachmentHandler files;
    var picks = <XFile>[];

    final richCsvBytes = utf8.encode(
      'Name,Notes,Code\n'
      'Alpha,This is a very long note value designed to exceed default column width cleanly,1\n'
      'Beta,Short,2\n'
      'Gamma,Another medium cell value,3\n'
      'Delta,Row four entry,4\n',
    );

    setUp(() {
      dir = Directory.systemTemp.createTempSync('csv_resize_');
      store = FileStore();
      picks = [];
    });
    tearDown(() => dir.deleteSync(recursive: true));

    String file(String name, List<int> bytes) {
      final f = File('${dir.path}/$name')..writeAsBytesSync(bytes);
      return f.path;
    }

    Future<void> open(WidgetTester tester) async {
      await setWindow(tester, desktop);
      paper = PaperHandler(
        noteId: 'n-csv',
        document: studyNote(),
        autosave: NoteAutosave(
          store,
          settings: const LocalStoreSettings(
            autosaveDelay: Duration(milliseconds: 20),
          ),
        ),
      );
      addTearDown(paper.dispose);
      var ids = 0;
      files = AttachmentHandler(
        paper: paper,
        newId: () => 'card${ids++}',
        pickFiles: () async => picks,
      );
      addTearDown(files.dispose);
      await tester.pumpWidget(
        host(PaperScreen(handler: paper, attachments: files)),
      );
      await tester.pumpAndSettle();
    }

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (files.jobs.value.isEmpty) break;
      }
      await tester.pumpAndSettle();
    }

    testWidgets(
      'handler actions, undo/redo, wheel scroll, and PDF export preserve custom sizes',
      (tester) async {
        await open(tester);
        picks = [XFile(file('data.csv', richCsvBytes))];
        await files.pick(at: const Offset(40, 600));
        await settle(tester);

        final table = _cards(paper, 'csv_table').single;
        final id = table['id'] as String;

        expect(files.setCsvColumnWidth(id, 0, 185.0), isTrue);
        expect(files.setCsvRowHeight(id, 0, 42.0), isTrue);
        expect(_item(paper, id)!['column_widths'], {'0': 185.0});
        expect(_item(paper, id)!['row_heights'], {'0': 42.0});

        // Undo reverts row height then column width; redo restores them.
        paper.undo();
        expect(_item(paper, id)!['row_heights'], isNull);
        expect(_item(paper, id)!['column_widths'], {'0': 185.0});
        paper.undo();
        expect(_item(paper, id)!['column_widths'], isNull);
        paper.redo();
        expect(_item(paper, id)!['column_widths'], {'0': 185.0});

        // Auto-fit entire table commits atomically and undoes in one step.
        expect(files.autoFitCsvTable(id), isTrue);
        expect(files.hasCustomCsvSizes(id), isTrue);
        expect(
          ((_item(paper, id)!['column_widths'] as Map)['1'] as num).toDouble(),
          greaterThan(defaultCsvColumnWidth),
        );
        paper.undo();
        expect(_item(paper, id)!['column_widths'], {'0': 185.0});

        // Wheel scroll uses custom column widths for max scroll clamping.
        expect(files.setCsvColumnWidth(id, 1, 700.0), isTrue);
        await tester.pump();
        final view = paper.view.value!;
        final current = _item(paper, id)!;
        final over = view.toScreen(
          Offset(
            (current['x'] as num).toDouble() + 40,
            (current['y'] as num).toDouble() + 40,
          ),
        );
        final mouse = TestPointer(1, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(mouse.hover(over));
        await tester.sendEventToBinding(mouse.scroll(const Offset(500, 0)));
        await tester.pump();
        expect(paper.files.tableScroll(id).dx, greaterThan(200));

        // Reset sizes clears sparse maps.
        expect(files.resetCsvTableSizes(id), isTrue);
        expect(files.hasCustomCsvSizes(id), isFalse);
        expect(_item(paper, id)!['column_widths'], isNull);
        expect(_item(paper, id)!['row_heights'], isNull);

        // PDF export renders customized csv_table without error.
        expect(files.setCsvColumnWidth(id, 0, 72.0), isTrue);
        expect(files.setCsvRowHeight(id, 1, 64.0), isTrue);
        final fileId = current['file_id'] as String;
        final exported = await PdfExportMapper().export(
          title: 'CSV Export',
          slug: 'csv-export',
          original: paper.document,
          options: const PdfExportOptions(
            mode: PdfExportMode.original,
            continueWithPlaceholders: true,
          ),
          availableFileIds: {fileId},
          attachments: {fileId: Uint8List.fromList(richCsvBytes)},
          csvTables: {fileId: paper.files.csv(fileId)!},
        );
        expect(exported.pdfs.single.bytes.length, greaterThan(500));
        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'divider drag, double-tap auto-fit, CardBar, dialog, corner resize, and cell move work together',
      (tester) async {
        await open(tester);
        picks = [XFile(file('data.csv', richCsvBytes))];
        await files.pick(at: const Offset(40, 600));
        await settle(tester);

        final table = _cards(paper, 'csv_table').single;
        final id = table['id'] as String;
        paper.select(ObjectSelection([id]));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('csv-col-resize-0')), findsOneWidget);
        expect(find.byKey(const Key('csv-row-resize-0')), findsOneWidget);
        expect(find.byKey(const Key('card-bar-table-sizes')), findsOneWidget);
        expect(find.byKey(const Key('card-bar-auto-fit')), findsOneWidget);

        // Drag column 0 divider wider and verify floating px pill appears.
        final col0Center = tester.getCenter(
          find.byKey(const Key('csv-col-resize-0')),
        );
        final colDrag = await tester.startGesture(col0Center);
        await colDrag.moveBy(const Offset(45, 0));
        await tester.pump();
        expect(find.byKey(const Key('csv-resize-pill')), findsOneWidget);
        await colDrag.up();
        await tester.pumpAndSettle();
        final widened =
            ((_item(paper, id)!['column_widths'] as Map)['0'] as num)
                .toDouble();
        expect(widened, greaterThan(150));

        // Drag row 0 header divider taller.
        final row0Center = tester.getCenter(
          find.byKey(const Key('csv-row-resize-0')),
        );
        final rowDrag = await tester.startGesture(row0Center);
        await rowDrag.moveBy(const Offset(0, 20));
        await tester.pump();
        expect(find.byKey(const Key('csv-resize-pill')), findsOneWidget);
        await rowDrag.up();
        await tester.pumpAndSettle();
        final taller = ((_item(paper, id)!['row_heights'] as Map)['0'] as num)
            .toDouble();
        expect(taller, greaterThan(36));

        // Double-tap column 1 divider to auto-fit its wide text.
        final col1Finder = find.byKey(const Key('csv-col-resize-1'));
        final col1Center = tester.getCenter(col1Finder);
        await tester.tapAt(col1Center);
        await tester.pump(const Duration(milliseconds: 40));
        await tester.tapAt(col1Center);
        await tester.pumpAndSettle();
        expect(
          ((_item(paper, id)!['column_widths'] as Map)['1'] as num).toDouble(),
          greaterThan(200),
        );

        // Open Row & column sizes dialog from CardBar, test range validation & Apply.
        await tester.tap(find.byKey(const Key('card-bar-table-sizes')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('csv-table-sizes-dialog')), findsOneWidget);

        await tester.enterText(find.byKey(const Key('csv-col-input-0')), '10');
        await tester.tap(find.byKey(const Key('csv-sizes-apply')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('csv-table-sizes-dialog')), findsOneWidget);

        await tester.enterText(find.byKey(const Key('csv-col-input-0')), '220');
        await tester.tap(find.byKey(const Key('csv-sizes-tab-rows')));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('csv-row-input-0')), '48');
        await tester.tap(find.byKey(const Key('csv-sizes-apply')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('csv-table-sizes-dialog')), findsNothing);
        expect(
          ((_item(paper, id)!['column_widths'] as Map)['0'] as num).toDouble(),
          220.0,
        );
        expect(
          ((_item(paper, id)!['row_heights'] as Map)['0'] as num).toDouble(),
          48.0,
        );

        // Tap CardBar Auto-fit table button.
        await tester.tap(find.byKey(const Key('card-bar-auto-fit')));
        await tester.pumpAndSettle();

        // Outer corner resize handle still resizes card width/height normally.
        final beforeResize = _item(paper, id)!;
        final view = paper.view.value!;
        final cardScreen = view.rectToScreen(
          Rect.fromLTWH(
            (beforeResize['x'] as num).toDouble(),
            (beforeResize['y'] as num).toDouble(),
            (beforeResize['width'] as num).toDouble(),
            (beforeResize['height'] as num).toDouble(),
          ),
        );
        final corner =
            cardScreen.bottomRight +
            Offset(paper.settings.framePadding, paper.settings.framePadding);
        await tester.dragFrom(corner, const Offset(32, 32));
        await tester.pumpAndSettle();
        final afterResize = _item(paper, id)!;
        expect(
          (afterResize['width'] as num).toDouble(),
          greaterThan((beforeResize['width'] as num).toDouble()),
        );

        // Narrow column 1 so row 1 wraps, then double-tap row 1 divider to auto-fit height.
        expect(files.setCsvColumnWidth(id, 1, 80.0), isTrue);
        await tester.pumpAndSettle();
        final row1Center = tester.getCenter(
          find.byKey(const Key('csv-row-resize-1')),
        );
        await tester.tapAt(row1Center);
        await tester.pump(const Duration(milliseconds: 40));
        await tester.tapAt(row1Center);
        await tester.pumpAndSettle();
        expect(
          ((_item(paper, id)!['row_heights'] as Map)['1'] as num).toDouble(),
          greaterThan(defaultCsvRowHeight),
        );

        // Dragging table interior (clear of row dividers) moves card cleanly.
        final dragPoint = view.toScreen(
          Offset(
            (afterResize['x'] as num).toDouble() + 100,
            (afterResize['y'] as num).toDouble() + 210,
          ),
        );
        await tester.dragFrom(dragPoint, const Offset(64, 64));
        await tester.pumpAndSettle();
        final afterMove = _item(paper, id)!;
        expect(
          (afterMove['x'] as num).toDouble(),
          greaterThan((afterResize['x'] as num).toDouble()),
        );
        await tester.pump(const Duration(seconds: 3));
      },
    );
  });
}
