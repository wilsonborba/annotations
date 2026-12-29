import 'dart:math' as math;

import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:reports_view/reports_view.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../domain/models/reports_card_reference.dart';
import '../../../domain/models/reports_embed_data.dart';
import '../../../domain/services/reports_embed_source.dart';
import 'icons.dart';
import 'reports_discovery_page.dart';
import 'scope.dart';

enum _EmbedMode { live, snapshot }

Future<ReportsProjectChoice?> showReportsProjectPicker(
  BuildContext context, {
  required ReportsEmbedSource source,
  required String language,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) async {
  if (isOwnerScopeCurrent?.call() == false) return null;
  final projects = await source.allProjects(language: language);
  if (!context.mounted || isOwnerScopeCurrent?.call() == false) return null;
  return showDialog<ReportsProjectChoice>(
    context: context,
    builder: (dialogContext) => _ReportsProjectPickerDialog(
      projects: projects,
      isOwnerScopeCurrent: isOwnerScopeCurrent,
      ownerScopeRevision: ownerScopeRevision,
      expectedOwnerScopeRevision: expectedOwnerScopeRevision,
    ),
  );
}

class _ReportsProjectPickerDialog extends StatefulWidget {
  const _ReportsProjectPickerDialog({
    required this.projects,
    required this.isOwnerScopeCurrent,
    required this.ownerScopeRevision,
    required this.expectedOwnerScopeRevision,
  });
  final List<ReportsProjectChoice> projects;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;

  @override
  State<_ReportsProjectPickerDialog> createState() =>
      _ReportsProjectPickerDialogState();
}

class _ReportsProjectPickerDialogState
    extends State<_ReportsProjectPickerDialog> {
  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(_scopeChanged);
  }

  void _scopeChanged() {
    if (widget.ownerScopeRevision?.value == widget.expectedOwnerScopeRevision &&
        (widget.isOwnerScopeCurrent?.call() ?? true)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    widget.ownerScopeRevision?.removeListener(_scopeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext dialogContext) {
    final narrow = MediaQuery.sizeOf(dialogContext).width < 600;
    final tokens =
        Theme.of(dialogContext).extension<AsodyaThemeExtension>()?.colors ??
        (Theme.of(dialogContext).brightness == Brightness.dark
            ? AsodyaColors.darkTokens
            : AsodyaColors.lightTokens);
    return AlertDialog(
      backgroundColor: tokens.surfaceL1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: tokens.border),
      ),
      insetPadding: narrow
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Text(
        dialogContext.tr('reportsProjectsTitle'),
        style: Theme.of(dialogContext).textTheme.titleMedium?.copyWith(
          color: tokens.inkPrimary,
          fontWeight: FontWeight.w700,
        ),
      ),
      content: SizedBox(
        width: math.min(
          420.0,
          math.max(240.0, MediaQuery.sizeOf(dialogContext).width - 80),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 480),
          child: widget.projects.isEmpty
              ? Text(
                  dialogContext.tr('reportsProjectsEmpty'),
                  style: Theme.of(dialogContext).textTheme.bodyMedium?.copyWith(
                    color: tokens.inkMuted,
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: widget.projects.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final project = widget.projects[index];
                    return Material(
                      color: tokens.surfaceL2,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(color: tokens.border),
                      ),
                      child: ListTile(
                        key: Key('reports-project-${project.slug}'),
                        dense: true,
                        leading: AsodyaIcon(
                          AsodyaIcons.chartBar,
                          size: 16,
                          color: tokens.brandPurple,
                        ),
                        title: Text(
                          project.name,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(
                                color: tokens.inkPrimary,
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                        onTap: widget.isOwnerScopeCurrent?.call() == false
                            ? null
                            : () => Navigator.of(dialogContext).pop(project),
                      ),
                    );
                  },
                ),
        ),
      ),
      actions: [
        AsodyaButton(
          label: dialogContext.tr('cancel'),
          size: AsodyaButtonSize.small,
          variant: AsodyaButtonVariant.ghost,
          onPressed: () => Navigator.of(dialogContext).pop(),
        ),
      ],
    );
  }
}

