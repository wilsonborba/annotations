import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:annotations_shared/app.dart';
import 'package:annotations_shared/core/strings.dart';
import 'package:annotations_shared/dal/remote/fernet_token.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/my_notes_service.dart';
import 'package:annotations_shared/presentation/frontend/components/controls.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design_goldens_test.dart' show loadAppFonts;
import 'fixtures.dart';

/// annotations#38 stage 1: the browser account, signed-in state everywhere
/// (Cortex #75, #21, #76 lessons).

const gateway = 'https://gateway.test';
const apiBase = '$gateway/apps/annotations/v1';
const key = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=';

/// A fake gateway that answers like api_for_apps: the session lives in the
/// server; `/user/info/v1/` answers 403 without it; log-out needs the CSRF
/// header equal to the csrf cookie; the exchange needs the token field and
/// the registered app.
class FakeGateway {
  FakeGateway({this.alive = false, this.notes = const [], this.notesStatus});

  bool alive;
  List<Map<String, Object?>> notes;

  /// Forces the status of `/notes`, such as 404 like today's gateway.
  int? notesStatus;

  /// annotations#86: the notes as `GET /notes/{id}` answers them, the
  /// account files, and the list page size (null: one page).
  Map<String, Map<String, Object?>> details = {};
  Map<String, ({String name, String type, List<int> bytes})> files = {};
  List<Map<String, Object?>> projects = [];
  int? pageSize;
  int nextId = 100;
  int? conflictNextPutRevision;
  final List<Map<String, dynamic>> recordedNoteCreates = [];
  final List<Map<String, dynamic>> recordedNotePuts = [];
  final List<Map<String, dynamic>> recordedNotePatches = [];
  final List<String> recordedIfMatches = [];

  /// Forces the status of `GET /notes/{id}`.
  int? detailStatus;
  String uuid = 'user-ana';
  final cookies = <String, String>{};
  final calls = <String>[];
  final opened = <Uri>[];
  final addresses = <String>[];
  Completer<void>? holdInfo;
  Completer<void>? holdNextExchange;
  Completer<http.Response>? holdNextInfoResponse;
  Completer<http.Response>? holdNextNotesResponse;
  bool delayCsrfOnExchange = false;
  String email = 'ana@example.com';

