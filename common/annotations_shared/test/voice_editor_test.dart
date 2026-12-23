import 'dart:convert';
import 'dart:typed_data';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/voice_transcription_api_adapter.dart';
import 'package:annotations_shared/domain/models/transcription_session.dart';
import 'package:annotations_shared/presentation/frontend/components/audio_note_player.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/note_views.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/typed_note_handler.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:annotations_shared/domain/models/audio_note_media.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/presentation/frontend/components/audio_note_capture.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/widgets/voice_note.dart';
import 'package:flutter/material.dart';
import 'account_test.dart' show signedIn, FakeGateway, apiBase;
import 'package:annotations_shared/domain/services/web_cloud_note_store.dart';
import 'my_note_reader_test.dart' show withNote;
import 'attachment_fixtures.dart';
import 'paper_canvas_test.dart' show host;

const cue = {'start_ms': 0, 'end_ms': 480, 'text': 'Original'};
const recording = <String, Object?>{
  'voice_cues': [cue],
  'voice_duration_ms': 490,
  'voice_peaks': [0.1, 0.9],
};
NoteDocument empty(bool typed) => NoteDocument.fromJson(
  typed
      ? {
          'blocks': [
            {
              'id': 'p',
              'kind': 'paragraph',
              'spans': [
                {'text': 'Before after'},
              ],
            },
          ],
        }
      : {
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [],
        },
  schema: DocumentSchema(typed ? 'note-typed' : 'note-original', 1),
);