/// Compact, permission-filtered Reports search for one known project.
/// The caller supplies the saved note destination and owns persistence.
Future<ReportsEmbedReference?> showReportsSearchDialog(
  BuildContext context, {
  required ReportsEmbedSource source,
  required String project,
  required String language,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) => showDialog<ReportsEmbedReference>(
  context: context,
  builder: (context) => _ReportsSearchDialog(
    source: source,
    project: project,
    language: language,
    isOwnerScopeCurrent: isOwnerScopeCurrent,
    ownerScopeRevision: ownerScopeRevision,
    expectedOwnerScopeRevision: expectedOwnerScopeRevision,
  ),
);

class _ReportsSearchDialog extends StatefulWidget {
  const _ReportsSearchDialog({
    required this.source,
    required this.project,
    required this.language,
    required this.isOwnerScopeCurrent,
    required this.ownerScopeRevision,
    required this.expectedOwnerScopeRevision,
  });

  final ReportsEmbedSource source;
  final String project;
  final String language;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;

  @override
  State<_ReportsSearchDialog> createState() => _ReportsSearchDialogState();
}

class _ReportsSearchDialogState extends State<_ReportsSearchDialog> {
  final _query = TextEditingController();
  ReportsSearchPage? _results;
  ReportsSearchItem? _selected;
  ReportView? _view;
  String? _dataset;
  _EmbedMode? _mode;
  bool _loading = false;
  bool _saving = false;
  bool _searched = false;
  Object? _error;
  int _generation = 0;

  bool get _ownerScopeIsCurrent => widget.isOwnerScopeCurrent?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(_ownerScopeChanged);
  }

  void _ownerScopeChanged() {
    if (widget.ownerScopeRevision?.value == widget.expectedOwnerScopeRevision &&
        _ownerScopeIsCurrent) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  void dispose() {
    _generation++;
    widget.ownerScopeRevision?.removeListener(_ownerScopeChanged);
    _query.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (_saving || !_ownerScopeIsCurrent) return;
    final seq = ++_generation;
    setState(() {
      _loading = true;
      _searched = true;
      _error = null;
      _selected = null;
      _view = null;
      _dataset = null;
    });
    try {
      final found = await widget.source.searchReports(
        project: widget.project,
        query: _query.text,
        language: widget.language,
        pageSize: 12,
      );
      if (!mounted || seq != _generation) return;
      if (!_ownerScopeIsCurrent) {
        Navigator.of(context).pop();
        return;
      }
      setState(
        () => _results = ReportsSearchPage(
          items: found.items.where((item) => item.canView).toList(),
          page: found.page,
          pageSize: found.pageSize,
          total: found.total,
          language: found.language,
        ),
      );
    } on Object catch (error) {
      if (mounted && seq == _generation) {
        if (!_ownerScopeIsCurrent) {
          Navigator.of(context).pop();
        } else {
          setState(() => _error = error);
        }
      }
    } finally {
      if (mounted && seq == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _select(ReportsSearchItem item) async {
    if (_saving || !_ownerScopeIsCurrent) return;
    final seq = ++_generation;
    setState(() {
      _loading = true;
      _selected = item;
      _view = null;
      _dataset = null;
      _error = null;
    });
    try {
      final report = await widget.source.reportViewForSearchItem(
        item,
        language: widget.language,
      );
      if (!mounted || seq != _generation) return;
      if (!_ownerScopeIsCurrent) {
        Navigator.of(context).pop();
        return;
      }
      final readable = report.datasets.where((d) => d.canView).toList();
      setState(() {
        _view = report;
        if (readable.length == 1) {
          _dataset = readable.single.datasetId;
        }
      });
    } on Object catch (error) {
      if (mounted && seq == _generation) {
        if (!_ownerScopeIsCurrent) {
          Navigator.of(context).pop();
        } else {
          setState(() => _error = error);
        }
      }
    } finally {
      if (mounted && seq == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _add() async {
    final item = _selected;
    final dataset = _dataset;
    final mode = _mode;
    if (item == null ||
        dataset == null ||
        mode == null ||
        _saving ||
        !_ownerScopeIsCurrent) {
      return;
    }
    final seq = _generation;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      String? snapshotId;
      int? capturedAt;
      if (mode == _EmbedMode.snapshot) {
        final reference = ReportsCardReference.fromFields(
          project: item.project,
          report: item.slug,
          dataset: dataset,
        );
        if (reference == null) throw StateError('Invalid Reports reference.');
        final captured = await widget.source.captureSnapshot(
          reference: reference,
          reportId: item.slug,
          source: 'link',
          language: widget.language,
        );
        snapshotId = captured.snapshotId;
        capturedAt = captured.capturedAt;
      }
      final created = ReportsEmbedReference(
        reportId: item.slug,
        projectSlug: item.project,
        reportSlug: item.slug,
        datasetId: dataset,
        mode: mode == _EmbedMode.snapshot ? 'snapshot' : 'live',
        source: 'link',
        snapshotId: snapshotId,
        capturedAt: capturedAt,
      );
      if (!mounted ||
          seq != _generation ||
          !_ownerScopeIsCurrent ||
          _selected != item ||
          _dataset != dataset ||
          _mode != mode) {
        if (mounted && !_ownerScopeIsCurrent) Navigator.of(context).pop();
        return;
      }
      Navigator.of(context).pop(created);
    } on Object catch (error) {
      if (mounted) setState(() => _error = error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  AsodyaColorTokens _tokens(BuildContext context) =>
      Theme.of(context).extension<AsodyaThemeExtension>()?.colors ??
      (Theme.of(context).brightness == Brightness.dark
          ? AsodyaColors.darkTokens
          : AsodyaColors.lightTokens);

  @override
  Widget build(BuildContext context) {
    final t = context.tr;
    final tokens = _tokens(context);
    final textTheme = Theme.of(context).textTheme;
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return AlertDialog(
      backgroundColor: tokens.surfaceL1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: tokens.border),
      ),
      insetPadding: narrow
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 24)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      title: Row(
        children: [
          AsodyaIcon(AsodyaIcons.chartBar, size: 18, color: tokens.brandPurple),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              t('reportsSearchTitle'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleMedium?.copyWith(
                color: tokens.inkPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: math.min(
          520.0,
          math.max(240.0, MediaQuery.sizeOf(context).width - 80),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 520),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('reports-search-query'),
                      controller: _query,
                      onSubmitted: (_) => _search(),
                      enabled: !_saving,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        labelText: t('reportsSearchLabel'),
                        isDense: true,
                        suffixIcon: IconButton(
                          key: const Key('reports-search-submit'),
                          tooltip: t('reportsSearchAction'),
                          onPressed: _loading || _saving ? null : _search,
                          icon: AsodyaIcon(
                            AsodyaIcons.search,
                            size: 16,
                            color: tokens.inkMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    t('reportsSearchError'),
                    key: const Key('reports-search-error'),
                    style: textTheme.bodySmall?.copyWith(
                      color: tokens.semantic.danger.restInk,
                    ),
                  ),
                ),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              if (!_loading && _searched && _results?.items.isEmpty == true)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    t('reportsSearchEmpty'),
                    style: textTheme.bodySmall?.copyWith(
                      color: tokens.inkMuted,
                    ),
                  ),
                ),
              if (!_loading && _selected == null)
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(top: 8),
                    children: [
                      for (final item in _results?.items ?? const [])
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: _result(context, tokens, item),
                        ),
                    ],
                  ),
                ),
              if (_selected != null && !_loading)
                _datasetPicker(context, tokens),
              if (_selected != null && _view != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        key: const Key('reports-mode-live'),
                        label: Text(t('reportsLive')),
                        selected: _mode == _EmbedMode.live,
                        onSelected: _saving
                            ? null
                            : (selected) => setState(
                                () => _mode = selected ? _EmbedMode.live : null,
                              ),
                      ),
                      ChoiceChip(
                        key: const Key('reports-mode-snapshot'),
                        label: Text(t('reportsSnapshot')),
                        selected: _mode == _EmbedMode.snapshot,
                        onSelected: _saving
                            ? null
                            : (selected) => setState(
                                () => _mode = selected
                                    ? _EmbedMode.snapshot
                                    : null,
                              ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        AsodyaButton(
          key: const Key('reports-open-discovery'),
          label: t('reportsBrowseAll'),
          size: AsodyaButtonSize.small,
          variant: AsodyaButtonVariant.secondary,
          onPressed: _saving
              ? null
              : () async {
                  final result = await showReportsDiscoveryScreen(
                    context,
                    source: widget.source,
                    language: widget.language,
                    initialProject: widget.project,
                    isOwnerScopeCurrent: widget.isOwnerScopeCurrent,
                    ownerScopeRevision: widget.ownerScopeRevision,
                    expectedOwnerScopeRevision:
                        widget.expectedOwnerScopeRevision,
                  );
                  if (result != null &&
                      context.mounted &&
                      mounted &&
                      _ownerScopeIsCurrent) {
                    Navigator.of(context).pop(result);
                  }
                },
        ),
        AsodyaButton(
          label: t('cancel'),
          size: AsodyaButtonSize.small,
          variant: AsodyaButtonVariant.ghost,
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        AsodyaButton(
          key: const Key('reports-add-embed'),
          label: _saving ? t('reportsSaving') : t('reportsAddReport'),
          size: AsodyaButtonSize.small,
          variant: AsodyaButtonVariant.primary,
          onPressed: _saving || _dataset == null || _mode == null ? null : _add,
        ),
      ],
    );
  }

  Widget _result(
    BuildContext context,
    AsodyaColorTokens tokens,
    ReportsSearchItem item,
  ) => Material(
    color: tokens.surfaceL2,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: BorderSide(color: tokens.border),
    ),
    child: ListTile(
      key: Key('reports-search-result-${item.slug}'),
      dense: true,
      title: Text(
        item.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: tokens.inkPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: Text(
        '${item.chartTypes.join(', ')} · ${_audienceLabel(context, item.audience)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: tokens.inkMuted,
        ),
      ),
      trailing: IconButton(
        tooltip: context.tr('reportsOpen'),
        icon: AppIcon(AppIcons.openIn, size: 16, color: tokens.inkMuted),
        onPressed: _saving
            ? null
            : () => launchUrl(Uri.parse(item.openInReportsUrl)),
      ),
      onTap: _saving ? null : () => _select(item),
    ),
  );

  Widget _datasetPicker(BuildContext context, AsodyaColorTokens tokens) {
    final report = _view;
    final readableDatasets =
        report?.datasets.where((d) => d.canView).toList(growable: false) ??
        const <DatasetDescriptor>[];
    if (report == null || readableDatasets.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(12),
        child: Text(
          context.tr('reportsNoDatasets'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: tokens.inkMuted,
          ),
        ),
      );
    }
    return Flexible(
      child: IgnorePointer(
        ignoring: _saving,
        child: RadioGroup<String>(
          groupValue: _dataset,
          onChanged: (value) => setState(() => _dataset = value),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(top: 8),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: AsodyaButton(
                  label: context.tr('reportsSearchBack'),
                  size: AsodyaButtonSize.small,
                  variant: AsodyaButtonVariant.ghost,
                  leading: const AsodyaIcon(AsodyaIcons.arrowLeft, size: 14),
                  onPressed: _saving
                      ? null
                      : () => setState(() {
                          _selected = null;
                          _view = null;
                          _dataset = null;
                          _mode = null;
                        }),
                ),
              ),
              const SizedBox(height: 6),
              for (final dataset in readableDatasets)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Material(
                    color: _dataset == dataset.datasetId
                        ? tokens.surfaceL2
                        : tokens.surfaceL1,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: BorderSide(
                        color: _dataset == dataset.datasetId
                            ? tokens.brandPurple
                            : tokens.border,
                        width: _dataset == dataset.datasetId ? 1.5 : 1,
                      ),
                    ),
                    child: ListTile(
                      key: Key('reports-dataset-${dataset.datasetId}'),
                      selected: _dataset == dataset.datasetId,
                      leading: Icon(
                        _dataset == dataset.datasetId
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        color: _dataset == dataset.datasetId
                            ? tokens.brandPurple
                            : tokens.inkMuted,
                      ),
                      title: Text(dataset.title),
                      dense: true,
                      onTap: _saving
                          ? null
                          : () => setState(() => _dataset = dataset.datasetId),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _audienceLabel(BuildContext context, String audience) =>
      switch (audience) {
        'public' => context.tr('reportsAudiencePublic'),
        'asodya' || 'signed_in' => context.tr('reportsAudienceSignedIn'),
        'personal' => context.tr('reportsAudiencePersonal'),
        _ => context.tr('reportsAudienceRestricted'),
      };
}
