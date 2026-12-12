import 'package:annotations_shared/dal/local/in_app_clipboard_fallback.dart';
import 'package:annotations_shared/dal/local/quill_text_engine.dart';
import 'package:annotations_shared/dal/local/system_clipboard.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/object_clipboard.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/domain/services/text_editing.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/handlers/draw_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/selection_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/text_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/note_embedded_cards_layer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_quill/flutter_quill.dart' show ChangeSource;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures.dart';

class _MemFiles implements ClipboardFiles {
  @override
  Future<bool> canUse(NoteDocument document, String fileId) async => false;

  @override
  Future<Uint8List?> pictureBytes(String fileId) async => null;

  @override
  Future<StoredPicture?> storePicture(
    NoteDocument document,
    Uint8List bytes,
  ) async => null;

  @override
  Future<void> discardPicture(String fileId) async {}
}

class _UnreadableSystemClipboard implements SystemClipboard {
  @override
  Future<void> writeText(String text) async {
    InAppClipboardFallback.recordText(text);
  }

  @override
  Future<bool> writeImage(Uint8List bytes) async => false;

  @override
  Future<bool> writeTextAndImage(String text, Uint8List png) async => false;

  @override
  Future<String?> readText() async => null;

  @override
  Future<String?> readHtml() async => null;

  @override
  Future<Uint8List?> readImage() async => null;
}

