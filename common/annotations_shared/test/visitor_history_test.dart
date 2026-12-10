import 'dart:convert';
import 'dart:typed_data';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/domain/services/account_service.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:annotations_shared/presentation/frontend/widgets/instant/visitor_history.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  testWidgets(
    'manager-only action, masked records, pagination and logout privacy',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? cookie;
      final queries = <Uri>[];
      var permitted = false;
      final client = MockClient((r) async {
        if (r.url.path == '/user/info/v1/') {
          return http.Response(
            jsonEncode({
              'data': {'uuid_id': 'manager', 'email': 'owner@example.com'},
            }),
            200,
          );
        }
        if (r.url.path.endsWith('/manager')) {
          return http.Response('{}', permitted ? 200 : 403);
        }
        queries.add(r.url);
        return http.Response(
          jsonEncode({
            'has_more': r.url.queryParameters['page'] == '1',
            'items': [
              {
                'ip': null,
                'entered_at': '2026-12-10T12:00:00Z',
                'last_observed_at': '2026-12-10T12:00:10Z',
                'masked_email': 'mat***@example.com',
                'signed_in': true,
                'locale': 'en',
              },
            ],
          }),
          200,
        );
      });
      final account = AccountService(
        client: client,
        gateway: 'https://gateway.test',
        platform: SessionPlatform(
          readCookie: (_) => cookie,
          deleteCookie: (_) {
            cookie = null;
          },
          origin: () => 'https://annotations.test',
          open: (_) async {},
          aes: (Uint8List key, Uint8List iv, Uint8List data) async => data,
        ),
      );
      final preferences = Preferences();
      final service = AnnotationsService(
        api: ApiAdapter(client: client, base: 'https://gateway.test'),
      );
      Future<void> pump() async {
        await tester.pumpWidget(
          AppScope(
            account: account,
            preferences: preferences,
            service: service,
            child: const MaterialApp(
              home: Scaffold(body: VisitorHistoryButton(code: 'qa_room')),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await account.check();
      await pump();
      expect(find.byKey(const Key('instant-visitor-history')), findsNothing);
      expect(queries, isEmpty);
      cookie = 'session-one';
      await account.check();
      await pump();
      expect(find.byKey(const Key('instant-visitor-history')), findsNothing);
      // A new account session retries ownership, rather than letting a previous refusal leak through.
      cookie = null;
      await account.check();
      await pump();
      permitted = true;
      cookie = 'session-two';
      await account.check();
      await pump();
      expect(find.byKey(const Key('instant-visitor-history')), findsOneWidget);
      await tester.tap(find.byKey(const Key('instant-visitor-history')));
      await tester.pumpAndSettle();
      expect(find.text('mat***@example.com'), findsOneWidget);
      expect(find.text('matilda@example.com'), findsNothing);
      expect(find.text('Unavailable'), findsOneWidget);
      expect(find.text('null'), findsNothing);
      expect(find.textContaining('Delivery can be delayed'), findsOneWidget);
      tester.view.physicalSize = const Size(320, 720);
      preferences.locale = 'pt-BR';
      await pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Indisponível'), findsOneWidget);
      for (final control in [find.byTooltip('Fechar')]) {
        final bounds = tester.getRect(control);
        expect(bounds.width, greaterThanOrEqualTo(48));
        expect(bounds.height, greaterThanOrEqualTo(48));
        expect(bounds.left, greaterThanOrEqualTo(0));
        expect(bounds.right, lessThanOrEqualTo(320));
        expect(bounds.bottom, lessThanOrEqualTo(720));
      }
      tester.view.physicalSize = const Size(1400, 900);
      preferences.locale = 'en';
      await pump();
      expect(
        find.textContaining(
          'departure and total viewing time are not recorded',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Next page'));
      await tester.pumpAndSettle();
      expect(queries.last.queryParameters['page'], '2');
      cookie = null;
      await account.check();
      await tester.pumpAndSettle();
      expect(find.text('mat***@example.com'), findsNothing);
      expect(find.byKey(const Key('instant-visitor-history')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      account.dispose();
      preferences.dispose();
    },
  );
}
