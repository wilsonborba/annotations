import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/aes_cbc.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/content_job_service.dart';
import 'package:annotations_shared/domain/services/installed_account.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/typed_note_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/content_job_review_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'paper_canvas_test.dart' show setWindow;

class _StaticInstalledAccount extends InstalledAccount {
  _StaticInstalledAccount(NativeSession session, http.Client client)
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
  bool hasSession(NativeSession session) =>
      session.sessionId == _session.sessionId;

  @override
  bool get signedIn => true;

  @override
  String? get localOwnerId => _session.verifiedUserUuidId;

  @override
  String get userUuidId => _session.verifiedUserUuidId ?? '';
}

Future<void> _pumpEditorFrames(WidgetTester tester) async {
  for (var frame = 0; frame < 12; frame++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'NoteEditorPage explicit Sync pushes unpublished note cleanly on desktop and 320dp mobile without publishing',
    (tester) async {
      final calls = <String>[];
      late Directory tempDir;
      late SqliteNoteStore store;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('editor_sync_');
        store = await SqliteNoteStore.open(tempDir.path);
      });
      addTearDown(() async {
        await store.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final client = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'POST' &&
            request.url.path.endsWith('/me/notes')) {
          return http.Response(
            jsonEncode({
              'note_id': 'srv-note-1',
              'revision': 1,
              'revisions': [
                {'representation': 'original', 'revision_id': 'rev-o-1'},
              ],
            }),
            201,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path.endsWith('/me/notes/srv-note-1')) {
          return http.Response(
            jsonEncode({
              'note_id': 'srv-note-1',
              'revision': 2,
              'revisions': [
                {'representation': 'original', 'revision_id': 'rev-o-2'},
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.fullWriter,
      );
      final noteId = (await tester.runAsync(() => workspace.createNote()))!;

      const session = NativeSession(
        sessionId: 'sid-1',
        csrfToken: 'csrf-1',
        verifiedUserUuidId: 'owner-1',
      );
      final installed = _StaticInstalledAccount(session, client);
      addTearDown(installed.dispose);

      await setWindow(tester, const Size(1200, 800));
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: AnnotationsService(),
          workspace: workspace,
          installed: installed,
          child: MaterialApp(home: NoteEditorPage(noteId: noteId)),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await _pumpEditorFrames(tester);

      expect(find.byKey(const Key('editor-sync')), findsNothing);
      expect(find.byKey(const Key('editor-sync-status')), findsNothing);
      expect(find.textContaining('On this device'), findsNothing);
      expect(find.byKey(const Key('editor-more')), findsOneWidget);

      final actionKeys = [
        const Key('editor-content-jobs'),
        const Key('editor-prepare-quiz'),
        const Key('editor-more'),
      ].where((key) => find.byKey(key).evaluate().isNotEmpty).toList();
      expect(actionKeys.length, lessThanOrEqualTo(3));

      await tester.tap(find.byKey(const Key('editor-more')));
      await _pumpEditorFrames(tester);

      expect(find.byKey(const Key('editor-sync-menu')), findsOneWidget);
      expect(find.text('Sync'), findsOneWidget);
      expect(find.textContaining('On this device'), findsNothing);

      await tester.tap(find.byKey(const Key('editor-sync-menu')));
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && calls.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await _pumpEditorFrames(tester);

      expect(calls, ['POST /apps/annotations/v1/me/notes']);
      expect(calls.where((c) => c.contains('publication')), isEmpty);
      expect(find.byKey(const Key('editor-sync')), findsNothing);
      expect(find.byKey(const Key('editor-sync-status')), findsNothing);
      expect(find.textContaining('On this device'), findsNothing);

      final synced = await tester.runAsync(() => store.load(noteId));
      expect(synced?.syncState, LocalSyncState.synced);
      expect(synced?.serverNoteId, 'srv-note-1');

      // Narrow 320dp phone layout keeps top bar clean without Sync/status chips or overflow.
      await setWindow(tester, const Size(320, 640));
      await _pumpEditorFrames(tester);
      expect(find.byKey(const Key('editor-sync')), findsNothing);
      expect(find.byKey(const Key('editor-sync-status')), findsNothing);
      expect(find.byKey(const Key('editor-more')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Ask Cortex Insert persists result to document and store after autosave replaces _note and Back to note returns',
    (tester) async {
      late Directory tempDir;
      late SqliteNoteStore store;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('editor_ask_insert_');
        store = await SqliteNoteStore.open(tempDir.path);
      });
      addTearDown(() async {
        await store.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final client = MockClient((request) async => http.Response('{}', 404));
      addTearDown(client.close);

      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.fullWriter,
      );
      final noteId = (await tester.runAsync(() => workspace.createNote()))!;

      const session = NativeSession(
        sessionId: 'sid-1',
        csrfToken: 'csrf-1',
        verifiedUserUuidId: 'owner-1',
      );
      final installed = _StaticInstalledAccount(session, client);
      addTearDown(installed.dispose);

      final persistence = InMemoryContentJobPersistence();
      await tester.runAsync(() async {
        await persistence.saveRef(
          'owner-1',
          ContentJobRef(
            noteId: noteId,
            clientJobId: 'cj-ready',
            jobId: 'job-ready-1',
            status: 'completed',
            uploadedFileIds: const [],
            lastEventSeq: 2,
          ),
        );
        await persistence.saveDraft(
          'owner-1',
          ContentJobDraft(
            noteId: noteId,
            jobId: 'job-ready-1',
            extractedText: 'Inserted Cortex answer line 1\r\nwith <br> markup',
          ),
        );
      });
      final jobService = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'owner-1',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );

      await setWindow(tester, const Size(1200, 800));
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: AnnotationsService(),
          workspace: workspace,
          installed: installed,
          child: MaterialApp(
            home: NoteEditorPage(
              noteId: noteId,
              contentJobsForTesting: ContentJobReviewAccess(
                service: jobService,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await _pumpEditorFrames(tester);

      // Edit note title so autosave flush inside _openContentJobs replaces _note.
      await tester.enterText(
        find.byKey(const Key('editor-note-title')),
        'Edited before Ask Cortex',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await _pumpEditorFrames(tester);

      await tester.tap(find.byKey(const Key('editor-content-jobs')));
      await _pumpEditorFrames(tester);

      expect(find.byKey(const Key('content-job-insert')), findsOneWidget);
      await tester.tap(find.byKey(const Key('content-job-insert')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await _pumpEditorFrames(tester);

      final savedNote = await tester.runAsync(() => store.load(noteId));
      final items = (savedNote!.document as PaperDocument).itemsJson;
      final insertedItems = items
          .where((item) => '${item['id']}'.startsWith('content-job-'))
          .toList();
      expect(insertedItems, hasLength(1));
      final spanText =
          ((insertedItems.single['spans'] as List).single as Map)['text']
              as String;
      expect(spanText, contains('Inserted Cortex answer line 1'));

      final savedDraft = await tester.runAsync(
        () => persistence.loadDraft('owner-1', noteId),
      );
      expect(savedDraft?.accepted, isTrue);

      expect(find.byKey(const Key('content-job-back-to-note')), findsOneWidget);
      await tester.tap(find.byKey(const Key('content-job-back-to-note')));
      await _pumpEditorFrames(tester);

      expect(find.byKey(const Key('editor-note-title')), findsOneWidget);
      final reloaded = await tester.runAsync(() => store.load(noteId));
      expect(
        (reloaded!.document as PaperDocument).itemsJson.where(
          (item) => '${item['id']}'.startsWith('content-job-'),
        ),
        hasLength(1),
      );
    },
  );

  test(
    'PaperHandler.flushAll commits pending TypedNoteHandler edits within debounce window before autosave.flush',
    () async {
      final root = await Directory.systemTemp.createTemp('typed_flush_all_');
      final store = await SqliteNoteStore.open(root.path);
      addTearDown(() async {
        await store.close();
        await root.delete(recursive: true);
      });

      final typedSchema = DocumentSchema(DocumentFamily.typed.schemaName, 1);
      final initialDoc = NoteDocument.fromJson({
        'blocks': [
          {
            'id': 'b1',
            'kind': 'paragraph',
            'spans': [
              {'text': 'Initial'},
            ],
          },
        ],
      }, schema: typedSchema);
      final created = await store.save(
        LocalNoteDraft(
          id: 'n-typed-flush',
          schema: typedSchema,
          document: initialDoc,
          title: 'Typed Flush',
        ),
      );

      final paper = PaperHandler.open(created, NoteAutosave(store));
      final typed = TypedNoteHandler(paper: paper);
      addTearDown(() {
        typed.dispose();
        paper.autosave.dispose();
        paper.dispose();
      });

      // Edit controller without waiting for the 500ms TypedNoteHandler debounce timer.
      typed.controller.document.insert(7, ' extra text');
      await paper.flushAll();

      final persisted = await store.load('n-typed-flush');
      expect(persisted, isNotNull);
      expect(
        jsonEncode(persisted!.document.toJson()),
        contains('Initial extra text'),
      );
    },
  );
}
