import 'dart:math' as math;
import 'package:asodya_ui/asodya_ui.dart';
import 'package:file_selector/file_selector.dart' as fs;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../dal/remote/api_adapter.dart';
import '../../../domain/models/reports_embed_data.dart';
import '../../../domain/services/card_content.dart' show parseCsvBytes;
import '../../../domain/services/chart_table_draft.dart';
import '../../../domain/services/reports_chart_data.dart';
import '../../../domain/services/reports_embed_source.dart';
import '../../../domain/services/reports_xlsx_data.dart';
import 'chart_table_page.dart';
import 'controls.dart';
import 'icons.dart';
import 'reports_embed_card.dart';
import 'scope.dart';
import 'theme.dart';
import 'tokens.dart';

typedef NoteReportsChartCreator =
    Future<ReportsEmbedReference> Function({
      required Map<String, Object?> item,
      required String operationKey,
    });

Future<ReportsEmbedReference?> showReportsCreateDialog(
  BuildContext context, {
  required String projectName,
  required List<ReportsTemplateChoice> templates,
  required List<ReportsChartSourceTable> tables,
  required NoteReportsChartCreator create,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
  Future<ReportsEmbedData> Function(ReportsEmbedReference)? preview,
  bool? allowTableEditing,
  Future<List<ReportsChartSourceTable>> Function()? importTables,
  Future<ReportsChartSourceTable?> Function(
    ReportsChartSourceTable previous,
    ReportsChartSourceTable edited,
  )?
  onTableEdited,
}) {
  if (isOwnerScopeCurrent?.call() == false) {
    return Future.value(null);
  }
  final supported = templates.where(_supportsSingleColumnSlots).toList();
  final order = {for (var i = 0; i < supported.length; i++) supported[i]: i};
  supported.sort((a, b) {
    final version = b.version.compareTo(a.version);
    return version != 0 ? version : order[a]!.compareTo(order[b]!);
  });
  final editTables = allowTableEditing ?? true;
  Widget editor(BuildContext dialogContext) => _ReportsCreateDialog(
    projectName: projectName,
    templates: supported,
    tables: tables,
    create: create,
    preview: preview,
    isOwnerScopeCurrent: isOwnerScopeCurrent,
    ownerScopeRevision: ownerScopeRevision,
    expectedOwnerScopeRevision: expectedOwnerScopeRevision,
    allowTableEditing: editTables,
    importTables: importTables,
    onTableEdited: onTableEdited,
  );
  return showDialog<ReportsEmbedReference>(
    context: context,
    barrierColor: Colors.transparent,
    builder: editor,
  );
}

bool _supportsSingleColumnSlots(ReportsTemplateChoice template) {
  for (final slot in template.slots) {
    final min = slot['min_count'];
    final max = slot['max_count'];
    if (min is! int || max is! int || min > 1 || max < 1) return false;
  }
  return template.kind == 'chart';
}

class _ReportsCreateDialog extends StatefulWidget {
  const _ReportsCreateDialog({
    required this.projectName,
    required this.templates,
    required this.tables,
    required this.create,
    required this.preview,
    required this.isOwnerScopeCurrent,
    required this.ownerScopeRevision,
    required this.expectedOwnerScopeRevision,
    required this.allowTableEditing,
    required this.importTables,
    required this.onTableEdited,
  });

  final String projectName;
  final List<ReportsTemplateChoice> templates;
  final List<ReportsChartSourceTable> tables;
  final NoteReportsChartCreator create;
  final Future<ReportsEmbedData> Function(ReportsEmbedReference)? preview;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;
  final bool allowTableEditing;
  final Future<List<ReportsChartSourceTable>> Function()? importTables;
  final Future<ReportsChartSourceTable?> Function(
    ReportsChartSourceTable previous,
    ReportsChartSourceTable edited,
  )?
  onTableEdited;

  @override
  State<_ReportsCreateDialog> createState() => _ReportsCreateDialogState();
}

