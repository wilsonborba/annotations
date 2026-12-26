import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../domain/models/note_document.dart';
import '../../../../domain/models/reports_embed_data.dart';
import '../../../../domain/services/quiz_card_service.dart';
import '../../../../domain/services/reports_embed_source.dart';
import '../../../../domain/services/task_card_service.dart';
import '../../../../core/landing_settings.dart';
import '../../components/reports_embed_card.dart';
import '../../components/page_card_transform.dart';
import '../../components/report_magnifier_dialog.dart';
import '../../components/quiz_card_view.dart';
import '../../components/task_card_view.dart';
import '../../components/task_dialog.dart';
import '../../handlers/paper_handler.dart';

/// Live projections for Reports and task references in a paper note.
/// The caller must pass a trusted installed account id from its auth scope.
class NoteEmbeddedCardsLayer extends StatefulWidget {
  const NoteEmbeddedCardsLayer({
    super.key,
    required this.document,
    required this.view,
    this.reportsSource,
    this.trustedAccountId,
    this.publicProjection = false,
    this.language = 'en',
    this.loadTask,
    this.updateTask,
    this.deleteTask,
    this.loadQuiz,
    this.quizOnly = false,
    this.onSignIn,
    this.onTaskCardMeasurementChanged,
    this.visiblePageRange,
  });

  final NoteDocument document;
  final PaperView view;
  final ReportsEmbedSource? reportsSource;
  final String? trustedAccountId;
  final bool publicProjection;
  final String language;
  final Future<TaskSummary?> Function(String taskId)? loadTask;

  /// Saves the changes of a task from its card dialog; null reads only.
  final UpdateOwnerTask? updateTask;

  /// Deletes the task from the owner account and removes its card.
  final Future<void> Function(String cardId, String taskId)? deleteTask;
  final Future<QuizSummary?> Function(String quizId)? loadQuiz;
  final bool quizOnly;
  final VoidCallback? onSignIn;
  final TaskCardMeasurementChanged? onTaskCardMeasurementChanged;

  /// Vertical `[minY, maxY]` clip range in page units (for `a2Horizontal` mode).
  final ({double minY, double maxY})? visiblePageRange;

  /// How often the live cards load again by themselves (annotations#90).
  static const refreshEvery = Duration(minutes: 15);

  @override
  State<NoteEmbeddedCardsLayer> createState() => _NoteEmbeddedCardsLayerState();
}

class _NoteEmbeddedCardsLayerState extends State<NoteEmbeddedCardsLayer> {
  static const _liveKinds = {'reports_embed', 'task_card', 'quiz_card'};

  final _reports = <String, ReportsEmbedData>{};
  final _tasks = <String, TaskSummary>{};
  final _quizzes = <String, QuizSummary>{};
  final _quizFailures = <String>{};
  final _loading = <String>{};
  final _taskCardReporterKeys =
      <String, GlobalKey<_TaskCardSizeReporterState>>{};

  /// The source of the data of each card (see [_sourceOf]).
  final _sources = <String, String>{};

  /// The current request of each card. A later request or a reset makes
  /// the answer of an earlier one void.
  final _requests = <String, Object>{};

