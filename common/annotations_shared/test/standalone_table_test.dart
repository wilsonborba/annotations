import 'dart:convert';
import 'dart:io';
import 'package:pdf/widgets.dart' as pw;
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/services/pdf_export_mapper.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/chart_table_draft.dart';
import 'package:annotations_shared/domain/services/editor_rules.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/chart_table_page.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixtures.dart';
import 'paper_canvas_test.dart' show MemoryStore;

NoteDocument empty() => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': [],
}, schema: DocumentSchema('note-original', 1));

void main() {
  test(
    'standalone invalid cells identify recovery without misreporting page space',
    () {
      final draft = ChartTableDraft();
      draft.cells[0][1] = '25%';
      expect(
        () => draft.toItem(id: 'invalid'),
        throwsA(
          isA<FormatException>()
              .having((e) => e.message, 'message', 'tableInvalidNumber')
              .having((e) => e.source, 'cell', 'B1'),
        ),
      );
      draft.setType([(0, 1)], ChartColumnType.percentage);
      expect(() => draft.toItem(id: 'valid'), returnsNormally);
      draft.setType([(0, 1)], ChartColumnType.date);
      draft.cells[0][1] = '2026-02-30';
      expect(
        () => draft.toItem(id: 'invalid-date'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'tableInvalidDate',
          ),
        ),
      );
      draft.cells[0][1] = '2026-02-28';
      expect(() => draft.toItem(id: 'valid-date'), returnsNormally);
    },
  );

  test(
    'new narrow-page large table finds free space without moving occupied content',
    () async {
      final schema = DocumentSchema('note-original', 1);
      final existing = {
        'id': 'occupied',
        'kind': 'text',
        'x': 0,
        'y': 0,
        'width': 320,
        'height': 900,
        'spans': [
          {'text': 'Existing content stays here'},
        ],
      };
      final doc = NoteDocument.fromJson({
        'page': {
          'width': 320,
          'background': {'kind': 'blank'},
        },
        'items': [existing],
      }, schema: schema);
      final saver = NoteAutosave(MemoryStore());
      final paper = PaperHandler(
        noteId: 'occupied-note',
        document: doc,
        autosave: saver,
      );
      final draft = ChartTableDraft();
      for (var r = draft.cells.length; r < 1000; r++) {
        draft.addRow();
      }
      await paper.saveStandaloneTable(draft.toItem(id: 'large-table'));
      final items = (paper.document as OriginalDocument).itemsJson;
      expect(items.first, existing);
      expect(items.last['y'] as num, greaterThanOrEqualTo(924));
      expect(items.last['width'], 320);
      expect(items.last['height'] as num, greaterThan(30000));
      expect((items.last['rows'] as List).length, 1000);
      await paper.close();
      paper.dispose();
      saver.dispose();
    },
  );

  test(
    'growing an occupied table preserves draft and moves only after explicit recovery',
    () async {
      final draft = ChartTableDraft();
      final table = draft.toItem(id: 'same-table');
      final neighbor = {
        'id': 'neighbor',
        'kind': 'text',
        'x': 0,
        'y': 184,
        'width': 800,
        'height': 48,
        'spans': [
          {'text': 'Never moved automatically'},
        ],
      };
      final doc = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': [table, neighbor],
      }, schema: DocumentSchema('note-original', 2));
      final saver = NoteAutosave(MemoryStore());
      final paper = PaperHandler(
        noteId: 'grow-table',
        document: doc,
        autosave: saver,
      );
      draft.addRow();
      draft.addRow();
      final expanded = draft.toItem(id: 'same-table');
      await expectLater(
        paper.saveStandaloneTable(expanded),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'tablePlacementRejected',
          ),
        ),
      );
      expect(paper.document.toJson(), doc.toJson());
      await paper.saveStandaloneTable(expanded, placeAtEnd: true);
      final items = (paper.document as OriginalDocument).itemsJson;
      expect(items.last, neighbor);
      expect(items.first['y'] as num, greaterThanOrEqualTo(256));
      expect((items.first['rows'] as List).length, 5);
      await paper.saveStandaloneTable(expanded);
      expect((paper.document as OriginalDocument).itemsJson.length, 2);
      paper.undo();
      expect((paper.document as OriginalDocument).itemsJson.last, neighbor);
      await paper.close();
      paper.dispose();
      saver.dispose();
    },
  );

  test(
    'cell types and formatting follow inserted/deleted rows and columns and survive reopen',
    () {
      final draft = ChartTableDraft();
      draft.cells[0] = ['December', '25%'];
      draft.setType([(0, 1)], ChartColumnType.percentage);
      draft.format([(0, 0), (0, 1)], 'bold', true);
      draft.format([(0, 1)], 'italic', true);
      draft.format([(0, 1)], 'color', '#DC2626FF');
      draft.insertRow(0);
      draft.insertColumn(0);
      expect(draft.cells[1][2], '25%');
      expect(draft.typeAt(1, 2), ChartColumnType.percentage);
      expect(draft.styleAt(1, 2)['color'], '#DC2626FF');
      draft.deleteRow(0);
      draft.deleteColumn(0);
      final item = draft.toItem(id: 'table1');
      final json = {
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': [item],
      };
      final v2 = NoteDocument.fromJson(
        json,
        schema: DocumentSchema('note-original', 2),
      );
      expect((v2 as OriginalDocument).items.single, isA<PaperTableItem>());
      expect(const EditorRules().check(v2).accepted, isTrue);
      expect(
        const EditorRules()
            .check(
              NoteDocument.fromJson(
                json,
                schema: DocumentSchema('note-original', 1),
              ),
            )
            .accepted,
        isFalse,
      );
      final reopened = ChartTableDraft.fromItem(
        jsonDecode(jsonEncode(item)) as Map<String, Object?>,
      );
      expect(reopened.toItem(id: 'table1'), item);
      final chart = reopened.selectedTable('Selection', 0, 0, 0, 1);
      expect(chart.rows.single['Value'], .25);
      expect(reopened.cells[0][1], '25%');
    },
  );

  test(
    'standalone insertion upgrades only that note and history keeps v2 through undo/redo',
    () async {
      final store = MemoryStore();
      final saver = NoteAutosave(store);
      final paper = PaperHandler(
        noteId: 'table-note',
        document: empty(),
        autosave: saver,
      );
      final item = ChartTableDraft().toItem(id: 'stable-table');
      await paper.saveStandaloneTable(item);
      expect(store.saved.single.schema.version, 2);
      expect(
        (paper.document as OriginalDocument).items.single,
        isA<PaperTableItem>(),
      );
      paper.undo();
      expect((paper.document as OriginalDocument).items, isEmpty);
      expect(paper.document.schema.version, 2);
      paper.redo();
      expect(
        (paper.document as OriginalDocument).items.single.id,
        'stable-table',
      );
      await paper.close();
      paper.dispose();
      saver.dispose();
      expect(empty().schema.version, 1);
    },
  );

  test(
    'SQLite reopen and PDF export retain standalone types, values and cell styles',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'annotations_table_v2_',
      );
      final store = await SqliteNoteStore.open(root.path);
      final saver = NoteAutosave(store);
      final paper = PaperHandler(
        noteId: 'persistent-table',
        document: empty(),
        autosave: saver,
      );
      final draft = ChartTableDraft();
      draft.cells[0] = ['December', '25%'];
      draft.setType([(0, 1)], ChartColumnType.percentage);
      draft.format([(0, 1)], 'bold', true);
      draft.format([(0, 1)], 'italic', true);
      draft.format([(0, 1)], 'color', '#DC2626FF');
      await paper.saveStandaloneTable(draft.toItem(id: 'table-persist'));
      final saved = await store.load('persistent-table');
      expect(saved!.schema.version, 2);
      expect(
        (saved.document as OriginalDocument).items.single,
        isA<PaperTableItem>(),
      );
      expect(
        ChartTableDraft.fromItem(
          (saved.document as OriginalDocument).items.single.toJson(),
        ).cells[0][1],
        '25%',
      );
      final output = await PdfExportMapper().export(
        title: 'Standalone formatted table',
        slug: 'standalone-table',
        original: saved.document,
        options: const PdfExportOptions(),
        boldFont: pw.Font.ttf(
          File(
            'lib/presentation/frontend/assets/fonts/UbuntuSans-PDF-Bold.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
        italicFont: pw.Font.ttf(
          File(
            'lib/presentation/frontend/assets/fonts/UbuntuSans-PDF-Italic.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
        boldItalicFont: pw.Font.ttf(
          File(
            'lib/presentation/frontend/assets/fonts/UbuntuSans-PDF-BoldItalic.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
        baseFont: pw.Font.ttf(
          File(
            'lib/presentation/frontend/assets/fonts/UbuntuSans-Variable.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
        thaiFont: pw.Font.ttf(
          File(
            'lib/presentation/frontend/assets/fonts/IBMPlexSansThai-Regular.ttf',
          ).readAsBytesSync().buffer.asByteData(),
        ),
      );
      expect(
        output.preflight.ok,
        true,
        reason: output.preflight.issues.map((i) => i.message).join(", "),
      );
      expect(output.pdfs, isNotEmpty);
      final destination =
          Platform.environment['ANNOTATIONS_STANDALONE_EVIDENCE'];
      if (destination != null) {
        await Directory(destination).create(recursive: true);
        await File(
          '$destination/standalone-table-original.pdf',
        ).writeAsBytes(output.pdfs.single.bytes);
      }
      paper.dispose();
      saver.dispose();
      await store.close();
      await root.delete(recursive: true);
    },
  );

  testWidgets(
    'standalone grid selects and styles a row; failed save retains draft and stable retry ID',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      final attempts = <Map<String, Object?>>[];
      Map<String, Object?>? saved;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  child: const Text('Standalone table'),
                  onPressed: () async {
                    saved = await showStandaloneTablePage(
                      context,
                      save: (item) async {
                        attempts.add(item);
                        if (attempts.length == 1) {
                          throw const FormatException(
                            'Disk failure. Retry keeps your draft.',
                          );
                        }
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Standalone table'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('chart-cell-0-0')),
        'December',
      );
      await tester.enterText(find.byKey(const Key('chart-cell-0-1')), '25');
      await tester.tap(find.byKey(const Key('chart-row-0')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-bold')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-italic')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-color-#DC2626FF')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('chart-table-confirm')));
      await tester.pumpAndSettle();
      expect(
        find.text('Disk failure. Retry keeps your draft.'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('chart-cell-0-0')), findsOneWidget);
      await tester.tap(find.byKey(const Key('chart-table-confirm')));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(attempts[1]['id'], attempts[0]['id']);
      final firstRow = ((saved!['rows'] as List).first as Map)['cells'] as List;
      for (final cell in firstRow.cast<Map>()) {
        final span = (cell['spans'] as List).single as Map;
        expect(span['bold'], true);
        expect(span['italic'], true);
        expect(span['color'], '#DC2626FF');
      }
      expect((firstRow.first as Map)['spans'], [
        {
          'text': 'December',
          'bold': true,
          'italic': true,
          'color': '#DC2626FF',
        },
      ]);
    },
  );
}