class _ReportsCreateDialogState extends State<_ReportsCreateDialog> {
  final _title = TextEditingController();
  final _optionValues = <String, TextEditingController>{};
  final _mapping = <String, String>{};
  String _operationKey = _newOperationKey();
  Map<String, Object?>? _pendingItem;
  String? _templateSelectionId;
  String? _tableId;
  String? _error;
  bool _saving = false;
  ReportsEmbedReference? _createdReference;
  ReportsEmbedData? _preview;
  bool _operationConflict = false;
  late final List<ReportsChartSourceTable> _tables = [...widget.tables];
  bool _scopeExpired = false;
  ModalRoute<dynamic>? _ownedRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ownedRoute ??= ModalRoute.of(context);
  }

  bool _importing = false;
  Future<void> _importTable() async {
    if (!_editingEnabled || !_scopeCurrent || _importing) return;
    setState(() {
      _importing = true;
      _error = null;
    });
    try {
      List<ReportsChartSourceTable> imported;
      if (widget.importTables != null) {
        imported = await widget.importTables!();
      } else {
        final file = await fs.openFile(
          acceptedTypeGroups: const [
            fs.XTypeGroup(label: 'CSV / Excel', extensions: ['csv', 'xlsx']),
          ],
        );
        if (!_scopeCurrent || file == null) return;
        final bytes = await file.readAsBytes();
        if (!_scopeCurrent) return;
        final id = 'import-${DateTime.now().microsecondsSinceEpoch}';
        if (file.name.toLowerCase().endsWith('.xlsx')) {
          try {
            imported = ReportsXlsxData.parse(
              fileId: id,
              name: file.name,
              bytes: bytes,
            );
          } on FormatException {
            final sheets = ReportsXlsxData.readRawSheets(bytes);
            imported = [
              for (final sheet in sheets)
                if (sheet.rows.isNotEmpty)
                  ChartTableDraft.fromRawMatrixForChart(
                    sheet.rows,
                    sourceId: '$id::${sheet.name}',
                  ).editableSource(
                    sheets.length == 1
                        ? file.name
                        : '${file.name} - ${sheet.name}',
                  ),
            ];
          }
        } else {
          try {
            imported = [
              ReportsChartSourceTable.parse(
                fileId: id,
                name: file.name,
                bytes: bytes,
              ),
            ];
          } on FormatException {
            final matrix = parseCsvBytes(bytes, maxRows: 1001);
            if (matrix.isEmpty) {
              throw const FormatException('The selected table is empty.');
            }
            imported = [
              ChartTableDraft.fromRawMatrixForChart(
                matrix,
                sourceId: id,
              ).editableSource(file.name),
            ];
          }
        }
      }
      if (!mounted || !_scopeCurrent || imported.isEmpty) return;
      setState(() {
        _tables.addAll(imported);
        _tableId = imported.first.selectionId;
        _sourceChanged();
      });
    } on Object {
      if (mounted && _scopeCurrent) {
        setState(() => _error = context.tr('chartImportFailed'));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _editTable({bool createNew = false}) async {
    if (!_editingEnabled || !_scopeCurrent) return;
    final old = createNew ? null : _table;
    final result = await showChartTablePage(
      context,
      source: old,
      isOwnerScopeCurrent: widget.isOwnerScopeCurrent,
      ownerScopeRevision: widget.ownerScopeRevision,
      expectedOwnerScopeRevision: widget.expectedOwnerScopeRevision,
    );
    if (!mounted || !_scopeCurrent || result == null) return;
    var finalTable = result;
    if (!createNew && old != null && widget.onTableEdited != null) {
      try {
        final persisted = await widget.onTableEdited!(old, result);
        if (!mounted || !_scopeCurrent) return;
        if (persisted != null) finalTable = persisted;
      } on Object {
        // Keep the edited in-memory chart source even if note-card persistence fails.
      }
    }
    setState(() {
      final replaceIds = <String>{
        finalTable.selectionId,
        if (old != null) old.selectionId,
      };
      final existingIdx = _tables.indexWhere(
        (candidate) => replaceIds.contains(candidate.selectionId),
      );
      _tables.removeWhere(
        (candidate) => replaceIds.contains(candidate.selectionId),
      );
      if (existingIdx >= 0 && existingIdx <= _tables.length) {
        _tables.insert(existingIdx, finalTable);
      } else {
        _tables.add(finalTable);
      }
      _tableId = finalTable.selectionId;
      _sourceChanged();
    });
  }

  static String _newOperationKey() {
    final random = math.Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  List<ReportsTemplateChoice> get _availableTemplates {
    final table = _table;
    final selected = <String>{};
    return [
      for (final candidate in widget.templates)
        if ((table == null ||
                candidate.slots.every((slot) {
                  if (slot['is_required'] != true || slot['min_count'] == 0) {
                    return true;
                  }
                  return table.columns.any(
                    (column) => _slotAccepts(slot, column),
                  );
                })) &&
            selected.add(candidate.templateId))
          candidate,
    ];
  }

  ReportsTemplateChoice? get _template {
    final available = _availableTemplates;
    for (final candidate in available) {
      if (candidate.selectionId == _templateSelectionId) return candidate;
    }
    return available.firstOrNull;
  }

  void _sourceChanged() {
    _mapping.clear();
    final selected = _template?.selectionId;
    if (selected != _templateSelectionId) {
      _templateSelectionId = selected;
      _syncTemplateDefaults();
    }
  }

  void _selectTemplate(String? value) {
    if (value == null || !_editingEnabled) return;
    setState(() {
      final oldTemplate = _template;
      final wasTemplateDefault =
          _title.text.trim().isEmpty ||
          _title.text.trim() == oldTemplate?.title.trim();
      _templateSelectionId = value;
      _mapping.clear();
      final newTemplate = _template;
      if (wasTemplateDefault && newTemplate != null) {
        _title.text = newTemplate.title;
      }
      _syncTemplateDefaults();
    });
  }

  ReportsChartSourceTable? get _table {
    for (final candidate in _tables) {
      if (candidate.selectionId == _tableId) return candidate;
    }
    return _tables.firstOrNull;
  }

  bool get _scopeCurrent =>
      !_scopeExpired && (widget.isOwnerScopeCurrent?.call() ?? true);
  bool get _editingEnabled => !_saving && !_importing && _pendingItem == null;

  @override
  void initState() {
    super.initState();
    _tableId = _tables.firstOrNull?.selectionId;
    _templateSelectionId = _availableTemplates.firstOrNull?.selectionId;
    widget.ownerScopeRevision?.addListener(_scopeChanged);
    _syncTemplateDefaults();
  }

  void _scopeChanged() {
    if (widget.ownerScopeRevision?.value == widget.expectedOwnerScopeRevision &&
        _scopeCurrent) {
      return;
    }
    if (_scopeExpired) return;
    setState(() => _scopeExpired = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = _ownedRoute;
      if (mounted && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  void _syncTemplateDefaults() {
    final template = _template;
    if (template == null) return;
    if (_title.text.trim().isEmpty) _title.text = template.title;
    _mapping.clear();
    for (final option in template.options) {
      final name = option['option_name'];
      final defaultValue = option['default_value'];
      if (name is String && defaultValue is String) {
        final allowed = option['allowed_values'];
        final values = allowed is List
            ? allowed.whereType<String>().toList(growable: false)
            : const <String>[];
        final selectedDefault =
            values.isNotEmpty && !values.contains(defaultValue)
            ? values.first
            : defaultValue;
        _optionValues.putIfAbsent(name, () => TextEditingController());
        _optionValues[name]!.text = selectedDefault;
      }
    }
  }

  bool _slotAccepts(
    Map<String, dynamic> slot,
    ReportsChartSourceColumn column,
  ) {
    final accepted = slot['accepted_types'];
    if (accepted is! List || accepted.isEmpty) return true;
    final types = accepted.whereType<String>().toSet();
    if (column.type == 'integer' || column.type == 'float') {
      return types.contains('integer') || types.contains('float');
    }
    return types.contains(column.type);
  }

  bool get _canSubmit {
    if (_operationConflict || _importing) return false;
    if (_createdReference != null) return !_saving && _scopeCurrent;
    if (_pendingItem != null) return !_saving && _scopeCurrent;
    final template = _template;
    final table = _table;
    if (_saving || !_scopeCurrent || template == null || table == null) {
      return false;
    }
    if (_title.text.trim().isEmpty || _mapping.isEmpty) return false;
    for (final slot in template.slots) {
      if (slot['is_required'] == true &&
          !_mapping.containsKey(slot['slot_name'])) {
        return false;
      }
    }
    for (final option in template.options) {
      final name = option['option_name'];
      final kind = option['value_type'];
      final value = name is String ? _optionValues[name]?.text.trim() : null;
      if (value == null) continue;
      if (kind == 'int' && int.tryParse(value) == null) return false;
      if (kind == 'float') {
        final parsed = double.tryParse(value);
        if (parsed == null || !parsed.isFinite) return false;
      }
      if (kind == 'bool' && value != 'true' && value != 'false') return false;
      final allowed = option['allowed_values'];
      if (allowed is List && allowed.isNotEmpty && !allowed.contains(value)) {
        return false;
      }
    }
    return true;
  }

  Map<String, Object?> _configFor(ReportsTemplateChoice template) {
    final config = <String, Object?>{};
    for (final option in template.options) {
      final name = option['option_name'];
      final kind = option['value_type'];
      if (name is! String || kind is! String) continue;
      final raw = _optionValues[name]?.text.trim();
      if (raw == null) continue;
      final value = switch (kind) {
        'bool' => raw == 'true',
        'int' => int.tryParse(raw),
        'float' => double.tryParse(raw),
        _ => raw,
      };
      if (value != null) config[name] = value;
    }
    return config;
  }

  Future<void> _submit() async {
    final template = _template;
    final table = _table;
    if (!_canSubmit) return;
    if (_createdReference != null && _preview?.canRender == true) {
      Navigator.of(context).pop(_createdReference);
      return;
    }
    var item = _pendingItem;
    if (item == null) {
      if (template == null || table == null) return;
      final mapping = Map<String, String>.from(_mapping);
      final rows = table.rows;
      item = <String, Object?>{
        'title': _title.text.trim(),
        'source_app': 'annotations',
        'template_id': template.templateId,
        'template_version': template.version,
        'audience': 'personal',
        'mapping': mapping,
        'config': _configFor(template),
        'rows': rows,
      };
      try {
        validateReportsChartPayload(mapping: mapping, rows: rows);
      } on FormatException catch (error) {
        setState(() => _error = error.message);
        return;
      }
      _pendingItem = item;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final reference =
          _createdReference ??
          await widget.create(item: item, operationKey: _operationKey);
      if (!mounted || !_scopeCurrent) return;
      if (widget.preview == null) {
        Navigator.of(context).pop(reference);
      } else {
        _createdReference = reference;
        final data = await widget.preview!(reference);
        if (!mounted || !_scopeCurrent) return;
        setState(() {
          _preview = data;
          if (!data.canRender) _error = context.tr('chartPreviewFailed');
        });
      }
    } on ApiError catch (error) {
      if (!mounted || !_scopeCurrent) return;
      if (_createdReference != null) {
        setState(() {
          _preview = const ReportsEmbedData(
            state: ReportsEmbedState.unavailable,
            reference: null,
          );
          _error = context.tr('chartPreviewFailed');
        });
        return;
      }
      setState(() {
        final operationKeyConflict =
            error.status == 409 &&
            error.details?['code'] == 'operation_key_conflict';
        _operationConflict = operationKeyConflict;
        _error = context.tr(
          operationKeyConflict
              ? 'reportsCreateOperationConflict'
              : 'reportsCreateFailed',
        );
        if (error.status == 400 || error.status == 422) {
          // NotesAPI records these remote validation rejections as terminal
          // for this digest. A changed intent therefore needs a fresh key.
          _pendingItem = null;
          _operationKey = _newOperationKey();
        }
      });
    } on Object {
      if (mounted && _scopeCurrent) {
        setState(() {
          if (_createdReference != null) {
            _preview = const ReportsEmbedData(
              state: ReportsEmbedState.unavailable,
              reference: null,
            );
          }
          _error = context.tr(
            _createdReference == null
                ? 'reportsCreateFailed'
                : 'chartPreviewFailed',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(_scopeChanged);
    _title.dispose();
    for (final controller in _optionValues.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_scopeExpired) return const SizedBox.shrink();
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 840) {
      return _buildDesktopStudio(context);
    }
    return _buildCompactDialog(context);
  }

  Widget _buildDesktopStudio(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final template = _template;
    final table = _table;
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = math.min(1080.0, size.width - 48);
    final dialogHeight = math.min(740.0, size.height - 48);

    return Dialog(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(appPanelRadius),
        side: BorderSide(color: c.border),
      ),
      child: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 14),
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(bottom: BorderSide(color: c.border)),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(appPanelRadius),
                ),
              ),
              child: Row(
                children: [
                  AppIcon(AppIcons.chartBar, size: 20, color: c.icon),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr('reportsCreateTitle'),
                          style: text.titleMedium,
                        ),
                        if (widget.projectName.isNotEmpty)
                          Text(
                            '${context.tr('reportsProjectsTitle')}: ${widget.projectName}',
                            style: text.bodySmall?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  AppIconButton(
                    icon: AppIcons.close,
                    label: context.tr('cancel'),
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 440,
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border(right: BorderSide(color: c.border)),
                      ),
                      child: ListView(
                        padding: const EdgeInsets.all(18),
                        children: [
                          _sectionHeading(
                            context,
                            context.tr('chartSourceStep'),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            key: const Key('reports-create-title'),
                            controller: _title,
                            enabled: _editingEnabled,
                            decoration: InputDecoration(
                              labelText: context.tr('title'),
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 10),
                          _tableDropdown(context, table),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              Tooltip(
                                message: context.tr('chartImportFormats'),
                                child: AsodyaButton(
                                  key: const Key('reports-create-import-table'),
                                  label: context.tr(
                                    _importing ? 'loading' : 'chartImportTable',
                                  ),
                                  size: AsodyaButtonSize.small,
                                  variant: AsodyaButtonVariant.secondary,
                                  leading: const AsodyaIcon(
                                    AsodyaIcons.upload,
                                    size: 14,
                                  ),
                                  onPressed: _editingEnabled
                                      ? _importTable
                                      : null,
                                ),
                              ),
                              if (widget.allowTableEditing) ...[
                                AsodyaButton(
                                  key: const Key('reports-create-new-table'),
                                  label: context.tr('chartNewTable'),
                                  size: AsodyaButtonSize.small,
                                  variant: AsodyaButtonVariant.secondary,
                                  leading: const AsodyaIcon(
                                    AsodyaIcons.table,
                                    size: 14,
                                  ),
                                  onPressed: _editingEnabled
                                      ? () => _editTable(createNew: true)
                                      : null,
                                ),
                                AsodyaButton(
                                  key: const Key('reports-create-edit-table'),
                                  label: context.tr('chartEditTable'),
                                  size: AsodyaButtonSize.small,
                                  variant: AsodyaButtonVariant.secondary,
                                  leading: const AsodyaIcon(
                                    AsodyaIcons.edit,
                                    size: 14,
                                  ),
                                  onPressed: _editingEnabled && table != null
                                      ? _editTable
                                      : null,
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 18),
                          _sectionHeading(context, context.tr('chartTypeStep')),
                          const SizedBox(height: 10),
                          _templateVisualGrid(context, template),
                          if (template != null && table != null) ...[
                            const SizedBox(height: 18),
                            _sectionHeading(
                              context,
                              context.tr('chartColumnsStep'),
                            ),
                            const SizedBox(height: 10),
                            for (final slot in template.slots)
                              _slotPicker(context, slot, table),
                            if (template.options.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              _settingsExpansion(context, template, table),
                            ],
                          ],
                          if (_availableTemplates.isEmpty || _tables.isEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: c.subtle,
                                  borderRadius: BorderRadius.circular(appRadius),
                                  border: Border.all(color: c.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      context.tr(
                                        _tables.isNotEmpty &&
                                                _availableTemplates.isEmpty
                                            ? 'chartNoCompatibleTypes'
                                            : 'reportsCreateUnavailable',
                                      ),
                                      style: text.bodySmall,
                                    ),
                                    if (widget.allowTableEditing &&
                                        table != null &&
                                        _availableTemplates.isEmpty) ...[
                                      const SizedBox(height: 8),
                                      AsodyaButton(
                                        key: const Key(
                                          'reports-create-no-compatible-edit',
                                        ),
                                        label: context.tr('chartEditTable'),
                                        size: AsodyaButtonSize.small,
                                        variant: AsodyaButtonVariant.secondary,
                                        leading: const AsodyaIcon(
                                          AsodyaIcons.edit,
                                          size: 14,
                                        ),
                                        onPressed: _editingEnabled
                                            ? _editTable
                                            : null,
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
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: _sectionHeading(
                                  context,
                                  context.tr('chartPreviewStep'),
                                ),
                              ),
                              if (template != null)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: c.subtle,
                                    borderRadius: BorderRadius.circular(
                                      appRadius,
                                    ),
                                    border: Border.all(color: c.border),
                                  ),
                                  child: Text(
                                    _templateLabel(template),
                                    style: text.labelSmall,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: c.page,
                                borderRadius: BorderRadius.circular(
                                  appPanelRadius,
                                ),
                                border: Border.all(color: c.border),
                              ),
                              child: _createdReference != null
                                  ? Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Text(
                                          context.tr('chartPreviewNotice'),
                                          style: text.bodySmall?.copyWith(
                                            color: c.textSecondary,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Expanded(
                                          child: ReportsEmbedCard(
                                            data: _preview,
                                            loading: _saving,
                                            snapshot: false,
                                          ),
                                        ),
                                      ],
                                    )
                                  : Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Expanded(
                                          child: _LocalChartPreview(
                                            title: _title.text.trim(),
                                            template: template,
                                            table: table,
                                            mapping: _mapping,
                                            config: template == null
                                                ? const {}
                                                : _configFor(template),
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Text(
                                          context.tr('chartPreviewHint'),
                                          style: text.bodySmall?.copyWith(
                                            color: c.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            context.tr('reportsCreatePersonalNotice'),
                            style: text.bodySmall?.copyWith(
                              color: c.textSecondary,
                            ),
                          ),
                          if (_error != null) ...[
                            const SizedBox(height: 10),
                            _errorBanner(context, _error!),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(top: BorderSide(color: c.border)),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(appPanelRadius),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: Text(context.tr('cancel')),
                  ),
                  const SizedBox(width: 10),
                  if (!_operationConflict) _submitButton(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCompactDialog(BuildContext context) {
    final template = _template;
    final table = _table;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return AlertDialog(
      insetPadding: narrow
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Text(context.tr('reportsCreateTitle')),
      content: SizedBox(
        width: math.min(
          560.0,
          math.max(240.0, MediaQuery.sizeOf(context).width - 80),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(context.tr('reportsCreatePersonalNotice')),
              const SizedBox(height: 6),
              if (widget.projectName.isNotEmpty)
                Text(
                  '${context.tr('reportsProjectsTitle')}: ${widget.projectName}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('reports-create-title'),
                controller: _title,
                enabled: _editingEnabled,
                decoration: InputDecoration(labelText: context.tr('title')),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              _tableDropdown(context, table),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    Tooltip(
                      message: context.tr('chartImportFormats'),
                      child: AsodyaButton(
                        key: const Key('reports-create-import-table'),
                        label: context.tr(
                          _importing ? 'loading' : 'chartImportTable',
                        ),
                        size: AsodyaButtonSize.small,
                        variant: AsodyaButtonVariant.secondary,
                        leading: const AsodyaIcon(AsodyaIcons.upload, size: 14),
                        onPressed: _editingEnabled ? _importTable : null,
                      ),
                    ),
                    if (widget.allowTableEditing) ...[
                      AsodyaButton(
                        key: const Key('reports-create-new-table'),
                        label: context.tr('chartNewTable'),
                        size: AsodyaButtonSize.small,
                        variant: AsodyaButtonVariant.secondary,
                        leading: const AsodyaIcon(AsodyaIcons.table, size: 14),
                        onPressed: _editingEnabled
                            ? () => _editTable(createNew: true)
                            : null,
                      ),
                      AsodyaButton(
                        key: const Key('reports-create-edit-table'),
                        label: context.tr('chartEditTable'),
                        size: AsodyaButtonSize.small,
                        variant: AsodyaButtonVariant.secondary,
                        leading: const AsodyaIcon(AsodyaIcons.edit, size: 14),
                        onPressed: _editingEnabled && table != null
                            ? _editTable
                            : null,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                key: const Key('reports-create-template'),
                isExpanded: true,
                initialValue: template?.selectionId,
                decoration: InputDecoration(
                  labelText: context.tr('reportsCreateTemplate'),
                ),
                items: [
                  for (final candidate in _availableTemplates)
                    DropdownMenuItem(
                      value: candidate.selectionId,
                      child: Row(
                        children: [
                          _ChartVisualGlyph(
                            visual: candidate.visual,
                            templateId: candidate.templateId,
                            size: 14,
                            color: context.colors.icon,
                            mutedColor: context.colors.control,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _templateLabel(candidate),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
                onChanged: !_editingEnabled ? null : _selectTemplate,
              ),
              if (template != null && table != null) ...[
                const SizedBox(height: 12),
                for (final slot in template.slots)
                  _slotPicker(context, slot, table),
                if (template.options.isNotEmpty)
                  _settingsExpansion(context, template, table),
              ],
              if (_availableTemplates.isEmpty || _tables.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: context.colors.subtle,
                      borderRadius: BorderRadius.circular(appRadius),
                      border: Border.all(color: context.colors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.tr(
                            _tables.isNotEmpty && _availableTemplates.isEmpty
                                ? 'chartNoCompatibleTypes'
                                : 'reportsCreateUnavailable',
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        if (widget.allowTableEditing &&
                            table != null &&
                            _availableTemplates.isEmpty) ...[
                          const SizedBox(height: 8),
                          AsodyaButton(
                            label: context.tr('chartEditTable'),
                            size: AsodyaButtonSize.small,
                            variant: AsodyaButtonVariant.secondary,
                            leading: const AsodyaIcon(
                              AsodyaIcons.edit,
                              size: 14,
                            ),
                            onPressed: _editingEnabled ? _editTable : null,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              if (_createdReference != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(context.tr('chartPreviewNotice')),
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 300,
                        child: ReportsEmbedCard(
                          data: _preview,
                          loading: _saving,
                          snapshot: false,
                        ),
                      ),
                    ],
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _errorBanner(context, _error!),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('cancel')),
        ),
        if (!_operationConflict) _submitButton(context),
      ],
    );
  }

  Widget _sectionHeading(BuildContext context, String label) =>
      Text(label, style: Theme.of(context).textTheme.titleSmall);

  Widget _tableDropdown(BuildContext context, ReportsChartSourceTable? table) =>
      DropdownButtonFormField<String>(
        key: const Key('reports-create-table'),
        isExpanded: true,
        initialValue: table?.selectionId,
        decoration: InputDecoration(
          labelText: context.tr('reportsCreateSourceTable'),
        ),
        items: [
          for (final candidate in _tables)
            DropdownMenuItem(
              value: candidate.selectionId,
              child: Text(
                '${candidate.name} · ${candidate.rows.length}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
        onChanged: !_editingEnabled
            ? null
            : (value) => setState(() {
                _tableId = value;
                _sourceChanged();
              }),
      );

  Widget _templateVisualGrid(
    BuildContext context,
    ReportsTemplateChoice? selected,
  ) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final templates = _availableTemplates;
    return Wrap(
      key: const Key('reports-create-template-grid'),
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final candidate in templates)
          Builder(
            builder: (context) {
              final active = candidate.selectionId == selected?.selectionId;
              final compactLabel = _compactTemplateLabel(candidate);
              final tile = InkWell(
                key: Key(
                  'reports-create-template-card-${candidate.selectionId}',
                ),
                borderRadius: BorderRadius.circular(appRadius),
                onTap: _editingEnabled
                    ? () => _selectTemplate(candidate.selectionId)
                    : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: 126,
                  height: 96,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: active ? c.selection : c.page,
                    borderRadius: BorderRadius.circular(appRadius),
                    border: Border.all(
                      color: active ? c.selectionOutline : c.border,
                      width: active ? 1.5 : 1,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _ChartVisualGlyph(
                        visual: candidate.visual,
                        templateId: candidate.templateId,
                        size: 28,
                        color: active ? c.onSelection : c.accent,
                        mutedColor: active
                            ? c.onSelection.withValues(alpha: 0.45)
                            : c.control,
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: Text(
                          compactLabel,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelMedium?.copyWith(
                            color: active ? c.onSelection : c.text,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
              return _editingEnabled
                  ? Tooltip(message: candidate.title, child: tile)
                  : tile;
            },
          ),
      ],
    );
  }

  Widget _settingsExpansion(
    BuildContext context,
    ReportsTemplateChoice template,
    ReportsChartSourceTable table,
  ) => ExpansionTile(
    key: const Key('reports-create-settings'),
    tilePadding: EdgeInsets.zero,
    title: Text(context.tr('chartSettings')),
    children: [
      Text(context.tr('chartSettingsHint')),
      const SizedBox(height: 8),
      for (final option in _visibleOptions(template, table))
        _optionControl(context, option),
    ],
  );

  Widget _errorBanner(BuildContext context, String message) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.danger),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(AppIcons.alertDiamond, size: 18, color: c.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              key: const Key('reports-create-error'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  Widget _submitButton(BuildContext context) => FilledButton(
    key: const Key('reports-create-submit'),
    onPressed: widget.templates.isEmpty || _tables.isEmpty || !_canSubmit
        ? null
        : _submit,
    child: Text(
      _saving
          ? context.tr('reportsSaving')
          : _createdReference != null && _preview?.canRender == true
          ? context.tr('chartInsert')
          : _pendingItem != null
          ? context.tr('reportsRetry')
          : context.tr('reportsCreateAction'),
    ),
  );

  Widget _slotPicker(
    BuildContext context,
    Map<String, dynamic> slot,
    ReportsChartSourceTable table,
  ) {
    final name = slot['slot_name'] as String;
    final required = slot['is_required'] == true;
    final candidates = table.columns
        .where((column) => _slotAccepts(slot, column))
        .toList(growable: false);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DropdownButtonFormField<String>(
        key: Key(
          'reports-create-slot-$_templateSelectionId-${table.selectionId}-$name',
        ),
        isExpanded: true,
        initialValue: _mapping[name] ?? (required ? null : ''),
        decoration: InputDecoration(
          labelText: '${_humanize(name)}${required ? ' *' : ''}',
        ),
        items: [
          if (!required)
            DropdownMenuItem(
              value: '',
              child: Text(context.tr('reportsCreateOptional')),
            ),
          for (final column in candidates)
            DropdownMenuItem(
              value: column.name,
              child: Text(column.name, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: !_editingEnabled
            ? null
            : (value) => setState(() {
                if (value == null || value.isEmpty) {
                  _mapping.remove(name);
                } else {
                  _mapping[name] = value;
                }
              }),
      ),
    );
  }

  Iterable<Map<String, dynamic>> _visibleOptions(
    ReportsTemplateChoice template,
    ReportsChartSourceTable table,
  ) sync* {
    final colorSlots = template.visual == 'pie' || template.visual == 'donut'
        ? const ['category']
        : template.visual == 'stacked_bar'
        ? const ['series']
        : const <String>[];
    final dimension = colorSlots.isEmpty ? null : _mapping[colorSlots.first];
    final count = dimension != null
        ? table.rows.map((row) => row[dimension]).toSet().length
        : template.slots
              .where(
                (slot) =>
                    (slot['role'] == 'measure' || slot['role'] == 'value') &&
                    _mapping.containsKey(slot['slot_name']),
              )
              .length;
    final visibleColors = count.clamp(1, 8);
    for (final option in template.options) {
      final name = option['option_name'];
      if (name is String && name.startsWith('series_color_')) {
        final index = int.tryParse(name.split('_').last);
        if (index == null || index > visibleColors) continue;
      }
      yield option;
    }
  }

  Widget _optionControl(BuildContext context, Map<String, dynamic> option) {
    final name = option['option_name'] as String;
    final type = option['value_type'] as String? ?? 'text';
    final allowed = option['allowed_values'];
    final values = allowed is List
        ? allowed.whereType<String>().toList(growable: false)
        : const <String>[];
    final controller = _optionValues.putIfAbsent(
      name,
      () =>
          TextEditingController(text: option['default_value'] as String? ?? ''),
    );
    final label = _optionLabel(context, name);
    if (type == 'bool') {
      return SwitchListTile(
        key: Key('reports-create-option-$name'),
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: controller.text == 'true',
        onChanged: !_editingEnabled
            ? null
            : (value) => setState(() => controller.text = '$value'),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: values.isNotEmpty
          ? DropdownButtonFormField<String>(
              key: Key('reports-create-option-$_templateSelectionId-$name'),
              isExpanded: true,
              initialValue: values.contains(controller.text)
                  ? controller.text
                  : values.first,
              decoration: InputDecoration(labelText: label),
              items: [
                for (final value in values)
                  DropdownMenuItem(
                    value: value,
                    child: Row(
                      children: [
                        if (name.startsWith('series_color_') &&
                            int.tryParse(value) != null) ...[
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: ReportsEmbedCard.seriesColor(
                                int.parse(value),
                              ),
                              border: Border.all(color: context.colors.control),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                          child: Text(
                            _optionValueLabel(context, name, value),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              onChanged: !_editingEnabled
                  ? null
                  : (value) => setState(() {
                      if (value != null) controller.text = value;
                    }),
            )
          : TextField(
              key: Key('reports-create-option-$name'),
              controller: controller,
              maxLength: 120,
              enabled: _editingEnabled,
              keyboardType: type == 'int' || type == 'float'
                  ? const TextInputType.numberWithOptions(decimal: true)
                  : TextInputType.text,
              decoration: InputDecoration(labelText: label),
              onChanged: (_) => setState(() {}),
            ),
    );
  }

  String _optionLabel(BuildContext context, String name) {
    final key = switch (name) {
      'x_axis_title' => 'chartXAxis',
      'y_axis_title' => 'chartYAxis',
      'show_legend' => 'chartLegend',
      'value_labels' => 'chartValueLabels',
      'value_format' => 'chartValueFormat',
      'value_decimals' => 'chartDecimals',
      _ => null,
    };
    if (key != null) return context.tr(key);
    if (name.startsWith('series_color_')) {
      return context.tr('chartSeriesColor', {'n': name.split('_').last});
    }
    return _humanize(name);
  }

  String _optionValueLabel(BuildContext context, String name, String value) {
    if (name.startsWith('series_color_')) {
      return value == 'auto'
          ? context.tr('chartDefault')
          : context.tr('chartThemeColor', {'n': '${int.parse(value) + 1}'});
    }
    if (name == 'value_format') {
      return context.tr(switch (value) {
        'decimal' => 'chartFormatDecimal',
        'percent' => 'chartFormatPercent',
        'percent_fraction' => 'chartFormatFraction',
        'compact' => 'chartFormatCompact',
        _ => 'chartFormatAuto',
      });
    }
    if (value == 'auto') return context.tr('chartFormatAuto');
    return _humanize(value);
  }

  String _humanize(String value) => value
      .split(RegExp(r'[_\s-]+'))
      .where((word) => word.isNotEmpty)
      .map((word) => '${word[0].toUpperCase()}${word.substring(1)}')
      .join(' ');

  String _templateLabel(ReportsTemplateChoice candidate) => candidate.title;

  String _compactTemplateLabel(ReportsTemplateChoice candidate) {
    final trimmed = candidate.title
        .replaceFirst(RegExp(r'\s*\([^)]*\)$'), '')
        .trim();
    return trimmed.isEmpty ? candidate.title : trimmed;
  }
}

class _ChartVisualGlyph extends StatelessWidget {
  const _ChartVisualGlyph({
    required this.visual,
    required this.templateId,
    required this.size,
    required this.color,
    required this.mutedColor,
  });

  final String visual;
  final String templateId;
  final double size;
  final Color color;
  final Color mutedColor;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(
      painter: _ChartVisualPainter(
        visual: visual,
        templateId: templateId,
        color: color,
        mutedColor: mutedColor,
      ),
    ),
  );
}

class _ChartVisualPainter extends CustomPainter {
  const _ChartVisualPainter({
    required this.visual,
    required this.templateId,
    required this.color,
    required this.mutedColor,
  });

  final String visual;
  final String templateId;
  final Color color;
  final Color mutedColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fill = Paint()..color = color;
    final muted = Paint()..color = mutedColor;
    final axis = Paint()
      ..color = mutedColor
      ..strokeWidth = math.max(1.2, size.shortestSide * 0.06)
      ..strokeCap = StrokeCap.round;

    switch (visual) {
      case 'hbar' || 'horizontal_bar':
        canvas.drawLine(
          Offset(w * 0.14, h * 0.14),
          Offset(w * 0.14, h * 0.86),
          axis,
        );
        final rows = [0.68, 0.45, 0.80];
        for (var i = 0; i < rows.length; i++) {
          final top = h * (0.18 + i * 0.24);
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(w * 0.20, top, (w * 0.72) * rows[i], h * 0.15),
              const Radius.circular(2),
            ),
            fill,
          );
        }
      case 'grouped_bar':
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final pairs = [(0.55, 0.35), (0.80, 0.62)];
        for (var i = 0; i < pairs.length; i++) {
          final baseX = w * (0.18 + i * 0.40);
          final h1 = h * 0.66 * pairs[i].$1;
          final h2 = h * 0.66 * pairs[i].$2;
          canvas.drawRect(
            Rect.fromLTWH(baseX, h * 0.82 - h1, w * 0.13, h1),
            fill,
          );
          canvas.drawRect(
            Rect.fromLTWH(baseX + w * 0.16, h * 0.82 - h2, w * 0.13, h2),
            muted,
          );
        }
      case 'stacked_bar':
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final cols = [(0.35, 0.25), (0.45, 0.32), (0.28, 0.22)];
        for (var i = 0; i < cols.length; i++) {
          final x = w * (0.18 + i * 0.24);
          final b1 = h * 0.65 * cols[i].$1;
          final b2 = h * 0.65 * cols[i].$2;
          canvas.drawRect(Rect.fromLTWH(x, h * 0.82 - b1, w * 0.16, b1), fill);
          canvas.drawRect(
            Rect.fromLTWH(x, h * 0.82 - b1 - b2 - 1, w * 0.16, b2),
            muted,
          );
        }
      case 'histogram':
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final bins = [0.28, 0.54, 0.78, 0.48, 0.24];
        final bw = (w * 0.76) / bins.length;
        for (var i = 0; i < bins.length; i++) {
          final bh = h * 0.66 * bins[i];
          canvas.drawRect(
            Rect.fromLTWH(w * 0.12 + i * bw, h * 0.82 - bh, bw - 0.8, bh),
            i == 2 ? fill : muted,
          );
        }
      case 'line':
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final linePaint = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = math.max(1.5, size.shortestSide * 0.08)
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round;
        final pts = [
          Offset(w * 0.16, h * 0.70),
          Offset(w * 0.40, h * 0.42),
          Offset(w * 0.64, h * 0.56),
          Offset(w * 0.86, h * 0.24),
        ];
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (final p in pts.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(path, linePaint);
        if (templateId.contains('multi')) {
          final p2 = Path()
            ..moveTo(w * 0.16, h * 0.46)
            ..lineTo(w * 0.44, h * 0.62)
            ..lineTo(w * 0.86, h * 0.40);
          canvas.drawPath(p2, linePaint..color = mutedColor);
        }
        for (final p in pts) {
          canvas.drawCircle(p, math.max(1.5, size.shortestSide * 0.08), fill);
        }
      case 'area' || 'stacked_area':
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final area = Path()
          ..moveTo(w * 0.14, h * 0.82)
          ..lineTo(w * 0.14, h * 0.58)
          ..lineTo(w * 0.42, h * 0.34)
          ..lineTo(w * 0.68, h * 0.46)
          ..lineTo(w * 0.88, h * 0.22)
          ..lineTo(w * 0.88, h * 0.82)
          ..close();
        canvas.drawPath(area, Paint()..color = color.withValues(alpha: 0.35));
        if (visual == 'stacked_area') {
          final lower = Path()
            ..moveTo(w * 0.14, h * 0.82)
            ..lineTo(w * 0.14, h * 0.70)
            ..lineTo(w * 0.50, h * 0.58)
            ..lineTo(w * 0.88, h * 0.54)
            ..lineTo(w * 0.88, h * 0.82)
            ..close();
          canvas.drawPath(lower, fill);
        }
        final topStroke = Path()
          ..moveTo(w * 0.14, h * 0.58)
          ..lineTo(w * 0.42, h * 0.34)
          ..lineTo(w * 0.68, h * 0.46)
          ..lineTo(w * 0.88, h * 0.22);
        canvas.drawPath(
          topStroke,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = math.max(1.5, size.shortestSide * 0.08),
        );
      case 'pie':
        final rect = Rect.fromCircle(
          center: Offset(w / 2, h / 2),
          radius: size.shortestSide * 0.38,
        );
        canvas.drawArc(rect, -math.pi / 2, math.pi * 1.15, true, fill);
        canvas.drawArc(rect, math.pi * 0.65, math.pi * 0.85, true, muted);
      case 'donut':
        final stroke = Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = size.shortestSide * 0.18
          ..strokeCap = StrokeCap.butt;
        final rect = Rect.fromCircle(
          center: Offset(w / 2, h / 2),
          radius: size.shortestSide * 0.30,
        );
        canvas.drawArc(
          rect,
          -math.pi / 2,
          math.pi * 1.2,
          false,
          stroke..color = color,
        );
        canvas.drawArc(
          rect,
          math.pi * 0.7,
          math.pi * 0.8,
          false,
          stroke..color = mutedColor,
        );
      case 'scatter':
        canvas.drawLine(
          Offset(w * 0.12, h * 0.86),
          Offset(w * 0.88, h * 0.86),
          axis,
        );
        canvas.drawLine(
          Offset(w * 0.12, h * 0.14),
          Offset(w * 0.12, h * 0.86),
          axis,
        );
        final r = math.max(1.6, size.shortestSide * 0.09);
        for (final pt in [
          Offset(w * 0.28, h * 0.66),
          Offset(w * 0.42, h * 0.46),
          Offset(w * 0.56, h * 0.54),
          Offset(w * 0.70, h * 0.30),
          Offset(w * 0.80, h * 0.24),
        ]) {
          canvas.drawCircle(pt, r, fill);
        }
      case 'combo':
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final bars = [0.36, 0.58, 0.44];
        for (var i = 0; i < bars.length; i++) {
          final bh = h * 0.64 * bars[i];
          canvas.drawRect(
            Rect.fromLTWH(w * (0.18 + i * 0.24), h * 0.82 - bh, w * 0.16, bh),
            muted,
          );
        }
        final trend = Path()
          ..moveTo(w * 0.24, h * 0.54)
          ..lineTo(w * 0.50, h * 0.28)
          ..lineTo(w * 0.76, h * 0.38);
        canvas.drawPath(
          trend,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = math.max(1.5, size.shortestSide * 0.08),
        );
      default:
        canvas.drawLine(
          Offset(w * 0.10, h * 0.86),
          Offset(w * 0.90, h * 0.86),
          axis,
        );
        final heights = [0.42, 0.74, 0.56];
        for (var i = 0; i < heights.length; i++) {
          final bh = h * 0.68 * heights[i];
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(w * (0.18 + i * 0.24), h * 0.82 - bh, w * 0.16, bh),
              const Radius.circular(2),
            ),
            fill,
          );
        }
    }
  }

  @override
  bool shouldRepaint(_ChartVisualPainter oldDelegate) =>
      oldDelegate.visual != visual ||
      oldDelegate.templateId != templateId ||
      oldDelegate.color != color ||
      oldDelegate.mutedColor != mutedColor;
}

class _LocalChartPreview extends StatelessWidget {
  const _LocalChartPreview({
    required this.title,
    required this.template,
    required this.table,
    required this.mapping,
    required this.config,
  });

  final String title;
  final ReportsTemplateChoice? template;
  final ReportsChartSourceTable? table;
  final Map<String, String> mapping;
  final Map<String, Object?> config;

  Color _seriesColor(int index) {
    final raw = config['series_color_$index'];
    if (raw is String) {
      final parsed = int.tryParse(raw);
      if (parsed != null) return ReportsEmbedCard.seriesColor(parsed);
    }
    return ReportsEmbedCard.seriesColor(index);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final currentTemplate = template;
    final currentTable = table;
    if (currentTemplate == null || currentTable == null) {
      return Center(
        child: Text(
          context.tr('reportsCreateUnavailable'),
          style: text.bodyMedium?.copyWith(color: c.textSecondary),
        ),
      );
    }
    final showLegend = config['show_legend'] != false;
    final xLabel = config['x_axis_title'] as String? ?? '';
    final yLabel = config['y_axis_title'] as String? ?? '';
    final mappedKeys = mapping.entries.toList(growable: false);
    final labelCol =
        mapping['category'] ??
        mapping['x'] ??
        currentTable.columns.firstOrNull?.name;
    final valueCol =
        mapping['value'] ??
        mapping['y'] ??
        currentTable.columns.lastOrNull?.name;
    final points = <({String label, double value})>[];
    if (labelCol != null && valueCol != null) {
      for (final row in currentTable.rows.take(8)) {
        final rawY = row[valueCol];
        final y = rawY is num
            ? rawY.toDouble()
            : double.tryParse('$rawY') ?? 0.0;
        points.add((label: '${row[labelCol] ?? ''}', value: y));
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title.isNotEmpty)
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.titleSmall,
          ),
        if (showLegend && mappedKeys.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              for (var i = 0; i < mappedKeys.length; i++)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: _seriesColor(i),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(mappedKeys[i].value, style: text.labelSmall),
                  ],
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        Expanded(
          child: CustomPaint(
            painter: _LiveSketchPainter(
              visual: currentTemplate.visual,
              templateId: currentTemplate.templateId,
              points: points,
              primary: _seriesColor(0),
              secondary: _seriesColor(1),
              gridColor: c.border,
              labelColor: c.textSecondary,
            ),
            child: const SizedBox.expand(),
          ),
        ),
        if (xLabel.isNotEmpty || yLabel.isNotEmpty) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              if (yLabel.isNotEmpty)
                Text(
                  'Y: $yLabel',
                  style: text.labelSmall?.copyWith(color: c.textSecondary),
                ),
              const Spacer(),
              if (xLabel.isNotEmpty)
                Text(
                  'X: $xLabel',
                  style: text.labelSmall?.copyWith(color: c.textSecondary),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _LiveSketchPainter extends CustomPainter {
  const _LiveSketchPainter({
    required this.visual,
    required this.templateId,
    required this.points,
    required this.primary,
    required this.secondary,
    required this.gridColor,
    required this.labelColor,
  });

  final String visual;
  final String templateId;
  final List<({String label, double value})> points;
  final Color primary;
  final Color secondary;
  final Color gridColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    final samples = points.isNotEmpty
        ? points
        : const [
            (label: 'A', value: 24.0),
            (label: 'B', value: 42.0),
            (label: 'C', value: 31.0),
            (label: 'D', value: 56.0),
          ];
    final maxVal = math.max(
      1.0,
      samples.fold<double>(0.0, (m, p) => math.max(m, p.value.abs())),
    );
    const padL = 28.0;
    const padR = 16.0;
    const padT = 16.0;
    const padB = 26.0;
    final plot = Rect.fromLTRB(
      padL,
      padT,
      math.max(padL + 40, size.width - padR),
      math.max(padT + 40, size.height - padB),
    );
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;

    if (visual == 'pie' || visual == 'donut') {
      final radius = math.min(plot.width, plot.height) * 0.36;
      final rect = Rect.fromCircle(center: plot.center, radius: radius);
      final total = math.max(
        1.0,
        samples.fold<double>(0.0, (s, p) => s + math.max(0.1, p.value.abs())),
      );
      var start = -math.pi / 2;
      for (var i = 0; i < samples.length; i++) {
        final sweep =
            (math.max(0.1, samples[i].value.abs()) / total) * math.pi * 2;
        final color = ReportsEmbedCard.seriesColor(i);
        if (visual == 'donut') {
          canvas.drawArc(
            rect,
            start,
            sweep,
            false,
            Paint()
              ..color = color
              ..style = PaintingStyle.stroke
              ..strokeWidth = radius * 0.42,
          );
        } else {
          canvas.drawArc(rect, start, sweep, true, Paint()..color = color);
        }
        start += sweep;
      }
      return;
    }

    for (var i = 0; i <= 4; i++) {
      final y = plot.top + (plot.height * i / 4);
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), gridPaint);
    }

    final n = samples.length;
    if (visual == 'hbar' || visual == 'horizontal_bar') {
      final step = plot.height / n;
      final bh = math.min(28.0, step * 0.58);
      for (var i = 0; i < n; i++) {
        final frac = (samples[i].value.abs() / maxVal).clamp(0.05, 1.0);
        final y = plot.top + i * step + (step - bh) / 2;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(plot.left, y, plot.width * frac, bh),
            const Radius.circular(4),
          ),
          Paint()..color = primary,
        );
      }
      return;
    }

    final step = plot.width / n;
    if (visual == 'line' ||
        visual == 'area' ||
        visual == 'stacked_area' ||
        visual == 'scatter') {
      final offsets = <Offset>[];
      for (var i = 0; i < n; i++) {
        final frac = (samples[i].value / maxVal).clamp(0.0, 1.0);
        offsets.add(
          Offset(
            plot.left + step * (i + 0.5),
            plot.bottom - plot.height * frac,
          ),
        );
      }
      if (visual == 'area' || visual == 'stacked_area') {
        final area = Path()..moveTo(offsets.first.dx, plot.bottom);
        for (final pt in offsets) {
          area.lineTo(pt.dx, pt.dy);
        }
        area
          ..lineTo(offsets.last.dx, plot.bottom)
          ..close();
        canvas.drawPath(area, Paint()..color = primary.withValues(alpha: 0.25));
      }
      if (visual != 'scatter') {
        final line = Path()..moveTo(offsets.first.dx, offsets.first.dy);
        for (final pt in offsets.skip(1)) {
          line.lineTo(pt.dx, pt.dy);
        }
        canvas.drawPath(
          line,
          Paint()
            ..color = primary
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
      }
      for (final pt in offsets) {
        canvas.drawCircle(
          pt,
          visual == 'scatter' ? 5 : 4,
          Paint()..color = primary,
        );
      }
      return;
    }

    final bw = math.min(36.0, step * 0.56);
    for (var i = 0; i < n; i++) {
      final frac = (samples[i].value.abs() / maxVal).clamp(0.05, 1.0);
      final bh = plot.height * frac;
      final x = plot.left + i * step + (step - bw) / 2;
      if (visual == 'grouped_bar') {
        final half = bw * 0.46;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, plot.bottom - bh, half, bh),
            const Radius.circular(3),
          ),
          Paint()..color = primary,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              x + half + 2,
              plot.bottom - bh * 0.72,
              half,
              bh * 0.72,
            ),
            const Radius.circular(3),
          ),
          Paint()..color = secondary,
        );
      } else if (visual == 'stacked_bar') {
        final p1 = bh * 0.6;
        final p2 = bh * 0.4;
        canvas.drawRect(
          Rect.fromLTWH(x, plot.bottom - p1, bw, p1),
          Paint()..color = primary,
        );
        canvas.drawRect(
          Rect.fromLTWH(x, plot.bottom - p1 - p2, bw, p2),
          Paint()..color = secondary,
        );
      } else {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(x, plot.bottom - bh, bw, bh),
            const Radius.circular(4),
          ),
          Paint()..color = primary,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_LiveSketchPainter oldDelegate) =>
      oldDelegate.visual != visual ||
      oldDelegate.templateId != templateId ||
      oldDelegate.primary != primary ||
      oldDelegate.secondary != secondary ||
      oldDelegate.points != points;
}
