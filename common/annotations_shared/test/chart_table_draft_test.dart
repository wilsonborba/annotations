import 'package:annotations_shared/domain/services/chart_table_draft.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('number rejects a percent suffix while percentage converts it once', () {
    final draft = ChartTableDraft();
    draft.cells[0] = ['December', '25%'];
    draft.types[1] = ChartColumnType.number;
    expect(() => draft.toTable('Number'), throwsFormatException);
    draft.types[1] = ChartColumnType.percentage;
    expect(draft.toTable('Percentage').rows.first['Value'], .25);
    draft.cells[0][1] = '25';
    expect(draft.toTable('Percentage').rows.first['Value'], .25);
    draft.types[1] = ChartColumnType.number;
    expect(draft.toTable('Number').rows.first['Value'], 25);
  });
  test('typed manual chart table preserves values and validates cells', () {
    final draft = ChartTableDraft();
    draft.headers[0] = 'Month';
    draft.headers[1] = 'Sales';
    draft.cells[0] = ['January', '25'];
    draft.cells[1] = ['February', '47'];
    draft.addColumn();
    draft.headers[2] = 'Share';
    draft.types[2] = ChartColumnType.percentage;
    draft.cells[0][2] = '25%';
    draft.cells[1][2] = '50';
    final table = draft.toTable('Quarter');
    expect(table.rows, [
      {'Month': 'January', 'Sales': 25, 'Share': .25},
      {'Month': 'February', 'Sales': 47, 'Share': .5},
    ]);
    expect(table.columns[1].type, 'float');
    draft.cells[1][1] = 'not a number';
    expect(() => draft.toTable('Quarter'), throwsFormatException);
  });
  test(
    'dates, headers and first-row schema agree with Reports owner contract',
    () {
      final draft = ChartTableDraft();
      draft.types[0] = ChartColumnType.date;
      draft.cells[0] = ['2026-02-30', '12'];
      expect(() => draft.toTable('Dates'), throwsFormatException);
      draft.cells[0][0] = '2026-02-28';
      expect(draft.toTable('Dates').rows.first['Category'], '2026-02-28');
      draft.cells[0][1] = '';
      expect(() => draft.toTable('Dates'), throwsFormatException);
      draft.cells[0][1] = '12';
      draft.headers[1] = 'Category';
      expect(() => draft.toTable('Dates'), throwsFormatException);
      expect(ChartTableDraft.columnLabel(25), 'Z');
      expect(ChartTableDraft.columnLabel(26), 'AA');
    },
  );
  test(
    'row then column addition stays rectangular; draft types and text survive reopen',
    () {
      final draft = ChartTableDraft();
      draft.addRow();
      draft.addColumn();
      expect(
        draft.cells.every((row) => row.length == draft.headers.length),
        isTrue,
      );
      draft.types[0] = ChartColumnType.date;
      draft.types[1] = ChartColumnType.percentage;
      draft.cells[0] = ['2026-12-10', '25%', 'extra'];
      final first = draft.toTable('Typed source');
      final reopened = ChartTableDraft(source: first);
      expect(reopened.types[0], ChartColumnType.date);
      expect(reopened.types[1], ChartColumnType.percentage);
      expect(reopened.cells[0][1], '25%');
      expect(reopened.toTable('Typed source').rows, first.rows);
      reopened.addRow();
      reopened.addColumn();
      expect(reopened.toTable('Typed source').rows.first['Value'], .25);
    },
  );
}
