import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/aes_cbc.dart';
import 'package:annotations_shared/dal/remote/transcription_api_adapter.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/model_download_service.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/object_selection.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/installed_account.dart';
import 'package:annotations_shared/domain/services/transcription_draft_service.dart';
import 'package:annotations_shared/domain/services/transcription_run_service.dart';
import 'package:annotations_shared/domain/services/transcription_workflow_service.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/handwriting_page_view.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/transcription_review_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'note_capacity_test.dart' show handwriting;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  registerReviewLanguageTests();

  testWidgets(
    'stale selection never widens and cancel leaves Original untouched',
    (tester) async {
      final directory = Directory(
        '/home/main-server/.cache/codex-impl-3/tmp/'
        'annotations48-transcription-review/widget-files/'
        '${DateTime.now().microsecondsSinceEpoch}',
      )..createSync(recursive: true);
      addTearDown(() {
        if (directory.existsSync()) directory.deleteSync(recursive: true);
      });
      final original = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        // Far apart: two separate handwriting parts.
        'items': [handwriting(1), handwriting(10)],
      }, schema: DocumentSchema(DocumentFamily.original.schemaName, 1));
      final originalBytes = original.toJson().toString();
      final note = LocalNote(
        id: 'note-1',
        schema: original.schema,
        document: original,
        title: 'Original fixture',
        revision: 1,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        syncState: LocalSyncState.local,
        accountId: 'owner-a',
      );
      final client = MockClient(
        (_) async => throw StateError('unexpected API'),
      );
      addTearDown(client.close);
      Future<TranscriptionSession?> sessionProvider() async => null;
      final drafts = TranscriptionDraftService();
      final workflow = _workflow(directory, client, drafts, sessionProvider);
      final store = _ReadOnlyStore(note);
      final preferences = Preferences();
      addTearDown(preferences.dispose);

      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(api: ApiAdapter(client: client)),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            home: TranscriptionReviewPage(
              note: note,
              initialSelectedItemIds: const ['removed-source-id'],
              access: TranscriptionReviewAccess(
                workflow: workflow,
                runtime: _UnusedRuntime(),
                platform: 'linux',
              ),
              store: store,
              ownerAccountId: 'owner-a',
              isOwnerScopeCurrent: () => true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final sourceOne = find.byKey(const Key('transcription-source-s1'));
      final sourceTwo = find.byKey(const Key('transcription-source-s10'));
      HandwritingPartState state(Finder mark) =>
          tester.widget<HandwritingPartMark>(mark).state;
      expect(sourceOne, findsOneWidget);
      expect(sourceTwo, findsOneWidget);
      expect(
        find.byKey(const Key('transcription-selection-invalid')),
        findsOneWidget,
      );
      expect(state(sourceOne), HandwritingPartState.none);
      expect(state(sourceTwo), HandwritingPartState.none);
      expect(
        tester
            .widget<AppButton>(find.byKey(const Key('transcription-continue')))
            .onPressed,
        isNull,
      );
      await tester.tap(sourceOne);
      await tester.pump();
      expect(state(sourceOne), HandwritingPartState.all);
      expect(state(sourceTwo), HandwritingPartState.none);
      expect(find.text('1 of 2 parts selected'), findsOneWidget);
      expect(
        find.byKey(const Key('transcription-selection-invalid')),
        findsNothing,
      );

      await tester.tap(find.byKey(const Key('transcription-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(store.saved, isEmpty);
      expect(
        workflow.drafts.reopenDraft('note-1', accountId: 'owner-a'),
        isNull,
      );
      expect(original.toJson().toString(), originalBytes);
    },
  );

  testWidgets('a synced Original resumes against its revision identity', (
    tester,
  ) async {
    final directory = Directory(
      '/home/main-server/.cache/codex-impl-3/tmp/'
      'annotations48-transcription-review/widget-files/'
      '${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final original = NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [handwriting(2)],
    }, schema: DocumentSchema(DocumentFamily.original.schemaName, 1));
    final item =
        (original.toJson()['items'] as List).single as Map<String, Object?>;
    const sourceRevisionId = 'original-revision-1';
    final note = LocalNote(
      id: 'note-2',
      schema: original.schema,
      document: original,
      title: 'Synced fixture',
      revision: 4,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      syncState: LocalSyncState.synced,
      accountId: 'owner-a',
      serverNoteId: 'server-note-2',
      serverOriginalRevisionId: sourceRevisionId,
    );
    final drafts = TranscriptionDraftService(
      persistenceFile: File('${directory.path}/drafts.json'),
    );
    drafts.saveDraft(
      noteId: note.id,
      accountId: 'owner-a',
      runId: 'run-1',
      downloadId: 'download-1',
      modelVersion: 'model-v1',
      platform: 'linux',
      language: 'en',
      schemaVersion: 1,
      selectedSourceItemIds: const ['s2'],
      selectedInkDocument: original.toJson(),
      sourceRevision: note.revision,
      sourceRevisionId: sourceRevisionId,
      passages: [
        TranscriptionPassage(
          partId: 's2',
          sourceItemIds: const ['s2'],
          sourceHash: 'source-item-hash',
          y: 1,
          x: 1,
          kind: TranscriptionPassageKind.text,
          text: 'saved result',
        ),
      ],
    );
    final client = MockClient((_) async => throw StateError('unexpected API'));
    addTearDown(client.close);
    Future<TranscriptionSession?> sessionProvider() async =>
        const TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: {},
          mutationHeaders: {},
          isCurrent: _current,
        );
    final workflow = _workflow(directory, client, drafts, sessionProvider);
    final store = _ReadOnlyStore(note);
    final preferences = Preferences();
    addTearDown(preferences.dispose);

    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: AnnotationsService(api: ApiAdapter(client: client)),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          home: TranscriptionReviewPage(
            note: note,
            access: TranscriptionReviewAccess(
              workflow: workflow,
              runtime: _UnusedRuntime(),
              platform: 'linux',
            ),
            store: store,
            ownerAccountId: 'owner-a',
            isOwnerScopeCurrent: () => true,
          ),
        ),
      ),
    );
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byKey(const Key('transcription-draft-saved')), findsOneWidget);
    expect(find.byKey(const Key('transcription-source-changed')), findsNothing);
    expect(find.byKey(const Key('transcription-passage-s2')), findsOneWidget);
    expect(
      drafts.reopenDraft(note.id, accountId: 'owner-a')!.needsReview,
      isFalse,
    );
    expect(store.saved, isEmpty);
    expect(item['id'], 's2');
  });

  testWidgets('failed correction stays visible and retries the same event', (
    tester,
  ) async {
    final bridgePath =
        Platform.environment['ANNOTATIONS_PUBLIC_REVIEW_FIXTURE'];
    final bridge = bridgePath == null
        ? null
        : Map<String, dynamic>.from(
            jsonDecode(File(bridgePath).readAsStringSync()) as Map,
          );
    final publicResponses = <Map<String, Object?>>[];
    final runId = bridge?['run'] as String? ?? 'run-feedback-retry';
    final publicClient = bridge == null ? null : http.Client();
    addTearDown(() => publicClient?.close());
    final directory = Directory.systemTemp.createTempSync(
      'annotations_transcription_feedback_retry_',
    );
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final original = NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': bridge?['document']['items'] ?? [handwriting(4), handwriting(5)],
    }, schema: DocumentSchema(DocumentFamily.original.schemaName, 1));
    final note = LocalNote(
      id: 'note-feedback-retry',
      schema: original.schema,
      document: original,
      title: 'Feedback retry fixture',
      revision: 1,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      syncState: bridge == null ? LocalSyncState.local : LocalSyncState.synced,
      accountId: 'owner-a',
      serverOriginalRevisionId: bridge?['source_revision'] as String?,
    );
    final store = _ReadOnlyStore(note)..failSaves = false;
    final drafts = TranscriptionDraftService(
      persistenceFile: File('${directory.path}/drafts.json'),
    );
    drafts.saveDraft(
      noteId: note.id,
      accountId: 'owner-a',
      runId: runId,
      downloadId: 'download-1',
      modelVersion: bridge?['model'] as String? ?? 'model-v1',
      platform: 'linux',
      language: 'en',
      schemaVersion: 1,
      selectedSourceItemIds: const ['s4', 's5'],
      selectedInkDocument: original.toJson(),
      sourceRevision: note.revision,
      sourceRevisionId: bridge?['source_revision'] as String?,
      sourceHash: bridge != null
          ? null
          : sha256
                .convert(utf8.encode(jsonEncode(original.toJson())))
                .toString(),
      passages: [
        TranscriptionPassage(
          partId: 's4',
          sourceItemIds: const ['s4'],
          sourceHash: 'source-hash-s4',
          y: 1,
          x: 1,
          kind: TranscriptionPassageKind.text,
          text: 'model suggestion',
        ),
        const TranscriptionPassage(
          partId: 's5',
          sourceItemIds: ['s5'],
          sourceHash: 'source-hash-s5',
          y: 100,
          x: 1,
          kind: TranscriptionPassageKind.text,
          text: 'second model suggestion',
        ),
      ],
    );
    final eventIds = <String>[];
    var feedbackAttempts = 0;
    final client = MockClient((request) async {
      if (request.url.path != '/me/transcriptions/$runId/feedback') {
        return http.Response('unexpected route', 404);
      }
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      final event = (body['events'] as List).single as Map<String, dynamic>;
      eventIds.add(event['event_id'] as String);
      feedbackAttempts++;
      if (bridge != null) {
        final response = await publicClient!.post(
          Uri.parse(
            'https://api.asodya.com/apps/annotations/v1${request.url.path}',
          ),
          headers: {
            'Content-Type': 'application/json',
            'Cookie': bridge['cookie'] as String,
            'X-CSRF-Token': bridge['csrf'] as String,
            'Origin': 'https://annotations.asodya.com',
            'User-Agent': 'Mozilla/5.0 AsodyaLinuxReviewAcceptance/1.0',
          },
          body: request.body,
        );
        debugPrint(
          'Synthetic public feedback receipt: ${response.statusCode} ${response.body}',
        );
        expectSync(
          response.statusCode,
          anyOf(200, 201),
          reason:
              'Public feedback status ${response.statusCode}: ${response.body}',
        );
        publicResponses.add({'status': response.statusCode, 'event': event});
        // The server committed; deliberately lose its first receipt at the UI boundary.
        if (feedbackAttempts == 1) {
          return http.Response('receipt lost after commit', 503);
        }
        return http.Response(
          response.body,
          response.statusCode,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (feedbackAttempts == 1) return http.Response('offline', 503);
      return http.Response(
        jsonEncode({
          'run_id': runId,
          'events': [
            {'event_id': event['event_id']},
          ],
        }),
        200,
      );
    });
    addTearDown(client.close);
    Future<TranscriptionSession?> sessionProvider() async =>
        const TranscriptionSession(
          accountId: 'owner-a',
          readHeaders: {},
          mutationHeaders: {},
          isCurrent: _current,
        );
    final workflow = _workflow(
      directory,
      client,
      drafts,
      sessionProvider,
      feedbackStore: _SynchronousFeedbackQueue(),
      enabled: true,
    );
    final preferences = Preferences();
    addTearDown(preferences.dispose);

    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: AnnotationsService(api: ApiAdapter(client: client)),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          home: TranscriptionReviewPage(
            note: note,
            access: TranscriptionReviewAccess(
              workflow: workflow,
              runtime: _UnusedRuntime(),
              platform: 'linux',
            ),
            store: store,
            ownerAccountId: 'owner-a',
            isOwnerScopeCurrent: () => true,
          ),
        ),
      ),
    );
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final textField = find.byKey(const Key('transcription-text-s4'));
    final otherTextField = find.byKey(const Key('transcription-text-s5'));
    expect(textField, findsOneWidget);
    final passageScroll = find
        .descendant(
          of: find.byKey(const Key('transcription-review-passages')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      otherTextField,
      150,
      scrollable: passageScroll,
    );
    expect(otherTextField, findsOneWidget);
    await _reviewText(tester, otherTextField, 'unsaved second passage edit');
    final secondController = tester
        .widget<TextField>(otherTextField)
        .controller!;
    await tester.scrollUntilVisible(textField, -150, scrollable: passageScroll);
    await _reviewText(tester, textField, 'corrected text kept for retry');
    await tester.pump();
    final accept = find.byKey(const Key('transcription-accept-text-s4'));
    final acceptButton = find.descendant(
      of: accept,
      matching: find.byType(TextButton),
    );
    expect(accept, findsOneWidget);
    expect(acceptButton, findsOneWidget);
    expect(tester.widget<AppButton>(accept).onPressed, isNotNull);
    final button = tester.widget<TextButton>(acceptButton);
    expect(button.onPressed, isNotNull);
    await tester.runAsync(() async {
      button.onPressed!.call();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    if (bridge != null) {
      await _waitReview(
        tester,
        () =>
            find.byKey(const Key('transcription-error')).evaluate().isNotEmpty,
      );
    }
    expect(feedbackAttempts, 1);
    expect(find.byKey(const Key('transcription-error')), findsOneWidget);
    expect(
      tester.widget<TextField>(textField).controller!.text,
      'corrected text kept for retry',
    );
    expect(secondController.text, 'unsaved second passage edit');
    expect(
      find.byKey(const Key('transcription-retry-feedback')),
      findsOneWidget,
    );
    final savedAfterFailure = drafts.reopenDraft(
      note.id,
      accountId: 'owner-a',
    )!;
    expect(
      savedAfterFailure.passages
          .singleWhere((passage) => passage.partId == 's4')
          .text,
      'corrected text kept for retry',
    );
    expect(
      savedAfterFailure.passages
          .singleWhere((passage) => passage.partId == 's4')
          .feedbackAccepted,
      isFalse,
    );
    expect(savedAfterFailure.pendingFeedbackEvents, hasLength(1));
    final frozenEventId =
        savedAfterFailure.pendingFeedbackEvents.single['event_id'];

    final retry = find.byKey(const Key('transcription-retry-feedback'));
    final retryButton = tester.widget<AppButton>(retry);
    expect(retryButton.onPressed, isNotNull);
    await tester.runAsync(() async {
      retryButton.onPressed!.call();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    if (bridge != null) {
      await _waitReview(
        tester,
        () => drafts
            .reopenDraft(note.id, accountId: 'owner-a')!
            .pendingFeedbackEvents
            .isEmpty,
      );
    }
    final savedAfterRetry = drafts.reopenDraft(note.id, accountId: 'owner-a')!;
    expect(
      savedAfterRetry.passages
          .singleWhere((passage) => passage.partId == 's4')
          .text,
      'corrected text kept for retry',
    );
    expect(
      savedAfterRetry.passages
          .singleWhere((passage) => passage.partId == 's4')
          .feedbackAccepted,
      isFalse,
    );
    expect(savedAfterRetry.pendingFeedbackEvents, isEmpty);
    expect(eventIds, isNotEmpty);
    expect(eventIds.toSet(), {frozenEventId});
    expect(find.byKey(const Key('transcription-retry-feedback')), findsNothing);
    for (final id in ['s4', 's5']) {
      final accept = find.byKey(Key('transcription-accept-text-$id'));
      await tester.scrollUntilVisible(
        accept,
        id == 's4' ? -150 : 150,
        scrollable: passageScroll,
      );
      tester.widget<AppButton>(accept).onPressed!.call();
      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      if (bridge != null) {
        await _waitReview(
          tester,
          () => drafts
              .reopenDraft(note.id, accountId: 'owner-a')!
              .passages
              .singleWhere((p) => p.partId == id)
              .feedbackAccepted,
        );
      }
    }
    expect(find.byKey(const Key('transcription-submitted')), findsOneWidget);
    expect(
      drafts
          .reopenDraft(note.id, accountId: 'owner-a')!
          .passages
          .singleWhere((p) => p.partId == 's5')
          .text,
      'unsaved second passage edit',
    );
    final callsAfterReceipt = feedbackAttempts;
    store.failSaves = true;
    store.saveGate = Completer<void>();
    final proceed = find.byKey(const Key('transcription-accept-typed'));
    await tester.scrollUntilVisible(proceed, 150, scrollable: passageScroll);
    tester.widget<AppButton>(proceed).onPressed!.call();
    await tester.pump();
    expect(find.textContaining('Saving the Typed note'), findsOneWidget);
    await _linuxScreenshot(tester, 'transcript-saving-after-receipt');
    expect(find.textContaining('Submitting your review'), findsNothing);
    expect(find.byKey(const Key('transcription-submitted')), findsOneWidget);
    store.saveGate!.complete();
    for (var frame = 0; frame < 10; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('transcription-submitted')), findsOneWidget);
    expect(
      find.textContaining('The Typed note could not be saved'),
      findsOneWidget,
    );
    await _linuxScreenshot(tester, 'transcript-local-failure-receipt-retained');
    expect(feedbackAttempts, callsAfterReceipt);
    expect(tester.widget<AppButton>(proceed).onPressed, isNotNull);
    if (bridge != null) {
      final output = Directory(
        Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR']!,
      );
      File(
        '${output.path}/public-native-review-evidence.json',
      ).writeAsStringSync(
        jsonEncode({
          'run': runId,
          'source_revision': bridge['source_revision'],
          'model': bridge['model'],
          'public_responses': publicResponses,
          'typed_save_failure_preserves_receipt': true,
          'fixture':
              'synthetic result; actual Linux GTK review and authenticated public feedback; no training approval',
        }),
      );
    }
  });

  testWidgets('the editor opens review for its selected Original unit', (
    tester,
  ) async {
    final directory = Directory(
      '/home/main-server/.cache/codex-impl-3/tmp/'
      'annotations48-transcription-review/widget-files/'
      '${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    final original = NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': [handwriting(3)],
    }, schema: DocumentSchema(DocumentFamily.original.schemaName, 1));
    final note = LocalNote(
      id: 'note-editor-entry',
      schema: original.schema,
      document: original,
      title: 'Editor fixture',
      revision: 1,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      syncState: LocalSyncState.local,
      accountId: 'owner-a',
    );
    final store = _ReadOnlyStore(note);
    final client = MockClient((_) async => throw StateError('unexpected API'));
    addTearDown(client.close);
    final installed = _TestInstalledAccount(
      const NativeSession(
        sessionId: 'session-a',
        csrfToken: 'csrf-a',
        verifiedUserUuidId: 'owner-a',
      ),
      client,
    );
    final workspace = LocalWorkspace(
      store: store,
      catalog: ProjectTagCatalog(),
      profile: PlatformProfile.fullWriter,
    );
    final preferences = Preferences();
    addTearDown(preferences.dispose);
    final workflow = _workflow(
      directory,
      client,
      TranscriptionDraftService(),
      () async => null,
    );
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: AnnotationsService(api: ApiAdapter(client: client)),
        workspace: workspace,
        installed: installed,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          home: NoteEditorPage(
            noteId: note.id,
            transcriptionReviewForTesting: TranscriptionReviewAccess(
              workflow: workflow,
              runtime: _UnusedRuntime(),
              platform: 'linux',
            ),
          ),
        ),
      ),
    );
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const Key('editor-more')), findsOneWidget);
    final editorHandler = tester
        .widget<PaperScreen>(find.byType(PaperScreen))
        .handler;
    editorHandler.selection.value = ObjectSelection(['s3']);
    editorHandler.autosave.edited(
      LocalNoteDraft(
        id: note.id,
        schema: note.schema,
        document: note.document,
        title: note.title,
        accountId: note.accountId,
      ),
    );
    await tester.runAsync(() => editorHandler.autosave.flush());
    expect(editorHandler.autosave.state.value, SaveState.failed);
    final loadsBeforeFailedEntry = store.loadCalls;

    await tester.tap(find.byKey(const Key('editor-more')));
    await tester.pumpAndSettle();
    final entry = find.byKey(const Key('editor-convert-handwriting'));
    expect(entry, findsOneWidget);
    await tester.tap(entry);
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // The failed retry must not load an older snapshot or admit the review.
    expect(store.loadCalls, loadsBeforeFailedEntry);
    expect(find.byKey(const Key('transcription-cancel')), findsNothing);

    store.failSaves = false;
    await tester.tap(find.byKey(const Key('editor-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editor-convert-handwriting')));
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byKey(const Key('transcription-cancel')), findsOneWidget);
    expect(find.byKey(const Key('transcription-source-s3')), findsOneWidget);
    expect(find.byKey(const Key('transcription-source-s1')), findsNothing);
    await tester.tap(find.byKey(const Key('transcription-cancel')));
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const Key('editor-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-convert-handwriting')), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(store.saved, hasLength(3));
    expect(store.saved.last.document.toJson(), original.toJson());

    await tester.pumpWidget(
      AppScope(
        preferences: preferences,
        service: AnnotationsService(api: ApiAdapter(client: client)),
        workspace: workspace,
        installed: installed,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: appTheme(Brightness.light),
          home: const NoteEditorPage(noteId: 'note-editor-entry'),
        ),
      ),
    );
    for (var frame = 0; frame < 12; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const Key('editor-more')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('editor-convert-handwriting')), findsNothing);
  });
}

