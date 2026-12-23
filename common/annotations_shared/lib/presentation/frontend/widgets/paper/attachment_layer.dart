/// The controls of files and links on paper (annotations#34): the Add menu,
/// the card actions, the copy jobs at their place on the page, and the
/// dialogs to confirm Remove and to type a link.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import '../../../../domain/models/note_document.dart';
import '../../../../domain/services/csv_table_layout.dart';
import '../../components/standalone_table_editor.dart';

import '../../../../domain/services/card_content.dart'
    show encodeCsvBytes, normalizeWebLinkInput, parseCsvBytes;
import '../../../../domain/services/chart_table_draft.dart';
import '../../../../domain/services/reports_xlsx_data.dart';
import '../../components/chart_table_page.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/paper_control.dart';
import '../../components/scope.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../handlers/attachment_handler.dart';
import '../../handlers/paper_handler.dart';
import '../voice_note.dart';

/// Add: a file or picture through the file picker, or a link.
class AddMenu extends StatelessWidget {
  final AttachmentHandler attachments;
  final VoidCallback? onAddReport;
  final VoidCallback? onAddTaskCard;
  final VoidCallback? onCreateReport;
  const AddMenu({
    super.key,
    required this.attachments,
    this.onAddReport,
    this.onAddTaskCard,
    this.onCreateReport,
  });

  @override
  Widget build(BuildContext context) => AppMenuButton(
    key: const Key('add-menu'),
    icon: AppIcons.add,
    label: context.tr('addMenu'),
    entries: [
      AppMenuEntry(
        key: const Key('add-file'),
        label: context.tr('addFile'),
        icon: AppIcons.upload,
        onSelected: () => attachments.pick(),
      ),
      if (attachments.paper.hasHistory && attachments.paper.editingEnabled)
        AppMenuEntry(
          key: const Key('add-voice-note'),
          label: context.tr('recordVoiceNote'),
          icon: AppIcons.microphone,
          onSelected: () => recordVoiceNote(context, attachments),
        ),
      AppMenuEntry(
        key: const Key('add-link'),
        label: context.tr('addLink'),
        icon: AppIcons.link,
        onSelected: () async {
          final url = await askLink(context);
          if (url != null) await attachments.addLink(url);
        },
      ),
      if (onAddReport != null)
        AppMenuEntry(
          key: const Key('add-reports-embed'),
          label: context.tr('reportsAddReport'),
          icon: AppIcons.chartTrend,
          onSelected: onAddReport!,
        ),
      if (onAddTaskCard != null)
        AppMenuEntry(
          key: const Key('add-task-card'),
          label: context.tr('taskAddToNote'),
          icon: AppIcons.checkmarkCircle,
          onSelected: onAddTaskCard!,
        ),
      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.linux &&
          attachments.paper.hasHistory &&
          attachments.paper.document is OriginalDocument)
        AppMenuEntry(
          key: const Key('create-standalone-table'),
          label: context.tr('tableInsert'),
          icon: AppIcons.table,
          onSelected: () => editStandaloneTable(context, attachments.paper),
        ),
      if (onCreateReport != null)
        AppMenuEntry(
          key: const Key('create-reports-chart'),
          label: context.tr('reportsCreateFromTable'),
          icon: AppIcons.chartBar,
          onSelected: onCreateReport!,
        ),
    ],
  );
}

/// The actions of the one selected card [id] (B9.3) in one menu, so the
/// toolbar keeps one row: pictures and files Open, Save a copy, Replace and
/// Remove; links Open, Copy link, Edit link and Remove.
class CardMenu extends StatelessWidget {
  final AttachmentHandler attachments;
  final String id;
  const CardMenu({super.key, required this.attachments, required this.id});

