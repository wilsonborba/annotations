import 'dart:math' as math;
import 'package:file_selector/file_selector.dart' as fs;
import '../../../domain/services/reports_xlsx_data.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../domain/models/reports_embed_data.dart';
import '../../../domain/services/reports_chart_data.dart';
import '../../../domain/services/reports_embed_source.dart';
import '../../../dal/remote/api_adapter.dart';
import 'scope.dart';
import 'chart_table_page.dart';
import 'reports_embed_card.dart';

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
  final editTables =
      allowTableEditing ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.linux);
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
  );
  return showDialog<ReportsEmbedReference>(context: context, builder: editor);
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
  bool _fullScreen = false;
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
      final List<ReportsChartSourceTable> imported;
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
        imported = file.name.toLowerCase().endsWith('.xlsx')
            ? ReportsXlsxData.parse(fileId: id, name: file.name, bytes: bytes)
            : [
                ReportsChartSourceTable.parse(
                  fileId: id,
                  name: file.name,
                  bytes: bytes,
                ),
              ];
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
    setState(() {
      _tables.removeWhere(
        (candidate) => candidate.selectionId == result.selectionId,
      );
      _tables.add(result);
      _tableId = result.selectionId;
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
      config[name] = switch (kind) {
        'bool' => raw == 'true',
        'int' => int.parse(raw),
        'float' => double.parse(raw),
        _ => raw,
      };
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
    final template = _template;
    final table = _table;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final dialog = AlertDialog(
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
              if (widget.allowTableEditing && !_fullScreen)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: OutlinedButton(
                    key: const Key('reports-create-full-editor'),
                    onPressed: () => setState(() => _fullScreen = true),
                    child: Text(context.tr('chartFullEditor')),
                  ),
                ),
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
              ),
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Tooltip(
                  message: context.tr('chartImportFormats'),
                  child: OutlinedButton(
                    key: const Key('reports-create-import-table'),
                    onPressed: _editingEnabled ? _importTable : null,
                    child: Text(
                      context.tr(_importing ? 'loading' : 'chartImportTable'),
                    ),
                  ),
                ),
              ),
              if (widget.allowTableEditing && _fullScreen)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 12,
                    children: [
                      OutlinedButton(
                        key: const Key('reports-create-new-table'),
                        onPressed: _editingEnabled
                            ? () => _editTable(createNew: true)
                            : null,
                        child: Text(context.tr('chartNewTable')),
                      ),
                      OutlinedButton(
                        key: const Key('reports-create-edit-table'),
                        onPressed: _editingEnabled && table != null
                            ? _editTable
                            : null,
                        child: Text(context.tr('chartEditTable')),
                      ),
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
                      child: Text(
                        _templateLabel(candidate),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: !_editingEnabled
                    ? null
                    : (value) => setState(() {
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
                      }),
              ),
              if (template != null && table != null) ...[
                const SizedBox(height: 12),
                for (final slot in template.slots)
                  _slotPicker(context, slot, table),
                if (template.options.isNotEmpty)
                  ExpansionTile(
                    key: const Key('reports-create-settings'),
                    tilePadding: EdgeInsets.zero,
                    title: Text(context.tr('chartSettings')),
                    children: [
                      Text(context.tr('chartSettingsHint')),
                      const SizedBox(height: 8),
                      for (final option in _visibleOptions(template, table))
                        _optionControl(context, option),
                    ],
                  ),
              ],
              if (_availableTemplates.isEmpty || _tables.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    context.tr(
                      _tables.isNotEmpty && _availableTemplates.isEmpty
                          ? 'chartNoCompatibleTypes'
                          : 'reportsCreateUnavailable',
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
                  child: Text(
                    _error!,
                    key: const Key('reports-create-error'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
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
        if (!_operationConflict)
          FilledButton(
            key: const Key('reports-create-submit'),
            onPressed:
                widget.templates.isEmpty || _tables.isEmpty || !_canSubmit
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
          ),
      ],
    );
    if (_scopeExpired) return const SizedBox.shrink();
    if (!_fullScreen) return dialog;
    return Dialog.fullscreen(
      child: Scaffold(
        appBar: AppBar(automaticallyImplyLeading: false, title: dialog.title),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: dialog.content,
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: dialog.actions ?? const [],
            ),
          ),
        ),
      ),
    );
  }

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
                              border: Border.all(
                                color: Theme.of(context).colorScheme.outline,
                              ),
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
}
