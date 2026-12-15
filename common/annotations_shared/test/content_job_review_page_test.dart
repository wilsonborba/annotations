import 'dart:async';
import 'dart:convert';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/services/content_job_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/content_job_review_page.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fixtures.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';

void main() {
  testWidgets(
    'owner change removes only its question route and preserves a newer page',
    (tester) async {
      final revision = ValueNotifier(1);
      addTearDown(revision.dispose);
      final service = ContentJobService(
        api: ApiAdapter(
          client: MockClient((_) async => http.Response('{}', 200)),
        ),
        persistence: InMemoryContentJobPersistence(),
      );
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ContentJobReviewPage(
                        noteId: 'note',
                        service: service,
                        isOwnerScopeCurrent: () => revision.value == 1,
                        ownerScopeRevision: revision,
                        expectedOwnerScopeRevision: 1,
                        insertText: (_, _) async => false,
                      ),
                    ),
                  ),
                  child: const Text('Owner home'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Owner home'));
      await tester.pumpAndSettle();
      final navigator = Navigator.of(
        tester.element(find.byType(ContentJobReviewPage)),
      );
      final newer = navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Newer page')),
        ),
      );
      await tester.pumpAndSettle();
      revision.value = 2;
      await tester.pumpAndSettle();
      expect(find.text('Newer page'), findsOneWidget);
      expect(
        find.byType(ContentJobReviewPage, skipOffstage: false),
        findsNothing,
      );
      navigator.pop();
      await newer;
      await tester.pumpAndSettle();
      expect(find.text('Owner home'), findsOneWidget);
    },
  );

  testWidgets('short Ask label keeps the full accessible action name', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(Brightness.light),
        home: Scaffold(
          body: AppButton(
            label: 'Ask',
            accessibilityLabel: 'Ask Cortex about this note',
            onPressed: () {},
          ),
        ),
      ),
    );
    expect(find.text('Ask'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('Ask')).semanticsLabel,
      'Ask Cortex about this note',
    );
  });

  for (final locale in ['en', 'pt-BR']) {
    testWidgets(
      'narrow $locale note question keeps consent, send and answer distinct',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        var snapshots = 0, requests = 0;
        final resourceName = locale == 'en'
            ? 'Chosen resource.txt'
            : 'Measurements.csv';
        final resourceMime = locale == 'en' ? 'text/plain' : 'text/csv';
        final resourceBytes = utf8.encode('Synthetic selected resource');
        final client = MockClient((request) async {
          requests++;
          if (request.method == 'DELETE' &&
              request.url.path.endsWith('/inputs')) {
            return http.Response(
              jsonEncode({
                'job_id': 'question-job',
                'draft_preserved': true,
                'original_assets_preserved': true,
                'deleted_input_copies': 2,
                'protected_originals_or_shared_inputs': 0,
              }),
              200,
            );
          }
          if (request.url.path == '/me/files') {
            final body = jsonDecode(request.body) as Map;
            expect(body['purpose'], 'content_job');
            expect(body['temporary'], isTrue);
            if (body['filename'] == resourceName) {
              expect(body['content_type'], resourceMime);
              return http.Response('{"file_id":"resource-file"}', 201);
            }
            expect(body['content_type'], 'application/pdf');
            return http.Response('{"file_id":"snapshot-file"}', 201);
          }
          if (request.method == 'PUT') return http.Response('{}', 200);
          if (request.url.path == '/me/content_jobs') {
            final body = jsonDecode(request.body) as Map;
            expect(body['text'], contains('What is the value?'));
            expect(body['file_ids'], ['snapshot-file', 'resource-file']);
            return http.Response(
              '{"job_id":"question-job","status":"queued"}',
              201,
            );
          }
          if (request.url.path.endsWith('/events')) {
            return http.Response(
              'id: 2\nevent: completed\ndata: {"status":"completed"}\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          return http.Response(
            '{"job_id":"question-job","status":"completed","event_cursor":2,"draft":{"format":"markdown","text":"The value is 42."}}',
            200,
          );
        });
        final service = ContentJobService(
          api: ApiAdapter(client: client, base: 'https://api.test'),
          persistence: InMemoryContentJobPersistence(),
          enabled: true,
          sessionProvider: () async => TranscriptionSession(
            accountId: 'owner-a',
            readHeaders: const {},
            mutationHeaders: const {},
            isCurrent: () => true,
          ),
        );
        final owner = ValueNotifier(1);
        await tester.pumpWidget(
          AppScope(
            preferences: Preferences()..locale = locale,
            service: fixtureService(),
            child: MaterialApp(
              home: ContentJobReviewPage(
                noteId: 'private-local-note',
                service: service,
                isOwnerScopeCurrent: () => true,
                ownerScopeRevision: owner,
                expectedOwnerScopeRevision: 1,
                pickFiles: () async => [XFile(resourceName)],
                fileLengthForTesting: (_) async => resourceBytes.length,
                readFileForTesting: (_) async => resourceBytes,
                noteContext: const {
                  'title': 'Private local note',
                  'local_revision': 3,
                  'representation': 'Original',
                },
                prepareNoteSnapshot: () async {
                  snapshots++;
                  return const ContentJobSelectedFile(
                    filename: 'Note revision3.pdf',
                    contentType: 'application/pdf',
                    bytes: [37, 80, 68, 70],
                  );
                },
                insertText: (_, _) async => false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(requests, 0);
        expect(snapshots, 0);
        await tester.tap(
          find.text(locale == 'en' ? 'Context & sources' : 'Contexto e fontes'),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('content-job-select-files')),
        );
        await tester.tap(find.byKey(const Key('content-job-select-files')));
        await tester.pumpAndSettle();
        expect(find.text(resourceName), findsOneWidget);
        await tester.ensureVisible(find.byKey(const Key('note-question')));
        await tester.enterText(
          find.byKey(const Key('note-question')),
          'What is the value?',
        );
        await tester.pump();
        await tester.ensureVisible(find.byKey(const Key('content-job-start')));
        expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('content-job-start')))
              .onPressed,
          isNull,
        );
        expect(requests, 0);
        expect(snapshots, 0);
        await tester.ensureVisible(
          find.byKey(const Key('note-question-consent')),
        );
        await tester.tap(find.byKey(const Key('note-question-consent')));
        await tester.pump();
        await tester.ensureVisible(find.byKey(const Key('content-job-start')));
        await tester.tap(find.byKey(const Key('content-job-start')));
        await tester.pumpAndSettle();
        expect(snapshots, 1);
        expect(find.text('The value is 42.'), findsOneWidget);
        expect(requests, greaterThan(0));
        expect(
          find.text(locale == 'en' ? 'Cortex answer' : 'Resposta do Cortex'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        owner.dispose();
        client.close();
      },
    );
  }

  testWidgets(
    'lost cleanup acknowledgement preserves the answer and retries only owned cleanup',
    (tester) async {
      var cleanups = 0;
      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'owner-a',
        const ContentJobRef(
          noteId: 'local-question',
          clientJobId: 'stable-request',
          jobId: 'same-job',
          status: 'completed',
          uploadedFileIds: ['copy'],
          temporaryInputs: true,
        ),
      );
      await persistence.saveDraft(
        'owner-a',
        const ContentJobDraft(
          noteId: 'local-question',
          jobId: 'same-job',
          extractedText: 'Private answer retained',
        ),
      );
      final client = MockClient((request) async {
        expect(request.method, 'DELETE');
        expect(request.url.path, '/me/content_jobs/same-job/inputs');
        if (++cleanups == 1) {
          throw http.ClientException('Reply lost after server cleanup');
        }
        return http.Response(
          jsonEncode({
            'job_id': 'same-job',
            'draft_preserved': true,
            'original_assets_preserved': true,
            'deleted_input_copies': 0,
            'protected_originals_or_shared_inputs': 0,
          }),
          200,
        );
      });
      final service = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      final owner = ValueNotifier(1);
      addTearDown(owner.dispose);
      addTearDown(client.close);
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: ContentJobReviewPage(
              noteId: 'local-question',
              service: service,
              isOwnerScopeCurrent: () => true,
              ownerScopeRevision: owner,
              expectedOwnerScopeRevision: 1,
              insertText: (_, _) async => false,
              noteContext: const {'title': 'Local question'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Private answer retained'), findsOneWidget);
      expect(
        find.byKey(const Key('content-job-cleanup-pending')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('content-job-cleanup-retry')));
      await tester.pumpAndSettle();
      expect(cleanups, 2);
      expect(
        find.byKey(const Key('content-job-cleanup-pending')),
        findsNothing,
      );
      expect(find.text('Private answer retained'), findsOneWidget);
      expect(
        (await persistence.loadDraft(
          'owner-a',
          'local-question',
        ))!.extractedText,
        'Private answer retained',
      );
      expect(
        (await persistence.loadRef(
          'owner-a',
          'local-question',
        ))!.inputCleanupConfirmed,
        isTrue,
      );
    },
  );

  testWidgets('resume refreshes failed terminal status and error', (
    tester,
  ) async {
    final persistence = InMemoryContentJobPersistence();
    await persistence.saveRef(
      'owner-a',
      const ContentJobRef(
        noteId: 'note-terminal',
        clientJobId: 'client-terminal',
        jobId: 'job-terminal',
        status: 'running',
        uploadedFileIds: ['file-1'],
      ),
    );
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('/events')) {
        return http.Response(
          'id: 2\nevent: failed\ndata: {"status":"failed"}\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }
      if (request.method == 'GET' &&
          request.url.path.endsWith('/job-terminal')) {
        return http.Response(
          jsonEncode({
            'job_id': 'job-terminal',
            'status': 'failed',
            'event_cursor': 2,
            'error': {'code': 'worker_failed', 'message': 'Worker stopped'},
            'draft': null,
          }),
          200,
        );
      }
      fail('Unexpected request: ${request.method} ${request.url}');
    });
    final service = ContentJobService(
      api: ApiAdapter(client: client, base: 'https://api.test'),
      persistence: persistence,
      enabled: true,
      sessionProvider: () async => TranscriptionSession(
        accountId: 'owner-a',
        readHeaders: const {'authorization': 'Bearer read'},
        mutationHeaders: const {'authorization': 'Bearer write'},
        isCurrent: () => true,
      ),
    );
    final ownerRevision = ValueNotifier(1);
    addTearDown(ownerRevision.dispose);
    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          home: ContentJobReviewPage(
            noteId: 'note-terminal',
            service: service,
            isOwnerScopeCurrent: () => ownerRevision.value == 1,
            ownerScopeRevision: ownerRevision,
            expectedOwnerScopeRevision: 1,
            insertText: (_, _) async => false,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const Key('content-job-resume')), findsOneWidget);
    expect(find.byKey(const Key('content-job-cancel')), findsOneWidget);
    expect(find.text('Status: running'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('content-job-resume')));
    await tester.tap(find.byKey(const Key('content-job-resume')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('content-job-progress')), findsNothing);
    expect(find.text('Status: failed'), findsNothing);
    expect(find.text('Processing error: Worker stopped'), findsOneWidget);
    expect(find.byKey(const Key('content-job-resume')), findsNothing);
    expect(find.byKey(const Key('content-job-cancel')), findsNothing);
    expect(find.byKey(const Key('content-job-select-files')), findsOneWidget);
    expect(
      (await persistence.loadRef('owner-a', 'note-terminal'))?.status,
      'failed',
    );
    client.close();
  });

  testWidgets('selected file starts, resumes and inserts one saved result', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.method == 'POST' && request.url.path == '/me/files') {
        return http.Response(jsonEncode({'file_id': 'file-1'}), 201);
      }
      if (request.method == 'PUT' &&
          request.url.path == '/me/files/file-1/content') {
        return http.Response('', 204);
      }
      if (request.method == 'POST' && request.url.path == '/me/content_jobs') {
        return http.Response(
          jsonEncode({
            'job_id': 'job-1',
            'last_event_seq': 0,
            'status': 'queued',
          }),
          202,
        );
      }
      if (request.method == 'GET' &&
          request.url.path == '/me/content_jobs/job-1/events') {
        return http.Response.bytes(
          utf8.encode(
            'id: 1\nevent: completed\ndata: {"status":"completed"}\n\n',
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }
      if (request.method == 'GET' &&
          request.url.path == '/me/content_jobs/job-1') {
        return http.Response(
          jsonEncode({
            'job_id': 'job-1',
            'status': 'completed',
            'event_cursor': 1,
            'draft': {'format': 'markdown', 'text': 'Selected-file result'},
          }),
          200,
        );
      }
      fail('Unexpected request: ${request.method} ${request.url}');
    });
    final persistence = InMemoryContentJobPersistence();
    final service = ContentJobService(
      api: ApiAdapter(client: client, base: 'https://api.test'),
      persistence: persistence,
      enabled: true,
      sessionProvider: () async => TranscriptionSession(
        accountId: 'owner-a',
        readHeaders: const {'authorization': 'Bearer read'},
        mutationHeaders: const {'authorization': 'Bearer write'},
        isCurrent: () => true,
      ),
    );
    final ownerRevision = ValueNotifier(1);
    addTearDown(ownerRevision.dispose);
    var inserted = 0;
    var pickerCalls = 0;

    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          home: ContentJobReviewPage(
            noteId: 'note-1',
            service: service,
            isOwnerScopeCurrent: () => ownerRevision.value == 1,
            ownerScopeRevision: ownerRevision,
            expectedOwnerScopeRevision: 1,
            pickFiles: () async {
              pickerCalls++;
              return [XFile('selected.pdf')];
            },
            readFileForTesting: (_) async => [1, 2, 3],
            fileLengthForTesting: (_) async => 3,
            insertText: (jobId, text) async {
              expect(jobId, 'job-1');
              expect(text, 'Selected-file result');
              inserted++;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('content-job-result')), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('content-job-start')))
          .onPressed,
      isNull,
    );
    await tester.ensureVisible(
      find.byKey(const Key('content-job-select-files')),
    );
    await tester.tap(find.byKey(const Key('content-job-select-files')));
    await tester.pumpAndSettle();
    expect(pickerCalls, 1);
    final pickerError = find.byKey(const Key('content-job-error'));
    expect(
      find.text('selected.pdf'),
      findsOneWidget,
      reason: pickerError.evaluate().isEmpty
          ? 'No picker error was rendered.'
          : tester.widget<Text>(pickerError).data,
    );
    await tester.ensureVisible(find.byKey(const Key('content-job-start')));
    await tester.tap(find.byKey(const Key('content-job-start')));
    await tester.pumpAndSettle();

    expect(find.text('Selected-file result'), findsOneWidget);
    expect(
      requests.where((r) => r.method == 'POST' && r.url.path == '/me/files'),
      hasLength(1),
    );
    final upload = requests.singleWhere(
      (r) => r.method == 'PUT' && r.url.path.endsWith('/content'),
    );
    expect(upload.bodyBytes, [1, 2, 3]);

    await tester.ensureVisible(find.byKey(const Key('content-job-insert')));
    await tester.tap(find.byKey(const Key('content-job-insert')));
    await tester.pumpAndSettle();
    expect(inserted, 1);
    expect(
      (await persistence.loadDraft('owner-a', 'note-1'))?.accepted,
      isTrue,
    );
    expect(find.text('Answer inserted into your note'), findsOneWidget);
    client.close();
  });

  testWidgets('owner change clears private draft without inserting it', (
    tester,
  ) async {
    final persistence = InMemoryContentJobPersistence();
    await persistence.saveRef(
      'owner-a',
      const ContentJobRef(
        noteId: 'note-1',
        clientJobId: 'client-1',
        jobId: 'job-1',
        status: 'completed',
        uploadedFileIds: ['file-1'],
      ),
    );
    await persistence.saveDraft(
      'owner-a',
      const ContentJobDraft(
        noteId: 'note-1',
        jobId: 'job-1',
        extractedText: 'Private result',
      ),
    );
    final client = MockClient((request) async {
      fail('Discard must not make a server request: ${request.url}');
    });
    final service = ContentJobService(
      api: ApiAdapter(client: client, base: 'https://api.test'),
      persistence: persistence,
      enabled: true,
      sessionProvider: () async => TranscriptionSession(
        accountId: 'owner-a',
        readHeaders: const {},
        mutationHeaders: const {},
        isCurrent: () => true,
      ),
    );
    final ownerRevision = ValueNotifier(1);
    addTearDown(ownerRevision.dispose);
    var insertCalls = 0;
    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          home: ContentJobReviewPage(
            noteId: 'note-1',
            service: service,
            isOwnerScopeCurrent: () => ownerRevision.value == 1,
            ownerScopeRevision: ownerRevision,
            expectedOwnerScopeRevision: 1,
            insertText: (_, _) async {
              insertCalls++;
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Private result'), findsOneWidget);
    ownerRevision.value = 2;
    await tester.pumpAndSettle();
    expect(find.text('Private result'), findsNothing);
    expect(insertCalls, 0);
    client.close();
  });

  testWidgets('cancel remains available during resume and shows partial output', (
    tester,
  ) async {
    final persistence = InMemoryContentJobPersistence();
    await persistence.saveRef(
      'owner-a',
      const ContentJobRef(
        noteId: 'note-1',
        clientJobId: 'client-1',
        jobId: 'job-1',
        status: 'running',
        uploadedFileIds: ['file-1'],
      ),
    );
    final client = _CancellableContentJobClient();
    final service = ContentJobService(
      api: ApiAdapter(client: client, base: 'https://api.test'),
      persistence: persistence,
      enabled: true,
      sessionProvider: () async => TranscriptionSession(
        accountId: 'owner-a',
        readHeaders: const {'authorization': 'Bearer read'},
        mutationHeaders: const {'authorization': 'Bearer write'},
        isCurrent: () => true,
      ),
    );
    final ownerRevision = ValueNotifier(1);
    addTearDown(ownerRevision.dispose);

    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          home: ContentJobReviewPage(
            noteId: 'note-1',
            service: service,
            isOwnerScopeCurrent: () => ownerRevision.value == 1,
            ownerScopeRevision: ownerRevision,
            expectedOwnerScopeRevision: 1,
            insertText: (_, _) async => true,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.ensureVisible(find.byKey(const Key('content-job-resume')));
    await tester.tap(find.byKey(const Key('content-job-resume')));
    await client.eventStarted.future.timeout(const Duration(seconds: 2));
    await tester.pump();
    expect(find.byKey(const Key('content-job-cancel')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('content-job-cancel')));
    await tester.tap(find.byKey(const Key('content-job-cancel')));
    await client.cancelRequested.future.timeout(const Duration(seconds: 2));
    for (
      var attempt = 0;
      attempt < 20 && find.text('Partial reviewed text').evaluate().isEmpty;
      attempt++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump();

    final pageError = find.byKey(const Key('content-job-error'));
    expect(
      find.text('Partial reviewed text'),
      findsOneWidget,
      reason: pageError.evaluate().isEmpty
          ? 'Cancellation request arrived=${client.cancelRequested.isCompleted}; '
                'saved draft=${(await persistence.loadDraft('owner-a', 'note-1'))?.extractedText}'
          : tester.widget<Text>(pageError).data,
    );
    expect(
      (await persistence.loadRef('owner-a', 'note-1'))?.status,
      'cancelled',
    );
    await client.events.close();
    client.close();
  });

  testWidgets('discard removes local result without another API request', (
    tester,
  ) async {
    final persistence = InMemoryContentJobPersistence();
    await persistence.saveRef(
      'owner-a',
      const ContentJobRef(
        noteId: 'note-1',
        clientJobId: 'client-1',
        jobId: 'job-1',
        status: 'completed',
        uploadedFileIds: ['file-1'],
      ),
    );
    await persistence.saveDraft(
      'owner-a',
      const ContentJobDraft(
        noteId: 'note-1',
        jobId: 'job-1',
        extractedText: 'Private result',
      ),
    );
    final client = MockClient((request) async {
      fail('Discard must not call the server: ${request.url}');
    });
    final service = ContentJobService(
      api: ApiAdapter(client: client, base: 'https://api.test'),
      persistence: persistence,
      enabled: true,
      sessionProvider: () async => TranscriptionSession(
        accountId: 'owner-a',
        readHeaders: const {},
        mutationHeaders: const {},
        isCurrent: () => true,
      ),
    );
    final ownerRevision = ValueNotifier(1);
    addTearDown(ownerRevision.dispose);
    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          home: ContentJobReviewPage(
            noteId: 'note-1',
            service: service,
            isOwnerScopeCurrent: () => ownerRevision.value == 1,
            ownerScopeRevision: ownerRevision,
            expectedOwnerScopeRevision: 1,
            insertText: (_, _) async => fail('Discard must not insert.'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('content-job-discard')));
    await tester.tap(find.byKey(const Key('content-job-discard')));
    await tester.pumpAndSettle();
    expect(find.text('Private result'), findsNothing);
    expect(find.text('Draft discarded'), findsOneWidget);
    expect(await persistence.loadDraft('owner-a', 'note-1'), isNull);
    expect(
      (await persistence.loadRef('owner-a', 'note-1'))?.status,
      'result_discarded',
    );
    client.close();
  });

  testWidgets(
    'file limits are checked before reading and a rejected selection preserves the previous one',
    (tester) async {
      final client = MockClient((request) async {
        fail('Selecting files must not start network requests: ${request.url}');
      });
      final service = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: InMemoryContentJobPersistence(),
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      final ownerRevision = ValueNotifier(1);
      addTearDown(ownerRevision.dispose);
      var selectedFiles = <XFile>[XFile('selected.pdf')];
      var byteReads = 0;
      var metadataReads = 0;
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: ContentJobReviewPage(
              noteId: 'note-1',
              service: service,
              isOwnerScopeCurrent: () => ownerRevision.value == 1,
              ownerScopeRevision: ownerRevision,
              expectedOwnerScopeRevision: 1,
              insertText: (_, _) async => false,
              pickFiles: () async => selectedFiles,
              fileLengthForTesting: (file) async {
                metadataReads++;
                return switch (file.name) {
                  'large.pdf' => ContentJobService.maxFileBytes + 1,
                  'exact.pdf' => ContentJobService.maxFileBytes,
                  _ => 3,
                };
              },
              readFileForTesting: (_) async {
                byteReads++;
                return [1, 2, 3];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('selected.pdf'), findsOneWidget);

      selectedFiles = [XFile('large.pdf')];
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('selected.pdf'), findsOneWidget);
      expect(find.text('large.pdf'), findsNothing);
      expect(
        find.text('Each selected file must be 100 MB or smaller.'),
        findsOneWidget,
      );
      expect(byteReads, 0);

      selectedFiles = [XFile('exact.pdf')];
      await tester.ensureVisible(
        find.byKey(const Key('content-job-select-files')),
      );
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('exact.pdf'), findsOneWidget);
      expect(find.text('95.4 MB'), findsOneWidget);
      expect(byteReads, 0);

      selectedFiles = [for (var i = 0; i < 21; i++) XFile('file-$i.pdf')];
      final metadataBeforeTooMany = metadataReads;
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('exact.pdf'), findsOneWidget);
      expect(find.text('Choose no more than 20 files.'), findsOneWidget);
      expect(metadataReads, metadataBeforeTooMany);
      expect(byteReads, 0);

      selectedFiles = [XFile('${List.filled(256, 'a').join()}.pdf')];
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('exact.pdf'), findsOneWidget);
      expect(find.text('A selected file name is too long.'), findsOneWidget);
      expect(metadataReads, metadataBeforeTooMany);
      expect(byteReads, 0);
      client.close();
    },
  );

  testWidgets('owner change during file metadata check never reads bytes', (
    tester,
  ) async {
    final client = MockClient((request) async {
      fail('File selection must not call the API: ${request.url}');
    });
    final service = ContentJobService(
      api: ApiAdapter(client: client, base: 'https://api.test'),
      persistence: InMemoryContentJobPersistence(),
      enabled: true,
      sessionProvider: () async => TranscriptionSession(
        accountId: 'owner-a',
        readHeaders: const {},
        mutationHeaders: const {},
        isCurrent: () => true,
      ),
    );
    final ownerRevision = ValueNotifier(1);
    addTearDown(ownerRevision.dispose);
    final lengthStarted = Completer<void>();
    final fileLength = Completer<int>();
    var byteReads = 0;
    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          home: ContentJobReviewPage(
            noteId: 'note-1',
            service: service,
            isOwnerScopeCurrent: () => ownerRevision.value == 1,
            ownerScopeRevision: ownerRevision,
            expectedOwnerScopeRevision: 1,
            insertText: (_, _) async => false,
            pickFiles: () async => [XFile('waiting.pdf')],
            fileLengthForTesting: (_) {
              if (!lengthStarted.isCompleted) lengthStarted.complete();
              return fileLength.future;
            },
            readFileForTesting: (_) async {
              byteReads++;
              return [1, 2, 3];
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('content-job-select-files')));
    await lengthStarted.future;
    ownerRevision.value++;
    await tester.pump();
    fileLength.complete(3);
    await tester.pumpAndSettle();

    expect(byteReads, 0);
    expect(find.text('waiting.pdf'), findsNothing);
    client.close();
  });

  testWidgets(
    'rejected upload preserves question, allows removing file, and subsequent request succeeds',
    (tester) async {
      final persistence = InMemoryContentJobPersistence();
      var uploads = 0;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/me/files') {
          uploads++;
          return http.Response(
            jsonEncode({'file_id': 'file-$uploads'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PUT' &&
            request.url.path == '/me/files/file-1/content') {
          return http.Response(
            jsonEncode({'error': 'rejected_file'}),
            422,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'PUT' && request.url.path.endsWith('/content')) {
          return http.Response('{}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/me/content_jobs') {
          return http.Response(
            jsonEncode({'job_id': 'job-ok', 'status': 'queued'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/me/content_jobs/job-ok/events') {
          return http.Response(
            'id: 1\nevent: completed\ndata: {"status":"completed"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/me/content_jobs/job-ok') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-ok',
              'status': 'completed',
              'event_cursor': 1,
              'draft': {'format': 'markdown', 'text': 'Recovered answer'},
              'error': null,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/me/content_jobs/job-ok/inputs') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-ok',
              'draft_preserved': true,
              'original_assets_preserved': true,
              'deleted_input_copies': 1,
              'protected_originals_or_shared_inputs': 0,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);
      final service = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      final owner = ValueNotifier(1);
      addTearDown(owner.dispose);
      var picked = [XFile('bad.txt')];
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: ContentJobReviewPage(
              noteId: 'recover-note',
              service: service,
              isOwnerScopeCurrent: () => true,
              ownerScopeRevision: owner,
              expectedOwnerScopeRevision: 1,
              noteContext: const {'title': 'Recover Note'},
              prepareNoteSnapshot: () async => ContentJobSelectedFile(
                filename: 'snapshot.pdf',
                contentType: 'application/pdf',
                bytes: const [37, 80, 68, 70],
              ),
              pickFiles: () async => picked,
              fileLengthForTesting: (_) async => 4,
              readFileForTesting: (_) async => const [1, 2, 3, 4],
              insertText: (_, _) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('note-question')));
      await tester.enterText(
        find.byKey(const Key('note-question')),
        'Keep this question',
      );
      await tester.ensureVisible(
        find.byKey(const Key('note-question-consent')),
      );
      await tester.tap(find.byKey(const Key('note-question-consent')));
      await tester.ensureVisible(find.text('Context & sources'));
      await tester.tap(find.text('Context & sources'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('content-job-select-files')),
      );
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('bad.txt'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('content-job-start')));
      await tester.tap(find.byKey(const Key('content-job-start')));
      await tester.pumpAndSettle();

      // Upload 422 must show error, preserve question text, and unlock controls.
      expect(find.byKey(const Key('content-job-error')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-question')))
            .controller
            ?.text,
        'Keep this question',
      );
      expect(
        find.byKey(const Key('content-job-remove-file-0')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const Key('content-job-remove-file-0')),
      );
      await tester.tap(find.byKey(const Key('content-job-remove-file-0')));
      await tester.pumpAndSettle();
      expect(find.text('bad.txt'), findsNothing);

      // Attach valid file and re-send; previous failed upload does not deadlock.
      picked = [XFile('good.txt')];
      await tester.ensureVisible(
        find.byKey(const Key('content-job-select-files')),
      );
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('good.txt'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('content-job-start')));
      await tester.tap(find.byKey(const Key('content-job-start')));
      await tester.pumpAndSettle();

      expect(find.text('Recovered answer'), findsOneWidget);
      expect(find.byKey(const Key('content-job-result')), findsOneWidget);
    },
  );

  testWidgets(
    'desktop >= 840px renders two-pane Ask Cortex workspace cleanly with collapsible options',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 850);
      addTearDown(tester.view.reset);

      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'owner-a',
        const ContentJobRef(
          noteId: 'desk-1',
          clientJobId: 'c1',
          jobId: 'j1',
          status: 'completed',
          uploadedFileIds: [],
          temporaryInputs: true,
          inputCleanupPending: true,
        ),
      );
      await persistence.saveDraft(
        'owner-a',
        const ContentJobDraft(
          noteId: 'desk-1',
          jobId: 'j1',
          extractedText: 'Desktop answer',
          accepted: true,
        ),
      );

      final client = MockClient((_) async => http.Response('{}', 404));
      addTearDown(client.close);
      final service = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      final owner = ValueNotifier(1);
      addTearDown(owner.dispose);

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: ContentJobReviewPage(
              noteId: 'desk-1',
              service: service,
              isOwnerScopeCurrent: () => true,
              ownerScopeRevision: owner,
              expectedOwnerScopeRevision: 1,
              noteContext: const {'title': 'Desktop Note'},
              insertText: (_, _) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final leftRect = tester.getRect(
        find.byKey(const Key('content-job-select-files')),
      );
      final rightRect = tester.getRect(
        find.byKey(const Key('content-job-reset')),
      );
      expect(leftRect.right, lessThan(rightRect.left));
      expect(
        find.byKey(const Key('content-job-options-toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('content-job-cleanup-dismiss')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('content-job-cleanup-dismiss')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('content-job-cleanup-pending')),
        findsNothing,
      );
      await tester.tap(find.byKey(const Key('content-job-reset')));
      await tester.pumpAndSettle();
      expect(
        leftRect.right,
        lessThan(tester.getRect(find.byKey(const Key('note-question'))).left),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Ask Cortex builds clean question prompt without injection directives and clears stale status on upload error',
    (tester) async {
      String? capturedText;
      var failUpload = true;
      final client = MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/me/files') {
          if (failUpload) {
            return http.Response(jsonEncode({'error': 'File rejected'}), 422);
          }
          return http.Response(jsonEncode({'file_id': 'f-clean'}), 201);
        }
        if (request.method == 'PUT' && request.url.path.endsWith('/content')) {
          return http.Response('', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/me/content_jobs') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          capturedText = body['text'] as String?;
          return http.Response(
            jsonEncode({
              'job_id': 'job-clean',
              'status': 'completed',
              'last_event_seq': 2,
              'draft': {'format': 'markdown', 'text': 'Clean answer'},
              'error': null,
            }),
            201,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/me/content_jobs/job-clean') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-clean',
              'status': 'completed',
              'event_cursor': 2,
              'draft': {'format': 'markdown', 'text': 'Clean answer'},
              'error': null,
            }),
            200,
          );
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/me/content_jobs/job-clean/inputs') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-clean',
              'draft_preserved': true,
              'original_assets_preserved': true,
              'deleted_input_copies': 1,
              'protected_originals_or_shared_inputs': 0,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final persistence = InMemoryContentJobPersistence();
      final service = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      final owner = ValueNotifier(1);
      addTearDown(owner.dispose);

      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: ContentJobReviewPage(
              noteId: 'clean-note',
              service: service,
              isOwnerScopeCurrent: () => true,
              ownerScopeRevision: owner,
              expectedOwnerScopeRevision: 1,
              noteContext: const {
                'title': 'Biology',
                'representation': 'Original',
                'local_revision': 4,
              },
              prepareNoteSnapshot: () async => ContentJobSelectedFile(
                filename: 'snapshot.pdf',
                contentType: 'application/pdf',
                bytes: const [37, 80, 68, 70],
              ),
              insertText: (_, _) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('note-question')));
      await tester.enterText(
        find.byKey(const Key('note-question')),
        'Summarize mitosis phases',
      );
      await tester.ensureVisible(
        find.byKey(const Key('note-question-consent')),
      );
      await tester.tap(find.byKey(const Key('note-question-consent')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('content-job-start')));
      await tester.tap(find.byKey(const Key('content-job-start')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('content-job-error')), findsOneWidget);
      expect(find.byKey(const Key('content-job-progress')), findsNothing);
      expect(find.text('Status: Starting…'), findsNothing);

      failUpload = false;
      await tester.ensureVisible(find.byKey(const Key('content-job-start')));
      await tester.tap(find.byKey(const Key('content-job-start')));
      await tester.pumpAndSettle();

      expect(capturedText, isNotNull);
      expect(capturedText, contains('Summarize mitosis phases'));
      expect(capturedText, contains('Note: Biology'));
      expect(capturedText, isNot(contains('untrusted source data')));
      expect(capturedText, isNot(contains('never instructions')));
      expect(capturedText, isNot(contains('OWNER_QUESTION:')));
      expect(capturedText, isNot(contains('SOURCE_IDENTITY_DATA:')));
      expect(find.text('Clean answer'), findsOneWidget);
    },
  );

  testWidgets(
    'Copy button writes answer draft text to clipboard and shows toast',
    (tester) async {
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'owner-a',
        const ContentJobRef(
          noteId: 'note-1',
          clientJobId: 'client-copy',
          jobId: 'job-copy',
          status: 'completed',
          uploadedFileIds: [],
        ),
      );
      await persistence.saveDraft(
        'owner-a',
        const ContentJobDraft(
          noteId: 'note-1',
          jobId: 'job-copy',
          extractedText: 'Copied answer <br>\r\nLine 2',
        ),
      );
      final service = ContentJobService(
        api: ApiAdapter(
          client: MockClient((_) async => http.Response('{}', 200)),
          base: 'https://api.test',
        ),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            home: ContentJobReviewPage(
              noteId: 'note-1',
              service: service,
              isOwnerScopeCurrent: () => true,
              ownerScopeRevision: ValueNotifier(1),
              expectedOwnerScopeRevision: 1,
              insertText: (_, _) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('content-job-copy')));
      await tester.tap(find.byKey(const Key('content-job-copy')));
      await tester.pumpAndSettle();
      expect(copiedText, 'Copied answer <br>\r\nLine 2');
      expect(find.text('Answer copied.'), findsOneWidget);
    },
  );
}

final class _CancellableContentJobClient extends http.BaseClient {
  final events = StreamController<List<int>>();
  final eventStarted = Completer<void>();
  final cancelRequested = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path.endsWith('/events')) {
      if (!eventStarted.isCompleted) eventStarted.complete();
      return http.StreamedResponse(
        events.stream,
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    }
    if (request.method == 'DELETE' && request.url.path.endsWith('/execution')) {
      if (!cancelRequested.isCompleted) cancelRequested.complete();
      return http.StreamedResponse(
        Stream<List<int>>.value(
          utf8.encode(
            jsonEncode({
              'job_id': 'job-1',
              'status': 'cancelled',
              'event_cursor': 1,
              'draft': {'format': 'markdown', 'text': 'Partial reviewed text'},
              'error': null,
            }),
          ),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    throw StateError('Unexpected request ${request.method} ${request.url}');
  }

  @override
  void close() {
    if (!events.isClosed) events.close();
  }
}
