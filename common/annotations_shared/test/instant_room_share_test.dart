// Room sharing over time (annotations#44, C1.1 to C1.7): pause before
// sharing, no sharing during a gesture, polling with rebase, lost connection
// and retry, fixed expiry. Two editors share one stateful fake server.
import 'dart:async';
import 'dart:typed_data';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/models/local_note.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/editor_files.dart';
import 'package:annotations_shared/domain/services/instant_room_service.dart';
import 'package:annotations_shared/domain/services/instant_room_share.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/fake_room_server.dart';

const _api = 'https://api.example.test/apps/annotations/v1';
const _fast = RoomShareSettings(
  pause: Duration(milliseconds: 20),
  poll: Duration(milliseconds: 30),
);

Map<String, Object?> text(String id, String value, {num y = 32}) => {
  'id': id,
  'kind': 'text',
  'x': 96,
  'y': y,
  'width': 320,
  'height': 32,
  'spans': [
    {'text': value},
  ],
};

InstantRoomDocument roomDoc(List<Map<String, Object?>> items) =>
    RoomShare.documentOf({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': items,
    });

final class _Editor implements RoomEditor {
  _Editor(this.document);
  @override
  InstantRoomDocument document;
  @override
  bool busy = false;
  int shown = 0;
  @override
  bool receive(InstantRoomDocument next) {
    if (busy) return false;
    document = next;
    shown++;
    return true;
  }

  /// A local accepted edit, handed to the share like the paper handler does.
  void edit(RoomShare share, List<Map<String, Object?>> items) {
    document = roomDoc(items);
    share.edited(
      LocalNoteDraft(id: 'room', schema: document.schema, document: document),
    );
  }

  List<String> get texts => [
    for (final it in document.toJson()['items'] as List)
      '${((it as Map)['spans'] as List).first['text']}',
  ];
}

final class _NoFiles implements EditorFiles {
  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('files');
  @override
  Future<Uint8List?> readAttachment(String id) async => null;
}