void registerReviewLanguageTests() {
  testWidgets(
    'individual selected and all review languages preserve edits and submit versioned metadata',
    (tester) async {
      final bridgePath =
          Platform.environment['ANNOTATIONS_PUBLIC_REVIEW_FIXTURE'];
      final bridge = bridgePath == null
          ? null
          : jsonDecode(File(bridgePath).readAsStringSync())
                as Map<String, dynamic>;
      final directory = Directory.systemTemp.createTempSync(
        'annotations_review_languages_',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final original = NoteDocument.fromJson({
        'page': {
          'width': 1000,
          'background': {'kind': 'blank'},
        },
        'items':
            bridge?['document']['items'] ?? [handwriting(4), handwriting(5)],
      }, schema: DocumentSchema('note-original', 1));
      final note = LocalNote(
        id: 'review-language-ui',
        schema: original.schema,
        document: original,
        title: 'Synthetic multilingual review',
        revision: 1,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
        syncState: bridge == null
            ? LocalSyncState.local
            : LocalSyncState.synced,
        accountId: 'owner-a',
        serverOriginalRevisionId: bridge?['source_revision'] as String?,
      );
      final drafts = TranscriptionDraftService(
        persistenceFile: File('${directory.path}/drafts.json'),
      );
      final runId = bridge?['run'] as String? ?? 'run-language-ui';
      drafts.saveDraft(
        noteId: note.id,
        accountId: 'owner-a',
        runId: runId,
        downloadId: 'download-1',
        modelVersion: bridge?['model'] as String? ?? 'model-v1',
        platform: 'linux',
        language: 'en',
        schemaVersion: 1,
        sourceRevision: 1,
        sourceRevisionId: bridge?['source_revision'] as String?,
        sourceHash: bridge == null
            ? sha256
                  .convert(utf8.encode(jsonEncode(original.toJson())))
                  .toString()
            : null,
        selectedSourceItemIds: ['s4', 's5'],
        selectedInkDocument: original.toJson(),
        passages: [
          for (final id in ['s4', 's5'])
            TranscriptionPassage(
              partId: id,
              sourceItemIds: [id],
              sourceHash: 'source-$id',
              x: 1,
              y: id == 's4' ? 1 : 100,
              kind: TranscriptionPassageKind.text,
              text: id == 's4' ? 'model suggestion' : 'second model suggestion',
            ),
        ],
      );
      final publicClient = bridge == null ? null : http.Client();
      addTearDown(() => publicClient?.close());
      final delivered = <Map<String, dynamic>>[];
      var lost = false;
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['schema_version'], 2);
        final event = Map<String, dynamic>.from(
          (body['events'] as List).single as Map,
        );
        delivered.add(event);
        http.Response response;
        if (bridge != null) {
          response = await publicClient!.post(
            Uri.parse(
              'https://api.asodya.com/apps/annotations/v1${request.url.path}',
            ),
            headers: {
              'Content-Type': 'application/json',
              'Cookie': bridge['cookie'] as String,
              'X-CSRF-Token': bridge['csrf'] as String,
              'Origin': 'https://annotations.asodya.com',
              'User-Agent': 'Mozilla/5.0 AsodyaSyntheticReviewQA/1.0',
            },
            body: request.body,
          );
          expectSync(
            response.statusCode,
            anyOf(200, 201),
            reason: 'Public language feedback must acknowledge durable receipt',
          );
        } else {
          response = http.Response(
            jsonEncode({
              'run_id': runId,
              'events': [
                {'event_id': event['event_id']},
              ],
            }),
            200,
          );
        }
        if (event['stage'] == 'accepted' && !lost) {
          lost = true;
          return http.Response('lost response after durable commit', 503);
        }
        return response;
      });
      addTearDown(client.close);
      Future<TranscriptionSession?> session() async =>
          const TranscriptionSession(
            accountId: 'owner-a',
            readHeaders: {},
            mutationHeaders: {},
            isCurrent: _current,
          );
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: AnnotationsService(api: ApiAdapter(client: client)),
          child: MaterialApp(
            theme: appTheme(Brightness.light),
            home: TranscriptionReviewPage(
              note: note,
              access: TranscriptionReviewAccess(
                workflow: _workflow(
                  directory,
                  client,
                  drafts,
                  session,
                  enabled: true,
                  feedbackStore: _SynchronousFeedbackQueue(),
                ),
                runtime: _UnusedRuntime(),
                platform: 'linux',
              ),
              store: _ReadOnlyStore(note),
              ownerAccountId: 'owner-a',
              isOwnerScopeCurrent: () => true,
            ),
          ),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      Future<void> tap(Finder finder) async {
        FocusManager.instance.primaryFocus?.unfocus();
        await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.ensureVisible(finder);
        await tester.pump();
        await tester.tap(finder);
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> choose(String key, String label) async {
        await tap(find.byKey(Key(key)));
        await tester.tap(find.text(label).last);
        await tester.pumpAndSettle();
      }

      await tap(find.byKey(const Key('transcription-language-all')));
      await choose('transcription-bulk-recognition', 'ไทย');
      await choose('transcription-bulk-translation', 'Português (Brasil)');
      await tap(find.byKey(const Key('transcription-apply-languages')));
      expect(
        drafts
            .reopenDraft(note.id, accountId: 'owner-a')!
            .passages
            .every(
              (p) =>
                  p.recognitionLanguage == 'th' &&
                  p.translationLanguage == 'pt-BR',
            ),
        isTrue,
      );
      await tap(find.byKey(const Key('transcription-review-select-s4')));
      await tester.scrollUntilVisible(
        find.byKey(const Key('transcription-language-selected')),
        -200,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('transcription-review-passages')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tap(find.byKey(const Key('transcription-language-selected')));
      await choose('transcription-bulk-recognition', 'Português (Brasil)');
      await choose('transcription-bulk-translation', 'English');
      await tap(find.byKey(const Key('transcription-apply-languages')));
      expect(
        drafts
            .reopenDraft(note.id, accountId: 'owner-a')!
            .passages
            .last
            .recognitionLanguage,
        'th',
      );
      final translation = find.byKey(const Key('transcription-translation-s4'));
      await tester.ensureVisible(translation);
      await _reviewText(tester, translation, 'Hello');
      // Changing only the recognition language must not erase a typed translation.
      await choose('transcription-label-language-s4-pt-BR', 'English');
      expect(tester.widget<TextField>(translation).controller!.text, 'Hello');
      await choose('transcription-label-language-s4-en', 'Português (Brasil)');
      final correction = find.byKey(const Key('transcription-text-s4'));
      await tester.ensureVisible(correction);
      await _reviewText(tester, correction, 'Reviewed first text');
      await tap(find.byKey(const Key('transcription-accept-text-s4')));
      await _waitReview(tester, () => lost);
      final frozen = Map<String, dynamic>.from(delivered.last);
      await tap(find.byKey(const Key('transcription-retry-feedback')));
      await _waitReview(
        tester,
        () => drafts
            .reopenDraft(note.id, accountId: 'owner-a')!
            .passages
            .first
            .feedbackAccepted,
      );
      expect(delivered.last, frozen);
      expect(frozen['language'], 'en');
      expect(frozen['recognition_language'], 'pt-BR');
      expect(frozen['translation_language'], 'en');
      expect(frozen['translation'], 'Hello');
      expect(frozen['suggestion'], 'model suggestion');
      await _linuxScreenshot(tester, 'review-language-receipt-and-translation');
      final saved = TranscriptionDraftService(
        persistenceFile: File('${directory.path}/drafts.json'),
      ).reopenDraft(note.id, accountId: 'owner-a')!;
      expect(saved.passages.first.recognitionLanguage, 'pt-BR');
      expect(saved.passages.first.translation, 'Hello');
      expect(saved.passages.last.recognitionLanguage, 'th');
      if (bridge != null) {
        final out = Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'];
        if (out != null) {
          File('$out/public-language-review-receipt.json').writeAsStringSync(
            jsonEncode({
              'fixture':
                  'Synthetic recognition; actual Linux UI/public feedback. Received, not approved or trained.',
              'run_id': runId,
              'events': delivered,
              'same_id_after_lost_receipt':
                  delivered.last['event_id'] == frozen['event_id'],
            }),
          );
        }
      }
    },
  );
}

