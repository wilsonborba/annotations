import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/transcription_api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/model_download_service.dart';
import 'package:annotations_shared/domain/services/paddle_ocr_passage_decoder.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/transcription_draft_service.dart';
import 'package:annotations_shared/domain/services/transcription_run_service.dart';
import 'package:annotations_shared/domain/services/transcription_workflow_service.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/handwriting_page_view.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/transcription_review_page.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'note_capacity_test.dart' show handwriting;

// Annotations#73: the visual handwriting selection and the complete
// conversion steps of Hippo D5.

final _schema = DocumentSchema(DocumentFamily.original.schemaName, 1);

Map<String, Object?> _rectangle(String id, num x, num y) => {
  'id': id,
  'kind': 'shape',
  'shape': 'rectangle',
  'color': '#DC2626FF',
  'line_width': 2,
  'opacity': 1,
  'x': x,
  'y': y,
  'width': 120,
  'height': 60,
};

Map<String, Object?> _text(String id, num x, num y) => {
  'id': id,
  'kind': 'text',
  'x': x,
  'y': y,
  'width': 160,
  'height': 40,
  'spans': [
    {'text': 'Block $id'},
  ],
};

NoteDocument _document(List<Map<String, Object?>> items) =>
    NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': items,
    }, schema: _schema);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('handwritingParts', () {
    test('joins near strokes, keeps far ones apart and skips non-writing', () {
      // handwriting(i) writes at x 40 + 23 * (i % 40), y 60 + 36 * (i ~/ 40).
      final parts = handwritingParts(
        _document([
          handwriting(0),
          handwriting(1),
          handwriting(10),
          handwriting(40),
          handwriting(80),
          {
            'id': 'g',
            'kind': 'group',
            'members': ['s80'],
          },
          _rectangle('box', 30, 40),
          _text('words', 600, 300),
        ]),
      );
      expect(
        [for (final p in parts) p.unitIds],
        [
          ['s0', 's1'],
          ['s10'],
          ['s40'],
          ['g'],
        ],
      );
      expect([for (final p in parts) p.number], [1, 2, 3, 4]);
      expect(parts.first.id, 's0');
      expect(
        parts.first.rect.contains(parts.first.unitRects['s1']!.center),
        isTrue,
      );
    });

    test('numbers a line left to right before the next line', () {
      // s20 is on the first line but to the right of s0; s41 is below.
      final parts = handwritingParts(
        _document([handwriting(41), handwriting(20), handwriting(0)]),
      );
      expect([for (final p in parts) p.id], ['s0', 's20', 's41']);
    });

    test('a note without strokes has no parts', () {
      expect(
        handwritingParts(
          _document([_rectangle('box', 0, 0), _text('t', 0, 100)]),
        ),
        isEmpty,
      );
    });
  });

  group('discardUnfinished', () {
    late Directory tmp;
    setUp(
      () => tmp = Directory.systemTemp.createTempSync('discard_unfinished_'),
    );
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<({TranscriptionWorkflowService workflow, List<String> cancels})>
    build({List<PendingTranscriptionResult> pending = const []}) async {
      final cancels = <String>[];
      final client = MockClient((request) async {
        if (request.method == 'DELETE') {
          cancels.add(request.url.path);
          return http.Response('{}', 409);
        }
        return http.Response('unexpected', 404);
      });
      final api = TranscriptionApiAdapter(
        ApiAdapter(client: client, base: 'https://api.test'),
      );
      Future<TranscriptionSession?> session() async => _session('owner-d');
      final results = FilePendingTranscriptionResults(
        File('${tmp.path}/results.json'),
      );
      for (final p in pending) {
        await results.save(p);
      }
      return (
        workflow: TranscriptionWorkflowService(
          downloads: ModelDownloadService(
            api: api,
            store: DirectoryModelArtifactStore(Directory('${tmp.path}/m')),
            sessionProvider: session,
            enabled: true,
          ),
          runs: TranscriptionRunService(
            api: api,
            sessionProvider: session,
            pendingResults: results,
            pendingFeedback: FilePendingTranscriptionFeedbackStore(
              File('${tmp.path}/feedback.json'),
            ),
            enabled: true,
          ),
          drafts: TranscriptionDraftService(),
          sessionProvider: session,
          decodePassages: (_, _) => const [],
        ),
        cancels: cancels,
      );
    }

    void saveDraft(
      TranscriptionWorkflowService workflow, {
      List<TranscriptionPassage> passages = const [],
    }) => workflow.drafts.saveDraft(
      noteId: 'n',
      accountId: 'owner-d',
      runId: 'run-d',
      sourceRevision: 1,
      sourceHash: 'h',
      passages: passages,
    );

    test('ends a run that has no result and cancels it', () async {
      final f = await build();
      saveDraft(f.workflow);
      expect(await f.workflow.discardUnfinished(noteId: 'n'), isTrue);
      expect(f.workflow.drafts.reopenDraft('n', accountId: 'owner-d'), isNull);
      expect(f.cancels, ['/me/transcriptions/run-d/execution']);
    });

    test('keeps a recognized result that waits to be sent', () async {
      final f = await build(
        pending: const [
          PendingTranscriptionResult(
            accountId: 'owner-d',
            runId: 'run-d',
            eventId: 'ev-1',
            body: {'event_id': 'ev-1'},
          ),
        ],
      );
      saveDraft(f.workflow);
      expect(await f.workflow.discardUnfinished(noteId: 'n'), isFalse);
      expect(
        f.workflow.drafts.reopenDraft('n', accountId: 'owner-d'),
        isNotNull,
      );
      expect(f.cancels, isEmpty);
    });

    test('keeps a draft with recognized passages', () async {
      final f = await build();
      saveDraft(
        f.workflow,
        passages: const [
          TranscriptionPassage(
            partId: 'p1',
            sourceHash: 'x',
            y: 0,
            x: 0,
            kind: TranscriptionPassageKind.text,
            text: 'kept',
          ),
        ],
      );
      expect(await f.workflow.discardUnfinished(noteId: 'n'), isFalse);
      expect(
        f.workflow.drafts.reopenDraft('n', accountId: 'owner-d')!.passages,
        hasLength(1),
      );
      expect(f.cancels, isEmpty);
    });
  });

  group('TranscriptionReviewPage steps', () {
    testWidgets('select all, clear, then check only the chosen parts', (
      tester,
    ) async {
      final cloud = _Cloud(tester);
      await cloud.open(
        _document([
          handwriting(0),
          handwriting(1),
          handwriting(80),
          _rectangle('box', 600, 400),
          _text('words', 600, 500),
        ]),
      );

      // Only handwriting is marked; nothing is chosen for the owner.
      expect(find.byType(HandwritingPartMark), findsNWidgets(2));
      expect(find.byKey(const Key('transcription-source-box')), findsNothing);
      expect(find.byKey(const Key('transcription-source-words')), findsNothing);
      expect(cloud.button('transcription-continue').onPressed, isNull);
      expect(find.text('0 of 2 parts selected'), findsOneWidget);
      expect(find.byKey(const Key('transcription-step-0')), findsOneWidget);
      // The theme hover and press colors are solid (H7): on a part they would
      // hide the writing, so the mark uses none of them.
      final tap = tester.widget<InkWell>(
        find.descendant(
          of: find.byKey(const Key('transcription-source-s0')),
          matching: find.byType(InkWell),
        ),
      );
      for (final color in [
        tap.hoverColor,
        tap.highlightColor,
        tap.splashColor,
        tap.focusColor,
      ]) {
        expect(color, Colors.transparent);
      }

      await tester.tap(find.byKey(const Key('transcription-select-all')));
      await tester.pump();
      expect(cloud.state('s0'), HandwritingPartState.all);
      expect(cloud.state('s80'), HandwritingPartState.all);
      expect(find.text('2 of 2 parts selected'), findsOneWidget);
      expect(cloud.button('transcription-select-all').onPressed, isNull);

      await tester.tap(find.byKey(const Key('transcription-select-none')));
      await tester.pump();
      expect(cloud.state('s0'), HandwritingPartState.none);
      expect(cloud.button('transcription-continue').onPressed, isNull);

      await tester.tap(find.byKey(const Key('transcription-source-s80')));
      await tester.pump();
      expect(find.text('1 of 2 parts selected'), findsOneWidget);
      await tester.tap(find.byKey(const Key('transcription-continue')));
      await cloud.settle();

      expect(
        find.byKey(const Key('transcription-check-title')),
        findsOneWidget,
      );
      // The check step marks only the chosen part, and no tap changes it.
      expect(find.byType(HandwritingPartMark), findsOneWidget);
      expect(find.byKey(const Key('transcription-source-s80')), findsOneWidget);
      expect(
        tester
            .widget<HandwritingPartMark>(
              find.byKey(const Key('transcription-source-s80')),
            )
            .onTap,
        isNull,
      );
      // The model list loaded by itself and its default is chosen.
      expect(find.text('Model 1.0.0'), findsOneWidget);
      expect(cloud.button('transcription-convert').onPressed, isNotNull);
      expect(cloud.requests, isNot(contains('POST /me/transcriptions')));

      await tester.tap(find.byKey(const Key('transcription-back')));
      await tester.pump();
      expect(cloud.state('s80'), HandwritingPartState.all);
      expect(cloud.state('s0'), HandwritingPartState.none);
    });

    testWidgets(
      'convert shows the real stages, then review shows each source',
      (tester) async {
        final cloud = _Cloud(tester, holdDownload: true);
        await cloud.open(
          _document([handwriting(0), handwriting(1), handwriting(80)]),
        );
        await tester.tap(find.byKey(const Key('transcription-select-all')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('transcription-continue')));
        await cloud.settle();
        await tester.tap(find.byKey(const Key('transcription-convert')));
        await cloud.settle();

        expect(find.byKey(const Key('transcription-progress')), findsOneWidget);
        expect(cloud.stage(0), 'Get the model, in progress');
        expect(cloud.stage(1), 'Prepare the handwriting, waiting');
        expect(cloud.stage(2), 'Recognize the text, waiting');
        // Leaving is blocked while the conversion runs.
        expect(
          tester
              .widget<IconButton>(find.byKey(const Key('transcription-cancel')))
              .onPressed,
          isNull,
        );

        cloud.release();
        await cloud.settle(frames: 16);

        expect(
          find.byKey(const Key('transcription-draft-saved')),
          findsOneWidget,
        );
        final draft = cloud.drafts.reopenDraft('note-c', accountId: 'owner-c')!;
        expect(draft.passages, hasLength(2));
        final lower = draft.passages.singleWhere(
          (p) => p.sourceItemIds.contains('s80'),
        );
        expect(find.text('From part 2'), findsOneWidget);
        expect(find.text('From part 1'), findsOneWidget);

        // Before any choice every chosen part is marked; then only the source
        // of the shown passage is.
        expect(cloud.current('s0'), isTrue);
        expect(cloud.current('s80'), isTrue);
        await tester.tap(find.byKey(Key('transcription-show-${lower.partId}')));
        await tester.pump();
        expect(cloud.current('s80'), isTrue);
        expect(cloud.current('s0'), isFalse);

        // Accept as Typed waits until each passage is accepted.
        expect(
          find.byKey(const Key('transcription-accept-hint')),
          findsOneWidget,
        );
        expect(cloud.button('transcription-accept-typed').onPressed, isNull);
      },
    );

    testWidgets('a connection failure is named, and Back ends the run', (
      tester,
    ) async {
      final cloud = _Cloud(tester, failEvents: true);
      await cloud.open(_document([handwriting(0)]));
      await tester.tap(find.byKey(const Key('transcription-select-all')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('transcription-continue')));
      await cloud.settle();
      await tester.tap(find.byKey(const Key('transcription-convert')));
      await cloud.settle(frames: 16);

      expect(
        find.text(
          'There is no connection to the server. Check the internet '
          'connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Your note is unchanged.'), findsOneWidget);
      expect(find.byKey(const Key('transcription-retry')), findsOneWidget);
      // The run was registered: its unfinished draft is saved.
      final saved = cloud.drafts.reopenDraft('note-c', accountId: 'owner-c');
      expect(saved, isNotNull);
      expect(saved!.passages, isEmpty);

      await tester.tap(
        find.byKey(const Key('transcription-back-to-selection')),
      );
      await cloud.settle();
      expect(find.byKey(const Key('transcription-select-all')), findsOneWidget);
      expect(cloud.drafts.reopenDraft('note-c', accountId: 'owner-c'), isNull);
      expect(
        cloud.requests,
        contains('DELETE /me/transcriptions/run-c/execution'),
      );
      expect(cloud.state('s0'), HandwritingPartState.all);
      expect(cloud.store.saved, isEmpty);
    });

    testWidgets('a server failure is named and Try again converts again', (
      tester,
    ) async {
      final cloud = _Cloud(tester, failDownloadOnce: true);
      await cloud.open(_document([handwriting(0)]));
      await tester.tap(find.byKey(const Key('transcription-select-all')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('transcription-continue')));
      await cloud.settle();
      await tester.tap(find.byKey(const Key('transcription-convert')));
      await cloud.settle();

      expect(
        find.text(
          'The server could not finish the conversion. Try again later.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('transcription-retry')));
      await cloud.settle(frames: 16);
      expect(
        find.byKey(const Key('transcription-draft-saved')),
        findsOneWidget,
      );
    });

    testWidgets('a note without handwriting says so and cannot continue', (
      tester,
    ) async {
      final cloud = _Cloud(tester);
      await cloud.open(_document([_text('words', 0, 0)]));
      expect(
        find.byKey(const Key('transcription-no-handwriting')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('transcription-continue')), findsNothing);
    });
  });
}

TranscriptionSession _session(String account) => TranscriptionSession(
  accountId: account,
  readHeaders: {'authorization': 'Bearer $account'},
  mutationHeaders: {'authorization': 'Bearer $account', 'x-csrf-token': 'csrf'},
  isCurrent: () => true,
);

/// A cloud conversion against a fake API, for the page steps.
final class _Cloud {
  _Cloud(
    this.tester, {
    this.holdDownload = false,
    this.failEvents = false,
    this.failDownloadOnce = false,
  });

  final WidgetTester tester;
  final bool holdDownload;
  final bool failEvents;
  bool failDownloadOnce;
  final requests = <String>[];
  final _gate = Completer<void>();
  late final TranscriptionDraftService drafts;
  final store = _Store();

  void release() => _gate.complete();

  Future<void> settle({int frames = 8}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  AppButton button(String key) =>
      tester.widget<AppButton>(find.byKey(Key(key)));

  HandwritingPartState state(String id) => tester
      .widget<HandwritingPartMark>(find.byKey(Key('transcription-source-$id')))
      .state;

  bool current(String id) => tester
      .widget<HandwritingPartMark>(find.byKey(Key('transcription-source-$id')))
      .current;

  String? stage(int i) => tester
      .widget<Semantics>(find.byKey(Key('transcription-stage-$i')))
      .properties
      .label;

  Future<void> open(NoteDocument document) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    final tmp = Directory.systemTemp.createTempSync('handwriting_steps_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final modelSha = sha256.convert(utf8.encode('model-archive')).toString();
    final model = {
      'version': '1.0.0',
      'status': 'active',
      'is_default': true,
      'created_at': 1,
      'artifacts': [
        {'platform': 'android', 'size': 13, 'sha256': modelSha},
      ],
      'languages': ['en', 'pt-BR', 'th'],
      'capabilities': ['cloud', 'handwriting'],
    };
    String? sourceHash;
    var reads = 0;
    Map<String, Object?> run(String status, {Object? result}) => {
      'run_id': 'run-c',
      'download_id': 'dl-c',
      'model_version': '1.0.0',
      'platform': 'android',
      'language': 'en',
      'mode': 'cloud',
      'status': status,
      'source_stale': false,
      'last_event_id': 1,
      'result': result,
      'source_note_id': null,
      'source_revision_id': null,
      'source_hash': sourceHash,
    };
    final client = MockClient((request) async {
      final path = request.url.path;
      requests.add('${request.method} $path');
      if (request.method == 'GET' && path == '/models') {
        return http.Response(
          jsonEncode({
            'default_version': '1.0.0',
            'models': [model],
          }),
          200,
        );
      }
      if (request.method == 'GET' && path == '/models/1.0.0') {
        return http.Response(jsonEncode(model), 200);
      }
      if (request.method == 'POST' && path == '/me/model_downloads') {
        if (holdDownload) await _gate.future;
        if (failDownloadOnce) {
          failDownloadOnce = false;
          return http.Response('{"error":"down"}', 503);
        }
        return http.Response(
          jsonEncode({
            'download_id': 'dl-c',
            'model_version': '1.0.0',
            'platform': 'android',
            'size': 13,
            'sha256': modelSha,
            'model_status': 'active',
            'created_at': 1,
          }),
          201,
        );
      }
      if (request.method == 'POST' && path == '/me/transcriptions') {
        sourceHash =
            (jsonDecode(request.body) as Map)['source_hash'] as String?;
        return http.Response(jsonEncode(run('registered')), 201);
      }
      if (request.method == 'DELETE' &&
          path == '/me/transcriptions/run-c/execution') {
        return http.Response(jsonEncode(run('cancelled')), 200);
      }
      if (failEvents && path.startsWith('/me/transcriptions/run-c')) {
        throw http.ClientException('offline', request.url);
      }
      if (request.method == 'GET' &&
          path == '/me/transcriptions/run-c/events') {
        return http.Response(
          'id: 2\nevent: preparing\ndata: {"event_id":2,"stage":"preparing"}\n\n'
          'id: 3\nevent: recognizing\ndata: {"event_id":3,"stage":"recognizing"}\n\n'
          'id: 4\nevent: result_received\ndata: {"event_id":4,"stage":"result_received"}\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }
      if (request.method == 'GET' && path == '/me/transcriptions/run-c') {
        reads++;
        return http.Response(
          jsonEncode(
            reads < 2
                ? run('registered')
                : run(
                    'completed',
                    result: {
                      'event_id': 'srv-c',
                      'document': {
                        'blocks': [
                          for (final text in ['First line', 'Second line'])
                            {
                              'id': text,
                              'kind': 'paragraph',
                              'spans': [
                                {'text': text},
                              ],
                            },
                        ],
                      },
                    },
                  ),
          ),
          200,
        );
      }
      return http.Response('unexpected ${request.method} $path', 404);
    });
    addTearDown(client.close);
    final api = TranscriptionApiAdapter(
      ApiAdapter(client: client, base: 'https://api.test'),
    );
    Future<TranscriptionSession?> sessionProvider() async =>
        _session('owner-c');
    drafts = TranscriptionDraftService(
      persistenceFile: File('${tmp.path}/drafts.json'),
    );
    final workflow = TranscriptionWorkflowService(
      downloads: ModelDownloadService(
        api: api,
        store: DirectoryModelArtifactStore(Directory('${tmp.path}/models')),
        sessionProvider: sessionProvider,
        enabled: true,
      ),
      runs: TranscriptionRunService(
        api: api,
        // In memory: real file reads never finish under the test clock.
        pendingResults: _MemoryResults(),
        pendingFeedback: FilePendingTranscriptionFeedbackStore(
          File('${tmp.path}/feedback.json'),
        ),
        sessionProvider: sessionProvider,
        enabled: true,
      ),
      drafts: drafts,
      sessionProvider: sessionProvider,
      decodePassages: decodePaddleOcrPassages,
    );
    final note = LocalNote(
      id: 'note-c',
      schema: document.schema,
      document: document,
      title: 'Steps note',
      revision: 1,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      syncState: LocalSyncState.local,
      accountId: 'owner-c',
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
              runtime: _NoRuntime(),
              platform: 'android',
              canRunLocal: () async => false,
            ),
            store: store,
            ownerAccountId: 'owner-c',
            isOwnerScopeCurrent: () => true,
          ),
        ),
      ),
    );
    await settle();
  }
}

final class _NoRuntime implements TranscriptionRuntime {
  @override
  Future<LocalRecognitionResult> recognize({
    required File modelFile,
    required Map<String, Object?> selectedInkDocument,
    required String language,
    required void Function(String stage) onStage,
  }) => throw StateError('Cloud fixtures never run the local model.');
}

final class _Store implements LocalNoteStore {
  final saved = <LocalNoteDraft>[];

  @override
  Future<LocalNote> save(LocalNoteDraft draft) async {
    saved.add(draft);
    throw StateError('The steps fixture never saves a note.');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _MemoryResults implements PendingTranscriptionResults {
  final _results = <PendingTranscriptionResult>[];

  @override
  Future<List<PendingTranscriptionResult>> loadAll() async => [..._results];

  @override
  Future<void> save(PendingTranscriptionResult result) async =>
      _results.add(result);

  @override
  Future<void> remove(String accountId, String eventId) async => _results
      .removeWhere((r) => r.accountId == accountId && r.eventId == eventId);
}
