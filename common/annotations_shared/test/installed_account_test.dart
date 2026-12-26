import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/platform_profile.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/aes_cbc.dart';
import 'package:annotations_shared/dal/remote/fernet_token.dart';
import 'package:annotations_shared/domain/services/account_service.dart'
    show AccountStatus;
import 'package:annotations_shared/domain/services/installed_account.dart';
import 'package:annotations_shared/domain/services/local_workspace.dart';
import 'package:annotations_shared/domain/services/native_auth_service.dart';
import 'package:annotations_shared/domain/services/note_sync_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/export.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures.dart';
import 'support/layout_capture_fonts.dart'
    show invalidateLayoutCapturePaint, loadLayoutCaptureFonts;

/// annotations#38 stage 3: the installed sign-in with the native handoff.

const key = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';
const gateway = 'https://gateway.test';

/// A fake gateway like api_for_apps: the exchange answers
/// HANDOFF_NOT_FINISHED until the browser step is done, then the session;
/// user info needs the session cookie; log-out needs the CSRF header.
class FakeGateway {
  bool browserDone = false, alive = false;
  bool offline = false;
  String userUuidId = 'user-1';
  final calls = <String>[];
  final opened = <Uri>[];
  final storage = InMemorySecureSessionStorage();

  late final client = MockClient((r) async {
    calls.add('${r.method} ${r.url.path}');
    switch ((r.method, r.url.path)) {
      case ('POST', '/apps/api/v1/exchange'):
        // The gateway reads the application as `app_id`.
        if ((jsonDecode(r.body) as Map)['app_id'] != 'annotations') {
          return json({'message': 'Unsupported initiating application'}, 400);
        }
        if (!browserDone) {
          return json({
            'data': {'code': 'HANDOFF_NOT_FINISHED'},
          }, 409);
        }
        alive = true;
        return json({
          'data': {
            'session_id': 'sid-1',
            'csrf_token': 'csrf-1',
            'location': {'city': 'Bangkok', 'country': 'Thailand'},
          },
        });
      case ('GET', '/user/info/v1/'):
        if (offline) throw const SocketException('offline');
        final ok = alive && (r.headers['cookie'] ?? '').contains('sid=sid-1');
        return ok
            ? json({
                'data': {
                  'id': 42,
                  'uuid_id': userUuidId,
                  'email': 'ana@example.com',
                },
              })
            : json({'detail': 'Missing Authentications Parameters...'}, 403);
      case ('POST', '/user/sync/v1/log-out'):
        if (r.headers['x-csrf-token'] != 'csrf-1') {
          return json({'detail': 'Missing Authentications Parameters...'}, 403);
        }
        alive = false;
        return json({'message': 'Logged out successfully.'});
    }
    return json({'detail': 'Not Found'}, 404);
  });

  static http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  late final account = InstalledAccount(
    auth: NativeAuthService(
      client: client,
      storage: storage,
      gatewayBaseUrl: gateway,
    ),
    client: client,
    platform: 'linux',
    open: (uri) async => opened.add(uri),
    aes: aesCbcEncrypt,
    appContextKey: key,
    authBase: 'https://auth.test',
  );
}

class DelayedVerifiedStorage implements SecureSessionStorage {
  NativeSession? session;
  final enteredVerifiedWrite = Completer<void>();
  final releaseVerifiedWrite = Completer<void>();

  @override
  Future<NativeSession?> readSession() async => session;

  @override
  Future<void> writeSession(NativeSession value) async {
    if (value.sessionId == 'sid-a' && value.verifiedUserUuidId != null) {
      enteredVerifiedWrite.complete();
      await releaseVerifiedWrite.future;
    }
    session = value;
  }

  @override
  Future<void> deleteSession() async {
    session = null;
  }
}

class UnavailableReadStorage implements SecureSessionStorage {
  NativeSession? session;
  int deleteCount = 0;
  final readStarted = Completer<void>();
  final releaseFirstRead = Completer<void>();
  final bool delayFirstRead;
  int _readCount = 0;

