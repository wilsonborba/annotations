import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../domain/services/chart_table_draft.dart';
import '../../../domain/services/reports_chart_data.dart';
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

/// Linux's chart data editing screen. The chart is still saved by Reports;
/// this page never changes a registered note document format.
class ChartTablePage extends StatefulWidget {
  const ChartTablePage({
    super.key,
    this.source,
    this.isOwnerScopeCurrent,
    this.ownerScopeRevision,
    this.expectedOwnerScopeRevision,
  });
  final ReportsChartSourceTable? source;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;
  @override
  State<ChartTablePage> createState() => _ChartTablePageState();
}

class _ChartTablePageState extends State<ChartTablePage> {
  late final ChartTableDraft draft = ChartTableDraft(source: widget.source);
  late final TextEditingController title = TextEditingController(
    text: widget.source?.name ?? 'New table',
  );
  final horizontal = ScrollController(), vertical = ScrollController();
  final nodes = <String, FocusNode>{};
  int selectedRow = 0, selectedColumn = 0;
  String? error;
  bool expired = false;
  ModalRoute<dynamic>? ownedRoute;
  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(scopeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ownedRoute ??= ModalRoute.of(context);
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
      final route = ownedRoute;
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(scopeChanged);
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
    () => FocusNode(debugLabel: 'cell-$row-$column'),
  );
  void move(int row, int column) {
    final r = row.clamp(0, draft.cells.length - 1);
    final c = column.clamp(0, draft.headers.length - 1);
    setState(() {
      selectedRow = r;
      selectedColumn = c;
    });
    if (vertical.hasClients) {
      final offset = r * 48.0;
      if (offset < vertical.offset ||
          offset + 48 > vertical.offset + vertical.position.viewportDimension) {
        vertical.jumpTo(offset.clamp(0.0, vertical.position.maxScrollExtent));
      }
    }
    if (horizontal.hasClients) {
      final offset = 52 + c * 160.0;
      if (offset < horizontal.offset ||
          offset + 160 >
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

  void save() {
    if (expired || widget.isOwnerScopeCurrent?.call() == false) return;
    try {
      Navigator.of(context).pop(draft.toTable(title.text));
    } on FormatException catch (failure) {
      setState(() => error = failure.message);
    }
  }

  @override
  Widget build(BuildContext context) => expired
      ? const SizedBox.shrink()
      : Scaffold(
          appBar: AppBar(
            automaticallyImplyLeading: false,
            title: Text(context.tr('chartTableEditor')),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.tr('cancel')),
              ),
              FilledButton(
                key: const Key('chart-table-confirm'),
                onPressed: save,
                child: Text(context.tr('chartUseTable')),
              ),
              const SizedBox(width: 12),
            ],
          ),
          body: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 230,
                      child: TextField(
                        controller: title,
                        decoration: InputDecoration(
                          labelText: context.tr('title'),
                        ),
                      ),
                    ),
                    OutlinedButton(
                      key: const Key('chart-table-add-row'),
                      onPressed: draft.cells.length >= 1000
                          ? null
                          : () => setState(draft.addRow),
                      child: Text(context.tr('chartAddRow')),
                    ),
                    OutlinedButton(
                      key: const Key('chart-table-add-column'),
                      onPressed: draft.headers.length >= 52
                          ? null
                          : () => setState(draft.addColumn),
                      child: Text(context.tr('chartAddColumn')),
                    ),
                    SizedBox(
                      width: 190,
                      child: DropdownButtonFormField<ChartColumnType>(
                        key: ValueKey(
                          'chart-column-type-$selectedColumn-${draft.types[selectedColumn]}',
                        ),
                        initialValue: draft.types[selectedColumn],
                        decoration: InputDecoration(
                          labelText:
                              '${ChartTableDraft.columnLabel(selectedColumn)} · ${context.tr('chartColumnType')}',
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
                            setState(() => draft.types[selectedColumn] = type);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(context.tr('chartTableKeyboard')),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    error!,
                    key: const Key('chart-table-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              Expanded(
                child: Scrollbar(
                  controller: horizontal,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: horizontal,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: 52 + 160.0 * draft.headers.length,
                      child: Column(
                        children: [
                          Row(
                            children: [
                              const SizedBox(width: 52),
                              for (var c = 0; c < draft.headers.length; c++)
                                SizedBox(
                                  width: 160,
                                  child: Column(
                                    children: [
                                      TextButton(
                                        key: Key('chart-column-$c'),
                                        onPressed: () =>
                                            setState(() => selectedColumn = c),
                                        child: Text(
                                          ChartTableDraft.columnLabel(c),
                                        ),
                                      ),
                                      TextFormField(
                                        key: Key('chart-header-$c'),
                                        initialValue: draft.headers[c],
                                        decoration: const InputDecoration(
                                          isDense: true,
                                          border: OutlineInputBorder(),
                                        ),
                                        onChanged: (value) =>
                                            draft.headers[c] = value,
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
                                      width: 52,
                                      child: TextButton(
                                        key: Key('chart-row-$r'),
                                        onPressed: () =>
                                            move(r, selectedColumn),
                                        child: Text('${r + 1}'),
                                      ),
                                    ),
                                    for (
                                      var c = 0;
                                      c < draft.headers.length;
                                      c++
                                    )
                                      SizedBox(
                                        width: 160,
                                        child: Focus(
                                          onKeyEvent: (_, event) =>
                                              key(r, c, event),
                                          child: TextFormField(
                                            key: Key('chart-cell-$r-$c'),
                                            focusNode: node(r, c),
                                            initialValue: draft.cells[r][c],
                                            decoration: InputDecoration(
                                              isDense: true,
                                              filled:
                                                  selectedRow == r &&
                                                  selectedColumn == c,
                                              border:
                                                  const OutlineInputBorder(),
                                            ),
                                            onTap: () => setState(() {
                                              selectedRow = r;
                                              selectedColumn = c;
                                            }),
                                            onChanged: (value) =>
                                                draft.cells[r][c] = value,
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
        );
}
