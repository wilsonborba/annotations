import 'dart:convert';
import 'dart:typed_data';

import 'card_content.dart' show parseCsvBytes;

/// A CSV or selected worksheet already attached to the local note, normalized
/// for a user-selected Reports template. No source bytes are sent until the
/// user creates a chart.
final class ReportsChartSourceTable {
  const ReportsChartSourceTable({
    required this.fileId,
    required this.name,
    required this.columns,
    required this.rows,
    String? selectionId,
    this.editorCells,
    this.editorCellTypes,
    this.editorStyles,
  }) : selectionId = selectionId ?? fileId;

  final String fileId;

  /// Dialog identity. Multi-sheet workbooks can expose multiple tables from
  /// the same managed attachment, so this is distinct from [fileId].
  final String selectionId;
  final String name;
  final List<ReportsChartSourceColumn> columns;
  final List<Map<String, Object?>> rows;

  /// Unsaved editor text only. Never serialized into a Reports/note payload.
  final List<List<String>>? editorCells;
  final List<List<String>>? editorCellTypes;
  final List<List<Map<String, Object?>>>? editorStyles;

  static ReportsChartSourceTable parse({
    required String fileId,
    required String name,
    required Uint8List bytes,
  }) {
    if (bytes.isEmpty || bytes.length > 1_048_576) {
      throw const FormatException('The selected table is empty or too large.');
    }
    final parsed = parseCsvBytes(bytes, maxRows: 1002);
    if (parsed.length < 2 || parsed.length > 1001) {
      throw const FormatException(
        'The selected table must contain a header and at most 1000 data rows.',
      );
    }
    final headers = parsed.first.map((value) => value.trim()).toList();
    if (headers.isEmpty || headers.any((header) => header.isEmpty)) {
      throw const FormatException('Every table column needs a name.');
    }
    final unique = <String>{};
    for (final header in headers) {
      if (!unique.add(header)) {
        throw const FormatException('Table column names must be unique.');
      }
    }
    final dataRows = parsed
        .skip(1)
        .where((row) => row.any((v) => v.trim().isNotEmpty));
    final rawRows = dataRows.toList(growable: false);
    if (rawRows.isEmpty || rawRows.length > 1000) {
      throw const FormatException(
        'The selected table must contain 1 to 1000 data rows.',
      );
    }
    if (rawRows.any((row) => row.length > headers.length)) {
      throw const FormatException(
        'A table row has more values than its header.',
      );
    }

    final columns = <ReportsChartSourceColumn>[];
    final parsedMatrix = <List<({num value, bool isInteger, bool isPercent})?>>[
      for (final raw in rawRows)
        [
          for (var index = 0; index < headers.length; index++)
            parseFlexibleChartNumber(
              index < raw.length ? raw[index] : '',
            ),
        ],
    ];
    for (var index = 0; index < headers.length; index++) {
      final nonMissing = <({num value, bool isInteger, bool isPercent})?>[];
      var hasNonMissingRaw = false;
      for (var r = 0; r < rawRows.length; r++) {
        final cell = index < rawRows[r].length ? rawRows[r][index].trim() : '';
        if (cell.isEmpty || isMissingNumericPlaceholder(cell)) continue;
        hasNonMissingRaw = true;
        nonMissing.add(parsedMatrix[r][index]);
      }
      // Reports owner datasets infer each field type from row one. Keep
      // strict parity with row one when row one is populated as numeric.
      final firstParsed = parsedMatrix.first[index];
      final allParsed =
          firstParsed != null &&
          hasNonMissingRaw &&
          nonMissing.every((entry) => entry != null);
      final allIntegers =
          allParsed &&
          nonMissing.every(
            (entry) => entry!.isInteger && !entry.isPercent,
          );
      final allPercent =
          allParsed && nonMissing.any((entry) => entry!.isPercent);
      final type = allIntegers ? 'integer' : (allParsed ? 'float' : 'string');
      columns.add(
        ReportsChartSourceColumn(
          name: headers[index],
          type: type,
          editorType: allPercent
              ? 'percentage'
              : (allParsed ? 'number' : null),
        ),
      );
    }

    final rows = <Map<String, Object?>>[];
    for (var r = 0; r < rawRows.length; r++) {
      final raw = rawRows[r];
      final values = <String, Object?>{};
      for (var index = 0; index < headers.length; index++) {
        final rawValue = index < raw.length ? raw[index] : '';
        final trimmed = rawValue.trim();
        final type = columns[index].type;
        if (trimmed.isEmpty ||
            (type != 'string' && isMissingNumericPlaceholder(trimmed))) {
          values[headers[index]] = null;
        } else {
          final parsedNum = parsedMatrix[r][index];
          values[headers[index]] = switch (type) {
            'integer' => parsedNum!.value.toInt(),
            'float' => parsedNum!.value.toDouble(),
            _ => rawValue,
          };
        }
      }
      rows.add(values);
    }
    return ReportsChartSourceTable(
      fileId: fileId,
      name: name,
      selectionId: fileId,
      columns: List.unmodifiable(columns),
      rows: List.unmodifiable(rows),
      editorCells: List.unmodifiable([
        for (final raw in rawRows)
          List<String>.unmodifiable([
            for (var index = 0; index < headers.length; index++)
              index < raw.length ? raw[index] : '',
          ]),
      ]),
    );
  }
}

