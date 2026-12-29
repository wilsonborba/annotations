import 'dart:convert';

import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/reports_embed_data.dart';
import 'package:annotations_shared/domain/services/annotations_service.dart';
import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_discovery_page.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> descriptor(String id) => {
  'dataset_id': id,
  'title': id == 'monthly' ? 'Monthly sales' : 'Daily sales',
  'can_view': true,
  'fields': [
    {'name': 'date', 'type': 'date', 'role': 'dimension'},
    {'name': 'sales', 'type': 'integer', 'role': 'measure'},
  ],
  'filters': [
    {'field': 'date', 'type': 'date', 'label': 'Date'},
  ],
  'meta': {
    'source': 'Ledger',
    'period_start': '2026-01-01',
    'period_end': '2026-03-31',
    'tier': 'real',
  },
};

ReportsEmbedSource source(
  List<http.Request> requests, {
  bool Function()? failSearch,
  bool previewOnlyDate = false,
}) => ReportsEmbedSource(
  api: ReportsApiAdapter(
    headersProvider: ({required mutation}) async => const {},
    client: MockClient((request) async {
      requests.add(request);
      Object data;
      final path = request.url.path;
      if (path.endsWith('/me')) {
        data = {'user_uuid_id': 'reader'};
      } else if (path.endsWith('/catalog')) {
        data = {
          'items': [
            {'slug': 'work', 'name': 'Work', 'report_count': 24},
          ],
          'page': 1,
          'total': 1,
        };
      } else if (path.endsWith('/projects/work/reports')) {
        if (failSearch?.call() == true) return http.Response('{}', 503);
        final page = int.parse(request.url.queryParameters['page']!);
        data = {
          'items': [
            {
              'project': 'work',
              'slug': 'sales$page',
              'title': 'Sales overview $page',
              'chart_types': ['table'],
              'audience': 'public',
              'can_view': true,
            },
          ],
          'page': page,
          'page_size': 12,
          'total': 24,
          'language': 'en',
        };
      } else if (RegExp(r'/reports/sales\d$').hasMatch(path)) {
        data = {
          'project': 'work',
          'report': path.split('/').last,
          'title': 'Sales report',
          'description': 'Recorded sales from the ledger.',
          'period': {'start': '2026-04-01', 'end': '2026-04-30'},
          'datasets': [
            for (final id in ['monthly', 'daily'])
              {
                ...descriptor(id),
                if (previewOnlyDate) 'filters': <Object?>[],
                if (previewOnlyDate)
                  'meta': {
                    'source': 'Ledger',
                    'period_start': '',
                    'period_end': '',
                  },
              },
          ],
        };
      } else if (path.contains('/datasets/')) {
        data = {
          ...descriptor(path.split('/').last),
          if (previewOnlyDate)
            'meta': {'source': 'Ledger', 'period_start': '', 'period_end': ''},
          'rows': [
            {'date': '2026-02-01', 'sales': 12},
          ],
          'offset': 0,
          'limit': 5000,
          'total_rows': 1,
        };
      } else if (path.endsWith('/snapshots')) {
        data = {
          'id': '11111111-1111-4111-8111-111111111111',
          'project': 'work',
          'report': 'sales1',
          'dataset_id': 'monthly',
          'captured_at': '2026-12-10T00:00:00Z',
        };
      } else {
        throw StateError('Unexpected request $path');
      }
      return http.Response(
        jsonEncode(data),
        request.method == 'POST' ? 201 : 200,
      );
    }),
  ),
);

Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> pump(
  WidgetTester tester,
  ReportsEmbedSource reports, {
  Size size = const Size(1024, 900),
  ValueNotifier<int>? revision,
  ValueChanged<ReportsEmbedReference?>? done,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    AppScope(
      preferences: Preferences()..locale = 'en',
      service: AnnotationsService(
        api: ApiAdapter(
          client: MockClient((_) async => throw StateError('unused')),
        ),
      ),
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                final result = await showReportsDiscoveryScreen(
                  context,
                  source: reports,
                  language: 'en',
                  ownerScopeRevision: revision,
                  expectedOwnerScopeRevision: 1,
                  isOwnerScopeCurrent: revision == null
                      ? null
                      : () => revision.value == 1,
                );
                done?.call(result);
              },
              child: const Text('Add report'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Add report'));
  await frames(tester);
}

void main() {
  testWidgets(
    'dedicated screen browses pages, uses the actual tier filter and confirms a preview',
    (tester) async {
      final requests = <http.Request>[];
      ReportsEmbedReference? result;
      await pump(tester, source(requests), done: (value) => result = value);
      expect(find.byKey(const Key('reports-discovery-screen')), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tester.tap(find.byKey(const Key('reports-discovery-next')));
      await frames(tester);
      expect(find.text('Sales overview 2'), findsOneWidget);
      expect(requests.any((r) => r.url.queryParameters['page'] == '2'), isTrue);
      await tester.tap(find.byKey(const Key('reports-discovery-tier')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Real').last);
      await frames(tester);
      expect(
        requests.any((r) => r.url.queryParameters['tier'] == 'real'),
        isTrue,
      );
      await tester.tap(
        find.byKey(const Key('reports-discovery-result-sales1')),
      );
      await frames(tester);
      expect(find.text('Ledger'), findsWidgets);
      expect(find.text('2026-01-01 - 2026-03-31'), findsWidgets);
      expect(find.byKey(const Key('reports-discovery-period')), findsOneWidget);
      await tester.tap(find.byKey(const Key('reports-discovery-confirm')));
      await frames(tester);
      expect(result?.reportSlug, 'sales1');
      expect(result?.datasetId, 'monthly');
      expect(result?.mode, 'live');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone keeps browsing and source configuration on a full screen',
    (tester) async {
      final requests = <http.Request>[];
      await pump(tester, source(requests), size: const Size(390, 844));
      expect(
        find.byKey(const Key('reports-discovery-results')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('reports-discovery-result-sales1')),
      );
      await frames(tester);
      expect(
        find.byKey(const Key('reports-discovery-details')),
        findsOneWidget,
      );
      expect(find.text('Sales report'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('reports-discovery-source-sales1')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Daily sales').last);
      await frames(tester);
      expect(
        requests.any((r) => r.url.path.endsWith('/datasets/daily')),
        isTrue,
      );
    },
  );

  testWidgets(
    'custom period remains live and persists the validated query definition',
    (tester) async {
      final requests = <http.Request>[];
      ReportsEmbedReference? inserted;
      await pump(
        tester,
        source(requests, previewOnlyDate: true),
        done: (value) => inserted = value,
      );
      await tester.tap(
        find.byKey(const Key('reports-discovery-result-sales1')),
      );
      await frames(tester);
      expect(find.text('2026-04-01 - 2026-04-30'), findsWidgets);
      await tester.ensureVisible(
        find.byKey(const Key('reports-discovery-period')),
      );
      await tester.tap(find.byKey(const Key('reports-discovery-period')));
      await frames(tester);
      expect(find.byType(DateRangePickerDialog), findsOneWidget);
      final dialog = tester.element(find.byType(DateRangePickerDialog));
      Navigator.of(dialog).pop(
        DateTimeRange(start: DateTime(2026, 4, 5), end: DateTime(2026, 4, 10)),
      );
      await frames(tester);
      expect(
        requests.any(
          (request) =>
              request.url.queryParameters['f.date.from'] == '2026-04-05' &&
              request.url.queryParameters['f.date.to'] == '2026-04-10',
        ),
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('reports-discovery-live')))
            .onSelected,
        isNotNull,
      );
      await tester.tap(find.byKey(const Key('reports-discovery-confirm')));
      await frames(tester);
      expect(inserted?.mode, 'live');
      expect(inserted?.period?.from, '2026-04-05');
      expect(inserted?.toDocumentFields()['period_to'], '2026-04-10');
      expect(requests.where((request) => request.method == 'POST'), isEmpty);
    },
  );

  testWidgets(
    'a failed new search cannot show or insert old filtered results',
    (tester) async {
      var fail = false;
      await pump(tester, source([], failSearch: () => fail));
      expect(
        find.byKey(const Key('reports-discovery-result-sales1')),
        findsOneWidget,
      );
      fail = true;
      await tester.enterText(
        find.byKey(const Key('reports-discovery-query')),
        'Different report',
      );
      await tester.tap(find.byKey(const Key('reports-discovery-search')));
      await frames(tester);
      expect(
        find.byKey(const Key('reports-discovery-result-sales1')),
        findsNothing,
      );
      final confirm = tester.widget<AsodyaButton>(
        find.byKey(const Key('reports-discovery-confirm')),
      );
      expect(confirm.onPressed, isNull);
      expect(find.text('Reports could not load this result.'), findsOneWidget);
    },
  );

  testWidgets(
    'account switch removes only discovery and its owned date dialog',
    (tester) async {
      final revision = ValueNotifier<int>(1);
      addTearDown(revision.dispose);
      await pump(tester, source([]), revision: revision);
      await tester.tap(
        find.byKey(const Key('reports-discovery-result-sales1')),
      );
      await frames(tester);
      await tester.ensureVisible(
        find.byKey(const Key('reports-discovery-period')),
      );
      await tester.tap(find.byKey(const Key('reports-discovery-period')));
      await frames(tester);
      expect(find.byType(DateRangePickerDialog), findsOneWidget);
      final navigator = tester.state<NavigatorState>(
        find.byType(Navigator).first,
      );
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Unrelated page')),
        ),
      );
      await frames(tester);
      revision.value = 2;
      revision.value = 3;
      await frames(tester);
      expect(find.text('Unrelated page'), findsOneWidget);
      expect(
        find.byType(DateRangePickerDialog, skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byKey(const Key('reports-discovery-screen'), skipOffstage: false),
        findsNothing,
      );
      revision.value = 4;
      await frames(tester);
      expect(find.text('Unrelated page'), findsOneWidget);
    },
  );

  testWidgets(
    'changing owner closes discovery and cannot confirm its private preview',
    (tester) async {
      final revision = ValueNotifier<int>(1);
      addTearDown(revision.dispose);
      ReportsEmbedReference? result;
      await pump(
        tester,
        source([]),
        revision: revision,
        done: (value) => result = value,
      );
      await tester.tap(
        find.byKey(const Key('reports-discovery-result-sales1')),
      );
      await frames(tester);
      revision.value = 2;
      await frames(tester);
      expect(find.byKey(const Key('reports-discovery-screen')), findsNothing);
      expect(result, isNull);
    },
  );
}
