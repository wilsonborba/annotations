/// Pure extraction helpers for note text selections, active lines, and whole
/// selected text cards on Paper/Typed notes.
library;

import 'package:flutter/services.dart' show TextSelection;

import '../models/note_document.dart';

/// Extracts the active text selection from a Quill plain-text document, or the
/// non-empty line at the collapsed cursor, optionally falling back to the full
/// document text.
String? extractQuillSelectionOrLine(
  String plainText,
  TextSelection selection, {
  bool fallbackToAll = false,
}) {
  // Flutter Quill appends a trailing sentinel newline to document plain text.
  final body = plainText.endsWith('\n')
      ? plainText.substring(0, plainText.length - 1)
      : plainText;
  if (body.trim().isEmpty) return null;

  if (selection.isValid) {
    final len = body.length;
    final start = selection.start.clamp(0, len);
    final end = selection.end.clamp(0, len);
    if (start < end) {
      final selected = body.substring(start, end).trim();
      if (selected.isNotEmpty) return selected;
    }
    // Collapsed cursor (or whitespace-only selection): resolve the current line.
    final cursor = selection.baseOffset.clamp(0, len);
    var lineStart = cursor > 0 ? body.lastIndexOf('\n', cursor - 1) + 1 : 0;
    if (lineStart < 0) lineStart = 0;
    var lineEnd = body.indexOf('\n', cursor);
    if (lineEnd < 0) lineEnd = len;
    if (lineStart <= lineEnd) {
      final line = body.substring(lineStart, lineEnd).trim();
      if (line.isNotEmpty) return line;
    }
  }

  if (fallbackToAll) {
    final all = body.trim();
    if (all.isNotEmpty) return all;
  }
  return null;
}

/// Returns the trimmed plain text of a single Paper [TextItem].
String extractTextItemPlainText(TextItem item) {
  final buffer = StringBuffer();
  for (final span in item.spans) {
    buffer.write(span.text);
  }
  return buffer.toString().trim();
}

/// Extracts combined plain text from all selected [TextItem] cards (including
/// text cards inside selected [GroupItem] containers) in document order.
String? extractSelectedTextCards(
  NoteDocument document,
  Iterable<String> selectedIds,
) {
  if (document is! PaperDocument) return null;
  final rootIds = selectedIds.toSet();
  if (rootIds.isEmpty) return null;

  final byId = <String, DocumentItem>{
    for (final item in document.items)
      if (item.id != null) item.id!: item,
  };

  final expanded = <String>{};
  void visit(String id) {
    if (!expanded.add(id)) return;
    final item = byId[id];
    if (item is GroupItem) {
      for (final member in item.members) {
        visit(member);
      }
    }
  }

  for (final id in rootIds) {
    visit(id);
  }

  final parts = <String>[];
  for (final item in document.items) {
    if (item is TextItem && expanded.contains(item.id)) {
      final text = extractTextItemPlainText(item);
      if (text.isNotEmpty) parts.add(text);
    }
  }
  if (parts.isEmpty) return null;
  return parts.join('\n\n');
}