  @override
  Widget build(BuildContext context) {
    final link = attachments.isLink(id);
    final csv = attachments.isCsvTable(id);
    final editable = attachments.paper.editingEnabled;
    final canEditTable =
        editable &&
        (kIsWeb || defaultTargetPlatform == TargetPlatform.linux) &&
        attachments.isEditableTableAttachment(id);
    AppMenuEntry entry(String key, VoidCallback action) => AppMenuEntry(
      key: Key('card-$key'),
      label: context.tr(
        'card${key.split('-').map((w) => w[0].toUpperCase() + w.substring(1)).join()}',
      ),
      onSelected: action,
    );
    return AppMenuButton(
      key: const Key('card-menu'),
      icon: link ? AppIcons.link : AppIcons.file,
      label: context.tr(link ? 'cardLinkMenu' : 'cardFileMenu'),
      entries: [
        entry('open', () => openCard(context, attachments, id)),
        if (link) ...[
          entry('copy-link', () => attachments.copyLink(id)),
          entry('edit-link', () => editLinkCard(context, attachments, id)),
        ] else ...[
          entry('save-copy', () => attachments.saveCopy(id)),
          entry('replace', () => attachments.replace(id)),
          if (canEditTable)
            entry(
              'edit-table',
              () => editAttachmentTable(context, attachments, id),
            ),
          if (csv && editable) ...[
            entry(
              'table-sizes',
              () => editCsvTableSizes(context, attachments, id),
            ),
            entry('auto-fit', () => attachments.autoFitCsvTable(id)),
            if (attachments.hasCustomCsvSizes(id))
              entry('reset-sizes', () => attachments.resetCsvTableSizes(id)),
          ],
        ],
        entry('remove', () async {
          if (await confirmRemove(context)) attachments.remove(id);
        }),
      ],
    );
  }
}

/// The buttons next to the one selected card [id] (annotations#88): Open,
/// Edit link for a link, and CSV table size controls for a CSV table.
List<Widget> cardActions(
  BuildContext context,
  AttachmentHandler attachments,
  String id,
) => [
  AppButton(
    key: const Key('card-bar-open'),
    label: context.tr('cardOpen'),
    icon: AppIcons.openIn,
    onPressed: () => openCard(context, attachments, id),
  ),
  if (attachments.isLink(id))
    AppButton(
      key: const Key('card-bar-edit-link'),
      label: context.tr('cardEditLink'),
      icon: AppIcons.edit,
      onPressed: () => editLinkCard(context, attachments, id),
    ),
  if (attachments.paper.editingEnabled &&
      (kIsWeb || defaultTargetPlatform == TargetPlatform.linux) &&
      attachments.isEditableTableAttachment(id))
    AppIconButton(
      key: const Key('card-bar-edit-table'),
      icon: AppIcons.edit,
      label: context.tr('cardEditTable'),
      onPressed: () => editAttachmentTable(context, attachments, id),
    ),
  if (attachments.paper.editingEnabled && attachments.isCsvTable(id)) ...[
    AppIconButton(
      key: const Key('card-bar-table-sizes'),
      icon: AppIcons.table,
      label: context.tr('cardTableSizes'),
      onPressed: () => editCsvTableSizes(context, attachments, id),
    ),
    AppIconButton(
      key: const Key('card-bar-auto-fit'),
      icon: AppIcons.expand,
      label: context.tr('cardAutoFit'),
      onPressed: () => attachments.autoFitCsvTable(id),
    ),
  ],
];

/// Opens the row & column sizes dialog for CSV table [id].
Future<bool> editCsvTableSizes(
  BuildContext context,
  AttachmentHandler attachments,
  String id,
) async {
  final item = attachments.csvTableItem(id);
  if (item == null) return false;
  final rows = attachments.paper.files.csv(item['file_id'] as String? ?? '');
  if (rows == null || rows.isEmpty) return false;
  return await showAppDialog<bool>(
        context,
        (context) => CsvTableSizesDialog(
          attachments: attachments,
          id: id,
          item: item,
          rows: rows,
        ),
      ) ??
      false;
}