/// Returns true for common spreadsheet missing-value placeholders (`-`, `N/A`,
/// `null`, `none`) so one blank/dash cell does not demote an entire numeric
/// column to text.
bool isMissingNumericPlaceholder(String trimmed) {
  final lower = trimmed.toLowerCase();
  return lower == '-' ||
      lower == '--' ||
      lower == 'n/a' ||
      lower == 'na' ||
      lower == 'null' ||
      lower == 'none' ||
      lower == 'nil';
}

/// Parses plain and locale-formatted spreadsheet numbers (integers, decimals,
/// percentages like `45%` / `12,5%`, currency prefixes like `$` / `R$` / `฿`,
/// thousands separators like `1,250.50` or `1.250,50`, and decimal commas
/// like `12,50`).
({num value, bool isInteger, bool isPercent})? parseFlexibleChartNumber(
  String raw,
) {
  var s = raw.trim();
  if (s.isEmpty || isMissingNumericPlaceholder(s)) return null;
  var negative = false;
  if (s.startsWith('(') && s.endsWith(')') && s.length > 2) {
    negative = true;
    s = s.substring(1, s.length - 1).trim();
  }
  var isPercent = false;
  if (s.endsWith('%')) {
    isPercent = true;
    s = s.substring(0, s.length - 1).trim();
  }
  // Strip leading/trailing currency tokens (e.g. R$, US$, $, €, £, ฿, ¥).
  s = s.replaceFirst(
    RegExp(r'^(?:R\$|US\$|USD|BRL|THB|EUR|GBP|[$€£฿¥])\s*', caseSensitive: false),
    '',
  );
  s = s.replaceFirst(
    RegExp(r'\s*(?:USD|BRL|THB|EUR|GBP|[$€£฿¥])$', caseSensitive: false),
    '',
  );
  s = s.replaceAll('\u00A0', '').replaceAll(' ', '');
  if (s.isEmpty) return null;

  // Reject date-like or multi-dash strings early.
  if (RegExp(r'^\d{4}[-/]\d{1,2}[-/]\d{1,2}').hasMatch(s)) return null;

  // Normalize thousands and decimal separators.
  final hasComma = s.contains(',');
  final hasDot = s.contains('.');
  if (hasComma && hasDot) {
    final lastComma = s.lastIndexOf(',');
    final lastDot = s.lastIndexOf('.');
    if (lastComma > lastDot) {
      // European/Brazilian format: 1.250,50
      s = s.replaceAll('.', '').replaceAll(',', '.');
    } else {
      // US/UK format: 1,250.50
      s = s.replaceAll(',', '');
    }
  } else if (hasComma) {
    if (RegExp(r'^[+-]?\d{1,3}(?:,\d{3})+$').hasMatch(s)) {
      // Thousands grouping: 1,250 or 1,250,000
      s = s.replaceAll(',', '');
    } else if (RegExp(r'^[+-]?\d+,\d+$').hasMatch(s)) {
      // Decimal comma: 12,5 or 0,75
      s = s.replaceAll(',', '.');
    } else {
      return null;
    }
  }

  final intVal = int.tryParse(s);
  if (intVal != null) {
    final signed = negative ? -intVal : intVal;
    if (isPercent) {
      return (value: signed / 100.0, isInteger: false, isPercent: true);
    }
    return (value: signed, isInteger: true, isPercent: false);
  }
  final dblVal = double.tryParse(s);
  if (dblVal == null || !dblVal.isFinite) return null;
  final signed = negative ? -dblVal : dblVal;
  if (isPercent) {
    return (value: signed / 100.0, isInteger: false, isPercent: true);
  }
  return (value: signed, isInteger: false, isPercent: false);
}

final class ReportsChartSourceColumn {
  const ReportsChartSourceColumn({
    required this.name,
    required this.type,
    this.editorType,
  });

  final String name;
  final String type;

  /// Optional draft input semantics; backend field type remains [type].
  final String? editorType;
}

/// Applies the NotesAPI/Reports bounded parsed-payload limits before a request
/// can be submitted.
void validateReportsChartPayload({
  required Map<String, String> mapping,
  required List<Map<String, Object?>> rows,
}) {
  if (mapping.isEmpty ||
      mapping.entries.any(
        (entry) => entry.key.trim().isEmpty || entry.value.trim().isEmpty,
      )) {
    throw const FormatException(
      'Choose a source column for each required slot.',
    );
  }
  if (rows.isEmpty || rows.length > 1000) {
    throw const FormatException('The chart needs 1 to 1000 table rows.');
  }
  final byteCount = utf8
      .encode(jsonEncode({'mapping': mapping, 'rows': rows}))
      .length;
  if (byteCount > 1_048_576) {
    throw const FormatException(
      'The selected table exceeds the 1 MiB chart limit.',
    );
  }
}
