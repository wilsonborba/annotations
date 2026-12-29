import 'dart:convert';

import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/reports_chart_data.dart';
import 'package:annotations_shared/domain/services/reports_xlsx_data.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'attachment_fixtures.dart' show FileStore;
import 'design_goldens_test.dart' show loadAppFonts;
import 'paper_canvas_test.dart' show setWindow;

Uint8List _messyXlsxBytes() {
  // Multi-sheet workbook where Sheet1 has empty/duplicate headers and ragged rows,
  // and Sheet2 must survive unchanged when Sheet1 is edited.
  final archive = Archive();
  void add(String path, String xml) {
    final b = utf8.encode(xml);
    archive.addFile(ArchiveFile(path, b.length, b));
  }

  add(
    '[Content_Types].xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '<Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '</Types>',
  );
  add(
    '_rels/.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>',
  );
  add(
    'xl/workbook.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets>'
        '<sheet name="Sales" sheetId="1" r:id="rId1"/>'
        '<sheet name="Summary" sheetId="2" r:id="rId2"/>'
        '</sheets></workbook>',
  );
  add(
    'xl/_rels/workbook.xml.rels',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>'
        '</Relationships>',
  );
  add(
    'xl/worksheets/sheet1.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
        '<row r="1"><c r="A1" t="inlineStr"><is><t>Quarter</t></is></c><c r="B1" t="inlineStr"><is><t></t></is></c></row>'
        '<row r="2"><c r="A2" t="inlineStr"><is><t>Q1</t></is></c><c r="B2" t="n"><v>120</v></c><c r="C2" t="inlineStr"><is><t>Extra</t></is></c></row>'
        '</sheetData></worksheet>',
  );
  add(
    'xl/worksheets/sheet2.xml',
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>'
        '<row r="1"><c r="A1" t="inlineStr"><is><t>Metric</t></is></c><c r="B1" t="inlineStr"><is><t>Total</t></is></c></row>'
        '<row r="2"><c r="A2" t="inlineStr"><is><t>Net</t></is></c><c r="B2" t="n"><v>500</v></c></row>'
        '</sheetData></worksheet>',
  );
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

Future<void> _pumpEditor(
  WidgetTester tester, {
  required PaperHandler paper,
  required AttachmentHandler attachments,
  AccountService? account,
  MyNotesService? myNotes,
}) async {
  final prefs = Preferences();
  await prefs.load();
  await setWindow(tester, const Size(1280, 820));
  await tester.pumpWidget(
    AppScope(
      preferences: prefs,
      service: AnnotationsService(),
      account: account,
      myNotes: myNotes,
      child: MaterialApp(
        theme: appTheme(Brightness.light),
        home: Scaffold(
          body: PaperScreen(
            handler: paper,
            attachments: attachments,
            allowHandwriting: true,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Messy CSV attachment opens in ChartTablePage, fixes headers, saves replacement bytes, and passes chart parser',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final store = FileStore();
        final messyCsv = Uint8List.fromList(
          utf8.encode('Region,\r\nNorth,45\r\nSouth,55,Note\r\n'),
        );
        final csvFile = await store.importBytes(
          messyCsv,
          name: 'sales.csv',
          type: 'text/csv',
        );
        final note = await store.save(
          LocalNoteDraft(
            id: 'note-csv',
            schema: DocumentSchema('note-original', 3),
            document: NoteDocument.fromJson({
              'page': {
                'width': 1000,
                'background': {'kind': 'blank'},
              },
              'items': [
                {
                  'id': 'card-csv',
                  'kind': 'csv_table',
                  'x': 40,
                  'y': 40,
                  'width': 320,
                  'height': 184,
                  'file_id': csvFile.id,
                },
              ],
            }, schema: DocumentSchema('note-original', 3)),
          ),
        );
        final paper = PaperHandler.open(note, NoteAutosave(store));
        addTearDown(paper.dispose);
        final attachments = AttachmentHandler(paper: paper);
        addTearDown(attachments.dispose);

        await _pumpEditor(tester, paper: paper, attachments: attachments);
        paper.select(ObjectSelection(['card-csv']));
        await tester.pumpAndSettle();

        // Edit table button appears in both card bar and card menu on Linux.
        expect(find.byKey(const Key('card-bar-edit-table')), findsOneWidget);
        await tester.tap(find.byKey(const Key('card-menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('card-edit-table')), findsOneWidget);

        await tester.tap(find.byKey(const Key('card-edit-table')));
        await tester.pumpAndSettle();

        // ChartTablePage opened with 3 padded columns (from ragged row) and Save button.
        expect(find.byKey(const Key('chart-table-confirm')), findsOneWidget);
        expect(find.text('Save'), findsOneWidget);

        // Saving with empty headers shows validation error and keeps editor open.
        await tester.tap(find.byKey(const Key('chart-table-confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('chart-table-confirm')), findsOneWidget);

        // Fill missing headers and fix data, then save.
        await tester.enterText(
          find.byKey(const Key('chart-header-1')),
          'Amount',
        );
        await tester.enterText(
          find.byKey(const Key('chart-header-2')),
          'Notes',
        );
        await tester.tap(find.byKey(const Key('chart-table-confirm')));
        await tester.pumpAndSettle();

        // Editor closed and card points to new CSV bytes passing ReportsChartSourceTable.parse.
        final err1 = find.byKey(const Key('chart-table-error'));
        if (err1.evaluate().isNotEmpty) {
          fail('CSV ChartTablePage error: ${tester.widget<Text>(err1).data}');
        }
        expect(find.byKey(const Key('chart-table-confirm')), findsNothing);
        final updatedItem = attachments.attachmentItem('card-csv')!;
        final newFileId = updatedItem['file_id'] as String;
        expect(newFileId, isNot(csvFile.id));
        expect(updatedItem['width'], 320);
        expect(updatedItem['height'], 184);
        final updatedBytes = (await store.readAttachment(newFileId))!;
        final chartSource = ReportsChartSourceTable.parse(
          fileId: newFileId,
          name: 'sales.csv',
          bytes: updatedBytes,
        );
        expect(chartSource.columns.map((c) => c.name), [
          'Region',
          'Amount',
          'Notes',
        ]);
        expect(chartSource.rows, hasLength(2));
        expect(chartSource.rows.first['Amount'], 45);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Multi-sheet messy .xlsx opens selected sheet in ChartTablePage, preserves other sheets, and passes ReportsXlsxData.parse',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final store = FileStore();
        final xlsxFile = await store.importBytes(
          _messyXlsxBytes(),
          name: 'report.xlsx',
          type:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        final note = await store.save(
          LocalNoteDraft(
            id: 'note-xlsx',
            schema: DocumentSchema('note-original', 3),
            document: NoteDocument.fromJson({
              'page': {
                'width': 1000,
                'background': {'kind': 'blank'},
              },
              'items': [
                {
                  'id': 'card-xlsx',
                  'kind': 'file_card',
                  'x': 64,
                  'y': 64,
                  'width': 256,
                  'height': 80,
                  'file_id': xlsxFile.id,
                },
              ],
            }, schema: DocumentSchema('note-original', 3)),
          ),
        );
        final paper = PaperHandler.open(note, NoteAutosave(store));
        addTearDown(paper.dispose);
        final attachments = AttachmentHandler(paper: paper);
        addTearDown(attachments.dispose);

        await _pumpEditor(tester, paper: paper, attachments: attachments);
        // Let AttachmentCache load file metadata for isExcelFile.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();

        paper.select(ObjectSelection(['card-xlsx']));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('card-bar-edit-table')), findsOneWidget);
        await tester.tap(find.byKey(const Key('card-bar-edit-table')));
        await tester.pumpAndSettle();

        // Sheet selector appears because workbook has 2 sheets.
        expect(find.byKey(const Key('attachment-sheet-0')), findsOneWidget);
        expect(find.byKey(const Key('attachment-sheet-1')), findsOneWidget);
        await tester.tap(find.byKey(const Key('attachment-sheet-0')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('chart-header-1')),
          'Revenue',
        );
        await tester.enterText(find.byKey(const Key('chart-header-2')), 'Tag');
        await tester.tap(find.byKey(const Key('chart-table-confirm')));
        await tester.pumpAndSettle();

        final err2 = find.byKey(const Key('chart-table-error'));
        if (err2.evaluate().isNotEmpty) {
          fail('XLSX ChartTablePage error: ${tester.widget<Text>(err2).data}');
        }
        expect(find.byKey(const Key('chart-table-confirm')), findsNothing);

        final newFileId =
            attachments.attachmentItem('card-xlsx')!['file_id'] as String;
        expect(newFileId, isNot(xlsxFile.id));
        final updatedBytes = (await store.readAttachment(newFileId))!;
        final parsedTables = ReportsXlsxData.parse(
          fileId: newFileId,
          name: 'report.xlsx',
          bytes: updatedBytes,
        );
        expect(parsedTables, hasLength(2));
        expect(parsedTables[0].columns.map((c) => c.name), [
          'Quarter',
          'Revenue',
          'Tag',
        ]);
        expect(parsedTables[0].rows.first['Revenue'], 120);
        expect(parsedTables[1].columns.map((c) => c.name), ['Metric', 'Total']);
        expect(parsedTables[1].rows.first['Total'], 500);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Android shows Edit table on CSV and .xlsx cards and AddMenu shows Create table across platforms',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        final store = FileStore();
        final csvFile = await store.importBytes(
          Uint8List.fromList(utf8.encode('A,B\n1,2\n')),
          name: 'a.csv',
          type: 'text/csv',
        );
        final xlsxFile = await store.importBytes(
          _messyXlsxBytes(),
          name: 'b.xlsx',
          type:
              'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        final note = await store.save(
          LocalNoteDraft(
            id: 'note-android',
            schema: DocumentSchema('note-original', 3),
            document: NoteDocument.fromJson({
              'page': {
                'width': 1000,
                'background': {'kind': 'blank'},
              },
              'items': [
                {
                  'id': 'card-csv',
                  'kind': 'csv_table',
                  'x': 40,
                  'y': 40,
                  'width': 320,
                  'height': 184,
                  'file_id': csvFile.id,
                },
                {
                  'id': 'card-xlsx',
                  'kind': 'file_card',
                  'x': 40,
                  'y': 280,
                  'width': 256,
                  'height': 80,
                  'file_id': xlsxFile.id,
                },
              ],
            }, schema: DocumentSchema('note-original', 3)),
          ),
        );
        final paper = PaperHandler.open(note, NoteAutosave(store));
        addTearDown(paper.dispose);
        final attachments = AttachmentHandler(paper: paper);
        addTearDown(attachments.dispose);

        await _pumpEditor(tester, paper: paper, attachments: attachments);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();

        paper.select(ObjectSelection(['card-csv']));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('card-bar-edit-table')), findsOneWidget);
        await tester.tap(find.byKey(const Key('card-menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('card-edit-table')), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        paper.select(ObjectSelection(['card-xlsx']));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('card-bar-edit-table')), findsOneWidget);
        await tester.tap(find.byKey(const Key('card-menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('card-edit-table')), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // AddMenu exposes create-standalone-table consistently on Android too.
        paper.select(ObjectSelection([]));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('add-menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('create-standalone-table')), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
