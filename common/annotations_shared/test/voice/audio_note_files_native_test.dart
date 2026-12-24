import 'dart:io';
import 'dart:typed_data';

import 'package:annotations_shared/dal/local/audio_note_files_native.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Directory cache;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('annotations-audio-test-');
    cache = Directory('${root.path}/Caches/com.asodya.annotations');
    expect(await cache.exists(), isFalse);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getTemporaryDirectory');
      return cache.path;
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  test(
    'recording creates a missing app cache and cleans up its own directory',
    () async {
      final recording = await RecordingFile.create();
      final file = File(recording.path);
      expect(file.parent.parent.path, cache.path);
      final bytes = [1, 2, 3];
      await file.writeAsBytes(bytes);
      expect(await recording.read(recording.path), bytes);
      await expectLater(
        recording.read('${root.path}/outside.wav'),
        throwsFormatException,
      );
      await recording.dispose();
      expect(await file.parent.exists(), isFalse);
      expect(await cache.exists(), isTrue);
    },
  );

  test(
    'playback creates a missing app cache and cleans up its own directory',
    () async {
      final bytes = Uint8List.fromList([4, 5, 6]);
      final playback = await PlaybackFile.create(bytes, 'audio/wav');
      final source = playback.source as DeviceFileSource;
      final file = File(source.path);
      expect(file.parent.parent.path, cache.path);
      expect(source.mimeType, 'audio/wav');
      expect(await file.readAsBytes(), bytes);
      await playback.dispose();
      expect(await file.parent.exists(), isFalse);
      expect(await cache.exists(), isTrue);
    },
  );
}
