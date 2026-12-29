import 'package:asodya_ui/asodya_ui.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../domain/services/card_content.dart' show parseCsvBytes;
import '../../../domain/services/chart_table_draft.dart';
import '../../../domain/services/reports_chart_data.dart';
import '../../../domain/services/reports_xlsx_data.dart';
import 'controls.dart';
import 'icons.dart';
import 'scope.dart';

Future<ReportsChartSourceTable?> showChartTablePage(
  BuildContext context, {
  ReportsChartSourceTable? source,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) => Navigator.of(context).push<ReportsChartSourceTable>(
  MaterialPageRoute(
    builder: (_) => ChartTablePage(
      source: source,
      isOwnerScopeCurrent: isOwnerScopeCurrent,
      ownerScopeRevision: ownerScopeRevision,
      expectedOwnerScopeRevision: expectedOwnerScopeRevision,
    ),
    fullscreenDialog: true,
  ),
);

Future<Map<String, Object?>?> showStandaloneTablePage(
  BuildContext context, {
  Map<String, Object?>? item,
  Future<void> Function(Map<String, Object?> item)? save,
  Future<void> Function(Map<String, Object?> item)? saveAtEnd,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) => Navigator.of(context).push<Map<String, Object?>>(
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => ChartTablePage(
      standalone: true,
      saveStandalone: save,
      saveStandaloneAtEnd: saveAtEnd,
      initialItem: item,
      isOwnerScopeCurrent: isOwnerScopeCurrent,
      ownerScopeRevision: ownerScopeRevision,
      expectedOwnerScopeRevision: expectedOwnerScopeRevision,
    ),
  ),
);

/// Opens [ChartTablePage] to edit an existing CSV or `.xlsx` attachment.
Future<bool?> showAttachmentTableEditorPage(
  BuildContext context, {
  required ChartTableDraft initialDraft,
  required String title,
  required Future<void> Function(ChartTableDraft draft) onSave,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) => Navigator.of(context).push<bool>(
  MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => ChartTablePage(
      initialDraft: initialDraft,
      initialTitle: title,
      allowTitleEdit: false,
      saveDraft: onSave,
      isOwnerScopeCurrent: isOwnerScopeCurrent,
      ownerScopeRevision: ownerScopeRevision,
      expectedOwnerScopeRevision: expectedOwnerScopeRevision,
    ),
  ),
);

enum _SelectionScope { cell, range, row, column }

/// Linux's chart data editing screen. The chart is still saved by Reports;
/// this page never changes a registered note document format.
class ChartTablePage extends StatefulWidget {
  const ChartTablePage({
    super.key,
    this.source,
    this.isOwnerScopeCurrent,
    this.ownerScopeRevision,
    this.expectedOwnerScopeRevision,
    this.standalone = false,
    this.initialItem,
    this.saveStandalone,
    this.saveStandaloneAtEnd,
    this.initialDraft,
    this.initialTitle,
    this.allowTitleEdit = true,
    this.saveDraft,
  });
  final ReportsChartSourceTable? source;
  final bool standalone;
  final Map<String, Object?>? initialItem;
  final Future<void> Function(Map<String, Object?> item)? saveStandalone;
  final Future<void> Function(Map<String, Object?> item)? saveStandaloneAtEnd;
  final ChartTableDraft? initialDraft;
  final String? initialTitle;
  final bool allowTitleEdit;
  final Future<void> Function(ChartTableDraft draft)? saveDraft;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;
  @override
  State<ChartTablePage> createState() => _ChartTablePageState();
}

class _ChartTablePageState extends State<ChartTablePage> {
  late ChartTableDraft draft =
      widget.initialDraft ??
      (widget.initialItem == null
          ? ChartTableDraft(source: widget.source)
          : ChartTableDraft.fromItem(widget.initialItem!));
  late final TextEditingController title = TextEditingController(
    text:
        widget.initialTitle ??
        widget.initialItem?['title'] as String? ??
        widget.source?.name ??
        'New table',
  );
  final horizontal = ScrollController(), vertical = ScrollController();
  final nodes = <String, FocusNode>{};
  final cellControllers = <String, TextEditingController>{};
  TextEditingController valueController(int r, int c) =>
      cellControllers.putIfAbsent(
        '$r:$c',
        () => TextEditingController(text: draft.cells[r][c]),
      );
  void resetCellControllers({bool immediate = false}) {
    final old = List<TextEditingController>.of(cellControllers.values);
    cellControllers.clear();
    if (immediate) {
      for (final controller in old) {
        controller.dispose();
      }
    } else if (old.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final controller in old) {
          controller.dispose();
        }
      });
    }
  }

  int selectedRow = 0, selectedColumn = 0, endRow = 0, endColumn = 0;
  int gridRevision = 0;
  List<double> columnWidths = [];
  bool _isCompactViewport(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 600;
  double _gutterWidth(BuildContext context) =>
      _isCompactViewport(context) ? 42.0 : 52.0;
  AsodyaColorTokens _tokens(BuildContext context) =>
      Theme.of(context).extension<AsodyaThemeExtension>()?.colors ??
      (Theme.of(context).brightness == Brightness.dark
          ? AsodyaColors.darkTokens
          : AsodyaColors.lightTokens);
  double columnLeft(int c) =>
      _gutterWidth(context) +
      columnWidths.take(c).fold<double>(0, (a, b) => a + b);
  double measuredWidth(String value) {
    final compact = _isCompactViewport(context);
    final text = value.runes.take(160).toList();
    final painter = TextPainter(
      text: TextSpan(
        text: String.fromCharCodes(text),
        style: Theme.of(
          context,
        ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = (painter.width + (compact ? 24 : 32)).clamp(
      compact ? 112.0 : 160.0,
      compact ? 260.0 : 360.0,
    );
    painter.dispose();
    return width;
  }

  void fitColumns() {
    // One bounded pass on load/import/structure, never once per painted row.
    columnWidths = [
      for (var c = 0; c < draft.headers.length; c++)
        measuredWidth(draft.headers[c]),
    ];
    for (final row in draft.cells.take(200)) {
      for (var c = 0; c < draft.headers.length; c++) {
        widenColumn(c, row[c]);
      }
    }
    if (draft.cells.length > 200) {
      for (var c = 0; c < draft.headers.length; c++) {
        widenColumn(c, draft.cells.last[c]);
      }
    }
  }

  void widenColumn(int c, String value) {
    final width = measuredWidth(value);
    if (width > columnWidths[c]) columnWidths[c] = width;
  }

  TextStyle cellStyle(int r, int c) {
    final style = draft.styleAt(r, c);
    final color = style['color'];
    return (Theme.of(context).textTheme.bodyLarge ?? const TextStyle())
        .copyWith(
          fontWeight: style['bold'] == true
              ? FontWeight.bold
              : FontWeight.normal,
          fontStyle: style['italic'] == true
              ? FontStyle.italic
              : FontStyle.normal,
          color: color is String
              ? Color(int.parse(color.substring(1, 7), radix: 16) | 0xff000000)
              : null,
        );
  }

  bool useSelection = false, importing = false, saving = false;
  late final tableItemId =
      widget.initialItem?['id'] as String? ??
      'table-${DateTime.now().microsecondsSinceEpoch}';
  _SelectionScope selection = _SelectionScope.cell;
  int get top => selection == _SelectionScope.column
      ? 0
      : selectedRow < endRow
      ? selectedRow
      : endRow;
  int get bottom => selection == _SelectionScope.column
      ? draft.cells.length - 1
      : selectedRow > endRow
      ? selectedRow
      : endRow;
  int get left => selection == _SelectionScope.row
      ? 0
      : selectedColumn < endColumn
      ? selectedColumn
      : endColumn;
  int get right => selection == _SelectionScope.row
      ? draft.headers.length - 1
      : selectedColumn > endColumn
      ? selectedColumn
      : endColumn;
  Iterable<(int, int)> get selectedCells sync* {
    for (var r = top; r <= bottom; r++) {
      for (var c = left; c <= right; c++) {
        yield (r, c);
      }
    }
  }

  bool selected(int r, int c) =>
      r >= top && r <= bottom && c >= left && c <= right;
  ChartColumnType? get selectedType {
    final values = selectedCells
        .map((cell) => draft.typeAt(cell.$1, cell.$2))
        .toSet();
    return values.length == 1 ? values.single : null;
  }

  String get selectionLabel =>
      '${ChartTableDraft.columnLabel(left)}${top + 1}:${ChartTableDraft.columnLabel(right)}${bottom + 1}';

  void cell(int r, int c) => setState(() {
    if (HardwareKeyboard.instance.isShiftPressed) {
      selection = _SelectionScope.range;
      endRow = r;
      endColumn = c;
    } else {
      selection = _SelectionScope.cell;
      selectedRow = endRow = r;
      selectedColumn = endColumn = c;
    }
  });

  void structure(void Function() action) {
    try {
      setState(() {
        action();
        selectedRow = selectedRow.clamp(0, draft.cells.length - 1);
        selectedColumn = selectedColumn.clamp(0, draft.headers.length - 1);
        endRow = selectedRow;
        endColumn = selectedColumn;
        selection = _SelectionScope.cell;
        resetCellControllers();
        fitColumns();
        gridRevision++;
        error = null;
      });
    } on FormatException catch (failure) {
      setState(() => error = context.tr(failure.message));
    }
  }

  Future<void> importFile() async {
    if (importing || expired || widget.isOwnerScopeCurrent?.call() == false) {
      return;
    }
    setState(() => importing = true);
    try {
      final file = await fs.openFile(
        acceptedTypeGroups: const [
          fs.XTypeGroup(label: 'CSV / Excel', extensions: ['csv', 'xlsx']),
        ],
      );
      if (file == null ||
          !mounted ||
          expired ||
          widget.isOwnerScopeCurrent?.call() == false) {
        return;
      }
      final bytes = await file.readAsBytes();
      final sourceId = 'import-${DateTime.now().microsecondsSinceEpoch}';
      final List<({String name, ChartTableDraft draft})> importedDrafts;
      if (file.name.toLowerCase().endsWith('.xlsx')) {
        final sheets = ReportsXlsxData.readRawSheets(bytes);
        importedDrafts = [
          for (final sheet in sheets)
            (
              name: sheets.length == 1
                  ? file.name
                  : '${file.name} - ${sheet.name}',
              draft: ChartTableDraft.fromRawMatrix(
                sheet.rows,
                sourceId: '$sourceId::${sheet.name}',
              ),
            ),
        ];
      } else {
        final matrix = parseCsvBytes(bytes, maxRows: 1001);
        importedDrafts = [
          if (matrix.isNotEmpty)
            (
              name: file.name,
              draft: ChartTableDraft.fromRawMatrix(matrix, sourceId: sourceId),
            ),
        ];
      }
      if (!mounted ||
          expired ||
          widget.isOwnerScopeCurrent?.call() == false ||
          importedDrafts.isEmpty) {
        return;
      }
      Future<({String name, ChartTableDraft draft})?> chooseSheet() async {
        final route = DialogRoute<({String name, ChartTableDraft draft})>(
          context: context,
          builder: (context) => SimpleDialog(
            title: Text(context.tr('chartSelectSheet')),
            children: [
              for (final entry in importedDrafts)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(context, entry),
                  child: Text(entry.name),
                ),
            ],
          ),
        );
        auxiliaryRoutes.add(route);
        try {
          return await Navigator.of(context).push(route);
        } finally {
          auxiliaryRoutes.remove(route);
        }
      }

      final chosen = importedDrafts.length == 1
          ? importedDrafts.single
          : await chooseSheet();
      if (chosen == null ||
          !mounted ||
          expired ||
          widget.isOwnerScopeCurrent?.call() == false) {
        return;
      }
      setState(() {
        draft = chosen.draft;
        title.text = chosen.name;
        selectedRow = endRow = 0;
        selectedColumn = endColumn = 0;
        selection = _SelectionScope.cell;
        resetCellControllers();
        fitColumns();
        gridRevision++;
        error = null;
      });
    } on Object {
      if (mounted && !expired) {
        setState(() => error = context.tr('chartImportFailed'));
      }
    } finally {
      if (mounted) setState(() => importing = false);
    }
  }

  String? error;
  bool expired = false;
  ModalRoute<dynamic>? ownedRoute;
  final auxiliaryRoutes = <Route<dynamic>>[];
  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(scopeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ownedRoute ??= ModalRoute.of(context);
    fitColumns();
  }

  void scopeChanged() {
    if (expired ||
        (widget.ownerScopeRevision?.value ==
                widget.expectedOwnerScopeRevision &&
            (widget.isOwnerScopeCurrent?.call() ?? true))) {
      return;
    }
    setState(() => expired = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final child in List.of(auxiliaryRoutes).reversed) {
        if (child.isActive) child.navigator?.removeRoute(child);
      }
      final route = ownedRoute;
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(scopeChanged);
    resetCellControllers(immediate: true);
    title.dispose();
    horizontal.dispose();
    vertical.dispose();
    for (final node in nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode node(int row, int column) => nodes.putIfAbsent(
    '$row:$column',
    () => FocusNode(debugLabel: 'cell-$row-$column')
      ..addListener(() {
        if (mounted) setState(() {});
      }),
  );
  void move(int row, int column) {
    final r = row.clamp(0, draft.cells.length - 1);
    final c = column.clamp(0, draft.headers.length - 1);
    setState(() {
      selectedRow = endRow = r;
      selectedColumn = endColumn = c;
      selection = _SelectionScope.cell;
    });
    if (vertical.hasClients) {
      final offset = r * 48.0;
      if (offset < vertical.offset ||
          offset + 48 > vertical.offset + vertical.position.viewportDimension) {
        vertical.jumpTo(offset.clamp(0.0, vertical.position.maxScrollExtent));
      }
    }
    if (horizontal.hasClients) {
      final offset = columnLeft(c);
      if (offset < horizontal.offset ||
          offset + columnWidths[c] >
              horizontal.offset + horizontal.position.viewportDimension) {
        horizontal.jumpTo(
          offset.clamp(0.0, horizontal.position.maxScrollExtent),
        );
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) node(r, c).requestFocus();
    });
  }

  KeyEventResult key(int r, int c, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      final next =
          r * draft.headers.length +
          c +
          (HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      final bounded = next.clamp(
        0,
        draft.cells.length * draft.headers.length - 1,
      );
      move(bounded ~/ draft.headers.length, bounded % draft.headers.length);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      move(r + (HardwareKeyboard.instance.isShiftPressed ? -1 : 1), c);
      return KeyEventResult.handled;
    }
    if (HardwareKeyboard.instance.isAltPressed) {
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        move(r + 1, c);
      } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        move(r - 1, c);
      } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        move(r, c - 1);
      } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
        move(r, c + 1);
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> save({bool placeAtEnd = false}) async {
    if (saving || expired || widget.isOwnerScopeCurrent?.call() == false) {
      return;
    }
    try {
      if (widget.saveDraft != null) {
        draft.validateForSave();
        setState(() {
          saving = true;
          error = null;
        });
        await widget.saveDraft!(draft);
        if (!mounted ||
            expired ||
            widget.isOwnerScopeCurrent?.call() == false) {
          return;
        }
        Navigator.of(context).pop(true);
        return;
      }
      final Object result = widget.standalone
          ? {...draft.toItem(id: tableItemId), 'title': title.text.trim()}
          : useSelection
          ? draft.selectedTable(title.text, top, left, bottom, right)
          : draft.toTable(title.text);
      if (widget.standalone && widget.saveStandalone != null) {
        setState(() {
          saving = true;
          error = null;
        });
        final persist = placeAtEnd
            ? widget.saveStandaloneAtEnd
            : widget.saveStandalone;
        await persist!(result as Map<String, Object?>);
        if (!mounted ||
            expired ||
            widget.isOwnerScopeCurrent?.call() == false) {
          return;
        }
      }
      if (mounted) Navigator.of(context).pop(result);
    } on FormatException catch (failure) {
      if (mounted) {
        setState(
          () => error = context
              .tr(failure.message)
              .replaceAll('{cell}', '${failure.source ?? ''}'),
        );
      }
    } on Object {
      if (mounted) {
        setState(() => error = context.tr('tableSaveFailed'));
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _toolbar(BuildContext context) {
    final tokens = _tokens(context);
    final compact = _isCompactViewport(context);
    final actionWidgets = <Widget>[
      AsodyaButton(
        key: const Key('chart-table-add-row'),
        label: context.tr('chartAddRow'),
        size: AsodyaButtonSize.small,
        variant: AsodyaButtonVariant.ghost,
        leading: const AsodyaIcon(AsodyaIcons.add, size: 14),
        onPressed: draft.cells.length >= 1000
            ? null
            : () => structure(draft.addRow),
      ),
      AsodyaButton(
        key: const Key('chart-table-add-column'),
        label: context.tr('chartAddColumn'),
        size: AsodyaButtonSize.small,
        variant: AsodyaButtonVariant.ghost,
        leading: const AsodyaIcon(AsodyaIcons.add, size: 14),
        onPressed: draft.headers.length >= 52
            ? null
            : () => structure(draft.addColumn),
      ),
      PopupMenuButton<String>(
        key: const Key('table-structure-menu'),
        tooltip: context.tr('tableStructure'),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: tokens.surfaceL2,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: tokens.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.tr('tableStructure'),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: tokens.inkPrimary,
                ),
              ),
              const SizedBox(width: 6),
              AsodyaIcon(
                AsodyaIcons.chevronDown,
                size: 14,
                color: tokens.inkMuted,
              ),
            ],
          ),
        ),
        onSelected: (action) => structure(() {
          switch (action) {
            case 'insert-row':
              draft.insertRow(selectedRow);
            case 'delete-row':
              draft.deleteRow(selectedRow);
            case 'insert-column':
              draft.insertColumn(selectedColumn);
            case 'delete-column':
              draft.deleteColumn(selectedColumn);
          }
        }),
        itemBuilder: (_) => [
          for (final action in [
            'insert-row',
            'delete-row',
            'insert-column',
            'delete-column',
          ])
            PopupMenuItem(
              value: action,
              key: Key('table-$action'),
              child: Text(
                context.tr(switch (action) {
                  'insert-row' => 'tableInsertRow',
                  'delete-row' => 'tableDeleteRow',
                  'insert-column' => 'tableInsertColumn',
                  _ => 'tableDeleteColumn',
                }),
              ),
            ),
        ],
      ),
      if (!widget.standalone && widget.saveDraft == null)
        FilterChip(
          key: const Key('table-use-selection'),
          label: Text('${context.tr('tableUseSelection')} $selectionLabel'),
          selected: useSelection,
          onSelected: (v) => setState(() => useSelection = v),
        ),
      if (widget.standalone) ...[
        IconButton(
          key: const Key('table-bold'),
          tooltip: context.tr('bold'),
          icon: const AppIcon(AppIcons.bold),
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(
            () => draft.format(
              selectedCells,
              'bold',
              draft.styleAt(selectedRow, selectedColumn)['bold'] != true,
            ),
          ),
        ),
        IconButton(
          key: const Key('table-italic'),
          tooltip: context.tr('italic'),
          icon: const AppIcon(AppIcons.italic),
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(
            () => draft.format(
              selectedCells,
              'italic',
              draft.styleAt(selectedRow, selectedColumn)['italic'] != true,
            ),
          ),
        ),
        for (final color in const [
          '#000000FF',
          '#DC2626FF',
          '#1D4ED8FF',
          '#15803DFF',
          '#7E22CEFF',
        ])
          IconButton(
            key: Key('table-color-$color'),
            tooltip: '${context.tr('textColor')} $color',
            visualDensity: VisualDensity.compact,
            icon: Container(
              width: 16,
              height: 16,
              decoration: BoxDecoration(
                color: Color(
                  int.parse(color.substring(1, 7), radix: 16) | 0xff000000,
                ),
                borderRadius: BorderRadius.circular(3),
                border: Border.all(color: tokens.inkPrimary, width: 1.5),
              ),
            ),
            onPressed: () => setState(
              () => draft.format(selectedCells, 'color', color),
            ),
          ),
      ],
      SizedBox(
        width: compact ? 156 : 190,
        child: DropdownButtonFormField<ChartColumnType>(
          isExpanded: true,
          key: ValueKey('chart-column-type-$selectionLabel-$selectedType'),
          initialValue: selectedType,
          decoration: InputDecoration(
            isDense: true,
            labelText: '$selectionLabel · ${context.tr('tableDataType')}',
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 8,
            ),
          ),
          items: [
            for (final type in ChartColumnType.values)
              DropdownMenuItem(
                value: type,
                child: Text(context.tr('chartType${type.name}')),
              ),
          ],
          onChanged: (type) {
            if (type != null) {
              setState(() {
                draft.setType(selectedCells, type);
                if (selection == _SelectionScope.column) {
                  draft.types[selectedColumn] = type;
                }
              });
            }
          },
        ),
      ),
    ];

    return Container(
      padding: EdgeInsets.fromLTRB(
        compact ? 10 : 16,
        compact ? 6 : 8,
        compact ? 10 : 16,
        compact ? 6 : 10,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceL1,
        border: Border(bottom: BorderSide(color: tokens.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (compact)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < actionWidgets.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    actionWidgets[i],
                  ],
                ],
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: actionWidgets,
            ),
          SizedBox(height: compact ? 6 : 8),
          Row(
            children: [
              AsodyaBadge(
                label: selectionLabel,
                tone: AsodyaBadgeTone.neutral,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  key: const Key('table-cell-value'),
                  controller: valueController(selectedRow, selectedColumn),
                  decoration: InputDecoration(
                    labelText: context.tr('tableCellValue'),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                  onChanged: (value) => setState(() {
                    draft.cells[selectedRow][selectedColumn] = value;
                    widenColumn(selectedColumn, value);
                  }),
                ),
              ),
              if (!compact) ...[
                const SizedBox(width: 10),
                Tooltip(
                  message: context.tr('chartTableKeyboard'),
                  child: AsodyaBadge(
                    label: '${draft.cells.length} × ${draft.headers.length}',
                    tone: AsodyaBadgeTone.neutral,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (expired) return const SizedBox.shrink();
    final tokens = _tokens(context);
    final compact = _isCompactViewport(context);
    final gutter = _gutterWidth(context);
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final saveLabel = context.tr(
      saving
          ? 'tableSaving'
          : widget.saveDraft != null
          ? 'save'
          : widget.standalone
          ? (widget.initialItem == null ? 'tableInsert' : 'save')
          : 'chartUseTable',
    );
    return PopScope(
      canPop: !saving,
      child: AbsorbPointer(
        absorbing: saving,
        child: ExcludeFocus(
          excluding: saving,
          child: Scaffold(
            backgroundColor: tokens.canvas,
            appBar: AppBar(
              backgroundColor: tokens.surfaceL1,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              scrolledUnderElevation: 0,
              shape: Border(bottom: BorderSide(color: tokens.border)),
              automaticallyImplyLeading: false,
              leading: compact
                  ? IconButton(
                      tooltip: context.tr('cancel'),
                      onPressed: saving
                          ? null
                          : () => Navigator.of(context).pop(),
                      icon: AsodyaIcon(
                        AsodyaIcons.close,
                        size: 18,
                        color: tokens.inkPrimary,
                      ),
                    )
                  : null,
              titleSpacing: compact ? 4 : 16,
              title: Row(
                children: [
                  if (wide) ...[
                    AsodyaIcon(
                      AsodyaIcons.table,
                      size: 18,
                      color: tokens.brandPurple,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      context.tr(
                        widget.standalone || widget.saveDraft != null
                            ? 'tableEditor'
                            : 'chartTableEditor',
                      ),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: tokens.inkPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: 16),
                  ],
                  Expanded(
                    child: widget.allowTitleEdit
                        ? TextField(
                            key: const Key('table-title'),
                            controller: title,
                            decoration: InputDecoration(
                              hintText: context.tr('title'),
                              isDense: true,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                            ),
                          )
                        : Text(
                            title.text,
                            key: const Key('table-title-readonly'),
                            overflow: TextOverflow.ellipsis,
                          ),
                  ),
                ],
              ),
              actions: [
                Tooltip(
                  message: context.tr('chartImportFormats'),
                  child: AppButton.subtle(
                    key: const Key('table-import'),
                    iconOnly: MediaQuery.sizeOf(context).width < 1050,
                    label: context.tr('chartImportTable'),
                    icon: AppIcons.upload,
                    onPressed: importing ? null : importFile,
                  ),
                ),
                if (!compact) ...[
                  const SizedBox(width: 6),
                  AsodyaButton(
                    label: context.tr('cancel'),
                    size: AsodyaButtonSize.small,
                    variant: AsodyaButtonVariant.ghost,
                    onPressed: saving
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                ],
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: AsodyaButton(
                    key: const Key('chart-table-confirm'),
                    label: saveLabel,
                    size: AsodyaButtonSize.small,
                    variant: AsodyaButtonVariant.primary,
                    onPressed: saving ? null : save,
                  ),
                ),
              ],
            ),
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _toolbar(context),
                AnimatedSize(
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 180),
                  alignment: Alignment.topCenter,
                  child: error == null
                      ? const SizedBox.shrink()
                      : Semantics(
                          liveRegion: true,
                          child: Container(
                            margin: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: tokens.surfaceL2,
                              border: Border.all(
                                color: tokens.semantic.danger.border,
                              ),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  error!,
                                  key: const Key('chart-table-error'),
                                  style: TextStyle(color: tokens.inkPrimary),
                                ),
                                if (error ==
                                        context.tr('tablePlacementRejected') &&
                                    widget.saveStandaloneAtEnd != null) ...[
                                  const SizedBox(height: 8),
                                  AsodyaButton(
                                    key: const Key('table-place-at-end'),
                                    label: context.tr('tablePlaceAtEnd'),
                                    size: AsodyaButtonSize.small,
                                    variant: AsodyaButtonVariant.secondary,
                                    onPressed: () => save(placeAtEnd: true),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Scrollbar(
                    controller: horizontal,
                    thumbVisibility: true,
                    child: SingleChildScrollView(
                      controller: horizontal,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        key: ValueKey('table-grid-$gridRevision'),
                        width:
                            gutter +
                            columnWidths.fold<double>(0, (a, b) => a + b),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                SizedBox(width: gutter),
                                for (
                                  var c = 0;
                                  c < draft.headers.length;
                                  c++
                                )
                                  SizedBox(
                                    width: columnWidths[c],
                                    child: Column(
                                      children: [
                                        TextButton(
                                          key: Key('chart-column-$c'),
                                          onPressed: () => setState(() {
                                            selectedColumn = endColumn = c;
                                            endRow = selectedRow;
                                            selection = _SelectionScope.column;
                                          }),
                                          child: Text(
                                            ChartTableDraft.columnLabel(c),
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelSmall
                                                ?.copyWith(
                                                  color:
                                                      selection ==
                                                              _SelectionScope
                                                                  .column &&
                                                          selectedColumn == c
                                                      ? tokens.brandPurple
                                                      : tokens.inkMuted,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                          ),
                                        ),
                                        TextFormField(
                                          key: Key('chart-header-$c'),
                                          initialValue: draft.headers[c],
                                          decoration: InputDecoration(
                                            isDense: true,
                                            filled: true,
                                            fillColor: tokens.surfaceL2,
                                            border: OutlineInputBorder(
                                              borderRadius: BorderRadius.zero,
                                              borderSide: BorderSide(
                                                color: tokens.border,
                                                width: .75,
                                              ),
                                            ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius: BorderRadius.zero,
                                              borderSide: BorderSide(
                                                color: tokens.border,
                                                width: .75,
                                              ),
                                            ),
                                          ),
                                          onChanged: (value) => setState(() {
                                            draft.headers[c] = value;
                                            widenColumn(c, value);
                                          }),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            Expanded(
                              child: Scrollbar(
                                controller: vertical,
                                thumbVisibility: true,
                                child: ListView.builder(
                                  controller: vertical,
                                  itemCount: draft.cells.length,
                                  itemExtent: 48,
                                  itemBuilder: (_, r) => Row(
                                    children: [
                                      SizedBox(
                                        width: gutter,
                                        child: TextButton(
                                          key: Key('chart-row-$r'),
                                          style: TextButton.styleFrom(
                                            padding: EdgeInsets.zero,
                                            minimumSize: Size(gutter, 44),
                                          ),
                                          onPressed: () => setState(() {
                                            selectedRow = endRow = r;
                                            endColumn = selectedColumn;
                                            selection = _SelectionScope.row;
                                          }),
                                          child: Text(
                                            '${r + 1}',
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelSmall
                                                ?.copyWith(
                                                  color:
                                                      selection ==
                                                              _SelectionScope
                                                                  .row &&
                                                          selectedRow == r
                                                      ? tokens.brandPurple
                                                      : tokens.inkMuted,
                                                ),
                                          ),
                                        ),
                                      ),
                                      for (
                                        var c = 0;
                                        c < draft.headers.length;
                                        c++
                                      )
                                        SizedBox(
                                          width: columnWidths[c],
                                          child: Focus(
                                            onKeyEvent: (_, event) =>
                                                key(r, c, event),
                                            child: Stack(
                                              children: [
                                                TextFormField(
                                                  key: Key('chart-cell-$r-$c'),
                                                  focusNode: node(r, c),
                                                  controller:
                                                      valueController(r, c),
                                                  decoration: InputDecoration(
                                                    isDense: true,
                                                    filled: true,
                                                    fillColor: selected(r, c)
                                                        ? tokens.surfaceL2
                                                        : tokens.surfaceL1,
                                                    contentPadding:
                                                        EdgeInsets.symmetric(
                                                          horizontal: compact
                                                              ? 8
                                                              : 12,
                                                          vertical: 14,
                                                        ),
                                                    enabledBorder:
                                                        OutlineInputBorder(
                                                          borderRadius:
                                                              BorderRadius.zero,
                                                          borderSide:
                                                              BorderSide(
                                                                color:
                                                                    selected(
                                                                      r,
                                                                      c,
                                                                    )
                                                                    ? tokens
                                                                          .brandPurple
                                                                    : tokens
                                                                          .border,
                                                                width:
                                                                    selected(
                                                                      r,
                                                                      c,
                                                                    )
                                                                    ? 1.5
                                                                    : .5,
                                                              ),
                                                        ),
                                                    focusedBorder:
                                                        OutlineInputBorder(
                                                          borderRadius:
                                                              BorderRadius.zero,
                                                          borderSide:
                                                              BorderSide(
                                                                color: tokens
                                                                    .brandPurple,
                                                                width: 2,
                                                              ),
                                                        ),
                                                  ),
                                                  style: cellStyle(r, c)
                                                      .copyWith(
                                                        color:
                                                            node(r, c).hasFocus
                                                            ? cellStyle(
                                                                r,
                                                                c,
                                                              ).color
                                                            : Colors
                                                                  .transparent,
                                                      ),
                                                  onTap: () => cell(r, c),
                                                  onChanged: (value) =>
                                                      setState(() {
                                                        draft.cells[r][c] =
                                                            value;
                                                        widenColumn(c, value);
                                                      }),
                                                ),
                                                if (!node(r, c).hasFocus)
                                                  Positioned.fill(
                                                    child: ExcludeSemantics(
                                                      child: IgnorePointer(
                                                        child: Padding(
                                                          padding:
                                                              EdgeInsets.symmetric(
                                                                horizontal:
                                                                    compact
                                                                    ? 8
                                                                    : 12,
                                                              ),
                                                          child: Align(
                                                            alignment:
                                                                AlignmentDirectional
                                                                    .centerStart,
                                                            child: Text(
                                                              draft.cells[r][c],
                                                              key: Key(
                                                                'chart-cell-display-$r-$c',
                                                              ),
                                                              style: cellStyle(
                                                                r,
                                                                c,
                                                              ),
                                                              maxLines: 1,
                                                              softWrap: false,
                                                              overflow:
                                                                  TextOverflow
                                                                      .ellipsis,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