  /// When each Reports card last got its live data.
  final _updatedAt = <String, DateTime>{};
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _sync();
    _refreshTimer = Timer.periodic(
      NoteEmbeddedCardsLayer.refreshEvery,
      (_) => _refreshAll(),
    );
  }

  @override
  void didUpdateWidget(NoteEmbeddedCardsLayer old) {
    super.didUpdateWidget(old);
    if (old.reportsSource != widget.reportsSource ||
        old.trustedAccountId != widget.trustedAccountId ||
        old.publicProjection != widget.publicProjection ||
        old.language != widget.language ||
        old.loadTask != widget.loadTask ||
        old.loadQuiz != widget.loadQuiz ||
        old.quizOnly != widget.quizOnly) {
      _reset();
      _sync();
    } else if (!identical(old.document, widget.document)) {
      // Each edit makes a new document. Only a card with a new source
      // loads again; text, drawings and moves keep the data (annotations#90).
      _sync();
    }
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _requests.clear();
    for (final key in _taskCardReporterKeys.values) {
      key.currentState?.unregister();
    }
    _taskCardReporterKeys.clear();
    super.dispose();
  }

  List<Map<String, dynamic>> get _items => widget.document is PaperDocument
      ? (widget.document.toJson()['items'] as List? ?? const [])
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .where((item) => !widget.quizOnly || item['kind'] == 'quiz_card')
            // Public projections already draw a lock for these placeholders
            // in the paper layer. Do not cover it with a second card surface.
            .where(
              (item) => !widget.publicProjection || item['restricted'] != true,
            )
            .toList(growable: false)
      : const [];

  /// What a card loads from: the card without its place and size.
  static String _sourceOf(Map<String, dynamic> item) => jsonEncode({
    for (final entry in item.entries)
      if (!const {'x', 'y', 'width', 'height'}.contains(entry.key))
        entry.key: entry.value,
  });

  void _reset() {
    for (final key in _taskCardReporterKeys.values) {
      key.currentState?.unregister();
    }
    _taskCardReporterKeys.clear();
    _reports.clear();
    _tasks.clear();
    _quizzes.clear();
    _quizFailures.clear();
    _loading.clear();
    _sources.clear();
    _requests.clear();
    _updatedAt.clear();
  }

  /// Loads the new cards and the cards with a new source, and forgets the
  /// removed cards. The other cards keep their data.
  void _sync() {
    final ids = <String>{};
    for (final item in _items) {
      final id = item['id'];
      if (id is! String || id.isEmpty || !_liveKinds.contains(item['kind'])) {
        continue;
      }
      ids.add(id);
      final source = _sourceOf(item);
      if (_sources[id] == source) continue;
      _forget(id);
      _sources[id] = source;
      _load(item, id);
    }
    for (final id in _sources.keys.toList()) {
      if (ids.contains(id)) continue;
      _forget(id);
      _sources.remove(id);
      _taskCardReporterKeys.remove(id);
    }
  }

  void _forget(String id) {
    _reports.remove(id);
    _tasks.remove(id);
    _quizzes.remove(id);
    _quizFailures.remove(id);
    _loading.remove(id);
    _requests.remove(id);
    _updatedAt.remove(id);
  }

  void _load(Map<String, dynamic> item, String id) {
    switch (item['kind']) {
      case 'reports_embed':
        _loadReport(item, id);
      case 'task_card':
        _loadTask(item, id);
      case 'quiz_card':
        _loadQuiz(item, id);
    }
  }

  /// The automatic refresh: the live cards load again and keep their data
  /// on the page while they load. A snapshot keeps its captured data.
  void _refreshAll() {
    if (!mounted || widget.publicProjection) return;
    for (final item in _items) {
      final id = item['id'];
      if (id is! String || !_sources.containsKey(id)) continue;
      if (_loading.contains(id) || item['mode'] == 'snapshot') continue;
      _load(item, id);
    }
  }

  /// Starts a request for the card [id] and returns its ticket.
  Object _start(String id) {
    final ticket = _requests[id] = Object();
    setState(() => _loading.add(id));
    return ticket;
  }

  bool _current(String id, Object ticket) =>
      mounted && identical(_requests[id], ticket);

  void _finish(String id, Object ticket) {
    if (_current(id, ticket)) setState(() => _loading.remove(id));
  }

  Future<void> _loadQuiz(Map<String, dynamic> item, String id) async {
    if (widget.publicProjection) return;
    final quizId = item['quiz_id'];
    final load = widget.loadQuiz;
    if (quizId is! String || quizId.trim().isEmpty || load == null) {
      if (mounted) setState(() => _quizFailures.add(id));
      return;
    }
    final ticket = _start(id);
    // A failed refresh keeps the quiz that the card shows.
    void failed() {
      if (_quizzes[id] == null) setState(() => _quizFailures.add(id));
    }

    try {
      final result = await load(quizId);
      if (!_current(id, ticket)) return;
      if (result == null || result.quizId != quizId) {
        failed();
      } else {
        setState(() {
          _quizzes[id] = result;
          _quizFailures.remove(id);
        });
      }
    } on Object {
      if (_current(id, ticket)) failed();
    } finally {
      _finish(id, ticket);
    }
  }

  Future<void> _loadReport(Map<String, dynamic> item, String id) async {
    final source = widget.reportsSource;
    if (source == null) {
      final state = widget.publicProjection
          ? ReportsEmbedState.restricted
          : ReportsEmbedState.signInRequired;
      if (mounted) {
        setState(
          () => _reports[id] = ReportsEmbedData(state: state, reference: null),
        );
      }
      return;
    }
    final ticket = _start(id);
    try {
      final result = await source.loadDocument(
        item,
        trustedAccountId: widget.trustedAccountId,
        language: widget.language,
        publicProjection: widget.publicProjection,
      );
      if (!_current(id, ticket)) return;
      setState(() {
        _reports[id] = result;
        if (result.state == ReportsEmbedState.readable) {
          _updatedAt[id] = DateTime.now();
        }
      });
    } on Object {
      if (!_current(id, ticket)) return;
      setState(
        () => _reports[id] = ReportsEmbedData(
          state: ReportsEmbedState.unavailable,
          reference: null,
        ),
      );
    } finally {
      _finish(id, ticket);
    }
  }

  Future<void> _loadTask(Map<String, dynamic> item, String id) async {
    if (widget.publicProjection) return;
    final taskId = item['task_id'];
    final load = widget.loadTask;
    if (taskId is! String || taskId.isEmpty || load == null) return;
    final ticket = _start(id);
    try {
      final result = await load(taskId);
      if (!_current(id, ticket)) return;
      if (result != null) setState(() => _tasks[id] = result);
    } on Object {
      // A failed refresh leaves any already permitted saved details visible.
    } finally {
      _finish(id, ticket);
    }
  }

  /// Opens the task of the card [id]; a saved change shows at once.
  Future<void> _openTask(String id) async {
    final task = _tasks[id];
    if (task == null) return;
    final source = _sources[id];
    final saved = await showTaskDialog(
      context,
      task: task,
      update: widget.updateTask,
      onDelete: widget.deleteTask == null
          ? null
          : () => widget.deleteTask!(id, task.taskId),
    );
    if (saved != null && mounted && _sources[id] == source) {
      setState(() {
        // A refresh that started before the save has older data.
        _requests.remove(id);
        _loading.remove(id);
        _tasks[id] = saved;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final range = widget.visiblePageRange;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final item in items)
          if (item['id'] is String)
            if (_bounds(item) case final Rect rect)
              if (range == null ||
                  (rect.bottom >= range.minY && rect.top <= range.maxY))
                if (item['kind'] == 'reports_embed')
                  Positioned.fromRect(
                    rect: widget.view.rectToScreen(rect),
                    child: PageCardTransform(
                      width: rect.width,
                      height: rect.height,
                      zoom: widget.view.zoom,
                      child: ReportsEmbedCard(
                        data: _reports[item['id']],
                        loading: _loading.contains(item['id']),
                        snapshot: item['mode'] == 'snapshot',
                        onRetry: widget.publicProjection
                            ? null
                            : () => _loadReport(item, item['id'] as String),
                        onRefresh: widget.publicProjection
                            ? null
                            : () => _loadReport(item, item['id'] as String),
                        updatedAt: _updatedAt[item['id']],
                        onSignIn: widget.onSignIn,
                        onOpen: _openReports(_reports[item['id']]),
                        onMagnify: _reports[item['id']]?.canRender == true
                            ? () => showDialog<void>(
                                context: context,
                                builder: (_) => ReportMagnifierDialog(
                                  data: _reports[item['id']]!,
                                  snapshot: item['mode'] == 'snapshot',
                                ),
                              )
                            : null,
                      ),
                    ),
                  )
                else if (item['kind'] == 'task_card')
                  () {
                    final publicTask = widget.publicProjection
                        ? TaskSummary.tryFromPublicTaskCard(item)
                        : null;
                    final resolvedTask = publicTask ?? _tasks[item['id']];
                    return Positioned(
                      key: ValueKey('embedded-task-card-position-${item['id']}'),
                      left: widget.view.toScreen(Offset(rect.left, rect.top)).dx,
                      top: widget.view.toScreen(Offset(rect.left, rect.top)).dy,
                      width: rect.width * widget.view.zoom,
                      // The card fills at least its stored frame, so the frame
                      // that the editor rules and a move outline use is the
                      // card that the user sees (annotations#72). The reporter
                      // stays inside: its dry height is the natural height.
                      child: PageCardTransform(
                        width: rect.width,
                        height: rect.height,
                        zoom: widget.view.zoom,
                        fixedHeight: false,
                        child: _TaskCardSizeReporter(
                          key: _taskCardReporterKeys.putIfAbsent(
                            item['id'] as String,
                            () => GlobalKey<_TaskCardSizeReporterState>(),
                          ),
                          id: item['id'] as String,
                          width: rect.width,
                          onMeasurementChanged:
                              widget.onTaskCardMeasurementChanged,
                          child: TaskCardView(
                            key: Key('embedded-task-card-${item['id']}'),
                            task: resolvedTask,
                            loading:
                                !widget.publicProjection &&
                                _loading.contains(item['id']),
                            restricted:
                                widget.publicProjection && publicTask == null,
                            unavailable:
                                !widget.publicProjection &&
                                !_loading.contains(item['id']) &&
                                _tasks[item['id']] == null,
                            onOpen: publicTask != null
                                ? () => launchUrl(
                                    LandingSettings.publicTaskUri(
                                      publicTask.publicShareId!,
                                    ),
                                    mode: LaunchMode.externalApplication,
                                  )
                                : _tasks[item['id']] == null
                                ? null
                                : () => _openTask(item['id'] as String),
                            onRetry:
                                widget.publicProjection ||
                                    widget.loadTask == null
                                ? null
                                : () => _loadTask(item, item['id'] as String),
                          ),
                        ),
                      ),
                    );
                  }()
                else if (item['kind'] == 'quiz_card')
                  Positioned(
                    left: widget.view.toScreen(Offset(rect.left, rect.top)).dx,
                    top: widget.view.toScreen(Offset(rect.left, rect.top)).dy,
                    width: rect.width * widget.view.zoom,
                    child: QuizCardView(
                      quiz: _quizzes[item['id']],
                      loading: _loading.contains(item['id']),
                      restricted: widget.publicProjection,
                      unavailable:
                          !widget.publicProjection &&
                          !_loading.contains(item['id']) &&
                          (_quizFailures.contains(item['id']) ||
                              _quizzes[item['id']] == null),
                      onRetry:
                          widget.publicProjection || widget.loadQuiz == null
                          ? null
                          : () => _loadQuiz(item, item['id'] as String),
                      onOpen:
                          item['quiz_id'] is String &&
                              (item['quiz_id'] as String).trim().isNotEmpty
                          ? () {
                              final uri = Uri.parse(
                                '${LandingSettings.certifications}/v1/quizzes/${Uri.encodeComponent((item['quiz_id'] as String).trim())}',
                              );
                              launchUrl(
                                uri,
                                mode: LaunchMode.externalApplication,
                              );
                            }
                          : null,
                    ),
                  ),
      ],
    );
  }

  Rect? _bounds(Map<String, dynamic> item) {
    final x = item['x'], y = item['y'], w = item['width'], h = item['height'];
    if ([x, y, w, h].any((value) => value is! num)) return null;
    final rect = Rect.fromLTWH(
      (x as num).toDouble(),
      (y as num).toDouble(),
      (w as num).toDouble(),
      (h as num).toDouble(),
    );
    return rect.isFinite && rect.width > 0 && rect.height > 0 ? rect : null;
  }

  VoidCallback? _openReports(ReportsEmbedData? data) {
    final value = data?.openInReportsUrl;
    if (value == null) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'reports.asodya.com') {
      return null;
    }
    return () => launchUrl(uri, mode: LaunchMode.externalApplication);
  }
}

