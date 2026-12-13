import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:annotations_shared/presentation/frontend/handlers/workspace_handler.dart';
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/annotations_api_contract.dart';
import 'note_editor_prepared_race_test.dart' show SwitchableInstalledAccount;
import 'support/fake_server_files.dart';

/// annotations#85: a note synced on one device of an account comes down to
/// the other devices of the same account, private notes and files included.
final _schema = DocumentSchema(DocumentFamily.original.schemaName, 1);
const _account = 'acc_1';

NoteDocument _paper(String text, {String? fileId}) => NoteDocument.fromJson({
  'page': {
    'width': 1000,
    'background': {'kind': 'blank'},
  },
  'items': [
    {
      'id': 'it_text',
      'kind': 'text',
      'x': 0,
      'y': 0,
      'width': 200,
      'height': 40,
      'spans': [
        {'text': text},
      ],
    },
    if (fileId != null)
      {
        'id': 'it_img',
        'kind': 'image',
        'x': 0,
        'y': 60,
        'width': 80,
        'height': 80,
        'file_id': fileId,
      },
  ],
}, schema: _schema);

String _text(LocalNote note) {
  final items = note.document.toJson()['items'] as List;
  final text = items.firstWhere((i) => (i as Map)['kind'] == 'text') as Map;
  return ((text['spans'] as List).first as Map)['text'] as String;
}

String? _fileId(LocalNote note) {
  final items = note.document.toJson()['items'] as List;
  for (final item in items) {
    if ((item as Map)['kind'] == 'image') return item['file_id'] as String;
  }
  return null;
}

/// The cloud of one account: notes with an original representation, and
/// files. `GET /me/notes` pages by [pageSize].
final class _Cloud {
  _Cloud({this.pageSize = 50});

  final int pageSize;
  final files = FakeServerFiles();
  final notes = <String, Map<String, dynamic>>{};
  final calls = <String>[];
  final putBodies = <Map<String, dynamic>>[];
  final patchBodies = <Map<String, dynamic>>[];
  var _seq = 0;

  /// Runs while the detail of a note is on its way down.
  Future<void> Function(String id)? beforeDetail;

  Map<String, dynamic> _summary(String id) {
    final n = notes[id]!;
    return {
      'note_id': id,
      'client_note_id': n['client_note_id'],
      'main_representation': 'original',
      'revision': n['revision'],
      'title': n['title'],
      'published': null,
      'representations': [
        {
          'representation': 'original',
          'revision_id': n['revision_id'],
          'schema_version': 1,
        },
      ],
    };
  }

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  http.Response _saved(String id) => _json({
    'note_id': id,
    'revision': notes[id]!['revision'],
    'revisions': [
      {'representation': 'original', 'revision_id': notes[id]!['revision_id']},
    ],
  });

