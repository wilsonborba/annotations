import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/aes_cbc.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/installed_account.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/web_cloud_note_store.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'paper_canvas_test.dart' show setWindow;

class _StaticInstalledAccount extends InstalledAccount {
  _StaticInstalledAccount(NativeSession session, http.Client client)
    : _session = session,
      super(
        auth: NativeAuthService(
          client: client,
          storage: InMemorySecureSessionStorage(),
        ),
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: 'test-only-key',
      );

  final NativeSession _session;

  @override
  NativeSession? get activeSession => _session;

  @override
  bool hasSession(NativeSession session) =>
      session.sessionId == _session.sessionId;

  @override
  bool get signedIn => true;

  @override
  String? get localOwnerId => _session.verifiedUserUuidId;

  @override
  String get userUuidId => _session.verifiedUserUuidId ?? '';
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('Preferences auto-sync defaults OFF and persists per note', () async {
    final prefs = Preferences();
    await prefs.load();
    expect(prefs.isAutoSyncEnabled('n-1'), isFalse);

    await prefs.setAutoSyncEnabled('n-1', true);
    expect(prefs.isAutoSyncEnabled('n-1'), isTrue);

    final reloaded = Preferences();
    await reloaded.load();
    expect(reloaded.isAutoSyncEnabled('n-1'), isTrue);

    await reloaded.clearAutoSyncForNote('n-1');
    expect(reloaded.isAutoSyncEnabled('n-1'), isFalse);
  });

