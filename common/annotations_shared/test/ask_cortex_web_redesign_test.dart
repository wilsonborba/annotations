import 'dart:async';
import 'dart:convert';

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/local/in_app_clipboard_fallback.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/content_job_service.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/shell.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/ask_cortex_web_widgets.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/content_job_review_page.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_test.dart' show apiBase, fakeAes, key;
import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'my_note_reader_test.dart' show withNote;

Future<void> _pumpAskPage(
  WidgetTester tester, {
  required ContentJobService service,
  Size size = const Size(1440, 900),
  Brightness brightness = Brightness.dark,
  String locale = 'en',
  String noteId = 'note-web-1',
  Map<String, Object?>? noteContext = const {
    'note_title': 'Organic Chemistry Lecture 4',
    'text': 'Reaction kinetics notes',
  },
  List<ContentJobSelectedFile> noteResources = const [],
  Future<List<XFile>> Function()? pickFiles,
  Future<int> Function(XFile file)? fileLengthForTesting,
  Future<List<int>> Function(XFile file)? readFileForTesting,
  Future<bool> Function(String jobId, String text)? insertText,
  Future<ContentJobSelectedFile> Function()? prepareNoteSnapshot,
  bool allowInsertion = true,
  String? myNotesPath = AccountService.myNotesPath,
  bool withGoRouter = false,
  GoRouter? customRouter,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);

  final prefs = Preferences()
    ..locale = locale
    ..theme = brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light;
  final revision = ValueNotifier(1);
  addTearDown(revision.dispose);

  Widget buildPage() => ContentJobReviewPage(
    key: ValueKey(noteId),
    noteId: noteId,
    service: service,
    isOwnerScopeCurrent: () => revision.value == 1,
    ownerScopeRevision: revision,
    expectedOwnerScopeRevision: 1,
    noteContext: noteContext,
    noteResources: noteResources,
    pickFiles: pickFiles,
    fileLengthForTesting: fileLengthForTesting,
    readFileForTesting: readFileForTesting,
    prepareNoteSnapshot:
        prepareNoteSnapshot ??
        () async => ContentJobSelectedFile(
          filename: 'Note snapshot.pdf',
          contentType: 'application/pdf',
          bytes: utf8.encode('%PDF-1.4 snapshot'),
          size: 17,
        ),
    insertText: insertText ?? (_, _) async => true,
    allowInsertion: allowInsertion,
    webPresentation: true,
    useWebShell: withGoRouter || customRouter != null,
    myNotesPath: myNotesPath,
  );

  final Widget child;
  if (withGoRouter || customRouter != null) {
    final router =
        customRouter ??
        GoRouter(
          initialLocation: '/v1/me/notes/$noteId/ask',
          routes: [
            GoRoute(
              path: AccountService.myNotesPath,
              builder: (_, _) => const Scaffold(body: Text('My notes route')),
            ),
            GoRoute(
              path: '/v1/notes',
              builder: (_, _) => const Scaffold(body: Text('Notes route')),
            ),
            GoRoute(
              path: '/v1/instant',
              builder: (_, _) => const Scaffold(body: Text('Instant route')),
            ),
            GoRoute(
              path: '/v1/me/notes/$noteId/ask',
              builder: (_, _) => buildPage(),
            ),
          ],
        );
    if (customRouter == null) addTearDown(router.dispose);
    child = MaterialApp.router(
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      themeMode: prefs.theme,
      routerConfig: router,
    );
  } else {
    child = MaterialApp(
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      themeMode: prefs.theme,
      home: buildPage(),
    );
  }

  await tester.pumpWidget(
    AppScope(preferences: prefs, service: fixtureService(), child: child),
  );
  await tester.pumpAndSettle();
}

