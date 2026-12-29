import 'dart:math' as math;

import 'reports_chart_data.dart';
import '../models/note_document.dart';

/// Editable chart-source data. It remains a draft until Reports validates and
/// stores the chart through the existing owner-scoped creation endpoint.
enum ChartColumnType { text, number, date, percentage }

final class ChartTableDraft {
  /// The same standalone source discovery used by the chart creation screen.
  static ReportsChartSourceTable? standaloneSource(
    NoteDocument document,
    Map<String, Object?> item,
    String fallbackName,
  ) {
    if (document is! OriginalDocument ||
        document.schema.version < 2 ||
        item['kind'] != 'table') {
      return null;
    }
    final name = '${item['title'] ?? ''}'.trim();
    return ChartTableDraft.fromItem(
      item,
    ).editableSource(name.isEmpty ? fallbackName : name);
  }

  ChartTableDraft({ReportsChartSourceTable? source, String? sourceId}) {
    this.sourceId =
        source?.selectionId ??
        sourceId ??
        'draft-${DateTime.now().microsecondsSinceEpoch}';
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
    for (var r = 0; r < cells.length; r++) {
      for (var c = 0; c < headers.length; c++) {
        final stored = source?.editorCellTypes;
        if (stored != null) {
          final type = ChartColumnType.values
              .where((t) => t.name == stored[r][c])
              .firstOrNull;
          if (type != null && type != types[c]) cellTypes['$r:$c'] = type;
        }
        final style = source?.editorStyles;
        if (style != null && style[r][c].isNotEmpty) {
          styles['$r:$c'] = Map.from(style[r][c]);
        }
      }
    }
  }
  factory ChartTableDraft.fromItem(Map<String, Object?> item) {
    final columns = (item['columns'] as List).cast<Map>();
    final rows = (item['rows'] as List).cast<Map>();
    final source = ReportsChartSourceTable(
      fileId: '${item['id']}',
      name: 'Table',
      columns: [
        for (final column in columns)
          ReportsChartSourceColumn(
            name: '${column['name']}',
            type: column['type'] == 'number' || column['type'] == 'percentage'
                ? 'float'
                : 'string',
            editorType: '${column['type']}',
          ),
      ],
      rows: const [],
      editorCells: [
        for (final row in rows)
          [
            for (final cell in (row['cells'] as List).cast<Map>())
              ((cell['spans'] as List).cast<Map>())
                  .map((span) => '${span['text']}')
                  .join(),
          ],
      ],
      editorCellTypes: [
        for (final row in rows)
          [
            for (final cell in (row['cells'] as List).cast<Map>())
              '${cell['type']}',
          ],
      ],
      editorStyles: [
        for (final row in rows)
          [
            for (final cell in (row['cells'] as List).cast<Map>())
              {
                for (final entry
                    in ((cell['spans'] as List).first as Map).entries)
                  if (entry.key != 'text') '${entry.key}': entry.value,
              },
          ],
      ],
    );
    return ChartTableDraft(source: source);
  }

  /// Leniently loads any raw CSV or Excel matrix, keeping messy/empty headers
  /// and ragged rows editable without throwing.
  factory ChartTableDraft.fromRawMatrix(
    List<List<String>> matrix, {
    String? sourceId,
  }) {
    final rawCols = matrix.fold<int>(0, (m, r) => math.max(m, r.length));
    final colCount = rawCols.clamp(1, 52);
    final rawHeader = matrix.isEmpty ? const <String>[] : matrix.first;
    final draft = ChartTableDraft(
      sourceId: sourceId ?? 'raw-${DateTime.now().microsecondsSinceEpoch}',
    );
    draft.headers
      ..clear()
      ..addAll([
        for (var c = 0; c < colCount; c++)
          c < rawHeader.length ? rawHeader[c].trim() : '',
      ]);
    final bodyRows = matrix.length <= 1
        ? const <List<String>>[]
        : matrix.skip(1).take(1000).toList(growable: false);
    draft.cells
      ..clear()
      ..addAll(
        bodyRows.isEmpty
            ? [List<String>.filled(colCount, '', growable: true)]
            : [
                for (final row in bodyRows)
                  [
                    for (var c = 0; c < colCount; c++)
                      c < row.length ? row[c] : '',
                  ],
              ],
      );
    draft.types
      ..clear()
      ..addAll([
        for (var c = 0; c < colCount; c++)
          _inferColumnType([for (final row in draft.cells) row[c]]),
      ]);
    return draft;
  }

