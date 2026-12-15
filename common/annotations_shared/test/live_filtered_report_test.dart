import 'dart:convert';
import 'dart:io';
import 'package:annotations_shared/dal/local/sqlite_note_store.dart';
import 'package:annotations_shared/dal/remote/reports_api_adapter.dart';
import 'package:annotations_shared/domain/models/note_document.dart';
import 'package:annotations_shared/domain/services/chart_table_draft.dart';
import 'package:annotations_shared/domain/services/editor_rules.dart';
import 'package:annotations_shared/domain/services/note_autosave.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:annotations_shared/presentation/frontend/handlers/paper_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:annotations_shared/presentation/frontend/handlers/attachment_handler.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const filtered = <String, Object?>{
  'id': 'filtered',
  'kind': 'reports_embed',
  'x': 0,
  'y': 0,
  'width': 480,
  'height': 320,
  'report_id': 'sales',
  'project_slug': 'work',
  'report_slug': 'sales',
  'dataset_id': 'daily',
  'mode': 'live',
  'source': 'link',
  'period_field': 'day',
  'period_from': '2026-01-01',
  'period_to': '2026-01-31',
};
NoteDocument document(int version, List<Map<String, Object?>> items) =>
    NoteDocument.fromJson({
      'page': {
        'width': 1000,
        'background': {'kind': 'blank'},
      },
      'items': items,
    }, schema: DocumentSchema('note-original', version));
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'explicit null period fields retain their new contract without filtering',
    () async {
      SharedPreferences.setMockInitialValues({});
      final nullable = {
        ...filtered,
        'period_field': null,
        'period_from': null,
        'period_to': null,
      };
      expect(
        const EditorRules().check(document(3, [nullable])).accepted,
        isTrue,
      );
      expect(
        requiredTypedSchemaVersion({
          'blocks': [nullable],
        }),
        2,
      );
      expect(requiredTypedSchemaVersion({'blocks': []}), 1);
      var datasetRequests = 0;
      final descriptor = {
        'dataset_id': 'daily',
        'title': 'Sales',
        'can_view': true,
        'fields': [
          {'name': 'sales', 'type': 'integer', 'role': 'measure'},
        ],
      };
      final source = ReportsEmbedSource(
        api: ReportsApiAdapter(
          headersProvider: ({required mutation}) async => {},
          client: MockClient((request) async {
            if (request.url.path.endsWith('/me')) {
              return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
            }
            if (request.url.path.endsWith('/reports/sales')) {
              return http.Response(
                jsonEncode({
                  'project': 'work',
                  'report': 'sales',
                  'datasets': [descriptor],
                }),
                200,
              );
            }
            if (request.url.path.endsWith('/datasets/daily')) {
              datasetRequests++;
              expect(
                request.url.queryParameters.keys.any(
                  (key) => key.startsWith('f.'),
                ),
                isFalse,
              );
              return http.Response(
                jsonEncode({
                  ...descriptor,
                  'rows': [
                    {'sales': 10},
                  ],
                  'total_rows': 1,
                  'offset': 0,
                  'limit': 5000,
                }),
                200,
              );
            }
            return http.Response('{}', 404);
          }),
        ),
        hasStoredViewerSession: () async => true,
      );
      expect(
        (await source.loadDocument(
          Map<String, dynamic>.from(nullable),
          trustedAccountId: 'reader',
        )).canRender,
        isTrue,
      );
      expect(datasetRequests, 1);
      expect(
        (await source.loadDocument(
          Map<String, dynamic>.from({...nullable, 'period_field': 'day'}),
          trustedAccountId: 'reader',
        )).canRender,
        isFalse,
      );
      expect(datasetRequests, 1);
    },
  );

  test(
    'inserting a live period upgrades atomically and undo retains its schema',
    () async {
      final root = await Directory.systemTemp.createTemp('filtered-insert-');
      final store = await SqliteNoteStore.open(root.path);
      final saver = NoteAutosave(store);
      final paper = PaperHandler(
        noteId: 'insert',
        document: document(1, []),
        autosave: saver,
      );
      final attachments = AttachmentHandler(paper: paper);
      expect(
        attachments.addStructuredCard({...filtered}, at: Offset.zero),
        isTrue,
      );
      expect(paper.document.schema.version, 3);
      expect(const EditorRules().check(paper.document).accepted, isTrue);
      paper.undo();
      expect(paper.document.schema.version, 3);
      expect((paper.document as PaperDocument).itemsJson, isEmpty);
      paper.redo();
      expect(paper.document.schema.version, 3);
      await saver.flush();
      expect((await store.load('insert'))!.schema.version, 3);
      attachments.dispose();
      await paper.close();
      paper.dispose();
      saver.dispose();
      await store.close();
      await root.delete(recursive: true);
    },
  );

  test(
    'v3 table editing, undo and SQLite reopen retain the same live filter',
    () async {
      final root = await Directory.systemTemp.createTemp('filtered-v3-');
      final store = await SqliteNoteStore.open(root.path);
      final saver = NoteAutosave(store);
      final paper = PaperHandler(
        noteId: 'mixed',
        document: document(3, [filtered]),
        autosave: saver,
      );
      final table = ChartTableDraft();
      table.cells[0] = ['January', '12'];
      await paper.saveStandaloneTable(table.toItem(id: 'table-one'));
      expect(paper.document.schema.version, 3);
      expect(const EditorRules().check(paper.document).accepted, isTrue);
      final edited = ChartTableDraft.fromItem(
        (paper.document as PaperDocument).itemsJson
            .where((e) => e['kind'] == 'table')
            .single,
      );
      edited.cells[0][1] = '24';
      await paper.saveStandaloneTable(edited.toItem(id: 'table-one'));
      paper.undo();
      expect(paper.document.schema.version, 3);
      paper.redo();
      await saver.flush();
      final saved = await store.load('mixed');
      expect(saved!.schema.version, 3);
      final items = (saved.document as PaperDocument).itemsJson;
      expect(items.where((e) => e['id'] == 'filtered').single, filtered);
      final chart = ChartTableDraft.standaloneSource(
        saved.document,
        items.where((e) => e['kind'] == 'table').single,
        'Stored v3 table',
      )!;
      expect(chart.rows.first['Value'], 24);
      expect(chart.rows.first['Category'], 'January');
      for (final old in [1, 2]) {
        expect(
          const EditorRules().check(document(old, [filtered])).accepted,
          isFalse,
        );
      }
      await paper.close();
      paper.dispose();
      saver.dispose();
      await store.close();
      await root.delete(recursive: true);
    },
  );
  test(
    'two reopened live periods refresh independently and keep scoped offline cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      var offline = false;
      var revision = 10;
      final requests = <http.Request>[];
      final descriptor = {
        'dataset_id': 'daily',
        'title': 'Sales',
        'can_view': true,
        'fields': [
          {'name': 'day', 'type': 'date', 'role': 'dimension'},
          {'name': 'sales', 'type': 'integer', 'role': 'measure'},
        ],
        'filters': [
          {'field': 'day', 'type': 'date'},
        ],
      };
      final source = ReportsEmbedSource(
        api: ReportsApiAdapter(
          headersProvider: ({required mutation}) async => {},
          client: MockClient((r) async {
            requests.add(r);
            if (offline) throw http.ClientException('offline');
            if (r.url.path.endsWith('/me')) {
              return http.Response(jsonEncode({'user_uuid_id': 'reader'}), 200);
            }
            if (r.url.path.endsWith('/reports/sales')) {
              return http.Response(
                jsonEncode({
                  'project': 'work',
                  'report': 'sales',
                  'datasets': [descriptor],
                }),
                200,
              );
            }
            if (r.url.path.endsWith('/datasets/daily')) {
              final month = r.url.queryParameters['f.day.from']!.substring(
                5,
                7,
              );
              return http.Response(
                jsonEncode({
                  ...descriptor,
                  'rows': [
                    {
                      'day': '2026-$month-12',
                      'sales': revision + (month == '02' ? 100 : 0),
                    },
                  ],
                  'offset': 0,
                  'limit': 5000,
                  'total_rows': 1,
                }),
                200,
              );
            }
            return http.Response('{}', 404);
          }),
        ),
        hasStoredViewerSession: () async => true,
      );
      final january = Map<String, dynamic>.from(
        jsonDecode(jsonEncode(filtered)) as Map,
      );
      final february = {
        ...january,
        'period_from': '2026-02-01',
        'period_to': '2026-02-28',
      };
      final jan = await source.loadDocument(
        january,
        trustedAccountId: 'reader',
      );
      final feb = await source.loadDocument(
        february,
        trustedAccountId: 'reader',
      );
      expect(jan.page!.rows.single['sales'], 10);
      expect(feb.page!.rows.single['sales'], 110);
      revision = 20;
      final fresh = await source.loadDocument(
        january,
        trustedAccountId: 'reader',
      );
      expect(fresh.page!.rows.single['sales'], 20);
      expect(fresh.reference!.period!.from, '2026-01-01');
      offline = true;
      final cached = await source.loadDocument(
        february,
        trustedAccountId: 'reader',
      );
      expect(cached.page!.rows.single['sales'], 110);
      expect(cached.reference!.period!.from, '2026-02-01');
      final calls = requests.length;
      expect(
        (await source.loadDocument({
          ...january,
          'period_to': 'invalid',
        }, trustedAccountId: 'reader')).canRender,
        isFalse,
      );
      expect(requests.length, calls);
      expect(
        requests
            .where((r) => r.url.path.endsWith('/datasets/daily'))
            .every((r) => r.url.queryParameters.containsKey('f.day.to')),
        isTrue,
      );
      await source.clearRestrictedCache();
    },
  );
}
