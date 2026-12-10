import 'dart:convert';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_embed_card.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';

import 'package:annotations_shared/core/local_store_settings.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_history.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/quiz_card_service.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/note_embedded_cards_layer.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'attachment_fixtures.dart';
import 'paper_canvas_test.dart' show desktop, host, setWindow;

/// annotations#90: live data (Reports, task and quiz cards) loads when a
/// card or its source changes, on Refresh and about every 15 minutes. An
/// edit of other content of the note reuses the loaded data.

const _report = {
  'id': 'r1',
  'kind': 'reports_embed',
  'x': 40,
  'y': 40,
  'width': 480,
  'height': 320,
  'report_id': 'sales',
  'project_slug': 'public',
  'report_slug': 'sales',
  'dataset_id': 'monthly',
  'mode': 'live',
  'source': 'link',
};

const _task = {
  'id': 't1',
  'kind': 'task_card',
  'x': 40,
  'y': 400,
  'width': 320,
  'height': 120,
  'task_id': 'task-1',
};

const _quiz = {
  'id': 'q1',
  'kind': 'quiz_card',
  'x': 400,
  'y': 400,
  'width': 320,
  'height': 160,
  'quiz_id': 'quiz-1',
};

const _quickSave = LocalStoreSettings(
  autosaveDelay: Duration(milliseconds: 20),
);

class _Live {
  _Live({this.lineData = false});
  final bool lineData;
  var reports = 0;
  final reportQueries = <Map<String, String>>[];
  var snapshots = 0;
  final tasks = <String>[];
  var quizzes = 0;
  late final PaperHandler paper;

  late final source = ReportsEmbedSource(
    api: ReportsApiAdapter(
      client: MockClient((request) async {
        final path = request.url.path;
        if (path.endsWith('/me')) {
          return http.Response(jsonEncode({'user_uuid_id': 'owner'}), 200);
        }
        if (path.endsWith('/reports/sales')) {
          return http.Response(
            jsonEncode({
              'project': 'public',
              'report': 'sales',
              'title': 'Sales',
              'updated_at': '2026-11-24T00:00:00Z',
              'datasets': [
                for (final dataset in ['monthly', 'weekly'])
                  {
                    'dataset_id': dataset,
                    'title': dataset,
                    'can_view': true,
                    'fields': [
                      {
                        'name': 'month',
                        'type': lineData ? 'date' : 'string',
                        'role': 'dimension',
                      },
                      {'name': 'sales', 'type': 'integer', 'role': 'measure'},
                    ],
                  },
              ],
            }),
            200,
          );
        }
        if (path.contains('/datasets/')) {
          reports++;
          reportQueries.add(request.url.queryParameters);
          final dataset = path.split('/').last;
          return http.Response(
            jsonEncode({
              'dataset_id': dataset,
              'title': dataset,
              'can_view': true,
              'fields': [
                {'name': 'month', 'type': 'string', 'role': 'dimension'},
                {'name': 'sales', 'type': 'integer', 'role': 'measure'},
              ],
              'rows': [
                {'month': lineData ? '2026-12-01' : 'Jan', 'sales': 11},
                if (lineData) {'month': '2026-12-02', 'sales': 40},
              ],
              'offset': 0,
              'limit': 5000,
              'total_rows': 1,
            }),
            200,
          );
        }
        if (path.contains('/snapshots/')) snapshots++;
        return http.Response(jsonEncode({'error': 'Unavailable'}), 503);
      }),
      headersProvider: ({required mutation}) async => const {},
    ),
    hasStoredViewerSession: () async => true,
  );

  Future<TaskSummary?> loadTask(String id) async {
    tasks.add(id);
    return TaskSummary.fromJson({
      'task_id': id,
      'title': 'Water the plants',
      'status': 'open',
    });
  }

  Future<QuizSummary?> loadQuiz(String id) async {
    quizzes++;
    return QuizSummary(quizId: id, title: 'Plants quiz');
  }

  void edit(Map<String, Object?> op) =>
      paper.apply(HistoryCommand(CommandKind.card), (r, d) => r.check(d, op));
}

Future<_Live> _open(
  WidgetTester tester, {
  List<Map<String, Object?>> items = const [_report, _task, _quiz],
  int version = 1,
  bool lineData = false,
}) async {
  final live = _Live(lineData: lineData);
  await setWindow(tester, desktop);
  live.paper = PaperHandler(
    noteId: 'n1',
    document: NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': items,
    }, schema: DocumentSchema('note-original', version)),
    autosave: NoteAutosave(FileStore(), settings: _quickSave),
  );
  addTearDown(live.paper.dispose);
  await tester.pumpWidget(_screen(live, live.source));
  await _settle(tester);
  return live;
}

