import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../../domain/models/local_note.dart';

/// Opens a stored file in the apps of an Android device (annotations#89).
///
/// Android does not let another app read a `file://` link. The file is copied
/// under its own name to the shared cache folder, and the app sends Android's
/// standard open request for it. Android then offers the apps that open the
/// file type, or opens the app that the user chose to use always.
final class NativeOpen {
  NativeOpen({MethodChannel? channel, Future<Directory> Function()? cache})
    : _channel = channel ?? const MethodChannel(channelName),
      _cache = cache ?? getTemporaryDirectory;

  static const channelName = 'com.asodya.annotations/open_file';

  /// The cache folder that the Android app shares (res/xml/file_paths.xml).
  static const folder = 'open_files';

  final MethodChannel _channel;
  final Future<Directory> Function() _cache;

  /// Android and Apple use their native file presenters; Linux uses xdg-open.
  static bool get supported =>
      !kIsWeb &&
      const {
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      }.contains(defaultTargetPlatform);

  /// False when the stored file is missing or no app opens it.
  Future<bool> open(LocalAttachment file) async {
    try {
      final source = File(file.path);
      if (file.path.isEmpty || !await source.exists()) return false;
      final shared = Directory('${(await _cache()).path}/$folder');
      // Only the last opened file stays shared.
      if (await shared.exists()) await shared.delete(recursive: true);
      await shared.create(recursive: true);
      final copy = await source.copy(
        '${shared.path}/${safeFileName(file.name)}',
      );
      return await _channel.invokeMethod<bool>('openFile', {
            'path': copy.path,
            'mime_type': file.type,
          }) ??
          false;
    } on Object {
      return false;
    }
  }
}

/// The base name of [name] without folders, control characters or leading
/// dots; "file" when nothing is left.
@visibleForTesting
String safeFileName(String name) {
  final base = name
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
      .trim()
      .replaceFirst(RegExp(r'^\.+'), '');
  return base.isEmpty ? 'file' : base;
}
