import 'dart:convert';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/reports_card_reference.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'period selection rejects partial, impossible and reversed date ranges',
    () {
      expect(
        ReportsPeriodSelection.fromFields('day', '2026-02-30', '2026-03-01'),
        isNull,
      );
      expect(
        ReportsPeriodSelection.fromFields('day', '2026-03-02', '2026-03-01'),
        isNull,
      );
      expect(
        ReportsPeriodSelection.fromFields('day', null, '2026-03-01'),
        isNull,
      );
      expect(
        ReportsPeriodSelection.fromFields(
          'day',
          '2028-02-29',
          '2028-03-01',
        )?.from,
        '2028-02-29',
      );
    },
  );
  test(
    'preview and capture use identical dates while saved snapshot keeps the v1 note contract',
    () async {
      SharedPreferences.setMockInitialValues({});
      final selected = ReportsPeriodSelection.fromFields(
        'day',
        '2026-01-01',
        '2026-01-31',
      )!;
      final reference = ReportsCardReference.fromFields(
        project: 'work',
        report: 'sales',
        dataset: 'daily',
        period: selected,
      )!;
      final requests = <http.Request>[];
      const snapshot = '11111111-1111-4111-8111-111111111111';
      final descriptor = {
        'dataset_id': 'daily',
        'title': 'Daily sales',
        'can_view': true,
        'fields': [
          {'name': 'day', 'type': 'date', 'role': 'dimension'},
          {'name': 'sales', 'type': 'integer', 'role': 'measure'},
        ],
        'filters': [
          {'field': 'day', 'type': 'date'},
        ],
        'meta': {
          'period_start': selected.from,
          'period_end': selected.to,
          'freshness_mode': 'snapshot',
        },
      };
      final rows = [
        {'day': '2026-01-12', 'sales': 12},
      ];
      final source = ReportsEmbedSource(
        api: ReportsApiAdapter(
          headersProvider: ({required mutation}) async => const {},
          client: MockClient((request) async {
            requests.add(request);
            Object data;
            final path = request.url.path;
            if (path.endsWith('/me')) {
              data = {'user_uuid_id': 'reader'};
            } else if (path.endsWith('/reports/sales')) {
              data = {
                'project': 'work',
                'report': 'sales',
                'datasets': [descriptor],
              };
            } else if (path.endsWith('/datasets/daily')) {
              data = {
                ...descriptor,
                'rows': rows,
                'total_rows': 1,
                'offset': 0,
                'limit': 5000,
              };
            } else if (path.endsWith('/snapshots')) {
              data = {
                'id': snapshot,
                'project': 'work',
                'report': 'sales',
                'dataset_id': 'daily',
                'captured_at': '2026-12-10T00:00:00Z',
              };
            } else if (path.endsWith('/content')) {
              data = {
                'id': snapshot,
                'project': 'work',
                'report': 'sales',
                'dataset_id': 'daily',
                'descriptor': descriptor,
                'rows': rows,
                'total_rows': 1,
                'captured_at': '2026-12-10T00:00:00Z',
              };
            } else {
              throw StateError('Unexpected request');
            }
            return http.Response(
              jsonEncode(data),
              request.method == 'POST' ? 201 : 200,
            );
          }),
        ),
      );
      final preview = await source.previewReport(reference);
      expect(preview.canRender, isTrue);
      final saved = await source.captureSnapshot(
        reference: reference,
        reportId: 'sales',
        source: 'link',
      );
      final fields = saved.toDocumentFields();
      expect(fields.keys.toSet(), {
        'report_id',
        'project_slug',
        'report_slug',
        'dataset_id',
        'mode',
        'source',
        'snapshot_id',
        'captured_at',
      });
      for (final request in requests.where(
        (r) =>
            r.url.path.endsWith('/datasets/daily') ||
            r.url.path.endsWith('/snapshots'),
      )) {
        expect(request.url.queryParameters['f.day.from'], selected.from);
        expect(request.url.queryParameters['f.day.to'], selected.to);
      }
      final reopened = await source.loadDocument({
        'kind': 'reports_embed',
        ...fields,
      }, trustedAccountId: 'reader');
      expect(reopened.canRender, isTrue);
      expect(reopened.descriptor?.meta?.periodStart, selected.from);
      expect(reopened.descriptor?.meta?.periodEnd, selected.to);
      expect(reopened.page?.rows, preview.page?.rows);
    },
  );
}
