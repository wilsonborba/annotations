import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_cache.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:annotations_shared/presentation/frontend/handlers/pdf_page_renderer.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/reader_resources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'attachment_fixtures.dart';
import 'fixtures.dart';
import 'paper_canvas_test.dart' show handlerFor, setWindow;

Map<String, Object?> resource(String id, String kind) => {
  'id': id,
  'kind': kind,
  'x': 0,
  'y': id == 'pdf' ? 0 : 360,
  'width': 240,
  'height': kind == 'pdf_preview' ? 310 : 64,
  if (kind == 'pdf_preview') 'file_id': 'f-pdf',
  if (kind == 'link_card') 'url': 'https://example.invalid/read-only',
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AttachmentCache.defaultPdfPageRenderer = renderFirstPdfPage);

  for (final locale in ['en', 'pt-BR']) {
    testWidgets(
      'original filename and actions are ready before PDF preview at320dp $locale',
      (tester) async {
        await setWindow(tester, const Size(320, 640));
        final renderer = Completer<ui.Image?>();
        AttachmentCache.defaultPdfPageRenderer = (_, _) => renderer.future;
        final store = FileStore()
          ..put(
            pdfBytes,
            name: 'Original inspection report.pdf',
            type: 'application/pdf',
            id: 'f-pdf',
          );
        final document = NoteDocument.fromJson({
          'page': {
            'width': 1000,
            'background': {'kind': 'blank'},
          },
          'items': [
            resource('pdf', 'pdf_preview'),
            resource('link', 'link_card'),
          ],
        }, schema: DocumentSchema('note-original', 1));
        final paper = handlerFor(document, store: store);
        final before = jsonEncode(paper.document.toJson());
        final opened = <String>[];
        await tester.pumpWidget(
          AppScope(
            preferences: Preferences()..locale = locale,
            service: fixtureService(),
            child: MaterialApp(
              theme: appTheme(Brightness.light),
              home: Material(
                child: ReaderResources(
                  paper: paper,
                  onOpen: (id) async {
                    opened.add(id);
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Original inspection report.pdf'), findsOneWidget);
        expect(renderer.isCompleted, isFalse);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const Key('reader-resource-open-pdf')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('reader-resource-open-link')));
        await tester.pump();
        expect(opened, ['pdf', 'link']);
        paper.lockEditingControls = false;
        paper.locked = true;
        await tester.pump();
        expect(
          tester
              .widget<TextButton>(
                find.byKey(const Key('reader-resource-open-link')),
              )
              .onPressed,
          isNull,
        );
        expect(jsonEncode(paper.document.toJson()), before);
        expect(store.saved, isEmpty);
        renderer.complete(null);
        await tester.pump();
        await tester.pumpWidget(const SizedBox.shrink());
        paper.dispose();
      },
    );
  }

  test(
    'linked Typed resources resolve existing file and URL identities without a note write',
    () async {
      final store = FileStore()
        ..put(
          pdfBytes,
          name: 'Original typed report.pdf',
          type: 'application/pdf',
          id: 'f-pdf',
        );
      final document = NoteDocument.fromJson({
        'blocks': [
          {
            'id': 'pdf',
            'kind': 'pdf_preview',
            'file_id': 'f-pdf',
            'width': 240,
            'height': 310,
          },
          {
            'id': 'link',
            'kind': 'link_card',
            'url': 'https://example.invalid/typed',
          },
        ],
      }, schema: DocumentSchema('note-typed', 1));
      final paper = handlerFor(document, store: store);
      final before = jsonEncode(paper.document.toJson());
      final opened = <String>[];
      final handler = AttachmentHandler(
        paper: paper,
        launch: (uri) async {
          opened.add(uri.toString());
          return true;
        },
        openFile: (file) async {
          opened.add(file.name);
          return true;
        },
      );
      expect(await handler.open('pdf'), isTrue);
      expect(await handler.open('link'), isTrue);
      expect(opened, [
        'Original typed report.pdf',
        'https://example.invalid/typed',
      ]);
      expect(jsonEncode(paper.document.toJson()), before);
      expect(store.saved, isEmpty);
      handler.dispose();
      paper.dispose();
    },
  );
}
