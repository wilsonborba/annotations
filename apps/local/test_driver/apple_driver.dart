import 'dart:io';
import 'dart:convert';
import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
  responseDataCallback: (data) async {
    final safe = data?['nativeAuthLaunch'];
    if (safe is Map && {'iPhone', 'iPad'}.contains(safe['device'])) {
      final folder = Directory(
        Platform.environment['ANNOTATIONS_APPLE_EVIDENCE_DIR'] ??
            '.cache/apple-ci',
      );
      await folder.create(recursive: true);
      await File(
        '${folder.path}/${safe['device']}-auth-launch.json',
      ).writeAsString(jsonEncode(safe));
    }
  },
  onScreenshot: (name, bytes, [arguments]) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(name)) return false;
    final folder = Directory(
      Platform.environment['ANNOTATIONS_APPLE_EVIDENCE_DIR'] ??
          '.cache/apple-ci',
    );
    await folder.create(recursive: true);
    await File('${folder.path}/$name.png').writeAsBytes(bytes);
    return true;
  },
);
