import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../dal/remote/api_adapter.dart';
import '../../../dal/remote/browser_session_client.dart';
import '../../../dal/remote/voice_transcription_api_adapter.dart';
import '../../../domain/models/note_document.dart';
import '../../../domain/models/audio_note_media.dart';
import '../../../domain/models/transcription_session.dart';
import '../../../domain/services/note_autosave.dart' show SaveState;
import '../../../domain/services/note_views.dart';
import '../../../domain/services/rich_paste.dart' show sanitizePlainTextString;
import '../components/audio_note_capture.dart';
import '../components/audio_note_player.dart';
import '../components/controls.dart';
import '../components/icons.dart';
import '../components/scope.dart';
import '../handlers/attachment_cache.dart';
import '../handlers/attachment_handler.dart';
import '../handlers/paper_handler.dart';
import '../handlers/typed_note_handler.dart';
import 'paper/attachment_layer.dart' show confirmRemove;
import 'workspace/content_job_access_web.dart'
    show browserTranscriptionSessionProvider;

Future<VoiceTranscriptionResult> _transcribe(
  AppScope scope,
  Uint8List bytes,
) async {
  final installed = scope.installed;
  final account = scope.account;
  final session = installed != null
      ? TranscriptionSession.fromInstalledAccount(installed)
      : account == null
      ? null
      : await browserTranscriptionSessionProvider(account)();
  if (session == null) throw const TranscriptionSignInRequiredException();
  final api = scope.service.api;
  final transport = installed == null && account != null
      ? (ApiAdapter(
          base: api.base,
          client: BrowserSessionClient(
            account,
            scope.myNotes?.client ?? account.httpClient,
          ),
        )..onError = api.onError)
      : api;
  return VoiceTranscriptionApiAdapter(transport).transcribe(session, bytes);
}

List<Map<String, Object?>> _encode(List<AudioNoteCue> cues) => [
  for (final cue in cues)
    {
      'start_ms': cue.start.inMilliseconds,
      'end_ms': cue.end.inMilliseconds,
      'text': cue.text,
    },
];

Future<List<AudioNoteCue>> _generate(AppScope scope, Uint8List bytes) async {
  final result = await _transcribe(scope, bytes);
  if (result.segments.isEmpty) throw const FormatException('Missing captions');
  final cues = <AudioNoteCue>[];
  var previous = 0;
  for (final part in result.segments) {
    final text = sanitizePlainTextString(part.text).trim();
    if (text.isEmpty ||
        text.runes.length > 2000 ||
        part.startMs < previous ||
        part.endMs > 600000 ||
        cues.length == 1000) {
      throw const FormatException('Invalid captions');
    }
    cues.add(
      AudioNoteCue(
        start: Duration(milliseconds: part.startMs),
        end: Duration(milliseconds: part.endMs),
        text: text,
      ),
    );
    previous = part.startMs;
  }
  return cues;
}

/// The text-only action never creates a managed attachment.
Future<void> recordVoiceNote(
  BuildContext context,
  AttachmentHandler attachments, {
  TypedNoteHandler? typed,
}) async {
  final paper = attachments.paper;
  bool writable() =>
      context.mounted &&
      !paper.isDisposed &&
      paper.hasHistory &&
      paper.editingEnabled &&
      !paper.controlsLocked;
  if (!writable()) return;
  final scope = AppScope.of(context);
  final offset = typed?.controller.selection.extentOffset ?? 0;
  if (typed?.commitPending() == false) return;
  await showAudioNoteCapture(
    context,
    save: (audio) async {
      if (!writable()) throw StateError('Editor closed');
      // The recorder clears its buffer when dismissed. Web stores can retain
      // the supplied bytes until the next authenticated sync.
      List<AudioNoteCue> cues = const [];
      try {
        cues = await _generate(scope, audio.bytes);
      } on TranscriptionSessionChangedException {
        rethrow;
      } on Exception {
        // An offline recording is still useful. Its owner can request captions later.
      }
      if (!writable()) throw StateError('Editor closed');
      final recording = <String, Object?>{
        'voice_cues': _encode(cues),
        'voice_duration_ms': audio.duration.inMilliseconds,
        if (audio.peaks.isNotEmpty)
          'voice_peaks': audio.peaks.take(96).toList(),
      };
      final saved = await attachments.addVoiceRecording(
        Uint8List.fromList(audio.bytes),
        audio.filename,
        audio.contentType,
        recording: recording,
        addTyped: typed == null
            ? null
            : (id, fileId) => typed.changeRecording(
                id,
                fileId: fileId,
                recording: recording,
              ),
      );
      if (!saved) throw StateError('Could not place recording');
    },
    transcribe: (audio) async {
      if (!writable()) throw StateError('Editor closed');
      final transcript = (await _transcribe(scope, audio.bytes)).text;
      if (!writable()) throw StateError('Editor closed');
      final accepted =
          typed?.insertTranscript(transcript, offset) ??
          paper.insertTextPart(attachments.newId(), transcript);
      if (!accepted) throw StateError('Could not insert transcript');
    },
  );
}

