import 'dart:ui' as ui;

import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/read_only_store.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/components/paper_control.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'paper_canvas_test.dart' show desktop, handlerFor, host, setWindow;
import 'selection_interactions_test.dart' show click, drag, screen;

/// annotations#88: on embedded cards Open opens, a tap selects, a drag
/// moves and Edit edits; a tap on a card never opens a link.

NoteDocument _note(List<Map<String, Object?>> items) => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': items,
}, schema: DocumentSchema('note-original', 1));

final _taskItem = {
  'id': 't1',
  'kind': 'task_card',
  'x': 80,
  'y': 200,
  'width': 360,
  'height': 200,
  'task_id': 'task-1',
};

final _linkItem = {
  'id': 'l1',
  'kind': 'link_card',
  'x': 520,
  'y': 240,
  'width': 320,
  'height': 80,
  'url': 'https://bio.example.org/a',
  'title': 'Light and sugar',
};

const _task = TaskSummary(
  taskId: 'task-1',
  title: 'Water the plants',
  description: 'Every tray.',
  dueDate: '2026-12-18',
  completed: false,
);

Rect _rect(PaperHandler h, String id) {
  final r = h.layout!.rectOf(id)!;
  return Rect.fromLTRB(
    r.left.toDouble(),
    r.top.toDouble(),
    r.right.toDouble(),
    r.bottom.toDouble(),
  );
}

Map<String, Object?> _item(PaperHandler h, String id) =>
    ((h.document.toJson()['items'] as List).cast<Map>().firstWhere(
      (i) => i['id'] == id,
    )).cast<String, Object?>();

class _Env {
  late PaperHandler paper;
  late AttachmentHandler files;
  final launched = <Uri>[];
  final updates = <Map<String, Object?>>[];
  TaskSummary task = _task;
  Object? failNext;
  bool launches = true;
}

