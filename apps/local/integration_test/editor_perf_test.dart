// Editor performance on the installed app (annotations#79).
//
// Run with real frames on Linux, in profile mode:
//   cd apps/local
//   flutter drive --profile -d linux \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/editor_perf_test.dart
// The frame summaries go to build/integration_response_data.json.
//
// The Reports, task and quiz data are fakes with the Reports API shapes, so
// the numbers measure the app (loading, parsing, charts, frames), not the
// network.

import 'dart:convert';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_history.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/quiz_card_service.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Rows of each fake dataset: two small charts and one large table.
const _rows = {'by_project': 12, 'by_month': 24, 'events': 2000};

final class _Store implements LocalNoteStore {
  @override
  Future<LocalNote> save(LocalNoteDraft draft) async => LocalNote(
    id: draft.id,
    schema: draft.schema,
    document: draft.document,
    title: draft.title,
    revision: 1,
    createdAt: DateTime(2026),
    updatedAt: DateTime(2026),
    syncState: LocalSyncState.local,
    accountId: null,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Requests {
  var reports = 0;
  var tasks = 0;
  var quizzes = 0;
  Map<String, int> toJson() => {
    'reports': reports,
    'tasks': tasks,
    'quizzes': quizzes,
  };
}

Map<String, Object?> _dataset(String id) => {
  'dataset_id': id,
  'title': id,
  'can_view': true,
  'fields': [
    {'name': 'label', 'type': 'string', 'role': 'dimension'},
    {'name': 'value', 'type': 'integer', 'role': 'measure'},
  ],
};

ReportsEmbedSource _source(_Requests requests) => ReportsEmbedSource(
  api: ReportsApiAdapter(
    client: MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/me')) {
        return http.Response(jsonEncode({'user_uuid_id': 'owner'}), 200);
      }
      if (path.endsWith('/reports/delivery')) {
        return http.Response(
          jsonEncode({
            'project': 'demo',
            'report': 'delivery',
            'title': 'Delivery',
            'updated_at': '2026-12-01T00:00:00Z',
            'datasets': [for (final id in _rows.keys) _dataset(id)],
          }),
          200,
        );
      }
      if (path.contains('/datasets/')) {
        requests.reports++;
        final id = path.split('/').last;
        final rows = _rows[id] ?? 0;
        return http.Response(
          jsonEncode({
            ..._dataset(id),
            'rows': [
              for (var i = 0; i < rows; i++)
                {'label': 'Item ${i + 1}', 'value': (i * 37) % 500 + 10},
            ],
            'offset': 0,
            'limit': 5000,
            'total_rows': rows,
          }),
          200,
        );
      }
      return http.Response(jsonEncode({'error': 'Unavailable'}), 503);
    }),
    headersProvider: ({required mutation}) async => const {},
  ),
  hasStoredViewerSession: () async => true,
);

Map<String, Object?> _report(String id, String dataset, double y) => {
  'id': id,
  'kind': 'reports_embed',
  'x': 40,
  'y': y,
  'width': 560,
  'height': 360,
  'report_id': 'delivery',
  'project_slug': 'demo',
  'report_slug': 'delivery',
  'dataset_id': dataset,
  'mode': 'live',
  'source': 'link',
};

NoteDocument _note() => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': [
    _report('r1', 'by_project', 40),
    _report('r2', 'by_month', 440),
    {
      'id': 't1',
      'kind': 'task_card',
      'x': 640,
      'y': 40,
      'width': 320,
      'height': 120,
      'task_id': 'task-1',
    },
    {
      'id': 'q1',
      'kind': 'quiz_card',
      'x': 640,
      'y': 200,
      'width': 320,
      'height': 160,
      'quiz_id': 'quiz-1',
    },
    {
      'id': 'text-1',
      'kind': 'text',
      'x': 640,
      'y': 440,
      'width': 320,
      'height': 40,
      'spans': [
        {'text': 'Notes'},
      ],
    },
  ],
}, schema: DocumentSchema('note-original', 1));

/// Lets real time pass while frames run.
Future<void> _wait(WidgetTester tester, Duration time) async {
  final end = DateTime.now().add(time);
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 16));
    await Future<void>.delayed(const Duration(milliseconds: 16));
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('editor with live cards: open, type, add a large chart', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final requests = _Requests();
    final paper = PaperHandler(
      noteId: 'perf',
      document: _note(),
      autosave: NoteAutosave(_Store()),
    );
    addTearDown(paper.dispose);
    final counts = <String, Object>{};

    await binding.watchPerformance(() async {
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: AnnotationsService(
            api: ApiAdapter(
              client: MockClient((_) async => http.Response('{}', 404)),
            ),
          ),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            home: Scaffold(
              body: PaperScreen(
                handler: paper,
                reportsSource: _source(requests),
                trustedReportsAccountId: 'owner',
                loadTaskCard: (id) async {
                  requests.tasks++;
                  return TaskSummary.fromJson({
                    'task_id': id,
                    'title': 'Water the plants',
                    'status': 'open',
                  });
                },
                loadQuizCard: (id) async {
                  requests.quizzes++;
                  return QuizSummary(quizId: id, title: 'Plants quiz');
                },
              ),
            ),
          ),
        ),
      );
      await _wait(tester, const Duration(seconds: 3));
    }, reportKey: 'open');
    counts['open'] = requests.toJson();

    // 40 characters, about 8 a second.
    final before = requests.toJson();
    await binding.watchPerformance(() async {
      var text = 'Notes ';
      for (var i = 0; i < 40; i++) {
        text += 'abcdefghij'[i % 10];
        paper.apply(
          HistoryCommand(CommandKind.card),
          (rules, d) => rules.check(d, {
            'op': 'update',
            'id': 'text-1',
            'changes': {
              'spans': [
                {'text': text},
              ],
            },
          }),
        );
        await _wait(tester, const Duration(milliseconds: 120));
      }
      await _wait(tester, const Duration(seconds: 1));
    }, reportKey: 'typing');
    counts['typing'] = {
      for (final e in requests.toJson().entries)
        e.key: e.value - before[e.key]!,
    };

    await binding.watchPerformance(() async {
      paper.apply(
        HistoryCommand(CommandKind.card),
        (rules, d) =>
            rules.check(d, {'op': 'add', 'item': _report('r3', 'events', 840)}),
      );
      await _wait(tester, const Duration(seconds: 4));
    }, reportKey: 'add_large_chart');

    // The same typing with the large chart on the page.
    await binding.watchPerformance(() async {
      var text = 'More ';
      for (var i = 0; i < 20; i++) {
        text += 'abcdefghij'[i % 10];
        paper.apply(
          HistoryCommand(CommandKind.card),
          (rules, d) => rules.check(d, {
            'op': 'update',
            'id': 'text-1',
            'changes': {
              'spans': [
                {'text': text},
              ],
            },
          }),
        );
        await _wait(tester, const Duration(milliseconds: 120));
      }
      await _wait(tester, const Duration(seconds: 1));
    }, reportKey: 'typing_with_large_chart');

    await binding.watchPerformance(() async {
      for (var i = 0; i < 30; i++) {
        paper.scrollBy(Offset(0, i < 15 ? 24 : -24));
        await _wait(tester, const Duration(milliseconds: 33));
      }
      await _wait(tester, const Duration(milliseconds: 500));
    }, reportKey: 'scroll_with_large_chart');

    binding.reportData!['requests'] = counts;
  });
}