Map<String, Object?> card(PaperHandler h) {
  final doc = h.document.toJson();
  return ((doc['blocks'] ?? doc['items']) as List)
      .whereType<Map<String, Object?>>()
      .singleWhere(isVoiceCard);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Text-only voice uses the active mutation session and sends no attachment',
    () async {
      var current = true;
      var requests = 0;
      final session = TranscriptionSession(
        accountId: 'one',
        readHeaders: const {},
        mutationHeaders: const {'x-csrf-token': 'demo'},
        isCurrent: () => current,
      );
      final api = VoiceTranscriptionApiAdapter(
        ApiAdapter(
          base: 'https://annotations.example',
          client: MockClient((request) async {
            requests++;
            expect(request.method, 'POST');
            expect(request.url.path, '/transcriptions/voice');
            expect(request.headers['x-csrf-token'], 'demo');
            expect(request.headers['content-type'], 'audio/wav');
            expect(request.bodyBytes, [1, 2, 3]);
            if (requests == 2) current = false;
            return http.Response(
              jsonEncode({
                'message': {'code': 'ok', 'text': 'Ready'},
                'data': {
                  'text': 'Original',
                  'segments': [cue],
                },
              }),
              200,
            );
          }),
        ),
      );
      final result = await api.transcribe(session, [1, 2, 3]);
      expect(result.text, 'Original');
      expect(result.segments.single.endMs, 480);
      expect(requests, 1);
      await expectLater(
        api.transcribe(session, [1, 2, 3]),
        throwsA(isA<TranscriptionSessionChangedException>()),
      );
    },
  );
  test('Restricted and ordinary files are never surfaced as voice cards', () {
    final card = {'kind': 'file_card', 'file_id': 'f', 'id': 'recording'};
    expect(isVoiceCard(card), isFalse);
    expect(isVoiceCard({...card, ...recording, 'restricted': true}), isFalse);
  });
  test(
    'Web sync uploads audio once, then updates only the note on caption corrections',
    () async {
      final auth = withNote();
      await auth.account.check();
      final workspace = openWebCloudWorkspace(
        account: auth.account,
        myNotes: auth.myNotes,
      );
      final store = workspace.store as WebCloudNoteStore;
      final loaded = await store.openCloudNote('n1');
      final h = PaperHandler(
        noteId: loaded.id,
        document: loaded.document,
        autosave: NoteAutosave(store),
      );
      addTearDown(h.dispose);
      final files = AttachmentHandler(paper: h);
      addTearDown(files.dispose);
      expect(
        await files.addVoiceRecording(
          Uint8List.fromList([1, 2, 3]),
          'note.wav',
          'audio/wav',
          recording: recording,
        ),
        isTrue,
      );
      await h.flushAll();
      expect(h.saveState.value, SaveState.saved);
      expect(auth.recordedNotePuts, hasLength(1));
      final old = card(h);
      expect(
        h.saveVoiceCues(old, [
          {...cue, 'end_ms': 470},
        ]),
        isFalse,
      );
      expect(
        h.saveVoiceCues(old, [
          {...cue, 'text': 'Corrected'},
        ]),
        isTrue,
      );
      await h.flushAll();
      expect(h.saveState.value, SaveState.saved);
      expect(auth.recordedNotePuts, hasLength(2));
      final filesByRevision = auth.recordedNotePuts
          .map(
            (put) => ((put['document'] as Map)['items'] as List)
                .cast<Map<String, Object?>>()
                .singleWhere(isVoiceCard),
          )
          .toList();
      expect(filesByRevision.first['file_id'], startsWith('file-'));
      expect(filesByRevision.last['file_id'], filesByRevision.first['file_id']);
      expect(filesByRevision.last['voice_cues'], [
        {...cue, 'text': 'Corrected'},
      ]);
      expect(auth.files[filesByRevision.first['file_id']]?.bytes, [1, 2, 3]);
    },
  );
  for (final typed in [false, true]) {
    testWidgets(
      'Capture dialog uses authenticated browser transport and keeps an offline recording (typed=$typed)',
      (tester) async {
        final store = FileStore();
        final h = PaperHandler(
          noteId: 'note',
          document: empty(typed),
          autosave: NoteAutosave(store),
        );
        addTearDown(h.dispose);
        final files = AttachmentHandler(paper: h);
        addTearDown(files.dispose);
        final editor = typed ? TypedNoteHandler(paper: h) : null;
        if (editor != null) addTearDown(editor.dispose);
        final auth = signedIn();
        await auth.account.check();
        var calls = 0;
        final client = MockClient((r) async {
          calls++;
          expect(r.headers['x-csrf-token'], 'csrf-1');
          expect(r.url.path, endsWith('/transcriptions/voice'));
          if (calls > 1) return FakeGateway.json({'error': 'Offline'}, 503);
          return FakeGateway.json({
            'data': {
              'text': 'Words',
              'segments': [cue],
            },
          });
        });
        final app =
            host(
                  Builder(
                    builder: (ctx) => TextButton(
                      onPressed: () =>
                          recordVoiceNote(ctx, files, typed: editor),
                      child: const Text('Open capture'),
                    ),
                  ),
                )
                as AppScope;
        await tester.pumpWidget(
          AppScope(
            preferences: app.preferences,
            service: app.service,
            account: auth.account,
            myNotes: MyNotesService(client: client, apiBase: apiBase),
            child: app.child,
          ),
        );
        await tester.tap(find.text('Open capture'));
        await tester.pumpAndSettle();
        final dialog = tester.widget<AudioNoteCaptureDialog>(
          find.byType(AudioNoteCaptureDialog),
        );
        final sample = RecordedAudioNote(
          bytes: Uint8List.fromList([1, 2, 3]),
          duration: const Duration(milliseconds: 500),
          peaks: [0.5],
        );
        await dialog.transcribe(sample);
        expect(store.files, isEmpty);
        expect(jsonEncode(h.document.toJson()), contains('Words'));
        await dialog.save(sample);
        sample.clear();
        expect(calls, 2);
        final saved = card(h);
        expect(saved['voice_cues'], isEmpty);
        expect(
          await h.files.store!.readAttachment(saved['file_id'] as String),
          [1, 2, 3],
        );
        await h.flushAll();
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
    testWidgets(
      'Published readers offer playback with stored cues, no edit or transcription (typed=$typed)',
      (tester) async {
        final doc = empty(typed);
        final data = doc.toJson();
        final key = typed ? 'blocks' : 'items';
        final h = PaperHandler(
          noteId: 'note',
          document: NoteDocument.fromJson({
            ...data,
            key: [
              ...data[key] as List,
              {
                'kind': 'file_card',
                'id': 'recording',
                'file_id': 'f',
                if (!typed) ...{'x': 50, 'y': 50, 'width': 200, 'height': 100},
                ...recording,
              },
            ],
          }, schema: doc.schema),
          autosave: NoteAutosave(FileStore()),
        );
        addTearDown(h.dispose);
        await tester.pumpWidget(
          host(NoteReader(handler: h, publicProjection: true)),
        );
        await tester.pump();
        final player = tester.widget<AudioNotePlayer>(
          find.byType(AudioNotePlayer),
        );
        expect(player.cues.single.text, 'Original');
        expect(player.duration, const Duration(milliseconds: 490));
        expect(player.peaks, [0.1, 0.9]);
        expect(player.onGenerateCues, isNull);
        expect(player.onSaveCues, isNull);
      },
    );
    test(
      'Voice recording and edited captions survive reopening and history (typed=$typed)',
      () async {
        final store = FileStore();
        PaperHandler open(NoteDocument doc) {
          final h = PaperHandler(
            noteId: 'note',
            document: doc,
            autosave: NoteAutosave(store),
          );
          addTearDown(h.dispose);
          return h;
        }

        final h = open(empty(typed));
        final files = AttachmentHandler(paper: h);
        addTearDown(files.dispose);
        final editor = typed ? TypedNoteHandler(paper: h) : null;
        if (editor != null) addTearDown(editor.dispose);
        expect(
          await files.addVoiceRecording(
            Uint8List.fromList([1, 2, 3]),
            'note.wav',
            'audio/wav',
            recording: recording,
            addTyped: editor == null
                ? null
                : (id, fid) => editor.changeRecording(
                    id,
                    fileId: fid,
                    recording: recording,
                  ),
          ),
          isTrue,
        );
        if (editor != null) {
          expect(isSimpleTyped(h.document), isTrue);
          expect(editor.insertTranscript('spoken ', 7), isTrue);
          expect(
            editor.controller.document.toPlainText(),
            'Before spoken after\n',
          );
        } else {
          expect(h.insertTextPart('spoken', 'spoken text'), isTrue);
        }
        final old = card(h);
        expect(
          h.saveVoiceCues(old, [
            {...cue, 'text': 'Edited'},
          ]),
          isTrue,
        );
        expect(h.saveVoiceCues(old, [cue]), isFalse);
        h.undo();
        expect(card(h)['voice_cues'], [cue]);
        h.redo();
        await h.flushAll();
        final saved = store.saved.last.document;
        final reopened = open(
          NoteDocument.fromJson(saved.toJson(), schema: saved.schema),
        );
        final item = card(reopened);
        expect(item['voice_cues'], [
          {...cue, 'text': 'Edited'},
        ]);
        expect(item['voice_peaks'], [0.1, 0.9]);
        expect(item['voice_duration_ms'], 490);
        expect(
          await reopened.files.store!.readAttachment(item['file_id'] as String),
          [1, 2, 3],
        );
        expect(store.files.length, 1);
      },
    );
    test(
      'Invalid timings reject the edit and discard orphan bytes (typed=$typed)',
      () async {
        final store = FileStore();
        final h = PaperHandler(
          noteId: 'note',
          document: empty(typed),
          autosave: NoteAutosave(store),
        );
        addTearDown(h.dispose);
        final files = AttachmentHandler(paper: h);
        addTearDown(files.dispose);
        final editor = typed ? TypedNoteHandler(paper: h) : null;
        if (editor != null) addTearDown(editor.dispose);
        final invalid = {
          ...recording,
          'voice_cues': [
            {...cue, 'end_ms': -1},
          ],
        };
        expect(
          await files.addVoiceRecording(
            Uint8List(3),
            'note.wav',
            'audio/wav',
            recording: invalid,
            addTyped: editor == null
                ? null
                : (id, fid) => editor.changeRecording(
                    id,
                    fileId: fid,
                    recording: invalid,
                  ),
          ),
          isFalse,
        );
        expect(store.files, isEmpty);
        expect(h.document.toJson(), empty(typed).toJson());
      },
    );
  }
}
