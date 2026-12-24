import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';

import '../../domain/models/audio_note_media.dart';

bool get supportsMicrophone =>
    Platform.isAndroid ||
    Platform.isIOS ||
    Platform.isMacOS ||
    Platform.isLinux;

Future<Directory> _createAudioCache(String prefix) async {
  final cache = await getTemporaryDirectory();
  // On a fresh install the platform may return a cache path before it exists.
  await cache.create(recursive: true);
  return cache.createTemp(prefix);
}

class RecordingFile {
  RecordingFile._(this._directory);

  final Directory _directory;
  String get path => '${_directory.path}/voice.wav';

  static Future<RecordingFile> create() async {
    return RecordingFile._(await _createAudioCache('annotations-record-'));
  }

  Future<Uint8List> read(String result) async {
    if (result != path) {
      throw const FormatException('Unexpected recording path');
    }
    final file = File(path);
    if (await file.length() > audioNoteMaxBytes) {
      throw const FormatException('Recording exceeds the audio size limit');
    }
    return file.readAsBytes();
  }

  Future<void> dispose() => _directory.delete(recursive: true);
}

class PlaybackFile {
  PlaybackFile._(this.source, this._directory);
  final Source source;
  final Directory _directory;

  static Future<PlaybackFile> create(
    Uint8List bytes,
    String contentType,
  ) async {
    final directory = await _createAudioCache('annotations-playback-');
    try {
      final file = File('${directory.path}/audio.wav');
      await file.writeAsBytes(bytes);
      return PlaybackFile._(
        DeviceFileSource(file.path, mimeType: contentType),
        directory,
      );
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> dispose() => _directory.delete(recursive: true);
}
