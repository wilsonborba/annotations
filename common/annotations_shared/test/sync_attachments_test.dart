import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/local_note_store.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'support/annotations_api_contract.dart';
import 'support/fake_server_files.dart';

/// annotations#71: a sync uploads the managed local files that the note
/// references, because the API accepts only ready files of the owner.
final _schema = DocumentSchema(DocumentFamily.original.schemaName, 1);

NoteDocument _paper(String text, List<String> fileIds) =>
    NoteDocument.fromJson({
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
        for (final (i, id) in fileIds.indexed)
          {
            'id': 'it_img_$i',
            'kind': 'image',
            'x': 0,
            'y': 60.0 + i * 100,
            'width': 80,
            'height': 80,
            'file_id': id,
          },
      ],
    }, schema: _schema);

/// The server double: file routes, and note routes that refuse a document
/// naming a file that is not a ready file of the owner.
final class _Server {
  _Server({this.owner = 'acc_1'});

  final String owner;
  final files = FakeServerFiles();
  final notes = <Map<String, dynamic>>[];
  final calls = <String>[];
  Map<String, dynamic>? conflictDocument;
  var revision = 0;

  http.Client client() => AnnotationsApiContract(
    onValid: (req, body) async {
      final path = req.url.path.substring('/apps/annotations/v1'.length);
      calls.add('${req.method} $path');
      final file = files.handle(req, body, owner: owner);
      if (file != null) return file;
      if (req.method == 'GET' && path == '/me/notes/srv_note') {
        return http.Response(
          jsonEncode({
            'note_id': 'srv_note',
            'revision': revision,
            'representations': [
              {
                'representation': 'original',
                'schema_version': 1,
                'document': conflictDocument,
              },
            ],
          }),
          200,
        );
      }
      if (req.method == 'GET') {
        return http.Response(jsonEncode({'items': []}), 200);
      }
      if (files.checkNote(body, owner: owner) case final refused?) {
        return refused;
      }
      if (conflictDocument != null) {
        return http.Response(jsonEncode({'error': 'revision_mismatch'}), 409);
      }
      notes.add(body!);
      return http.Response(
        jsonEncode({'note_id': 'srv_note', 'revision': ++revision}),
        req.method == 'POST' ? 201 : 200,
      );
    },
  ).toMockClient();
}

String _sentFileId(Map<String, dynamic> body) {
  final reps = body['representations'] as Map?;
  final document = (reps?['original'] as Map?)?['document'] ?? body['document'];
  final items = (document as Map)['items'] as List;
  return (items.firstWhere((i) => (i as Map)['kind'] == 'image')
          as Map)['file_id']
      as String;
}