class _MemNoteStore implements LocalNoteStore {
  @override
  Future<LocalNote> save(LocalNoteDraft draft) async => LocalNote(
    id: draft.id,
    accountId: null,
    schema: draft.schema,
    document: draft.document,
    revision: 1,
    syncState: LocalSyncState.local,
    createdAt: DateTime.utc(2026, 12, 12),
    updatedAt: DateTime.utc(2026, 12, 12),
    title: draft.title,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _schema = DocumentSchema('note-original', 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    InAppClipboardFallback.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  PaperHandler makePaper(NoteDocument doc) => PaperHandler(
    noteId: 'n-web-clip',
    document: doc,
    autosave: NoteAutosave(_MemNoteStore()),
  );

  testWidgets(
    'SelectionHandler.key ignores Ctrl+A/C/X/V while a text block is open',
    (tester) async {
      final doc = NoteDocument.fromJson({
        'page': {'width': 800, 'background': {'kind': 'blank'}},
        'items': [
          {
            'id': 't1',
            'kind': 'text',
            'x': 24,
            'y': 24,
            'width': 320,
            'height': 40,
            'spans': [
              {'text': 'Typed paragraph'},
            ],
          },
        ],
      }, schema: _schema);
      final prefs = Preferences();
      await prefs.load();
      final paper = makePaper(doc);
      final text = TextHandler(paper: paper, preferences: prefs);
      var idSeq = 0;
      final draw = DrawHandler(
        paper: paper,
        preferences: prefs,
        newId: () => 'd-${++idSeq}',
      );
      final selection = SelectionHandler(
        paper: paper,
        text: text,
        draw: draw,
        next: draw,
        newId: () => 'id-${++idSeq}',
        clipboard: ObjectClipboard(
          system: _UnreadableSystemClipboard(),
          files: _MemFiles(),
          engine: text.engine,
          newId: () => 'cb-${++idSeq}',
        ),
      );
      addTearDown(() {
        selection.dispose();
        draw.dispose();
        text.dispose();
        paper.dispose();
      });

      paper.view.value = const PaperView(
        size: Size(800, 600),
        zoom: 1,
        scroll: Offset.zero,
      );
      text.tapAt(const Offset(40, 40));
      expect(text.editing, 't1');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      for (final key in [
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyX,
        LogicalKeyboardKey.keyV,
      ]) {
        final res = selection.key(
          KeyDownEvent(
            physicalKey: PhysicalKeyboardKey.keyA,
            logicalKey: key,
            timeStamp: Duration.zero,
          ),
        );
        expect(res, KeyEventResult.ignored);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(text.editing, 't1');
    },
  );

  test(
    'GuardedQuillController copies and pastes Ask Cortex text when Clipboard.getData fails',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              throw PlatformException(
                code: 'clipboard_denied',
                message: 'clipboard-read denied',
              );
            }
            if (call.method == 'Clipboard.setData') {
              return null;
            }
            return null;
          });

      final engine = QuillTextEngine(style: annotationsTextStyle);
      final doc = NoteDocument.fromJson({
        'page': {'width': 800, 'background': {'kind': 'blank'}},
        'items': const [],
      }, schema: _schema);
      final paper = makePaper(doc);
      addTearDown(paper.dispose);

      expect(
        paper.insertContentJobText(
          'job-1',
          'Ask Cortex summary <tag> line 1\r\nLine 2',
        ),
        isTrue,
      );
      final items = (paper.document.toJson()['items'] as List).cast<Map>();
      final askId = '${items.single['id']}';

      final binding = TextItemBinding(paper.session, askId, engine);
      final controller = GuardedQuillController(
        engine: engine,
        binding: binding,
      );
      addTearDown(controller.dispose);
      final plainLen = controller.document.toPlainText().trimRight().length;
      controller.updateSelection(
        TextSelection(baseOffset: 0, extentOffset: plainLen),
        ChangeSource.local,
      );
      expect(controller.clipboardSelection(true), isTrue);

      controller.updateSelection(
        TextSelection.collapsed(offset: plainLen),
        ChangeSource.local,
      );
      final pasted = await controller.clipboardPaste();
      expect(pasted, isTrue);
      final after = controller.document.toPlainText();
      expect(after, contains('Ask Cortex summary < tag> line 1'));
      expect(
        after.indexOf('Ask Cortex summary'),
        isNot(after.lastIndexOf('Ask Cortex summary')),
      );
    },
  );

  test(
    'SelectionHandler.pastePlainText sanitizes markup and pastes onto occupied canvas',
    () async {
      final doc = NoteDocument.fromJson({
        'page': {'width': 800, 'background': {'kind': 'blank'}},
        'items': [
          {
            'id': 't1',
            'kind': 'text',
            'x': 0,
            'y': 0,
            'width': 320,
            'height': 80,
            'spans': [
              {'text': 'Occupied block'},
            ],
          },
        ],
      }, schema: _schema);
      final prefs = Preferences();
      await prefs.load();
      final paper = makePaper(doc);
      final text = TextHandler(paper: paper, preferences: prefs);
      var idSeq = 0;
      final draw = DrawHandler(
        paper: paper,
        preferences: prefs,
        newId: () => 'd-${++idSeq}',
      );
      final selection = SelectionHandler(
        paper: paper,
        text: text,
        draw: draw,
        next: draw,
        newId: () => 'id-${++idSeq}',
        clipboard: ObjectClipboard(
          system: _UnreadableSystemClipboard(),
          files: _MemFiles(),
          engine: text.engine,
          newId: () => 'cb-${++idSeq}',
        ),
      );
      addTearDown(() {
        selection.dispose();
        draw.dispose();
        text.dispose();
        paper.dispose();
      });
      paper.view.value = const PaperView(
        size: Size(800, 600),
        zoom: 1,
        scroll: Offset.zero,
      );

      selection.pastePlainText('Hello\r\n<script>alert(1)</script>');
      final items = (paper.document.toJson()['items'] as List).cast<Map>();
      expect(items, hasLength(2));
      final pastedText = (items[1]['spans'] as List)
          .cast<Map>()
          .map((e) => e['text'])
          .join();
      expect(pastedText, contains('Hello'));
      expect(pastedText, isNot(contains('<script>')));
    },
  );

  testWidgets(
    'NoteEmbeddedCardsLayer recovers task card cleanly via onRetry',
    (tester) async {
      var calls = 0;
      final doc = NoteDocument.fromJson({
        'page': {'width': 800, 'background': {'kind': 'blank'}},
        'items': [
          {
            'id': 'tc-1',
            'kind': 'task_card',
            'x': 24,
            'y': 24,
            'width': 320,
            'height': 160,
            'task_id': 'task-123',
          },
        ],
      }, schema: _schema);
      final prefs = Preferences();
      await prefs.load();
      await tester.pumpWidget(
        AppScope(
          preferences: prefs,
          service: fixtureService(),
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 800,
                height: 600,
                child: NoteEmbeddedCardsLayer(
                  document: doc,
                  view: const PaperView(
                    size: Size(800, 600),
                    zoom: 1,
                    scroll: Offset.zero,
                  ),
                  loadTask: (id) async {
                    calls++;
                    if (calls == 1) throw Exception('transient');
                    return const TaskSummary(
                      taskId: 'task-123',
                      title: 'Live Task Card Title',
                      completed: false,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Live Task Card Title'), findsOneWidget);
    },
  );
}
