import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';

import '../design_goldens_test.dart' show loadAppFonts;

void invalidateLayoutCapturePaint(RenderObject object) {
  object.markNeedsPaint();
  object.visitChildren(invalidateLayoutCapturePaint);
}

Future<void> loadLayoutCaptureFonts() async {
  await loadAppFonts();
  final flutterRoot =
      Platform.environment['FLUTTER_ROOT'] ??
      Directory(
        Platform.resolvedExecutable,
      ).parent.parent.parent.parent.parent.path;
  final materialIcons = File(
    '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  );
  await (FontLoader('MaterialIcons')..addFont(
        materialIcons.readAsBytes().then(
          (bytes) => ByteData.sublistView(bytes),
        ),
      ))
      .load();
}