/// Uses the current editor or reader's file port. Published readers only
/// receive bytes granted for the selected published note and representation.
class VoiceRecording extends StatelessWidget {
  const VoiceRecording({
    super.key,
    required this.files,
    required this.item,
    this.editor,
    this.typed,
  });
  final AttachmentCache files;
  final Map<String, Object?> item;
  final PaperHandler? editor;
  final TypedNoteHandler? typed;

  @override
  Widget build(BuildContext context) {
    final fileId = item['file_id'] as String;
    final cues = [
      for (final part in (item['voice_cues'] as List).whereType<Map>())
        if (part['start_ms'] is int &&
            part['end_ms'] is int &&
            part['text'] is String)
          AudioNoteCue(
            start: Duration(milliseconds: part['start_ms'] as int),
            end: Duration(milliseconds: part['end_ms'] as int),
            text: part['text'] as String,
          ),
    ];
    final writable =
        editor?.hasHistory == true &&
        editor!.editingEnabled &&
        !editor!.controlsLocked;
    Future<Uint8List> load() async {
      final bytes = await files.store?.readAttachment(fileId);
      if (bytes == null) throw StateError('Recording unavailable');
      return bytes;
    }

    var expected = item;
    Future<void> save(List<AudioNoteCue> updated) async {
      if (!context.mounted || editor == null || editor!.isDisposed) {
        throw StateError('Editor closed');
      }
      final encoded = _encode(updated);
      if (typed?.commitPending() == false ||
          !editor!.saveVoiceCues(expected, encoded)) {
        throw StateError('Recording changed');
      }
      expected = {...expected, 'voice_cues': encoded};
      await editor!.flushAll();
      if (!editor!.isDisposed && editor!.saveState.value == SaveState.failed) {
        throw StateError('Recording revision remains pending');
      }
    }

    return AudioNotePlayer(
      key: ValueKey(fileId),
      label: context.tr('voiceNote'),
      contentType: 'audio/wav',
      loadBytes: load,
      cues: cues,
      duration: item['voice_duration_ms'] is int
          ? Duration(milliseconds: item['voice_duration_ms'] as int)
          : null,
      peaks:
          (item['voice_peaks'] as List?)
              ?.whereType<num>()
              .map((v) => v.toDouble())
              .toList() ??
          const [],
      onSaveCues: writable ? save : null,
      onGenerateCues: writable && cues.isEmpty
          ? () async {
              final scope = AppScope.of(context);
              final bytes = await load();
              if (!context.mounted ||
                  editor!.isDisposed ||
                  !editor!.editingEnabled ||
                  editor!.controlsLocked) {
                throw StateError('Editor closed');
              }
              await save(await _generate(scope, bytes));
            }
          : null,
    );
  }
}

/// Outside the canvas so expanding a player never changes persisted geometry.
class VoiceStrip extends StatelessWidget {
  const VoiceStrip({
    super.key,
    required this.paper,
    this.editable = false,
    this.typed,
  });
  final PaperHandler paper;
  final bool editable;
  final TypedNoteHandler? typed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: paper,
    builder: (context, _) {
      final items = switch (paper.document) {
        PaperDocument d => d.itemsJson,
        TypedDocument d => d.blocks.map((b) => b.toJson()),
        _ => const <Map<String, Object?>>[],
      };
      final cards = items.where(isVoiceCard).toList();
      if (cards.isEmpty) return const SizedBox.shrink();
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.25,
        ),
        child: ListView.builder(
          primary: false,
          shrinkWrap: true,
          itemCount: cards.length,
          itemBuilder: (context, index) {
            final item = cards[index];
            final id = item['id'] as String;
            return Row(
              key: ValueKey(id),
              children: [
                Expanded(
                  child: VoiceRecording(
                    files: paper.files,
                    item: item,
                    editor: editable ? paper : null,
                    typed: typed,
                  ),
                ),
                if (editable &&
                    typed != null &&
                    paper.editingEnabled &&
                    !paper.controlsLocked)
                  AppIconButton(
                    icon: AppIcons.delete,
                    label: context.tr('cardRemove'),
                    onPressed: () async {
                      if (await confirmRemove(context) && context.mounted) {
                        typed!.changeRecording(id);
                      }
                    },
                  ),
              ],
            );
          },
        ),
      );
    },
  );
}
