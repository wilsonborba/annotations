import 'dart:convert';

import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/local/reports_private_cache.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_canvas.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_test.dart'
    show FakeGateway, apiBase, location, openApp, signedIn;
import 'design_goldens_test.dart' show loadAppFonts;

/// annotations#86: a synced note opens and reads in the browser, from the
/// account routes of annotations_api through the gateway session.

String t(String key) => translate(key, 'en');

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQ'
  'DwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

final original = {
  'page': {
    'width': 1000,
    'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
  },
  'items': [
    {
      'id': 't1',
      'kind': 'text',
      'x': 40,
      'y': 60,
      'width': 300,
      'height': 40,
      'spans': [
        {'text': 'Cell cycle'},
      ],
    },
    {
      'id': 'i1',
      'kind': 'image',
      'x': 500,
      'y': 60,
      'width': 40,
      'height': 40,
      'file_id': 'f1',
    },
  ],
};

final typed = {
  'blocks': [
    {
      'id': 'h',
      'kind': 'heading',
      'level': 1,
      'spans': [
        {'text': 'Typed cell cycle'},
      ],
    },
  ],
};

Map<String, Object?> detail(
  String id, {
  String title = 'Biology',
  String main = 'original',
  bool withTyped = false,
}) => {
  'note_id': id,
  'client_note_id': 'local_$id',
  'main_representation': main,
  'revision': 2,
  'title': title,
  'updated_at': 1794996000,
  'published': false,
  // The API orders the representations by name.
  'representations': [
    {
      'representation': 'original',
      'revision_id': 'r_o',
      'schema_version': 1,
      'document': original,
    },
    if (withTyped)
      {
        'representation': 'typed',
        'revision_id': 'r_t',
        'schema_version': 1,
        'document': typed,
      },
  ],
};

FakeGateway withNote({bool withTyped = false, String main = 'original'}) =>
    signedIn()
      ..notes = [
        {
          'note_id': 'n1',
          'title': 'Biology',
          'updated_at': 1794996000,
          'published': null,
        },
      ]
      ..details = {'n1': detail('n1', withTyped: withTyped, main: main)}
      ..files = {'f1': (name: 'cell.png', type: 'image/png', bytes: png)};

