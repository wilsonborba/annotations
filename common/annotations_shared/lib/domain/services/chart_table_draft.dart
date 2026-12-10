import 'reports_chart_data.dart';

/// Editable chart-source data. It remains a draft until Reports validates and
/// stores the chart through the existing owner-scoped creation endpoint.
enum ChartColumnType { text, number, date, percentage }

final class ChartTableDraft {
  ChartTableDraft({ReportsChartSourceTable? source}) {
    sourceId =
        source?.selectionId ?? 'draft-${DateTime.now().microsecondsSinceEpoch}';
    if (source == null) {
      headers.addAll(['Category', 'Value']);
      types.addAll([ChartColumnType.text, ChartColumnType.number]);
      cells.addAll([
        ['', ''],
        ['', ''],
        ['', ''],
      ]);
    } else {
      headers.addAll(source.columns.map((column) => column.name));
      types.addAll(
        source.columns.map(
          (column) =>
              ChartColumnType.values
                  .where((type) => type.name == column.editorType)
                  .firstOrNull ??
              (column.type == 'integer' || column.type == 'float'
                  ? ChartColumnType.number
                  : ChartColumnType.text),
        ),
      );
      cells.addAll(
        source.editorCells?.map((row) => List<String>.from(row)) ??
            source.rows.map(
              (row) =>
                  headers.map((name) => row[name]?.toString() ?? '').toList(),
            ),
      );
    }
  }
  late final String sourceId;
  final headers = <String>[];
  final types = <ChartColumnType>[];
  final cells = <List<String>>[];

  void addRow() {
    if (cells.length >= 1000) throw const FormatException('At most 1000 rows.');
    cells.add(List.filled(headers.length, '', growable: true));
  }

  void addColumn() {
    if (headers.length >= 52) {
      throw const FormatException('At most 52 columns.');
    }
    var number = headers.length + 1;
    while (headers.contains('Column $number')) {
      number++;
    }
    headers.add('Column $number');
    types.add(ChartColumnType.text);
    for (final row in cells) {
      row.add('');
    }
  }

  static String columnLabel(int index) {
    var result = '', value = index + 1;
    while (value > 0) {
      value--;
      result = String.fromCharCode(65 + value % 26) + result;
      value ~/= 26;
    }
    return result;
  }

  ReportsChartSourceTable toTable(String name) {
    final names = headers.map((value) => value.trim()).toList();
    if (names.any((value) => value.isEmpty) ||
        names.toSet().length != names.length) {
      throw const FormatException('Column names must be nonempty and unique.');
    }
    final rows = <Map<String, Object?>>[];
    for (var r = 0; r < cells.length; r++) {
      if (cells[r].every((value) => value.trim().isEmpty)) continue;
      final row = <String, Object?>{};
      for (var c = 0; c < names.length; c++) {
        final value = cells[r][c].trim();
        Object? parsed = value.isEmpty ? null : value;
        if (value.isNotEmpty) {
          switch (types[c]) {
            case ChartColumnType.text:
              break;
            case ChartColumnType.number:
            case ChartColumnType.percentage:
              final number = num.tryParse(
                value.replaceFirst(RegExp(r'%$'), ''),
              );
              if (number == null || !number.isFinite) {
                throw FormatException(
                  'Cell ${columnLabel(c)}${r + 1} needs a finite number.',
                );
              }
              parsed = types[c] == ChartColumnType.percentage
                  ? number / 100
                  : number;
            case ChartColumnType.date:
              final date = DateTime.tryParse(value);
              if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value) ||
                  date == null ||
                  date.toIso8601String().substring(0, 10) != value) {
                throw FormatException(
                  'Cell ${columnLabel(c)}${r + 1} needs a date (YYYY-MM-DD).',
                );
              }
          }
        }
        row[names[c]] = parsed;
      }
      rows.add(row);
    }
    if (rows.isEmpty) {
      throw const FormatException('Enter at least one data row.');
    }
    // The existing Reports owner endpoint infers schema from the first row.
    // Do not advertise a numeric mapping that that endpoint would reject.
    for (var c = 0; c < names.length; c++) {
      if ((types[c] == ChartColumnType.number ||
              types[c] == ChartColumnType.percentage) &&
          rows.first[names[c]] == null) {
        throw FormatException(
          'The first data row needs a number in ${columnLabel(c)}.',
        );
      }
    }
    final columns = [
      for (var c = 0; c < names.length; c++)
        ReportsChartSourceColumn(
          name: names[c],
          editorType: types[c].name,
          type:
              types[c] == ChartColumnType.number ||
                  types[c] == ChartColumnType.percentage
              ? 'float'
              : 'string',
        ),
    ];
    validateReportsChartPayload(mapping: {'source': names.first}, rows: rows);
    return ReportsChartSourceTable(
      fileId: sourceId,
      selectionId: sourceId,
      name: name.trim().isEmpty ? 'New table' : name.trim(),
      columns: columns,
      rows: rows,
      editorCells: List.unmodifiable(
        cells.map((row) => List<String>.unmodifiable(row)),
      ),
    );
  }
}