  /// Leniently loads any raw CSV/XLSX matrix for chart creation, filling blank
  /// headers (`Column 1`, `Column 2`, ...) and deduplicating colliding headers
  /// so imperfect files load immediately without upload failures.
  factory ChartTableDraft.fromRawMatrixForChart(
    List<List<String>> matrix, {
    String? sourceId,
  }) {
    final draft = ChartTableDraft.fromRawMatrix(matrix, sourceId: sourceId);
    final used = <String>{};
    for (var c = 0; c < draft.headers.length; c++) {
      var base = draft.headers[c].trim();
      if (base.isEmpty) base = 'Column ${c + 1}';
      var candidate = base;
      var suffix = 2;
      while (!used.add(candidate.toLowerCase())) {
        candidate = '$base ($suffix)';
        suffix++;
      }
      draft.headers[c] = candidate;
    }
    return draft;
  }

  static ChartColumnType _inferColumnType(List<String> values) {
    final nonEmpty = [
      for (final v in values)
        if (v.trim().isNotEmpty && !isMissingNumericPlaceholder(v.trim()))
          v.trim(),
    ];
    if (nonEmpty.isEmpty) return ChartColumnType.text;
    if (nonEmpty.every((v) {
      if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v)) return false;
      final parsed = DateTime.tryParse(v);
      return parsed != null && parsed.toIso8601String().substring(0, 10) == v;
    })) {
      return ChartColumnType.date;
    }
    final parsedNums = [
      for (final v in nonEmpty) parseFlexibleChartNumber(v),
    ];
    if (parsedNums.every((n) => n != null)) {
      if (parsedNums.every((n) => n!.isPercent)) {
        return ChartColumnType.percentage;
      }
      return ChartColumnType.number;
    }
    return ChartColumnType.text;
  }

  late final String sourceId;
  final headers = <String>[];
  final types = <ChartColumnType>[];
  final cells = <List<String>>[];

  final cellTypes = <String, ChartColumnType>{};
  final styles = <String, Map<String, Object?>>{};

  ChartColumnType typeAt(int row, int column) =>
      cellTypes['$row:$column'] ?? types[column];
  Map<String, Object?> styleAt(int row, int column) =>
      styles['$row:$column'] ?? const {};
  void setType(Iterable<(int, int)> selected, ChartColumnType type) {
    for (final (r, c) in selected) {
      cellTypes['$r:$c'] = type;
    }
  }

  void format(Iterable<(int, int)> selected, String property, Object? value) {
    for (final (r, c) in selected) {
      final style = styles.putIfAbsent('$r:$c', () => {});
      if (value == null || value == false) {
        style.remove(property);
      } else {
        style[property] = value;
      }
    }
  }

  void _remapCells(int Function(int) row, int Function(int) column) {
    final nextTypes = <String, ChartColumnType>{},
        nextStyles = <String, Map<String, Object?>>{};
    String? key(String value) {
      final coordinates = value.split(':').map(int.parse).toList();
      final r = row(coordinates[0]), c = column(coordinates[1]);
      return r < 0 || c < 0 ? null : '$r:$c';
    }

    for (final entry in cellTypes.entries) {
      final k = key(entry.key);
      if (k != null) nextTypes[k] = entry.value;
    }
    for (final entry in styles.entries) {
      final k = key(entry.key);
      if (k != null) nextStyles[k] = entry.value;
    }
    cellTypes
      ..clear()
      ..addAll(nextTypes);
    styles
      ..clear()
      ..addAll(nextStyles);
  }

  void insertRow(int at) {
    if (cells.length >= 1000) throw const FormatException('At most 1000 rows.');
    _remapCells((r) => r >= at ? r + 1 : r, (c) => c);
    cells.insert(at, List.filled(headers.length, '', growable: true));
  }

  void deleteRow(int at) {
    if (cells.length == 1) {
      throw const FormatException('Keep at least one row.');
    }
    cells.removeAt(at);
    _remapCells(
      (r) => r == at
          ? -1
          : r > at
          ? r - 1
          : r,
      (c) => c,
    );
  }

  void insertColumn(int at) {
    addColumn();
    final name = headers.removeLast(), type = types.removeLast();
    for (final row in cells) {
      row.removeLast();
      row.insert(at, '');
    }
    headers.insert(at, name);
    types.insert(at, type);
    _remapCells((r) => r, (c) => c >= at ? c + 1 : c);
  }

  void deleteColumn(int at) {
    if (headers.length == 1) {
      throw const FormatException('Keep at least one column.');
    }
    headers.removeAt(at);
    types.removeAt(at);
    for (final row in cells) {
      row.removeAt(at);
    }
    _remapCells(
      (r) => r,
      (c) => c == at
          ? -1
          : c > at
          ? c - 1
          : c,
    );
  }

  Map<String, Object?> toItem({
    required String id,
    double x = 0,
    double y = 0,
    double width = 800,
  }) {
    _validateStandalone();
    return {
      'id': id,
      'kind': 'table',
      'x': x,
      'y': y,
      'width': width,
      'height': 36.0 * (cells.length + 1),
      'header': true,
      'columns': [
        for (var c = 0; c < headers.length; c++)
          {'name': headers[c], 'type': types[c].name},
      ],
      'rows': [
        for (var r = 0; r < cells.length; r++)
          {
            'cells': [
              for (var c = 0; c < headers.length; c++)
                {
                  'type': typeAt(r, c).name,
                  'spans': [
                    {'text': cells[r][c], ...styleAt(r, c)},
                  ],
                },
            ],
          },
      ],
    };
  }

  ReportsChartSourceTable selectedTable(
    String name,
    int top,
    int left,
    int bottom,
    int right,
  ) {
    final selected = ChartTableDraft(sourceId: sourceId);
    selected.headers
      ..clear()
      ..addAll(headers.sublist(left, right + 1));
    selected.types
      ..clear()
      ..addAll(types.sublist(left, right + 1));
    selected.cells
      ..clear()
      ..addAll([
        for (var r = top; r <= bottom; r++) cells[r].sublist(left, right + 1),
      ]);
    for (var r = top; r <= bottom; r++) {
      for (var c = left; c <= right; c++) {
        selected.cellTypes['${r - top}:${c - left}'] = typeAt(r, c);
        selected.styles['${r - top}:${c - left}'] = Map.from(styleAt(r, c));
      }
    }
    return selected.toTable(name);
  }

  void validateForSave() => _validateStandalone();

  void _validateStandalone() {
    final names = headers.map((name) => name.trim()).toList();
    if (names.any((name) => name.isEmpty) ||
        names.toSet().length != names.length) {
      throw const FormatException('tableInvalidHeaders');
    }
    for (var r = 0; r < cells.length; r++) {
      for (var c = 0; c < headers.length; c++) {
        final value = cells[r][c].trim();
        if (value.isEmpty) continue;
        final type = typeAt(r, c);
        final address = '${columnLabel(c)}${r + 1}';
        if (type == ChartColumnType.number ||
            type == ChartColumnType.percentage) {
          if (isMissingNumericPlaceholder(value)) continue;
          final parsed = parseFlexibleChartNumber(value);
          if (parsed == null ||
              (type == ChartColumnType.number && parsed.isPercent)) {
            throw FormatException('tableInvalidNumber', address);
          }
        } else if (type == ChartColumnType.date) {
          final date = DateTime.tryParse(value);
          if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value) ||
              date == null ||
              date.toIso8601String().substring(0, 10) != value) {
            throw FormatException('tableInvalidDate', address);
          }
        }
      }
    }
  }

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

  ChartColumnType _chartColumnType(int column) {
    final present = <ChartColumnType>{
      for (var r = 0; r < cells.length; r++)
        if (cells[r][column].trim().isNotEmpty) typeAt(r, column),
    };
    if (present.isEmpty) return types[column];
    if (present.every(
      (t) => t == ChartColumnType.number || t == ChartColumnType.percentage,
    )) {
      return present.length == 1 ? present.single : ChartColumnType.number;
    }
    if (present.every(
      (t) => t == ChartColumnType.text || t == ChartColumnType.date,
    )) {
      return present.length == 1 ? present.single : ChartColumnType.text;
    }
    throw FormatException(
      'Column ${columnLabel(column)} mixes text and numeric types. Select a consistent chart range.',
    );
  }

  /// Reopen a note table as a chart source without dropping mixed cell types.
  /// An incompatible whole-table schema stays editable until a consistent
  /// chart range is selected; raw text is never mislabeled numeric.
  ReportsChartSourceTable editableSource(String name) {
    try {
      return toTable(name);
    } on FormatException {
      return ReportsChartSourceTable(
        fileId: sourceId,
        name: name,
        columns: [
          for (var c = 0; c < headers.length; c++)
            ReportsChartSourceColumn(
              name: headers[c],
              type: 'string',
              editorType: types[c].name,
            ),
        ],
        rows: [
          for (final row in cells)
            {for (var c = 0; c < headers.length; c++) headers[c]: row[c]},
        ],
        editorCells: [for (final row in cells) List.of(row)],
        editorCellTypes: [
          for (var r = 0; r < cells.length; r++)
            [for (var c = 0; c < headers.length; c++) typeAt(r, c).name],
        ],
        editorStyles: [
          for (var r = 0; r < cells.length; r++)
            [for (var c = 0; c < headers.length; c++) Map.from(styleAt(r, c))],
        ],
      );
    }
  }

  ReportsChartSourceTable toTable(String name) {
    final names = headers.map((value) => value.trim()).toList();
    if (names.any((value) => value.isEmpty) ||
        names.toSet().length != names.length) {
      throw const FormatException('Column names must be nonempty and unique.');
    }
    final columnTypes = [
      for (var c = 0; c < names.length; c++) _chartColumnType(c),
    ];
    final rows = <Map<String, Object?>>[];
    for (var r = 0; r < cells.length; r++) {
      if (cells[r].every((value) => value.trim().isEmpty)) continue;
      final row = <String, Object?>{};
      for (var c = 0; c < names.length; c++) {
        final value = cells[r][c].trim();
        Object? parsed = value.isEmpty ? null : value;
        if (value.isNotEmpty) {
          switch (typeAt(r, c)) {
            case ChartColumnType.text:
              break;
            case ChartColumnType.number:
            case ChartColumnType.percentage:
              if (isMissingNumericPlaceholder(value)) {
                parsed = null;
                break;
              }
              final flex = parseFlexibleChartNumber(value);
              if (flex == null ||
                  (typeAt(r, c) == ChartColumnType.number && flex.isPercent)) {
                throw FormatException(
                  'Cell ${columnLabel(c)}${r + 1} needs a finite number.',
                );
              }
              parsed = typeAt(r, c) == ChartColumnType.percentage
                  ? (flex.isPercent ? flex.value : flex.value / 100)
                  : flex.value;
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
      if ((columnTypes[c] == ChartColumnType.number ||
              columnTypes[c] == ChartColumnType.percentage) &&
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
          editorType: columnTypes[c].name,
          type:
              columnTypes[c] == ChartColumnType.number ||
                  columnTypes[c] == ChartColumnType.percentage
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
      editorCellTypes: [
        for (var r = 0; r < cells.length; r++)
          [for (var c = 0; c < headers.length; c++) typeAt(r, c).name],
      ],
      editorStyles: [
        for (var r = 0; r < cells.length; r++)
          [
            for (var c = 0; c < headers.length; c++)
              Map<String, Object?>.from(styleAt(r, c)),
          ],
      ],
      editorCells: List.unmodifiable(
        cells.map((row) => List<String>.unmodifiable(row)),
      ),
    );
  }
}