/// Opens [ChartTablePage] to edit the attached CSV or `.xlsx` file of card [id].
Future<bool> editAttachmentTable(
  BuildContext context,
  AttachmentHandler attachments,
  String id,
) async {
  if (!attachments.paper.editingEnabled ||
      !(kIsWeb || defaultTargetPlatform == TargetPlatform.linux) ||
      !attachments.isEditableTableAttachment(id)) {
    return false;
  }
  final item = attachments.attachmentItem(id);
  final fileId = item?['file_id'] as String?;
  if (fileId == null || fileId.isEmpty) return false;
  final store = attachments.paper.autosave.files;
  final info = await store.attachment(fileId);
  final bytes = await store.readAttachment(fileId);
  if (!context.mounted || info == null || bytes == null) return false;

  if (attachments.isCsvTable(id)) {
    final matrix = parseCsvBytes(bytes, maxRows: 1001);
    final draft = ChartTableDraft.fromRawMatrix(matrix, sourceId: fileId);
    final saved = await showAttachmentTableEditorPage(
      context,
      initialDraft: draft,
      title: info.name,
      onSave: (edited) async {
        final encoded = encodeCsvBytes(edited.headers, edited.cells);
        final ok = await attachments.replaceAttachmentBytes(
          id,
          encoded,
          name: info.name,
          type: info.type,
        );
        if (!ok) throw const FormatException('tableSaveFailed');
      },
    );
    return saved ?? false;
  }

  final List<({String name, List<List<String>> rows})> sheets;
  try {
    sheets = ReportsXlsxData.readRawSheets(bytes);
  } on Object {
    if (context.mounted) {
      showAppToast(
        context,
        context.tr('chartImportFailed'),
        tone: AppToastTone.danger,
      );
    }
    return false;
  }
  if (!context.mounted || sheets.isEmpty) return false;

  var sheetIndex = 0;
  if (sheets.length > 1) {
    final picked = await showAppDialog<int>(
      context,
      (dialogContext) => SimpleDialog(
        title: Text(dialogContext.tr('chartSelectSheet')),
        children: [
          for (var i = 0; i < sheets.length; i++)
            SimpleDialogOption(
              key: Key('attachment-sheet-$i'),
              onPressed: () => Navigator.of(dialogContext).pop(i),
              child: Text(sheets[i].name),
            ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return false;
    sheetIndex = picked;
  }

  final chosen = sheets[sheetIndex];
  final draft = ChartTableDraft.fromRawMatrix(
    chosen.rows,
    sourceId: '$fileId::${chosen.name}',
  );
  final saved = await showAttachmentTableEditorPage(
    context,
    initialDraft: draft,
    title: '${info.name} · ${chosen.name}',
    onSave: (edited) async {
      final updatedSheets = [
        for (var i = 0; i < sheets.length; i++)
          i == sheetIndex
              ? (name: chosen.name, rows: [edited.headers, ...edited.cells])
              : sheets[i],
      ];
      final encoded = ReportsXlsxData.encodeWorkbook(updatedSheets);
      final ok = await attachments.replaceAttachmentBytes(
        id,
        encoded,
        name: info.name,
        type: info.type,
      );
      if (!ok) throw const FormatException('tableSaveFailed');
    },
  );
  return saved ?? false;
}

/// Dialog for inspecting and adjusting CSV table column widths and row heights.
class CsvTableSizesDialog extends StatefulWidget {
  const CsvTableSizesDialog({
    super.key,
    required this.attachments,
    required this.id,
    required this.item,
    required this.rows,
  });

  final AttachmentHandler attachments;
  final String id;
  final Map<String, Object?> item;
  final List<List<String>> rows;

  @override
  State<CsvTableSizesDialog> createState() => _CsvTableSizesDialogState();
}

class _CsvTableSizesDialogState extends State<CsvTableSizesDialog> {
  bool _showColumns = true;
  late final int _columnCount;
  late final int _rowCount;
  late final List<TextEditingController> _colControllers;
  late final List<TextEditingController> _rowControllers;
  final _colErrors = <int, String>{};
  final _rowErrors = <int, String>{};

  static String _formatSize(double value) => value == value.roundToDouble()
      ? '${value.round()}'
      : '${(value * 10).round() / 10}';

  @override
  void initState() {
    super.initState();
    final layout = CsvTableLayout.fromItem(widget.item);
    final rawCols = widget.rows.fold<int>(0, (n, r) => math.max(n, r.length));
    _columnCount = math.min(rawCols, maxCsvSizedEntries);
    _rowCount = math.min(widget.rows.length, maxCsvSizedEntries);
    _colControllers = List.generate(
      _columnCount,
      (c) => TextEditingController(text: _formatSize(layout.columnWidth(c))),
      growable: false,
    );
    _rowControllers = List.generate(
      _rowCount,
      (r) => TextEditingController(text: _formatSize(layout.rowHeight(r))),
      growable: false,
    );
  }

  @override
  void dispose() {
    for (final c in _colControllers) {
      c.dispose();
    }
    for (final r in _rowControllers) {
      r.dispose();
    }
    super.dispose();
  }

  double? _parseInRange(String raw, double min, double max) {
    final parsed = double.tryParse(raw.trim());
    if (parsed == null || !parsed.isFinite || parsed < min || parsed > max) {
      return null;
    }
    return parsed;
  }

  Map<int, double> _validColumnWidths() {
    final out = <int, double>{};
    for (var i = 0; i < _colControllers.length; i++) {
      final v = _parseInRange(
        _colControllers[i].text,
        minCsvColumnWidth,
        maxCsvColumnWidth,
      );
      if (v != null) out[i] = v;
    }
    return out;
  }

  void _resetAll() {
    setState(() {
      _colErrors.clear();
      _rowErrors.clear();
      for (final c in _colControllers) {
        c.text = _formatSize(defaultCsvColumnWidth);
      }
      for (final r in _rowControllers) {
        r.text = _formatSize(defaultCsvRowHeight);
      }
    });
  }

  void _apply() {
    final nextColErrors = <int, String>{};
    final nextRowErrors = <int, String>{};
    final colWidths = <int, double>{};
    final rowHeights = <int, double>{};
    final colMsg = context.tr('csvTableSizeRangeError', {
      'min': '${minCsvColumnWidth.round()}',
      'max': '${maxCsvColumnWidth.round()}',
    });
    final rowMsg = context.tr('csvTableSizeRangeError', {
      'min': '${minCsvRowHeight.round()}',
      'max': '${maxCsvRowHeight.round()}',
    });
    for (var i = 0; i < _colControllers.length; i++) {
      final parsed = _parseInRange(
        _colControllers[i].text,
        minCsvColumnWidth,
        maxCsvColumnWidth,
      );
      if (parsed == null) {
        nextColErrors[i] = colMsg;
      } else {
        colWidths[i] = parsed;
      }
    }
    for (var i = 0; i < _rowControllers.length; i++) {
      final parsed = _parseInRange(
        _rowControllers[i].text,
        minCsvRowHeight,
        maxCsvRowHeight,
      );
      if (parsed == null) {
        nextRowErrors[i] = rowMsg;
      } else {
        rowHeights[i] = parsed;
      }
    }
    if (nextColErrors.isNotEmpty || nextRowErrors.isNotEmpty) {
      setState(() {
        _colErrors
          ..clear()
          ..addAll(nextColErrors);
        _rowErrors
          ..clear()
          ..addAll(nextRowErrors);
        if (nextColErrors.isNotEmpty && _showColumns == false) {
          _showColumns = true;
        } else if (nextColErrors.isEmpty &&
            nextRowErrors.isNotEmpty &&
            _showColumns == true) {
          _showColumns = false;
        }
      });
      return;
    }
    widget.attachments.setCsvTableSizes(
      widget.id,
      columnWidths: colWidths,
      rowHeights: rowHeights,
    );
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AppDialog(
      key: const Key('csv-table-sizes-dialog'),
      title: context.tr('csvTableSizesTitle'),
      content: SizedBox(
        width: 360,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 340),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _SizeTabButton(
                      key: const Key('csv-sizes-tab-columns'),
                      label: context.tr('csvTableColumnsTab'),
                      selected: _showColumns,
                      onTap: () => setState(() => _showColumns = true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _SizeTabButton(
                      key: const Key('csv-sizes-tab-rows'),
                      label: context.tr('csvTableRowsTab'),
                      selected: !_showColumns,
                      onTap: () => setState(() => _showColumns = false),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (
                        var index = 0;
                        index < (_showColumns ? _columnCount : _rowCount);
                        index++
                      ) ...[
                        if (index > 0) const SizedBox(height: 8),
                        if (_showColumns)
                          _SizeEditorRow(
                            label: context.tr('csvTableColumnLabel', {
                              'n': '${index + 1}',
                            }),
                            hint: context.tr('csvTableWidthHint'),
                            controller: _colControllers[index],
                            inputKey: Key('csv-col-input-$index'),
                            autoFitKey: Key('csv-col-auto-fit-$index'),
                            autoFitLabel: context.tr('csvTableAutoFitOne'),
                            errorText: _colErrors[index],
                            borderColor: c.border,
                            onChanged: () {
                              if (_colErrors.containsKey(index)) {
                                setState(() => _colErrors.remove(index));
                              }
                            },
                            onAutoFit: () {
                              final fitted = widget.attachments
                                  .measureCsvAutoFitColumnWidth(
                                    widget.id,
                                    index,
                                  );
                              if (fitted == null) return;
                              setState(() {
                                _colErrors.remove(index);
                                _colControllers[index].text = _formatSize(
                                  fitted,
                                );
                              });
                            },
                          )
                        else
                          _SizeEditorRow(
                            label: index == 0
                                ? context.tr('csvTableRowHeaderLabel')
                                : context.tr('csvTableRowLabel', {
                                    'n': '$index',
                                  }),
                            hint: context.tr('csvTableHeightHint'),
                            controller: _rowControllers[index],
                            inputKey: Key('csv-row-input-$index'),
                            autoFitKey: Key('csv-row-auto-fit-$index'),
                            autoFitLabel: context.tr('csvTableAutoFitOne'),
                            errorText: _rowErrors[index],
                            borderColor: c.border,
                            onChanged: () {
                              if (_rowErrors.containsKey(index)) {
                                setState(() => _rowErrors.remove(index));
                              }
                            },
                            onAutoFit: () {
                              final fitted = widget.attachments
                                  .measureCsvAutoFitRowHeight(
                                    widget.id,
                                    index,
                                    columnWidths: _validColumnWidths(),
                                  );
                              if (fitted == null) return;
                              setState(() {
                                _rowErrors.remove(index);
                                _rowControllers[index].text = _formatSize(
                                  fitted,
                                );
                              });
                            },
                          ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        AppButton.subtle(
          key: const Key('csv-sizes-reset'),
          label: context.tr('csvTableResetAll'),
          onPressed: _resetAll,
        ),
        AppButton(
          key: const Key('csv-sizes-cancel'),
          label: context.tr('cancel'),
          onPressed: () => Navigator.pop(context, false),
        ),
        AppButton.primary(
          key: const Key('csv-sizes-apply'),
          label: context.tr('apply'),
          onPressed: _apply,
        ),
      ],
    );
  }
}

class _SizeTabButton extends StatelessWidget {
  const _SizeTabButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: selected ? c.selection : c.subtle,
      borderRadius: BorderRadius.circular(appRadius),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(appRadius),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: selected ? c.selectionOutline : c.border),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              color: selected ? c.onSelection : c.text,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }
}

class _SizeEditorRow extends StatelessWidget {
  const _SizeEditorRow({
    required this.label,
    required this.hint,
    required this.controller,
    required this.inputKey,
    required this.autoFitKey,
    required this.autoFitLabel,
    required this.errorText,
    required this.borderColor,
    required this.onChanged,
    required this.onAutoFit,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final Key inputKey;
  final Key autoFitKey;
  final String autoFitLabel;
  final String? errorText;
  final Color borderColor;
  final VoidCallback onChanged;
  final VoidCallback onAutoFit;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 5,
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(label, overflow: TextOverflow.ellipsis),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 112,
          child: TextField(
            key: inputKey,
            controller: controller,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => onChanged(),
            decoration: InputDecoration(
              isDense: true,
              hintText: hint,
              suffixText: 'px',
              errorText: errorText,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(appRadius),
                borderSide: BorderSide(color: borderColor),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        AppButton(key: autoFitKey, label: autoFitLabel, onPressed: onAutoFit),
      ],
    );
  }
}

/// Opens the card [id] in a device app; a message when nothing opens it.
Future<void> openCard(
  BuildContext context,
  AttachmentHandler attachments,
  String id,
) async {
  if (await attachments.open(id) || !context.mounted) return;
  showAppToast(
    context,
    context.tr('cardOpenFailed'),
    tone: AppToastTone.warning,
  );
}

/// The card buttons for a mouse or a pen, next to the selected card.
class CardBar extends StatelessWidget {
  final AttachmentHandler attachments;
  final String id;
  const CardBar({super.key, required this.attachments, required this.id});

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return PaperControl(
      child: Container(
        key: const Key('card-bar'),
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(appPanelRadius),
          border: Border.all(color: c.border),
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: cardActions(context, attachments, id),
        ),
      ),
    );
  }
}

/// Edit link: the dialog shows the link and its title as they are now.
Future<void> editLinkCard(
  BuildContext context,
  AttachmentHandler attachments,
  String id,
) async {
  final now = attachments.linkOf(id);
  final edited = await showAppDialog<({String url, String title})>(
    context,
    (context) => _LinkDialog(edit: true, url: now?.url, title: now?.title),
  );
  if (edited == null) return;
  // A new link with the old title untouched takes the title of its page.
  final keepPageTitle =
      edited.url != now?.url && edited.title == (now?.title ?? '');
  await attachments.editLink(
    id,
    edited.url,
    title: keepPageTitle ? null : edited.title,
  );
}

/// Asks before a card leaves the note (B9.5).
Future<bool> confirmRemove(BuildContext context) async =>
    await showAppDialog<bool>(
      context,
      (context) => AppDialog(
        key: const Key('remove-dialog'),
        title: context.tr('removeCardTitle'),
        content: Text(context.tr('removeCardBody')),
        actions: [
          AppButton(
            label: context.tr('cancel'),
            onPressed: () => Navigator.pop(context, false),
          ),
          AppButton.primary(
            key: const Key('remove-confirm'),
            label: context.tr('cardRemove'),
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    ) ??
    false;

/// Asks for a web link; null when the user cancels.
Future<String?> askLink(BuildContext context) async =>
    (await showAppDialog<({String url, String title})>(
      context,
      (context) => const _LinkDialog(edit: false),
    ))?.url;

/// Add link asks for the link. Edit link also shows the title, and both
/// fields start with the card's values.
class _LinkDialog extends StatefulWidget {
  final bool edit;
  final String? url;
  final String? title;
  const _LinkDialog({required this.edit, this.url, this.title});

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  late final _value = TextEditingController(text: widget.url ?? '');
  late final _title = TextEditingController(text: widget.title ?? '');
  String? _error;

  @override
  void dispose() {
    _value.dispose();
    _title.dispose();
    super.dispose();
  }

  void _save() {
    final normalized = normalizeWebLinkInput(_value.text);
    if (normalized == null) {
      setState(() => _error = context.tr('linkInvalid'));
      return;
    }
    Navigator.pop(context, (url: normalized, title: _title.text.trim()));
  }

  @override
  Widget build(BuildContext context) => AppDialog(
    key: const Key('link-dialog'),
    title: context.tr(widget.edit ? 'cardEditLink' : 'addLink'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const Key('link-field'),
          controller: _value,
          autofocus: true,
          keyboardType: TextInputType.url,
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          decoration: InputDecoration(
            hintText: context.tr('linkHint'),
            errorText: _error,
          ),
          onSubmitted: (_) => _save(),
        ),
        if (widget.edit) ...[
          const SizedBox(height: 12),
          TextField(
            key: const Key('link-title-field'),
            controller: _title,
            decoration: InputDecoration(labelText: context.tr('linkTitle')),
            onSubmitted: (_) => _save(),
          ),
        ],
      ],
    ),
    actions: [
      AppButton(
        label: context.tr('cancel'),
        onPressed: () => Navigator.pop(context),
      ),
      AppButton.primary(
        key: const Key('link-save'),
        label: context.tr('save'),
        onPressed: _save,
      ),
    ],
  );
}

/// The copy jobs at the place of their card: the file name while it
/// copies; Retry and Cancel when the copy failed (B9.6).
class AttachmentJobsLayer extends StatelessWidget {
  final AttachmentHandler attachments;
  final PaperView view;
  const AttachmentJobsLayer({
    super.key,
    required this.attachments,
    required this.view,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: attachments.jobs,
    builder: (context, jobs, _) {
      final c = context.colors;
      return Stack(
        children: [
          for (final job in jobs)
            Positioned(
              left: view.toScreen(job.at).dx,
              top: view.toScreen(job.at).dy,
              child: Container(
                key: Key('attachment-job-${job.source.name}'),
                constraints: const BoxConstraints(maxWidth: 440),
                padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(appPanelRadius),
                  border: Border.all(
                    color: job.state == AttachmentJobState.failed
                        ? c.danger
                        : c.border,
                  ),
                ),
                child: IntrinsicWidth(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (job.state == AttachmentJobState.copying)
                            Padding(
                              padding: const EdgeInsets.only(right: 10),
                              child: SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: c.icon,
                                ),
                              ),
                            ),
                          Flexible(
                            child: Text(
                              context
                                  .tr(
                                    job.state == AttachmentJobState.failed
                                        ? 'jobFailed'
                                        : 'jobCopying',
                                  )
                                  .replaceAll('{name}', job.source.name),
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: c.text, fontSize: 14),
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (job.state == AttachmentJobState.failed)
                            AppButton(
                              key: const Key('job-retry'),
                              label: context.tr('retry'),
                              onPressed: () => attachments.retry(job),
                            ),
                          AppButton(
                            key: const Key('job-cancel'),
                            label: context.tr('cancel'),
                            onPressed: () => attachments.cancel(job),
                          ),
                        ],
                      ),
                      if (job.state != AttachmentJobState.failed) ...[
                        const SizedBox(height: 6),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: LinearProgressIndicator(
                            key: Key('job-progress-${job.source.name}'),
                            minHeight: 3,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