Future<_Env> _open(
  WidgetTester tester,
  List<Map<String, Object?>> items, {
  bool canUpdate = true,
  Future<Map<String, Object?>?> Function(String url)? preview,
}) async {
  final env = _Env();
  await setWindow(tester, desktop);
  env.paper = handlerFor(_note(items));
  addTearDown(env.paper.dispose);
  env.files = AttachmentHandler(
    paper: env.paper,
    preview: preview,
    launch: (uri) async {
      env.launched.add(uri);
      return env.launches;
    },
  );
  addTearDown(env.files.dispose);
  await tester.pumpWidget(
    host(
      // The app shows its messages in the page's Scaffold.
      Scaffold(
        body: RepaintBoundary(
          key: const Key('card-actions-surface'),
          child: PaperScreen(
            handler: env.paper,
            attachments: env.files,
            loadTaskCard: (_) async => env.task,
            updateTaskCard: !canUpdate
                ? null
                : (id, changes) async {
                    expect(id, 'task-1');
                    env.updates.add(changes);
                    final fail = env.failNext;
                    env.failNext = null;
                    if (fail != null) throw fail;
                    env.task = TaskSummary(
                      taskId: id,
                      title: (changes['title'] as String?) ?? env.task.title,
                      description: changes.containsKey('description')
                          ? changes['description'] as String?
                          : env.task.description,
                      dueDate: changes.containsKey('due_date')
                          ? changes['due_date'] as String?
                          : env.task.dueDate,
                      completed: changes.containsKey('status')
                          ? changes['status'] == 'completed'
                          : env.task.completed,
                    );
                    return env.task;
                  },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return env;
}

Offset _centerOf(WidgetTester tester, String key) =>
    tester.getCenter(find.byKey(Key(key)));

void main() {
  setUpAll(loadAppFonts);

  group('task cards', () {
    testWidgets('the status is a label; Open opens the task, not a selection', (
      tester,
    ) async {
      final env = await _open(tester, [_taskItem]);
      expect(find.text('To do'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('task-card-status')),
          matching: find.byType(ButtonStyleButton),
        ),
        findsNothing,
      );
      await click(tester, _centerOf(tester, 'task-card-open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-dialog')), findsOneWidget);
      final dialog = find.byKey(const Key('task-dialog'));
      expect(
        find.descendant(of: dialog, matching: find.text('Water the plants')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dialog, matching: find.text('Every tray.')),
        findsOneWidget,
      );
      expect(env.paper.selection.value.isEmpty, isTrue);
    });

    testWidgets('a drag that starts on Open never moves or selects the card', (
      tester,
    ) async {
      final env = await _open(tester, [_taskItem]);
      final before = _rect(env.paper, 't1');
      final from = _centerOf(tester, 'task-card-open');
      await drag(tester, from, from + const Offset(240, 160));
      await tester.pumpAndSettle();
      expect(_rect(env.paper, 't1'), before);
      expect(env.paper.selection.value.isEmpty, isTrue);
      expect(find.byKey(const Key('task-dialog')), findsNothing);
    });

    testWidgets('a control claims its press only while it lasts', (
      tester,
    ) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: PaperControl(
              child: ColoredBox(
                color: Color(0xFF000000),
                child: SizedBox(width: 40, height: 40),
              ),
            ),
          ),
        ),
      );
      final pointer = TestPointer(9, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.down(const Offset(400, 300)));
      expect(PaperControl.claimed(9), isTrue);
      await tester.sendEventToBinding(pointer.up());
      await tester.pump();
      expect(PaperControl.claimed(9), isFalse);
    });

    testWidgets('a click on the card body selects it and a drag moves it', (
      tester,
    ) async {
      final env = await _open(tester, [_taskItem]);
      final body = screen(env.paper, 100, 214);
      await click(tester, body);
      await tester.pumpAndSettle();
      expect(env.paper.selection.value.ids, ['t1']);
      final before = _rect(env.paper, 't1');
      await drag(tester, body, body + const Offset(0, 160));
      await tester.pumpAndSettle();
      expect(_rect(env.paper, 't1').top, greaterThan(before.top));
    });

    testWidgets('the dialog edits and completes the task with the owner '
        'session; only changed fields are sent', (tester) async {
      final env = await _open(tester, [_taskItem]);
      await click(tester, _centerOf(tester, 'task-card-open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('task-dialog-edit')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('task-dialog-title-field')))
            .controller!
            .text,
        'Water the plants',
      );
      await tester.enterText(
        find.byKey(const Key('task-dialog-title-field')),
        'Water every tray',
      );
      await tester.tap(find.byKey(const Key('task-dialog-save')));
      await tester.pumpAndSettle();
      expect(env.updates, [
        {'title': 'Water every tray'},
      ]);
      await tester.tap(find.byKey(const Key('task-dialog-status')));
      await tester.pumpAndSettle();
      expect(env.updates.last, {'status': 'completed'});
      await tester.tap(find.byKey(const Key('task-dialog-close')));
      await tester.pumpAndSettle();
      // The card shows the saved task at once.
      expect(find.text('Water every tray'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
    });

    testWidgets('a save that fails keeps the edit with a message', (
      tester,
    ) async {
      final env = await _open(tester, [_taskItem])
        ..failNext = Exception('offline');
      await click(tester, _centerOf(tester, 'task-card-open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('task-dialog-edit')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('task-dialog-due-field')),
        '2026-12-20',
      );
      await tester.tap(find.byKey(const Key('task-dialog-save')));
      await tester.pumpAndSettle();
      expect(env.updates, [
        {'due_date': '2026-12-20'},
      ]);
      expect(find.byKey(const Key('task-dialog-error')), findsOneWidget);
      expect(find.byKey(const Key('task-dialog-save')), findsOneWidget);
      expect(env.task.dueDate, '2026-12-18');
    });

    testWidgets('without the owner session the dialog only reads', (
      tester,
    ) async {
      await _open(tester, [_taskItem], canUpdate: false);
      await click(tester, _centerOf(tester, 'task-card-open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-dialog')), findsOneWidget);
      expect(find.byKey(const Key('task-dialog-edit')), findsNothing);
      expect(find.byKey(const Key('task-dialog-status')), findsNothing);
    });

    testWidgets('Typed notes: the task card opens its task too', (
      tester,
    ) async {
      await setWindow(tester, desktop);
      final schema = DocumentSchema('note-typed', 1);
      final paper = PaperHandler(
        noteId: 'n1',
        document: NoteDocument.fromJson({
          'blocks': [
            {'id': 'k', 'kind': 'task_card', 'task_id': 'task-1'},
          ],
        }, schema: schema),
        autosave: NoteAutosave(const ReadOnlyNoteStore()),
      );
      addTearDown(paper.dispose);
      await tester.pumpWidget(
        host(NoteReader(handler: paper, loadTaskCard: (_) async => _task)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('task-card-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-dialog')), findsOneWidget);
      expect(find.byKey(const Key('task-dialog-edit')), findsNothing);
    });
  });

  group('links', () {
    testWidgets(
      'selected link controls paint and receive presses above a neighboring task',
      (tester) async {
        final env = await _open(tester, [
          {..._taskItem, 'x': 0, 'y': 0, 'height': 240},
          {..._linkItem, 'x': 0, 'y': 240},
        ]);
        final taskBefore = Map<String, Object?>.from(_item(env.paper, 't1'));
        await click(tester, screen(env.paper, 160, 280));
        await tester.pumpAndSettle();
        final bar = tester.getRect(find.byKey(const Key('card-bar')));
        final neighbor = env.paper.view.value!.rectToScreen(
          _rect(env.paper, 't1'),
        );
        expect(
          bar.overlaps(neighbor),
          isTrue,
          reason: 'Exercise the actual covered-controls geometry',
        );
        expect(
          find.byKey(const Key('card-bar-open')).hitTestable(),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('card-bar-edit-link')).hitTestable(),
          findsOneWidget,
        );
        final label = find.descendant(
          of: find.byKey(const Key('card-bar-open')),
          matching: find.text('Open'),
        );
        final labelRect = tester.getRect(label);
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const Key('card-actions-surface')),
        );
        final origin = boundary.localToGlobal(Offset.zero);
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final pixels = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final area = labelRect.shift(-origin);
          var textPixels = 0;
          for (var y = area.top.ceil(); y < area.bottom.floor(); y++) {
            for (var x = area.left.ceil(); x < area.right.floor(); x++) {
              final offset = (y * image.width + x) * 4;
              if (pixels.getUint8(offset) < 100 &&
                  pixels.getUint8(offset + 1) < 100 &&
                  pixels.getUint8(offset + 2) < 100) {
                textPixels++;
              }
            }
          }
          expect(
            textPixels,
            greaterThan(10),
            reason:
                'The Open label must paint over the blank lower part of the neighboring card',
          );
          image.dispose();
        });
        await click(tester, _centerOf(tester, 'card-bar-open'));
        await tester.pumpAndSettle();
        expect(env.launched.map((uri) => '$uri'), [
          'https://bio.example.org/a',
        ]);
        expect(env.paper.selection.value.ids, ['l1']);
        await click(tester, _centerOf(tester, 'card-bar-edit-link'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('link-title-field')),
          'Link kept next to task',
        );
        await tester.tap(find.byKey(const Key('link-save')));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        expect(_item(env.paper, 'l1')['title'], 'Link kept next to task');
        expect(_item(env.paper, 't1'), taskBefore);
        await click(tester, screen(env.paper, 100, 40));
        await tester.pumpAndSettle();
        expect(env.paper.selection.value.ids, ['t1']);
        await click(tester, _centerOf(tester, 'task-card-open'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('task-dialog')), findsOneWidget);
        expect(env.updates, isEmpty);
      },
    );

    testWidgets('a tap selects the card and never opens the link; Open and '
        'Edit link show next to it', (tester) async {
      final env = await _open(tester, [_linkItem]);
      final card = screen(env.paper, 600, 280);
      await click(tester, card);
      await tester.pumpAndSettle();
      expect(env.paper.selection.value.ids, ['l1']);
      await click(tester, card);
      await tester.pumpAndSettle();
      expect(env.launched, isEmpty);
      expect(find.byKey(const Key('card-bar')), findsOneWidget);
      expect(find.byKey(const Key('card-bar-edit-link')), findsOneWidget);
      // The bar sits over the card, not across the page.
      final bar = tester.getRect(find.byKey(const Key('card-bar')));
      final cardRect = env.paper.view.value!.rectToScreen(
        _rect(env.paper, 'l1'),
      );
      expect(bar.center.dx, closeTo(cardRect.center.dx, 1));
      await click(tester, _centerOf(tester, 'card-bar-open'));
      await tester.pumpAndSettle();
      expect(env.launched.map((u) => '$u'), ['https://bio.example.org/a']);
      expect(env.paper.selection.value.ids, ['l1']);
    });

    testWidgets('Open says so when no app on the device opens the card', (
      tester,
    ) async {
      final env = await _open(tester, [_linkItem])
        ..launches = false;
      await click(tester, screen(env.paper, 600, 280));
      await tester.pumpAndSettle();
      await click(tester, _centerOf(tester, 'card-bar-open'));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(env.launched, hasLength(1));
      expect(
        find.text('No app on this device opens this card.'),
        findsOneWidget,
      );
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('a drag on the card moves it and hides the bar while it '
        'moves', (tester) async {
      final env = await _open(tester, [_linkItem]);
      final card = screen(env.paper, 600, 280);
      await click(tester, card);
      await tester.pumpAndSettle();
      final before = _rect(env.paper, 'l1');
      final gesture = await drag(
        tester,
        card,
        card + const Offset(0, 120),
        release: false,
      );
      expect(find.byKey(const Key('card-bar')), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_rect(env.paper, 'l1').top, greaterThan(before.top));
      expect(find.byKey(const Key('card-bar')), findsOneWidget);
      expect(env.launched, isEmpty);
    });

    testWidgets('Edit link shows the link and its title; an edited title '
        'stays; a new link alone takes the title of its page', (tester) async {
      final env = await _open(tester, [
        _linkItem,
      ], preview: (url) async => {'title': 'Page of $url'});
      await click(tester, screen(env.paper, 600, 280));
      await tester.pumpAndSettle();
      await click(tester, _centerOf(tester, 'card-bar-edit-link'));
      await tester.pumpAndSettle();
      TextField field(String key) =>
          tester.widget<TextField>(find.byKey(Key(key)));
      expect(field('link-field').controller!.text, 'https://bio.example.org/a');
      expect(field('link-title-field').controller!.text, 'Light and sugar');
      await tester.enterText(
        find.byKey(const Key('link-title-field')),
        'Photosynthesis guide',
      );
      await tester.tap(find.byKey(const Key('link-save')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(_item(env.paper, 'l1')['title'], 'Photosynthesis guide');
      expect(_item(env.paper, 'l1')['url'], 'https://bio.example.org/a');

      await click(tester, _centerOf(tester, 'card-bar-edit-link'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('link-field')),
        'https://other.example.org',
      );
      await tester.tap(find.byKey(const Key('link-save')));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(_item(env.paper, 'l1')['url'], 'https://other.example.org');
      expect(
        _item(env.paper, 'l1')['title'],
        'Page of https://other.example.org',
      );
    });
  });
}