bool _current() => true;

TranscriptionWorkflowService _workflow(
  Directory directory,
  http.Client client,
  TranscriptionDraftService drafts,
  TranscriptionSessionProvider sessionProvider, {
  bool enabled = false,
  PendingTranscriptionFeedbackStore? feedbackStore,
}) {
  final adapter = ApiAdapter(client: client, base: 'https://api.test');
  if (Platform.environment['ANNOTATIONS_PUBLIC_REVIEW_FIXTURE'] != null) {
    adapter.onError = (error, stack, operation) => debugPrint(
      'Synthetic receipt client error: ${error.runtimeType}: $error at $operation',
    );
  }
  final api = TranscriptionApiAdapter(adapter);
  return TranscriptionWorkflowService(
    downloads: ModelDownloadService(
      api: api,
      store: DirectoryModelArtifactStore(directory),
      sessionProvider: sessionProvider,
      enabled: enabled,
    ),
    runs: TranscriptionRunService(
      api: api,
      sessionProvider: sessionProvider,
      pendingResults: FilePendingTranscriptionResults(
        File('${directory.path}/results.json'),
      ),
      pendingFeedback:
          feedbackStore ??
          FilePendingTranscriptionFeedbackStore(
            File('${directory.path}/feedback.json'),
          ),
      enabled: enabled,
    ),
    drafts: drafts,
    sessionProvider: sessionProvider,
    decodePassages: (_, _) => const [],
  );
}

