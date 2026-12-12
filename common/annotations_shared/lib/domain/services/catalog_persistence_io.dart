import 'dart:io';

String? readCatalogFileSync(Object? target) {
  if (target is! File || !target.existsSync()) return null;
  return target.readAsStringSync();
}

void writeCatalogFileSync(Object? target, String content) {
  if (target is! File) return;
  target.parent.createSync(recursive: true);
  target.writeAsStringSync(content);
}