ContentJobService _okService([InMemoryContentJobPersistence? persistence]) {
  return ContentJobService(
    api: ApiAdapter(
      client: MockClient((_) async => http.Response('{}', 200)),
      base: 'https://api.test',
    ),
    persistence: persistence ?? InMemoryContentJobPersistence(),
    enabled: true,
    sessionProvider: () async => TranscriptionSession(
      accountId: 'test-account',
      readHeaders: const {},
      mutationHeaders: const {},
      isCurrent: () => true,
    ),
  );
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() {
    InAppClipboardFallback.clear();
  });

  group('AskCortexWebView responsive matrix & themes', () {
    const viewports = <Size>[
      Size(1920, 1080),
      Size(1440, 900),
      Size(1280, 800),
      Size(1024, 768),
      Size(1180, 820),
      Size(768, 1024),
      Size(820, 1180),
      Size(360, 800),
      Size(390, 844),
      Size(430, 932),
    ];

    for (final size in viewports) {
      for (final brightness in [Brightness.dark, Brightness.light]) {
        testWidgets(
          'renders cleanly without overflow at ${size.width.toInt()}x${size.height.toInt()} ($brightness)',
          (tester) async {
            final errors = <FlutterErrorDetails>[];
            final prev = FlutterError.onError;
            FlutterError.onError = errors.add;
            addTearDown(() => FlutterError.onError = prev);

            final resources = [
              ContentJobSelectedFile(
                filename:
                    'Very_long_organic_chemistry_lecture_appendix_notes_2026.pdf',
                contentType: 'application/pdf',
                bytes: utf8.encode('pdf-appendix'),
                size: 12,
              ),
              ContentJobSelectedFile(
                filename: 'diagram.png',
                contentType: 'image/png',
                bytes: [1, 2, 3, 4],
                size: 4,
              ),
            ];
            await _pumpAskPage(
              tester,
              service: _okService(),
              size: size,
              brightness: brightness,
              noteResources: resources,
            );

            expect(tester.takeException(), isNull);
            expect(errors, isEmpty);
            expect(find.byType(AskCortexWebView), findsOneWidget);
            expect(find.byKey(const Key('note-question')), findsOneWidget);
            expect(find.byKey(const Key('content-job-start')), findsOneWidget);

            if (size.width >= 840) {
              final row = tester.widget<Row>(
                find
                    .descendant(
                      of: find.byType(AskCortexWebView),
                      matching: find.byWidgetPredicate(
                        (w) =>
                            w is Row &&
                            w.crossAxisAlignment == CrossAxisAlignment.start &&
                            w.children.length == 3,
                      ),
                    )
                    .first,
              );
              expect(row.crossAxisAlignment, CrossAxisAlignment.start);
              expect(
                find.byKey(const Key('content-job-options-toggle')),
                findsOneWidget,
              );
            } else {
              if (size == const Size(390, 844)) {
                expect(
                  tester
                      .getRect(find.byKey(const Key('content-job-start')))
                      .bottom,
                  lessThanOrEqualTo(844),
                );
              }
              // Compact/mobile keeps Context & sources and Options collapsed cleanly.
              expect(find.text('Context & sources'), findsOneWidget);
              expect(
                find.byKey(const Key('content-job-options-toggle')),
                findsOneWidget,
              );
              expect(
                find.byKey(const Key('content-job-select-files')),
                findsNothing,
              );
              await tester.tap(find.text('Context & sources'));
              await tester.pumpAndSettle();
              expect(
                find.byKey(const Key('content-job-select-files')),
                findsOneWidget,
              );
            }
          },
        );
      }
    }
  });

  group('Locales en, pt-BR, th', () {
    for (final locale in ['en', 'pt-BR', 'th']) {
      testWidgets('renders localized strings cleanly for $locale', (
        tester,
      ) async {
        String tr(String key) => translate(key, locale);
        await _pumpAskPage(
          tester,
          service: _okService(),
          locale: locale,
          size: const Size(1440, 900),
          noteResources: [
            ContentJobSelectedFile(
              filename: 'dataset.csv',
              contentType: 'text/csv',
              bytes: utf8.encode('a,b\n1,2'),
              size: 7,
            ),
          ],
        );
        expect(find.text(tr('noteQuestionTitle')), findsWidgets);
        expect(find.text(tr('askCortexNoteSubtitle')), findsOneWidget);
        expect(find.text(tr('askCortexCurrentNoteLabel')), findsOneWidget);
        expect(find.text(tr('askCortexNoteResources')), findsOneWidget);
        expect(find.text(tr('askCortexSend')), findsWidgets);
      });
    }
  });

  testWidgets(
    'GoRouter PageShell shows internal nav, no duplicate Ask Cortex tab, and clickable breadcrumb',
    (tester) async {
      await _pumpAskPage(
        tester,
        service: _okService(),
        size: const Size(1440, 900),
        withGoRouter: true,
      );

      expect(find.byType(AppBrand), findsOneWidget);
      expect(
        tester.widget<AppBar>(find.byType(AppBar)).automaticallyImplyLeading,
        isFalse,
      );
      expect(find.byKey(const Key('bar-notes')), findsOneWidget);
      expect(find.byKey(const Key('bar-instant')), findsOneWidget);
      expect(find.byKey(const Key('theme-toggle')), findsOneWidget);
      expect(find.byType(LanguageSwitch), findsOneWidget);
      // Breadcrumb leaf + heading + send CTA show Ask Cortex; top nav has no duplicate tab.
      expect(find.text('Ask Cortex'), findsNWidgets(3));

      await tester.tap(find.text('My notes').last);
      await tester.pumpAndSettle();
      expect(find.text('My notes route'), findsOneWidget);
    },
  );

  testWidgets(
    'Note resources place 20px Checkbox on the LEFT directly beside filename',
    (tester) async {
      await _pumpAskPage(
        tester,
        service: _okService(),
        size: const Size(1440, 900),
        noteResources: [
          ContentJobSelectedFile(
            filename: 'lecture-slides.pdf',
            contentType: 'application/pdf',
            bytes: utf8.encode('slides'),
            size: 6,
          ),
        ],
      );

      final checkboxRect = tester.getRect(find.byType(Checkbox).first);
      final labelRect = tester.getRect(find.text('lecture-slides.pdf'));
      expect(checkboxRect.right, lessThanOrEqualTo(labelRect.left));
      expect(labelRect.left - checkboxRect.right, lessThan(44));
      expect(checkboxRect.width, lessThanOrEqualTo(24));

      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      expect(
        tester.widget<Checkbox>(find.byType(Checkbox).first).value,
        isTrue,
      );
    },
  );

  testWidgets(
    'Consent gate, file selection/removal, processing lock, answer ready, copy & insert',
    (tester) async {
      final persistence = InMemoryContentJobPersistence();
      final sseGate = Completer<void>();
      var insertedCount = 0;
      String? insertedText;

      final client = MockClient.streaming((request, _) async {
        if (request.url.path == '/me/files') {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'file_id': 'f-1'}))),
            200,
          );
        }
        if (request.method == 'PUT' && request.url.path.endsWith('/content')) {
          return http.StreamedResponse(Stream.empty(), 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/me/content_jobs') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'job_id': 'job-1',
                  'status': 'queued',
                  'last_event_seq': 0,
                }),
              ),
            ),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/me/content_jobs/job-1/events') {
          final ctrl = StreamController<List<int>>();
          () async {
            ctrl.add(
              utf8.encode(
                'id: 1\nevent: started\ndata: {"status":"running"}\n\n',
              ),
            );
            await sseGate.future;
            ctrl.add(
              utf8.encode(
                'id: 2\nevent: completed\ndata: {"status":"completed"}\n\n',
              ),
            );
            await ctrl.close();
          }();
          return http.StreamedResponse(
            ctrl.stream,
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/me/content_jobs/job-1') {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'job_id': 'job-1',
                  'status': 'completed',
                  'event_cursor': 2,
                  'draft': {
                    'format': 'markdown',
                    'text': 'Activation energy drops with a catalyst.',
                  },
                }),
              ),
            ),
            200,
          );
        }
        if (request.method == 'DELETE' &&
            request.url.path.endsWith('/inputs')) {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'job_id': 'job-1',
                  'draft_preserved': true,
                  'original_assets_preserved': true,
                }),
              ),
            ),
            200,
          );
        }
        return http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);
      });

      final service = ContentJobService(
        api: ApiAdapter(client: client, base: 'https://api.test'),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'test-account',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );

      final labBytes = utf8.encode('extra file content');
      await _pumpAskPage(
        tester,
        service: service,
        size: const Size(1440, 900),
        pickFiles: () async => [XFile('lab-data.csv')],
        fileLengthForTesting: (_) async => labBytes.length,
        readFileForTesting: (_) async => labBytes,
        insertText: (jobId, text) async {
          insertedCount++;
          insertedText = text;
          return true;
        },
      );

      // Select extra file and verify row + remove button, then add again.
      await tester.tap(find.byKey(const Key('content-job-select-files')));
      await tester.pumpAndSettle();
      expect(find.text('lab-data.csv'), findsOneWidget);
      await tester.tap(find.byKey(const Key('content-job-remove-file-0')));
      await tester.pumpAndSettle();
      expect(find.text('lab-data.csv'), findsNothing);

      // Consent gate keeps Send disabled until question AND consent are provided.
      await tester.enterText(
        find.byKey(const Key('note-question')),
        'How does a catalyst change activation energy?',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('content-job-start')))
            .onPressed,
        isNull,
      );

      await tester.tap(find.byKey(const Key('note-question-consent')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('content-job-start')))
            .onPressed,
        isNotNull,
      );

      // Start job -> State B locks sources & shows progress + Resume/Cancel.
      await tester.tap(find.byKey(const Key('content-job-start')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const Key('content-job-progress')), findsOneWidget);
      expect(find.byKey(const Key('content-job-resume')), findsOneWidget);
      expect(find.byKey(const Key('content-job-cancel')), findsOneWidget);
      expect(find.text('Sources locked during processing.'), findsNWidgets(2));

      // Complete SSE -> State D shows answer, Copy, Discard, Insert into note.
      sseGate.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('content-job-result')), findsOneWidget);
      expect(
        find.text('Activation energy drops with a catalyst.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('content-job-copy')));
      await tester.pumpAndSettle();
      expect(
        InAppClipboardFallback.lastText,
        'Activation energy drops with a catalyst.',
      );

      await tester.tap(find.byKey(const Key('content-job-insert')));
      await tester.pumpAndSettle();
      expect(insertedCount, 1);
      expect(insertedText, 'Activation energy drops with a catalyst.');

      // State E compact completion card (no composer).
      expect(find.text('Answer inserted into your note'), findsOneWidget);
      expect(find.byKey(const Key('content-job-back-to-note')), findsOneWidget);
      expect(find.byKey(const Key('content-job-reset')), findsOneWidget);
      expect(find.byKey(const Key('note-question')), findsNothing);
    },
  );

  testWidgets(
    'Reopening Ask Cortex preserves handled State E & blocks duplicate insert until + New question',
    (tester) async {
      final persistence = InMemoryContentJobPersistence();
      final bytes = utf8.encode('%PDF-1.4 snapshot');
      await persistence.saveRef(
        'test-account',
        ContentJobRef(
          noteId: 'note-dup-1',
          clientJobId: 'cj-1',
          jobId: 'job-dup-1',
          status: 'result_inserted',
          uploadedFileIds: const ['f-1'],
          kind: ContentJobKind.extraction,
          selectedFiles: [
            ContentJobFileIdentity(
              filename: 'Note snapshot.pdf',
              contentType: 'application/pdf',
              size: bytes.length,
              sha256: sha256.convert(bytes).toString(),
            ),
          ],
          temporaryInputs: true,
          inputCleanupConfirmed: true,
        ),
      );
      await persistence.saveDraft(
        'test-account',
        const ContentJobDraft(
          noteId: 'note-dup-1',
          jobId: 'job-dup-1',
          extractedText: 'Already inserted answer',
          accepted: true,
        ),
      );

      await _pumpAskPage(
        tester,
        service: _okService(persistence),
        noteId: 'note-dup-1',
      );
      expect(find.text('Answer inserted into your note'), findsOneWidget);
      expect(find.byKey(const Key('content-job-insert')), findsNothing);

      await tester.tap(find.byKey(const Key('content-job-reset')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note-question')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note-question')))
            .controller
            ?.text,
        isEmpty,
      );
    },
  );

  testWidgets(
    'State C interrupted upload shows Continue upload & New question; State F discard card',
    (tester) async {
      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'test-account',
        const ContentJobRef(
          noteId: 'note-int-1',
          clientJobId: 'cj-int',
          jobId: null,
          status: 'uploading',
          uploadedFileIds: [],
          kind: ContentJobKind.extraction,
          requestText: 'Saved question',
        ),
      );

      await _pumpAskPage(
        tester,
        service: _okService(persistence),
        noteId: 'note-int-1',
      );
      expect(find.text('Upload interrupted before starting'), findsOneWidget);
      expect(find.byKey(const Key('content-job-start')), findsOneWidget);
      expect(find.byKey(const Key('content-job-reset')), findsOneWidget);

      await persistence.saveRef(
        'test-account',
        const ContentJobRef(
          noteId: 'note-disc-1',
          clientJobId: 'cj-disc',
          jobId: 'job-disc',
          status: 'result_discarded',
          uploadedFileIds: [],
          kind: ContentJobKind.extraction,
          inputCleanupConfirmed: true,
        ),
      );
      await _pumpAskPage(
        tester,
        service: _okService(persistence),
        noteId: 'note-disc-1',
      );
      expect(find.text('Draft discarded'), findsOneWidget);
      expect(find.byKey(const Key('content-job-reset')), findsOneWidget);
      expect(find.byKey(const Key('note-question')), findsNothing);
    },
  );

  testWidgets(
    '!allowInsertion hides Insert & keeps Copy; external file mode shows Job type dropdown',
    (tester) async {
      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'test-account',
        const ContentJobRef(
          noteId: 'note-no-ins',
          clientJobId: 'cj-ni',
          jobId: 'job-ni',
          status: 'result_ready',
          uploadedFileIds: [],
          kind: ContentJobKind.studyNotes,
          inputCleanupConfirmed: true,
        ),
      );
      await persistence.saveDraft(
        'test-account',
        const ContentJobDraft(
          noteId: 'note-no-ins',
          jobId: 'job-ni',
          extractedText: 'Summary ready for copy',
        ),
      );

      await _pumpAskPage(
        tester,
        service: _okService(persistence),
        noteId: 'note-no-ins',
        noteContext: null,
        allowInsertion: false,
      );
      expect(find.byKey(const Key('content-job-insert')), findsNothing);
      expect(find.byKey(const Key('content-job-copy')), findsOneWidget);

      // External file mode in preparing state
      await _pumpAskPage(
        tester,
        service: _okService(),
        noteId: 'note-ext-1',
        noteContext: null,
        allowInsertion: false,
      );
      expect(find.text('Process files with Cortex'), findsOneWidget);
      expect(find.byKey(const Key('content-job-kind')), findsOneWidget);
      expect(find.text('Start processing'), findsOneWidget);
    },
  );

  testWidgets(
    'Backend error banner & temporary input cleanup pending banner render with clear/retry controls',
    (tester) async {
      final persistence = InMemoryContentJobPersistence();
      await persistence.saveRef(
        'test-account',
        const ContentJobRef(
          noteId: 'note-err-1',
          clientJobId: 'cj-e',
          jobId: 'job-e',
          status: 'failed',
          uploadedFileIds: ['f-1'],
          kind: ContentJobKind.extraction,
          errorCode: 'input_rejected',
          errorMessage: 'This request was blocked by safety checks.',
          temporaryInputs: true,
          inputCleanupPending: true,
        ),
      );

      final service = ContentJobService(
        api: ApiAdapter(
          base: 'https://api.test',
          client: MockClient((r) async {
            if (r.method == 'DELETE' && r.url.path.endsWith('/inputs')) {
              return http.Response(
                jsonEncode({'detail': 'Temporary input cleanup failed'}),
                500,
              );
            }
            return http.Response('{}', 200);
          }),
        ),
        persistence: persistence,
        enabled: true,
        sessionProvider: () async => TranscriptionSession(
          accountId: 'test-account',
          readHeaders: const {},
          mutationHeaders: const {},
          isCurrent: () => true,
        ),
      );

      await _pumpAskPage(tester, service: service, noteId: 'note-err-1');
      expect(
        find.byKey(const Key('content-job-backend-error')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('content-job-cleanup-pending')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('content-job-cleanup-retry')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('content-job-cleanup-dismiss')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('content-job-clear-backend-error')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('content-job-backend-error')), findsNothing);
    },
  );

  testWidgets('Owner scope change removes Web Ask Cortex route safely', (
    tester,
  ) async {
    final revision = ValueNotifier(1);
    addTearDown(revision.dispose);
    final prefs = Preferences();
    await tester.pumpWidget(
      AppScope(
        preferences: prefs,
        service: fixtureService(),
        child: MaterialApp(
          theme: appTheme(Brightness.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ContentJobReviewPage(
                      noteId: 'note-fence',
                      service: _okService(),
                      isOwnerScopeCurrent: () => revision.value == 1,
                      ownerScopeRevision: revision,
                      expectedOwnerScopeRevision: 1,
                      insertText: (_, _) async => true,
                      webPresentation: true,
                    ),
                  ),
                ),
                child: const Text('Open Ask'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open Ask'));
    await tester.pumpAndSettle();
    expect(find.byType(AskCortexWebView), findsOneWidget);

    revision.value = 2;
    await tester.pumpAndSettle();
    expect(find.byType(AskCortexWebView), findsNothing);
    expect(find.text('Open Ask'), findsOneWidget);
  });

  testWidgets(
    'Web NoteEditorPage -> Ask Cortex -> Insert into note saves via WebCloudNoteStore',
    (tester) async {
      final g = withNote();
      final putBodies = <Map<String, dynamic>>[];
      final client = MockClient((r) async {
        if (r.method == 'POST' &&
            r.url.path == '/apps/annotations/v1/me/files') {
          return http.Response(jsonEncode({'file_id': 'cj-f1'}), 201);
        }
        if (r.method == 'PUT' &&
            r.url.path == '/apps/annotations/v1/me/files/cj-f1/content') {
          return http.Response('{}', 200);
        }
        if (r.method == 'POST' &&
            r.url.path == '/apps/annotations/v1/me/content_jobs') {
          return http.Response(
            jsonEncode({'job_id': 'job-web-e2e', 'status': 'queued'}),
            201,
          );
        }
        if (r.method == 'GET' &&
            r.url.path ==
                '/apps/annotations/v1/me/content_jobs/job-web-e2e/events') {
          return http.Response(
            'id: 1\nevent: completed\ndata: {"status":"completed"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }
        if (r.method == 'GET' &&
            r.url.path == '/apps/annotations/v1/me/content_jobs/job-web-e2e') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-web-e2e',
              'status': 'completed',
              'event_cursor': 1,
              'draft': {
                'format': 'markdown',
                'text': 'Inserted answer from Ask Cortex.',
              },
            }),
            200,
          );
        }
        if (r.method == 'DELETE' &&
            r.url.path ==
                '/apps/annotations/v1/me/content_jobs/job-web-e2e/inputs') {
          return http.Response(
            jsonEncode({
              'job_id': 'job-web-e2e',
              'draft_preserved': true,
              'original_assets_preserved': true,
              'deleted_input_copies': 1,
              'protected_originals_or_shared_inputs': 0,
            }),
            200,
          );
        }
        if (r.method == 'PUT' &&
            r.url.path == '/apps/annotations/v1/me/notes/n1') {
          putBodies.add(jsonDecode(r.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({...g.details['n1']!, 'revision': 3}),
            200,
          );
        }
        return g.handle(r);
      });

      final account = AccountService(
        client: client,
        gateway: 'https://gateway.test',
        appContextKey: key,
        authBase: 'https://auth.test',
        platform: SessionPlatform(
          readCookie: (name) => g.cookies[name],
          deleteCookie: g.cookies.remove,
          origin: () => 'https://annotations.test',
          open: (uri) async => g.opened.add(uri),
          aes: fakeAes,
        ),
      );
      final myNotes = MyNotesService(
        client: client,
        apiBase: apiBase,
        csrfProvider: () => g.cookies['csrf'],
        syncTracker: CloudSyncTracker(),
      );

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1440, 900);
      addTearDown(tester.view.reset);

      final persistence = InMemoryContentJobPersistence();
      await tester.runAsync(() async {
        await persistence.saveRef(
          g.uuid,
          const ContentJobRef(
            noteId: 'n1',
            clientJobId: 'cj-web-e2e',
            jobId: 'job-web-e2e',
            status: 'completed',
            uploadedFileIds: [],
            lastEventSeq: 1,
          ),
        );
        await persistence.saveDraft(
          g.uuid,
          const ContentJobDraft(
            noteId: 'n1',
            jobId: 'job-web-e2e',
            extractedText: 'Inserted answer from Ask Cortex.',
          ),
        );
      });

      await tester.pumpWidget(
        AnnotationsApp(
          key: UniqueKey(),
          trackingEnabled: false,
          initialLocation: '/v1/me/notes/n1',
          service: AnnotationsService(
            api: ApiAdapter(client: client, base: apiBase),
          ),
          account: account,
          myNotes: myNotes,
          contentJobsAccess: ContentJobReviewAccess(
            service: ContentJobService(
              api: ApiAdapter(client: client, base: apiBase),
              persistence: persistence,
              enabled: true,
              sessionProvider: () async => TranscriptionSession(
                accountId: g.uuid,
                readHeaders: const {},
                mutationHeaders: {'x-csrf-token': g.cookies['csrf'] ?? ''},
                isCurrent: () => account.signedIn,
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(find.byType(NoteEditorPage), findsOneWidget);

      await tester.tap(find.byKey(const Key('editor-content-jobs')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }

      expect(find.byKey(const Key('content-job-insert')), findsOneWidget);
      await tester.tap(find.byKey(const Key('content-job-insert')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }

      expect(find.byKey(const Key('content-job-error')), findsNothing);
      expect(putBodies, hasLength(1));
    },
  );

  for (final nativeSize in [const Size(1280, 800), const Size(390, 844)]) {
    testWidgets(
      'Native useWebShell=false omits PageShell & breadcrumb at ${nativeSize.width.toInt()}x${nativeSize.height.toInt()} and pops on Back to note',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = nativeSize;
        addTearDown(tester.view.reset);

        final rev = ValueNotifier(1);
        addTearDown(rev.dispose);
        final router = GoRouter(
          initialLocation: '/notes/n1',
          routes: [
            GoRoute(
              path: '/notes/n1',
              builder: (context, _) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ContentJobReviewPage(
                        noteId: 'n1',
                        service: _okService(),
                        isOwnerScopeCurrent: () => rev.value == 1,
                        ownerScopeRevision: rev,
                        expectedOwnerScopeRevision: 1,
                        noteContext: const {'title': 'Native Note'},
                        myNotesPath: AccountService.myNotesPath,
                        useWebShell: false,
                        insertText: (_, _) async => true,
                      ),
                    ),
                  ),
                  child: const Text('Open Native Ask'),
                ),
              ),
            ),
          ],
        );
        addTearDown(router.dispose);

        await tester.pumpWidget(
          AppScope(
            preferences: Preferences()..theme = ThemeMode.dark,
            service: fixtureService(),
            child: MaterialApp.router(
              theme: appTheme(Brightness.light),
              darkTheme: appTheme(Brightness.dark),
              themeMode: ThemeMode.dark,
              routerConfig: router,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Native Ask'));
        await tester.pumpAndSettle();

        expect(find.byType(AskCortexWebView), findsOneWidget);
        expect(find.byType(PageShell), findsNothing);
        expect(find.byKey(const Key('bar-notes')), findsNothing);
        expect(find.byKey(const Key('bar-instant')), findsNothing);
        expect(find.text('My notes'), findsNothing);
        expect(find.text('Back to note'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('Back to note'));
        await tester.pumpAndSettle();
        expect(find.text('Open Native Ask'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'External file mode expands Choose files by default on compact mobile',
    (tester) async {
      await _pumpAskPage(
        tester,
        service: _okService(),
        size: const Size(390, 844),
        noteContext: null,
        allowInsertion: false,
      );
      expect(find.byKey(const Key('content-job-select-files')), findsOneWidget);
      expect(find.byKey(const Key('content-job-kind')), findsOneWidget);
    },
  );
}
