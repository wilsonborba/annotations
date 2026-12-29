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
import 'package:annotations_shared/domain/services/paddle_ocr_runtime.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/transcription_draft_service.dart';
import 'package:annotations_shared/domain/services/transcription_run_service.dart';
import 'package:annotations_shared/domain/services/transcription_workflow_service.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/transcription_review_page.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('decodePaddleOcrPassages', () {
    test(
      'maps recognized lines onto clustered ink passages and preserves non-ink',
      () {
        final resultDoc = <String, Object?>{
          'blocks': [
            {
              'id': 'b1',
              'kind': 'paragraph',
              'spans': [
                {'text': 'Line one'},
              ],
            },
            {
              'id': 'b2',
              'kind': 'paragraph',
              'spans': [
                {'text': 'Line two'},
              ],
            },
          ],
        };
        final items = <Map<String, dynamic>>[
          {
            'id': 's1',
            'kind': 'stroke',
            'width': 2,
            'samples': {'count': 2, 'data': 'AQACAQGAAQAQ'},
            'nodes': [
              {
                'x': 1000,
                'y': 2000,
                'mode': 'independent',
                'corner': false,
                'sample': 0,
              },
            ],
          },
          {
            'id': 'img1',
            'kind': 'image',
            'x': 20,
            'y': 100,
            'width': 100,
            'height': 80,
            'file_id': 'f1',
          },
          {
            'id': 's2',
            'kind': 'stroke',
            'width': 2,
            'samples': {'count': 2, 'data': 'AQACAQGAAQAQ'},
            'nodes': [
              {
                'x': 1000,
                'y': 25000,
                'mode': 'independent',
                'corner': false,
                'sample': 0,
              },
            ],
          },
        ];

        final passages = decodePaddleOcrPassages(resultDoc, items);
        expect(passages, hasLength(3));
        expect(passages[0].partId, 's1');
        expect(passages[0].text, 'Line one');
        expect(passages[0].kind, TranscriptionPassageKind.text);
        expect(passages[1].partId, 'img1');
        expect(passages[1].kind, TranscriptionPassageKind.image);
        expect(passages[1].feedbackAccepted, isTrue);
        expect(passages[1].preservedData?['typed_blocks'], [
          {'id': 'blk_img1', 'kind': 'figure', 'file_id': 'f1'},
        ]);
        expect(passages[2].partId, 's2');
        expect(passages[2].text, 'Line two');
      },
    );

    test(
      'falls back to uncertain inkFallback when recognition returns empty text',
      () {
        final resultDoc = <String, Object?>{'blocks': const <Object?>[]};
        final items = <Map<String, dynamic>>[
          {
            'id': 's1',
            'kind': 'stroke',
            'width': 2,
            'samples': {'count': 2, 'data': 'AQACAQGAAQAQ'},
          },
        ];

        final passages = decodePaddleOcrPassages(resultDoc, items);
        expect(passages, hasLength(1));
        expect(passages.single.kind, TranscriptionPassageKind.inkFallback);
        expect(passages.single.uncertain, isTrue);
        expect(passages.single.text, isEmpty);
      },
    );
  });

  group('cloud workflow', () {
    test(
      'authorizes model grant without file download and runs cloud stream',
      () async {
        final tmp = Directory.systemTemp.createTempSync('paddle_cloud_wf_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final modelSha = sha256
            .convert(utf8.encode('model-archive'))
            .toString();
        var getCount = 0;
        final client = MockClient((request) async {
          final path = request.url.path;
          if (request.method == 'GET' && path == '/models/1.0.0') {
            return http.Response(
              jsonEncode({
                'version': '1.0.0',
                'status': 'active',
                'is_default': true,
                'created_at': 1,
                'artifacts': [
                  {'platform': 'android', 'size': 13, 'sha256': modelSha},
                ],
                'languages': ['en', 'pt-BR', 'th'],
                'capabilities': ['cloud', 'handwriting', 'local'],
              }),
              200,
            );
          }
          if (request.method == 'POST' && path == '/model_downloads') {
            return http.Response(
              jsonEncode({
                'download_id': 'dl-cloud-1',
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
          if (request.method == 'POST' && path == '/transcriptions') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['mode'], 'cloud');
            expect(body['source_hash'], 'b' * 64);
            return http.Response(
              jsonEncode({
                'run_id': 'run-cloud-1',
                'download_id': 'dl-cloud-1',
                'model_version': '1.0.0',
                'platform': 'android',
                'language': 'en',
                'mode': 'cloud',
                'status': 'registered',
                'source_stale': false,
                'last_event_id': 1,
                'result': null,
                'source_note_id': null,
                'source_revision_id': null,
                'source_hash': 'b' * 64,
              }),
              201,
            );
          }
          if (request.method == 'GET' &&
              path == '/transcriptions/run-cloud-1/events') {
            return http.Response(
              'id: 2\nevent: preparing\ndata: {"event_id":2,"stage":"preparing"}\n\n'
              'id: 3\nevent: recognizing\ndata: {"event_id":3,"stage":"recognizing"}\n\n'
              'id: 4\nevent: result_received\ndata: {"event_id":4,"stage":"result_received"}\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          if (request.method == 'GET' &&
              path == '/transcriptions/run-cloud-1') {
            getCount++;
            final completed = getCount >= 2;
            return http.Response(
              jsonEncode({
                'run_id': 'run-cloud-1',
                'download_id': 'dl-cloud-1',
                'model_version': '1.0.0',
                'platform': 'android',
                'language': 'en',
                'mode': 'cloud',
                'status': completed ? 'completed' : 'registered',
                'source_stale': false,
                'last_event_id': completed ? 4 : 1,
                'result': completed
                    ? {
                        'event_id': 'srv-1',
                        'document': {
                          'blocks': [
                            {
                              'id': 'b1',
                              'kind': 'paragraph',
                              'spans': [
                                {'text': 'Cloud text'},
                              ],
                            },
                          ],
                        },
                      }
                    : null,
                'source_note_id': null,
                'source_revision_id': null,
                'source_hash': 'b' * 64,
              }),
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
            TranscriptionSession(
              accountId: 'owner-cloud',
              readHeaders: const {'authorization': 'Bearer owner-cloud'},
              mutationHeaders: const {
                'authorization': 'Bearer owner-cloud',
                'x-csrf-token': 'csrf-cloud',
              },
              isCurrent: () => true,
            );

        final downloads = ModelDownloadService(
          api: api,
          store: DirectoryModelArtifactStore(Directory('${tmp.path}/models')),
          sessionProvider: sessionProvider,
        );
        final runs = TranscriptionRunService(
          api: api,
          pendingResults: FilePendingTranscriptionResults(
            File('${tmp.path}/results.json'),
          ),
          pendingFeedback: FilePendingTranscriptionFeedbackStore(
            File('${tmp.path}/feedback.json'),
          ),
          sessionProvider: sessionProvider,
        );
        final drafts = TranscriptionDraftService(
          persistenceFile: File('${tmp.path}/drafts.json'),
        );
        final workflow = TranscriptionWorkflowService(
          downloads: downloads,
          runs: runs,
          drafts: drafts,
          sessionProvider: sessionProvider,
          decodePassages: decodePaddleOcrPassages,
        );

        final authorized = await downloads.authorize(
          version: '1.0.0',
          platform: 'android',
        );
        final stroke = <String, dynamic>{
          'id': 's1',
          'kind': 'stroke',
          'tool': 'round',
          'brush_version': 1,
          'width': 2,
          'color': '#000000FF',
          'opacity': 1,
          'samples': {'count': 2, 'data': 'AQACAQGAAQAQ'},
        };
        final stages = <String>[];
        final draft = await workflow.startCloud(
          noteId: 'note-cloud',
          localSourceRevision: 1,
          sourceHash: 'b' * 64,
          selectedSourceItems: [stroke],
          selectedSourceItemIds: const ['s1'],
          selectedInkDocument: {
            'page': {
              'width': 1000,
              'background': {'kind': 'blank'},
            },
            'items': [stroke],
          },
          grant: authorized.grant,
          manifest: authorized.manifest,
          language: 'en',
          schemaVersion: 1,
          onStage: stages.add,
        );

        expect(draft.mode, 'cloud');
        expect(stages, ['preparing', 'recognizing', 'result_received']);
        expect(draft.passages, hasLength(1));
        expect(draft.passages.single.text, 'Cloud text');
        final reopened = drafts.reopenDraft(
          'note-cloud',
          accountId: 'owner-cloud',
        );
        expect(reopened?.mode, 'cloud');
      },
    );
  });

  group('PaddleOcrLocalRuntime FFI', () {
    test(
      'recognizes real release tarball on Linux when native libs exist',
      () async {
        final archivePath = Platform.environment['PADDLEOCR_ARCHIVE_PATH'];
        if (archivePath == null || archivePath.trim().isEmpty) {
          return;
        }
        final archive = File(archivePath.trim());
        const runtime = PaddleOcrLocalRuntime();
        if (!await runtime.isAvailable() || !archive.existsSync()) {
          return;
        }
        final tmp = Directory.systemTemp.createTempSync('paddle_ocr_ffi_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final copiedArchive = archive.copySync(
          '${tmp.path}/paddleocr-v5-1.0.0.tar.gz',
        );
        final stages = <String>[];
        final result = await runtime.recognize(
          modelFile: copiedArchive,
          selectedInkDocument: {
            'page': {
              'width': 1000,
              'background': {'kind': 'blank'},
            },
            'items': [
              {
                'id': 's1',
                'kind': 'stroke',
                'tool': 'round',
                'brush_version': 1,
                'width': 4,
                'color': '#000000FF',
                'opacity': 1,
                'samples': {'count': 2, 'data': 'AQAUFBQUAAo'},
                'nodes': [
                  {
                    'x': 100,
                    'y': 100,
                    'mode': 'independent',
                    'corner': false,
                    'sample': 0,
                  },
                  {
                    'x': 180,
                    'y': 100,
                    'mode': 'independent',
                    'corner': false,
                    'sample': 1,
                  },
                ],
              },
            ],
          },
          language: 'en',
          onStage: stages.add,
        );
        expect(stages, ['preparing', 'recognizing']);
        expect(result.runtimeName, 'paddleocr-v5');
        expect(result.runtimeVersion, '1.0.0');
        expect(result.document['blocks'], isA<List<dynamic>>());
      },
    );
  });

  group('TranscriptionReviewPage cloud + active model UI', () {
    testWidgets(
      'loads active model status and runs cloud mode when local runtime unavailable',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1200, 900);
        addTearDown(tester.view.reset);
        final tmp = Directory.systemTemp.createTempSync('review_active_cloud_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        final modelSha = sha256
            .convert(utf8.encode('model-archive'))
            .toString();
        var getCount = 0;
        String? lastSourceHash;
        final client = MockClient((request) async {
          final path = request.url.path;
          if (request.method == 'GET' && path == '/models') {
            return http.Response(
              jsonEncode({
                'default_version': '1.0.0',
                'models': [
                  {
                    'version': '1.0.0',
                    'status': 'active',
                    'is_default': true,
                    'created_at': 1,
                    'artifacts': [
                      {'platform': 'android', 'size': 13, 'sha256': modelSha},
                    ],
                    'languages': ['en', 'pt-BR', 'th'],
                    'capabilities': ['cloud', 'handwriting', 'local'],
                  },
                ],
              }),
              200,
            );
          }
          if (request.method == 'GET' && path == '/models/1.0.0') {
            return http.Response(
              jsonEncode({
                'version': '1.0.0',
                'status': 'active',
                'is_default': true,
                'created_at': 1,
                'artifacts': [
                  {'platform': 'android', 'size': 13, 'sha256': modelSha},
                ],
                'languages': ['en', 'pt-BR', 'th'],
                'capabilities': ['cloud', 'handwriting', 'local'],
              }),
              200,
            );
          }
          if (request.method == 'POST' && path == '/model_downloads') {
            return http.Response(
              jsonEncode({
                'download_id': 'dl-ui-1',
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
          if (request.method == 'POST' && path == '/transcriptions') {
            lastSourceHash =
                (jsonDecode(request.body) as Map)['source_hash'] as String?;
            return http.Response(
              jsonEncode({
                'run_id': 'run-ui-1',
                'download_id': 'dl-ui-1',
                'model_version': '1.0.0',
                'platform': 'android',
                'language': 'en',
                'mode': 'cloud',
                'status': 'registered',
                'source_stale': false,
                'last_event_id': 1,
                'result': null,
                'source_note_id': null,
                'source_revision_id': null,
                'source_hash': lastSourceHash,
              }),
              201,
            );
          }
          if (request.method == 'GET' &&
              path == '/transcriptions/run-ui-1/events') {
            return http.Response(
              'id: 2\nevent: result_received\ndata: {"event_id":2,"stage":"result_received"}\n\n',
              200,
              headers: {'content-type': 'text/event-stream'},
            );
          }
          if (request.method == 'GET' &&
              path == '/transcriptions/run-ui-1') {
            getCount++;
            final done = getCount >= 2;
            return http.Response(
              jsonEncode({
                'run_id': 'run-ui-1',
                'download_id': 'dl-ui-1',
                'model_version': '1.0.0',
                'platform': 'android',
                'language': 'en',
                'mode': 'cloud',
                'status': done ? 'completed' : 'registered',
                'source_stale': false,
                'last_event_id': done ? 2 : 1,
                'result': done
                    ? {
                        'event_id': 'srv-ui-1',
                        'document': {
                          'blocks': [
                            {
                              'id': 'b1',
                              'kind': 'paragraph',
                              'spans': [
                                {'text': 'Recognized active note'},
                              ],
                            },
                          ],
                        },
                      }
                    : null,
                'source_note_id': null,
                'source_revision_id': null,
                'source_hash': lastSourceHash,
              }),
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
            TranscriptionSession(
              accountId: 'owner-ui',
              readHeaders: const {'authorization': 'Bearer owner-ui'},
              mutationHeaders: const {
                'authorization': 'Bearer owner-ui',
                'x-csrf-token': 'csrf-ui',
              },
              isCurrent: () => true,
            );
        final workflow = TranscriptionWorkflowService(
          downloads: ModelDownloadService(
            api: api,
            store: DirectoryModelArtifactStore(Directory('${tmp.path}/models')),
            sessionProvider: sessionProvider,
          ),
          runs: TranscriptionRunService(
            api: api,
            pendingResults: FilePendingTranscriptionResults(
              File('${tmp.path}/results.json'),
            ),
            pendingFeedback: FilePendingTranscriptionFeedbackStore(
              File('${tmp.path}/feedback.json'),
            ),
            sessionProvider: sessionProvider,
          ),
          drafts: TranscriptionDraftService(
            persistenceFile: File('${tmp.path}/drafts.json'),
          ),
          sessionProvider: sessionProvider,
          decodePassages: decodePaddleOcrPassages,
        );

        final original = NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            {
              'id': 's1',
              'kind': 'stroke',
              'tool': 'round',
              'brush_version': 1,
              'width': 2,
              'color': '#000000FF',
              'opacity': 1,
              'samples': {'count': 2, 'data': 'AQACAQGAAQAQ'},
              'nodes': [
                {
                  'x': 100,
                  'y': 100,
                  'mode': 'independent',
                  'corner': false,
                  'sample': 0,
                },
              ],
            },
          ],
        }, schema: DocumentSchema(DocumentFamily.original.schemaName, 1));
        final note = LocalNote(
          id: 'note-ui-cloud',
          schema: original.schema,
          document: original,
          title: 'Cloud note',
          revision: 1,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
          syncState: LocalSyncState.local,
          accountId: 'owner-ui',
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
                  workflow: workflow,
                  runtime: const PaddleOcrLocalRuntime(),
                  platform: 'android',
                  canRunLocal: () async => false,
                ),
                store: _NoopNoteStore(),
                ownerAccountId: 'owner-ui',
                isOwnerScopeCurrent: () => true,
              ),
            ),
          ),
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        // Select, then check: the model list loads by itself.
        await tester.tap(find.byKey(const Key('transcription-select-all')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('transcription-continue')));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.byKey(const Key('transcription-model')), findsOneWidget);
        expect(find.text('Model 1.0.0'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const Key('transcription-convert')),
        );
        await tester.tap(find.byKey(const Key('transcription-convert')));
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(
          find.byKey(const Key('transcription-draft-saved')),
          findsOneWidget,
        );
        expect(
          find.text('Recognized active note'),
          findsNWidgets(2),
          reason: 'Model prediction and editable correction remain visible.',
        );
      },
    );
  });
}

final class _NoopNoteStore implements LocalNoteStore {
  @override
  Future<LocalNote?> load(String id) async => null;

  @override
  Future<List<LocalNote>> notes() async => const [];

  @override
  Future<LocalNote> save(LocalNoteDraft draft) => throw UnimplementedError();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
