import 'dart:io';
import 'dart:ui' as ui;

import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_canvas.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'paper_canvas_test.dart' show handlerFor, host, setWindow, stroke;

void main() {
  testWidgets(
    'saved ink remains above a live opaque card after reopen and zoom',
    (tester) async {
      await setWindow(tester, const Size(600, 500));
      final document = NoteDocument.fromJson({
        'page': {
          'width': 600,
          'background': {'kind': 'blank'},
        },
        'items': [
          stroke(
            'annotation',
            60,
            80,
            length: 200,
            width: 12,
            color: '#FF0000FF',
          ),
        ],
      }, schema: DocumentSchema('note-original', 1));
      for (final reopened in [
        document,
        NoteDocument.fromJson(document.toJson(), schema: document.schema),
      ]) {
        final handler = handlerFor(reopened);
        await tester.pumpWidget(
          host(
            RepaintBoundary(
              key: const Key('composite'),
              child: PaperCanvas(
                handler: handler,
                foreground: (_, view) =>
                    const ColoredBox(color: Color(0xFF00FF00)),
              ),
            ),
          ),
        );
        await tester.pump();
        for (final zoom in [1.0, 1.4]) {
          if (zoom != 1) handler.zoomBy(zoom, focal: const Offset(150, 100));
          await tester.pump();
          final boundary = tester.renderObject<RenderRepaintBoundary>(
            find.byKey(const Key('composite')),
          );
          await tester.runAsync(() async {
            final image = await boundary.toImage();
            final data = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            var red = 0;
            for (var i = 0; i < data.lengthInBytes; i += 4) {
              if (data.getUint8(i) > 200 && data.getUint8(i + 1) < 30) red++;
            }
            expect(red, greaterThan(1000));
            final directory =
                Platform.environment['ANNOTATIONS_INK_EVIDENCE_DIR'];
            if (directory != null && zoom == 1) {
              Directory(directory).createSync(recursive: true);
              File('$directory/ink-above-live-card.png').writeAsBytesSync(
                (await image.toByteData(
                  format: ui.ImageByteFormat.png,
                ))!.buffer.asUint8List(),
              );
            }
            image.dispose();
          });
        }
        await tester.pumpWidget(const SizedBox());
        handler.dispose();
      }
    },
  );
}