  Future<http.Response> handle(http.Request r) async {
    calls.add('${r.method} ${r.url.path}');
    switch ((r.method, r.url.path)) {
      case ('GET', '/user/info/v1/'):
        final heldResponse = holdNextInfoResponse;
        holdNextInfoResponse = null;
        if (heldResponse != null) return heldResponse.future;
        await holdInfo?.future;
        return alive
            ? json({
                'data': {
                  'email': email,
                  'uuid_id': uuid,
                  'first_name': email.startsWith('bea') ? 'Bea' : 'Ana',
                  'last_name': 'Lima',
                },
              })
            : json({'detail': 'Missing Authentications Parameters...'}, 403);
      case ('POST', '/apps/api/v1/exchange'):
        final body = jsonDecode(r.body) as Map;
        if (body['auth_exchange_token'] != 'good' ||
            body['app_id'] != 'annotations') {
          return json({'message': 'Invalid exchange token'}, 400);
        }
        await holdNextExchange?.future;
        alive = true;
        if (!delayCsrfOnExchange) {
          cookies['csrf'] = 'csrf-1';
        }
        return json({'message': 'Success'});
      case ('POST', '/user/sync/v1/log-out'):
        if (!alive || r.headers['X-CSRF-Token'] != cookies['csrf']) {
          return json({'detail': 'Missing Authentications Parameters...'}, 403);
        }
        alive = false;
        return json({'message': 'Logged out successfully.'});
      case ('GET', '/apps/annotations/v1/notes'):
        if (notesStatus != null) return json({'detail': 'x'}, notesStatus!);
        // The gateway session route: no session, 401 (api_for_apps e3bc705).
        if (!alive) return json({'detail': 'Authentication required'}, 401);
        final start = int.parse(r.url.queryParameters['cursor'] ?? '0');
        final end = pageSize == null
            ? notes.length
            : (start + pageSize!).clamp(0, notes.length);
        final response = json({
          'items': notes.sublist(start, end),
          'next_cursor': end < notes.length ? '$end' : null,
          'sync_cursor': '1',
        });
        final heldResponse = holdNextNotesResponse;
        holdNextNotesResponse = null;
        return heldResponse == null
            ? response
            : heldResponse.future.then((result) {
                calls.add('NOTES_RESPONSE_RELEASED');
                return result;
              });
      case ('POST', '/apps/annotations/v1/notes'):
        if (!alive) return json({'detail': 'Authentication required'}, 401);
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        recordedNoteCreates.add(body);
        final newId = 'srv-${++nextId}';
        final reps = (body['representations'] as Map?) ?? const {};
        final repList = <Map<String, Object?>>[];
        final now = 1796500000;
        for (final entry in reps.entries) {
          final repVal = Map<String, Object?>.from(entry.value as Map);
          repList.add({
            'representation': entry.key,
            'revision_id': 'rev-${entry.key}-1',
            'schema_version': repVal['schema_version'] ?? 1,
            'document': repVal['document'],
          });
        }
        final meta = Map<String, Object?>.from(
          (body['metadata'] as Map?) ?? const {},
        );
        final projIds = [
          for (final p in (body['project_ids'] as List?) ?? const []) '$p',
        ];
        final createdDetail = <String, Object?>{
          'note_id': newId,
          'client_note_id': body['client_note_id'],
          'main_representation': body['main_representation'] ?? 'original',
          'revision': 1,
          'title': meta['title'] ?? '',
          'tags': meta['tags'] ?? const <String>[],
          'project_ids': projIds,
          'created_at': now,
          'updated_at': now,
          'published': false,
          if (body['provenance'] != null) 'provenance': body['provenance'],
          'representations': repList,
        };
        notes = [createdDetail, ...notes];
        details[newId] = createdDetail;
        return json(createdDetail, 201);
      case ('GET', '/apps/annotations/v1/projects'):
        if (!alive) return json({'detail': 'Authentication required'}, 401);
        return json({'items': projects});
      case ('POST', '/apps/annotations/v1/projects'):
        if (!alive) return json({'detail': 'Authentication required'}, 401);
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        final name = '${body['name'] ?? ''}'.trim();
        final pid = '${body['project_id'] ?? 'proj-${++nextId}'}';
        final created = {
          'project_id': pid,
          'name': name,
          'revision': 1,
          'created_at': 1796500000,
          'updated_at': 1796500000,
        };
        projects = [...projects, created];
        return json(created, 201);
      case ('POST', '/apps/annotations/v1/files'):
        if (!alive) return json({'detail': 'Authentication required'}, 401);
        final body = jsonDecode(r.body) as Map<String, dynamic>;
        final purpose = body['purpose'];
        if (purpose != 'attachment' &&
            purpose != 'transcription' &&
            purpose != 'content_job') {
          return json({
            'error': {
              'code': 'invalid_purpose',
              'message':
                  'purpose must be attachment, transcription or content_job',
            },
          }, 422);
        }
        final filename = body['filename'];
        if (filename is! String || filename.trim().isEmpty) {
          return json({
            'error': {
              'code': 'invalid_filename',
              'message': 'filename required',
            },
          }, 422);
        }
        final fid = 'file-${++nextId}';
        final contentType =
            '${body['content_type'] ?? 'application/octet-stream'}';
        files[fid] = (name: filename, type: contentType, bytes: const []);
        return json({
          'file_id': fid,
          'content_type': contentType,
          'status': 'pending',
        }, 201);
    }
    final p = r.url.pathSegments;
    if (p.length >= 5 && p.take(3).join('/') == 'apps/annotations/v1') {
      if (!alive) return json({'detail': 'Authentication required'}, 401);
      if (p[3] == 'projects') {
        final projectId = p[4];
        if (p.length == 5 && r.method == 'PATCH') {
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          final idx = projects.indexWhere((e) => e['project_id'] == projectId);
          if (idx < 0) return json({'error': 'not_found'}, 404);
          final updated = {
            ...projects[idx],
            'name': body['name'] ?? projects[idx]['name'],
            'revision': ((projects[idx]['revision'] as num?)?.toInt() ?? 1) + 1,
          };
          projects = [...projects]..[idx] = updated;
          return json(updated);
        }
        if (p.length == 5 && r.method == 'DELETE') {
          projects = projects
              .where((e) => e['project_id'] != projectId)
              .toList();
          return http.Response('', 204);
        }
        if (p.length == 7 && p[5] == 'notes') {
          final noteId = p[6];
          final idx = notes.indexWhere((e) => e['note_id'] == noteId);
          if (idx >= 0) {
            final currentProj = [
              for (final x in (notes[idx]['project_ids'] as List?) ?? const [])
                '$x',
            ];
            final nextProj = r.method == 'PUT'
                ? (<String>{...currentProj, projectId}.toList())
                : currentProj.where((x) => x != projectId).toList();
            notes = [...notes]
              ..[idx] = {...notes[idx], 'project_ids': nextProj};
            if (details[noteId] != null) {
              details[noteId] = {...details[noteId]!, 'project_ids': nextProj};
            }
          }
          return http.Response('', 204);
        }
      }
      if (p[3] == 'notes' && p.length == 5) {
        final noteId = p[4];
        if (r.method == 'GET') {
          if (detailStatus != null) return json({'detail': 'x'}, detailStatus!);
          final detail = details[noteId];
          return detail == null
              ? json({'error': 'not_found'}, 404)
              : json(detail);
        }
        final existing = details[noteId];
        if (existing == null) return json({'error': 'not_found'}, 404);
        final ifMatch = r.headers['if-match'];
        if (ifMatch != null) recordedIfMatches.add(ifMatch);
        final conflictRev = conflictNextPutRevision;
        if (conflictRev != null && r.method == 'PUT') {
          conflictNextPutRevision = null;
          details[noteId] = {...existing, 'revision': conflictRev};
          return json({
            'error': {
              'code': 'conflict',
              'message': 'Revision conflict',
              'details': {'server_revision': conflictRev},
            },
          }, 409);
        }
        final curRev = (existing['revision'] as num?)?.toInt() ?? 1;
        if (ifMatch != null && ifMatch != '"$curRev"') {
          return json({
            'error': {
              'code': 'conflict',
              'message': 'Revision conflict',
              'details': {'server_revision': curRev},
            },
          }, 409);
        }
        if (r.method == 'PUT') {
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          recordedNotePuts.add(body);
          final nextRev = curRev + 1;
          final rep = '${body['representation'] ?? 'original'}';
          final oldReps = [
            for (final item
                in (existing['representations'] as List?) ?? const [])
              if (item is Map && item['representation'] != rep)
                Map<String, Object?>.from(item),
          ];
          oldReps.add({
            'representation': rep,
            'revision_id': 'rev-$rep-$nextRev',
            'schema_version': body['schema_version'] ?? 1,
            'document': body['document'],
          });
          final meta = body['metadata'] as Map?;
          final updated = {
            ...existing,
            'revision': nextRev,
            'updated_at': 1796500100,
            if (meta != null && meta.containsKey('title'))
              'title':
                  (meta['title'] is String &&
                      (meta['title'] as String).trim().isNotEmpty)
                  ? (meta['title'] as String).trim()
                  : null,
            if (body['provenance'] != null) 'provenance': body['provenance'],
            'representations': oldReps,
          };
          details[noteId] = updated;
          final listIdx = notes.indexWhere((n) => n['note_id'] == noteId);
          if (listIdx >= 0) notes = [...notes]..[listIdx] = updated;
          return json(updated);
        }
        if (r.method == 'PATCH') {
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          recordedNotePatches.add(body);
          final nextRev = curRev + 1;
          final meta = (body['metadata'] as Map?) ?? const {};
          final updated = {
            ...existing,
            'revision': nextRev,
            if (meta.containsKey('title')) 'title': meta['title'],
            if (meta.containsKey('tags')) 'tags': meta['tags'],
            if (body['provenance'] != null) 'provenance': body['provenance'],
          };
          details[noteId] = updated;
          final listIdx = notes.indexWhere((n) => n['note_id'] == noteId);
          if (listIdx >= 0) notes = [...notes]..[listIdx] = updated;
          return json(updated);
        }
        if (r.method == 'DELETE') {
          details.remove(noteId);
          notes = notes.where((n) => n['note_id'] != noteId).toList();
          return http.Response('', 204);
        }
      }
      if (p[3] == 'notes' && p.length == 6 && p[5] == 'publication') {
        final noteId = p[4];
        final existing = details[noteId];
        if (r.method == 'GET') {
          final pub = existing?['published'] == true;
          return json({'published': pub, 'revision': pub ? 1 : 0});
        }
        if (r.method == 'PUT') {
          if (existing != null) {
            details[noteId] = {...existing, 'published': true};
          }
          final idx = notes.indexWhere((n) => n['note_id'] == noteId);
          if (idx >= 0) {
            notes = [...notes]..[idx] = {...notes[idx], 'published': true};
          }
          return json({'published': true, 'revision': 1});
        }
        if (r.method == 'DELETE') {
          if (existing != null) {
            details[noteId] = {...existing, 'published': false};
          }
          final idx = notes.indexWhere((n) => n['note_id'] == noteId);
          if (idx >= 0) {
            notes = [...notes]..[idx] = {...notes[idx], 'published': false};
          }
          return http.Response('', 204);
        }
      }
      if (p[3] == 'files') {
        final fid = p[4];
        if (r.method == 'PUT' && p.length == 6 && p[5] == 'content') {
          final prev = files[fid];
          files[fid] = (
            name: prev?.name ?? fid,
            type: prev?.type ?? 'application/octet-stream',
            bytes: r.bodyBytes,
          );
          return json({'file_id': fid, 'status': 'ready'});
        }
        final file = files[fid];
        if (file == null) return json({'error': 'not_found'}, 404);
        if (r.method == 'GET' && p.length == 6 && p[5] == 'content') {
          return http.Response.bytes(
            file.bytes,
            200,
            headers: {'content-type': file.type},
          );
        }
        return json({
          'file_id': fid,
          'filename': file.name,
          'content_type': file.type,
          'size': file.bytes.length,
        });
      }
    }
    return json({'detail': 'Not Found'}, 404);
  }

