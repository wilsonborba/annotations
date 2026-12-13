import 'dart:io';

import 'package:annotations_shared/core/note_limits.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/paper_page.dart';
import 'package:annotations_shared/domain/services/pdf_export_mapper.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'paper_canvas_test.dart'
    show handlerFor, itemsJson, longNote, setWindow, stroke, text;

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('ISO 216 A2 geometry and Preferences persistence', () async {
    // 1000 * 594 / 420 = 1414.28 -> snapped to 8px EditorGrid.cell = 1416.0.
    expect(a2PageHeight(1000), 1416.0);
    expect(a2PageHeight(1000) % EditorGrid.cell, 0);
    expect(a2PageCount(0, 1000), 1);
    expect(a2PageCount(1416.0, 1000), 1);
    expect(a2PageCount(1417.0, 1000), 2);
    expect(a2PageCount(500, 1000, minPages: 3), 3);

    final prefs = Preferences();
    await prefs.load();
    expect(prefs.defaultPaperPageMode, PaperPageMode.infinite);
    expect(prefs.paperPageModeFor('note-1'), PaperPageMode.infinite);

    await prefs.setPaperPageMode('note-1', PaperPageMode.a2Vertical);
    await prefs.setPaperPageMode('note-2', PaperPageMode.a2Horizontal);

    final reloaded = Preferences();
    await reloaded.load();
    expect(reloaded.defaultPaperPageMode, PaperPageMode.a2Horizontal);
    expect(reloaded.paperPageModeFor('note-1'), PaperPageMode.a2Vertical);
    expect(reloaded.paperPageModeFor('note-2'), PaperPageMode.a2Horizontal);
    expect(reloaded.paperPageModeFor('note-3'), PaperPageMode.a2Horizontal);
  });

  test(
    'PaperHandler switches modes losslessly, pages A2 sheets, and clamps view',
    () {
      final doc = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': [
          text('t1', 40, 80, 200, 40, [
            {'text': 'Page 1'},
          ]),
          text('t2', 40, 1600, 200, 40, [
            {'text': 'Page 2'},
          ]),
          stroke('s2', 120, 1700, length: 180),
        ],
      }, schema: DocumentSchema('note-original', 1));
      final originalItems = itemsJson(doc);
      final handler = handlerFor(doc);
      handler.layoutView(const Size(900, 700));

      expect(handler.pageMode, PaperPageMode.infinite);
      expect(handler.a2PagesCount, 2);
      expect(handler.activePageRange, isNull);

      handler.setPageMode(PaperPageMode.a2Vertical);
      expect(handler.pageMode, PaperPageMode.a2Vertical);
      expect(handler.a2PagesCount, 2);
      expect(handler.currentPage, 0);
      expect(handler.activePageRange, isNull);

      handler.nextPage();
      expect(handler.currentPage, 1);
      expect(handler.activePageRange, isNull);

      handler.addA2Page();
      expect(handler.a2PagesCount, 3);
      expect(handler.currentPage, 2);

      handler.setPageMode(PaperPageMode.a2Horizontal);
      expect(handler.currentPage, 2);
      handler.previousPage();
      expect(handler.currentPage, 1);
      expect(handler.activePageRange?.minY, 1416.0);
      expect(handler.activePageRange?.maxY, 2832.0);

      // revealRect jumps straight to the page containing y = 80 -> page 0.
      handler.revealRect(const Rect.fromLTWH(40, 80, 200, 40));
      expect(handler.currentPage, 0);

      // Document coordinates remain untouched across all mode switches.
      handler.setPageMode(PaperPageMode.infinite);
      expect(itemsJson(handler.document), originalItems);
    },
  );

  testWidgets(
    'PaperScreen switches 3 layout modes, steps pages, and supports keyboard + phone',
    (tester) async {
      await setWindow(tester, const Size(1280, 860));
      final prefs = Preferences();
      await prefs.load();
      final handler = handlerFor(longNote(15));

      await tester.pumpWidget(
        AppScope(
          preferences: prefs,
          service: fixtureService(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            home: Scaffold(body: PaperScreen(handler: handler)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('paper-a2-pager')), findsNothing);

      await tester.tap(find.byKey(const Key('paper-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paper-mode-infinite')), findsOneWidget);
      expect(find.byKey(const Key('paper-mode-a2_vertical')), findsOneWidget);
      expect(find.byKey(const Key('paper-mode-a2_horizontal')), findsOneWidget);
      expect(find.text(translate('paperLayoutPdfHint', 'en')), findsOneWidget);

      await tester.tap(find.byKey(const Key('paper-mode-a2_vertical')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paper-a2-pager')), findsOneWidget);
      expect(handler.pageMode, PaperPageMode.a2Vertical);
      expect(find.text('Page 1 / 2 · A2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('paper-a2-next')));
      await tester.pumpAndSettle();
      expect(handler.currentPage, 1);
      expect(find.text('Page 2 / 2 · A2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('paper-a2-add')));
      await tester.pumpAndSettle();
      expect(handler.currentPage, 2);
      expect(find.text('Page 3 / 3 · A2'), findsOneWidget);

      // Keyboard PageUp steps back cleanly.
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await tester.pumpAndSettle();
      expect(handler.currentPage, 1);

      // Switch to horizontal A2 slide mode and verify pager + zero overflow on compact phone.
      if (find
          .byKey(const Key('paper-mode-a2_horizontal'))
          .evaluate()
          .isEmpty) {
        await tester.tap(find.byKey(const Key('paper-button')));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('paper-mode-a2_horizontal')));
      await tester.pumpAndSettle();
      expect(handler.pageMode, PaperPageMode.a2Horizontal);

      // Close popover before switching to phone width.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await setWindow(tester, const Size(390, 844));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('paper-a2-pager')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'PDF export stays identical across infinite, a2Vertical, and a2Horizontal modes',
    () async {
      pw.Font? loadFont(String relPath) {
        final f = File(relPath);
        if (!f.existsSync()) return null;
        return pw.Font.ttf(f.readAsBytesSync().buffer.asByteData());
      }

      final baseFont = loadFont(
        'lib/presentation/frontend/assets/fonts/UbuntuSans-Variable.ttf',
      );
      final thaiFont = loadFont(
        'lib/presentation/frontend/assets/fonts/IBMPlexSansThai-Regular.ttf',
      );
      final handler = handlerFor(longNote(15));
      final mapper = PdfExportMapper();

      final outputs = <PaperPageMode, Uint8List>{};
      for (final mode in PaperPageMode.values) {
        handler.setPageMode(mode);
        final res = await mapper.export(
          title: 'A2 parity',
          slug: 'a2-parity',
          original: handler.document,
          options: const PdfExportOptions(
            mode: PdfExportMode.original,
            audience: PdfAudience.personal,
          ),
          baseFont: baseFont,
          thaiFont: thaiFont,
        );
        outputs[mode] = res.pdfs.first.bytes;
      }

      Uint8List normalizeTimestamp(Uint8List bytes) {
        final text = String.fromCharCodes(bytes).replaceAll(
          RegExp(r'/CreationDate \(D:[^)]+\)'),
          '/CreationDate (D:FIXED)',
        );
        return Uint8List.fromList(text.codeUnits);
      }

      final baseline = normalizeTimestamp(outputs[PaperPageMode.infinite]!);
      expect(
        normalizeTimestamp(outputs[PaperPageMode.a2Vertical]!),
        equals(baseline),
      );
      expect(
        normalizeTimestamp(outputs[PaperPageMode.a2Horizontal]!),
        equals(baseline),
      );
    },
  );
}