final class _SynchronousFeedbackQueue
    implements PendingTranscriptionFeedbackStore {
  final List<PendingTranscriptionFeedback> _events = [];

  @override
  Future<List<PendingTranscriptionFeedback>> loadAll() async => [..._events];

  @override
  Future<void> save(PendingTranscriptionFeedback event) async {
    final existing = _events.where(
      (candidate) =>
          candidate.accountId == event.accountId &&
          candidate.runId == event.runId &&
          candidate.eventId == event.eventId,
    );
    if (existing.isEmpty) _events.add(event);
  }

  @override
  Future<void> remove(String accountId, String runId, String eventId) async {
    _events.removeWhere(
      (event) =>
          event.accountId == accountId &&
          event.runId == runId &&
          event.eventId == eventId,
    );
  }
}

final class _ReadOnlyStore implements LocalNoteStore, AtomicTypedNoteStore {
  _ReadOnlyStore(this.note);

  final LocalNote note;
  final List<LocalNoteDraft> saved = [];
  bool failSaves = true;
  Completer<void>? saveGate;
  int loadCalls = 0;

  @override
  Future<List<LocalNote>> notes() async => [note];

  @override
  Future<LocalNote?> load(String id) async {
    loadCalls++;
    return id == note.id ? note : null;
  }