  http.Client client() => AnnotationsApiContract(
    onValid: (req, body) async {
      final path = req.url.path.substring('/apps/annotations/v1'.length);
      calls.add('${req.method} $path');
      final file = files.handle(req, body, owner: _account);
      if (file != null) return file;
      if (req.method == 'GET' && path == '/me/notes') {
        final ids = notes.keys.toList();
        final start = int.parse(req.url.queryParameters['cursor'] ?? '0');
        final end = (start + pageSize).clamp(0, ids.length);
        return _json({
          'items': [for (final id in ids.sublist(start, end)) _summary(id)],
          'next_cursor': end < ids.length ? '$end' : null,
        });
      }
      final detail = RegExp(r'^/me/notes/([^/]+)$').firstMatch(path);
      if (req.method == 'GET' && detail != null) {
        final id = detail.group(1)!;
        final n = notes[id];
        if (n == null) return _json({'error': 'not_found'}, 404);
        await beforeDetail?.call(id);
        final summary = _summary(id);
        (summary['representations'] as List).first['document'] = n['document'];
        return _json(summary);
      }
      if (files.checkNote(body, owner: _account) case final refused?) {
        return refused;
      }
      if (req.method == 'POST' && path == '/me/notes') {
        final id = 'srv_${++_seq}';
        final reps = body!['representations'] as Map;
        notes[id] = {
          'client_note_id': body['client_note_id'],
          'title': (body['metadata'] as Map?)?['title'],
          'revision': 1,
          'revision_id': 'rev_${++_seq}',
          'document': (reps['original'] as Map)['document'],
        };
        final saved = _saved(id);
        return http.Response(saved.body, 201);
      }
      if (req.method == 'PUT' && detail != null) {
        final id = detail.group(1)!;
        final n = notes[id]!;
        if (req.headers['if-match'] != '"${n['revision']}"') {
          return _json({'error': 'revision_mismatch'}, 409);
        }
        putBodies.add(Map<String, dynamic>.from(body!));
        n['revision'] = (n['revision'] as int) + 1;
        n['revision_id'] = 'rev_${++_seq}';
        n['document'] = body['document'];
        final meta = body['metadata'];
        if (meta is Map && meta.containsKey('title')) {
          final raw = meta['title'];
          n['title'] = raw is String && raw.trim().isNotEmpty
              ? raw.trim()
              : null;
        }
        return _saved(id);
      }
      if (req.method == 'PATCH' && detail != null) {
        final id = detail.group(1)!;
        final n = notes[id]!;
        if (req.headers['if-match'] != '"${n['revision']}"') {
          return _json({'error': 'revision_mismatch'}, 409);
        }
        patchBodies.add(Map<String, dynamic>.from(body!));
        n['revision'] = (n['revision'] as int) + 1;
        final meta = body['metadata'];
        if (meta is Map && meta.containsKey('title')) {
          final raw = meta['title'];
          n['title'] = raw is String && raw.trim().isNotEmpty
              ? raw.trim()
              : null;
        }
        return _saved(id);
      }
      return _json({'error': 'unexpected ${req.method} $path'}, 500);
    },
  ).toMockClient();

  /// A title-only change made in the cloud (revision bumps, revision_id same).
  void renameNote(String serverId, String? title) {
    final n = notes[serverId]!;
    n['title'] = title;
    n['revision'] = (n['revision'] as int) + 1;
  }

  /// A change made on another device: a new text in the stored document.
  void changeText(
    String serverId,
    String text, {
    String? title,
    bool clearTitle = false,
  }) {
    final n = notes[serverId]!;
    final doc = Map<String, dynamic>.from(n['document'] as Map);
    final items = [
      for (final item in doc['items'] as List)
        (item as Map)['kind'] == 'text'
            ? {
                ...item,
                'spans': [
                  {'text': text},
                ],
              }
            : item,
    ];
    n['document'] = {...doc, 'items': items};
    if (clearTitle) {
      n['title'] = null;
    } else if (title != null) {
      n['title'] = title;
    }
    n['revision'] = (n['revision'] as int) + 1;
    n['revision_id'] = 'rev_${++_seq}';
  }
}

