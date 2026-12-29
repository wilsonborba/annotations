import 'package:annotations_shared/domain/services/preferences.dart';
import 'package:annotations_shared/domain/services/chart_table_draft.dart';
import 'package:annotations_shared/presentation/frontend/components/theme.dart';
import 'package:annotations_shared/domain/models/reports_embed_data.dart';
import 'package:annotations_shared/domain/services/reports_embed_source.dart';
import 'package:annotations_shared/presentation/frontend/components/reports_create_dialog.dart';
import 'package:annotations_shared/domain/services/reports_chart_data.dart';
import 'package:annotations_shared/presentation/frontend/components/chart_table_page.dart';
import 'package:annotations_shared/presentation/frontend/components/scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixtures.dart';
import 'design_goldens_test.dart' show loadAppFonts;
import 'package:reports_view/reports_view.dart' show DatasetPage;

void main() {
  setUpAll(loadAppFonts);
  for (final locale in ['en', 'pt-BR']) {
    for (final size in [
      const Size(1280, 720),
      const Size(1280, 480),
      const Size(800, 480),
    ]) {
      testWidgets(
        'compact $locale spreadsheet exposes full selected value at $size',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final draft = ChartTableDraft();
          final full =
              'A long selected cell value remains accessible without clipping its only editor';
          draft.cells[0][0] = full;
          draft.format([(0, 0)], 'color', '#DC2626FF');
          await tester.pumpWidget(
            AppScope(
              preferences: Preferences()..locale = locale,
              service: fixtureService(),
              child: MaterialApp(
                theme: appTheme(Brightness.dark),
                home: ChartTablePage(
                  standalone: true,
                  initialItem: draft.toItem(id: 'long-value'),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final value = tester.widget<TextField>(
            find.byKey(const Key('table-cell-value')),
          );
          expect(value.controller!.text, full);
          expect(
            tester.getTopLeft(find.byKey(const Key('chart-column-0'))).dy,
            lessThan(size.width >= 1000 ? 200 : 260),
          );
          await tester.enterText(
            find.byKey(const Key('table-cell-value')),
            'Edited via full-value editor',
          );
          final grid = tester.widget<TextField>(
            find.descendant(
              of: find.byKey(const Key('chart-cell-0-0')),
              matching: find.byType(TextField),
            ),
          );
          expect(grid.controller!.text, 'Edited via full-value editor');
          await tester.pump();
          final visible = tester.widget<Text>(
            find.byKey(const Key('chart-cell-display-0-0')),
          );
          expect(visible.style!.color, const Color(0xffDC2626));
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
  testWidgets(
    'manual table edits values, navigates cells and returns typed rows',
    (tester) async {
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      ReportsChartSourceTable? saved;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    saved = await showChartTablePage(context);
                  },
                  child: const Text('Open table'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open table'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('chart-table-add-row')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('chart-table-add-column')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('chart-cell-0-0')),
        'January',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final next = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const Key('chart-cell-0-1')),
          matching: find.byType(TextField),
        ),
      );
      expect(next.focusNode!.hasFocus, isTrue);
      await tester.enterText(find.byKey(const Key('chart-cell-0-1')), '47');
      await tester.tap(find.byKey(const Key('chart-table-confirm')));
      await tester.pumpAndSettle();
      expect(saved!.rows, [
        {'Category': 'January', 'Value': 47, 'Column 3': null},
      ]);
    },
  );
  testWidgets(
    'Linux retains quick entry and opens manual data editing explicitly',
    (tester) async {
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showReportsCreateDialog(
                    context,
                    projectName: 'Charts',
                    templates: const [],
                    tables: const [],
                    create: ({required item, required operationKey}) async =>
                        throw StateError('not submitted'),
                  ),
                  child: const Text('Quick chart'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Quick chart'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byKey(const Key('reports-create-new-table')), findsOneWidget);
      await tester.tap(find.byKey(const Key('reports-create-new-table')));
      await tester.pumpAndSettle();
      expect(find.byType(ChartTablePage), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('chart-cell-0-0')),
        'January',
      );
      await tester.enterText(find.byKey(const Key('chart-cell-0-1')), '47');
      await tester.tap(find.byKey(const Key('chart-table-confirm')));
      await tester.pumpAndSettle();
      expect(find.byType(ChartTablePage), findsNothing);
      expect(
        find.byKey(const Key('reports-create-edit-table')),
        findsOneWidget,
      );
      expect(find.text('New table · 1'), findsOneWidget);
    },
    variant: TargetPlatformVariant({TargetPlatform.linux}),
  );

  testWidgets(
    'Android imports chart source while manual grid controls stay absent',
    (tester) async {
      final preferences = Preferences();
      addTearDown(preferences.dispose);
      final table = ReportsChartSourceTable(
        fileId: 'import',
        name: 'monthly.csv',
        columns: const [
          ReportsChartSourceColumn(name: 'month', type: 'string'),
          ReportsChartSourceColumn(name: 'sales', type: 'float'),
        ],
        rows: const [
          {'month': 'Jan', 'sales': 47},
        ],
      );
      final template = ReportsTemplateChoice.fromJson({
        'template_id': 'bar',
        'version': 1,
        'kind': 'chart',
        'visual': 'bar',
        'title': 'Bar',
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
            'accepted_types': ['float'],
          },
        ],
        'options': [],
      });
      Map<String, Object?>? submitted;
      var creates = 0, previews = 0;
      await tester.pumpWidget(
        AppScope(
          preferences: preferences,
          service: fixtureService(),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showReportsCreateDialog(
                    context,
                    projectName: 'Charts',
                    templates: [template],
                    tables: const [],
                    importTables: () async => [table],
                    preview: (reference) async {
                      if (previews++ == 0) {
                        throw StateError('transient preview error');
                      }
                      final page = DatasetPage.fromJson({
                        'dataset_id': 'primary',
                        'title': 'Saved monthly chart',
                        'can_view': true,
                        'fields': [
                          {
                            'name': 'month',
                            'type': 'string',
                            'role': 'dimension',
                          },
                          {'name': 'sales', 'type': 'float', 'role': 'measure'},
                        ],
                        'rows': table.rows,
                        'offset': 0,
                        'limit': 100,
                        'total_rows': 1,
                        'lineage': {
                          'calculation_id': 'monthly',
                          'calculation_version': 1,
                          'calculated_at': '2026-12-10T00:00:00Z',
                        },
                      });
                      return ReportsEmbedData(
                        state: ReportsEmbedState.readable,
                        reference: null,
                        descriptor: page.descriptor,
                        page: page,
                      );
                    },
                    create: ({required item, required operationKey}) async {
                      submitted = item;
                      creates++;
                      return const ReportsEmbedReference(
                        reportId: 'chart',
                        projectSlug: 'charts',
                        reportSlug: 'monthly',
                        datasetId: 'primary',
                        mode: 'live',
                        source: 'upload',
                      );
                    },
                  ),
                  child: const Text('Quick chart'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Quick chart'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reports-create-full-editor')), findsNothing);
      await tester.tap(find.byKey(const Key('reports-create-import-table')));
      await tester.pumpAndSettle();
      for (final entry in {'category': 'month', 'value': 'sales'}.entries) {
        final picker = find.byKey(
          Key(
            'reports-create-slot-${template.selectionId}-import-${entry.key}',
          ),
        );
        await tester.ensureVisible(picker);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.tap(find.text(entry.value).last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('reports-create-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('reports-create-error')), findsOneWidget);
      await tester.tap(find.byKey(const Key('reports-create-submit')));
      await tester.pumpAndSettle();
      expect(find.text('Insert chart'), findsOneWidget);
      expect(creates, 1);
      expect(previews, 2);
      await tester.tap(find.byKey(const Key('reports-create-submit')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(submitted!['rows'], table.rows);
      expect(submitted!['mapping'], {'category': 'month', 'value': 'sales'});
      expect(find.byType(ChartTablePage), findsNothing);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );
  testWidgets(
    'imported column widths retain distinguishing values and long inactive cells ellipsize',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final draft = ChartTableDraft();
      draft.cells[0][0] = 'Acceptance row 100';
      draft.cells[1][0] = 'A much longer imported value ${'x' * 160}';
      await tester.pumpWidget(
        AppScope(
          preferences: Preferences(),
          service: fixtureService(),
          child: MaterialApp(
            theme: appTheme(Brightness.dark),
            home: ChartTablePage(
              standalone: true,
              initialItem: draft.toItem(id: 'widths'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final first = find.byKey(const Key('chart-cell-0-0'));
      final header = find.byKey(const Key('chart-header-0'));
      final width = tester.getSize(first).width;
      expect(width, greaterThan(160));
      expect(width, lessThanOrEqualTo(360));
      expect(tester.getSize(header).width, width);
      expect(tester.getTopLeft(header).dx, tester.getTopLeft(first).dx);
      final display = tester.widget<Text>(
        find.byKey(const Key('chart-cell-display-1-0')),
      );
      expect(display.overflow, TextOverflow.ellipsis);
      expect(display.maxLines, 1);
      await tester.tap(first);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const Key('chart-cell-0-1')),
          matching: find.byType(TextField),
        ),
      );
      expect(field.focusNode!.hasFocus, isTrue);
      await tester.enterText(find.byKey(const Key('chart-cell-0-1')), '47');
      await tester.pump();
      await tester.tap(find.byKey(const Key('chart-cell-1-0')));
      await tester.pump();
      final value = tester.widget<TextField>(
        find.byKey(const Key('table-cell-value')),
      );
      expect(value.controller!.text, draft.cells[1][0]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ChartTablePage fits compact 360px phone viewport without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final draft = ChartTableDraft();
    await tester.pumpWidget(
      AppScope(
        preferences: Preferences(),
        service: fixtureService(),
        child: MaterialApp(
          theme: appTheme(Brightness.dark),
          home: ChartTablePage(
            standalone: true,
            initialItem: draft.toItem(id: 'mobile-table'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ChartTablePage), findsOneWidget);
    expect(find.byKey(const Key('table-cell-value')), findsOneWidget);
    expect(find.byKey(const Key('chart-table-add-row')), findsOneWidget);
    expect(find.byKey(const Key('chart-table-add-column')), findsOneWidget);
    expect(find.byKey(const Key('chart-table-confirm')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