NoteReader reader(WidgetTester tester) =>
    tester.widget<NoteReader>(find.byType(NoteReader));

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a note of My notes opens in the reader, read only', (
    tester,
  ) async {
    final g = withNote();
    await openApp(tester, g, '/v1/me/notes');
    await tester.tap(find.byKey(const Key('my-note-n1')));
    await tester.pumpAndSettle();
    expect(location(tester), '/v1/me/notes/n1');
    expect(
      tester.widget<Text>(find.byKey(const Key('my-note-title'))).data,
      'Biology',
    );
    expect(find.text(t('notePrivate')), findsOneWidget);
    expect(
      find.textContaining('Last saved to cloud: 2026-11-18'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('my-note-original')), findsOneWidget);
    expect(find.byKey(const Key('note-reader')), findsOneWidget);
    expect(find.byKey(const Key('my-note-switch')), findsNothing);
    expect(find.byType(TextField), findsNothing, reason: 'read only');
    // The private reader keeps the app bar of My notes, not the landing tabs.
    expect(find.byKey(const Key('tab-tabOverview')), findsNothing);
    expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the files of the note come from the account file routes', (
    tester,
  ) async {
    final g = withNote();
    await openApp(tester, g, '/v1/me/notes/n1');
    final handler = reader(tester).handler;
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && handler.files.image('f1') == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    await tester.pump();
    expect(handler.files.image('f1'), isNotNull);
    expect(handler.files.info('f1')?.name, 'cell.png');
    expect(handler.files.info('f1')?.type, 'image/png');
    expect(g.count('GET /apps/annotations/v1/me/files/f1/content'), 1);
    expect(g.count('GET /apps/annotations/v1/me/files/f1'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Original and Typed: the note opens on its main view', (
    tester,
  ) async {
    final g = withNote(withTyped: true, main: 'typed');
    await openApp(tester, g, '/v1/me/notes/n1');
    expect(find.byKey(const Key('my-note-switch')), findsOneWidget);
    expect(find.byKey(const Key('my-note-typed')), findsOneWidget);
    expect(find.text('Typed cell cycle', findRichText: true), findsWidgets);
    await tester.tap(find.text(t('viewOriginal')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('my-note-original')), findsOneWidget);
    expect(find.byKey(const Key('note-reader')), findsOneWidget);
    // The switch reads the loaded note again: no new request.
    expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Reports, task and quiz cards load with the live account', (
    tester,
  ) async {
    await openApp(tester, withNote(), '/v1/me/notes/n1');
    final r = reader(tester);
    expect(r.publicProjection, isFalse);
    expect(r.trustedReportsAccountId, 'user-ana');
    expect(r.reportsSource, isNotNull);
    // A shared browser keeps no private Reports data.
    expect(r.reportsSource!.cache, isA<NoReportsPrivateCache>());
    expect(r.loadTaskCard, isNotNull);
    expect(r.loadQuizCard, isNotNull);
  });

  testWidgets('a note not in the account shows Not found and goes back', (
    tester,
  ) async {
    final g = withNote();
    await openApp(tester, g, '/v1/me/notes/other');
    expect(find.byKey(const Key('my-note-missing')), findsOneWidget);
    expect(find.byKey(const Key('my-notes-error')), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('my-note-missing')),
        matching: find.text(t('myNotes')),
      ),
    );
    await tester.pumpAndSettle();
    expect(location(tester), '/v1/me/notes');
    expect(find.byKey(const Key('my-note-n1')), findsOneWidget);
  });

  testWidgets('signed out, the link asks to sign in and keeps the note', (
    tester,
  ) async {
    final g = FakeGateway()
      ..details = {'n1': detail('n1')}
      ..files = withNote().files;
    await openApp(tester, g, '/v1/me/notes/n1');
    expect(find.byKey(const Key('my-notes-signed-out')), findsOneWidget);
    expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 0);
    await tester.tap(find.byKey(const Key('my-notes-sign-in')));
    await tester.pumpAndSettle();
    expect(g.opened, hasLength(1));
    final kept = await tester.runAsync(
      () async => (await SharedPreferences.getInstance()).getString(
        'annotations.after_login',
      ),
    );
    expect(kept, '/v1/me/notes/n1');
  });

  testWidgets('a refused note call signs out once', (tester) async {
    final g = withNote()..detailStatus = 401;
    await openApp(tester, g, '/v1/me/notes/n1');
    expect(find.byKey(const Key('my-notes-signed-out')), findsOneWidget);
    expect(find.byKey(const Key('my-note')), findsNothing);
    expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 1);
    expect(g.count('GET /user/info/v1/'), 1);
  });

  testWidgets('a session that ends drops the note and its readers', (
    tester,
  ) async {
    final g = withNote(withTyped: true);
    await openApp(tester, g, '/v1/me/notes/n1');
    final PaperHandler handler = reader(tester).handler;
    g.account.expire();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('my-notes-signed-out')), findsOneWidget);
    expect(find.text('Biology'), findsNothing);
    expect(find.byType(NoteReader), findsNothing);
    // The handler of the old session is disposed, not kept.
    expect(() => handler.addListener(() {}), throwsFlutterError);
    expect(tester.takeException(), isNull);
  });

  testWidgets('My notes lists every page of the account', (tester) async {
    final g = signedIn()
      ..pageSize = 2
      ..notes = [
        for (var i = 1; i <= 5; i++)
          {
            'note_id': 'n$i',
            'title': 'Note $i',
            'updated_at': 1794996000,
            'published': null,
          },
      ];
    await openApp(tester, g, '/v1/me/notes');
    for (var i = 1; i <= 5; i++) {
      expect(find.text('Note $i'), findsOneWidget);
    }
    expect(g.count('GET /apps/annotations/v1/me/notes'), 3);
  });

  group('MyNotesService', () {
    test(
      'a file the API does not serve is null; a missing name is the id',
      () async {
        final service = MyNotesService(
          apiBase: apiBase,
          client: MockClient((r) async {
            final path = r.url.path;
            if (path.endsWith('/me/files/f1/content')) {
              return http.Response.bytes(
                png,
                200,
                headers: {'content-type': 'image/png; charset=binary'},
              );
            }
            return http.Response('{}', 404);
          }),
        );
        final kept = await service.file('f1');
        expect(kept?.info.name, 'f1');
        expect(kept?.info.type, 'image/png');
        expect(kept?.bytes, png);
        expect(await service.file('f2'), isNull);
      },
    );

    test('a repeated cursor ends the list instead of looping', () async {
      var calls = 0;
      final service = MyNotesService(
        apiBase: apiBase,
        client: MockClient((r) async {
          calls++;
          // A loop would ask a third time: fail at once instead of hanging.
          if (calls > 2) return http.Response('{}', 500);
          return http.Response(
            jsonEncode({
              'items': [
                {'note_id': 'n$calls', 'updated_at': 0},
              ],
              'next_cursor': 'same',
            }),
            200,
          );
        }),
      );
      final notes = await service.list();
      expect(notes.map((n) => n.id), ['n1', 'n2']);
      expect(calls, 2);
    });

    test('the detail keeps each known representation and its schema', () {
      final note = MyNoteDetail.fromJson({
        ...detail('n1', withTyped: true, main: 'typed'),
        'representations': [
          ...(detail('n1', withTyped: true)['representations'] as List),
          {'representation': 'other', 'document': <String, Object?>{}},
          {'representation': 'typed_no_doc'},
        ],
      });
      expect(note.main, 'typed');
      expect(note.documents.keys, ['original', 'typed']);
      expect(note.documents['typed']!.schemaVersion, 1);
    });
  });

  testWidgets(
    'failed /me/files/{id} shows retryable error banner and recovers on retry, and previewable image opens dialog',
    (tester) async {
      var failFile = true;
      final g = signedIn()
        ..notes = [
          {
            'note_id': 'n1',
            'title': 'Biology',
            'updated_at': 1794996000,
            'published': null,
          },
        ]
        ..details = {'n1': detail('n1')}
        ..files = {'f1': (name: 'cell.png', type: 'image/png', bytes: png)};
      final gatewayWithStub = _ClientOverrideGateway(g, (r) async {
        if (failFile && r.url.path.contains('/me/files/f1')) {
          return http.Response('{}', 500);
        }
        return g.handle(r);
      });
      await openApp(tester, gatewayWithStub, '/v1/me/notes/n1');

      await tester.runAsync(() async {
        for (
          var i = 0;
          i < 30 &&
              find
                  .byKey(const Key('my-note-media-error'))
                  .evaluate()
                  .isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pump();
      expect(find.byKey(const Key('my-note-media-error')), findsOneWidget);
      expect(find.byKey(const Key('reader-resource-retry-i1')), findsOneWidget);

      failFile = false;
      await tester.tap(find.byKey(const Key('reader-resource-retry-i1')));
      await tester.runAsync(() async {
        final handler = reader(tester).handler;
        for (var i = 0; i < 40 && handler.files.image('f1') == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pump();
      expect(find.byKey(const Key('my-note-media-error')), findsNothing);
      expect(find.byKey(const Key('reader-resource-open-i1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('reader-resource-open-i1')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('reader-attachment-preview-dialog')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('reader-preview-download')), findsOneWidget);
      await tester.tap(find.byKey(const Key('reader-preview-close')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('reader-attachment-preview-dialog')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'MyNotesPage paginates 10 notes per page, filters, searches, and shows stats',
    (tester) async {
      final notes = <Map<String, Object?>>[
        for (var i = 1; i <= 15; i++)
          {
            'note_id': 'p-$i',
            'title': 'Note ${i.toString().padLeft(2, '0')}',
            'created_at': 1795000000 - i * 100,
            'updated_at': 1795000000 - i * 100,
            'published': i <= 4,
          },
      ];
      final gateway = signedIn()..notes = notes;
      await openApp(tester, gateway, '/v1/me/notes', width: 1300);

      expect(find.byKey(const Key('my-notes-stats')), findsOneWidget);
      expect(find.byKey(const Key('my-notes-pagination')), findsOneWidget);
      expect(find.text('Showing 1-10 of 15'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-1')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-10')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-11')), findsNothing);

      final nextBtn = find.byKey(const Key('my-notes-page-next'));
      await tester.ensureVisible(nextBtn);
      await tester.tap(nextBtn);
      await tester.pumpAndSettle();

      expect(find.text('Showing 11-15 of 15'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-11')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-15')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-1')), findsNothing);

      final prevBtn = find.byKey(const Key('my-notes-page-prev'));
      await tester.ensureVisible(prevBtn);
      await tester.tap(prevBtn);
      await tester.pumpAndSettle();
      expect(find.text('Showing 1-10 of 15'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('my-notes-filter-published')),
      );
      await tester.tap(find.byKey(const Key('my-notes-filter-published')));
      await tester.pumpAndSettle();
      expect(find.text('Showing 1-4 of 4'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-4')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-5')), findsNothing);

      await tester.enterText(
        find.byKey(const Key('my-notes-search')),
        'Note 03',
      );
      await tester.pumpAndSettle();
      expect(find.text('Showing 1-1 of 1'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-3')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'NoteReader clips paper inside an opaque bordered frame and header navigates back',
    (tester) async {
      final g = withNote(withTyped: true);
      await openApp(tester, g, '/v1/me/notes/n1', width: 1300);

      expect(find.byKey(const Key('my-note-header-card')), findsOneWidget);
      expect(find.byKey(const Key('bar-my-notes')), findsOneWidget);
      expect(find.byKey(const Key('bar-notes')), findsOneWidget);
      expect(find.byKey(const Key('bar-instant')), findsOneWidget);
      expect(find.byKey(const Key('tab-tabOverview')), findsNothing);

      final frame = tester.widget<Container>(
        find.byKey(const Key('reader-paper-frame')),
      );
      expect(frame.clipBehavior, Clip.antiAlias);
      expect(
        find.descendant(
          of: find.byKey(const Key('note-reader')),
          matching: find.byType(ClipRect),
        ),
        findsWidgets,
      );
      expect(find.byType(PaperCanvas), findsOneWidget);

      await tester.tap(find.byKey(const Key('my-note-back')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/me/notes');
      expect(tester.takeException(), isNull);
    },
  );
}

final class _ClientOverrideGateway extends FakeGateway {
  _ClientOverrideGateway(this.inner, this.overrideHandle)
    : super(alive: inner.alive, notes: inner.notes) {
    details = inner.details;
    files = inner.files;
    cookies.addAll(inner.cookies);
    uuid = inner.uuid;
    email = inner.email;
  }

  final FakeGateway inner;
  final Future<http.Response> Function(http.Request) overrideHandle;

  @override
  Future<http.Response> handle(http.Request r) => overrideHandle(r);
}