  testWidgets(
    'Opt-in Auto-sync stays hidden before first sync, syncs after debounce when ON, and stops when OFF',
    (tester) async {
      final calls = <String>[];
      var revision = 1;
      late Directory tempDir;
      late SqliteNoteStore store;
      await tester.runAsync(() async {
        tempDir = await Directory.systemTemp.createTemp('auto_sync_test_');
        store = await SqliteNoteStore.open(tempDir.path);
      });
      addTearDown(() async {
        await store.close();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final client = MockClient((request) async {
        calls.add('${request.method} ${request.url.path}');
        if (request.method == 'POST' &&
            request.url.path.endsWith('/me/notes')) {
          return http.Response(
            jsonEncode({
              'note_id': 'srv-note-1',
              'revision': revision++,
              'revisions': [
                {'representation': 'original', 'revision_id': 'rev-o-1'},
              ],
            }),
            201,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path.endsWith('/me/notes/srv-note-1')) {
          return http.Response(
            jsonEncode({
              'note_id': 'srv-note-1',
              'revision': revision++,
              'revisions': [
                {
                  'representation': 'original',
                  'revision_id': 'rev-o-$revision',
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      addTearDown(client.close);

      final workspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.fullWriter,
      );
      final noteId = (await tester.runAsync(() => workspace.createNote()))!;
      const session = NativeSession(
        sessionId: 'sid-1',
        csrfToken: 'csrf-1',
        verifiedUserUuidId: 'owner-1',
      );
      final installed = _StaticInstalledAccount(session, client);
      addTearDown(installed.dispose);
      final prefs = Preferences();
      await prefs.load();

      await setWindow(tester, const Size(1280, 820));
      await tester.pumpWidget(
        AppScope(
          preferences: prefs,
          service: fixtureService(),
          workspace: workspace,
          installed: installed,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            home: NoteEditorPage(
              noteId: noteId,
              autoSyncDelay: const Duration(milliseconds: 60),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await _pumpFrames(tester);

      // Hidden before first cloud sync.
      expect(find.byKey(const Key('editor-auto-sync-toggle')), findsNothing);
      await tester.tap(find.byKey(const Key('editor-more')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('editor-auto-sync-menu')), findsNothing);

      // Perform manual first sync.
      await tester.tap(find.byKey(const Key('editor-sync-menu')));
      await tester.runAsync(() async {
        for (var i = 0; i < 40 && calls.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await _pumpFrames(tester);

      expect(calls, ['POST /apps/annotations/v1/me/notes']);
      // Auto-sync pill now visible and OFF by default.
      expect(find.byKey(const Key('editor-auto-sync-toggle')), findsOneWidget);
      expect(prefs.isAutoSyncEnabled(noteId), isFalse);

      // Turn Auto-sync ON.
      await tester.tap(find.byKey(const Key('editor-auto-sync-toggle')));
      await _pumpFrames(tester);
      expect(prefs.isAutoSyncEnabled(noteId), isTrue);

      // Edit note title -> autosave fires -> debounced auto-sync uploads PUT.
      await tester.enterText(
        find.byKey(const Key('editor-note-title')),
        'Auto synced title 1',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 900));
      await tester.runAsync(() async {
        for (var i = 0; i < 60 && calls.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
      await _pumpFrames(tester);

      expect(calls, [
        'POST /apps/annotations/v1/me/notes',
        'PUT /apps/annotations/v1/me/notes/srv-note-1',
      ]);

      // Toggle Auto-sync OFF, then edit while dirty -> no automatic PUT.
      await tester.tap(find.byKey(const Key('editor-auto-sync-toggle')));
      await _pumpFrames(tester);
      expect(prefs.isAutoSyncEnabled(noteId), isFalse);

      await tester.enterText(
        find.byKey(const Key('editor-note-title')),
        'Manual only edit',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 900));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await _pumpFrames(tester);
      expect(calls.length, 2);

      // Toggle Auto-sync back ON while dirty -> immediate sync fires.
      await tester.tap(find.byKey(const Key('editor-auto-sync-toggle')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(() async {
        for (var i = 0; i < 60 && calls.length < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      });
      await _pumpFrames(tester);
      expect(calls.length, 3);

      // Phone < 720 hides desktop top-bar pill while keeping overflow menu item.
      await setWindow(tester, const Size(390, 844));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('editor-auto-sync-toggle')), findsNothing);
      await tester.tap(find.byKey(const Key('editor-more')));
      await _pumpFrames(tester);
      expect(find.byKey(const Key('editor-auto-sync-menu')), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await _pumpFrames(tester);

      // Mobile phone profile also exposes Auto-sync inside MobilePaperOptionsPage.
      final phoneWorkspace = LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.phone,
      );
      await tester.pumpWidget(
        AppScope(
          preferences: prefs,
          service: fixtureService(),
          workspace: phoneWorkspace,
          installed: installed,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: appTheme(Brightness.light),
            home: NoteEditorPage(noteId: noteId),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const Key('mobile-options-screen')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('mobile-opt-auto-sync')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const Key('mobile-opt-auto-sync')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('mobile-opt-auto-sync')));
      await _pumpFrames(tester);
      expect(prefs.isAutoSyncEnabled(noteId), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('WebCloudNoteStore never exposes installed auto-sync toggle', (
    tester,
  ) async {
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/user/info/v1/')) {
        return http.Response(
          jsonEncode({
            'data': {
              'email': 'owner@asodya.com',
              'uuid_id': 'owner-1',
              'first_name': 'Owner',
              'last_name': 'User',
            },
          }),
          200,
        );
      }
      if (request.url.path.endsWith('/me/notes/srv-web-1')) {
        return http.Response(
          jsonEncode({
            'note_id': 'srv-web-1',
            'revision': 3,
            'metadata': {'title': 'Web cloud note', 'tags': <String>[]},
            'project_ids': <String>[],
            'published': false,
            'revisions': [
              {
                'representation': 'original',
                'revision_id': 'rev-w-1',
                'payload': {
                  'page': {
                    'width': 1000,
                    'background': {'kind': 'blank'},
                  },
                  'items': <Object>[],
                },
              },
            ],
          }),
          200,
        );
      }
      return http.Response('{}', 404);
    });
    addTearDown(client.close);

    final account = AccountService(
      client: client,
      gateway: 'https://api.asodya.com',
      platform: SessionPlatform(
        readCookie: (_) => 'session-cookie',
        deleteCookie: (_) {},
        origin: () => 'https://annotations.asodya.com',
        open: (_) async {},
        aes: (Uint8List _, Uint8List _, Uint8List data) async => data,
      ),
    );
    await tester.runAsync(() => account.check());
    expect(account.signedIn, isTrue);
    final myNotes = MyNotesService(
      client: client,
      apiBase: 'https://api.asodya.com/apps/annotations/v1',
    );
    final store = WebCloudNoteStore(
      myNotes: myNotes,
      account: account,
      catalog: ProjectTagCatalog(),
    );
    final workspace = LocalWorkspace(
      store: store,
      catalog: ProjectTagCatalog(),
      profile: PlatformProfile.fullWriter,
    );
    final prefs = Preferences();
    await prefs.load();

    await setWindow(tester, const Size(1280, 820));
    await tester.pumpWidget(
      AppScope(
        preferences: prefs,
        service: fixtureService(),
        account: account,
        myNotes: myNotes,
        workspace: workspace,
        child: MaterialApp(
          theme: appTheme(Brightness.light),
          home: const NoteEditorPage(noteId: 'srv-web-1'),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await _pumpFrames(tester);

    expect(find.byKey(const Key('editor-auto-sync-toggle')), findsNothing);
    expect(find.byKey(const Key('editor-more')), findsOneWidget);
    await tester.tap(find.byKey(const Key('editor-more')));
    await _pumpFrames(tester);
    expect(find.byKey(const Key('editor-auto-sync-menu')), findsNothing);
  });
}
