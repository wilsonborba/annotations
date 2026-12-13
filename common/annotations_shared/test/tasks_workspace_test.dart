import 'dart:convert';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/task_card_picker.dart';
import 'package:annotations_shared/presentation/frontend/components/task_dialog.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/tasks_workspace_page.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'paper_canvas_test.dart' show host, setWindow;

class _FakeTaskBackend {
  final List<Map<String, dynamic>> items = [];
  final List<Uri> requests = [];
  int nextId = 100;

  TaskCardService buildService() {
    final client = MockClient((request) async {
      requests.add(request.url);
      final path = request.url.path;
      if (request.method == 'GET' && path.endsWith('/me/tasks')) {
        final query = (request.url.queryParameters['q'] ?? '')
            .trim()
            .toLowerCase();
        final status = request.url.queryParameters['status'];
        final limit =
            int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 50;
        final cursor = int.tryParse(
          request.url.queryParameters['cursor'] ?? '',
        );
        var filtered = items.where((item) {
          if (status != null && item['status'] != status) return false;
          if (query.isNotEmpty) {
            final title = '${item['title'] ?? ''}'.toLowerCase();
            final desc = '${item['description'] ?? ''}'.toLowerCase();
            if (!title.contains(query) && !desc.contains(query)) return false;
          }
          return true;
        }).toList();
        final start = cursor ?? 0;
        final slice = filtered.skip(start).take(limit).toList();
        final nextOffset = start + slice.length;
        final hasMore = nextOffset < filtered.length;
        return http.Response(
          jsonEncode({
            'items': slice,
            'has_more': hasMore,
            if (hasMore) 'next_cursor': '$nextOffset',
          }),
          200,
        );
      }
      if (request.method == 'POST' && path.endsWith('/me/tasks')) {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final id = 'task-${nextId++}';
        final created = <String, dynamic>{
          'task_id': id,
          'title': body['title'],
          'description': body['description'],
          'due_at': body['due_at'],
          'status': body['status'] ?? 'open',
          'completed': body['status'] == 'completed',
          'created_at': '2026-12-13T10:00:00Z',
          'updated_at': '2026-12-13T10:00:00Z',
        };
        items.insert(0, created);
        return http.Response(jsonEncode(created), 201);
      }
      if (request.method == 'PATCH' && path.contains('/me/tasks/')) {
        final id = Uri.decodeComponent(path.split('/me/tasks/').last);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final index = items.indexWhere((e) => e['task_id'] == id);
        if (index < 0) return http.Response('{"error":"not_found"}', 404);
        final updated = Map<String, dynamic>.from(items[index]);
        body.forEach((key, value) {
          updated[key] = value;
        });
        updated['completed'] = updated['status'] == 'completed';
        updated['updated_at'] = '2026-12-13T11:00:00Z';
        items[index] = updated;
        return http.Response(jsonEncode(updated), 200);
      }
      if (request.method == 'DELETE' && path.contains('/me/tasks/')) {
        final id = Uri.decodeComponent(path.split('/me/tasks/').last);
        items.removeWhere((e) => e['task_id'] == id);
        return http.Response('', 204);
      }
      return http.Response('{}', 404);
    });
    return TaskCardService(
      ApiAdapter(
        base: 'https://api.asodya.com/apps/annotations/v1',
        client: client,
      ),
    );
  }
}