Widget _screen(_Live live, ReportsEmbedSource source) => host(
  Scaffold(
    body: PaperScreen(
      handler: live.paper,
      reportsSource: source,
      trustedReportsAccountId: 'owner',
      loadTaskCard: live.loadTask,
      loadQuizCard: live.loadQuiz,
    ),
  ),
);

/// Lets the mock requests finish without the 15-minute timer.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Draw Select opens Task controls without selecting or moving it',
    (tester) async {
      final live = await _open(tester, items: [_task]);
      await tester.tap(find.byKey(const Key('mode-draw')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('draw-tool-select')));
      await tester.pump();
      final before = jsonEncode(live.paper.document.toJson());
      await tester.tap(find.byKey(const Key('task-card-open')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-dialog')), findsOneWidget);
      expect(jsonEncode(live.paper.document.toJson()), before);
      expect(live.paper.selection.value.isEmpty, isTrue);
      await tester.tap(find.byKey(const Key('task-dialog-close')));
      await tester.pumpAndSettle();

      live.paper.locked = true;
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('task-card-open')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-dialog')), findsNothing);
      expect(jsonEncode(live.paper.document.toJson()), before);

      live.paper.lockEditingControls = false;
      expect(live.paper.controlsLocked, isFalse);
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('task-card-open')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('task-dialog')), findsNothing);
      expect(jsonEncode(live.paper.document.toJson()), before);
    },
  );

  testWidgets('switching Draw Select to a pen writes over a Task control', (
    tester,
  ) async {
    final live = await _open(tester, items: [_task]);
    await tester.tap(find.byKey(const Key('mode-draw')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('draw-tool-select')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('draw-tool-round')));
    await tester.pump();
    live.paper.lockEditingControls = false;
    live.paper.locked = true;
    await tester.pump();
    final start = tester.getCenter(find.byKey(const Key('task-card-open')));
    final gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(32, -24));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('task-dialog')), findsNothing);
    final items = live.paper.document.toJson()['items'] as List;
    expect(items.where((item) => item['kind'] == 'stroke'), hasLength(1));
    expect(items.singleWhere((item) => item['kind'] == 'task_card'), _task);

    live.paper.locked = false;
    await tester.tap(find.byKey(const Key('draw-tool-select')));
    live.paper.select(
      ObjectSelection([
        items.singleWhere((item) => item['kind'] == 'stroke')['id'] as String,
      ]),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('edit-points')));
    await tester.pump();
    final pointDocument = jsonEncode(live.paper.document.toJson());
    await tester.tap(
      find.byKey(const Key('task-card-open')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.byKey(const Key('task-dialog')), findsNothing);
    expect(jsonEncode(live.paper.document.toJson()), pointDocument);
  });

  testWidgets(
    'page zoom preserves report logical viewport, requests and document',
    (tester) async {
      final live = await _open(tester, items: [_report]);
      final body = find.byType(ReportsEmbedCard);
      final before = jsonEncode(live.paper.document.toJson());
      for (final z in [0.5, 1.0, 2.0, 1.0]) {
        live.paper.zoomTo(z, focal: Offset.zero);
        await tester.pump();
        final box = tester.renderObject<RenderBox>(body);
        expect(box.size, const Size(480, 320));
        final screen = MatrixUtils.transformRect(
          box.getTransformTo(null),
          Offset.zero & box.size,
        );
        expect(screen.width, closeTo(480 * z, .01));
        expect(screen.height, closeTo(320 * z, .01));
        expect(live.reports, 1);
        expect(jsonEncode(live.paper.document.toJson()), before);
      }
      live.paper.zoomTo(999);
      await tester.pump();
      expect(live.paper.view.value!.zoom, live.paper.settings.maxZoom);
      live.paper.zoomTo(.001);
      await tester.pump();
      expect(live.paper.view.value!.zoom, live.paper.settings.minZoom);
    },
  );
  testWidgets('touch pinch over report belongs to the canvas', (tester) async {
    final live = await _open(tester, items: [_report]);
    live.paper.zoomTo(1, focal: Offset.zero);
    await tester.pump();
    final box = tester.renderObject<RenderBox>(find.byType(ReportsEmbedCard));
    final center = box.localToGlobal(const Offset(240, 200));
    final a = await tester.createGesture(
      pointer: 71,
      kind: PointerDeviceKind.touch,
    );
    final b = await tester.createGesture(
      pointer: 72,
      kind: PointerDeviceKind.touch,
    );
    await a.down(center - const Offset(35, 0));
    await b.down(center + const Offset(35, 0));
    await tester.pump();
    await a.moveTo(center - const Offset(80, 0));
    await b.moveTo(center + const Offset(80, 0));
    await tester.pump();
    await a.up();
    await b.up();
    await tester.pump();
    expect(live.paper.view.value!.zoom, greaterThan(1.1));
    expect(box.size, const Size(480, 320));
  });
  testWidgets(
    'repeated mobile pinches from report and task bodies navigate only the page',
    (tester) async {
      final live = await _open(tester, items: [_report, _task], lineData: true);
      await setWindow(tester, const Size(320, 720));
      await tester.pump();
      final before = jsonEncode(live.paper.document.toJson());
      var pointer = 100;
      for (final (card, y) in [
        (find.byType(ReportsEmbedCard), 120.0),
        (find.byKey(const Key('embedded-task-card-t1')), 40.0),
      ]) {
        for (final zoom in [.3, .5]) {
          for (final outward in [true, false]) {
            live.paper.view.value = PaperView(
              zoom: zoom,
              scroll: Offset(-12 / zoom, -200 / zoom),
              size: live.paper.view.value!.size,
            );
            await tester.pump();
            final box = tester.renderObject<RenderBox>(card);
            final fromA = box.localToGlobal(Offset(outward ? 80 : 20, y));
            final fromB = box.localToGlobal(Offset(outward ? 160 : 300, y));
            final center = (fromA + fromB) / 2;
            final toA = outward
                ? fromA - const Offset(20, 0)
                : center - const Offset(5, 0);
            final toB = outward
                ? fromB + const Offset(100, 0)
                : center + const Offset(5, 0);
            final a = await tester.createGesture(
              pointer: pointer++,
              kind: PointerDeviceKind.touch,
            );
            final b = await tester.createGesture(
              pointer: pointer++,
              kind: PointerDeviceKind.touch,
            );
            expect(live.paper.navigationBlocked, isFalse);
            await a.down(fromA);
            await b.down(fromB);
            for (var step = 1; step <= 30; step++) {
              await a.moveTo(Offset.lerp(fromA, toA, step / 30)!);
              await b.moveTo(Offset.lerp(fromB, toB, step / 30)!);
              await tester.pump(const Duration(milliseconds: 10));
            }
            await a.up();
            await b.up();
            await tester.pump();
            expect(
              live.paper.view.value!.zoom,
              outward ? greaterThan(zoom * 1.2) : lessThan(zoom * .9),
              reason:
                  '$card zoom=$zoom outward=$outward from=$fromA/$fromB blocked=${live.paper.navigationBlocked}',
            );
            expect(live.paper.navigationBlocked, isFalse);
            expect(jsonEncode(live.paper.document.toJson()), before);
          }
        }
      }
    },
  );
  testWidgets(
    'expanded report has accessible bounded manual content scale independent of canvas pinch',
    (tester) async {
      final live = await _open(tester, items: [_report]);
      final document = jsonEncode(live.paper.document.toJson());
      await tester.tap(find.byKey(const Key('reports-magnify')));
      await tester.pumpAndSettle();
      final plus = find.byKey(const Key('report-content-plus'));
      final minus = find.byKey(const Key('report-content-minus'));
      expect(tester.widget<IconButton>(plus).tooltip, isNotEmpty);
      for (var i = 0; i < 8; i++) {
        await tester.tap(plus);
        await tester.pump();
      }
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '300%',
      );
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .entry(0, 0),
        3,
      );
      expect(tester.widget<IconButton>(plus).onPressed, isNull);
      for (var i = 0; i < 10; i++) {
        await tester.tap(minus);
        await tester.pump();
      }
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '50%',
      );
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .entry(0, 0),
        .5,
      );
      expect(tester.widget<IconButton>(minus).onPressed, isNull);
      await tester.tap(find.byKey(const Key('report-content-reset')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '100%',
      );
      final center = tester.getCenter(find.byType(InteractiveViewer));
      final a = await tester.createGesture(
            pointer: 81,
            kind: PointerDeviceKind.touch,
          ),
          b = await tester.createGesture(
            pointer: 82,
            kind: PointerDeviceKind.touch,
          );
      await a.down(center - const Offset(30, 0));
      await b.down(center + const Offset(30, 0));
      await tester.pump();
      await a.moveTo(center - const Offset(90, 0));
      await b.moveTo(center + const Offset(90, 0));
      await tester.pump();
      await a.up();
      await b.up();
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '100%',
      );
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .entry(0, 0),
        1,
      );
      await tester.tap(plus);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '125%',
      );
      final wideViewport = tester
          .renderObject<RenderBox>(find.byType(ReportsEmbedCard).last)
          .size;
      await setWindow(tester, const Size(320, 720));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '125%',
      );
      expect(
        tester
            .widget<InteractiveViewer>(find.byType(InteractiveViewer))
            .transformationController!
            .value
            .entry(0, 0),
        1.25,
      );
      expect(
        tester
            .renderObject<RenderBox>(find.byType(ReportsEmbedCard).last)
            .size
            .width,
        lessThan(wideViewport.width),
      );
      expect(tester.getCenter(plus).dx, lessThan(320));
      await tester.tap(plus);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '150%',
      );
      await tester.tap(find.byKey(const Key('report-content-reset')));
      await tester.pump();
      live.paper.zoomTo(2);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
        '100%',
      );
      expect(live.reports, 1);
      expect(jsonEncode(live.paper.document.toJson()), document);
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('report-content-scale')), findsNothing);
    },
  );

  testWidgets('Portuguese report controls fit and work at320dp portrait', (
    tester,
  ) async {
    final live = await _open(
      tester,
      items: [
        {..._report, 'y': 240},
      ],
    );
    final scope = AppScope.of(tester.element(find.byType(ReportsEmbedCard)));
    await scope.preferences.language('pt-BR');
    await setWindow(tester, const Size(320, 720));
    live.paper.zoomTo(.5, focal: Offset.zero);
    live.paper.scrollBy(
      -live.paper.view.value!.scroll * live.paper.view.value!.zoom,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('reports-magnify')));
    await tester.pumpAndSettle();
    expect(find.text('Relatório'), findsOneWidget);
    for (final key in [
      'report-content-minus',
      'report-content-plus',
      'report-content-reset',
      'report-content-close',
    ]) {
      final rect = tester.getRect(find.byKey(Key(key)));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
      expect(rect.height, greaterThanOrEqualTo(40));
    }
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('report-content-close')))
          .tooltip,
      'Fechar',
    );
    await tester.tap(find.byKey(const Key('report-content-plus')));
    await tester.pump();
    expect(
      tester.widget<Text>(find.byKey(const Key('report-content-scale'))).data,
      '125%',
    );
    await tester.tap(find.byKey(const Key('report-content-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('report-content-scale')), findsNothing);
  });

  testWidgets('an edit of other content makes no live data request', (
    tester,
  ) async {
    final live = await _open(tester);
    expect((live.reports, live.tasks.length, live.quizzes), (1, 1, 1));
    expect(find.text('Water the plants'), findsOneWidget);

    // Type a text block, move and resize the cards.
    live.edit({
      'op': 'add',
      'item': {
        'id': 'text-1',
        'kind': 'text',
        'x': 600,
        'y': 40,
        'width': 200,
        'height': 40,
        'spans': [
          {'text': 'Light'},
        ],
      },
    });
    await _settle(tester);
    live.edit({
      'op': 'update',
      'id': 'text-1',
      'changes': {
        'spans': [
          {'text': 'Light and water'},
        ],
      },
    });
    await _settle(tester);
    live.edit({
      'op': 'update',
      'id': 'r1',
      'changes': {'x': 48, 'y': 48},
    });
    await _settle(tester);
    live.edit({
      'op': 'update',
      'id': 't1',
      'changes': {'width': 360},
    });
    await _settle(tester);

    expect((live.reports, live.tasks.length, live.quizzes), (1, 1, 1));
    expect(find.text('Water the plants'), findsOneWidget);
  });

  testWidgets(
    'filtered live definition survives edits, refresh and the cadence',
    (tester) async {
      final live = await _open(
        tester,
        version: 3,
        items: [
          {
            ..._report,
            'period_field': 'day',
            'period_from': '2026-12-01',
            'period_to': '2026-12-10',
          },
          _task,
        ],
      );
      expect(live.reports, 1);
      live.edit({
        'op': 'update',
        'id': 'r1',
        'changes': {'x': 55},
      });
      await _settle(tester);
      expect(live.reports, 1);
      live.edit({
        'op': 'update',
        'id': 'r1',
        'changes': {'period_to': '2026-12-09'},
      });
      await _settle(tester);
      expect((live.reports, live.tasks.length), (2, 1));
      await tester.tap(find.byKey(const Key('reports-refresh')));
      await _settle(tester);
      expect(live.reports, 3);
      await tester.pump(const Duration(minutes: 15));
      await _settle(tester);
      expect(live.reports, 4);
      expect(live.reportQueries.first['f.day.to'], '2026-12-10');
      for (final query in live.reportQueries.skip(1)) {
        expect(query['f.day.from'], '2026-12-01');
        expect(query['f.day.to'], '2026-12-09');
      }
    },
  );

  testWidgets('a changed source loads only that card', (tester) async {
    final live = await _open(tester);
    live.edit({
      'op': 'update',
      'id': 't1',
      'changes': {'task_id': 'task-2'},
    });
    await _settle(tester);
    expect(live.tasks, ['task-1', 'task-2']);
    expect((live.reports, live.quizzes), (1, 1));
  });

  testWidgets('a changed Reports card or a new Reports source loads again', (
    tester,
  ) async {
    final live = await _open(tester);
    live.edit({
      'op': 'update',
      'id': 'r1',
      'changes': {'dataset_id': 'weekly'},
    });
    await _settle(tester);
    expect((live.reports, live.tasks.length, live.quizzes), (2, 1, 1));

    // Another account or Reports connection: every card loads again.
    final other = _Live();
    await tester.pumpWidget(_screen(live, other.source));
    await _settle(tester);
    expect((other.reports, live.tasks.length, live.quizzes), (1, 2, 2));
  });

  testWidgets('about every 15 minutes the live cards load again; a '
      'snapshot keeps its data', (tester) async {
    final live = await _open(
      tester,
      items: [
        _report,
        _task,
        _quiz,
        {
          ..._report,
          'id': 'r2',
          'y': 600,
          'mode': 'snapshot',
          'snapshot_id': 'snap-1',
          'captured_at': 1764547200,
        },
      ],
    );
    final snapshots = live.snapshots;
    expect((live.reports, live.tasks.length, live.quizzes), (1, 1, 1));
    await tester.pump(const Duration(minutes: 14));
    await _settle(tester);
    expect((live.reports, live.tasks.length, live.quizzes), (1, 1, 1));
    await tester.pump(const Duration(minutes: 1));
    await _settle(tester);
    expect((live.reports, live.tasks.length, live.quizzes), (2, 2, 2));
    expect(live.snapshots, snapshots);
    // The cards keep their data on the page while they load.
    expect(find.text('Water the plants'), findsOneWidget);
    expect(find.text('Plants quiz'), findsOneWidget);
  });

  testWidgets('Refresh loads the Reports card now and shows the update '
      'time', (tester) async {
    final live = await _open(tester, items: [_report]);
    final header = find.textContaining(RegExp(r'^Live · Updated \d\d:\d\d$'));
    expect(header, findsOneWidget);
    await tester.tap(find.byKey(const Key('reports-refresh')));
    await _settle(tester);
    expect(live.reports, 2);
    expect(header, findsOneWidget);
  });

  testWidgets('an edit or a scroll keeps the built chart; new data '
      'builds it again (annotations#79)', (tester) async {
    final live = await _open(tester, items: [_report]);
    final chart = find.byKey(const Key('reports-chart-body'));
    final built = tester.widget(chart);
    live.edit({
      'op': 'add',
      'item': {
        'id': 'text-1',
        'kind': 'text',
        'x': 600,
        'y': 40,
        'width': 200,
        'height': 40,
        'spans': [
          {'text': 'Light'},
        ],
      },
    });
    live.paper.scrollBy(const Offset(0, 40));
    await _settle(tester);
    expect(identical(tester.widget(chart), built), isTrue);

    await tester.tap(find.byKey(const Key('reports-refresh')));
    await _settle(tester);
    expect(live.reports, 2);
    expect(identical(tester.widget(chart), built), isFalse);
  });

  testWidgets('a failed quiz refresh keeps the quiz on the card', (
    tester,
  ) async {
    var fail = false;
    var loads = 0;
    final live = _Live();
    await setWindow(tester, desktop);
    live.paper = PaperHandler(
      noteId: 'n1',
      document: NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items': [_quiz],
      }, schema: DocumentSchema('note-original', 1)),
      autosave: NoteAutosave(FileStore(), settings: _quickSave),
    );
    addTearDown(live.paper.dispose);
    await tester.pumpWidget(
      host(
        Scaffold(
          body: PaperScreen(
            handler: live.paper,
            loadQuizCard: (id) async {
              loads++;
              if (fail) throw StateError('offline');
              return QuizSummary(quizId: id, title: 'Plants quiz');
            },
          ),
        ),
      ),
    );
    await _settle(tester);
    fail = true;
    await tester.pump(NoteEmbeddedCardsLayer.refreshEvery);
    await _settle(tester);
    expect(loads, 2);
    expect(find.text('Plants quiz'), findsOneWidget);
    expect(find.text('Quiz details unavailable'), findsNothing);
  });
}
