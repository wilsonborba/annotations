import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:web/web.dart' as web;

import '../../domain/models/audio_note_media.dart';

bool get supportsMicrophone =>
    web.window.isSecureContext && web.window.navigator.has('mediaDevices');

class RecordingFile {
  RecordingFile._();

  String get path => '';

  static Future<RecordingFile> create() async => RecordingFile._();

  Future<Uint8List> read(String result) async {
    if (!result.startsWith('blob:')) {
      throw const FormatException('Unexpected recording resource');
    }
    try {
      final response = await web.window.fetch(result.toJS).toDart;
      if (!response.ok) throw const FormatException('Recording unavailable');
      final blob = await response.blob().toDart;
      if (blob.size > audioNoteMaxBytes) {
        throw const FormatException('Recording exceeds the audio size limit');
      }
      return (await blob.arrayBuffer().toDart).toDart.asUint8List();
    } finally {
      web.URL.revokeObjectURL(result);
    }
  }

  Future<void> dispose() async {}
}

class PlaybackFile {
  PlaybackFile._(this.source, this._url);
  final Source source;
  final String _url;

  static Future<PlaybackFile> create(
    Uint8List bytes,
    String contentType,
  ) async {
    final blob = web.Blob(
      [bytes.toJS].toJS,
      web.BlobPropertyBag(type: contentType),
    );
    final url = web.URL.createObjectURL(blob);
    return PlaybackFile._(UrlSource(url, mimeType: contentType), url);
  }

  Future<void> dispose() async => web.URL.revokeObjectURL(_url);
}