class _TaskCardSizeReporter extends StatefulWidget {
  const _TaskCardSizeReporter({
    super.key,
    required this.id,
    required this.width,
    required this.onMeasurementChanged,
    required this.child,
  });

  final String id;
  final double width;
  final TaskCardMeasurementChanged? onMeasurementChanged;
  final Widget child;

  @override
  State<_TaskCardSizeReporter> createState() => _TaskCardSizeReporterState();
}

class _TaskCardSizeReporterState extends State<_TaskCardSizeReporter> {
  final _key = GlobalKey();
  final _owner = Object();
  var _measurementPending = false;
  var _registered = false;

  @override
  void didUpdateWidget(_TaskCardSizeReporter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id ||
        oldWidget.width != widget.width ||
        oldWidget.onMeasurementChanged != widget.onMeasurementChanged) {
      _unregister(oldWidget);
    }
  }

  void unregister() => _unregister();

  void _unregister([_TaskCardSizeReporter? source]) {
    if (!_registered) return;
    final current = source ?? widget;
    current.onMeasurementChanged?.call(
      current.id,
      _owner,
      current.width,
      null,
      null,
    );
    _registered = false;
  }

  double? _dryHeightAtPageWidth(double pageWidth) {
    if (!pageWidth.isFinite || pageWidth <= 0) return null;
    final render = _key.currentContext?.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) {
      return null;
    }
    try {
      final size = render.getDryLayout(
        BoxConstraints.tightFor(width: pageWidth),
      );
      return size.height.isFinite && size.height > 0 ? size.height : null;
    } on FlutterError {
      return null;
    } on UnsupportedError {
      return null;
    }
  }

  void _scheduleMeasurement() {
    if (_measurementPending) return;
    _measurementPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measurementPending = false;
      if (!mounted) return;
      final render = _key.currentContext?.findRenderObject();
      if (render is RenderBox && render.hasSize) {
        final height = render.size.height;
        final expectedWidth = widget.width;
        if (height.isFinite &&
            height > 0 &&
            (render.size.width - expectedWidth).abs() <= 0.01) {
          widget.onMeasurementChanged?.call(
            widget.id,
            _owner,
            widget.width,
            height,
            _dryHeightAtPageWidth,
          );
          _registered = true;
        } else {
          _unregister();
        }
      } else {
        _unregister();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    _scheduleMeasurement();
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        _scheduleMeasurement();
        return false;
      },
      child: SizeChangedLayoutNotifier(
        child: KeyedSubtree(key: _key, child: widget.child),
      ),
    );
  }

  @override
  void dispose() {
    _unregister();
    super.dispose();
  }
}
