import 'dart:convert';
import 'dart:io';

import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/aes_cbc.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/models/note_provenance.dart';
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
import 'package:annotations_shared/presentation/frontend/widgets/paper/paper_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/typed/note_screen.dart';
import 'package:annotations_shared/presentation/frontend/widgets/workspace/note_editor_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';
import 'paper_canvas_test.dart' show setWindow;

final _paperSchema = DocumentSchema(DocumentFamily.original.schemaName, 1);

final _typedSchema = DocumentSchema(DocumentFamily.typed.schemaName, 1);

NoteDocument _paperDoc(String text) => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': [
    {
      'id': 'item-1',
      'kind': 'text',
      'x': 40,
      'y': 40,
      'width': 400,
      'height': 80,
      'spans': [
        {'text': text},
      ],
    },
  ],
}, schema: _paperSchema);

NoteDocument _typedDoc(String text) => NoteDocument.fromJson({
  'blocks': [
    {
      'id': 'b-1',
      'kind': 'paragraph',
      'spans': [
        {'text': text},
      ],
    },
  ],
}, schema: _typedSchema);

class _TestInstalledAccount extends InstalledAccount {
  _TestInstalledAccount(NativeSession session, http.Client client)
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

Future<void> _pumpFrames(WidgetTester tester, [int count = 10]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

void main() {
  setUpAll(loadAppFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Cross-device auto-sync persistence and bidirectional pull', () {
    test(
      'SqliteNoteStore persists autoSyncEnabled across restart and pullAccountNotes updates held note flag',
      () async {
        final dir = await Directory.systemTemp.createTemp('cross_dev_sqlite_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        var store = await SqliteNoteStore.open(dir.path);
        await store.save(
          LocalNoteDraft(
            id: 'n1',
            schema: _paperSchema,
            document: _paperDoc('Hello'),
            title: 'Note 1',
            accountId: 'acc-1',
            autoSyncEnabled: false,
          ),
        );
        await store.setSync(
          'n1',
          state: LocalSyncState.synced,
          accountId: 'acc-1',
          serverNoteId: 'srv-1',
          serverRevision: 2,
          autoSyncEnabled: true,
        );
        expect((await store.load('n1'))!.autoSyncEnabled, isTrue);

        await store.close();
        store = await SqliteNoteStore.open(dir.path);
        final reopened = (await store.load('n1'))!;
        expect(reopened.autoSyncEnabled, isTrue);

        final client = MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path == '/apps/annotations/v1/me/notes') {
            return http.Response(
              jsonEncode({
                'items': [
                  {
                    'note_id': 'srv-1',
                    'client_note_id': 'n1',
                    'revision': 2,
                    'title': 'Note 1',
                    'auto_sync_enabled': false,
                    'updated_at': 1795000000,
                  },
                ],
                'next_cursor': null,
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        final service = NoteSyncService(
          store: store,
          api: ApiAdapter(
            client: client,
            base: 'https://api.asodya.com/apps/annotations/v1',
          ),
        );
        await service.pullAccountNotes('acc-1', isOpen: (id) => id == 'n1');
        expect((await store.load('n1'))!.autoSyncEnabled, isFalse);
        await store.close();
      },
    );

    testWidgets(
      'Open NoteEditorPage polls inbound remote edits and auto_sync_enabled changes without duplicates',
      (tester) async {
        late Directory dir;
        late SqliteNoteStore store;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('cross_dev_poll_');
          store = await SqliteNoteStore.open(dir.path);
        });
        addTearDown(() async {
          await store.close();
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        var serverRev = 2;
        var serverAutoSync = true;
        var serverText = 'Initial cloud text';

        final client = MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/me/notes/srv-poll-1')) {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-poll-1',
                'revision': serverRev,
                'auto_sync_enabled': serverAutoSync,
                'title': 'Polled Note v$serverRev',
                'updated_at': 1795000000 + serverRev,
                'representations': [
                  {
                    'representation': 'original',
                    'revision_id': 'rev-o-$serverRev',
                    'schema_version': 1,
                    'document': _paperDoc(serverText).toJson(),
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        await tester.runAsync(() async {
          await store.save(
            LocalNoteDraft(
              id: 'local-poll-1',
              schema: _paperSchema,
              document: _paperDoc(serverText),
              title: 'Polled Note v2',
              accountId: 'owner-1',
              autoSyncEnabled: true,
            ),
          );
          await store.setSync(
            'local-poll-1',
            state: LocalSyncState.synced,
            accountId: 'owner-1',
            serverNoteId: 'srv-poll-1',
            serverRevision: 2,
            serverOriginalRevisionId: 'rev-o-2',
            autoSyncEnabled: true,
          );
        });

        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        );
        const session = NativeSession(
          sessionId: 'sid-poll',
          csrfToken: 'csrf-poll',
          verifiedUserUuidId: 'owner-1',
        );
        final installed = _TestInstalledAccount(session, client);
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
              theme: appTheme(Brightness.light),
              home: const NoteEditorPage(
                noteId: 'local-poll-1',
                autoSyncPollIntervalForTesting: Duration(milliseconds: 60),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await _pumpFrames(tester);

        expect(find.text('Polled Note v2'), findsWidgets);

        // Simulate Device B saving revision 3 on cloud.
        serverRev = 3;
        serverText = 'Edited from Web device';

        await tester.pump(const Duration(milliseconds: 70));
        await tester.runAsync(() async {
          for (var i = 0; i < 40; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            final loaded = await store.load('local-poll-1');
            if (loaded?.serverRevision == 3) break;
          }
        });
        await _pumpFrames(tester);

        final updated = (await tester.runAsync(
          () => store.load('local-poll-1'),
        ))!;
        expect(updated.serverRevision, 3);
        expect(updated.title, 'Polled Note v3');
        expect((await tester.runAsync(() => store.notes()))!.length, 1);
        expect(find.text('Polled Note v3'), findsWidgets);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      },
    );
  });

  group('In-place 409 conflict resolution (zero duplicates)', () {
    test(
      'SyncConflictPolicy.mostRecent pulls newer cloud OR overrides newer local in-place',
      () async {
        final dir = await Directory.systemTemp.createTemp('conflict_recent_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final store = await SqliteNoteStore.open(dir.path);
        addTearDown(store.close);

        var putCount = 0;
        var serverUpdatedAtEpoch = 1800000500;
        var lastPutIfMatch = '';

        final client = MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path == '/apps/annotations/v1/me/notes/srv-c1') {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-c1',
                'revision': 5,
                'title': 'Server Title',
                'updated_at': serverUpdatedAtEpoch,
                'auto_sync_enabled': false,
                'representations': [
                  {
                    'representation': 'original',
                    'revision_id': 'rev-o-5',
                    'schema_version': 1,
                    'document': _paperDoc('Cloud text v5').toJson(),
                  },
                ],
              }),
              200,
            );
          }
          if (req.method == 'PUT' &&
              req.url.path == '/apps/annotations/v1/me/notes/srv-c1') {
            putCount++;
            lastPutIfMatch = req.headers['if-match'] ?? '';
            if (putCount == 1) {
              return http.Response(jsonEncode({'error': 'conflict'}), 409);
            }
            return http.Response(
              jsonEncode({
                'note_id': 'srv-c1',
                'revision': 6,
                'revisions': [
                  {'representation': 'original', 'revision_id': 'rev-o-6'},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        final service = NoteSyncService(
          store: store,
          api: ApiAdapter(
            client: client,
            base: 'https://api.asodya.com/apps/annotations/v1',
          ),
        );

        // Case A: server is newer -> mostRecent pulls cloud in-place without PUT override.
        final olderLocalEdit = DateTime.fromMillisecondsSinceEpoch(
          1800000100 * 1000,
          isUtc: true,
        );
        final noteA = await store.save(
          LocalNoteDraft(
            id: 'n-recent',
            schema: _paperSchema,
            document: _paperDoc('Older local text'),
            title: 'Local Old',
            accountId: 'acc-1',
            provenance: NoteProvenance(
              origin: NoteActivity(platform: 'linux', at: olderLocalEdit),
              lastContentEdit: NoteActivity(
                platform: 'linux',
                at: olderLocalEdit,
              ),
            ),
          ),
        );
        await store.setSync(
          noteA.id,
          state: LocalSyncState.changed,
          accountId: 'acc-1',
          serverNoteId: 'srv-c1',
          serverRevision: 2,
          serverOriginalRevisionId: 'rev-o-2',
        );

        final pulled = await service.syncNote(
          (await store.load(noteA.id))!,
          accountId: 'acc-1',
          conflictPolicy: SyncConflictPolicy.mostRecent,
        );
        expect(pulled.isConflict, isTrue);
        expect(pulled.conflictCopy, isNull);
        expect(pulled.resolution, SyncConflictResolution.pullCloud);
        expect(pulled.localNote.title, 'Server Title');
        expect((await store.notes()).length, 1);

        // Case B: local is newer -> mostRecent overrides cloud in-place with fresh If-Match "5".
        putCount = 0;
        serverUpdatedAtEpoch = 1700000000;
        final newerLocalEdit = DateTime.fromMillisecondsSinceEpoch(
          1800000900 * 1000,
          isUtc: true,
        );
        await store.save(
          LocalNoteDraft(
            id: 'n-recent',
            schema: _paperSchema,
            document: _paperDoc('Newer local text'),
            title: 'Local New',
            accountId: 'acc-1',
            provenance: NoteProvenance(
              origin: NoteActivity(platform: 'linux', at: newerLocalEdit),
              lastContentEdit: NoteActivity(
                platform: 'linux',
                at: newerLocalEdit,
              ),
            ),
          ),
        );
        final overridden = await service.syncNote(
          (await store.load(noteA.id))!,
          accountId: 'acc-1',
          conflictPolicy: SyncConflictPolicy.mostRecent,
        );
        expect(overridden.isConflict, isTrue);
        expect(overridden.conflictCopy, isNull);
        expect(overridden.resolution, SyncConflictResolution.overrideCloud);
        expect(lastPutIfMatch, '"5"');
        expect(overridden.localNote.serverRevision, 6);
        expect((await store.notes()).length, 1);
      },
    );

    testWidgets(
      'Ask policy dialog resolves conflict in-place and remembers choice when checkbox is ticked',
      (tester) async {
        late Directory dir;
        late SqliteNoteStore store;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('conflict_ask_ui_');
          store = await SqliteNoteStore.open(dir.path);
        });
        addTearDown(() async {
          await store.close();
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        var putCalls = 0;
        final ifMatches = <String?>[];
        final client = MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/me/notes/srv-ask-1')) {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-ask-1',
                'revision': 7,
                'title': 'Cloud v7',
                'updated_at': 1800001000,
                'representations': [
                  {
                    'representation': 'original',
                    'revision_id': 'rev-o-7',
                    'schema_version': 1,
                    'document': _paperDoc('Cloud text v7').toJson(),
                  },
                ],
              }),
              200,
            );
          }
          if (req.method == 'PUT' &&
              req.url.path.endsWith('/me/notes/srv-ask-1')) {
            putCalls++;
            ifMatches.add(req.headers['if-match']);
            if (putCalls == 1) {
              return http.Response(jsonEncode({'error': 'conflict'}), 409);
            }
            return http.Response(
              jsonEncode({
                'note_id': 'srv-ask-1',
                'revision': 8,
                'revisions': [
                  {'representation': 'original', 'revision_id': 'rev-o-8'},
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        await tester.runAsync(() async {
          await store.save(
            LocalNoteDraft(
              id: 'ask-note-1',
              schema: _paperSchema,
              document: _paperDoc('Local unsynced edit'),
              title: 'Local Draft',
              accountId: 'owner-1',
            ),
          );
          await store.setSync(
            'ask-note-1',
            state: LocalSyncState.changed,
            accountId: 'owner-1',
            serverNoteId: 'srv-ask-1',
            serverRevision: 2,
            serverOriginalRevisionId: 'rev-o-2',
          );
        });

        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        );
        const session = NativeSession(
          sessionId: 'sid-ask',
          csrfToken: 'csrf-ask',
          verifiedUserUuidId: 'owner-1',
        );
        final installed = _TestInstalledAccount(session, client);
        addTearDown(installed.dispose);
        final prefs = Preferences();
        await prefs.load();
        await prefs.setSyncConflictPolicy(SyncConflictPolicy.ask);

        await setWindow(tester, const Size(1280, 820));
        await tester.pumpWidget(
          AppScope(
            preferences: prefs,
            service: fixtureService(),
            workspace: workspace,
            installed: installed,
            child: MaterialApp(
              theme: appTheme(Brightness.light),
              home: const NoteEditorPage(noteId: 'ask-note-1'),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await _pumpFrames(tester);

        await tester.tap(find.byKey(const Key('editor-sync-status-button')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const Key('sync-menu-sync-now')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await _pumpFrames(tester);

        expect(find.byKey(const Key('sync-conflict-dialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('sync-conflict-remember')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const Key('sync-conflict-override')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await _pumpFrames(tester);

        expect(ifMatches, ['"2"', '"7"']);
        expect(prefs.syncConflictPolicy, SyncConflictPolicy.overrideCloud);
        expect((await tester.runAsync(() => store.notes()))!.length, 1);
        expect(
          (await tester.runAsync(
            () => store.load('ask-note-1'),
          ))?.serverRevision,
          8,
        );
      },
    );

    test(
      'WebCloudNoteStore auto-resolves 409 under default mostRecent policy without banner',
      () async {
        var putCalls = 0;
        var serverUpdatedAtEpoch = 1800001000;
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/user/info/v1/')) {
            return http.Response(
              jsonEncode({
                'data': {'email': 'owner@asodya.com', 'uuid_id': 'owner-1'},
              }),
              200,
            );
          }
          if (req.method == 'GET' &&
              req.url.path.endsWith('/me/notes/srv-web-c1')) {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-web-c1',
                'revision': 9,
                'updated_at': serverUpdatedAtEpoch,
                'title': 'Cloud Winner',
                'tags': <String>[],
                'project_ids': <String>[],
                'published': false,
                'representations': [
                  {
                    'representation': 'original',
                    'revision_id': 'rev-w-9',
                    'schema_version': 1,
                    'document': _paperDoc('From server v9').toJson(),
                  },
                ],
              }),
              200,
            );
          }
          if (req.method == 'PUT' &&
              req.url.path.endsWith('/me/notes/srv-web-c1')) {
            putCalls++;
            serverUpdatedAtEpoch = 1800002000;
            return http.Response(jsonEncode({'error': 'conflict'}), 409);
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        final account = AccountService(
          client: client,
          gateway: 'https://api.asodya.com',
          platform: SessionPlatform(
            readCookie: (_) => 'sid',
            deleteCookie: (_) {},
            origin: () => 'https://annotations.asodya.com',
            open: (_) async {},
            aes: (Uint8List _, Uint8List _, Uint8List data) async => data,
          ),
        );
        await account.check();
        final myNotes = MyNotesService(
          client: client,
          apiBase: 'https://api.asodya.com/apps/annotations/v1',
        );
        final store = WebCloudNoteStore(
          myNotes: myNotes,
          account: account,
          catalog: ProjectTagCatalog(),
          conflictPolicyReader: () => SyncConflictPolicy.mostRecent,
        );
        await store.openCloudNote('srv-web-c1');

        final saved = await store.save(
          LocalNoteDraft(
            id: 'srv-web-c1',
            schema: _paperSchema,
            document: _paperDoc('Stale local web edit'),
            title: 'Stale Web',
            accountId: 'owner-1',
            provenance: NoteProvenance(
              origin: NoteActivity(
                platform: 'web',
                at: DateTime.fromMillisecondsSinceEpoch(
                  1800001000 * 1000,
                  isUtc: true,
                ),
              ),
              lastContentEdit: NoteActivity(
                platform: 'web',
                at: DateTime.fromMillisecondsSinceEpoch(
                  1800001000 * 1000,
                  isUtc: true,
                ),
              ),
            ),
          ),
        );
        expect(putCalls, 1);
        expect(store.conflictFor('srv-web-c1'), isNull);
        expect(saved.title, 'Cloud Winner');
        expect(saved.serverRevision, 9);
      },
    );
  });

  group('Interactive corner sync menu and complete Delete everywhere', () {
    testWidgets(
      'Corner sync pill renders on Draw and Typed notes and opens bottom sheet below 640px',
      (tester) async {
        late Directory dir;
        late SqliteNoteStore store;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('corner_menu_');
          store = await SqliteNoteStore.open(dir.path);
          await store.save(
            LocalNoteDraft(
              id: 'typed-note-1',
              schema: _typedSchema,
              document: _typedDoc('Typed body'),
              title: 'Typed Title',
              accountId: 'owner-1',
            ),
          );
          await store.setSync(
            'typed-note-1',
            state: LocalSyncState.synced,
            accountId: 'owner-1',
            serverNoteId: 'srv-typed-1',
            serverRevision: 3,
          );
        });
        addTearDown(() async {
          await store.close();
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final client = MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/me/notes/srv-typed-1')) {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-typed-1',
                'revision': 3,
                'auto_sync_enabled': false,
                'title': 'Typed Title',
                'representations': [
                  {
                    'representation': 'typed',
                    'revision_id': 'rev-t-3',
                    'schema_version': 1,
                    'document': _typedDoc('Typed body').toJson(),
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
          profile: PlatformProfile.phone,
        );
        const session = NativeSession(
          sessionId: 'sid-typed',
          csrfToken: 'csrf-typed',
          verifiedUserUuidId: 'owner-1',
        );
        final installed = _TestInstalledAccount(session, client);
        addTearDown(installed.dispose);
        final prefs = Preferences();
        await prefs.load();

        await setWindow(tester, const Size(390, 844));
        await tester.pumpWidget(
          AppScope(
            preferences: prefs,
            service: fixtureService(),
            workspace: workspace,
            installed: installed,
            child: MaterialApp(
              theme: appTheme(Brightness.light),
              home: const NoteEditorPage(noteId: 'typed-note-1'),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await _pumpFrames(tester);

        expect(find.byType(TypedNoteEditor), findsOneWidget);
        expect(
          find.byKey(const Key('editor-sync-status-button')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('editor-sync-status-button')));
        await _pumpFrames(tester);

        expect(find.byKey(const Key('sync-menu-status')), findsOneWidget);
        expect(find.byKey(const Key('sync-menu-sync-now')), findsOneWidget);
        expect(find.byKey(const Key('sync-menu-auto-sync')), findsOneWidget);
        expect(
          find.byKey(const Key('sync-policy-most-recent')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('sync-policy-ask')), findsOneWidget);
        expect(
          find.byKey(const Key('sync-menu-delete-everywhere')),
          findsOneWidget,
        );
      },
    );

    test(
      'deleteEverywhere retries once on 409, tolerates 404, removes paired Typed copy, and pullAccountNotes cleans remote deletes',
      () async {
        final dir = await Directory.systemTemp.createTemp('delete_everywhere_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });
        final store = await SqliteNoteStore.open(dir.path);
        addTearDown(store.close);

        await store.save(
          LocalNoteDraft(
            id: 'orig-1',
            schema: _paperSchema,
            document: _paperDoc('Main'),
            accountId: 'acc-1',
          ),
        );
        await store.setSync(
          'orig-1',
          state: LocalSyncState.synced,
          accountId: 'acc-1',
          serverNoteId: 'srv-orig-1',
          serverRevision: 1,
        );
        await store.save(
          LocalNoteDraft(
            id: 'typed-1',
            schema: _typedSchema,
            document: _typedDoc('Typed'),
            accountId: 'acc-1',
            transcriptionSourceNoteId: 'orig-1',
          ),
        );
        await store.save(
          LocalNoteDraft(
            id: 'local-only',
            schema: _paperSchema,
            document: _paperDoc('Keep local only'),
            accountId: 'acc-1',
          ),
        );
        await store.save(
          LocalNoteDraft(
            id: 'deleted-on-other-device',
            schema: _paperSchema,
            document: _paperDoc('Stale'),
            accountId: 'acc-1',
          ),
        );
        await store.setSync(
          'deleted-on-other-device',
          state: LocalSyncState.synced,
          accountId: 'acc-1',
          serverNoteId: 'srv-gone',
          serverRevision: 3,
        );

        final deleteIfMatches = <String?>[];
        var deleteCount = 0;
        final client = MockClient((req) async {
          if (req.method == 'DELETE' &&
              req.url.path == '/apps/annotations/v1/me/notes/srv-orig-1') {
            deleteCount++;
            deleteIfMatches.add(req.headers['if-match']);
            if (deleteCount == 1) {
              return http.Response(jsonEncode({'error': 'conflict'}), 409);
            }
            return http.Response('', 204);
          }
          if (req.method == 'GET' &&
              req.url.path == '/apps/annotations/v1/me/notes/srv-orig-1') {
            return http.Response(
              jsonEncode({'note_id': 'srv-orig-1', 'revision': 4}),
              200,
            );
          }
          if (req.method == 'GET' &&
              req.url.path == '/apps/annotations/v1/me/notes') {
            return http.Response(
              jsonEncode({'items': <Object>[], 'next_cursor': null}),
              200,
            );
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        final service = NoteSyncService(
          store: store,
          api: ApiAdapter(
            client: client,
            base: 'https://api.asodya.com/apps/annotations/v1',
          ),
        );

        await service.deleteEverywhere('orig-1', accountId: 'acc-1');
        expect(deleteIfMatches, ['"1"', '"4"']);
        expect(await store.load('orig-1'), isNull);
        expect(await store.load('typed-1'), isNull);

        await service.pullAccountNotes('acc-1');
        expect(await store.load('deleted-on-other-device'), isNull);
        expect(await store.load('local-only'), isNotNull);
      },
    );

    testWidgets(
      'NoteEditorPage Delete everywhere from corner menu does not resurrect note in dispose',
      (tester) async {
        late Directory dir;
        late SqliteNoteStore store;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('editor_delete_ui_');
          store = await SqliteNoteStore.open(dir.path);
          await store.save(
            LocalNoteDraft(
              id: 'del-note-1',
              schema: _paperSchema,
              document: _paperDoc('Delete me'),
              title: 'Delete Target',
              accountId: 'owner-1',
            ),
          );
          await store.setSync(
            'del-note-1',
            state: LocalSyncState.synced,
            accountId: 'owner-1',
            serverNoteId: 'srv-del-1',
            serverRevision: 2,
          );
        });
        addTearDown(() async {
          await store.close();
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        var deleteCalls = 0;
        final client = MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/me/notes/srv-del-1')) {
            return http.Response(
              jsonEncode({
                'note_id': 'srv-del-1',
                'revision': 2,
                'auto_sync_enabled': false,
                'title': 'Delete Target',
                'representations': [
                  {
                    'representation': 'original',
                    'revision_id': 'rev-o-2',
                    'schema_version': 1,
                    'document': _paperDoc('Delete me').toJson(),
                  },
                ],
              }),
              200,
            );
          }
          if (req.method == 'DELETE' &&
              req.url.path.endsWith('/me/notes/srv-del-1')) {
            deleteCalls++;
            return http.Response('', 204);
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        final workspace = LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: PlatformProfile.fullWriter,
        );
        const session = NativeSession(
          sessionId: 'sid-del',
          csrfToken: 'csrf-del',
          verifiedUserUuidId: 'owner-1',
        );
        final installed = _TestInstalledAccount(session, client);
        addTearDown(installed.dispose);
        final prefs = Preferences();
        await prefs.load();

        final router = GoRouter(
          initialLocation: '/v1/write/del-note-1',
          routes: [
            GoRoute(
              path: '/v1/write',
              builder: (_, _) =>
                  const Scaffold(body: Center(child: Text('WorkspaceHome'))),
            ),
            GoRoute(
              path: '/v1/write/:id',
              builder: (_, state) =>
                  NoteEditorPage(noteId: state.pathParameters['id']!),
            ),
          ],
        );
        addTearDown(router.dispose);

        await setWindow(tester, const Size(1280, 820));
        await tester.pumpWidget(
          AppScope(
            preferences: prefs,
            service: fixtureService(),
            workspace: workspace,
            installed: installed,
            child: MaterialApp.router(
              theme: appTheme(Brightness.light),
              routerConfig: router,
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await _pumpFrames(tester);

        expect(find.byType(PaperScreen), findsOneWidget);
        await tester.tap(find.byKey(const Key('editor-sync-status-button')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const Key('sync-menu-delete-everywhere')));
        await _pumpFrames(tester);
        await tester.tap(find.byKey(const Key('delete-confirm')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(deleteCalls, 1);
        expect(find.text('WorkspaceHome'), findsOneWidget);
        expect(await tester.runAsync(() => store.load('del-note-1')), isNull);
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'MyNotesService.deleteNote retries once on 409 with fresh revision and tolerates 404',
      () async {
        var deleteCount = 0;
        final ifMatches = <String?>[];
        final client = MockClient((req) async {
          if (req.method == 'DELETE' &&
              req.url.path == '/apps/annotations/v1/me/notes/n-409') {
            deleteCount++;
            ifMatches.add(req.headers['if-match']);
            if (deleteCount == 1) {
              return http.Response(jsonEncode({'error': 'conflict'}), 409);
            }
            return http.Response('', 204);
          }
          if (req.method == 'GET' &&
              req.url.path == '/apps/annotations/v1/me/notes/n-409') {
            return http.Response(
              jsonEncode({'note_id': 'n-409', 'revision': 11, 'revisions': []}),
              200,
            );
          }
          if (req.method == 'DELETE' &&
              req.url.path == '/apps/annotations/v1/me/notes/n-404') {
            return http.Response(jsonEncode({'error': 'not_found'}), 404);
          }
          return http.Response('{}', 404);
        });
        addTearDown(client.close);

        final myNotes = MyNotesService(
          client: client,
          apiBase: 'https://api.asodya.com/apps/annotations/v1',
        );
        await myNotes.deleteNote('n-409', ifMatchRevision: 3);
        expect(ifMatches, ['"3"', '"11"']);
        await myNotes.deleteNote('n-404', ifMatchRevision: 1);
      },
    );
  });
}