  @override
  Future<LocalNote> save(LocalNoteDraft draft) async {
    saved.add(draft);
    await saveGate?.future;
    if (failSaves) {
      throw StateError('This fixture intentionally fails the first save.');
    }
    return note;
  }

  @override
  Future<LocalNote> saveTypedForSource(
    LocalNoteDraft draft, {
    required String sourceNoteId,
    required String? targetOwnerId,
    required int expectedSourceRevision,
    required String? expectedServerSourceRevisionId,
  }) => save(draft);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _UnusedRuntime implements TranscriptionRuntime {
  @override
  Future<LocalRecognitionResult> recognize({
    required File modelFile,
    required Map<String, Object?> selectedInkDocument,
    required String language,
    required void Function(String stage) onStage,
  }) => throw StateError('The cancel-only fixture must not run recognition.');
}

final class _TestInstalledAccount extends InstalledAccount {
  _TestInstalledAccount(NativeSession session, http.Client client)
    : _session = session,
      super(
        auth: NativeAuthService(
          client: client,
          storage: InMemorySecureSessionStorage(),
        ),
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: 'test-only-key',
      );

  final NativeSession _session;

  @override
  NativeSession? get activeSession => _session;

  @override
  bool get signedIn => true;

  @override
  String get userUuidId => _session.verifiedUserUuidId!;

