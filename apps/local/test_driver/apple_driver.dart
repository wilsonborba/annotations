import 'dart:io';
import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() => integrationDriver(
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