Future<(RoomShare, _Editor)> open(
  FakeRoomServer server, {
  DateTime Function()? clock,
  RoomShareSettings settings = _fast,
}) async {
  final room = InstantRoomService(
    ApiAdapter(client: server.client(), base: _api),
  );
  await room.joinRoom(server.code);
  final share = RoomShare(
    room,
    files: _NoFiles(),
    settings: settings,
    clock: clock,
  );
  final editor = _Editor(RoomShare.documentOf(room.document));
  share.attach(editor);
  addTearDown(share.dispose);
  return (share, editor);
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  test(
    'an edit is shared after the pause and reaches the other person',
    () async {
      final server = FakeRoomServer();
      final (shareA, a) = await open(
        server,
        settings: const RoomShareSettings(
          pause: Duration(milliseconds: 250),
          poll: Duration(milliseconds: 30),
        ),
      );
      final (_, b) = await open(server);

      a.edit(shareA, [text('t1', 'hello')]);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(server.items, isEmpty, reason: 'nothing before the pause');
      expect(shareA.state.value, SaveState.saving);
      await until(() => server.items.containsKey('t1'));
      await until(() => shareA.sharing.value == InstantSharingState.shared);
      await until(() => b.texts.contains('hello'));
    },
  );

  test('nothing is shared while a gesture holds the page', () async {
    final server = FakeRoomServer();
    final (share, a) = await open(server);
    a.busy = true;
    a.edit(share, [text('t1', 'mid gesture')]);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(server.items, isEmpty);
    a.busy = false;
    await until(() => server.items.containsKey('t1'));
  });

  test('a change from someone else does not drop my unshared change', () async {
    final server = FakeRoomServer();
    final (shareA, a) = await open(server);
    final (shareB, b) = await open(server);
    b.edit(shareB, [text('b1', 'from B', y: 96)]);
    await until(() => server.items.containsKey('b1'));
    // A types before A's poll brought b1 in.
    a.edit(shareA, [text('a1', 'from A')]);
    await until(() => server.items.containsKey('a1'));
    await until(() => a.texts.toSet().containsAll(['from A', 'from B']));
    await until(() => b.texts.toSet().containsAll(['from A', 'from B']));
  });

  test('connection lost keeps the change; Retry reads the room first, then '
      'shares it', () async {
    final server = FakeRoomServer();
    final (share, a) = await open(server);
    a.edit(share, [text('t1', 'kept')]);
    server.offline = true;
    await until(
      () => share.sharing.value == InstantSharingState.connectionLost,
    );
    expect(share.state.value, SaveState.failed);
    server.offline = false;
    final callsBefore = server.calls.length;
    await share.retry();
    await until(() => server.items.containsKey('t1'));
    expect(server.calls[callsBefore], 'GET /instant/ROOM12');
    expect(share.sharing.value, InstantSharingState.shared);
  });

  test('a rejected write is not retried in a tight loop', () async {
    final server = FakeRoomServer()..rejectItemWrites = true;
    final blocked = Completer<void>();
    var attempts = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST' && request.url.path.endsWith('/items')) {
        attempts++;
        if (attempts == 3) await blocked.future;
        if (attempts > 3) throw http.ClientException('offline');
      }
      return server.handle(request);
    });
    final room = InstantRoomService(ApiAdapter(client: client, base: _api));
    await room.joinRoom(server.code);
    final share = RoomShare(room, files: _NoFiles(), settings: _fast);
    final editor = _Editor(RoomShare.documentOf(room.document));
    share.attach(editor);
    addTearDown(() {
      share.dispose();
      client.close();
    });

    editor.edit(share, [text('bad', 'rejected')]);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final observed = attempts;
    server.offline = true;
    if (!blocked.isCompleted) blocked.complete();
    if (observed >= 3) {
      await until(
        () => share.sharing.value == InstantSharingState.connectionLost,
      );
    }
    expect(observed, 1, reason: '422 must stay pending for explicit retry');
  });

  test(
    'a write response arriving after expiry cannot restore the document',
    () async {
      final server = FakeRoomServer();
      final response = Completer<void>();
      server.beforeItemWrite = () => response.future;
      final room = InstantRoomService(
        ApiAdapter(client: server.client(), base: _api),
      );
      await room.joinRoom(server.code);
      final share = RoomShare(room, files: _NoFiles(), settings: _fast);
      final editor = _Editor(RoomShare.documentOf(room.document));
      share.attach(editor);
      addTearDown(share.dispose);

      editor.edit(share, [text('late', 'must clear')]);
      await until(() => server.calls.contains('POST /instant/ROOM12/items'));
      room.expire();
      response.complete();
      await until(() => share.sharing.value == InstantSharingState.expired);
      expect(editor.texts, isEmpty);
      expect(room.items, isEmpty);
    },
  );

  test(
    'a write response after share disposal does not update the editor',
    () async {
      final server = FakeRoomServer();
      final response = Completer<void>();
      server.beforeItemWrite = () => response.future;
      final room = InstantRoomService(
        ApiAdapter(client: server.client(), base: _api),
      );
      await room.joinRoom(server.code);
      final share = RoomShare(room, files: _NoFiles(), settings: _fast);
      final editor = _Editor(RoomShare.documentOf(room.document));
      share.attach(editor);
      var disposed = false;
      addTearDown(() {
        if (!disposed) share.dispose();
      });

      editor.edit(share, [text('late', 'closed editor')]);
      await until(() => server.calls.contains('POST /instant/ROOM12/items'));
      final shown = editor.shown;
      share.dispose();
      disposed = true;
      response.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(editor.shown, shown);
      expect(share.state.value, SaveState.saving);
    },
  );

  test('the room expires at its fixed time: sharing stops and the content is '
      'cleared, without extension', () async {
    final server = FakeRoomServer(expiresAt: 1700000900);
    var now = DateTime.fromMillisecondsSinceEpoch(
      1700000900 * 1000 - 150,
      isUtc: true,
    );
    final (share, a) = await open(server, clock: () => now);
    a.edit(share, [text('t1', 'x')]);
    await until(() => server.items.containsKey('t1'));
    expect(share.nearExpiry, isTrue);
    now = now.add(const Duration(seconds: 1));
    await until(() => share.sharing.value == InstantSharingState.expired);
    expect(a.texts, isEmpty);
    final calls = server.calls.length;
    a.edit(share, [text('t2', 'after')]);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(server.calls.length, calls, reason: 'no request after expiry');
    expect(share.remaining, Duration.zero);
  });

  test(
    'the same block edited by two people: the later one is kept for review',
    () async {
      final server = FakeRoomServer();
      final (shareA, a) = await open(server);
      final (shareB, b) = await open(server);
      a.edit(shareA, [text('t1', 'start')]);
      await until(() => b.texts.contains('start'));
      // Both change t1 at once; A is shared first.
      b.busy = true;
      a.edit(shareA, [text('t1', 'A wins')]);
      b.document = roomDoc([text('t1', 'B late')]);
      await until(
        () =>
            server.items['t1']?['spans'].toString().contains('A wins') ?? false,
      );
      b.busy = false;
      b.edit(shareB, [text('t1', 'B late')]);
      await until(() => shareB.conflicts.value.isNotEmpty);
      expect(shareB.conflicts.value.single.text, 'B late');
      await until(() => b.texts.single == 'A wins');
    },
  );

  test('busy editor does not advance sync base on remote poll updates', () async {
    final server = FakeRoomServer();
    final (shareA, a) = await open(server);
    final (shareB, b) = await open(server);
    a.edit(shareA, [text('t1', 'initial')]);
    await until(() => b.texts.contains('initial'));

    final baseBefore = shareB.sync.base;
    b.busy = true;
    a.edit(shareA, [text('t1', 'initial'), text('t2', 'remote-while-busy')]);
    await until(() => server.items.containsKey('t2'));
    await Future<void>.delayed(const Duration(milliseconds: 80));

    // Because b is busy, neither its document nor sync base should advance yet.
    expect(b.texts, ['initial']);
    expect(shareB.sync.base, baseBefore);

    // Once b is no longer busy, the next poll applies the remote change cleanly.
    b.busy = false;
    await until(() => b.texts.contains('remote-while-busy'));
  });
}
