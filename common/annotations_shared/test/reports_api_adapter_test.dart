import 'dart:convert';

import 'package:annotations_shared/dal/local/reports_private_cache.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/reports_card_reference.dart';
import 'package:annotations_shared/domain/models/reports_embed_data.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Reports API adapter', () {
    test(
      'search uses the authenticated Reports route and server access fields',
      () async {
        final paths = <String>[];
        final client = MockClient((request) async {
          paths.add(request.url.path);
          expect(request.url.origin, 'https://api.asodya.com');
          expect(request.headers['cookie'], 'sid=session; csrf=csrf');
          if (request.url.path.endsWith('/me')) {
            expect(request.method, 'GET');
            return http.Response(
              jsonEncode({
                'user_uuid_id': 'trusted-user',
                'role': 'viewer',
                'is_super_admin': false,
                'admin_projects': [],
              }),
              200,
            );
          }
          expect(
            request.url.path,
            '/apps/reports/v1/projects/public/reports',
          );
          expect(request.method, 'GET');
          expect(request.url.queryParameters, {
            'readable': 'true',
            'page': '2',
            'page_size': '24',
            'lang': 'th',
            'q': 'sales',
            'tier': 'signed_in',
          });
          return http.Response(
            jsonEncode({
              'items': [
                {
                  'project': 'public',
                  'slug': 'sales',
                  'title': 'Sales',
                  'chart_types': ['bar'],
                  'audience': 'asodya',
                  'can_view': true,
                  'open_in_reports_url':
                      'https://reports.asodya.com/v1/menu/public/sales',
                },
              ],
              'page': 2,
              'page_size': 24,
              'total': 25,
              'language': 'th',
            }),
            200,
          );
        });
        final api = ReportsApiAdapter(
          client: client,
          headersProvider: ({required mutation}) async => {
            'cookie': 'sid=session; csrf=csrf',
            if (mutation) 'x-csrf-token': 'csrf',
          },
        );

        final session = await api.viewerSession();

        expect(session.userUuidId, 'trusted-user');
        final result = await api.searchReports(
          session,
          project: 'public',
          query: ' sales ',
          tier: 'signed_in',
          language: 'th',
          page: 2,
          pageSize: 24,
        );
        final items = (result['items'] as List)
            .map(
              (item) =>
                  ReportsSearchItem.fromJson(item as Map<String, dynamic>),
            )
            .toList();
        expect(items.single.chartTypes, ['bar']);
        expect(items.single.canView, isTrue);
        expect(items.single.audience, 'asodya');
        expect(paths, [
          '/apps/reports/v1/me',
          '/apps/reports/v1/projects/public/reports',
        ]);
        expect(
          ReportsApiAdapter.reportsApiBase(
            'https://api.asodya.com/apps/annotations/v1',
          ),
          'https://api.asodya.com/apps/reports/v1',
        );
      },
    );

    test(
      'owner upload uses actual JSON contract, CSRF, idempotency and limits',
      () async {
        final requests = <http.Request>[];
        final client = MockClient((request) async {
          requests.add(request);
          if (request.url.path == '/apps/reports/v1/me') {
            return http.Response(
              jsonEncode({'user_uuid_id': 'trusted-user'}),
              200,
            );
          }
          expect(
            request.url.path,
            '/apps/reports/v1/projects/annotations/items',
          );
          expect(request.method, 'POST');
          expect(request.headers['x-csrf-token'], 'csrf');
          expect(request.headers['idempotency-key'], 'request-1');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['template_id'], 'bar');
          expect(body['template_version'], 2);
          expect(body['source_app'], 'annotations');
          expect(body['mapping'], {'label': 'name', 'value': 'count'});
          expect(body['rows'], [
            {'name': 'A', 'count': 2},
          ]);
          expect(body.containsKey('owner_id'), isFalse);
          expect(body.containsKey('audience'), isFalse);
          return http.Response(
            jsonEncode({
              'item': {
                'id': 'owner-item',
                'project': 'annotations',
                'report_slug': 'user-report',
                'dataset_id': 'primary',
                'embed_url':
                    '/projects/annotations/showcase/user-report/cards/primary/embed',
              },
              'mapping': body['mapping'],
              'config': body['config'],
              'rows': body['rows'],
            }),
            201,
          );
        });
        final api = ReportsApiAdapter(
          client: client,
          headersProvider: ({required mutation}) async => {
            'cookie': 'sid=session; csrf=csrf',
            if (mutation) 'x-csrf-token': 'csrf',
          },
        );
        final session = await api.viewerSession();
        final result = await api.createOwnerItem(
          session: session,
          project: 'annotations',
          title: 'Counts',
          templateId: 'bar',
          templateVersion: 2,
          mapping: {'label': 'name', 'value': 'count'},
          config: const {},
          rows: const [
            {'name': 'A', 'count': 2},
          ],
          idempotencyKey: 'request-1',
        );

        final reference = ReportsCardReference.tryParse(
          (result['item'] as Map)['embed_url'] as String,
        );
        expect(
          reference?.sourceUrl,
          'https://reports.asodya.com/v1/menu/annotations/user-report/primary',
        );
        expect(requests.map((r) => r.method), ['GET', 'GET', 'POST']);

        await expectLater(
          api.createOwnerItem(
            session: session,
            project: 'annotations',
            title: 'Too many rows',
            templateId: 'bar',
            templateVersion: 2,
            mapping: {'label': 'name'},
            config: const {},
            rows: List.generate(1001, (i) => {'name': '$i'}),
            idempotencyKey: 'request-2',
          ),
          throwsA(isA<ReportsUploadLimitException>()),
        );
      },
    );

    test(
      'snapshot capture is POST with no body and returns fixed snapshot id',
      () async {
        var posted = false;
        final client = MockClient((request) async {
          if (request.url.path == '/apps/reports/v1/me') {
            return http.Response(
              jsonEncode({'user_uuid_id': 'trusted-user'}),
              200,
            );
          }
          expect(request.method, 'POST');
          expect(
            request.url.path,
            '/apps/reports/v1/projects/annotations/reports/r/cards/primary/snapshots',
          );
          expect(request.url.queryParameters, {'lang': 'th'});
          expect(request.body, isEmpty);
          expect(request.headers['x-csrf-token'], 'csrf');
          posted = true;
          return http.Response(
            jsonEncode({
              'id': '00000000-0000-4000-8000-000000000001',
              'project': 'annotations',
              'report': 'r',
              'dataset_id': 'primary',
              'captured_at': '2026-11-24T10:00:00Z',
            }),
            201,
          );
        });
        final api = ReportsApiAdapter(
          client: client,
          headersProvider: ({required mutation}) async => {
            'cookie': 'sid=session; csrf=csrf',
            if (mutation) 'x-csrf-token': 'csrf',
          },
        );
        final session = await api.viewerSession();
        final meta = await api.captureSnapshot(
          session,
          const ReportsCardReference(
            project: 'annotations',
            report: 'r',
            dataset: 'primary',
          ),
          language: 'th',
        );
        expect(posted, isTrue);
        expect(meta['id'], '00000000-0000-4000-8000-000000000001');
      },
    );
  });

  group('Reports cache and public note boundary', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    test('account switch and sign-out clear every restricted entry', () async {
      SharedPreferences.setMockInitialValues({});
      final cache = PreferencesReportsPrivateCache();
      final source = ReportsEmbedSource(
        api: ReportsApiAdapter(
          client: MockClient((_) async => http.Response('{}', 500)),
          headersProvider: ({required mutation}) async => const {},
        ),
        cache: cache,
      );
      await cache.write('account-a', 'card', {'payload': 'private'});
      expect(await cache.read('account-a', 'card'), {'payload': 'private'});

      await cache.bindAccount('account-b');
      expect(await cache.readActive('card'), isNull);
      await cache.write('account-b', 'card', {'payload': 'other'});
      expect(await cache.read('account-b', 'card'), {'payload': 'other'});
      await source.clearRestrictedCache();
      expect(await cache.readActive('card'), isNull);
    });

    test(
      'public and restricted projections never request Reports data',
      () async {
        var requestCount = 0;
        final api = ReportsApiAdapter(
          client: MockClient((_) async {
            requestCount++;
            return http.Response('{}', 500);
          }),
          headersProvider: ({required mutation}) async => const {},
        );
        final source = ReportsEmbedSource(
          api: api,
          cache: PreferencesReportsPrivateCache(
            preferences: SharedPreferences.getInstance,
          ),
        );

        final result = await source.loadDocument(
          const {
            'kind': 'reports_embed',
            'report_id': 'report-1',
            'project_slug': 'private',
            'report_slug': 'report-1',
            'dataset_id': 'card-1',
            'mode': 'live',
            'source': 'link',
          },
          publicProjection: true,
          trustedAccountId: 'reader',
        );

        expect(requestCount, 0);
        expect(result.state, ReportsEmbedState.restricted);
        expect(result.page, isNull);
        // A public projection never learns the address of a private report.
        expect(result.openInReportsUrl, isNull);
        final projected = await source.loadDocument(const {
          'kind': 'reports_embed',
          'restricted': true,
        }, trustedAccountId: 'reader');
        expect(requestCount, 0);
        expect(projected.state, ReportsEmbedState.restricted);
        expect(projected.page, isNull);
        final anonymousProjection = await source.loadDocument(
          const {'kind': 'reports_embed', 'restricted': true},
          publicProjection: true,
          trustedAccountId: 'reader',
        );
        expect(anonymousProjection.state, ReportsEmbedState.restricted);
        expect(anonymousProjection.page, isNull);
        expect(requestCount, 0);
      },
    );

    test(
      'legacy or inconsistent note identities fail closed before fetch',
      () async {
        var requestCount = 0;
        final source = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((_) async {
              requestCount++;
              return http.Response('{}', 500);
            }),
            headersProvider: ({required mutation}) async => const {},
          ),
        );
        for (final item in [
          const {
            'kind': 'reports_embed',
            'report_id': 'legacy-report',
            'mode': 'live',
            'source': 'link',
          },
          const {
            'kind': 'reports_embed',
            'report_id': 'different-report',
            'project_slug': 'public',
            'report_slug': 'sales',
            'dataset_id': 'monthly',
            'mode': 'live',
            'source': 'link',
          },
          const {
            'kind': 'reports_embed',
            'report_id': 'not-a-uuid',
            'project_slug': 'public',
            'report_slug': 'sales',
            'dataset_id': 'monthly',
            'mode': 'live',
            'source': 'upload',
          },
        ]) {
          final result = await source.loadDocument(item);
          expect(result.state, ReportsEmbedState.unavailable);
          expect(result.page, isNull);
        }
        expect(requestCount, 0);
      },
    );

    test('live link maps the authorized view and complete data page', () async {
      SharedPreferences.setMockInitialValues({});
      final paths = <String>[];
      final api = ReportsApiAdapter(
        client: MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path.endsWith('/me')) {
            return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
          }
          if (request.url.path.endsWith('/reports/sales')) {
            return http.Response(
              jsonEncode({
                'project': 'public',
                'report': 'sales',
                'title': 'Sales',
                'updated_at': '2026-11-24T00:00:00Z',
                'datasets': [
                  {
                    'dataset_id': 'monthly',
                    'title': 'Monthly',
                    'can_view': true,
                    'fields': [
                      {'name': 'month', 'type': 'string', 'role': 'dimension'},
                      {'name': 'sales', 'type': 'integer', 'role': 'measure'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          expect(
            request.url.path,
            '/apps/reports/v1/projects/public/reports/sales/datasets/monthly',
          );
          return http.Response(
            jsonEncode({
              'dataset_id': 'monthly',
              'title': 'Monthly',
              'can_view': true,
              'fields': [
                {'name': 'month', 'type': 'string', 'role': 'dimension'},
                {'name': 'sales', 'type': 'integer', 'role': 'measure'},
              ],
              'rows': [
                {'month': 'Jan', 'sales': 11},
              ],
              'offset': 0,
              'limit': 5000,
              'total_rows': 1,
              'lineage': {
                'calculation_id': 'monthly-sales',
                'calculation_version': 3,
                'calculated_at': '2026-11-24T00:00:00Z',
              },
            }),
            200,
          );
        }),
        headersProvider: ({required mutation}) async => const {},
      );
      final source = ReportsEmbedSource(
        api: api,
        cache: PreferencesReportsPrivateCache(
          preferences: SharedPreferences.getInstance,
        ),
      );

      final result = await source.loadDocument(const {
        'kind': 'reports_embed',
        'report_id': 'sales',
        'project_slug': 'public',
        'report_slug': 'sales',
        'dataset_id': 'monthly',
        'mode': 'live',
        'source': 'link',
      }, trustedAccountId: 'reader');

      expect(result.canRender, isTrue);
      expect(result.reportView?.title, 'Sales');
      expect(result.page?.rows, [
        {'month': 'Jan', 'sales': 11},
      ]);
      expect(result.complete, isTrue);
      expect(paths, [
        '/apps/reports/v1/me',
        '/apps/reports/v1/projects/public/reports/sales',
        '/apps/reports/v1/projects/public/reports/sales/datasets/monthly',
        '/apps/reports/v1/me',
      ]);
    });

    test(
      'live bound link resolves the exact published template and preserves its private cache pair',
      () async {
        SharedPreferences.setMockInitialValues({});
        final paths = <String>[];
        var metadataUnavailable = false;
        var networkUnavailable = false;
        final api = ReportsApiAdapter(
          client: MockClient((request) async {
            paths.add(request.url.path);
            if (networkUnavailable) {
              throw http.ClientException('offline', request.url);
            }
            if (request.url.path.endsWith('/me')) {
              return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
            }
            if (request.url.path.endsWith('/reports/sales')) {
              return http.Response(
                jsonEncode({
                  'project': 'public',
                  'report': 'sales',
                  'title': 'Sales',
                  'updated_at': '2026-11-24T00:00:00Z',
                  'datasets': [
                    {
                      'dataset_id': 'monthly',
                      'title': 'Monthly',
                      'can_view': true,
                      'fields': [
                        {
                          'name': 'month',
                          'type': 'string',
                          'role': 'dimension',
                        },
                        {'name': 'sales', 'type': 'integer', 'role': 'measure'},
                      ],
                    },
                  ],
                }),
                200,
              );
            }
            if (request.url.path.endsWith('/datasets/monthly')) {
              return http.Response(
                jsonEncode({
                  'dataset_id': 'monthly',
                  'title': 'Monthly',
                  'can_view': true,
                  'fields': [
                    {'name': 'month', 'type': 'string', 'role': 'dimension'},
                    {'name': 'sales', 'type': 'integer', 'role': 'measure'},
                  ],
                  'rows': [
                    {'month': 'Jan', 'sales': 11},
                  ],
                  'offset': 0,
                  'limit': 5000,
                  'total_rows': 1,
                  'lineage': {
                    'calculation_id': 'monthly-sales',
                    'calculation_version': 3,
                    'calculated_at': '2026-11-24T00:00:00Z',
                  },
                  'visual': {
                    'template': 'monthly-bars',
                    'version': 2,
                    'mapping': {
                      'category': ['month'],
                      'value': ['sales'],
                    },
                    'options': {'orientation': 'horizontal'},
                  },
                }),
                200,
              );
            }
            if (request.url.path.endsWith('/projects/public/templates')) {
              expect(request.url.queryParameters['lang'], 'pt-BR');
              if (metadataUnavailable) {
                return http.Response(jsonEncode({'error': 'Unavailable'}), 503);
              }
              Map<String, Object> slot(String name, String role, String type) =>
                  {
                    'slot_name': name,
                    'role': role,
                    'is_required': true,
                    'min_count': 1,
                    'max_count': 1,
                    'accepted_types': [type],
                  };
              Map<String, Object> definition(
                int version,
                String visual,
                String title,
              ) => {
                'template_id': 'monthly-bars',
                'version': version,
                'kind': 'chart',
                'visual': visual,
                'title': title,
                'slots': [
                  slot('category', 'dimension', 'string'),
                  slot('value', 'measure', 'integer'),
                ],
                'options': [
                  {
                    'option_name': 'orientation',
                    'value_type': 'enum',
                    'default_value': 'horizontal',
                    'allowed_values': ['horizontal', 'vertical'],
                  },
                ],
              };
              return http.Response(
                jsonEncode({
                  'templates': [
                    definition(1, 'donut', 'Older chart'),
                    definition(2, 'horizontal_bar', 'Bound monthly bars'),
                    definition(3, 'vertical_bar', 'Newer chart'),
                  ],
                }),
                200,
              );
            }
            fail('Unexpected Reports request: ${request.url.path}');
          }),
          headersProvider: ({required mutation}) async => const {},
        );
        final source = ReportsEmbedSource(
          api: api,
          hasStoredViewerSession: () async => true,
        );
        const item = {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'live',
          'source': 'link',
        };

        final live = await source.loadDocument(
          item,
          trustedAccountId: 'reader',
          language: 'pt-BR',
        );
        final page = live.page!;
        expect(page.visual?.template, 'monthly-bars');
        expect(page.visual?.version, 2);
        expect(page.visualTemplate?.templateId, 'monthly-bars');
        expect(page.visualTemplate?.version, 2);
        expect(page.visualTemplate?.visual, 'horizontal_bar');
        expect(page.visualTemplate?.slots, hasLength(2));
        expect(page.visualTemplate?.options.single.optionName, 'orientation');
        expect(page.descriptor.datasetId, 'monthly');
        expect(page.rows, [
          {'month': 'Jan', 'sales': 11},
        ]);
        expect(page.offset, 0);
        expect(page.limit, 5000);
        expect(page.totalRows, 1);
        expect(page.lineage?.calculationId, 'monthly-sales');
        expect(paths, [
          '/apps/reports/v1/me',
          '/apps/reports/v1/projects/public/reports/sales',
          '/apps/reports/v1/projects/public/reports/sales/datasets/monthly',
          '/apps/reports/v1/projects/public/templates',
          '/apps/reports/v1/me',
        ]);

        metadataUnavailable = true;
        paths.clear();
        final unresolved = await source.loadDocument(
          item,
          trustedAccountId: 'reader',
          language: 'pt-BR',
        );
        expect(unresolved.state, ReportsEmbedState.readable);
        expect(unresolved.page?.visual?.version, 2);
        expect(unresolved.page?.visualTemplate, isNull);
        expect(unresolved.page?.rows.single['sales'], 11);
        expect(paths, contains('/apps/reports/v1/projects/public/templates'));

        networkUnavailable = true;
        paths.clear();
        final offline = await source.loadDocument(
          item,
          trustedAccountId: 'reader',
          language: 'pt-BR',
        );
        expect(offline.state, ReportsEmbedState.offline);
        expect(offline.page?.visualTemplate?.version, 2);
        expect(offline.page?.visualTemplate?.visual, 'horizontal_bar');
        expect(paths, ['/apps/reports/v1/me']);

        final otherLanguage = await source.loadDocument(
          item,
          trustedAccountId: 'reader',
          language: 'en',
        );
        expect(otherLanguage.state, ReportsEmbedState.unavailable);
        expect(otherLanguage.page, isNull);
        final otherAccount = await source.loadDocument(
          item,
          trustedAccountId: 'other-reader',
          language: 'pt-BR',
        );
        expect(otherAccount.state, ReportsEmbedState.unavailable);
        expect(otherAccount.page, isNull);
      },
    );

    test(
      'live data stays on one bounded page and marks partial data',
      () async {
        SharedPreferences.setMockInitialValues({});
        var datasetCalls = 0;
        final source = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((request) async {
              if (request.url.path.endsWith('/me')) {
                return http.Response(
                  jsonEncode({'user_uuid_id': 'reader'}),
                  200,
                );
              }
              if (request.url.path.endsWith('/reports/sales')) {
                return http.Response(
                  jsonEncode({
                    'project': 'public',
                    'report': 'sales',
                    'title': 'Sales',
                    'datasets': [
                      {
                        'dataset_id': 'monthly',
                        'title': 'Monthly',
                        'can_view': true,
                      },
                    ],
                  }),
                  200,
                );
              }
              datasetCalls++;
              expect(request.url.queryParameters['offset'], '0');
              expect(request.url.queryParameters['limit'], '5000');
              return http.Response(
                jsonEncode({
                  'dataset_id': 'monthly',
                  'title': 'Monthly',
                  'can_view': true,
                  'rows': [
                    {'sales': 11},
                  ],
                  'offset': 0,
                  'limit': 5000,
                  'total_rows': 5001,
                }),
                200,
              );
            }),
            headersProvider: ({required mutation}) async => const {},
          ),
        );

        final result = await source.loadDocument(const {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'live',
          'source': 'link',
        }, trustedAccountId: 'reader');

        expect(result.canRender, isTrue);
        expect(result.complete, isFalse);
        expect(result.page?.totalRows, 5001);
        expect(result.page?.rows, [
          {'sales': 11},
        ]);
        expect(datasetCalls, 1);
      },
    );

    test(
      'snapshot uses captured rows without requesting live report data',
      () async {
        final paths = <String>[];
        final api = ReportsApiAdapter(
          client: MockClient((request) async {
            paths.add(request.url.path);
            if (request.url.path.endsWith('/me')) {
              return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
            }
            expect(
              request.url.path,
              '/apps/reports/v1/projects/public/reports/sales/cards/monthly/snapshots/snap-1/content',
            );
            return http.Response(
              jsonEncode({
                'id': 'snap-1',
                'project': 'public',
                'report': 'sales',
                'dataset_id': 'monthly',
                'captured_at': '2026-11-01T00:00:00Z',
                'total_rows': 2,
                'descriptor': {
                  'dataset_id': 'monthly',
                  'title': 'Monthly',
                  'can_view': true,
                  'fields': [
                    {'name': 'month', 'type': 'string', 'role': 'dimension'},
                    {'name': 'sales', 'type': 'integer', 'role': 'measure'},
                  ],
                },
                'rows': [
                  {'month': 'Jan', 'sales': 7},
                ],
                'open_in_reports_url':
                    'https://reports.asodya.com/v1/menu/public/sales/monthly',
              }),
              200,
            );
          }),
          headersProvider: ({required mutation}) async => const {},
        );
        final source = ReportsEmbedSource(
          api: api,
          cache: PreferencesReportsPrivateCache(
            preferences: SharedPreferences.getInstance,
          ),
        );

        final result = await source.loadDocument(const {
          'kind': 'reports_embed',
          'report_id': '00000000-0000-4000-8000-000000000001',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'snapshot',
          'source': 'upload',
          'snapshot_id': 'snap-1',
        }, trustedAccountId: 'reader');

        expect(result.canRender, isTrue);
        expect(result.state, ReportsEmbedState.readable);
        expect(result.page?.rows, [
          {'month': 'Jan', 'sales': 7},
        ]);
        expect(result.complete, isFalse);
        expect(result.capturedAt, DateTime.utc(2026, 11, 1));
        expect(paths, [
          '/apps/reports/v1/me',
          '/apps/reports/v1/projects/public/reports/sales/cards/monthly/snapshots/snap-1/content',
          '/apps/reports/v1/me',
        ]);
      },
    );

    test('snapshot response identity must match the saved reference', () async {
      SharedPreferences.setMockInitialValues({});
      final paths = <String>[];
      final source = ReportsEmbedSource(
        api: ReportsApiAdapter(
          client: MockClient((request) async {
            paths.add(request.url.path);
            if (request.url.path.endsWith('/me')) {
              return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
            }
            return http.Response(
              jsonEncode({
                'id': 'snap-1',
                'project': 'different-project',
                'report': 'sales',
                'dataset_id': 'monthly',
                'captured_at': '2026-11-01T00:00:00Z',
                'total_rows': 0,
                'descriptor': {
                  'dataset_id': 'monthly',
                  'title': 'Other',
                  'can_view': true,
                  'fields': [],
                },
                'rows': [],
              }),
              200,
            );
          }),
          headersProvider: ({required mutation}) async => const {},
        ),
      );

      final result = await source.loadDocument(const {
        'kind': 'reports_embed',
        'report_id': 'sales',
        'project_slug': 'public',
        'report_slug': 'sales',
        'dataset_id': 'monthly',
        'mode': 'snapshot',
        'source': 'link',
        'snapshot_id': 'snap-1',
      }, trustedAccountId: 'reader');

      expect(result.state, ReportsEmbedState.unavailable);
      expect(result.page, isNull);
      expect(paths, [
        '/apps/reports/v1/me',
        '/apps/reports/v1/projects/public/reports/sales/cards/monthly/snapshots/snap-1/content',
      ]);
    });

    test('uploaded chart stores only the Reports owner item id', () async {
      SharedPreferences.setMockInitialValues({});
      final paths = <String>[];
      final id = '00000000-0000-4000-8000-000000000001';
      final api = ReportsApiAdapter(
        client: MockClient((request) async {
          paths.add(request.url.path);
          if (request.url.path.endsWith('/me')) {
            return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
          }
          expect(request.method, 'POST');
          expect(request.url.path, '/apps/reports/v1/projects/public/items');
          return http.Response(
            jsonEncode({
              'item': {
                'id': id,
                'project': 'public',
                'report_slug': 'upload-1',
                'dataset_id': 'primary',
                'embed_url':
                    '/projects/public/showcase/upload-1/cards/primary/embed',
              },
            }),
            201,
          );
        }),
        headersProvider: ({required mutation}) async => const {},
      );
      final source = ReportsEmbedSource(
        api: api,
        cache: PreferencesReportsPrivateCache(
          preferences: SharedPreferences.getInstance,
        ),
      );

      final result = await source.uploadRows(
        project: 'public',
        title: 'Uploaded table',
        templateId: 'bar',
        templateVersion: 2,
        mapping: const {'label': 'name', 'value': 'sales'},
        config: const {},
        rows: const [
          {'name': 'Jan', 'sales': 7},
        ],
        idempotencyKey: 'upload-request',
      );

      expect(result.toDocumentFields(), {
        'report_id': id,
        'project_slug': 'public',
        'report_slug': 'upload-1',
        'dataset_id': 'primary',
        'mode': 'live',
        'source': 'upload',
      });
      expect(paths, [
        '/apps/reports/v1/me',
        '/apps/reports/v1/me',
        '/apps/reports/v1/projects/public/items',
        '/apps/reports/v1/me',
      ]);
    });

    test(
      'upload rejects an owner embed URL that disagrees with identity fields',
      () async {
        final source = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((request) async {
              if (request.url.path.endsWith('/me')) {
                return http.Response(
                  jsonEncode({'user_uuid_id': 'reader'}),
                  200,
                );
              }
              return http.Response(
                jsonEncode({
                  'item': {
                    'id': '00000000-0000-4000-8000-000000000001',
                    'project': 'public',
                    'report_slug': 'upload-1',
                    'dataset_id': 'primary',
                    'embed_url':
                        '/projects/public/showcase/other-report/cards/primary/embed',
                  },
                }),
                201,
              );
            }),
            headersProvider: ({required mutation}) async => const {},
          ),
        );

        await expectLater(
          source.uploadRows(
            project: 'public',
            title: 'Uploaded table',
            templateId: 'bar',
            templateVersion: 2,
            mapping: const {'label': 'name'},
            config: const {},
            rows: const [
              {'name': 'Jan'},
            ],
            idempotencyKey: 'upload-request',
          ),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'live cache is shown offline only for the signed-in Reports account',
      () async {
        SharedPreferences.setMockInitialValues({});
        var offline = false;
        final api = ReportsApiAdapter(
          client: MockClient((request) async {
            if (request.url.path.endsWith('/me')) {
              return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
            }
            if (offline) return http.Response('{"error":"offline"}', 503);
            if (request.url.path.endsWith('/reports/sales')) {
              return http.Response(
                jsonEncode({
                  'project': 'public',
                  'report': 'sales',
                  'title': 'Sales',
                  'datasets': [
                    {
                      'dataset_id': 'monthly',
                      'title': 'Monthly',
                      'can_view': true,
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'dataset_id': 'monthly',
                'title': 'Monthly',
                'can_view': true,
                'rows': [
                  {'sales': 11},
                ],
                'offset': 0,
                'limit': 5000,
                'total_rows': 1,
              }),
              200,
            );
          }),
          headersProvider: ({required mutation}) async => const {},
        );
        final source = ReportsEmbedSource(
          api: api,
          cache: PreferencesReportsPrivateCache(
            preferences: SharedPreferences.getInstance,
          ),
          hasStoredViewerSession: () async => true,
        );
        const item = {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'live',
          'source': 'link',
        };

        final online = await source.loadDocument(
          item,
          trustedAccountId: 'reader',
        );
        offline = true;
        final cached = await source.loadDocument(
          item,
          trustedAccountId: 'reader',
        );

        expect(online.state, ReportsEmbedState.readable);
        expect(cached.state, ReportsEmbedState.offline);
        expect(cached.page?.rows, [
          {'sales': 11},
        ]);
        expect(cached.cachedAt, isNotNull);
      },
    );

    test(
      'offline cache is scoped to the trusted account after restart',
      () async {
        SharedPreferences.setMockInitialValues({});
        final cache = PreferencesReportsPrivateCache(
          preferences: SharedPreferences.getInstance,
        );
        const item = {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'live',
          'source': 'link',
        };
        final onlineSource = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((request) async {
              if (request.url.path.endsWith('/me')) {
                return http.Response(
                  jsonEncode({'user_uuid_id': 'reader-a'}),
                  200,
                );
              }
              if (request.url.path.endsWith('/reports/sales')) {
                return http.Response(
                  jsonEncode({
                    'project': 'public',
                    'report': 'sales',
                    'title': 'Sales',
                    'datasets': [
                      {
                        'dataset_id': 'monthly',
                        'title': 'Monthly',
                        'can_view': true,
                      },
                    ],
                  }),
                  200,
                );
              }
              return http.Response(
                jsonEncode({
                  'dataset_id': 'monthly',
                  'title': 'Monthly',
                  'can_view': true,
                  'rows': [
                    {'sales': 11},
                  ],
                  'offset': 0,
                  'limit': 5000,
                  'total_rows': 1,
                }),
                200,
              );
            }),
            headersProvider: ({required mutation}) async => const {},
          ),
          cache: cache,
        );
        expect(
          (await onlineSource.loadDocument(
            item,
            trustedAccountId: 'reader-a',
          )).state,
          ReportsEmbedState.readable,
        );

        final offlineSource = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((_) async => http.Response('{}', 503)),
            headersProvider: ({required mutation}) async => const {},
          ),
          cache: cache,
          hasStoredViewerSession: () async => true,
        );
        final sameAccount = await offlineSource.loadDocument(
          item,
          trustedAccountId: 'reader-a',
        );
        final otherAccount = await offlineSource.loadDocument(
          item,
          trustedAccountId: 'reader-b',
        );
        expect(sameAccount.state, ReportsEmbedState.offline);
        expect(otherAccount.state, ReportsEmbedState.unavailable);
        expect(otherAccount.page, isNull);
      },
    );

    test(
      'account switch during a fetch discards the result and private cache',
      () async {
        SharedPreferences.setMockInitialValues({});
        var meCalls = 0;
        final api = ReportsApiAdapter(
          client: MockClient((request) async {
            if (request.url.path.endsWith('/me')) {
              meCalls++;
              return http.Response(
                jsonEncode({
                  'user_uuid_id': meCalls == 1 ? 'reader-a' : 'reader-b',
                }),
                200,
              );
            }
            if (request.url.path.endsWith('/reports/sales')) {
              return http.Response(
                jsonEncode({
                  'project': 'public',
                  'report': 'sales',
                  'title': 'Sales',
                  'datasets': [
                    {
                      'dataset_id': 'monthly',
                      'title': 'Monthly',
                      'can_view': true,
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'dataset_id': 'monthly',
                'title': 'Monthly',
                'can_view': true,
                'rows': [
                  {'sales': 11},
                ],
                'offset': 0,
                'limit': 5000,
                'total_rows': 1,
              }),
              200,
            );
          }),
          headersProvider: ({required mutation}) async => const {},
        );
        final preferences = await SharedPreferences.getInstance();
        final source = ReportsEmbedSource(
          api: api,
          cache: PreferencesReportsPrivateCache(
            preferences: SharedPreferences.getInstance,
          ),
        );

        final result = await source.loadDocument(const {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'live',
          'source': 'link',
        }, trustedAccountId: 'reader-a');

        expect(result.state, ReportsEmbedState.signInRequired);
        expect(result.page, isNull);
        // The card can still open the report at its canonical address.
        expect(
          result.openInReportsUrl,
          'https://reports.asodya.com/v1/menu/public/sales/monthly',
        );
        expect(meCalls, 2);
        expect(
          preferences.getKeys().where(
            (key) => key.startsWith('annotations.reports.restricted.v1.'),
          ),
          isEmpty,
        );
      },
    );

    test(
      'guest fallback renders public showcase cards when unauthenticated without writing private cache, and hydrates snapshot visual templates',
      () async {
        SharedPreferences.setMockInitialValues({});
        final requests = <String>[];
        final source = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((request) async {
              requests.add(request.url.path);
              if (request.url.path ==
                  '/apps/reports/v1/projects/public/showcase/sales') {
                return http.Response(
                  jsonEncode({
                    'project': 'public',
                    'report': 'sales',
                    'title': 'Sales',
                    'description': 'Monthly sales',
                    'period': {'start': '2026-11-01', 'end': '2026-11-30'},
                    'can_view': true,
                    'cards': [
                      {
                        'dataset_id': 'monthly',
                        'title': 'Monthly sales',
                        'visibility': 'public',
                        'data_tier': 'real',
                        'can_view': true,
                        'descriptor': {
                          'dataset_id': 'monthly',
                          'title': 'Monthly sales',
                          'data_tier': 'real',
                          'visibility': 'public',
                          'can_view': true,
                          'fields': [
                            {
                              'name': 'month',
                              'label': 'Month',
                              'type': 'string',
                              'role': 'dimension',
                            },
                            {
                              'name': 'sales',
                              'label': 'Sales',
                              'type': 'integer',
                              'role': 'measure',
                            },
                          ],
                          'filters': [],
                        },
                      },
                    ],
                  }),
                  200,
                );
              }
              if (request.url.path ==
                  '/apps/reports/v1/projects/public/showcase/sales/cards/monthly') {
                return http.Response(
                  jsonEncode({
                    'dataset_id': 'monthly',
                    'title': 'Monthly sales',
                    'data_tier': 'real',
                    'visibility': 'public',
                    'can_view': true,
                    'fields': [
                      {
                        'name': 'month',
                        'label': 'Month',
                        'type': 'string',
                        'role': 'dimension',
                      },
                      {
                        'name': 'sales',
                        'label': 'Sales',
                        'type': 'integer',
                        'role': 'measure',
                      },
                    ],
                    'filters': [],
                    'rows': [
                      {'month': 'Jan', 'sales': 42},
                    ],
                    'offset': 0,
                    'limit': 5000,
                    'total_rows': 1,
                  }),
                  200,
                );
              }
              if (request.url.path ==
                  '/apps/reports/v1/projects/public/showcase/private-report') {
                return http.Response(
                  jsonEncode({
                    'project': 'public',
                    'report': 'private-report',
                    'title': 'Protected',
                    'description': '',
                    'can_view': true,
                    'cards': [],
                  }),
                  200,
                );
              }
              if (request.url.path ==
                  '/apps/reports/v1/projects/public/showcase/private-report/cards/gated') {
                return http.Response('{"error":"login_required"}', 401);
              }
              throw StateError('Unexpected request: ${request.url.path}');
            }),
            headersProvider: ({required mutation}) async => const {},
          ),
          cache: PreferencesReportsPrivateCache(
            preferences: SharedPreferences.getInstance,
          ),
        );

        final guestPublic = await source.loadDocument(const {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'live',
          'source': 'link',
        });
        expect(guestPublic.state, ReportsEmbedState.readable);
        expect(guestPublic.reportView?.period?.start, '2026-11-01');
        expect(guestPublic.reportView?.period?.end, '2026-11-30');
        expect(guestPublic.page?.rows.single['sales'], 42);
        expect(
          requests,
          contains(
            '/apps/reports/v1/projects/public/showcase/sales/cards/monthly',
          ),
        );
        final preferences = await SharedPreferences.getInstance();
        expect(
          preferences.getKeys().where(
            (key) => key.startsWith('annotations.reports.restricted.v1.'),
          ),
          isEmpty,
        );

        final guestGated = await source.loadDocument(const {
          'kind': 'reports_embed',
          'report_id': 'private-report',
          'project_slug': 'public',
          'report_slug': 'private-report',
          'dataset_id': 'gated',
          'mode': 'live',
          'source': 'link',
        });
        expect(guestGated.state, ReportsEmbedState.signInRequired);
        expect(guestGated.page, isNull);
      },
    );

    test(
      'snapshot embed preserves visual binding and resolves published visual template',
      () async {
        SharedPreferences.setMockInitialValues({});
        final source = ReportsEmbedSource(
          api: ReportsApiAdapter(
            client: MockClient((request) async {
              if (request.url.path == '/apps/reports/v1/me') {
                return http.Response(
                  jsonEncode({'user_uuid_id': 'reader-1'}),
                  200,
                );
              }
              if (request.url.path ==
                  '/apps/reports/v1/projects/public/reports/sales/cards/monthly/snapshots/snap-v/content') {
                return http.Response(
                  jsonEncode({
                    'id': 'snap-v',
                    'project': 'public',
                    'report': 'sales',
                    'dataset_id': 'monthly',
                    'title': 'Monthly Sales',
                    'captured_at': '2026-12-08T00:00:00Z',
                    'captured_by': 'reader-1',
                    'total_rows': 1,
                    'open_in_reports_url':
                        'https://reports.asodya.com/v1/menu/public/sales/monthly',
                    'descriptor': {
                      'dataset_id': 'monthly',
                      'title': 'Monthly Sales',
                      'data_tier': 'real',
                      'visibility': 'public',
                      'can_view': true,
                      'fields': [
                        {
                          'name': 'month',
                          'label': 'Month',
                          'type': 'string',
                          'role': 'dimension',
                        },
                        {
                          'name': 'sales',
                          'label': 'Sales',
                          'type': 'integer',
                          'role': 'measure',
                        },
                      ],
                      'filters': [],
                    },
                    'visual': {
                      'template': 'horizontal-bars',
                      'version': 2,
                      'mapping': {
                        'category': ['month'],
                        'value': ['sales'],
                      },
                    },
                    'rows': [
                      {'month': 'Jan', 'sales': 19},
                    ],
                  }),
                  200,
                );
              }
              if (request.url.path ==
                  '/apps/reports/v1/projects/public/templates') {
                return http.Response(
                  jsonEncode({
                    'templates': [
                      {
                        'template_id': 'horizontal-bars',
                        'version': 2,
                        'kind': 'chart',
                        'visual': 'horizontal_bar',
                        'title': 'Horizontal Bars',
                        'slots': [
                          {
                            'slot_name': 'category',
                            'role': 'dimension',
                            'is_required': true,
                            'min_count': 1,
                            'max_count': 1,
                            'accepted_types': ['string'],
                          },
                          {
                            'slot_name': 'value',
                            'role': 'measure',
                            'is_required': true,
                            'min_count': 1,
                            'max_count': 1,
                            'accepted_types': ['integer'],
                          },
                        ],
                        'options': [],
                      },
                    ],
                  }),
                  200,
                );
              }
              throw StateError('Unexpected request: ${request.url.path}');
            }),
            headersProvider: ({required mutation}) async => const {},
          ),
          cache: PreferencesReportsPrivateCache(
            preferences: SharedPreferences.getInstance,
          ),
        );

        final snapshotData = await source.loadDocument(const {
          'kind': 'reports_embed',
          'report_id': 'sales',
          'project_slug': 'public',
          'report_slug': 'sales',
          'dataset_id': 'monthly',
          'mode': 'snapshot',
          'snapshot_id': 'snap-v',
          'source': 'link',
        }, trustedAccountId: 'reader-1');
        expect(snapshotData.state, ReportsEmbedState.readable);
        expect(snapshotData.page?.visualTemplate?.version, 2);
        expect(snapshotData.page?.visualTemplate?.visual, 'horizontal_bar');
      },
    );
  });
}