void main() {
  setUpAll(loadAppFonts);

  test('TaskStatus parsing and legacy TaskSummary compatibility', () {
    expect(TaskStatus.fromApi('open'), TaskStatus.open);
    expect(TaskStatus.fromApi('in_progress'), TaskStatus.inProgress);
    expect(TaskStatus.fromApi('completed'), TaskStatus.completed);
    expect(TaskStatus.fromApi('cancelled'), TaskStatus.cancelled);
    expect(TaskStatus.fromApi('canceled'), TaskStatus.cancelled);
    expect(TaskStatus.fromApi(null), TaskStatus.open);
    expect(TaskStatus.inProgress.apiValue, 'in_progress');

    const legacyOpen = TaskSummary(
      taskId: 't-1',
      title: 'Legacy open',
      completed: false,
    );
    expect(legacyOpen.status, TaskStatus.open);
    expect(legacyOpen.completed, isFalse);

    const legacyDone = TaskSummary(
      taskId: 't-2',
      title: 'Legacy done',
      completed: true,
    );
    expect(legacyDone.status, TaskStatus.completed);
    expect(legacyDone.completed, isTrue);

    final parsed = TaskSummary.fromJson({
      'task_id': 't-3',
      'title': 'Review',
      'status': 'in_progress',
      'created_at': '2026-12-13T01:00:00Z',
      'updated_at': '2026-12-13T02:00:00Z',
    });
    expect(parsed.status, TaskStatus.inProgress);
    expect(parsed.completed, isFalse);
    expect(parsed.createdAt, '2026-12-13T01:00:00Z');
  });

  test('TaskCardService queries, updates status, and deletes tasks', () async {
    final backend = _FakeTaskBackend()
      ..items.addAll([
        for (var i = 1; i <= 25; i++)
          {
            'task_id': 'task-$i',
            'title': 'Task $i',
            'description': i.isEven ? 'physics review' : 'history notes',
            'status': i % 4 == 0
                ? 'cancelled'
                : i % 3 == 0
                ? 'completed'
                : i % 2 == 0
                ? 'in_progress'
                : 'open',
            'completed': i % 3 == 0 && i % 4 != 0,
          },
      ]);
    final service = backend.buildService();

    final page1 = await service.listOwnTaskPage(
      limit: 10,
      query: 'physics',
      status: TaskStatus.inProgress,
    );
    expect(page1.items.every((e) => e.status == TaskStatus.inProgress), isTrue);
    expect(backend.requests.last.queryParameters['limit'], '10');
    expect(backend.requests.last.queryParameters['q'], 'physics');
    expect(backend.requests.last.queryParameters['status'], 'in_progress');

    final created = await service.createTask(
      title: 'Ship sprint',
      status: TaskStatus.inProgress,
      isInstant: false,
    );
    expect(created.status, TaskStatus.inProgress);

    final updated = await service.updateTask(created.taskId, {
      'status': 'cancelled',
    });
    expect(updated.status, TaskStatus.cancelled);

    await service.deleteTask(created.taskId);
    expect(backend.items.where((e) => e['task_id'] == created.taskId), isEmpty);
  });

  testWidgets('TaskDialog selects all 4 statuses and confirms delete', (
    tester,
  ) async {
    TaskSummary? saved;
    var deleted = false;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              saved = await showTaskDialog(
                context,
                task: const TaskSummary(
                  taskId: 't-1',
                  title: 'Lab sheet',
                  status: TaskStatus.open,
                ),
                update: (id, patch) async => TaskSummary(
                  taskId: id,
                  title: '${patch['title'] ?? 'Lab sheet'}',
                  status: TaskStatus.fromApi('${patch['status'] ?? 'open'}'),
                ),
                onDelete: () async {
                  deleted = true;
                },
              );
            },
            child: const Text('Open dialog'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('task-dialog-edit')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('task-dialog-status-in_progress')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('task-dialog-status-cancelled')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('task-dialog-status-in_progress')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('task-dialog-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('task-dialog-close')));
    await tester.pumpAndSettle();
    expect(saved?.status, TaskStatus.inProgress);
    expect(deleted, isFalse);

    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('task-dialog-delete')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('task-dialog-delete-confirm-dialog')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('task-dialog-delete-confirm')));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
  });

  testWidgets('TaskCardPicker offers Open full tasks screen bridge', (
    tester,
  ) async {
    var openedFull = false;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showTaskCardPicker(
              context,
              tasks: const [],
              onOpenFullScreen: () async {
                openedFull = true;
                return null;
              },
            ),
            child: const Text('Open picker'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('task-picker-open-full')), findsOneWidget);
    await tester.tap(find.byKey(const Key('task-picker-open-full')));
    await tester.pumpAndSettle();
    expect(openedFull, isTrue);
  });

  testWidgets(
    'TasksWorkspacePage desktop supports filtering, pagination, create, edit, and delete',
    (tester) async {
      await setWindow(tester, const Size(1280, 820));
      final backend = _FakeTaskBackend();
      for (var i = 1; i <= 25; i++) {
        backend.items.add({
          'task_id': 'task-$i',
          'title': 'Sprint item $i',
          'description': i == 1 ? 'Alpha match' : 'Notes body $i',
          'status': i % 4 == 0
              ? 'cancelled'
              : i % 3 == 0
              ? 'completed'
              : i % 2 == 0
              ? 'in_progress'
              : 'open',
          'completed': i % 3 == 0 && i % 4 != 0,
        });
      }
      final service = backend.buildService();

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            home: TasksWorkspacePage(service: service),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tasks-workspace-page')), findsOneWidget);
      expect(find.byKey(const Key('tasks-inspector-pane')), findsOneWidget);
      expect(find.byKey(const Key('tasks-row-task-1')), findsOneWidget);
      expect(find.byKey(const Key('tasks-row-task-21')), findsNothing);
      expect(find.text('Page 1'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tasks-page-next')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-row-task-21')), findsOneWidget);
      expect(find.text('Page 2'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tasks-page-prev')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-row-task-1')), findsOneWidget);
      expect(find.text('Page 1'), findsOneWidget);

      // Filter by status chip and search query.
      await tester.tap(find.byKey(const Key('tasks-filter-open')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('tasks-search-input')),
        'Alpha',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-row-task-1')), findsOneWidget);
      expect(find.byKey(const Key('tasks-row-task-5')), findsNothing);

      // Missing query shows empty state and clears cleanly.
      await tester.enterText(
        find.byKey(const Key('tasks-search-input')),
        'zz-no-match',
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-empty-state')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tasks-clear-filters')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-row-task-1')), findsOneWidget);

      // Create new task with In progress status.
      await tester.tap(find.byKey(const Key('tasks-new-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('tasks-editor-title')),
        'Created workspace task',
      );
      await tester.tap(
        find.byKey(const Key('tasks-editor-status-in_progress')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tasks-editor-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Created workspace task'), findsWidgets);

      // Delete the newly created task with confirmation.
      await tester.tap(find.byKey(const Key('tasks-editor-delete')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('tasks-delete-confirm-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('tasks-delete-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('Created workspace task'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TasksWorkspacePage mobile dark picker opens bottom sheet and returns task',
    (tester) async {
      await setWindow(tester, const Size(390, 844));
      final backend = _FakeTaskBackend()
        ..items.add({
          'task_id': 'task-pick-1',
          'title': 'Mobile lab task',
          'description': 'Attach me',
          'status': 'open',
          'completed': false,
        });
      final service = backend.buildService();
      TaskSummary? picked;

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.dark),
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  picked = await showTasksWorkspaceScreen(
                    context,
                    service: service,
                  );
                },
                child: const Text('Launch picker'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Launch picker'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tasks-row-task-pick-1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tasks-row-task-pick-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tasks-mobile-editor')), findsOneWidget);
      expect(find.byKey(const Key('tasks-editor-add-to-note')), findsOneWidget);
      await tester.tap(find.byKey(const Key('tasks-editor-add-to-note')));
      await tester.pumpAndSettle();

      expect(picked?.taskId, 'task-pick-1');
      expect(tester.takeException(), isNull);
    },
  );
}
