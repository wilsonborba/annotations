// annotations#72: a new object keeps clear of drawings and of the wrapped
// part of task cards, a task card fills its stored frame, and a move cannot
// put a wrapped task card over another object.
import 'package:annotations_shared/core/note_limits.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_history.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'paper_canvas_test.dart'
    show desktop, handlerFor, host, setWindow, stroke;
import 'selection_interactions_test.dart' show click, drag, screen;

NoteDocument _note(List<Map<String, Object?>> items) => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': items,
}, schema: DocumentSchema('note-original', 1));

Map<String, Object?> _task(String id, num x, num y, {num height = 160}) => {
  'id': id,
  'kind': 'task_card',
  'x': x,
  'y': y,
  'width': 360,
  'height': height,
  'task_id': 'task-$id',
};

Map<String, Object?> _newTask(String id) => {
  'id': id,
  'kind': 'task_card',
  'width': 360,
  'height': 160,
  'task_id': 'task-$id',
};

Map<String, Object?> _image(String id, num x, num y) => {
  'id': id,
  'kind': 'image',
  'x': x,
  'y': y,
  'width': 240,
  'height': 120,
  'file_id': 'file-image-1',
};

Rect _rect(PaperHandler h, String id) {
  final r = h.layout!.rectOf(id)!;
  return Rect.fromLTRB(
    r.left.toDouble(),
    r.top.toDouble(),
    r.right.toDouble(),
    r.bottom.toDouble(),
  );
}

const _wrapping = TaskSummary(
  taskId: 'task-wrapped',
  title: 'Collect the growth data of every plant in the greenhouse',
  description:
      'Measure the height of each plant, write the value in the table, '
      'compare it with last week and mark the plants that did not grow. '
      'Take one photo of each tray and add it to the report.',
  dueDate: '2026-12-18',
  completed: false,
);

const _short = TaskSummary(
  taskId: 'task-short',
  title: 'Water',
  completed: false,
);

