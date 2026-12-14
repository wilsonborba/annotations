import 'dart:convert';

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/domain/services/web_cloud_note_store.dart';
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_test.dart'
    show
        FakeGateway,
        apiBase,
        fakeAes,
        gateway,
        key,
        location,
        openApp,
        signedIn;
import 'design_goldens_test.dart' show loadAppFonts;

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
      'y': 64,
      'width': 304,
      'height': 40,
      'spans': [
        {'text': 'Cell cycle'},
      ],
    },
    {
      'id': 'i1',
      'kind': 'image',
      'x': 504,
      'y': 64,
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
  List<String> tags = const [],
  List<String> projectIds = const [],
}) => {
  'note_id': id,
  'client_note_id': 'local_$id',
  'main_representation': main,
  'revision': 2,
  'title': title,
  'tags': tags,
  'project_ids': projectIds,
  'updated_at': 1794996000,
  'published': false,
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

FakeGateway withNote({
  bool withTyped = false,
  String main = 'original',
  List<String> tags = const [],
  List<String> projectIds = const [],
}) => signedIn()
  ..notes = [
    {
      'note_id': 'n1',
      'title': 'Biology',
      'tags': tags,
      'project_ids': projectIds,
      'updated_at': 1794996000,
      'published': null,
    },
  ]
  ..details = {
    'n1': detail(
      'n1',
      withTyped: withTyped,
      main: main,
      tags: tags,
      projectIds: projectIds,
    ),
  }
  ..files = {'f1': (name: 'cell.png', type: 'image/png', bytes: png)};

void main() {
  setUpAll(loadAppFonts);

  testWidgets('a note of My notes opens in the full Web note editor', (
    tester,
  ) async {
    final g = withNote();
    await openApp(tester, g, '/v1/me/notes');
    await tester.tap(find.byKey(const Key('my-note-n1')));
    await tester.pumpAndSettle();
    expect(location(tester), '/v1/me/notes/n1');
    expect(find.byType(NoteEditorPage), findsOneWidget);
    expect(find.byType(PaperScreen), findsOneWidget);
    expect(find.byType(NoteReader), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('editor-note-title')))
          .controller
          ?.text,
      'Biology',
    );
    expect(find.byKey(const Key('editor-back')), findsOneWidget);
    expect(find.byKey(const Key('tab-tabOverview')), findsNothing);
    expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('attached media hydrates via /me/files into PaperScreen', (
    tester,
  ) async {
    final g = withNote();
    await openApp(tester, g, '/v1/me/notes/n1');
    final paper = tester.widget<PaperScreen>(find.byType(PaperScreen));
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && paper.handler.files.image('f1') == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    await tester.pump();
    expect(paper.handler.files.image('f1'), isNotNull);
    expect(paper.handler.files.info('f1')?.name, 'cell.png');
    expect(g.count('GET /apps/annotations/v1/me/files/f1/content'), 1);
    expect(g.count('GET /apps/annotations/v1/me/files/f1'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Original and Typed: editor opens main view and switches cleanly',
    (tester) async {
      final g = withNote(withTyped: true, main: 'typed');
      await openApp(tester, g, '/v1/me/notes/n1', width: 1300);
      expect(find.byType(TypedNoteEditor), findsOneWidget);
      expect(find.text('Typed cell cycle', findRichText: true), findsWidgets);
      await tester.tap(find.byKey(const Key('editor-view-original')));
      await tester.pumpAndSettle();
      expect(find.byType(PaperScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'New note button creates a cloud note with web provenance and opens editor',
    (tester) async {
      final g = signedIn();
      await openApp(tester, g, '/v1/me/notes', width: 1440);
      await tester.tap(find.byKey(const Key('my-notes-new-btn')));
      await tester.pumpAndSettle();

      expect(g.recordedNoteCreates, hasLength(1));
      final prov = g.recordedNoteCreates.single['provenance'] as Map;
      expect((prov['origin'] as Map)['platform'], 'web');
      expect(find.byType(NoteEditorPage), findsOneWidget);
      expect(location(tester), startsWith('/v1/me/notes/srv-'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'editing title saves via PATCH with If-Match and web provenance',
    (tester) async {
      final g = withNote();
      await openApp(tester, g, '/v1/me/notes/n1', width: 1440);
      await tester.enterText(
        find.byKey(const Key('editor-note-title')),
        'Updated Biology',
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(g.recordedNotePatches, hasLength(1));
      final patch = g.recordedNotePatches.single;
      expect((patch['metadata'] as Map)['title'], 'Updated Biology');
      expect(
        ((patch['provenance'] as Map)['last_content_edit'] as Map)['platform'],
        'web',
      );
      expect(g.recordedIfMatches, contains('"2"'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'HTTP 409 conflict prompts under Ask policy and recovers via banner overwrite',
    (tester) async {
      final g = withNote()..conflictNextPutRevision = 9;
      await openApp(tester, g, '/v1/me/notes/n1', width: 1440);
      await tester.tap(find.byKey(const Key('editor-sync-status-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sync-policy-ask')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      final paper = tester.widget<PaperScreen>(find.byType(PaperScreen));
      expect(
        paper.handler.insertContentJobText('job-1', 'New paragraph from web'),
        isTrue,
      );
      await tester.runAsync(() => paper.handler.autosave.flush());
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('sync-conflict-dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sync-conflict-cancel')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('editor-cloud-conflict-banner')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('editor-conflict-reload')), findsOneWidget);
      expect(
        find.byKey(const Key('editor-conflict-overwrite')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('editor-conflict-overwrite')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('editor-cloud-conflict-banner')),
        findsNothing,
      );
      expect(g.recordedIfMatches, contains('"9"'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a note not in the account shows Not found and goes back', (
    tester,
  ) async {
    final g = withNote();
    await openApp(tester, g, '/v1/me/notes/other');
    expect(find.byKey(const Key('editor-missing')), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-back')));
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
    expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 1);
    expect(g.count('GET /user/info/v1/'), 1);
  });

  testWidgets(
    '3-region shell enforces constraints, summary metrics, sort, list/grid, Cmd+K, Groups, and Tags',
    (tester) async {
      final notes = <Map<String, Object?>>[
        for (var i = 1; i <= 15; i++)
          {
            'note_id': 'p-$i',
            'title': i == 3
                ? 'Zebra Biology'
                : 'Note ${i.toString().padLeft(2, '0')}',
            'tags': i <= 3 ? ['exam'] : const <String>[],
            'project_ids': i == 1 ? ['proj-1'] : const <String>[],
            'created_at': 1795000000 - i * 100,
            'updated_at': 1795000000 - i * 100,
            'published': i <= 3,
          },
      ];
      final gateway = signedIn()
        ..notes = notes
        ..projects = [
          {
            'project_id': 'proj-1',
            'name': 'Physics Study',
            'revision': 1,
            'created_at': 1794990000,
            'updated_at': 1794990000,
          },
        ];
      await openApp(tester, gateway, '/v1/me/notes', width: 1440);

      // Zero forbidden sidebar items and zero fake bell/chart text.
      expect(find.text('Collections'), findsNothing);
      expect(find.text('Trash'), findsNothing);
      expect(find.text('Settings'), findsNothing);
      expect(find.text('Up to date'), findsNothing);
      expect(find.byKey(const Key('sidebar-cloud-sync')), findsOneWidget);
      expect(find.textContaining('Last synced'), findsOneWidget);

      // Stats strip: 15 total, 12 private (80%), 3 published (20%).
      expect(find.byKey(const Key('my-notes-stats')), findsOneWidget);
      expect(find.text('80% of total'), findsOneWidget);
      expect(find.text('20% of total'), findsOneWidget);

      // Pagination 10 per page.
      expect(find.byKey(const Key('my-notes-pagination')), findsOneWidget);
      expect(find.text('Showing 1-10 of 15'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-1')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-10')), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-11')), findsNothing);

      await tester.ensureVisible(find.byKey(const Key('my-notes-page-next')));
      await tester.tap(find.byKey(const Key('my-notes-page-next')));
      await tester.pumpAndSettle();
      expect(find.text('Showing 11-15 of 15'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-11')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('my-notes-page-prev')));
      await tester.tap(find.byKey(const Key('my-notes-page-prev')));
      await tester.pumpAndSettle();

      // Grid toggle persists.
      await tester.ensureVisible(find.byKey(const Key('my-notes-view-grid')));
      await tester.tap(find.byKey(const Key('my-notes-view-grid')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-notes-grid')), findsOneWidget);
      expect(find.byKey(const Key('my-notes-list')), findsNothing);

      // Switch back to List view.
      await tester.tap(find.byKey(const Key('my-notes-view-list')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-notes-list')), findsOneWidget);

      // Ctrl+K search focus & filter by group name.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.enterText(
        find.byKey(const Key('my-notes-search')),
        'Physics',
      );
      await tester.pumpAndSettle();
      expect(find.text('Showing 1-1 of 1'), findsOneWidget);
      expect(find.byKey(const Key('my-note-p-1')), findsOneWidget);

      await tester.tap(find.byKey(const Key('my-notes-search-clear')));
      await tester.pumpAndSettle();

      // Groups section + Create group CRUD.
      await tester.tap(find.byKey(const Key('sidebar-groups')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('group-card-proj-1')), findsOneWidget);
      await tester.tap(find.byKey(const Key('groups-create-btn')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('group-create-input')),
        'Chemistry',
      );
      await tester.tap(find.byKey(const Key('group-create-confirm')));
      await tester.pumpAndSettle();
      expect(find.text('Chemistry'), findsOneWidget);

      // Tags section filter.
      await tester.tap(find.byKey(const Key('sidebar-tags')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tag-filter-exam')));
      await tester.pumpAndSettle();
      expect(find.text('Showing 1-3 of 3'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'My notes stays responsive in dark mode and 320dp narrow phone width',
    (tester) async {
      final g = withNote(tags: ['study']);
      await openApp(
        tester,
        g,
        '/v1/me/notes',
        width: 320,
        prefs: {'annotations.theme': 'dark'},
      );
      expect(find.byKey(const Key('my-notes-drawer-toggle')), findsOneWidget);
      expect(find.byKey(const Key('my-notes-new-btn')), findsOneWidget);
      expect(find.byKey(const Key('my-note-n1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Prepare quiz routes through credentialed client with CSRF and never uses uncredentialed api.client',
    (tester) async {
      final g = withNote();
      final publicRequests = <String>[];
      final ownerRequests = <({String method, String path, String? csrf})>[];
      final launchedUrls = <String>[];

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          if (call.method == 'launch' || call.method == 'launchUrl') {
            final args = call.arguments as Map?;
            final url = '${args?['url'] ?? ''}';
            launchedUrls.add(url);
            return true;
          }
          if (call.method == 'canLaunch') return true;
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        ),
      );

      final credentialedClient = MockClient((r) async {
        ownerRequests.add((
          method: r.method,
          path: r.url.path,
          csrf: r.headers['x-csrf-token'],
        ));
        if (r.method == 'POST' &&
            r.url.path ==
                '/apps/annotations/v1/me/notes/n1/certifications/prepared') {
          return http.Response(
            jsonEncode({
              'study': {
                'id': '00000000-0000-4000-8000-000000000001',
                'title': 'Biology',
                'status': 'prepared',
                'created_at': 1794996000,
              },
              'config': {'language': 'en', 'count': 10},
            }),
            201,
          );
        }
        if (r.method == 'GET' &&
            r.url.path ==
                '/apps/certifications/v1/studies/00000000-0000-4000-8000-000000000001') {
          return http.Response(
            jsonEncode({
              'study': {
                'id': '00000000-0000-4000-8000-000000000001',
                'title': 'Biology',
                'status': 'prepared',
                'created_at': 1794996000,
              },
              'config': {'language': 'en', 'count': 10},
            }),
            200,
          );
        }
        return g.handle(r);
      });

      final publicClient = MockClient((r) async {
        publicRequests.add('${r.method} ${r.url.path}');
        return http.Response(jsonEncode({'detail': 'Unauthorized'}), 401);
      });

      final account = AccountService(
        client: credentialedClient,
        gateway: gateway,
        appContextKey: key,
        authBase: 'https://auth.test',
        platform: SessionPlatform(
          readCookie: (name) => g.cookies[name],
          deleteCookie: g.cookies.remove,
          origin: () => 'https://annotations.test',
          open: (uri) async => g.opened.add(uri),
          aes: fakeAes,
        ),
      );
      final myNotes = MyNotesService(
        client: credentialedClient,
        apiBase: apiBase,
        csrfProvider: () => g.cookies['csrf'],
        syncTracker: CloudSyncTracker(),
      );

      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      SharedPreferences.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1300, 1000);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        AnnotationsApp(
          key: UniqueKey(),
          trackingEnabled: false,
          initialLocation: '/v1/me/notes/n1',
          service: AnnotationsService(
            api: ApiAdapter(client: publicClient, base: apiBase),
          ),
          account: account,
          myNotes: myNotes,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('editor-prepare-quiz')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('quiz-source-note_original')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t('quizBrowserContinue')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('quiz-handoff-concluded')), findsOneWidget);
      await tester.tap(find.byKey(const Key('quiz-handoff-open')));
      await tester.pumpAndSettle();

      expect(
        publicRequests.where(
          (p) => p.contains('/me/') || p.contains('/studies/'),
        ),
        isEmpty,
      );
      expect(
        ownerRequests.any(
          (req) =>
              req.method == 'GET' &&
              req.path == '/apps/annotations/v1/me/notes/n1',
        ),
        isTrue,
      );
      final preparedMutation = ownerRequests.firstWhere(
        (req) =>
            req.method == 'POST' &&
            req.path ==
                '/apps/annotations/v1/me/notes/n1/certifications/prepared',
      );
      expect(preparedMutation.csrf, 'csrf-1');
      expect(find.text(t('quizStudyUnavailable')), findsNothing);
      expect(launchedUrls, [
        'https://certifications.asodya.com/v1/studies/00000000-0000-4000-8000-000000000001',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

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

    test(
      'uploadAttachment sends purpose attachment, sanitized headers, and matching content-type',
      () async {
        String? postPurpose;
        String? postFilename;
        String? postContentType;
        String? putContentType;
        final service = MyNotesService(
          apiBase: apiBase,
          csrfProvider: () => 'csrf-1',
          client: MockClient((r) async {
            if (r.method == 'POST' && r.url.path.endsWith('/me/files')) {
              final body = jsonDecode(r.body) as Map<String, dynamic>;
              postPurpose = body['purpose'] as String?;
              postFilename = body['filename'] as String?;
              postContentType = body['content_type'] as String?;
              return http.Response(
                jsonEncode({
                  'file_id': 'srv-file-1',
                  'content_type': postContentType,
                  'status': 'pending',
                }),
                201,
              );
            }
            if (r.method == 'PUT' &&
                r.url.path.endsWith('/me/files/srv-file-1/content')) {
              putContentType = r.headers['content-type'];
              return http.Response(
                jsonEncode({'file_id': 'srv-file-1', 'status': 'ready'}),
                200,
              );
            }
            return http.Response('{}', 404);
          }),
        );
        final fileId = await service.uploadAttachment(
          bytes: Uint8List.fromList(png),
          filename: 'dir/photo\nname.png',
          contentType: 'IMAGE/PNG; charset=binary',
        );
        expect(fileId, 'srv-file-1');
        expect(postPurpose, 'attachment');
        expect(postFilename, 'dir_photo_name.png');
        expect(postContentType, 'image/png');
        expect(putContentType, 'image/png');
      },
    );

    test(
      'WebCloudNoteStore saves note with newly imported image using purpose attachment',
      () async {
        final g = withNote();
        await g.account.check();
        final workspace = openWebCloudWorkspace(
          account: g.account,
          myNotes: g.myNotes,
        );
        final loaded = await (workspace.store as WebCloudNoteStore)
            .openCloudNote('n1');
        final imported = await workspace.store.importBytes(
          Uint8List.fromList(png),
          name: 'chart-snap.png',
          type: 'image/png',
        );
        final nextDoc = NoteDocument.fromJson({
          ...loaded.document.toJson(),
          'items': [
            ...(loaded.document.toJson()['items'] as List),
            {
              'id': 'img-new',
              'kind': 'image',
              'x': 120,
              'y': 160,
              'width': 80,
              'height': 80,
              'file_id': imported.id,
            },
          ],
        }, schema: loaded.schema);
        final saved = await workspace.store.save(
          LocalNoteDraft(
            id: loaded.id,
            schema: loaded.schema,
            document: nextDoc,
            title: loaded.title,
          ),
        );
        expect(saved.syncState, LocalSyncState.synced);
        expect(g.recordedNotePuts, hasLength(1));
        final putItems =
            (g.recordedNotePuts.single['document'] as Map)['items'] as List;
        final savedImg = putItems.cast<Map>().firstWhere(
          (e) => e['id'] == 'img-new',
        );
        expect(savedImg['file_id'], startsWith('file-'));
        expect(g.files[savedImg['file_id']]?.bytes, png);
      },
    );

    testWidgets(
      'reopening a cached cloud note fetches fresh cloud title and document',
      (tester) async {
        final g = withNote();
        await openApp(tester, g, '/v1/me/notes');
        await tester.tap(find.byKey(const Key('my-note-n1')));
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('editor-note-title')))
              .controller
              ?.text,
          'Biology',
        );
        expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 1);

        // Go back to My notes; another device updates the cloud note.
        await tester.tap(find.byKey(const Key('editor-back')));
        await tester.pumpAndSettle();
        g.details['n1'] = detail('n1', title: 'Updated From Desktop')
          ..['revision'] = 5;
        ((g.details['n1']!['representations'] as List).first
            as Map)['document'] = {
          'page': {
            'width': 1000,
            'background': {'kind': 'ruled', 'spacing': 32, 'visibility': 0.5},
          },
          'items': [
            {
              'id': 't-fresh',
              'kind': 'text',
              'x': 40,
              'y': 64,
              'width': 320,
              'height': 40,
              'spans': [
                {'text': 'Fresh cloud body'},
              ],
            },
          ],
        };

        await tester.tap(find.byKey(const Key('my-note-n1')));
        await tester.pumpAndSettle();
        expect(g.count('GET /apps/annotations/v1/me/notes/n1'), 2);
        expect(
          tester
              .widget<TextField>(find.byKey(const Key('editor-note-title')))
              .controller
              ?.text,
          'Updated From Desktop',
        );
        final paper = tester.widget<PaperScreen>(find.byType(PaperScreen));
        expect(
          jsonEncode(paper.handler.document.toJson()),
          contains('Fresh cloud body'),
        );
        expect(tester.takeException(), isNull);
      },
    );

    test(
      '401 on WebCloudNoteStore.save expires the browser session cleanly',
      () async {
        final g = withNote();
        await g.account.check();
        expect(g.account.signedIn, isTrue);
        final store =
            openWebCloudWorkspace(account: g.account, myNotes: g.myNotes).store
                as WebCloudNoteStore;
        final loaded = await store.openCloudNote('n1');
        g.alive = false;

        await expectLater(
          store.save(
            LocalNoteDraft(
              id: loaded.id,
              schema: loaded.schema,
              document: loaded.document,
              title: 'Will fail 401',
            ),
          ),
          throwsA(isA<MyNotesError>().having((e) => e.status, 'status', 401)),
        );
        expect(g.account.signedIn, isFalse);
        expect(g.account.status, AccountStatus.signedOut);
      },
    );

    test(
      'WebCloudNoteStore combined doc + title edit uses one atomic PUT while title-only uses PATCH',
      () async {
        final g = withNote();
        await g.account.check();
        final store =
            openWebCloudWorkspace(account: g.account, myNotes: g.myNotes).store
                as WebCloudNoteStore;
        final loaded = await store.openCloudNote('n1');

        final nextDoc = NoteDocument.fromJson({
          ...loaded.document.toJson(),
          'items': [
            {
              'id': 't-edited',
              'kind': 'text',
              'x': 40,
              'y': 64,
              'width': 320,
              'height': 40,
              'spans': [
                {'text': 'Atomic doc update'},
              ],
            },
          ],
        }, schema: loaded.schema);
        final savedCombined = await store.save(
          LocalNoteDraft(
            id: loaded.id,
            schema: loaded.schema,
            document: nextDoc,
            title: 'Atomic Title',
          ),
        );
        expect(savedCombined.title, 'Atomic Title');
        expect(g.recordedNotePuts, hasLength(1));
        expect(g.recordedNotePatches, isEmpty);
        expect(g.recordedNotePuts.single['metadata'], {
          'title': 'Atomic Title',
        });

        // Title-only edit must still use PATCH.
        final savedTitleOnly = await store.save(
          LocalNoteDraft(
            id: loaded.id,
            schema: loaded.schema,
            document: savedCombined.document,
            title: 'Patched Only Title',
          ),
        );
        expect(savedTitleOnly.title, 'Patched Only Title');
        expect(g.recordedNotePuts, hasLength(1));
        expect(g.recordedNotePatches, hasLength(1));
        expect(g.recordedNotePatches.single['metadata'], {
          'title': 'Patched Only Title',
        });
      },
    );
  });
}
