import 'package:flutter/material.dart';
import '../../../domain/models/note_document.dart';
import '../handlers/paper_handler.dart';
import 'chart_table_page.dart';

Future<void> editStandaloneTable(
  BuildContext context,
  PaperHandler paper, {
  Map<String, Object?>? item,
}) async {
  if (paper.isDisposed ||
      !paper.editingEnabled ||
      paper.document is! OriginalDocument) {
    return;
  }
  final revision = paper.lifetimeRevision.value;
  await showStandaloneTablePage(
    context,
    item: item,
    save: paper.saveStandaloneTable,
    saveAtEnd: (proposed) =>
        paper.saveStandaloneTable(proposed, placeAtEnd: true),
    isOwnerScopeCurrent: () => !paper.isDisposed && paper.editingEnabled,
    ownerScopeRevision: paper.lifetimeRevision,
    expectedOwnerScopeRevision: revision,
  );
}