  UnavailableReadStorage({this.delayFirstRead = false});

  @override
  Future<NativeSession?> readSession() async {
    _readCount++;
    if (_readCount == 1) {
      if (!readStarted.isCompleted) readStarted.complete();
      if (delayFirstRead) await releaseFirstRead.future;
      throw const SecureStorageUnavailableException();
    }
    return session;
  }

  @override
  Future<void> writeSession(NativeSession value) async {
    session = value;
  }

  @override
  Future<void> deleteSession() async {
    deleteCount++;
    session = null;
  }
}

/// Opens a Fernet token with the real cipher (the inverse of the app).
Map<String, dynamic> openToken(String token) {
  final raw = base64Url.decode(token);
  final k = base64Url.decode(key);
  final cipher =
      PaddedBlockCipherImpl(PKCS7Padding(), CBCBlockCipher(AESEngine()))..init(
        false,
        PaddedBlockCipherParameters<CipherParameters, CipherParameters>(
          ParametersWithIV<KeyParameter>(
            KeyParameter(Uint8List.fromList(k.sublist(16))),
            Uint8List.fromList(raw.sublist(9, 25)),
          ),
          null,
        ),
      );
  final plain = cipher.process(
    Uint8List.fromList(raw.sublist(25, raw.length - 32)),
  );
  return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
}

late Directory root;
late SqliteNoteStore store;

Future<void> openApp(
  WidgetTester tester,
  FakeGateway g, {
  String? at,
  String locale = 'en',
  PlatformProfile profile = PlatformProfile.fullWriter,
  double width = 1300,
  double height = 1000,
}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  SharedPreferences.setMockInitialValues({'annotations.locale': locale});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, height);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    RepaintBoundary(
      key: const Key('installed-layout-capture'),
      child: AnnotationsApp(
        key: UniqueKey(),
        trackingEnabled: false,
        service: fixtureService(),
        workspace: LocalWorkspace(
          store: store,
          catalog: ProjectTagCatalog(),
          profile: profile,
        ),
        installed: g.account,
        initialLocation: at,
      ),
    ),
  );
  await settle(tester);
}

Future<void> captureLayoutIfRequested(WidgetTester tester, String name) async {
  final directory = Platform.environment['NOTES_LAYOUT_CAPTURE_DIR'];
  if (directory == null || directory.isEmpty) return;
  final previousShadowSetting = debugDisableShadows;
  debugDisableShadows = false;
  try {
    await tester.runAsync(() async {
      for (final element in find.byType(Image).evaluate()) {
        await precacheImage((element.widget as Image).image, element);
      }
    });
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const Key('installed-layout-capture')),
    );
    invalidateLayoutCapturePaint(boundary);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final png = (await image.toByteData(
          format: ImageByteFormat.png,
        ))!.buffer.asUint8List();
        await File('$directory/$name.png').writeAsBytes(png, flush: true);
      } finally {
        image.dispose();
      }
    });
  } finally {
    debugDisableShadows = previousShadowSetting;
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }
}

String t(String k) => translate(k, 'en');

