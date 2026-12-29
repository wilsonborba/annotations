import 'dart:io';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/chart_table_draft.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_canvas.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'fixtures.dart';

Future<void> typeCell(WidgetTester tester, String key, String value) async {
  final field = find.byKey(Key(key));
  if (Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'] == null) {
    await tester.enterText(field, value);
    return;
  }
  debugPrint('Native table input: tap $key');
  await tester.tap(field);
  debugPrint('Native table input: tapped');
  await tester.pump();
  debugPrint('Native table input: clearing');
  await tester.runAsync(() async {
    await Process.run('xdotool', ['key', '--clearmodifiers', 'ctrl+a']);
    debugPrint('Native table input: cleared');
    final result = await Process.run('xdotool', [
      'type',
      '--clearmodifiers',
      '--delay',
      '2',
      value,
    ]);
    expectSync(result.exitCode, 0);
    debugPrint('Native table input: typed');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump();
  final input = tester.widget<EditableText>(
    find.descendant(of: field, matching: find.byType(EditableText)),
  );
  expect(input.controller.text, value);
}

Future<void> screenshot(WidgetTester tester, String name) async {
  final output = Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'];
  if (output == null) return;
  await tester.runAsync(() async {
    await Directory(output).create(recursive: true);
    // Capture the application's actual X window, not the root's stale GL pixels.
    final result = await Process.run('python3', [
      '-c',
      'import subprocess,sys,os; ids=subprocess.check_output(["xdotool","search","--onlyvisible","--pid",sys.argv[2]],timeout=3).decode().split(); assert ids; tmp=sys.argv[1]+".xwd"; subprocess.run(["xwd","-silent","-id",ids[0],"-out",tmp],check=True,timeout=5); subprocess.run(["convert",tmp,sys.argv[1]],check=True,timeout=5); os.unlink(tmp)',
      '$output/$name.png',
      '$pid',
    ]);
    expectSync(result.exitCode, 0, reason: '${result.stderr}');
  });
}

void main() {
  testWidgets(
    'Linux normal Add opens standalone grid, structural edits retain styles, SQLite reopen is editable',
    (tester) async {
      void stage(String name) {
        if (Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'] != null) {
          debugPrint('Native table stage: $name');
        }
      }

      stage('start');
      SharedPreferences.setMockInitialValues({});
      if (Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'] != null) {
        await tester.runAsync(() async {
          final focused = await Process.run('xdotool', ['getwindowfocus']);
          await Process.run('xdotool', [
            'windowsize',
            '${focused.stdout}'.trim(),
            '1200',
            '900',
          ]);
        });
      }
      stage('window-ready');
      // Native frames must use the GTK surface's actual size (its title bar
      // changes the content height). Fake view metrics are only for unit tests.
      if (kDebugMode) {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
      }
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('annotations_native_table_'),
      ))!;
      stage('temporary-directory-ready');
      var store = (await tester.runAsync(
        () => SqliteNoteStore.open(root.path),
      ))!;
      stage('sqlite-open');
      final preferences = Preferences();
      var saver = NoteAutosave(store);
      var paper = PaperHandler(
        noteId: 'native-table',
        document: NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [],
        }, schema: DocumentSchema('note-original', 1)),
        autosave: saver,
      );
      Future<void> host() => tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            home: Scaffold(body: PaperScreen(handler: paper)),
          ),
        ),
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => paper.close());
        paper.dispose();
        saver.dispose();
        await tester.runAsync(() => store.close());
        preferences.dispose();
        await tester.runAsync(() => root.delete(recursive: true));
      });
      stage('mounting-paper');
      await host();
      await tester.pumpAndSettle();
      stage('paper-ready');
      await tester.tap(find.byKey(const Key('add-menu')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('create-standalone-table')), findsOneWidget);
      await tester.tap(find.byKey(const Key('create-standalone-table')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chart-cell-0-0')), findsOneWidget);
      stage('grid-ready');
      await typeCell(tester, 'chart-cell-0-0', 'December');
      await typeCell(tester, 'chart-cell-0-1', '25%');
      // Row and cell overrides stay distinct from the column default.
      await tester.tap(find.byKey(const Key('chart-row-1')));
      await tester.pump();
      await tester.tap(find.byType(DropdownButtonFormField<ChartColumnType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Date').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chart-cell-2-0')));
      await tester.pump();
      await tester.tap(find.byType(DropdownButtonFormField<ChartColumnType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Number').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chart-column-1')));
      await tester.pump();
      await tester.tap(find.byType(DropdownButtonFormField<ChartColumnType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Percentage').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chart-row-0')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-bold')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-structure-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('table-insert-row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('table-structure-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('table-delete-row')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chart-column-0')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-structure-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('table-insert-column')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('table-structure-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('table-delete-column')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chart-cell-0-1')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-italic')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('table-color-#DC2626FF')));
      await tester.pump();
      await screenshot(tester, 'standalone-grid-cell-row-column-formatting');
      await tester.tap(find.byKey(const Key('chart-table-confirm')));
      await tester.runAsync(() => paper.close());
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chart-cell-0-0')), findsNothing);
      final saved = await tester.runAsync(() => store.load('native-table'));
      expect(saved, isNotNull);
      final item =
          (saved!.document as OriginalDocument).items.single as PaperTableItem;
      final draft = ChartTableDraft.fromItem(item.toJson());
      expect(draft.cells[0], ['December', '25%']);
      expect(draft.typeAt(0, 1), ChartColumnType.percentage);
      expect(draft.typeAt(1, 0), ChartColumnType.date);
      expect(draft.typeAt(2, 0), ChartColumnType.number);
      expect(draft.styleAt(0, 1), containsPair('italic', true));
      expect(draft.styleAt(0, 0), containsPair('bold', true));
      await screenshot(tester, 'standalone-canvas-after-save');
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => paper.close());
      paper.dispose();
      saver.dispose();
      await tester.runAsync(() => store.close());
      store = (await tester.runAsync(() => SqliteNoteStore.open(root.path)))!;
      final reopened = await tester.runAsync(() => store.load('native-table'));
      saver = NoteAutosave(store);
      paper = PaperHandler.open(reopened!, saver);
      await host();
      await tester.pumpAndSettle();
      final view = paper.view.value!;
      final bounds =
          ((paper.document as OriginalDocument).items.single as PaperTableItem)
              .bounds!;
      await tester.tapAt(
        tester.getTopLeft(find.byType(PaperCanvas)) +
            view.toScreen(
              Offset(bounds.x.toDouble() + 20, bounds.y.toDouble() + 20),
            ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('edit-standalone-table')), findsOneWidget);
      await tester.tap(find.byKey(const Key('edit-standalone-table')));
      await tester.pumpAndSettle();
      final input = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const Key('chart-cell-0-1')),
          matching: find.byType(EditableText),
        ),
      );
      expect(input.controller.text, '25%');
      await screenshot(tester, 'standalone-grid-reopened-from-canvas');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    },
    variant: kDebugMode
        ? TargetPlatformVariant.only(TargetPlatform.linux)
        : const DefaultTestVariant(),
  );
}