void main() {
  late Directory root;
  late SqliteNoteStore linux;
  late SqliteNoteStore android;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cloud_pull_');
    linux = await SqliteNoteStore.open('${root.path}/linux');
    android = await SqliteNoteStore.open('${root.path}/android');
  });
  tearDown(() async {
    await linux.close();
    await android.close();
    await root.delete(recursive: true);
  });

  NoteSyncService device(SqliteNoteStore store, _Cloud cloud) =>
      NoteSyncService(
        store: store,
        api: ApiAdapter(
          client: cloud.client(),
          base: 'https://api.asodya.com/apps/annotations/v1',
        ),
      );

  /// Linux makes a private note with an image and syncs it explicitly.
  Future<LocalNote> syncedOnLinux(_Cloud cloud, String text) async {
    final image = await linux.importBytes(
      Uint8List.fromList([137, 80, 78, 71, 9, 8, 7]),
      name: 'photo.png',
      type: 'image/png',
    );
    final note = await linux.save(
      LocalNoteDraft(
        id: 'note_${text.hashCode.abs()}',
        schema: _schema,
        document: _paper(text, fileId: image.id),
        title: text,
      ),
    );
    final result = await device(
      linux,
      cloud,
    ).syncNote(note, accountId: _account);
    expect(result.isConflict, isFalse);
    return (await linux.load(note.id))!;
  }

  test('a private note synced on Linux comes down to Android with its '
      'file, bound to the account and synced', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Private plan');
    expect(made.syncState, LocalSyncState.synced);

    final pulled = await device(android, cloud).pullAccountNotes(_account);
    expect(pulled, 1);
    final copy = (await android.load(made.id))!;
    expect(copy.title, 'Private plan');
    expect(_text(copy), 'Private plan');
    expect(copy.accountId, _account);
    expect(copy.syncState, LocalSyncState.synced);
    expect(copy.serverNoteId, made.serverNoteId);
    expect(copy.serverRevision, made.serverRevision);
    expect(copy.serverOriginalRevisionId, made.serverOriginalRevisionId);
    final fileId = _fileId(copy)!;
    expect(
      await android.readAttachment(fileId),
      Uint8List.fromList([137, 80, 78, 71, 9, 8, 7]),
    );

    // A second pull adds nothing and makes no copy.
    expect(await device(android, cloud).pullAccountNotes(_account), 0);
    expect(await android.notes(), hasLength(1));
  });

  test('every page of the cloud list comes down', () async {
    final cloud = _Cloud(pageSize: 1);
    await syncedOnLinux(cloud, 'First');
    await syncedOnLinux(cloud, 'Second');
    await syncedOnLinux(cloud, 'Third');
    expect(await device(android, cloud).pullAccountNotes(_account), 3);
    expect((await android.notes()).map((n) => n.title).toSet(), {
      'First',
      'Second',
      'Third',
    });
  });

  test('a newer cloud version replaces an unchanged copy, and the next '
      'sync from that device does not conflict', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Version one');
    final phone = device(android, cloud);
    await phone.pullAccountNotes(_account);

    cloud.changeText(made.serverNoteId!, 'Version two');
    expect(await phone.pullAccountNotes(_account), 1);
    var copy = (await android.load(made.id))!;
    expect(_text(copy), 'Version two');
    expect(copy.syncState, LocalSyncState.synced);
    expect(copy.serverRevision, cloud.notes[made.serverNoteId]!['revision']);

    // An edit on Android then syncs on top of the cloud version.
    final edited = await android.save(
      LocalNoteDraft(
        id: copy.id,
        schema: copy.schema,
        document: _paper('Version three', fileId: _fileId(copy)),
        title: copy.title,
        accountId: _account,
      ),
    );
    final result = await phone.syncNote(edited, accountId: _account);
    expect(result.isConflict, isFalse);
    copy = (await android.load(made.id))!;
    expect(copy.syncState, LocalSyncState.synced);
  });

  test('a copy changed on this device keeps its change', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Shared start');
    final phone = device(android, cloud);
    await phone.pullAccountNotes(_account);
    final copy = (await android.load(made.id))!;
    await android.save(
      LocalNoteDraft(
        id: copy.id,
        schema: copy.schema,
        document: _paper('Phone edit', fileId: _fileId(copy)),
        title: copy.title,
        accountId: _account,
      ),
    );

    cloud.changeText(made.serverNoteId!, 'Linux edit');
    cloud.calls.clear();
    expect(await phone.pullAccountNotes(_account), 0);
    final kept = (await android.load(made.id))!;
    expect(_text(kept), 'Phone edit');
    expect(kept.syncState, LocalSyncState.changed);
    // The changed copy is not even downloaded.
    expect(cloud.calls, ['GET /me/notes']);
  });

  test('a copy changed here while its cloud version downloads keeps the '
      'change', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Before');
    final phone = device(android, cloud);
    await phone.pullAccountNotes(_account);
    cloud.changeText(made.serverNoteId!, 'Cloud during download');
    cloud.beforeDetail = (_) async {
      final copy = (await android.load(made.id))!;
      await android.save(
        LocalNoteDraft(
          id: copy.id,
          schema: copy.schema,
          document: _paper('Typed during download', fileId: _fileId(copy)),
          title: copy.title,
          accountId: _account,
        ),
      );
    };
    expect(await phone.pullAccountNotes(_account), 0);
    expect(_text((await android.load(made.id))!), 'Typed during download');
  });

  test('a note open in an editor is never replaced; it updates after '
      'the editor closes', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Open note');
    final open = <String>{};
    final phone = device(android, cloud);
    await phone.pullAccountNotes(_account, isOpen: open.contains);

    open.add(made.id);
    cloud.changeText(made.serverNoteId!, 'Changed elsewhere');
    cloud.calls.clear();
    expect(await phone.pullAccountNotes(_account, isOpen: open.contains), 0);
    expect(_text((await android.load(made.id))!), 'Open note');
    expect(cloud.calls, ['GET /me/notes']);

    open.remove(made.id);
    expect(await phone.pullAccountNotes(_account, isOpen: open.contains), 1);
    expect(_text((await android.load(made.id))!), 'Changed elsewhere');
  });

  test('a note that opens while its cloud version downloads is not '
      'replaced', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Closed at start');
    final open = <String>{};
    final phone = device(android, cloud);
    await phone.pullAccountNotes(_account, isOpen: open.contains);
    cloud.changeText(made.serverNoteId!, 'Cloud while opening');
    cloud.beforeDetail = (_) async => open.add(made.id);
    expect(await phone.pullAccountNotes(_account, isOpen: open.contains), 0);
    expect(_text((await android.load(made.id))!), 'Closed at start');
  });

  test('a note removed from this device stays removed after a pull', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'Removed on phone');
    final phone = device(android, cloud);
    await phone.pullAccountNotes(_account);
    await android.deleteNote(made.id);
    expect(await phone.pullAccountNotes(_account), 0);
    expect(await android.load(made.id), isNull);
    expect(await android.removedCloudNotes(_account), {made.serverNoteId});
    expect(await android.removedCloudNotes('other'), isEmpty);
  });

  test('removing an unsynced note or a Typed copy records nothing', () async {
    await android.save(
      LocalNoteDraft(id: 'local_only', schema: _schema, document: _paper('x')),
    );
    await android.deleteNote('local_only');
    await android.save(
      LocalNoteDraft(
        id: 'typed_copy',
        schema: DocumentSchema(DocumentFamily.typed.schemaName, 1),
        document: NoteDocument.fromJson({
          'blocks': <Object>[],
        }, schema: DocumentSchema(DocumentFamily.typed.schemaName, 1)),
        transcriptionSourceNoteId: 'the_original',
      ),
    );
    await android.setSync(
      'typed_copy',
      state: LocalSyncState.synced,
      accountId: _account,
      serverNoteId: 'srv_shared',
      serverRevision: 1,
    );
    await android.deleteNote('typed_copy');
    expect(await android.removedCloudNotes(_account), isEmpty);
  });

  test('two pulls at the same time share one run', () async {
    final cloud = _Cloud();
    await syncedOnLinux(cloud, 'Once');
    final phone = device(android, cloud);
    final results = await Future.wait([
      phone.pullAccountNotes(_account),
      phone.pullAccountNotes(_account),
    ]);
    expect(results, [1, 1]);
    expect(cloud.calls.where((c) => c == 'GET /me/notes'), hasLength(1));
    expect(await android.notes(), hasLength(1));
  });

  test('a signed-in list load on Android shows the note synced on Linux, '
      'with no extra step', () async {
    final cloud = _Cloud();
    final made = await syncedOnLinux(cloud, 'From Linux');
    final account = SwitchableInstalledAccount(
      const NativeSession(
        sessionId: 'session-a',
        csrfToken: 'csrf-a',
        verifiedUserUuidId: _account,
      ),
      MockClient((_) async => http.Response('{}', 404)),
    );
    final ws = LocalWorkspace(
      store: android,
      catalog: ProjectTagCatalog(),
      profile: PlatformProfile.fullWriter,
    );
    final handler = WorkspaceHandler(
      ws,
      account: account,
      sync: device(android, cloud),
    );
    await handler.load();
    expect(handler.notes!.map((n) => n.id), [made.id]);
    expect(handler.notes!.single.title, 'From Linux');
    // A note open in an editor is not replaced by the next list load.
    ws.hold(made.id);
    cloud.changeText(made.serverNoteId!, 'Changed on Linux');
    await handler.load();
    expect(_text((await android.load(made.id))!), 'From Linux');
    ws.release(made.id);
    await handler.load();
    expect(_text((await android.load(made.id))!), 'Changed on Linux');
    handler.dispose();
  });

  test('signed out, the list load sends no cloud request', () async {
    final cloud = _Cloud();
    await syncedOnLinux(cloud, 'Not here');
    cloud.calls.clear();
    final ws = LocalWorkspace(
      store: android,
      catalog: ProjectTagCatalog(),
      profile: PlatformProfile.fullWriter,
    );
    final handler = WorkspaceHandler(ws, sync: device(android, cloud));
    await handler.load();
    expect(handler.notes, isEmpty);
    expect(cloud.calls, isEmpty);
    handler.dispose();
  });

  test(
    'syncNote PUT and PATCH send metadata.title on rename and clear',
    () async {
      final cloud = _Cloud();
      final made = await syncedOnLinux(cloud, 'Initial Title');
      final syncer = device(linux, cloud);

      // Rename on already-synced note without baseDocument (PUT).
      await linux.save(
        LocalNoteDraft(
          id: made.id,
          schema: _schema,
          document: made.document,
          title: '  Renamed Title  ',
          accountId: _account,
        ),
      );
      final renamed = (await linux.load(made.id))!;
      await syncer.syncNote(renamed, accountId: _account);
      expect(cloud.putBodies.last['metadata'], {'title': 'Renamed Title'});
      expect(cloud.notes[made.serverNoteId!]!['title'], 'Renamed Title');

      // Clear title to null on PUT -> sends empty string.
      await linux.save(
        LocalNoteDraft(
          id: made.id,
          schema: _schema,
          document: made.document,
          title: null,
          accountId: _account,
        ),
      );
      final clearedPut = (await linux.load(made.id))!;
      await syncer.syncNote(clearedPut, accountId: _account);
      expect(cloud.putBodies.last['metadata'], {'title': ''});
      expect(cloud.notes[made.serverNoteId!]!['title'], isNull);

      // Rename back, then clear title with baseDocument (PATCH) -> sends empty string.
      await linux.save(
        LocalNoteDraft(
          id: made.id,
          schema: _schema,
          document: _paper('With base'),
          title: 'Temp Title',
          accountId: _account,
        ),
      );
      final reTitled = (await linux.load(made.id))!;
      await syncer.syncNote(reTitled, accountId: _account);

      await linux.save(
        LocalNoteDraft(
          id: made.id,
          schema: _schema,
          document: _paper('Patched body'),
          title: '   ',
          accountId: _account,
        ),
      );
      final clearedPatch = (await linux.load(made.id))!;
      await syncer.syncNote(
        clearedPatch,
        accountId: _account,
        baseDocument: reTitled.document,
      );
      expect(cloud.patchBodies.last['metadata'], {'title': ''});
      expect(cloud.notes[made.serverNoteId!]!['title'], isNull);
    },
  );

  test(
    'pullAccountNotes updates title-only cloud changes and clears removed titles',
    () async {
      final cloud = _Cloud();
      final made = await syncedOnLinux(cloud, 'Original Title');
      final phone = device(android, cloud);
      expect(await phone.pullAccountNotes(_account), 1);
      var copy = (await android.load(made.id))!;
      expect(copy.title, 'Original Title');

      // 1. Title-only rename in cloud (revision bumped, revision_id unchanged).
      cloud.renameNote(made.serverNoteId!, 'Cloud Renamed Title');
      expect(await phone.pullAccountNotes(_account), 1);
      copy = (await android.load(made.id))!;
      expect(copy.title, 'Cloud Renamed Title');
      expect(copy.syncState, LocalSyncState.synced);
      expect(copy.serverRevision, cloud.notes[made.serverNoteId!]!['revision']);

      // 2. Title-only clear in cloud -> local.title becomes null.
      cloud.renameNote(made.serverNoteId!, '');
      expect(await phone.pullAccountNotes(_account), 1);
      copy = (await android.load(made.id))!;
      expect(copy.title, isNull);
      expect(copy.syncState, LocalSyncState.synced);

      // 3. Document + title pull where title was cleared in cloud.
      cloud.renameNote(made.serverNoteId!, 'Restored Title');
      expect(await phone.pullAccountNotes(_account), 1);
      copy = (await android.load(made.id))!;
      expect(copy.title, 'Restored Title');

      cloud.changeText(made.serverNoteId!, 'New body too', clearTitle: true);
      expect(await phone.pullAccountNotes(_account), 1);
      copy = (await android.load(made.id))!;
      expect(_text(copy), 'New body too');
      expect(copy.title, isNull);
      expect(copy.syncState, LocalSyncState.synced);
    },
  );
}