void main() {
  setUpAll(loadLayoutCaptureFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('installed_');
    store = await SqliteNoteStore.open(root.path);
  });
  tearDown(() async {
    await store.close();
    await root.delete(recursive: true);
  });

  test('the Fernet token matches the reference library byte for byte', () async {
    // Made with Python cryptography: Fernet(key)._encrypt_from_parts(
    // b'{"a":1}', 1794996000, bytes(16)).
    const reference =
        'gAAAAABq_XcgAAAAAAAAAAAAAAAAAAAAABlIZJJcRJI4D9Om5EpJL3ekMyMxfIsvU4Tn6M1AeO1eWTtz4Ut4yXAWQ760JzHwdQ==';
    final token = await fernetEncrypt(
      key,
      '{"a":1}',
      aes: aesCbcEncrypt,
      now: DateTime.fromMillisecondsSinceEpoch(1794996000 * 1000),
      iv: Uint8List(16),
    );
    expect(token, reference);
  });

  test(
    'unavailable secure storage signs out without blocking local notes',
    () async {
      final storage = UnavailableReadStorage();
      var requests = 0;
      final client = MockClient((_) async {
        requests++;
        return http.Response('', 500);
      });
      final auth = NativeAuthService(
        client: client,
        storage: storage,
        gatewayBaseUrl: gateway,
      );
      final account = InstalledAccount(
        auth: auth,
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );

      await account.check();

      expect(account.status, AccountStatus.signedOut);
      expect(account.signedIn, isFalse);
      expect(account.activeSession, isNull);
      expect(account.localOwnerId, isNull);
      expect(account.headers(), isNull);
      expect(requests, 0);
      expect(storage.deleteCount, 0);
      expect(auth.canWriteLocal, isTrue);

      final noteId = await LocalWorkspace(
        store: store,
        catalog: ProjectTagCatalog(),
        profile: PlatformProfile.phone,
      ).createNote();
      expect(await store.load(noteId), isNotNull);
    },
  );

  test(
    'the account is the x-uuid and the integer id only names data to move',
    () async {
      const uuid = '3f0d6a52-1c2b-4c8e-9b8a-6f1e2d3c4b5a';
      final storage = InMemorySecureSessionStorage();
      await storage.writeSession(
        const NativeSession(
          sessionId: 'sid',
          csrfToken: 'csrf',
          verifiedUserUuidId: '42',
        ),
      );
      Map<String, Object?> info = {
        'id': 42,
        'uuid_id': uuid,
        'email': 'ana@example.com',
      };
      final client = MockClient((request) async {
        expect(request.url.path, '/user/info/v1/');
        return http.Response(jsonEncode({'data': info}), 200);
      });
      final account = InstalledAccount(
        auth: NativeAuthService(
          client: client,
          storage: storage,
          gatewayBaseUrl: gateway,
        ),
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );
      final moves = <String>[];
      account.ownerRebinds
        ..add((from, to) async => moves.add('$from->$to'))
        // A failed move must not block signing in; the next check retries.
        ..add((from, to) async => throw StateError('disk full'))
        ..add((from, to) async => moves.add('again $from->$to'));

      await account.check();

      expect(account.status, AccountStatus.signedIn);
      expect(account.userUuidId, uuid);
      expect(account.localOwnerId, uuid);
      expect((await storage.readSession())?.verifiedUserUuidId, uuid);
      expect(moves, ['42->$uuid', 'again 42->$uuid']);

      // A reply without `uuid_id` never makes the integer the account.
      info = {'id': 42, 'email': 'ana@example.com'};
      await account.check();
      expect(account.status, AccountStatus.signedOut);
      expect(account.localOwnerId, isNull);
      expect(moves, hasLength(2));
    },
  );

  test(
    'a stale unavailable read cannot override a newer verified session',
    () async {
      final storage = UnavailableReadStorage(delayFirstRead: true);
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.headers['cookie'], 'sid=sid-current; csrf=csrf-current');
        return http.Response(
          '{"data":{"uuid_id":"owner-current","email":"current@test"}}',
          200,
        );
      });
      final auth = NativeAuthService(
        client: client,
        storage: storage,
        gatewayBaseUrl: gateway,
      );
      final account = InstalledAccount(
        auth: auth,
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );

      final earlierCheck = account.check();
      await storage.readStarted.future;
      final replacementWrite = auth.writeSession(
        const NativeSession(
          sessionId: 'sid-current',
          csrfToken: 'csrf-current',
        ),
      );
      final currentCheck = account.check();
      storage.releaseFirstRead.complete();

      await Future.wait([earlierCheck, replacementWrite, currentCheck]);

      expect(account.status, AccountStatus.signedIn);
      expect(account.localOwnerId, 'owner-current');
      expect(account.userUuidId, 'owner-current');
      expect((await storage.readSession())?.sessionId, 'sid-current');
      expect(
        (await storage.readSession())?.verifiedUserUuidId,
        'owner-current',
      );
      expect(requests, 1);
      expect(storage.deleteCount, 0);
    },
  );

  test(
    'verified owner survives outage, but a replacement session has no owner',
    () async {
      final g = FakeGateway();
      g.alive = true;
      await g.storage.writeSession(
        const NativeSession(sessionId: 'sid-1', csrfToken: 'csrf-1'),
      );
      await g.account.check();
      expect(g.account.signedIn, isTrue);
      expect(g.account.localOwnerId, 'user-1');

      g.offline = true;
      final restarted = InstalledAccount(
        auth: NativeAuthService(
          client: g.client,
          storage: g.storage,
          gatewayBaseUrl: gateway,
        ),
        client: g.client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );
      await restarted.check();
      expect(restarted.signedIn, isFalse);
      expect(restarted.localOwnerId, 'user-1');
      expect(
        g.calls.where((path) => path.contains('/apps/annotations/v1/')),
        isEmpty,
      );

      await restarted.logOut();
      expect(restarted.localOwnerId, isNull);
      expect(await g.storage.readSession(), isNull);

      await g.storage.writeSession(
        const NativeSession(sessionId: 'sid-2', csrfToken: 'csrf-2'),
      );
      final replacement = InstalledAccount(
        auth: NativeAuthService(
          client: g.client,
          storage: g.storage,
          gatewayBaseUrl: gateway,
        ),
        client: g.client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );
      await replacement.check();
      expect(replacement.localOwnerId, isNull);
    },
  );

  test(
    'late account A response cannot bind its owner to replacement B',
    () async {
      final storage = InMemorySecureSessionStorage();
      final responseA = Completer<http.Response>();
      final responseB = Completer<http.Response>();
      final client = MockClient((request) async {
        final cookie = request.headers['cookie'] ?? '';
        if (cookie.contains('sid-a')) return responseA.future;
        if (cookie.contains('sid-b')) return responseB.future;
        return http.Response('unauthorized', 401);
      });
      final auth = NativeAuthService(
        client: client,
        storage: storage,
        gatewayBaseUrl: gateway,
      );
      final account = InstalledAccount(
        auth: auth,
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );
      const a = NativeSession(sessionId: 'sid-a', csrfToken: 'csrf-a');
      const b = NativeSession(sessionId: 'sid-b', csrfToken: 'csrf-b');
      await auth.writeSession(a);
      final checkA = account.check();
      await Future<void>.delayed(Duration.zero);
      await auth.writeSession(b);
      final checkB = account.check();
      await Future<void>.delayed(Duration.zero);
      responseB.complete(
        http.Response('{"data":{"uuid_id":"owner-b","email":"b@test"}}', 200),
      );
      await checkB;
      responseA.complete(
        http.Response('{"data":{"uuid_id":"owner-a","email":"a@test"}}', 200),
      );
      await checkA;
      expect(account.localOwnerId, 'owner-b');
      expect(account.userUuidId, 'owner-b');
      expect((await storage.readSession())?.sessionId, 'sid-b');
      expect((await storage.readSession())?.verifiedUserUuidId, 'owner-b');
    },
  );

  test(
    'late unauthorized response and logout cannot clear replacement session',
    () async {
      final storage = InMemorySecureSessionStorage();
      final responseA = Completer<http.Response>();
      final responseB = Completer<http.Response>();
      final responseLogout = Completer<http.Response>();
      var bCalls = 0;
      final client = MockClient((request) async {
        if (request.method != 'GET') return http.Response('ok', 200);
        final cookie = request.headers['cookie'] ?? '';
        if (cookie.contains('sid-a')) return responseA.future;
        if (cookie.contains('sid-b')) {
          bCalls++;
          return bCalls == 1 ? responseB.future : responseLogout.future;
        }
        return http.Response('unauthorized', 401);
      });
      final auth = NativeAuthService(
        client: client,
        storage: storage,
        gatewayBaseUrl: gateway,
      );
      final account = InstalledAccount(
        auth: auth,
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );
      const a = NativeSession(sessionId: 'sid-a', csrfToken: 'csrf-a');
      const b = NativeSession(sessionId: 'sid-b', csrfToken: 'csrf-b');
      await auth.writeSession(a);
      final checkA = account.check();
      await Future<void>.delayed(Duration.zero);
      await auth.writeSession(b);
      final checkB = account.check();
      await Future<void>.delayed(Duration.zero);
      responseB.complete(
        http.Response('{"data":{"uuid_id":"owner-b","email":"b@test"}}', 200),
      );
      await checkB;
      responseA.complete(http.Response('unauthorized', 401));
      await checkA;
      expect(account.localOwnerId, 'owner-b');
      expect((await storage.readSession())?.sessionId, 'sid-b');

      final pending = account.check();
      await Future<void>.delayed(Duration.zero);
      await account.logOut();
      responseLogout.completeError(const SocketException('late response'));
      await pending;
      expect(account.localOwnerId, isNull);
      expect(await storage.readSession(), isNull);
    },
  );

  test(
    'secure-store write finishing late cannot replace a newer session',
    () async {
      final storage = DelayedVerifiedStorage();
      final responseA = Completer<http.Response>();
      final responseB = Completer<http.Response>();
      final client = MockClient((request) async {
        final cookie = request.headers['cookie'] ?? '';
        if (cookie.contains('sid-a')) return responseA.future;
        if (cookie.contains('sid-b')) return responseB.future;
        return http.Response('unauthorized', 401);
      });
      final auth = NativeAuthService(
        client: client,
        storage: storage,
        gatewayBaseUrl: gateway,
      );
      final account = InstalledAccount(
        auth: auth,
        client: client,
        platform: 'linux',
        open: (_) async {},
        aes: aesCbcEncrypt,
        appContextKey: key,
      );
      await auth.writeSession(
        const NativeSession(sessionId: 'sid-a', csrfToken: 'csrf-a'),
      );
      final checkA = account.check();
      await Future<void>.delayed(Duration.zero);
      responseA.complete(
        http.Response('{"data":{"uuid_id":"owner-a","email":"a@test"}}', 200),
      );
      await storage.enteredVerifiedWrite.future;

      final replace = auth.writeSession(
        const NativeSession(sessionId: 'sid-b', csrfToken: 'csrf-b'),
      );
      final checkB = account.check();
      storage.releaseVerifiedWrite.complete();
      await replace;
      await Future<void>.delayed(Duration.zero);
      responseB.complete(
        http.Response('{"data":{"uuid_id":"owner-b","email":"b@test"}}', 200),
      );
      await Future.wait([checkA, checkB]);
      expect(account.localOwnerId, 'owner-b');
      expect(storage.session?.sessionId, 'sid-b');
      expect(storage.session?.verifiedUserUuidId, 'owner-b');
    },
  );

  testWidgets('signed out: Sign in in the bar, no call without a session', (
    tester,
  ) async {
    final g = FakeGateway();
    await openApp(tester, g);
    expect(find.byKey(const Key('bar-sign-in')), findsOneWidget);
    expect(g.calls, isEmpty);
  });

  testWidgets('the browser login carries the handoff; Finish signs in', (
    tester,
  ) async {
    final g = FakeGateway();
    await openApp(tester, g, at: '/v1/sign-in');
    await tester.tap(find.byKey(const Key('sign-in-start')));
    await settle(tester);
    expect(g.opened, hasLength(1));
    final uri = g.opened.single;
    expect(uri.origin, 'https://auth.test');
    expect(uri.path, '/login');
    final context = openToken(uri.queryParameters['app_context']!);
    final handoff = g.account.auth.pendingHandoff!;
    expect(context['handoff_id'], handoff.handoffId);
    expect(context['challenge'], handoff.challengeBase64Url);
    expect(context['platform'], 'linux');
    expect(context.containsKey('secret'), isFalse, reason: 'never sent');
    // The match code the browser shows too.
    expect(find.text(handoff.matchCode), findsOneWidget);

    // Finish before the browser step: the FINAL message, still waiting.
    await tester.tap(find.byKey(const Key('sign-in-finish')));
    await settle(tester);
    expect(find.byKey(const Key('sign-in-message')), findsOneWidget);
    expect(find.text(handoff.matchCode), findsOneWidget);

    g.browserDone = true;
    await tester.tap(find.byKey(const Key('sign-in-finish')));
    await settle(tester);
    expect(find.byKey(const Key('sign-in-done')), findsOneWidget);
    expect(find.text('ana@example.com'), findsOneWidget);
    expect(find.text('Logged in from Bangkok, Thailand'), findsOneWidget);
    expect(find.byKey(const Key('account-avatar')), findsOneWidget);
    expect(find.byKey(const Key('bar-sign-in')), findsNothing);
    // Finish is a click, never a poll.
    expect(g.calls.where((c) => c.contains('exchange')), hasLength(2));
  });

  testWidgets('desktop sign-in centers in the writer viewport', (tester) async {
    final g = FakeGateway();
    await openApp(tester, g, at: '/v1/sign-in');
    final form = find.byWidgetPredicate(
      (widget) =>
          widget is ConstrainedBox && widget.constraints.maxWidth == 520,
    );
    final viewport = find.byType(SingleChildScrollView).first;
    expect(form, findsOneWidget);
    await captureLayoutIfRequested(tester, 'sign-in-desktop');
    expect(
      tester.getCenter(form).dy,
      closeTo(tester.getCenter(viewport).dy, 4),
    );
  });

  testWidgets('tablet sign-in centers in the writer viewport', (tester) async {
    final g = FakeGateway();
    await openApp(tester, g, at: '/v1/sign-in', width: 834, height: 1112);
    final form = find.byWidgetPredicate(
      (widget) =>
          widget is ConstrainedBox && widget.constraints.maxWidth == 520,
    );
    final viewport = find.byType(SingleChildScrollView).first;
    expect(form, findsOneWidget);
    await captureLayoutIfRequested(tester, 'sign-in-tablet');
    expect(
      tester.getCenter(form).dy,
      closeTo(tester.getCenter(viewport).dy, 4),
    );
  });

  testWidgets('phone sign-in keeps its prior top aligned placement', (
    tester,
  ) async {
    final g = FakeGateway();
    await openApp(
      tester,
      g,
      at: '/v1/sign-in',
      profile: PlatformProfile.phone,
      width: 390,
      height: 844,
    );
    final form = find.byWidgetPredicate(
      (widget) =>
          widget is ConstrainedBox && widget.constraints.maxWidth == 520,
    );
    final viewport = tester.getRect(find.byType(SingleChildScrollView).first);
    expect(form, findsOneWidget);
    expect(tester.getRect(form).top, closeTo(viewport.top, 4));
  });

  testWidgets('short full writer sign-in remains scrollable', (tester) async {
    final g = FakeGateway();
    await openApp(tester, g, at: '/v1/sign-in', width: 390, height: 240);
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(scroll.maxScrollExtent, greaterThan(0));
    await tester.ensureVisible(find.byKey(const Key('sign-in-start')));
    expect(
      tester
          .getRect(find.byKey(const Key('sign-in-start')))
          .overlaps(Offset.zero & tester.view.physicalSize),
      isTrue,
    );
  });

  testWidgets('a stored but dead session signs out once', (tester) async {
    final g = FakeGateway();
    await g.storage.writeSession(
      const NativeSession(
        sessionId: 'old',
        csrfToken: 'old',
        verifiedUserUuidId: 'stale-owner',
      ),
    );
    await openApp(tester, g);
    expect(find.byKey(const Key('bar-sign-in')), findsOneWidget);
    expect(await g.storage.readSession(), isNull);
    expect(g.account.localOwnerId, isNull);
    expect(g.calls, ['GET /user/info/v1/']);
    expect(g.opened, isEmpty);
  });

  testWidgets('a live session shows the avatar; Log out keeps notes', (
    tester,
  ) async {
    final g = FakeGateway()..alive = true;
    await g.storage.writeSession(
      const NativeSession(sessionId: 'sid-1', csrfToken: 'csrf-1'),
    );
    final id = await LocalWorkspace(
      store: store,
      catalog: ProjectTagCatalog(),
      profile: PlatformProfile.fullWriter,
    ).createNote();
    await openApp(tester, g);
    expect(find.byKey(const Key('account-avatar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('account-avatar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-log-out')));
    await settle(tester);
    expect(g.alive, isFalse, reason: 'the gateway accepted the log-out');
    expect(find.byKey(const Key('bar-sign-in')), findsOneWidget);
    expect(await tester.runAsync(() => store.load(id)), isNotNull);
  });

  test('handoff platform names', () {
    expect(handoffPlatform(TargetPlatform.macOS, fullWriter: true), 'macos');
    expect(handoffPlatform(TargetPlatform.iOS, fullWriter: true), 'ipados');
    expect(handoffPlatform(TargetPlatform.iOS, fullWriter: false), 'ios');
    expect(
      handoffPlatform(TargetPlatform.android, fullWriter: false),
      'android',
    );
    expect(t('finishLogin'), 'Finish');
  });

  testWidgets('without a key the login says it cannot start', (tester) async {
    final g = FakeGateway();
    final account = InstalledAccount(
      auth: g.account.auth,
      client: g.client,
      platform: 'linux',
      open: (uri) async => g.opened.add(uri),
      aes: aesCbcEncrypt,
    );
    await tester.runAsync(account.startLogin);
    expect(account.notice?.kind, LoginNoticeKind.unavailable);
    expect(account.matchCode, isNull);
    expect(g.opened, isEmpty);
  });

  testWidgets('the login messages follow the interface language (TH)', (
    tester,
  ) async {
    String th(String key) => translate(key, 'th');
    final g = FakeGateway();
    await openApp(tester, g, at: '/v1/sign-in', locale: 'th');
    await tester.tap(find.byKey(const Key('sign-in-start')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('sign-in-finish')));
    await settle(tester);
    expect(find.text(th('loginNotFinished')), findsOneWidget);
    expect(find.textContaining('The login is not finished'), findsNothing);
    g.browserDone = true;
    await tester.tap(find.byKey(const Key('sign-in-finish')));
    await settle(tester);
    // The place comes from the FINAL record as it is.
    expect(
      find.text('${th('loginSuccessFrom')} Bangkok, Thailand'),
      findsOneWidget,
    );
    expect(find.textContaining('Logged in'), findsNothing);
  });

  test('every login status has its own text in each language', () {
    for (final lang in ['en', 'pt-BR', 'th']) {
      final seen = <String>{};
      for (final key in [
        'loginUnavailable',
        'loginSuccess',
        'loginNotFinished',
        'loginExpired',
        'loginUsed',
        'loginCancelled',
        'loginRefused',
        'loginInvalid',
        'loginDisabled',
        'loginFailed',
      ]) {
        final text = translate(key, lang);
        expect(text, isNot(key), reason: '$lang $key missing');
        if (lang != 'en') {
          expect(text, isNot(translate(key, 'en')), reason: '$lang $key');
        }
        expect(seen.add(text), isTrue, reason: '$lang $key repeats');
      }
    }
    // Every FINAL status maps to a notice kind.
    for (final status in FinishLoginStatus.values) {
      expect(
        LoginNotice.fromResult(
          FinishLoginResult(status: status, message: ''),
        ).kind.name,
        isNotEmpty,
      );
    }
  });
}
