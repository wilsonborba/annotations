import 'package:asodya_ui/asodya_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:reports_view/reports_view.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../domain/models/reports_card_reference.dart';
import '../../../domain/models/reports_embed_data.dart';
import '../../../domain/services/reports_embed_source.dart';
import 'reports_embed_card.dart';
import 'scope.dart';

/// Report discovery is independent from importing a table or creating a chart.
Future<ReportsEmbedReference?> showReportsDiscoveryScreen(
  BuildContext context, {
  required ReportsEmbedSource source,
  required String language,
  String? initialProject,
  bool Function()? isOwnerScopeCurrent,
  ValueListenable<int>? ownerScopeRevision,
  int? expectedOwnerScopeRevision,
}) {
  if (isOwnerScopeCurrent?.call() == false) return Future.value();
  return Navigator.of(context).push<ReportsEmbedReference>(
    MaterialPageRoute(
      builder: (_) => ReportsDiscoveryPage(
        source: source,
        language: language,
        initialProject: initialProject,
        isOwnerScopeCurrent: isOwnerScopeCurrent,
        ownerScopeRevision: ownerScopeRevision,
        expectedOwnerScopeRevision: expectedOwnerScopeRevision,
      ),
    ),
  );
}

class ReportsDiscoveryPage extends StatefulWidget {
  const ReportsDiscoveryPage({
    super.key,
    required this.source,
    required this.language,
    this.initialProject,
    this.isOwnerScopeCurrent,
    this.ownerScopeRevision,
    this.expectedOwnerScopeRevision,
  });
  final ReportsEmbedSource source;
  final String language;
  final String? initialProject;
  final bool Function()? isOwnerScopeCurrent;
  final ValueListenable<int>? ownerScopeRevision;
  final int? expectedOwnerScopeRevision;

  @override
  State<ReportsDiscoveryPage> createState() => _ReportsDiscoveryPageState();
}

class _ReportsDiscoveryPageState extends State<ReportsDiscoveryPage> {
  final _query = TextEditingController();
  List<ReportsProjectChoice> _projects = const [];
  String? _project;
  String? _tier;
  ReportsSearchPage? _results;
  ReportsSearchItem? _selected;
  ReportView? _view;
  String? _dataset;
  ReportsPeriodSelection? _period;
  ReportsEmbedData? _preview;
  bool _snapshot = false;
  bool _loading = true;
  bool _previewLoading = false;
  bool _saving = false;
  bool _failed = false;
  ModalRoute<dynamic>? _pageRoute;
  DialogRoute<DateTimeRange>? _periodRoute;
  bool _scopeExpired = false;
  int _searchEpoch = 0;
  int _previewEpoch = 0;

