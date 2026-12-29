import 'dart:convert';
import 'dart:typed_data';

import 'package:annotations_shared/domain/services/reports_chart_data.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reuses the CSV parser and preserves typed values and row order', () {
    final table = ReportsChartSourceTable.parse(
      fileId: 'csv-1',
      name: 'sales.csv',
      bytes: Uint8List.fromList(
        utf8.encode('month,sales,area\nJan,12,west\nFeb,14,east\n'),
      ),
    );
    expect(table.name, 'sales.csv');
    expect(table.columns.map((column) => (column.name, column.type)), [
      ('month', 'string'),
      ('sales', 'integer'),
      ('area', 'string'),
    ]);
    expect(table.rows, [
      {'month': 'Jan', 'sales': 12, 'area': 'west'},
      {'month': 'Feb', 'sales': 14, 'area': 'east'},
    ]);
  });

  test('rejects duplicate or empty headers and oversized row sets', () {
    ReportsChartSourceTable parse(String value) =>
        ReportsChartSourceTable.parse(
          fileId: 'csv-1',
          name: 'bad.csv',
          bytes: Uint8List.fromList(utf8.encode(value)),
        );
    expect(() => parse('name,name\na,b\n'), throwsFormatException);
    expect(() => parse('name,\na,b\n'), throwsFormatException);
    final oversized = StringBuffer('value\n');
    for (var i = 0; i < 1001; i++) {
      oversized.writeln(i);
    }
    expect(() => parse(oversized.toString()), throwsFormatException);
  });

  test('validates the parsed payload byte and row limits', () {
    expect(
      () => validateReportsChartPayload(
        mapping: const {'value': 'amount'},
        rows: [
          for (var i = 0; i < 1001; i++) {'amount': i},
        ],
      ),
      throwsFormatException,
    );
    expect(
      () => validateReportsChartPayload(
        mapping: const {'value': 'amount'},
        rows: [
          {'amount': List.filled(1_048_576, 'x').join()},
        ],
      ),
      throwsFormatException,
    );
  });

  test('parses UTF-8 BOM, semicolon/tab delimiters, currency, percent, and placeholders', () {
    final semi = ReportsChartSourceTable.parse(
      fileId: 'csv-semi',
      name: 'vendas.csv',
      bytes: Uint8List.fromList(
        utf8.encode(
          '\uFEFFmonth;revenue;margin;items\n'
          'Jan;R\$ 1.250,50;45%;10\n'
          'Feb;R\$ 980,25;12,5%;-\n'
          'Mar;\$2,100.00;N/A;15\n',
        ),
      ),
    );
    expect(semi.columns.map((c) => (c.name, c.type)), [
      ('month', 'string'),
      ('revenue', 'float'),
      ('margin', 'float'),
      ('items', 'integer'),
    ]);
    expect(semi.rows[0]['revenue'], closeTo(1250.5, 0.001));
    expect(semi.rows[0]['margin'], closeTo(0.45, 0.001));
    expect(semi.rows[1]['margin'], closeTo(0.125, 0.001));
    expect(semi.rows[1]['items'], isNull);
    expect(semi.rows[2]['revenue'], closeTo(2100.0, 0.001));
    expect(semi.rows[2]['margin'], isNull);

    final tsv = ReportsChartSourceTable.parse(
      fileId: 'csv-tsv',
      name: 'metrics.csv',
      bytes: Uint8List.fromList(
        utf8.encode('label\tscore\nAlpha\t88.5\nBeta\t91.0\n'),
      ),
    );
    expect(tsv.columns.map((c) => (c.name, c.type)), [
      ('label', 'string'),
      ('score', 'float'),
    ]);
    expect(tsv.rows[1]['score'], closeTo(91.0, 0.001));
  });
}