  static http.Response json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  late final client = MockClient(handle);

  late final account = AccountService(
    client: client,
    gateway: gateway,
    appContextKey: key,
    authBase: 'https://auth.test',
    platform: SessionPlatform(
      readCookie: (name) => cookies[name],
      deleteCookie: cookies.remove,
      origin: () => 'https://annotations.test',
      open: (uri) async => opened.add(uri),
      aes: fakeAes,
    ),
  );
  final syncTracker = CloudSyncTracker();
  late final myNotes = MyNotesService(
    client: client,
    apiBase: apiBase,
    csrfProvider: () => cookies['csrf'],
    syncTracker: syncTracker,
  );

  int count(String call) => calls.where((c) => c == call).length;
}

/// A stand-in cipher for the VM (the browser uses Web Crypto): it keeps the
/// data readable, so the test can open the token.
Future<Uint8List> fakeAes(Uint8List key, Uint8List iv, Uint8List data) async =>
    Uint8List.fromList([for (var i = 0; i < data.length; i++) data[i] ^ 0x5A]);

FakeGateway signedIn() => FakeGateway(alive: true)..cookies['csrf'] = 'csrf-1';

Future<void> openApp(
  WidgetTester tester,
  FakeGateway g,
  String location, {
  double width = 1300,
  bool settle = true,
  Map<String, Object> prefs = const {},
}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  SharedPreferences.setMockInitialValues(prefs);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AnnotationsApp(
      // A new app each time: a reused state would keep the old account.
      key: UniqueKey(),
      trackingEnabled: false,
      initialLocation: location,
      service: fixtureService(),
      account: g.account,
      myNotes: g.myNotes,
    ),
  );
  if (settle) await tester.pumpAndSettle();
}