  bool get _current => widget.isOwnerScopeCurrent?.call() ?? true;
  DatasetDescriptor? get _descriptor => _view?.dataset(_dataset ?? '');
  DatasetDescriptor? get _effectiveDescriptor =>
      _preview?.descriptor ?? _descriptor;
  ReportsCardReference? get _reference {
    final selected = _selected;
    final dataset = _dataset;
    if (selected == null || dataset == null) return null;
    return ReportsCardReference.fromFields(
      project: selected.project,
      report: selected.slug,
      dataset: dataset,
      period: _period,
    );
  }

  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision?.addListener(_scopeChanged);
    _catalog();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _pageRoute = ModalRoute.of(context);
  }

  void _scopeChanged() {
    if (_scopeExpired ||
        (widget.ownerScopeRevision?.value ==
                widget.expectedOwnerScopeRevision &&
            _current)) {
      return;
    }
    _scopeExpired = true;
    _searchEpoch++;
    _previewEpoch++;
    setState(() {
      _results = null;
      _selected = null;
      _view = null;
      _preview = null;
    });
    // Remove only this discovery screen and the date dialog it owns. A later
    // notification must never pop an unrelated route above this screen.
    final page = _pageRoute;
    final period = _periodRoute;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (period?.isActive == true) period!.navigator?.removeRoute(period);
      if (page?.isActive == true) page!.navigator?.removeRoute(page);
    });
  }

  bool _accept(int epoch) => mounted && _current && epoch == _previewEpoch;

  @override
  void dispose() {
    _searchEpoch++;
    _previewEpoch++;
    widget.ownerScopeRevision?.removeListener(_scopeChanged);
    _query.dispose();
    super.dispose();
  }

  Future<void> _catalog() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final projects = await widget.source.allProjects(
        language: widget.language,
      );
      if (!mounted || !_current) return;
      setState(() {
        _projects = projects;
        _project =
            projects
                .where((p) => p.slug == widget.initialProject)
                .firstOrNull
                ?.slug ??
            projects.firstOrNull?.slug;
      });
      if (_project != null) {
        await _search();
      } else {
        setState(() => _loading = false);
      }
    } catch (_) {
      if (mounted && _current) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
    }
  }

  Future<void> _search({int page = 1}) async {
    final project = _project;
    if (project == null || _saving || !_current) return;
    final epoch = ++_searchEpoch;
    _previewEpoch++;
    setState(() {
      _loading = true;
      _failed = false;
      _results = null;
      _selected = null;
      _view = null;
      _dataset = null;
      _preview = null;
      _period = null;
    });
    try {
      final results = await widget.source.searchReports(
        project: project,
        query: _query.text,
        tier: _tier,
        language: widget.language,
        page: page,
        pageSize: 12,
      );
      if (!mounted || !_current || epoch != _searchEpoch) return;
      setState(() => _results = results);
    } catch (_) {
      if (mounted && _current && epoch == _searchEpoch) {
        setState(() => _failed = true);
      }
    } finally {
      if (mounted && _current && epoch == _searchEpoch) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _select(ReportsSearchItem item) async {
    if (_saving || !_current) return;
    final epoch = ++_previewEpoch;
    setState(() {
      _selected = item;
      _view = null;
      _dataset = null;
      _period = null;
      _preview = null;
      _previewLoading = true;
      _failed = false;
    });
    try {
      final view = await widget.source.reportViewForSearchItem(
        item,
        language: widget.language,
      );
      if (!_accept(epoch)) return;
      final readable = view.datasets.where((d) => d.canView).toList();
      setState(() {
        _view = view;
        _dataset = readable.firstOrNull?.datasetId;
      });
      if (_dataset != null) await _loadPreview();
    } catch (_) {
      if (_accept(epoch)) setState(() => _failed = true);
    } finally {
      if (_accept(epoch)) setState(() => _previewLoading = false);
    }
  }

  Future<void> _loadPreview() async {
    final reference = _reference;
    if (reference == null || !_current) return;
    final epoch = ++_previewEpoch;
    setState(() {
      _previewLoading = true;
      _preview = null;
      _failed = false;
    });
    try {
      final preview = await widget.source.previewReport(
        reference,
        language: widget.language,
      );
      if (!_accept(epoch)) return;
      setState(() => _preview = preview);
    } catch (_) {
      if (_accept(epoch)) setState(() => _failed = true);
    } finally {
      if (_accept(epoch)) setState(() => _previewLoading = false);
    }
  }

  Future<void> _choosePeriod() async {
    final filters =
        _effectiveDescriptor?.filters.where((f) => f.type == 'date').toList() ??
        const <FilterInfo>[];
    if (filters.isEmpty || _saving) return;
    final filter =
        filters.where((f) => f.field == _period?.field).firstOrNull ??
        filters.first;
    final route = DialogRoute<DateTimeRange>(
      context: context,
      builder: (_) => DateRangePickerDialog(
        firstDate: DateTime(1900),
        lastDate: DateTime(2200),
        initialDateRange: _period == null
            ? null
            : DateTimeRange(
                start: DateTime.parse(_period!.from),
                end: DateTime.parse(_period!.to),
              ),
      ),
    );
    _periodRoute = route;
    final picked = await Navigator.of(context).push(route);
    if (identical(_periodRoute, route)) _periodRoute = null;
    if (!mounted || !_current || picked == null) return;
    setState(
      () => _period = ReportsPeriodSelection.fromFields(
        filter.field,
        picked.start.toIso8601String().substring(0, 10),
        picked.end.toIso8601String().substring(0, 10),
      ),
    );
    await _loadPreview();
  }

  Future<void> _confirm() async {
    final reference = _reference;
    final item = _selected;
    if (reference == null ||
        item == null ||
        _saving ||
        _previewLoading ||
        _preview?.canRender != true ||
        !_current) {
      return;
    }
    final epoch = _previewEpoch;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      final result = _snapshot
          ? await widget.source.captureSnapshot(
              reference: reference,
              reportId: item.slug,
              source: 'link',
              language: widget.language,
            )
          : ReportsEmbedReference(
              reportId: item.slug,
              projectSlug: item.project,
              reportSlug: item.slug,
              datasetId: reference.dataset,
              mode: 'live',
              source: 'link',
              period: reference.period,
            );
      if (mounted && _accept(epoch)) Navigator.of(context).pop(result);
    } catch (_) {
      if (_accept(epoch)) setState(() => _failed = true);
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
    return Scaffold(
      key: const Key('reports-discovery-screen'),
      backgroundColor: tokens.canvas,
      appBar: AppBar(
        backgroundColor: tokens.surfaceL1,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        shape: Border(bottom: BorderSide(color: tokens.border)),
        title: Row(
          children: [
            AsodyaIcon(
              AsodyaIcons.chartBar,
              size: 18,
              color: tokens.brandPurple,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                t('reportsDiscoveryTitle'),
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
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              decoration: BoxDecoration(
                color: tokens.surfaceL1,
                border: Border(bottom: BorderSide(color: tokens.border)),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final project = DropdownButtonFormField<String>(
                    key: const Key('reports-discovery-project'),
                    initialValue: _project,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: t('reportsProject'),
                      isDense: true,
                    ),
                    items: [
                      for (final p in _projects)
                        DropdownMenuItem(
                          value: p.slug,
                          child: Text(p.name, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: _saving || _loading
                        ? null
                        : (value) {
                            setState(() => _project = value);
                            _search();
                          },
                  );
                  final tier = DropdownButtonFormField<String>(
                    key: const Key('reports-discovery-tier'),
                    initialValue: _tier ?? '',
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: t('reportsDataTier'),
                      isDense: true,
                    ),
                    items: [
                      DropdownMenuItem(
                        value: '',
                        child: Text(t('reportsAllTiers')),
                      ),
                      for (final value in ['real', 'hybrid', 'sample'])
                        DropdownMenuItem(
                          value: value,
                          child: Text(
                            t(
                              'reports${value[0].toUpperCase()}${value.substring(1)}',
                            ),
                          ),
                        ),
                    ],
                    onChanged: _saving || _loading
                        ? null
                        : (value) {
                            setState(
                              () =>
                                  _tier = value?.isEmpty == true ? null : value,
                            );
                            _search();
                          },
                  );
                  final search = TextField(
                    key: const Key('reports-discovery-query'),
                    controller: _query,
                    enabled: !_saving,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      labelText: t('reportsSearchLabel'),
                      isDense: true,
                      suffixIcon: IconButton(
                        key: const Key('reports-discovery-search'),
                        tooltip: t('reportsSearchAction'),
                        onPressed: _saving || _loading ? null : () => _search(),
                        icon: AsodyaIcon(
                          AsodyaIcons.search,
                          size: 16,
                          color: tokens.inkMuted,
                        ),
                      ),
                    ),
                  );
                  return constraints.maxWidth >= 760
                      ? Row(
                          children: [
                            SizedBox(width: 210, child: project),
                            const SizedBox(width: 12),
                            SizedBox(width: 170, child: tier),
                            const SizedBox(width: 12),
                            Expanded(child: search),
                          ],
                        )
                      : Column(
                          children: [
                            Row(
                              children: [
                                Expanded(child: project),
                                const SizedBox(width: 10),
                                Expanded(child: tier),
                              ],
                            ),
                            const SizedBox(height: 10),
                            search,
                          ],
                        );
                },
              ),
            ),
            if (_loading || _saving)
              LinearProgressIndicator(
                minHeight: 2,
                color: tokens.brandPurple,
                backgroundColor: tokens.surfaceL2,
              ),
            if (_failed)
              Container(
                margin: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceL2,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: tokens.semantic.danger.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        t('reportsSearchError'),
                        style: textTheme.bodySmall?.copyWith(
                          color: tokens.semantic.danger.restInk,
                        ),
                      ),
                    ),
                    AsodyaButton(
                      label: t('reportsRetry'),
                      size: AsodyaButtonSize.small,
                      variant: AsodyaButtonVariant.secondary,
                      onPressed: _saving
                          ? null
                          : () => _selected == null
                                ? _search()
                                : _select(_selected!),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 800) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          width: 336,
                          decoration: BoxDecoration(
                            color: tokens.surfaceL1,
                            border: Border(
                              right: BorderSide(color: tokens.border),
                            ),
                          ),
                          child: _browse(tokens),
                        ),
                        Expanded(child: _details(tokens)),
                      ],
                    );
                  }
                  return _selected == null ? _browse(tokens) : _details(tokens);
                },
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: tokens.surfaceL1,
                border: Border(top: BorderSide(color: tokens.border)),
              ),
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (_selected != null)
                      AsodyaButton(
                        label: t('reportsSearchBack'),
                        size: AsodyaButtonSize.small,
                        variant: AsodyaButtonVariant.ghost,
                        leading: const AsodyaIcon(
                          AsodyaIcons.arrowLeft,
                          size: 14,
                        ),
                        onPressed: _saving
                            ? null
                            : () {
                                _previewEpoch++;
                                setState(() {
                                  _selected = null;
                                  _preview = null;
                                  _view = null;
                                });
                              },
                      ),
                    AsodyaButton(
                      key: const Key('reports-discovery-confirm'),
                      label: t(_saving ? 'reportsSaving' : 'reportsAddReport'),
                      size: AsodyaButtonSize.medium,
                      variant: AsodyaButtonVariant.primary,
                      leading: const AsodyaIcon(AsodyaIcons.add, size: 15),
                      onPressed:
                          _saving ||
                              _previewLoading ||
                              _preview?.canRender != true
                          ? null
                          : _confirm,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _browse(AsodyaColorTokens tokens) {
    final results = _results;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      children: [
        Expanded(
          child: _loading
              ? const SizedBox.shrink()
              : results == null || results.items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      context.tr('reportsSearchEmpty'),
                      style: textTheme.bodyMedium?.copyWith(
                        color: tokens.inkMuted,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.separated(
                  key: const Key('reports-discovery-results'),
                  padding: const EdgeInsets.all(10),
                  itemCount: results.items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final item = results.items[index];
                    if (!item.canView) return const SizedBox.shrink();
                    final isSelected = _selected == item;
                    return Material(
                      color: isSelected ? tokens.surfaceL2 : tokens.surfaceL1,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                        side: BorderSide(
                          color: isSelected ? tokens.brandPurple : tokens.border,
                          width: isSelected ? 1.5 : 1,
                        ),
                      ),
                      child: InkWell(
                        key: Key('reports-discovery-result-${item.slug}'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: _saving ? null : () => _select(item),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              AsodyaIcon(
                                AsodyaIcons.chartBar,
                                size: 16,
                                color: isSelected
                                    ? tokens.brandPurple
                                    : tokens.inkMuted,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      item.name,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: textTheme.bodyMedium?.copyWith(
                                        color: tokens.inkPrimary,
                                        fontWeight: isSelected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                      ),
                                    ),
                                    if (item.chartTypes.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        item.chartTypes.join(' · '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: textTheme.labelSmall?.copyWith(
                                          color: tokens.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (results != null && results.total > 0)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: tokens.border)),
            ),
            child: Row(
              children: [
                IconButton(
                  key: const Key('reports-discovery-previous'),
                  tooltip: context.tr('reportsPreviousPage'),
                  onPressed: _loading || _saving || results.page <= 1
                      ? null
                      : () => _search(page: results.page - 1),
                  icon: AsodyaIcon(
                    AsodyaIcons.chevronLeft,
                    size: 16,
                    color: tokens.inkPrimary,
                  ),
                ),
                Expanded(
                  child: Text(
                    context.tr('reportsPageCount', {
                      'page': '${results.page}',
                      'pages': '${(results.total / results.pageSize).ceil()}',
                    }),
                    textAlign: TextAlign.center,
                    style: textTheme.labelMedium?.copyWith(
                      color: tokens.inkMuted,
                    ),
                  ),
                ),
                IconButton(
                  key: const Key('reports-discovery-next'),
                  tooltip: context.tr('reportsNextPage'),
                  onPressed:
                      _loading ||
                          _saving ||
                          results.page * results.pageSize >= results.total
                      ? null
                      : () => _search(page: results.page + 1),
                  icon: AsodyaIcon(
                    AsodyaIcons.chevronRight,
                    size: 16,
                    color: tokens.inkPrimary,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _details(AsodyaColorTokens tokens) {
    final view = _view;
    final textTheme = Theme.of(context).textTheme;
    if (_selected == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            context.tr('reportsChooseReport'),
            style: textTheme.bodyMedium?.copyWith(color: tokens.inkMuted),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (view == null) {
      return _previewLoading
          ? const Center(child: CircularProgressIndicator())
          : const SizedBox.shrink();
    }
    final descriptor = _effectiveDescriptor;
    final dates =
        descriptor?.filters.where((filter) => filter.type == 'date').toList() ??
        const <FilterInfo>[];
    final meta = descriptor?.meta;
    String firstDate(Iterable<String?> values) => values
        .whereType<String>()
        .map((value) => value.trim())
        .firstWhere((value) => value.isNotEmpty, orElse: () => '');
    final period = _period == null
        ? [
            firstDate([
              meta?.periodStart,
              _preview?.reportView?.period?.start,
              view.period?.start,
            ]),
            firstDate([
              meta?.periodEnd,
              _preview?.reportView?.period?.end,
              view.period?.end,
            ]),
          ].where((value) => value.isNotEmpty).toSet().join(' - ')
        : '${_period!.from} - ${_period!.to}';
    return ListView(
      key: const Key('reports-discovery-details'),
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          view.title,
          style: textTheme.headlineSmall?.copyWith(
            color: tokens.inkPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        if (view.description.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              view.description,
              style: textTheme.bodyMedium?.copyWith(color: tokens.inkMuted),
            ),
          ),
        if (view.tags.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in view.tags)
                  AsodyaBadge(label: tag, tone: AsodyaBadgeTone.neutral),
              ],
            ),
          ),
        const SizedBox(height: 20),
        DropdownButtonFormField<String>(
          key: ValueKey('reports-discovery-source-${view.report}'),
          initialValue: _dataset,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: context.tr('reportsSourceSelection'),
            isDense: true,
          ),
          items: [
            for (final source in view.datasets.where((d) => d.canView))
              DropdownMenuItem(
                value: source.datasetId,
                child: Text(source.title, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: _saving
              ? null
              : (value) {
                  setState(() {
                    _dataset = value;
                    _period = null;
                  });
                  _loadPreview();
                },
        ),
        if (descriptor?.description.isNotEmpty == true)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              descriptor!.description,
              style: textTheme.bodySmall?.copyWith(color: tokens.inkMuted),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            meta?.source.isNotEmpty == true
                ? meta!.source
                : context.tr('reportsSourceUnavailable'),
            style: textTheme.bodySmall?.copyWith(color: tokens.inkMuted),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          context.tr('reportsPeriodSelection'),
          style: textTheme.titleSmall?.copyWith(
            color: tokens.inkPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            period.isEmpty ? context.tr('reportsPeriodUnavailable') : period,
            style: textTheme.bodySmall?.copyWith(color: tokens.inkMuted),
          ),
        ),
        if (dates.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                AsodyaButton(
                  key: const Key('reports-discovery-period'),
                  label: context.tr('reportsChoosePeriod'),
                  size: AsodyaButtonSize.small,
                  variant: AsodyaButtonVariant.secondary,
                  leading: const AsodyaIcon(AsodyaIcons.calendar, size: 14),
                  onPressed: _saving ? null : _choosePeriod,
                ),
                if (_period != null)
                  AsodyaButton(
                    label: context.tr('reportsAllPeriods'),
                    size: AsodyaButtonSize.small,
                    variant: AsodyaButtonVariant.ghost,
                    onPressed: _saving
                        ? null
                        : () {
                            setState(() => _period = null);
                            _loadPreview();
                          },
                  ),
              ],
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              context.tr('reportsPeriodFixed'),
              style: textTheme.bodySmall?.copyWith(color: tokens.inkMuted),
            ),
          ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              key: const Key('reports-discovery-live'),
              label: Text(context.tr('reportsLive')),
              selected: !_snapshot,
              onSelected: _saving
                  ? null
                  : (_) => setState(() => _snapshot = false),
            ),
            ChoiceChip(
              key: const Key('reports-discovery-snapshot'),
              label: Text(context.tr('reportsSnapshot')),
              selected: _snapshot,
              onSelected: _saving
                  ? null
                  : (_) => setState(() => _snapshot = true),
            ),
          ],
        ),
        const SizedBox(height: 20),
        Text(
          context.tr('reportsPreview'),
          style: textTheme.titleSmall?.copyWith(
            color: tokens.inkPrimary,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          height: 340,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: tokens.surfaceL1,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: tokens.border),
          ),
          child: _previewLoading
              ? const Center(child: CircularProgressIndicator())
              : _preview == null
              ? Center(
                  child: Text(
                    context.tr('reportsNoDatasets'),
                    style: textTheme.bodySmall?.copyWith(
                      color: tokens.inkMuted,
                    ),
                  ),
                )
              : ReportsEmbedCard(
                  data: _preview,
                  loading: false,
                  snapshot: false,
                  onOpen: () => launchUrl(Uri.parse(_reference!.sourceUrl)),
                ),
        ),
      ],
    );
  }
}
