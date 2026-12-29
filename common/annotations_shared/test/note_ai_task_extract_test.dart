import 'dart:convert';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_text_selection.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/task_card_service.dart';
import 'package:annotations_shared/presentation/frontend/components/ai_task_extract_dialog.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fixtures.dart';

void main() {
  group('note_text_selection helpers', () {
    test('extracts explicit selection over current line', () {
      const text = 'Buy groceries\nCall dentist\nPay bills\n';
      final result = extractQuillSelectionOrLine(
        text,
        const TextSelection(baseOffset: 14, extentOffset: 26),
      );
      expect(result, 'Call dentist');
    });

    test('extracts current line when cursor is collapsed', () {
      const text = 'First line\nReview contract tomorrow\nThird line\n';
      final result = extractQuillSelectionOrLine(
        text,
        const TextSelection.collapsed(offset: 18),
      );
      expect(result, 'Review contract tomorrow');
    });

    test('falls back to whole text only when fallbackToAll is true', () {
      const text = 'Task A\n\nTask B\n';
      expect(
        extractQuillSelectionOrLine(
          text,
          const TextSelection.collapsed(offset: 7),
        ),
        isNull,
      );
      expect(
        extractQuillSelectionOrLine(
          text,
          const TextSelection.collapsed(offset: 7),
          fallbackToAll: true,
        ),
        'Task A\n\nTask B',
      );
    });

    test('extracts plain text from single, multiple, and grouped text cards', () {
      final doc = NoteDocument.fromJson(
        {
          'page': {
            'width': 800,
            'height': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 't1',
              'kind': 'text',
              'x': 20,
              'y': 20,
              'width': 300,
              'height': 80,
              'spans': [
                {'text': 'Ship Monterey DMG'},
              ],
            },
            {
              'id': 't2',
              'kind': 'text',
              'x': 20,
              'y': 120,
              'width': 300,
              'height': 80,
              'spans': [
                {'text': 'Verify '},
                {'text': 'AI drafts', 'bold': true},
              ],
            },
            {
              'id': 'g1',
              'kind': 'group',
              'members': ['t1', 't2'],
            },
          ],
        },
        schema: DocumentSchema('note-original', 2),
      );

      expect(extractSelectedTextCards(doc, const ['t1']), 'Ship Monterey DMG');
      expect(
        extractSelectedTextCards(doc, const ['g1']),
        'Ship Monterey DMG\n\nVerify AI drafts',
      );
      expect(extractSelectedTextCards(doc, const ['missing']), isNull);
    });
  });

  testWidgets('AiTaskExtractDialog extracts, selects subset, and applies draft', (
    tester,
  ) async {
    String? extractedNoteId;
    List<dynamic>? appliedIndices;
    final mock = MockClient((req) async {
      if (req.url.path == '/tasks/ai-extract' && req.method == 'POST') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        extractedNoteId = body['source_note_id'] as String?;
        return http.Response(
          jsonEncode({
            'message': {'code': 'draft_created', 'text': 'OK'},
            'data': {
              'draft': {
                'id': 'draft-42',
                'draft_kind': 'simple_tasks',
                'status': 'pending_review',
                'source_excerpt': body['selection_text'],
                'items': [
                  {'title': 'Buy milk', 'suggested_start_date': '2026-12-29'},
                  {'title': 'Review contract'},
                ],
              },
            },
          }),
          201,
          headers: const {'content-type': 'application/json'},
        );
      }
      if (req.url.path == '/tasks/drafts/draft-42/apply' &&
          req.method == 'POST') {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        appliedIndices = body['selected_indices'] as List<dynamic>?;
        return http.Response(
          jsonEncode({
            'message': {'code': 'draft_applied', 'text': 'OK'},
            'data': {
              'draft': {
                'id': 'draft-42',
                'draft_kind': 'simple_tasks',
                'status': 'applied',
                'items': [
                  {'title': 'Buy milk'},
                ],
              },
              'created_task_ids': ['task-1'],
            },
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });

    final service = TaskCardService(
      ApiAdapter(client: mock, base: 'https://api.asodya.com'),
    );
    final prefs = Preferences();

    await tester.pumpWidget(
      AppScope(
        preferences: prefs,
        service: fixtureService(),
        child: MaterialApp(
          theme: appTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showAiTaskExtractDialog(
                  context,
                  service: service,
                  initialText: 'Buy milk tomorrow and review contract',
                  sourceNoteId: 'note-abc',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(extractedNoteId, 'note-abc');
    expect(find.text('Buy milk'), findsOneWidget);
    expect(find.text('Review contract'), findsOneWidget);

    // Uncheck second item and apply only the first.
    await tester.tap(find.byKey(const Key('note-ai-task-item-1')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('note-ai-task-apply')));
    await tester.pumpAndSettle();

    expect(appliedIndices, [0]);
  });

  testWidgets(
    'AiTaskExtractDialog streams live Cortex step progress via SSE',
    (tester) async {
      final stages = <String>[];
      final sseBody = [
        'event: progress\ndata: {"stage":"loading_catalog","label":"Loading existing workspaces...","elapsed_ms":5}\n\n',
        'event: progress\ndata: {"stage":"safety_check","label":"Checking request safety...","elapsed_ms":10}\n\n',
        'event: progress\ndata: {"stage":"model_load","label":"Loading AI model...","elapsed_ms":120}\n\n',
        'event: progress\ndata: {"stage":"extracting","label":"Extracting tasks...","chars":64,"elapsed_ms":450}\n\n',
        'event: progress\ndata: {"stage":"validating","label":"Validating...","elapsed_ms":550}\n\n',
        'event: progress\ndata: {"stage":"linking_catalog","label":"Matching tasks to existing lists...","elapsed_ms":650}\n\n',
        'event: progress\ndata: {"stage":"saving_draft","label":"Saving draft...","elapsed_ms":700}\n\n',
        'event: draft\ndata: ${jsonEncode({
          'message': {'code': 'draft_created', 'text': 'Created'},
          'data': {
            'draft': {
              'id': 'draft-sse-1',
              'draft_kind': 'simple_tasks',
              'status': 'pending_review',
              'items': [
                {
                  'title': 'Verify SSE progress card',
                  'subtasks': [
                    {'title': 'Step 1'},
                    {'title': 'Step 2'},
                  ],
                  'link_reason': 'Auto-matched list Monthly Bills',
                },
              ],
            },
          },
        })}\n\n',
      ].join();

      final mock = MockClient.streaming((request, bodyStream) async {
        if (request.url.path == '/tasks/ai-extract/stream' &&
            request.method == 'POST') {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable([utf8.encode(sseBody)]),
            200,
            headers: const {'content-type': 'text/event-stream'},
          );
        }
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('{}')),
          404,
        );
      });

      final service = TaskCardService(
        ApiAdapter(client: mock, base: 'https://api.asodya.com'),
      );
      final draft = await service.extractAiTaskDraftStream(
        selectionText: 'Verify SSE progress card',
        onProgress: (p) => stages.add(p.stage),
      );
      expect(stages, [
        'loading_catalog',
        'safety_check',
        'model_load',
        'extracting',
        'validating',
        'linking_catalog',
        'saving_draft',
      ]);
      expect(draft.draftId, 'draft-sse-1');
      expect(draft.items.single.title, 'Verify SSE progress card');
      expect(draft.items.single.subtaskCount, 2);
      expect(draft.items.single.linkReason, 'Auto-matched list Monthly Bills');
    },
  );
}