  @override
  String? get localOwnerId => _session.verifiedUserUuidId;
}

Future<void> _linuxScreenshot(WidgetTester tester, String name) async {
  final directory = Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'];
  if (!Platform.isLinux || directory == null) return;
  await tester.runAsync(() async {
    Directory(directory).createSync(recursive: true);
    final found = await Process.run('xdotool', [
      'search',
      '--onlyvisible',
      '--pid',
      '$pid',
    ]);
    final window = '${found.stdout}'.trim().split('\n').first;
    expect(RegExp(r'^\d+$').hasMatch(window), isTrue);
    final xwd = '$directory/$name.xwd';
    final capture = await Process.run('xwd', [
      '-silent',
      '-id',
      window,
      '-out',
      xwd,
    ]);
    expect(capture.exitCode, 0);
    final result = await Process.run('convert', [xwd, '$directory/$name.png']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    File(xwd).deleteSync();
  });
}

Future<void> _reviewText(WidgetTester tester, Finder field, String text) async {
  if (!Platform.isLinux ||
      Platform.environment['ANNOTATIONS_LINUX_UI_EVIDENCE_DIR'] == null) {
    await tester.enterText(field, text);
    return;
  }
  // Center the actual editable hit area above the fixed action footer.
  await Scrollable.ensureVisible(tester.element(field), alignment: 0.5);
  await tester.pump();
  // Exercise the actual GTK keyboard/IME path in the isolated Linux window.
  await tester.tap(field);
  await tester.pump();
  await tester.runAsync(() async {
    final selected = await Process.run('xdotool', [
      'key',
      '--clearmodifiers',
      'ctrl+a',
    ]);
    expect(selected.exitCode, 0);
    final typed = await Process.run('xdotool', [
      'type',
      '--clearmodifiers',
      '--delay',
      '1',
      text,
    ]);
    expect(typed.exitCode, 0);
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump();
  expect(tester.widget<TextField>(field).controller!.text, text);
}

Future<void> _waitReview(WidgetTester tester, bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 15)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  expect(
    ready(),
    isTrue,
    reason: 'Timed out waiting for the public review receipt.',
  );
}
