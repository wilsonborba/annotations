import 'dart:convert';
import 'dart:typed_data';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/services/instant_room_service.dart';
import 'package:annotations_shared/domain/services/instant_room_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'support/fake_room_server.dart';

void main() {
  test(
    'a stale device cannot edit a replacement, while its new client can',
    () async {
      final server = FakeRoomServer(code: 'test_123', expiresAt: 1000);
      final old = InstantRoomService(
        ApiAdapter(client: server.client(), base: 'https://api.test'),
      );
      await old.joinRoom(server.code);
      server.expiresAt =
          1900; // Actual server generation changes, device clock does not.
      final current = InstantRoomService(
        ApiAdapter(client: server.client(), base: 'https://api.test'),
      );
      await current.joinRoom(server.code);
      final item = {
        'id': 'old_text',
        'kind': 'text',
        'x': 0,
        'y': 0,
        'width': 96,
        'height': 48,
        'spans': [
          {'text': 'stale private draft'},
        ],
      };
      expect(await old.sendCompletedEdit(item), isFalse);
      expect(old.state, InstantSharingState.expired);
      expect(server.items, isEmpty);
      expect(
        await current.sendCompletedEdit({...item, 'id': 'current_text'}),
        isTrue,
      );
      expect(server.items.keys, ['current_text']);
    },
  );

  test(
    'polling a legacy backend cannot silently adopt a replacement document',
    () async {
      var expiry = 1000;
      final requests = <http.Request>[];
      final api = ApiAdapter(
        base: 'https://api.test',
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'code': 'room',
              'expires_at': expiry,
              'revision': 0,
              'document': {
                'page': {
                  'width': 1000,
                  'background': {'kind': 'blank'},
                },
                'items': expiry == 1000
                    ? []
                    : [
                        {'id': 'replacement_private', 'kind': 'text'},
                      ],
              },
            }),
            200,
          );
        }),
      );
      final room = InstantRoomService(api);
      await room.joinRoom('room');
      expiry = 1900;
      await room.refresh();
      expect(requests.last.headers['x-room-expires-at'], '1000');
      expect(room.state, InstantSharingState.expired);
      expect(room.items, isEmpty);
      expect(room.pendingEdits, isEmpty);
    },
  );

  test(
    'expired generation cannot reserve or upload a file into its replacement',
    () async {
      final server = FakeRoomServer(code: 'room', expiresAt: 1000);
      final room = InstantRoomService(
        ApiAdapter(client: server.client(), base: 'https://api.test'),
      );
      await room.joinRoom(server.code);
      final files = RoomFiles(room, readPath: (_) async => Uint8List(0));
      server.expiresAt = 1900;
      await expectLater(
        files.importBytes(
          Uint8List.fromList([1, 2, 3]),
          name: 'synthetic.txt',
          type: 'text/plain',
        ),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 410)),
      );
      expect(room.state, InstantSharingState.expired);
      expect(server.fileMeta, isEmpty);
      expect(server.fileBytes, isEmpty);
    },
  );
}
