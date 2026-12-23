import 'dart:async';
import 'dart:typed_data';

import 'package:annotations_shared/dal/local/audio_note_wav.dart';
import 'package:annotations_shared/domain/models/audio_note_media.dart';
import 'package:annotations_shared/presentation/frontend/components/audio_note_capture.dart';
import 'package:annotations_shared/presentation/frontend/components/audio_note_player.dart';
import 'package:annotations_shared/presentation/frontend/components/audio_note_transcript.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const cues = [
  AudioNoteCue(
    start: Duration(seconds: 1),
    end: Duration(seconds: 3),
    text: 'Check the delivery dates.',
  ),
  AudioNoteCue(
    start: Duration(seconds: 4),
    end: Duration(seconds: 6),
    text: 'Send the revised copy.',
  ),
];

Uint8List _wav() {
  final bytes = Uint8List(44 + 16000 * 2);
  final view = ByteData.sublistView(bytes);
  void tag(int offset, String name) => bytes.setAll(offset, name.codeUnits);
  void short(int offset, int sample) =>
      view.setUint16(offset, sample, Endian.little);
  void long(int offset, int sample) =>
      view.setUint32(offset, sample, Endian.little);
  tag(0, 'RIFF');
  long(4, bytes.length - 8);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  long(16, 16);
  short(20, 1);
  short(22, 1);
  long(24, 16000);
  long(28, 32000);
  short(32, 2);
  short(34, 16);
  tag(36, 'data');
  long(40, bytes.length - 44);
  view.setInt16(44, -32768, Endian.little);
  return bytes;
}

class _Recorder implements AudioNoteRecorder {
  final changes = StreamController<AudioNoteLevel>.broadcast();
  bool started = false;
  bool disposed = false;

  @override
  bool get supported => true;

  @override
  Stream<AudioNoteLevel> get levels => changes.stream;

  @override
  Future<void> start() async => started = true;

  @override
  Future<RecordedAudioNote> stop() async => inspectAudioNoteWav(_wav());

  @override
  Future<void> cancel() async => started = false;

  @override
  Future<void> dispose() async {
    disposed = true;
    await changes.close();
  }
}

void main() {
  test('WAV duration and peaks come from PCM samples', () {
    final result = inspectAudioNoteWav(_wav());
    expect(result.duration, const Duration(seconds: 1));
    expect(result.contentType, 'audio/wav');
    expect(result.peaks.first, 1);
    expect(result.peaks.skip(1), everyElement(0));
    expect(() => inspectAudioNoteWav(Uint8List(44)), throwsFormatException);
    result.clear();
    expect(result.bytes, everyElement(0));
  });

  test('cue timing is start-inclusive and end-exclusive with gaps', () {
    expect(activeAudioNoteCue(cues, Duration.zero), -1);
    expect(activeAudioNoteCue(cues, const Duration(seconds: 1)), 0);
    expect(activeAudioNoteCue(cues, const Duration(seconds: 3)), -1);
    expect(activeAudioNoteCue(cues, const Duration(milliseconds: 4500)), 1);
    expect(activeAudioNoteCue(cues, const Duration(seconds: 6)), -1);
  });

  for (final width in [390.0, 1024.0]) {
    testWidgets(
      'transcript adapts at width $width and exposes edits only to owners',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 760);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AudioNotePlayer(
                loadBytes: () async => _wav(),
                contentType: 'audio/wav',
                label: 'Voice note',
                duration: const Duration(seconds: 6),
                cues: cues,
              ),
            ),
          ),
        );
        await tester.tap(find.text('Show transcript'));
        await tester.pumpAndSettle();
        expect(
          find.byType(Dialog),
          width < 600 ? findsNothing : findsOneWidget,
        );
        expect(find.text('Check the delivery dates.'), findsOneWidget);
        expect(find.text('Edit transcript'), findsNothing);
        expect(
          find.descendant(
            of: find.byType(AudioNoteTranscript),
            matching: find.byTooltip('Play audio'),
          ),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets('actual playhead selects the cue and tapping a phrase seeks', (
    tester,
  ) async {
    final position = ValueNotifier(const Duration(seconds: 1));
    final phrases = ValueNotifier(cues);
    final seek = <Duration>[];
    addTearDown(position.dispose);
    addTearDown(phrases.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioNoteTranscript(
            cues: phrases,
            position: position,
            seek: seek.add,
            transport: const SizedBox(),
          ),
        ),
      ),
    );
    Finder cue(String text) => find.widgetWithText(TextButton, text);
    Color? foreground(String text) => tester
        .widget<TextButton>(cue(text))
        .style
        ?.foregroundColor
        ?.resolve({});
    final initial = foreground(cues.first.text);
    position.value = const Duration(milliseconds: 4500);
    await tester.pumpAndSettle();
    expect(foreground(cues[1].text), initial);
    expect(foreground(cues.first.text), isNot(initial));
    await tester.tap(cue(cues[1].text));
    expect(seek, [cues[1].start]);
  });

  testWidgets('owner edits phrase text while preserving times', (tester) async {
    List<AudioNoteCue>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioNotePlayer(
            loadBytes: () async => _wav(),
            contentType: 'audio/wav',
            label: 'Voice note',
            cues: cues,
            onClose: () => fail('Transcript interaction dismissed the player'),
            onSaveCues: (value) async => saved = value,
          ),
        ),
      ),
    );
    await tester.tap(find.text('Show transcript'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit transcript').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send the revised copy.').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('audio-note-cue-field-1')),
      'Send the final revised copy.',
    );
    await tester.tap(find.byKey(const Key('audio-note-save-cues')));
    await tester.pumpAndSettle();
    expect(saved, [cues[0], cues[1].withText('Send the final revised copy.')]);
    expect(find.text('Send the final revised copy.'), findsOneWidget);
  });

  testWidgets('stop previews audio and submits only the chosen action', (
    tester,
  ) async {
    final recorder = _Recorder();
    int saves = 0, transcriptions = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => AudioNoteCaptureDialog(
                  recorder: recorder,
                  save: (_) async => saves++,
                  transcribe: (audio) async {
                    expect(audio.duration, const Duration(seconds: 1));
                    transcriptions++;
                  },
                ),
              ),
              child: const Text('Open recorder'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open recorder'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start recording'));
    await tester.pumpAndSettle();
    expect(recorder.started, isTrue);
    await tester.tap(find.text('Stop recording'));
    await tester.pumpAndSettle();
    expect(find.text('Preview recording'), findsOneWidget);
    expect(saves + transcriptions, 0);
    await tester.tap(find.text('Transcribe to text'));
    await tester.pumpAndSettle();
    expect(saves, 0);
    expect(transcriptions, 1);
    expect(recorder.disposed, isTrue);
  });
}
