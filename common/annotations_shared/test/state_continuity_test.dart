import 'package:annotations_shared/domain/services/installed_account.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('AS3.NATIVE.STATE.01 Annotations pending handoff continuity', () {
    test(
      'persists pending handoff across cold NativeAuthService restart and preserves on notFinished',
      () async {
        final storage = InMemorySecureSessionStorage();
        final mockClient = MockClient((request) async {
          return http.Response(
            '{"data":{"code":"HANDOFF_NOT_FINISHED"}}',
            404,
          );
        });

        final authBeforeKill = NativeAuthService(
          client: mockClient,
          storage: storage,
          gatewayBaseUrl: 'https://api.asodya.com',
        );
        final started = authBeforeKill.prepareHandoff();
        await authBeforeKill.persistCurrentHandoff();
        expect(await storage.readPendingHandoff(), isNotNull);

        // Simulate OS process eviction: brand new NativeAuthService instance
        // reading the same OS secure storage.
        final authAfterRestart = NativeAuthService(
          client: mockClient,
          storage: storage,
          gatewayBaseUrl: 'https://api.asodya.com',
        );
        expect(authAfterRestart.pendingHandoff, isNull);
        final restored = await authAfterRestart.restorePendingHandoff();
        expect(restored, isNotNull);
        expect(restored!.handoffId, started.handoffId);
        expect(restored.matchCode, started.matchCode);
        expect(restored.challengeBase64Url, started.challengeBase64Url);

        // HANDOFF_NOT_FINISHED must NOT clear the persisted handoff.
        final result = await authAfterRestart.finishLogin();
        expect(result.status, FinishLoginStatus.notFinished);
        expect(authAfterRestart.pendingHandoff?.handoffId, started.handoffId);
        expect(await storage.readPendingHandoff(), isNotNull);

        // Explicit cancel clears both RAM and OS secure storage.
        authAfterRestart.cancelPendingLogin();
        await Future<void>.delayed(Duration.zero);
        expect(authAfterRestart.pendingHandoff, isNull);
        expect(await storage.readPendingHandoff(), isNull);
      },
    );

    test(
      'InstalledAccount.startLogin reuses active restored handoff unless forceNew',
      () async {
        final storage = InMemorySecureSessionStorage();
        final client = MockClient((_) async => http.Response('{}', 401));
        final auth1 = NativeAuthService(
          client: client,
          storage: storage,
          gatewayBaseUrl: 'https://api.asodya.com',
        );
        final original = auth1.prepareHandoff();
        await auth1.persistCurrentHandoff();

        final openedUris = <Uri>[];
        final auth2 = NativeAuthService(
          client: client,
          storage: storage,
          gatewayBaseUrl: 'https://api.asodya.com',
        );
        final account = InstalledAccount(
          auth: auth2,
          client: client,
          platform: 'android',
          open: (uri) async => openedUris.add(uri),
          aes: (key, iv, data) async => data,
          appContextKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=',
        );

        await account.startLogin();
        expect(account.matchCode, original.matchCode);
        expect(auth2.pendingHandoff?.handoffId, original.handoffId);
        expect(openedUris, hasLength(1));

        await account.startLogin(forceNew: true);
        expect(auth2.pendingHandoff?.handoffId, isNot(original.handoffId));
      },
    );
  });
}