String location(WidgetTester tester) => GoRouter.of(
  tester.element(find.byType(Navigator).last),
).state.uri.toString();

const landing = [
  '/v1/home',
  '/v1/home/features',
  '/v1/home/how-it-works',
  '/v1/home/engineering',
  '/v1/home/download',
];

final signInText = translate('signIn', 'en');

void main() {
  setUpAll(loadAppFonts);

  group('Signed out', () {
    testWidgets('every page shows Sign in after probing identity once', (
      tester,
    ) async {
      for (final width in [1300.0, 390.0]) {
        for (final page in [...landing, '/v1/menu', '/v1/instant']) {
          final g = FakeGateway();
          await openApp(tester, g, page, width: width);
          if (width >= 1024) {
            expect(
              find.byKey(const Key('bar-sign-in')),
              findsOneWidget,
              reason: '$page $width',
            );
          } else {
            expect(find.byKey(const Key('bar-sign-in')), findsNothing);
            expect(find.byKey(const Key('tabs-menu')), findsOneWidget);
            await tester.tap(find.byKey(const Key('tabs-menu')));
            await tester.pumpAndSettle();
            expect(find.byKey(const Key('menu-sign-in')), findsOneWidget);
          }
          expect(find.byKey(const Key('account-avatar')), findsNothing);
          // Even without a csrf cookie, check() probes /user/info/v1/ once.
          expect(g.calls, ['GET /user/info/v1/'], reason: page);
        }
      }
    });

    testWidgets('Sign in opens auth_apps with a Fernet app context', (
      tester,
    ) async {
      final g = FakeGateway();
      await openApp(tester, g, '/v1/home/features');
      await tester.tap(find.byKey(const Key('bar-sign-in')));
      await tester.pumpAndSettle();
      expect(g.opened, hasLength(1));
      final uri = g.opened.single;
      expect(uri.origin, 'https://auth.test');
      expect(uri.path, '/login');
      final token = base64Url.decode(uri.queryParameters['app_context']!);
      // Fernet: version, time, IV, cipher text, HMAC-SHA256 of the rest.
      expect(token.first, 0x80);
      final raw = base64Url.decode(key);
      final mac = Hmac(
        sha256,
        raw.sublist(0, 16),
      ).convert(token.sublist(0, token.length - 32)).bytes;
      expect(token.sublist(token.length - 32), mac);
      final cipher = token.sublist(25, token.length - 32);
      final context =
          jsonDecode(utf8.decode([for (final b in cipher) b ^ 0x5A])) as Map;
      expect(context['name'], 'Annotations');
      expect(context['url_app'], 'https://annotations.test');
      // The page to come back to is kept for after the login.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('annotations.after_login'), '/v1/home/features');
    });

    testWidgets('the hero offers Sign in', (tester) async {
      final g = FakeGateway();
      await openApp(tester, g, '/v1/home');
      expect(find.byKey(const Key('overview-sign-in')), findsOneWidget);
      expect(find.byKey(const Key('overview-my-notes')), findsNothing);
    });
  });

  group('Signed in', () {
    testWidgets('every page shows the avatar and no Sign in anywhere', (
      tester,
    ) async {
      for (final width in [1300.0, 390.0]) {
        for (final page in [...landing, '/v1/menu', '/v1/instant']) {
          final g = signedIn();
          await openApp(tester, g, page, width: width);
          if (width >= 1024) {
            expect(
              find.byKey(const Key('account-avatar')),
              findsOneWidget,
              reason: '$page $width',
            );
          } else {
            expect(
              find.byKey(const Key('account-avatar')),
              findsNothing,
              reason: '$page $width',
            );
            await tester.tap(find.byKey(const Key('tabs-menu')));
            await tester.pumpAndSettle();
            expect(find.byKey(const Key('menu-log-out')), findsOneWidget);
          }
          // No Sign in action anywhere (How it works may name the step).
          expect(
            find.ancestor(
              of: find.text(signInText),
              matching: find.byWidgetPredicate(
                (w) => w is AppButton || w is MenuItemButton,
              ),
            ),
            findsNothing,
            reason: '$page $width',
          );
          for (final key in ['bar-sign-in', 'overview-sign-in']) {
            expect(find.byKey(Key(key)), findsNothing, reason: '$page $key');
          }
          expect(g.count('GET /user/info/v1/'), 1);
        }
      }
    });

    testWidgets('the menu has the email, My notes and Log out', (tester) async {
      final g = signedIn();
      await openApp(tester, g, '/v1/home');
      await tester.tap(find.byKey(const Key('account-avatar')));
      await tester.pumpAndSettle();
      expect(find.text('ana@example.com'), findsOneWidget);
      expect(find.text('Ana Lima'), findsOneWidget);
      await tester.tap(find.byKey(const Key('account-my-notes')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/notes');
      expect(g.opened, isEmpty);
    });

    testWidgets('the hero action opens My notes, never a login', (
      tester,
    ) async {
      final g = signedIn();
      await openApp(tester, g, '/v1/home');
      expect(find.byKey(const Key('overview-sign-in')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('overview-my-notes')),
          matching: find.text(translate('myNotes', 'en')),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('overview-my-notes')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/notes');
      expect(g.opened, isEmpty);
    });

    testWidgets('while the check runs neither state shows', (tester) async {
      final g = signedIn()..holdInfo = Completer();
      await openApp(tester, g, '/v1/home', settle: false);
      await tester.pump();
      expect(find.byKey(const Key('account-checking')), findsOneWidget);
      expect(find.byKey(const Key('bar-sign-in')), findsNothing);
      expect(find.byKey(const Key('overview-sign-in')), findsNothing);
      g.holdInfo!.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('account-avatar')), findsOneWidget);
    });

    testWidgets('Log out ends the session with the CSRF header', (
      tester,
    ) async {
      final g = signedIn();
      await openApp(tester, g, '/v1/notes');
      await tester.tap(
        find.byKey(const Key('my-notes-sidebar-account-trigger')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sidebar-log-out')));
      await tester.pumpAndSettle();
      expect(g.count('POST /user/sync/v1/log-out'), 1);
      expect(g.alive, isFalse, reason: 'the gateway accepted the log-out');
      expect(g.cookies, isEmpty);
      expect(find.byKey(const Key('bar-sign-in')), findsOneWidget);
      // A private page has nothing to show signed out.
      expect(location(tester), '/v1/home');
      // Public reading keeps working via top bar Notes.
      await tester.tap(find.byKey(const Key('bar-notes')));
      await tester.pumpAndSettle();
      expect(location(tester), '/v1/menu');
    });

    test(
      'a late successful identity response cannot undo browser logout',
      () async {
        final g = signedIn();
        final delayed = Completer<http.Response>();
        g.holdNextInfoResponse = delayed;

        final checking = g.account.check();
        await Future<void>.delayed(Duration.zero);
        await g.account.logOut();
        expect(g.cookies, isEmpty);
        expect(g.account.signedIn, isFalse);

        delayed.complete(
          FakeGateway.json({
            'data': {
              'email': 'ana@example.com',
              'first_name': 'Ana',
              'last_name': 'Lima',
            },
          }),
        );
        await checking;

        expect(g.account.signedIn, isFalse);
        expect(g.account.email, isEmpty);
        expect(g.cookies, isEmpty);
      },
    );

    test('a replaced CSRF session starts a fresh identity check', () async {
      final g = signedIn();
      final oldSession = g.account.captureSessionGuard();
      final delayed = Completer<http.Response>();
      g.holdNextInfoResponse = delayed;
      final checkA = g.account.check();
      await Future<void>.delayed(Duration.zero);

      g.cookies['csrf'] = 'csrf-b';
      g.email = 'bea@example.com';
      final delayedB = Completer<http.Response>();
      g.holdNextInfoResponse = delayedB;
      final checkB = g.account.check();
      await Future<void>.delayed(Duration.zero);

      delayed.complete(FakeGateway.json({'detail': 'old A session'}, 403));
      await checkA;
      expect(g.account.status, AccountStatus.checking);
      expect(identical(g.account.check(), checkB), isTrue);
      expect(g.count('GET /user/info/v1/'), 2);

      delayedB.complete(
        FakeGateway.json({
          'data': {
            'email': 'bea@example.com',
            'first_name': 'Bea',
            'last_name': 'Lima',
          },
        }),
      );
      await checkB;
      expect(g.account.signedIn, isTrue);
      expect(g.account.email, 'bea@example.com');
      expect(g.cookies['csrf'], 'csrf-b');
      g.account.expireIfCurrent(oldSession);
      expect(g.account.signedIn, isTrue, reason: 'a stale private refusal');
    });

    test(
      'a new cookie is not current until its identity is verified',
      () async {
        final g = signedIn();
        await g.account.check();
        expect(g.account.signedIn, isTrue);
        expect(
          g.account.isCurrentSession(g.account.captureSessionGuard()),
          isTrue,
        );

        g.cookies['csrf'] = 'csrf-b';
        final unverified = g.account.captureSessionGuard();
        expect(
          g.account.isCurrentSession(unverified),
          isFalse,
          reason: 'signed-in identity A must remain bound to its verified CSRF',
        );

        await g.account.check();
        expect(g.account.signedIn, isTrue);
        expect(
          g.account.isCurrentSession(g.account.captureSessionGuard()),
          isTrue,
        );
      },
    );

    test(
      'logout waits for a pending exchange and revokes its new session',
      () async {
        final g = FakeGateway();
        final exchangeGate = Completer<void>();
        g.holdNextExchange = exchangeGate;

        final exchanging = g.account.exchange('good');
        await Future<void>.delayed(Duration.zero);
        final loggingOut = g.account.logOut();
        expect(g.account.signedIn, isFalse);

        exchangeGate.complete();
        expect(await exchanging, isFalse);
        await loggingOut;

        expect(g.count('POST /user/sync/v1/log-out'), 1);
        expect(g.alive, isFalse);
        expect(g.cookies, isEmpty);
        expect(g.account.signedIn, isFalse);
      },
    );

    test('the state is never a stored flag', () async {
      SharedPreferences.setMockInitialValues({});
      final g = signedIn();
      await g.account.check();
      expect(g.account.signedIn, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), isEmpty);
      // Same cookie, but the server ended the session: signed out.
      g.alive = false;
      await g.account.check();
      expect(g.account.signedIn, isFalse);
    });
  });

  group('Dead session', () {
    testWidgets('a refused check signs out once: no loop, no login', (
      tester,
    ) async {
      for (final page in [...landing, '/v1/notes']) {
        final g = FakeGateway()..cookies['csrf'] = 'old';
        await openApp(tester, g, page);
        expect(
          find.byKey(
            Key(page == '/v1/notes' ? 'my-notes-sign-in' : 'bar-sign-in'),
          ),
          findsOneWidget,
        );
        expect(g.cookies, isEmpty, reason: 'the dead cookie goes');
        expect(g.count('GET /user/info/v1/'), 1, reason: page);
        expect(g.opened, isEmpty, reason: 'no automatic login');
        expect(find.byKey(const Key('my-notes-error')), findsNothing);
      }
    });

    testWidgets('a session that dies on My notes signs out once', (
      tester,
    ) async {
      final g = signedIn();
      await openApp(tester, g, '/v1/home');
      g.alive = false;
      await tester.tap(find.byKey(const Key('overview-my-notes')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-notes-signed-out')), findsOneWidget);
      expect(find.byKey(const Key('my-notes-sign-in')), findsOneWidget);
      expect(g.count('GET /apps/annotations/v1/notes'), 1);
      expect(g.opened, isEmpty);
    });
  });

  group('Return from auth_apps', () {
    testWidgets('the token is redeemed once and the kept page opens', (
      tester,
    ) async {
      final g = FakeGateway();
      await openApp(
        tester,
        g,
        '/sync?auth_exchange_token=good',
        prefs: {'annotations.after_login': '/v1/home/download'},
      );
      expect(g.calls, ['POST /apps/api/v1/exchange', 'GET /user/info/v1/']);
      expect(location(tester), '/v1/home/download');
      expect(find.byKey(const Key('account-avatar')), findsOneWidget);
    });

    testWidgets('a bad token shows the error with Retry', (tester) async {
      final g = FakeGateway();
      await openApp(tester, g, '/sync?auth_exchange_token=bad');
      expect(find.byKey(const Key('sync-failed')), findsOneWidget);
      expect(g.calls, ['POST /apps/api/v1/exchange']);
      await tester.tap(find.byKey(const Key('sync-retry')));
      await tester.pumpAndSettle();
      expect(g.opened, hasLength(1));
    });

    test(
      'exchange succeeds when csrf cookie arrives after check completes',
      () async {
        final g = FakeGateway()..delayCsrfOnExchange = true;
        Timer(const Duration(milliseconds: 80), () {
          g.cookies['csrf'] = 'csrf-delayed';
        });

        final ok = await g.account.exchange('good');

        expect(ok, isTrue);
        expect(g.account.signedIn, isTrue);
        expect(g.account.currentCsrf, 'csrf-delayed');
        expect(
          g.account.isCurrentSession(g.account.captureSessionGuard()),
          isTrue,
        );
        expect(g.calls, ['POST /apps/api/v1/exchange', 'GET /user/info/v1/']);
      },
    );

    test(
      'exchange succeeds when csrf cookie appears mid-check',
      () async {
        final g = FakeGateway()..delayCsrfOnExchange = true;
        final infoGate = Completer<http.Response>();
        g.holdNextInfoResponse = infoGate;

        final exchanging = g.account.exchange('good');
        await Future<void>.delayed(Duration.zero);
        // Cookie becomes visible while the first /user/info/v1/ is in flight.
        g.cookies['csrf'] = 'csrf-mid';
        infoGate.complete(
          FakeGateway.json({
            'data': {
              'email': 'ana@example.com',
              'uuid_id': 'user-ana',
              'first_name': 'Ana',
              'last_name': 'Lima',
            },
          }),
        );

        expect(await exchanging, isTrue);
        expect(g.account.signedIn, isTrue);
        expect(g.account.currentCsrf, 'csrf-mid');
        expect(
          g.account.isCurrentSession(g.account.captureSessionGuard()),
          isTrue,
        );
      },
    );

    test(
      'exchange succeeds with verified session even if csrf cookie stays hidden',
      () async {
        final g = FakeGateway()..delayCsrfOnExchange = true;

        final ok = await g.account.exchange('good');

        expect(ok, isTrue);
        expect(g.account.signedIn, isTrue);
        expect(g.account.email, 'ana@example.com');
        expect(g.account.currentCsrf, isNull);
        expect(g.calls, ['POST /apps/api/v1/exchange', 'GET /user/info/v1/']);
      },
    );

    test(
      'logout during delayed csrf polling aborts exchange safely',
      () async {
        final g = FakeGateway()..delayCsrfOnExchange = true;

        final exchanging = g.account.exchange('good');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(g.account.signedIn, isTrue);
        await g.account.logOut();
        g.cookies['csrf'] = 'csrf-late';

        expect(await exchanging, isFalse);
        expect(g.account.signedIn, isFalse);
        expect(g.account.email, isEmpty);
      },
    );

    test(
      'exchange returns false if csrf cookie changes to a different session during check',
      () async {
        final g = FakeGateway();
        final infoGate = Completer<http.Response>();
        g.holdNextInfoResponse = infoGate;

        final exchanging = g.account.exchange('good');
        await Future<void>.delayed(Duration.zero);
        g.cookies['csrf'] = 'csrf-other';
        g.email = 'bea@example.com';
        infoGate.complete(
          FakeGateway.json({
            'data': {
              'email': 'bea@example.com',
              'uuid_id': 'user-bea',
              'first_name': 'Bea',
              'last_name': 'Lima',
            },
          }),
        );

        expect(await exchanging, isFalse);
      },
    );

    test('only internal pages come back after a login', () {
      expect(AccountService.safeNext('/v1/home'), '/v1/home');
      for (final bad in [
        'https://evil.test/v1/x',
        '//evil.test',
        '/v1/../x',
        'javascript:alert(1)',
        null,
      ]) {
        expect(AccountService.safeNext(bad), '/v1/notes', reason: bad);
      }
    });
  });

  group('My notes', () {
    testWidgets('internal notes keeps app actions without landing navigation', (
      tester,
    ) async {
      for (final (width, route) in [
        (390.0, '/v1/notes'),
        (768.0, '/v1/notes/?filter=recent'),
        (1440.0, '/v1/notes?filter=recent'),
      ]) {
        final g = signedIn();
        await openApp(tester, g, route, width: width);
        expect(location(tester), startsWith('/v1/notes'));
        final topBar = find.byKey(const Key('my-notes-top-bar'));
        expect(topBar, findsOneWidget);
        expect(tester.getSize(topBar).height, 56.0);
        expect(find.byKey(const Key('tab-tabOverview')), findsNothing);
        expect(find.byKey(const Key('tab-tabFeatures')), findsNothing);
        expect(find.text('Collections'), findsNothing);
        expect(find.text('Trash'), findsNothing);
        expect(find.text('Settings'), findsNothing);

        if (width >= 1024) {
          // Minimal 56px workspace top bar: zero Theme, Language, Avatar, or Burger clutter.
          expect(
            find.descendant(
              of: topBar,
              matching: find.byKey(const Key('theme-toggle')),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: topBar,
              matching: find.byKey(const Key('language-switch')),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: topBar,
              matching: find.byKey(const Key('account-avatar')),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: topBar,
              matching: find.byKey(const Key('my-notes-drawer-toggle')),
            ),
            findsNothing,
          );

          // Left persistent collapsible sidebar with grouped sections + bottom-left expandable Profile/Account panel.
          expect(find.byKey(const Key('my-notes-sidebar')), findsOneWidget);
          expect(
            find.byKey(const Key('my-notes-sidebar-toggle')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('bar-my-notes')), findsOneWidget);
          expect(find.byKey(const Key('bar-notes')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-instant')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-tasks')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-tags')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-groups')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-published')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-cloud-sync')), findsOneWidget);
          expect(
            find.byKey(const Key('my-notes-sidebar-account-trigger')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('account-avatar')), findsOneWidget);
          expect(
            find.byKey(const Key('my-notes-version-footer')),
            findsOneWidget,
          );

          await tester.tap(
            find.byKey(const Key('my-notes-sidebar-account-trigger')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('my-notes-sidebar-account-panel')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('sidebar-profile')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-support')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-admin')), findsNothing);
          expect(find.byKey(const Key('theme-toggle')), findsOneWidget);
          expect(find.byKey(const Key('language-switch')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-log-out')), findsOneWidget);
        } else {
          // On mobile/tablet Option A, top bar has strictly Brand left + 44x44 Burger right.
          expect(find.byKey(const Key('account-avatar')), findsNothing);
          expect(find.byKey(const Key('theme-toggle')), findsNothing);
          expect(find.byKey(const Key('language-switch')), findsNothing);
          expect(find.byKey(const Key('bar-tasks')), findsNothing);
          expect(
            find.byKey(const Key('my-notes-drawer-toggle')),
            findsOneWidget,
          );
          final brandBox = tester.getRect(find.byKey(const Key('brand-home')));
          final toggleBox = tester.getRect(
            find.byKey(const Key('my-notes-drawer-toggle')),
          );
          expect(brandBox.left, lessThan(toggleBox.left));
          expect(toggleBox.width, 44.0);
          expect(toggleBox.height, 44.0);

          await tester.tap(find.byKey(const Key('my-notes-drawer-toggle')));
          await tester.pumpAndSettle();
          final drawerSize = tester.getSize(
            find.byKey(const Key('my-notes-drawer')),
          );
          expect(
            drawerSize.width,
            width >= 600 ? 300.0 : 288.0,
          );
          expect(find.byKey(const Key('my-notes-sidebar')), findsOneWidget);
          expect(find.byKey(const Key('bar-notes')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-tasks')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-groups')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-profile')), findsOneWidget);
          expect(find.byKey(const Key('sidebar-support')), findsOneWidget);
          expect(find.byKey(const Key('theme-toggle')), findsOneWidget);
          expect(find.byKey(const Key('language-switch')), findsOneWidget);
          expect(
            find.byKey(const Key('my-notes-version-footer')),
            findsOneWidget,
          );
        }
        expect(g.count('GET /user/info/v1/'), 1);
      }
    });

    testWidgets('lists the notes read only, Untitled until named', (
      tester,
    ) async {
      final g = signedIn()
        ..notes = [
          {
            'note_id': 'n1',
            'title': 'Biology',
            'updated_at': 1794996000,
            'published': {'slug': 'bio'},
          },
          {
            'note_id': 'n2',
            'title': null,
            'updated_at': 1794880000,
            'published': null,
          },
        ];
      await openApp(tester, g, '/v1/notes');
      expect(find.text('Biology'), findsOneWidget);
      expect(find.text(translate('untitledNote', 'en')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('my-notes-list')),
          matching: find.text(translate('notePublished', 'en')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('my-notes-list')),
          matching: find.text(translate('notePrivate', 'en')),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('2026-11-18'), findsWidgets);
      expect(
        find.byType(TextField),
        findsOneWidget,
        reason: 'only the read-only list search box exists',
      );
      expect(find.byKey(const Key('my-notes-search')), findsOneWidget);
    });

    testWidgets('a failed load shows the error with Retry', (tester) async {
      // A server failure: the error state with Retry, still signed in.
      final g = signedIn()..notesStatus = 500;
      await openApp(tester, g, '/v1/notes');
      expect(find.byKey(const Key('my-notes-error')), findsOneWidget);
      expect(find.byKey(const Key('account-avatar')), findsOneWidget);
      g.notesStatus = null;
      await tester.tap(find.text(translate('retry', 'en')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-notes-empty')), findsOneWidget);
    });

    testWidgets('late private notes from the replaced session stay hidden', (
      tester,
    ) async {
      final g = signedIn()
        ..notes = [
          {
            'note_id': 'private-a',
            'title': 'A private note',
            'updated_at': 1794996000,
            'published': null,
          },
        ];
      final delayed = Completer<http.Response>();
      g.holdNextNotesResponse = delayed;
      await openApp(tester, g, '/v1/notes', settle: false);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      expect(g.count('GET /user/info/v1/'), 1);
      expect(g.count('GET /apps/annotations/v1/notes'), 1);
      expect(find.byKey(const Key('my-notes-loading')), findsOneWidget);
      expect(g.holdNextNotesResponse, isNull, reason: 'the A request is held');
      expect(find.text('A private note'), findsNothing);
      final oldGuard = g.account.captureSessionGuard();

      g.cookies['csrf'] = 'csrf-b';
      expect(g.account.isCurrentSession(oldGuard), isFalse);
      g.email = 'bea@example.com';
      g.notes = [
        {
          'note_id': 'private-b',
          'title': 'B private note',
          'updated_at': 1794996000,
          'published': null,
        },
      ];
      delayed.complete(
        FakeGateway.json({
          'items': [
            {
              'note_id': 'private-a',
              'title': 'A private note',
              'updated_at': 1794996000,
              'published': null,
            },
          ],
          'next_cursor': null,
          'sync_cursor': 'old-a',
        }),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      expect(find.text('A private note'), findsNothing);
      await tester.pumpAndSettle();
      expect(g.calls, contains('NOTES_RESPONSE_RELEASED'));
      expect(g.calls, contains('GET /user/info/v1/'));
      expect(g.account.email, 'bea@example.com');
      expect(find.text('B private note'), findsOneWidget);
      expect(find.text('A private note'), findsNothing);
    });

    testWidgets('old rendered notes stay hidden while the new session loads', (
      tester,
    ) async {
      final g = signedIn()
        ..notes = [
          {
            'note_id': 'private-a',
            'title': 'A private note',
            'updated_at': 1794996000,
            'published': null,
          },
        ];
      await openApp(tester, g, '/v1/notes');
      expect(find.text('A private note'), findsOneWidget);

      final delayedB = Completer<http.Response>();
      g.cookies['csrf'] = 'csrf-b';
      g.email = 'bea@example.com';
      g.notes = [
        {
          'note_id': 'private-b',
          'title': 'B private note',
          'updated_at': 1794996000,
          'published': null,
        },
      ];
      g.holdNextNotesResponse = delayedB;
      await g.account.check();
      await tester.pump();

      expect(find.byKey(const Key('my-notes-loading')), findsOneWidget);
      expect(find.text('A private note'), findsNothing);
      delayedB.complete(
        FakeGateway.json({
          'items': g.notes,
          'next_cursor': null,
          'sync_cursor': 'new-b',
        }),
      );
      await tester.pumpAndSettle();
      expect(find.text('B private note'), findsOneWidget);
      expect(find.text('A private note'), findsNothing);
    });

    testWidgets('signed out it asks to sign in', (tester) async {
      final g = FakeGateway();
      await openApp(tester, g, '/v1/notes');
      expect(find.byKey(const Key('my-notes-signed-out')), findsOneWidget);
      expect(g.calls, ['GET /user/info/v1/']);
    });

    testWidgets(
      'sid-authenticated session without readable csrf cookie opens My notes and surfaces bar-my-notes',
      (tester) async {
        final g = FakeGateway(
          alive: true,
          notes: [
            {
              'note_id': 'n-priv',
              'title': 'Private Synced Note',
              'updated_at': 1794996000,
              'published': null,
            },
          ],
        );
        await openApp(tester, g, '/v1/home', width: 1300);
        expect(find.byKey(const Key('bar-my-notes')), findsOneWidget);
        expect(find.byKey(const Key('bar-notes')), findsOneWidget);

        await tester.tap(find.byKey(const Key('bar-my-notes')));
        await tester.pumpAndSettle();
        expect(location(tester), '/v1/notes');
        expect(find.text('Private Synced Note'), findsOneWidget);
      },
    );
  });

  test('the Fernet token time is big-endian seconds', () async {
    final token = await fernetEncrypt(
      key,
      'x',
      aes: fakeAes,
      now: DateTime.fromMillisecondsSinceEpoch(1794996000 * 1000),
      iv: Uint8List(16),
    );
    final raw = base64Url.decode(token);
    final time = ByteData.sublistView(Uint8List.fromList(raw.sublist(1, 9)));
    expect(time.getUint32(0) * 0x100000000 + time.getUint32(4), 1794996000);
  });
}
