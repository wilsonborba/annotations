import 'dart:io';

Future<void> writeBackupFile(String path, String content) =>
    File(path).writeAsString(content, flush: true);

Future<String> readBackupFile(String path) => File(path).readAsString();
