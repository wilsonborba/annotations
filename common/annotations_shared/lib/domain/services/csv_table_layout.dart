import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

/// Default width of a CSV table column in page units.
const double defaultCsvColumnWidth = 120.0;

/// Minimum width of a CSV table column in page units (matches backend schema).
const double minCsvColumnWidth = 48.0;

/// Maximum width of a CSV table column in page units (matches backend schema).
const double maxCsvColumnWidth = 800.0;

/// Default height of a CSV table row in page units.
const double defaultCsvRowHeight = 28.0;

/// Minimum height of a CSV table row in page units (matches backend schema).
const double minCsvRowHeight = 22.0;

/// Maximum height of a CSV table row in page units (matches backend schema).
const double maxCsvRowHeight = 400.0;

/// Horizontal padding inside each CSV table cell in page units.
const double csvCellPadX = 8.0;

/// Vertical padding inside each CSV table cell in page units.
const double csvCellPadY = 4.0;

/// Maximum number of customized column/row entries persisted per map.
const int maxCsvSizedEntries = 512;

/// Shared geometry helper for `csv_table` rendering, scrolling, hit-testing,
/// and PDF export across Original, Typed, and Instant documents.
final class CsvTableLayout {
  CsvTableLayout({
    Map<int, double> columnWidths = const {},
    Map<int, double> rowHeights = const {},
  }) : columnWidths = Map<int, double>.unmodifiable(columnWidths),
       rowHeights = Map<int, double>.unmodifiable(rowHeights);

  /// Sparse custom widths keyed by 0-based column index.
  final Map<int, double> columnWidths;

  /// Sparse custom heights keyed by 0-based row index (0 is header row).
  final Map<int, double> rowHeights;

  /// Builds layout geometry from a card JSON [item] plus optional live
  /// transient drag overrides.
  factory CsvTableLayout.fromItem(
    Map<String, Object?>? item, {
    Map<int, double>? columnOverrides,
    Map<int, double>? rowOverrides,
  }) {
    final cols = parseSizes(
      item?['column_widths'],
      min: minCsvColumnWidth,
      max: maxCsvColumnWidth,
    );
    final rows = parseSizes(
      item?['row_heights'],
      min: minCsvRowHeight,
      max: maxCsvRowHeight,
    );
    if (columnOverrides != null) {
      for (final entry in columnOverrides.entries) {
        if (entry.key >= 0 && entry.key <= 100000 && entry.value.isFinite) {
          cols[entry.key] = entry.value
              .clamp(minCsvColumnWidth, maxCsvColumnWidth)
              .toDouble();
        }
      }
    }
    if (rowOverrides != null) {
      for (final entry in rowOverrides.entries) {
        if (entry.key >= 0 && entry.key <= 100000 && entry.value.isFinite) {
          rows[entry.key] = entry.value
              .clamp(minCsvRowHeight, maxCsvRowHeight)
              .toDouble();
        }
      }
    }
    return CsvTableLayout(columnWidths: cols, rowHeights: rows);
  }

  /// Parses a sparse JSON size map into a mutable `<int, double>` map.
  static Map<int, double> parseSizes(
    Object? raw, {
    required double min,
    required double max,
  }) {
    if (raw is! Map) return <int, double>{};
    final out = <int, double>{};
    for (final entry in raw.entries) {
      final rawKey = entry.key;
      final index = rawKey is int
          ? rawKey
          : rawKey is String && isCanonicalCsvIndex(rawKey)
          ? int.tryParse(rawKey)
          : null;
      final value = entry.value;
      if (index == null || index < 0 || index > 100000) continue;
      if (value is! num || !value.isFinite) continue;
      out[index] = value.toDouble().clamp(min, max).toDouble();
    }
    return out;
  }

  /// Whether [key] is a canonical non-negative base-10 integer index (`0`..`100000`).
  static bool isCanonicalCsvIndex(String key) {
    if (key.isEmpty) return false;
    if (key != '0' && key.startsWith('0')) return false;
    for (var i = 0; i < key.length; i++) {
      final code = key.codeUnitAt(i);
      if (code < 0x30 || code > 0x39) return false;
    }
    final index = int.tryParse(key);
    return index != null && index >= 0 && index <= 100000;
  }

  /// Serializes [sizes] into canonical sparse JSON (sorted base-10 string keys,
  /// defaults omitted, clamped to `[min, max]`). Returns null when empty.
  static Map<String, double>? serializeSizes(
    Map<int, double> sizes, {
    required double defaultValue,
    required double min,
    required double max,
  }) {
    if (sizes.isEmpty) return null;
    final keys = sizes.keys.where((k) => k >= 0 && k <= 100000).toList()
      ..sort();
    final out = <String, double>{};
    for (final key in keys) {
      final raw = sizes[key]!;
      if (!raw.isFinite) continue;
      final clamped = raw.clamp(min, max).toDouble();
      final rounded = (clamped * 10).round() / 10.0;
      if ((rounded - defaultValue).abs() < 0.05) continue;
      out['$key'] = rounded;
      if (out.length >= maxCsvSizedEntries) break;
    }
    return out.isEmpty ? null : out;
  }

  /// Width of 0-based column [col].
  double columnWidth(int col) => columnWidths[col] ?? defaultCsvColumnWidth;

  /// Height of 0-based row [row] (0 is the sticky header row).
  double rowHeight(int row) => rowHeights[row] ?? defaultCsvRowHeight;

  /// Left x-offset of column [col] relative to the table content origin.
  double columnLeft(int col) {
    var x = 0.0;
    for (var c = 0; c < col; c++) {
      x += columnWidth(c);
    }
    return x;
  }

  /// Right x-offset of column [col] relative to the table content origin.
  double columnRight(int col) => columnLeft(col) + columnWidth(col);

  /// Total width across [columnCount] columns.
  double totalWidth(int columnCount) {
    var w = 0.0;
    for (var c = 0; c < columnCount; c++) {
      w += columnWidth(c);
    }
    return w;
  }

  /// Height of the sticky header row (row index 0).
  double get headerHeight => rowHeight(0);

  /// Vertical offset of body row [row] (index >= 1) relative to the top of
  /// the scrollable body area (below the sticky header).
  double bodyRowTop(int row) {
    var y = 0.0;
    for (var r = 1; r < row; r++) {
      y += rowHeight(r);
    }
    return y;
  }

  /// Total height across [rowCount] rows including header row 0.
  double totalHeight(int rowCount) {
    var h = 0.0;
    for (var r = 0; r < rowCount; r++) {
      h += rowHeight(r);
    }
    return h;
  }

  /// Largest valid scroll offset for [rows] inside a viewport of [size].
  Offset maxScroll(List<List<String>> rows, Size size) {
    final columns = rows.fold<int>(0, (n, row) => math.max(n, row.length));
    return Offset(
      math.max(0.0, totalWidth(columns) - size.width),
      math.max(0.0, totalHeight(rows.length) - size.height),
    );
  }
}