Future<(PaperHandler, AttachmentHandler)> _open(
  WidgetTester tester,
  NoteDocument document, {
  TaskSummary? task,
}) async {
  await setWindow(tester, desktop);
  final paper = handlerFor(document);
  addTearDown(paper.dispose);
  var ids = 0;
  final files = AttachmentHandler(paper: paper, newId: () => 'new${ids++}');
  addTearDown(files.dispose);
  await tester.pumpWidget(
    host(
      PaperScreen(
        handler: paper,
        attachments: files,
        loadTaskCard: task == null ? null : (_) async => task,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (paper, files);
}

/// Lets the autosave and the notices of an add finish.
Future<void> _settle(WidgetTester tester, PaperHandler paper) async {
  await paper.autosave.flush();
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a new task card keeps one free cell away from the ink at its '
      'start place', (tester) async {
    final (paper, files) = await _open(
      tester,
      _note([stroke('ink', 40, 120, length: 400, width: 4)]),
    );
    final ink = _rect(paper, 'ink');

    expect(
      files.addStructuredCard(_newTask('t1'), at: const Offset(40, 40)),
      isTrue,
    );
    await _settle(tester, paper);
    final card = _rect(paper, 't1');
    expect(card.left, 40);
    expect(overlapsCells(card.inflate(8), ink), isFalse);
    expect(card.top, greaterThan(ink.bottom));
  });

  testWidgets('a page covered by drawing still gets the new card where the '
      'rules allow it', (tester) async {
    final (paper, files) = await _open(
      tester,
      _note([
        {
          'id': 'cover',
          'kind': 'shape',
          'shape': 'rectangle',
          'color': '#1E40AFFF',
          'line_width': 2,
          'opacity': 1,
          'x': 0,
          'y': 0,
          'width': 1000,
          'height': 16400,
        },
      ]),
    );

    expect(
      files.addStructuredCard(_newTask('t1'), at: const Offset(40, 40)),
      isTrue,
    );
    await _settle(tester, paper);
    expect(_rect(paper, 't1').topLeft, const Offset(40, 40));
  });

  testWidgets('a task card fills its stored frame and keeps its natural dry '
      'height', (tester) async {
    final (paper, _) = await _open(
      tester,
      _note([_task('short', 40, 40)]),
      task: _short,
    );
    final view = paper.view.value!;
    final painted = tester.getRect(
      find.byKey(const Key('embedded-task-card-short')),
    );

    expect(painted.height, closeTo(160 * view.zoom, 0.5));
    final natural = paper.taskCardHeightAtWidth('short', 360, view.zoom);
    expect(natural, isNotNull);
    expect(natural!, lessThan(150));
  });

  testWidgets(
    'task wrapping and measurements stay in page units through zoom and Open hit testing',
    (tester) async {
      final (paper, _) = await _open(
        tester,
        _note([_task('wrapped', 40, 40, height: 112)]),
        task: _wrapping,
      );
      final card = find.byKey(const Key('embedded-task-card-wrapped'));
      final logical = tester.renderObject<RenderBox>(card).size;
      final paragraph = tester.renderObject<RenderParagraph>(
        find.text(_wrapping.description!),
      );
      final textSize = paragraph.size;
      final natural = paper.taskCardHeightAtWidth('wrapped', 360, 1)!;
      final document = jsonEncode(paper.document.toJson());
      for (final zoom in [.5, 1.0, 2.0, 1.0]) {
        paper.zoomTo(zoom, focal: Offset.zero);
        await tester.pump();
        await tester.pump();
        final box = tester.renderObject<RenderBox>(card);
        expect(box.size, logical);
        expect(paragraph.size, textSize);
        expect(
          paper.taskCardHeightAtWidth('wrapped', 360, zoom),
          closeTo(natural, .01),
        );
        final screen = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
        expect(screen.width, closeTo(360 * zoom, .01));
        expect(screen.height, closeTo(logical.height * zoom, .01));
        expect(jsonEncode(paper.document.toJson()), document);
        await tester.tap(find.byKey(const Key('task-card-open')));
        await tester.pumpAndSettle();
        expect(find.text('Close'), findsWidgets);
        await tester.tap(find.text('Close').last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('task-card-open')));
      await tester.pumpAndSettle();
      expect(find.text(_wrapping.title), findsWidgets);
      expect(find.text('Close'), findsWidgets);
    },
  );

  group('a task card that wraps past its stored frame', () {
    late PaperHandler paper;
    late AttachmentHandler files;
    late Rect wrapped;

    Future<void> openWrapped(WidgetTester tester) async {
      (paper, files) = await _open(
        tester,
        _note([_task('wrapped', 40, 40, height: 112), _image('note', 40, 560)]),
        task: _wrapping,
      );
      wrapped = paper.measuredTaskCardBoundsOf('wrapped')!;
      expect(wrapped.bottom, greaterThan(40 + 112 + 16));
      expect(wrapped.bottom, lessThan(520));
    }

    testWidgets('is a place that a new object keeps clear of', (tester) async {
      await openWrapped(tester);

      expect(paper.placementObstacles(), contains(wrapped));
      expect(
        files.addStructuredCard(_newTask('t1'), at: const Offset(40, 40)),
        isTrue,
      );
      await _settle(tester, paper);
      final card = _rect(paper, 't1');
      expect(overlapsCells(card.inflate(8), wrapped), isFalse);
      expect(card.top, greaterThan(wrapped.bottom));
    });

    testWidgets('cannot take another object into its wrapped part', (
      tester,
    ) async {
      await openWrapped(tester);
      final into = (wrapped.bottom - 24) - 560;
      expect(paper.moveCoversWrappedTaskCard(['note'], 0, into), isTrue);
      expect(paper.moveCoversWrappedTaskCard(['note'], 0, -16), isFalse);

      final before = _rect(paper, 'note');
      await drag(tester, screen(paper, 60, 575), screen(paper, 60, 575 + into));
      await tester.pumpAndSettle();
      expect(_rect(paper, 'note'), before);

      await drag(tester, screen(paper, 60, 575), screen(paper, 60, 591));
      await tester.pumpAndSettle();
      expect(_rect(paper, 'note').top, before.top + 16);
    });

    testWidgets('cannot take an object into its wrapped part with the '
        'arrow keys', (tester) async {
      await openWrapped(tester);
      final below = EditorGrid.ceil(wrapped.bottom);
      expect(
        paper
            .apply(
              HistoryCommand(CommandKind.move),
              (rules, document) =>
                  rules.move(document, ['note'], 0, below - 560),
            )
            .accepted,
        isTrue,
      );
      await tester.pumpAndSettle();
      await click(tester, screen(paper, 60, below + 20.0));
      expect(paper.selection.value.ids, {'note'});

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(_rect(paper, 'note').top, below);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(_rect(paper, 'note').top, below + EditorGrid.cell);
      await _settle(tester, paper);
    });

    testWidgets('cannot itself move over another object', (tester) async {
      await openWrapped(tester);
      final down = 560 - wrapped.bottom + 24;
      expect(paper.moveCoversWrappedTaskCard(['wrapped'], 0, down), isTrue);
      expect(paper.moveCoversWrappedTaskCard(['wrapped'], 480, down), isFalse);
    });
  });
}
