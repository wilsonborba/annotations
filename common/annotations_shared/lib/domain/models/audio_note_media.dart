import 'dart:typed_data';

const audioNoteMaxDuration = Duration(minutes: 3);
const audioNoteMaxBytes = 24 * 1024 * 1024;

class AudioNoteLevel {
  const AudioNoteLevel(this.elapsed, this.peak);
  final Duration elapsed;
  final double peak;
}

class RecordedAudioNote {
  const RecordedAudioNote({
    required this.bytes,
    required this.duration,
    required this.peaks,
  });

  final Uint8List bytes;
  final Duration duration;
  final List<double> peaks;
  String get contentType => 'audio/wav';
  String get filename => 'voice-note.wav';

  void clear() => bytes.fillRange(0, bytes.length, 0);
}

class MicrophonePermissionDenied implements Exception {
  const MicrophonePermissionDenied();
}

abstract interface class AudioNoteRecorder {
  bool get supported;
  Stream<AudioNoteLevel> get levels;
  Future<void> start();
  Future<RecordedAudioNote> stop();
  Future<void> cancel();
  Future<void> dispose();
}

class AudioNoteCue {
  const AudioNoteCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;

  AudioNoteCue withText(String value) =>
      AudioNoteCue(start: start, end: end, text: value);

  @override
  bool operator ==(Object other) =>
      other is AudioNoteCue &&
      other.start == start &&
      other.end == end &&
      other.text == text;

  @override
  int get hashCode => Object.hash(start, end, text);
}

/// Transcript ranges are start-inclusive and end-exclusive; gaps have no cue.
int activeAudioNoteCue(List<AudioNoteCue> cues, Duration position) =>
    cues.indexWhere((cue) => position >= cue.start && position < cue.end);
