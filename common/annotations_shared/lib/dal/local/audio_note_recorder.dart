import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import '../../domain/models/audio_note_media.dart';
import 'audio_note_files.dart';
import 'audio_note_wav.dart';

AudioNoteRecorder createAudioNoteRecorder() => PluginAudioNoteRecorder();

class PluginAudioNoteRecorder implements AudioNoteRecorder {
  final _levels = StreamController<AudioNoteLevel>.broadcast();
  _Recording? _recording;
  bool _disposed = false;

  @override
  bool get supported => supportsMicrophone;

  @override
  Stream<AudioNoteLevel> get levels => _levels.stream;

  @override
  Future<void> start() async {
    if (!supported || _disposed || _recording != null) {
      throw StateError('Microphone unavailable');
    }
    final recording = _recording = _Recording(AudioRecorder());
    final started = recording.start();
    try {
      await started.timeout(const Duration(seconds: 45));
      if (!identical(_recording, recording)) throw StateError('Cancelled');
      recording.elapsed.start();
      recording.meter = recording.recorder
          .onAmplitudeChanged(const Duration(milliseconds: 125))
          .listen(
            (sample) {
              if (!identical(_recording, recording) ||
                  recording.stopping != null) {
                return;
              }
              final level = math.pow(10, sample.current / 20).toDouble();
              _levels.add(
                AudioNoteLevel(
                  recording.elapsed.elapsed,
                  level.isFinite ? level.clamp(0.0, 1.0) : 0,
                ),
              );
            },
            onError: (_) {
              // The duration limit and recording remain valid without metering.
            },
          );
      recording.limit = Timer(audioNoteMaxDuration, () {
        if (!identical(_recording, recording)) return;
        unawaited(recording.capture().then<void>((_) {}, onError: (_, _) {}));
        _levels.add(const AudioNoteLevel(audioNoteMaxDuration, 0));
      });
    } catch (_) {
      if (identical(_recording, recording)) _recording = null;
      // Some OS prompts cannot be interrupted. Release the plugin as soon as
      // its pending call returns, even when this Dart operation times out.
      unawaited(recording.discardAfter(started));
      rethrow;
    }
  }

  @override
  Future<RecordedAudioNote> stop() async {
    final recording = _recording;
    if (recording == null) throw StateError('No recording');
    try {
      final audio = await recording.capture().timeout(
        const Duration(seconds: 15),
      );
      if (!identical(_recording, recording)) {
        audio.clear();
        throw StateError('Cancelled');
      }
      _recording = null;
      return audio;
    } catch (_) {
      if (identical(_recording, recording)) _recording = null;
      unawaited(
        recording.discardAfter(recording.stopping ?? Future<void>.value()),
      );
      rethrow;
    }
  }

  @override
  Future<void> cancel() async {
    final recording = _recording;
    _recording = null;
    if (recording != null) {
      recording.cancelled = true;
      unawaited(
        recording.discardAfter(
          recording.stopping ?? recording.starting ?? Future<void>.value(),
        ),
      );
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await cancel();
    await _levels.close();
  }
}

class _Recording {
  _Recording(this.recorder);

  final AudioRecorder recorder;
  final elapsed = Stopwatch();
  Future<void>? starting;
  Future<RecordedAudioNote>? stopping;
  RecordingFile? file;
  StreamSubscription<Amplitude>? meter;
  Timer? limit;
  bool cancelled = false;
  bool _closed = false;

  Future<void> start() => starting ??= _start();

  Future<void> _start() async {
    if (!kIsWeb && !await recorder.hasPermission()) {
      throw const MicrophonePermissionDenied();
    }
    if (cancelled) throw StateError('Cancelled');
    final target = file = await RecordingFile.create();
    if (cancelled) throw StateError('Cancelled');
    try {
      await recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: target.path,
      );
    } catch (error) {
      if (kIsWeb && error.toString().contains('NotAllowedError')) {
        throw const MicrophonePermissionDenied();
      }
      rethrow;
    }
  }

  Future<RecordedAudioNote> capture() => stopping ??= _capture();

  Future<RecordedAudioNote> _capture() async {
    limit?.cancel();
    elapsed.stop();
    await meter?.cancel();
    try {
      final path = await recorder.stop();
      if (path == null || file == null) {
        throw const FormatException('Empty recording');
      }
      final bytes = await file!.read(path);
      try {
        final audio = await compute(inspectAudioNoteWav, bytes);
        if (!identical(audio.bytes, bytes)) {
          bytes.fillRange(0, bytes.length, 0);
        }
        return audio;
      } catch (_) {
        bytes.fillRange(0, bytes.length, 0);
        rethrow;
      }
    } finally {
      await _close();
    }
  }

  Future<void> discardAfter(Future<void> operation) async {
    try {
      await operation;
      (await stopping)?.clear();
      if (stopping == null && !_closed) await recorder.cancel();
    } catch (_) {
      // Cleanup must also run when the platform fails to open or stop.
    } finally {
      await _close();
    }
  }

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    limit?.cancel();
    elapsed.stop();
    await meter?.cancel();
    try {
      await recorder.dispose();
    } catch (_) {
      // Continue to remove temporary audio when platform cleanup fails.
    } finally {
      try {
        await file?.dispose();
      } catch (_) {
        // Cache can already have been removed by the OS.
      }
    }
  }
}
