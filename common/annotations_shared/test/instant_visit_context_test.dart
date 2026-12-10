import 'dart:convert';
import 'package:annotations_shared/core/tracking.dart';
import 'package:annotations_shared/domain/services/instant_visit_context.dart';
import 'package:annotations_shared/domain/services/instant_trail_transport.dart';
import 'package:screen_trail/screen_trail.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> event(int seq) => {
  'seq': seq,
  'event_type': 'view',
  'route': '/v1/instant/:code',
  'path': '/v1/instant/:code',
};
Map<String, dynamic> batch(
  List<Map<String, dynamic>> events, {
  String session = 'existing-session',
}) => {'session_id': session, 'events': events};
void main() {
  test(
    'actual tracker observer template cannot cancel a pending concrete room view',
    () async {
      var linked = false;
      final transport = createTrailTransport(
        client: MockClient((r) async {
          linked =
              r.headers['x-instant-entries']?.contains(
                'opaque-current-generation',
              ) ==
              true;
          expect(r.body, isNot(contains('ordinary-capability')));
          return http.Response('{}', 202);
        }),
      );
      final tracker = createTracker(transport: transport, autoFlush: false);
      tracker.view('/v1/instant/ordinary-capability');
      tracker.view('/v1/instant/:code');
      instantVisitContext.loaded(
        'ordinary-capability',
        'opaque-current-generation',
      );
      await tracker.flush();
      expect(linked, isTrue);
      tracker.dispose();
      transport.close();
    },
  );

  test(
    'successful room load privately links only the existing exact view sequence',
    () async {
      final ctx = InstantVisitContext();
      ctx.view('/v1/instant/private-one', 'existing-session', 7);
      final e = event(7);
      var calls = 0;
      final transport = InstantTrailTransport(
        eventsUri: Uri.parse('https://api.example/events'),
        errorsUri: Uri.parse('https://api.example/errors'),
        context: ctx,
        client: MockClient((request) async {
          calls++;
          expect(jsonDecode(request.headers['x-instant-entries']!), {
            '7': 'opaque-generation-reference',
          });
          expect(request.body, isNot(contains('private-one')));
          expect(request.body, isNot(contains('opaque-generation-reference')));
          return http.Response('{}', 202);
        }),
      );
      expect(await transport.sendEvents(batch([e])), TrailSendResult.retry);
      expect(calls, 0);
      ctx.loaded('private-one', 'opaque-generation-reference');
      expect(await transport.sendEvents(batch([e])), TrailSendResult.sent);
      expect(calls, 1);
      expect(transport.headers, isEmpty);
    },
  );
  test(
    'home, polls and unrelated room contexts do not fabricate view links',
    () async {
      final ctx = InstantVisitContext();
      ctx.view('/v1/instant', 'existing-session', 0);
      ctx.loaded('other-room', 'opaque-other');
      final transport = InstantTrailTransport(
        eventsUri: Uri.parse('https://api.example/events'),
        errorsUri: Uri.parse('https://api.example/errors'),
        context: ctx,
        client: MockClient((r) async {
          expect(r.headers.containsKey('x-instant-entries'), isFalse);
          return http.Response('{}', 202);
        }),
      );
      expect(
        await transport.sendEvents(batch([event(0)])),
        TrailSendResult.sent,
      );
      ctx.view('/v1/instant/abandoned', 'existing-session', 1);
      ctx.route('/v1/instant');
      ctx.loaded('abandoned', 'late-response');
      expect(
        await transport.sendEvents(batch([event(1)])),
        TrailSendResult.sent,
      );
    },
  );
  test(
    'retry and existing SDK session rotation retain the exact pending event association',
    () async {
      final ctx = InstantVisitContext();
      ctx.view('/v1/instant/room-a', 'existing-session', 5);
      ctx.loaded('room-a', 'opaque-a');
      final e = event(5);
      var calls = 0;
      final transport = InstantTrailTransport(
        eventsUri: Uri.parse('https://api.example/events'),
        errorsUri: Uri.parse('https://api.example/errors'),
        context: ctx,
        client: MockClient((r) async {
          calls++;
          expect(jsonDecode(r.headers['x-instant-entries']!), {
            calls == 1 ? '5' : '0': 'opaque-a',
          });
          return http.Response('{}', calls == 1 ? 409 : 202);
        }),
      );
      expect(
        await transport.sendEvents(batch([e])),
        TrailSendResult.rotateSession,
      );
      e['seq'] = 0;
      expect(
        await transport.sendEvents(
          batch([e], session: 'sdk-rotated-existing-id'),
        ),
        TrailSendResult.sent,
      );
    },
  );
  test(
    'fast room transitions never assign one room reference to another view',
    () async {
      final ctx = InstantVisitContext();
      ctx.view('/v1/instant/room-a', 'existing-session', 0);
      ctx.loaded('room-a', 'opaque-a');
      ctx.route('/v1/instant/room-b');
      ctx.view('/v1/instant/room-b', 'existing-session', 1);
      ctx.loaded('room-b', 'opaque-b');
      final transport = InstantTrailTransport(
        eventsUri: Uri.parse('https://api.example/events'),
        errorsUri: Uri.parse('https://api.example/errors'),
        context: ctx,
        client: MockClient((r) async {
          expect(jsonDecode(r.headers['x-instant-entries']!), {
            '0': 'opaque-a',
            '1': 'opaque-b',
          });
          return http.Response('{}', 202);
        }),
      );
      expect(
        await transport.sendEvents(batch([event(0), event(1)])),
        TrailSendResult.sent,
      );
    },
  );
  test(
    'many existing room views split bounded headers without losing unrelated events',
    () async {
      final ctx = InstantVisitContext();
      final events = <Map<String, dynamic>>[];
      for (var i = 0; i < 60; i++) {
        ctx.view('/v1/instant/room-$i', 'existing-session', i);
        ctx.loaded('room-$i', 'opaque-${'a' * 350}');
        events.add(event(i));
      }
      events.add({...event(60), 'path': '/v1/home', 'route': '/v1/home'});
      final seen = <int>[];
      var calls = 0;
      final transport = InstantTrailTransport(
        eventsUri: Uri.parse('https://api.example/events'),
        errorsUri: Uri.parse('https://api.example/errors'),
        context: ctx,
        client: MockClient((r) async {
          calls++;
          expect(
            (r.headers['x-instant-entries'] ?? '').length,
            lessThanOrEqualTo(15000),
          );
          seen.addAll(
            (jsonDecode(r.body)['events'] as List).map((e) => e['seq'] as int),
          );
          return http.Response('{}', 202);
        }),
      );
      expect(await transport.sendEvents(batch(events)), TrailSendResult.sent);
      expect(seen, List.generate(61, (i) => i));
      expect(calls, greaterThan(1));
    },
  );
}