void main() {
  late Directory root;
  late SqliteNoteStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('sync_files_');
    store = await SqliteNoteStore.open(root.path);
  });
  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  NoteSyncService service(_Server server) => NoteSyncService(
    store: store,
    api: ApiAdapter(
      client: server.client(),
      base: 'https://api.asodya.com/apps/annotations/v1',
    ),
  );

  test('the first sync uploads the image and sends its server id', () async {
    final bytes = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);
    final image = await store.importBytes(
      bytes,
      name: 'photo\u0007/1.png',
      type: 'IMAGE/PNG; charset=binary',
    );
    final note = await store.save(
      LocalNoteDraft(
        id: 'n1',
        schema: _schema,
        document: _paper('hi', [image.id]),
      ),
    );
    final server = _Server();

    final result = await service(server).syncNote(note, accountId: 'acc_1');

    expect(result.isConflict, isFalse);
    expect(server.files.reservations, 1);
    expect(server.files.uploads, 1);
    final uploaded = server.files.files.values.single;
    expect(uploaded.filename, 'photo__1.png');
    expect(uploaded.contentType, 'image/png');
    expect(uploaded.size, bytes.length);
    expect(uploaded.checksum, sha256.convert(bytes).toString());
    expect(uploaded.bytes, bytes);
    final serverId = server.files.files.keys.single;
    expect(_sentFileId(server.notes.single), serverId);
    // The device copy keeps its local file.
    final local = await store.load('n1');
    expect(referencedFiles(local!.document), {image.id});
    expect(await store.serverFileFor(image.id, accountId: 'acc_1'), serverId);
  });

  test('a later sync reuses the uploaded file', () async {
    final image = await store.importBytes(
      Uint8List.fromList([1, 2, 3]),
      name: 'a.png',
      type: 'image/png',
    );
    var note = await store.save(
      LocalNoteDraft(
        id: 'n1',
        schema: _schema,
        document: _paper('v1', [image.id]),
      ),
    );
    final server = _Server();
    final sync = service(server);
    await sync.syncNote(note, accountId: 'acc_1');
    note = await store.save(
      LocalNoteDraft(
        id: 'n1',
        schema: _schema,
        document: _paper('v2', [image.id]),
      ),
    );

    await sync.syncNote(note, accountId: 'acc_1', baseRevision: 1);

    expect(server.files.reservations, 1);
    expect(server.notes, hasLength(2));
    expect(_sentFileId(server.notes.last), server.files.files.keys.single);
    expect(server.calls, contains('PUT /me/notes/srv_note'));
  });

  test('a remembered file that the server lost uploads again', () async {
    final image = await store.importBytes(
      Uint8List.fromList([4, 5, 6]),
      name: 'b.png',
      type: 'image/png',
    );
    final note = await store.save(
      LocalNoteDraft(
        id: 'n1',
        schema: _schema,
        document: _paper('x', [image.id]),
      ),
    );
    await store.rememberServerFile(
      image.id,
      accountId: 'acc_1',
      serverFileId: 'srv_gone',
    );
    final server = _Server();

    await service(server).syncNote(note, accountId: 'acc_1');

    expect(server.calls, contains('GET /me/files/srv_gone'));
    expect(server.files.reservations, 1);
    final serverId = server.files.files.keys.single;
    expect(_sentFileId(server.notes.single), serverId);
    expect(await store.serverFileFor(image.id, accountId: 'acc_1'), serverId);
  });

  test('uploads are per account', () async {
    final image = await store.importBytes(
      Uint8List.fromList([7, 8]),
      name: 'c.png',
      type: 'image/png',
    );
    await store.rememberServerFile(
      image.id,
      accountId: 'acc_other',
      serverFileId: 'srv_of_other',
    );
    final note = await store.save(
      LocalNoteDraft(
        id: 'n1',
        schema: _schema,
        document: _paper('x', [image.id]),
      ),
    );
    final server = _Server();

    await service(server).syncNote(note, accountId: 'acc_1');

    expect(server.calls, isNot(contains('GET /me/files/srv_of_other')));
    expect(server.files.reservations, 1);
  });

  test(
    'pulling a 409 conflict downloads unknown server files in place without duplicating the note',
    () async {
      final mine = await store.importBytes(
        Uint8List.fromList([1, 1, 1]),
        name: 'mine.png',
        type: 'image/png',
      );
      var note = await store.save(
        LocalNoteDraft(
          id: 'n1',
          schema: _schema,
          document: _paper('v1', [mine.id]),
        ),
      );
      final server = _Server();
      final sync = service(server);
      await sync.syncNote(note, accountId: 'acc_1');
      final mineOnServer = server.files.files.keys.single;
      // Another device added a file and saved a newer version.
      final otherBytes = Uint8List.fromList([9, 9, 9, 9]);
      server.files.files['srv_other'] = FakeServerFile(
        owner: 'acc_1',
        filename: 'other.png',
        contentType: 'image/png',
        size: otherBytes.length,
        checksum: sha256.convert(otherBytes).toString(),
      )..bytes = otherBytes;
      server.revision = 5;
      server.conflictDocument = _paper('server', [
        mineOnServer,
        'srv_other',
      ]).toJson();
      note = await store.save(
        LocalNoteDraft(
          id: 'n1',
          schema: _schema,
          document: _paper('v2', [mine.id]),
        ),
      );

      final result = await sync.syncNote(
        note,
        accountId: 'acc_1',
        baseRevision: 1,
        conflictPolicy: SyncConflictPolicy.ask,
        onConflict: (_) async => const SyncConflictChoice(
          resolution: SyncConflictResolution.pullCloud,
        ),
      );

      expect(result.isConflict, isTrue);
      expect(result.conflictCopy, isNull);
      expect(result.resolution, SyncConflictResolution.pullCloud);
      expect((await store.notes()).length, 1);
      final updated = (await store.load('n1'))!;
      final files = referencedFiles(updated.document);
      expect(files, hasLength(2));
      expect(files, contains(mine.id));
      final downloaded = files.firstWhere((id) => id != mine.id);
      expect(await store.readAttachment(downloaded), otherBytes);
      expect((await store.attachment(downloaded))!.name, 'other.png');
      expect(
        await store.serverFileFor(downloaded, accountId: 'acc_1'),
        'srv_other',
      );
      expect(server.files.downloads, 1);
    },
  );

  test('the file map survives a restart', () async {
    final image = await store.importBytes(
      Uint8List.fromList([3]),
      name: 'd.png',
      type: 'image/png',
    );
    await store.rememberServerFile(
      image.id,
      accountId: 'acc_1',
      serverFileId: 'srv_d',
    );
    await store.close();
    store = await SqliteNoteStore.open(root.path);
    // An unreferenced import is removed at start, and its map goes with it.
    expect(await store.attachment(image.id), isNull);
    expect(await store.serverFileFor(image.id, accountId: 'acc_1'), isNull);

    final kept = await store.importBytes(
      Uint8List.fromList([4]),
      name: 'e.png',
      type: 'image/png',
    );
    await store.save(
      LocalNoteDraft(
        id: 'n1',
        schema: _schema,
        document: _paper('x', [kept.id]),
      ),
    );
    await store.rememberServerFile(
      kept.id,
      accountId: 'acc_1',
      serverFileId: 'srv_e',
    );
    await store.close();
    store = await SqliteNoteStore.open(root.path);
    expect(await store.serverFileFor(kept.id, accountId: 'acc_1'), 'srv_e');
    expect(
      await store.attachmentForServerFile('srv_e', accountId: 'acc_1'),
      kept.id,
    );
  });

  test('a failure names its reason', () {
    expect(describeCloudFailure(ApiError(401, 'x')).key, 'cloudSignInAgain');
    expect(describeCloudFailure(ApiError(413, 'x')).key, 'cloudTooLarge');
    expect(
      describeCloudFailure(
        ApiError(422, 'x', details: {'code': 'file_too_large'}),
      ).key,
      'cloudTooLarge',
    );
    expect(describeCloudFailure(ApiError(503, 'x')).key, 'cloudUnavailable');
    final refused = describeCloudFailure(ApiError(422, 'missing_file: gone'));
    expect(refused.key, 'cloudRefused');
    expect(refused.detail, 'missing_file: gone');
    expect(
      describeCloudFailure(const SocketException('down')).key,
      'cloudOffline',
    );
    expect(
      describeCloudFailure(http.ClientException('down')).key,
      'cloudOffline',
    );
    expect(describeCloudFailure(StateError('x')).key, 'cloudFailed');
  });
}
