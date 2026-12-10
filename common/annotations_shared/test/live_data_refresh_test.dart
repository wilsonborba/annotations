import 'dart:convert';

import 'package:annotations_shared/core/local_store_settings.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_history.dart';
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
                      {'name': 'month', 'type': 'string', 'role': 'dimension'},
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
                {'month': 'Jan', 'sales': 11},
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
}) async {
  final live = _Live();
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
