import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/features.dart';
import '../../../../core/note_limits.dart';
import '../../../../core/platform_profile.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/reports_api_adapter.dart';
import '../../../../domain/models/local_note.dart';
import '../../../../domain/models/note_document.dart';
import '../../../../domain/models/reports_embed_data.dart';
import '../../../../domain/services/certifications_browser_handoff.dart';
import '../../../../domain/services/installed_account.dart';
import '../../../../domain/services/local_note_store.dart';
import '../../../../domain/services/content_job_service.dart';
import '../../../../domain/services/pdf_export_mapper.dart' show PdfExportMode;
import '../../../../domain/services/local_workspace.dart';
import '../../../../domain/services/note_autosave.dart';
import '../../../../domain/services/note_history.dart'
    show CommandKind, HistoryCommand;
import '../../../../domain/services/note_sync_service.dart';
import '../../../../domain/services/note_reports_service.dart';
import '../../../../domain/services/native_auth_service.dart';
import '../../../../domain/services/prepared_certification_service.dart';
import '../../../../domain/services/quiz_card_service.dart';
import '../../../../domain/services/reports_embed_source.dart';
import '../../../../domain/services/reports_chart_data.dart';
import '../../../../domain/services/chart_table_draft.dart';
import '../../../../domain/services/reports_xlsx_data.dart';
import '../../../../domain/services/task_card_service.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/tokens.dart';
import '../../handlers/attachment_handler.dart';
import '../../handlers/paper_handler.dart';
import '../../handlers/export_handler.dart';
import '../../handlers/reports_pdf_capture.dart';
import '../export/export_dialog.dart';
import '../../components/reports_search_dialog.dart';
import '../../components/reports_discovery_page.dart';
import '../../components/reports_create_dialog.dart';
import '../../components/task_card_picker.dart';
import '../typed/note_screen.dart';
import 'content_job_review_page.dart';
import 'transcription_review_page.dart';
import 'workspace_page.dart' show showNoteProjectDialog;

/// `/v1/write/<id>`: one local note in the editor of this platform.
/// The page height of a Reports card inserted on a phone.
///
/// The card text keeps its screen size at every zoom, so a frame in page
/// units alone leaves no room for the chart when the phone shows the page at
/// its fit-width zoom. The frame therefore comes from screen pixels at that
/// zoom: the 240 px chart that ReportsView verifies for embeds, plus the card
/// header, title, description and footer (about 216 px at text scale 1). It
/// is never lower than the earlier 544 units and stays on the 8-unit grid.
@visibleForTesting
double phoneReportCardHeight({
  required double? viewWidth,
  required double pageWidth,
  double textScale = 1,
}) {
  const fallback = 544.0;
  const chartPixels = 240.0;
  const framePixels = 216.0;
  if (viewWidth == null ||
      !viewWidth.isFinite ||
      viewWidth <= 0 ||
      !pageWidth.isFinite ||
      pageWidth <= 0) {
    return fallback;
  }
  final fitZoom = viewWidth / pageWidth;
  final scale = textScale.isFinite && textScale > 0 ? textScale : 1.0;
  final units = (chartPixels + framePixels * scale) / fitZoom;
  return math.max(
    fallback,
    (units / EditorGrid.cell).ceil() * EditorGrid.cell.toDouble(),
  );
}

class NoteEditorPage extends StatefulWidget {
  const NoteEditorPage({
    super.key,
    required this.noteId,
    this.transcriptionReviewForTesting,
    this.contentJobsForTesting,
  });

  final String noteId;

  /// Fixture-only injection while no reviewed runtime is released. The
  /// production entry remains hidden with [FeatureSwitches.transcription].
  @visibleForTesting
  final TranscriptionReviewAccess? transcriptionReviewForTesting;

  /// Fixture-only optional adapter while Cortex content jobs remain off by
  /// default and no runtime activation is released.
  @visibleForTesting
  final ContentJobReviewAccess? contentJobsForTesting;

  @override
  State<NoteEditorPage> createState() => _NoteEditorPageState();
}

class _NoteEditorPageState extends State<NoteEditorPage>
    with WidgetsBindingObserver {
  PaperHandler? _handler;

  /// The workspace that holds this note open, released on dispose.
  LocalWorkspace? _heldIn;
  LocalNote? _note;
  LocalNote? _originalRepresentation, _typedRepresentation;
  bool _missing = false;
  bool _focusMode = false;
  bool _pageLocked = false;
  bool _preparingQuiz = false;
  bool _syncing = false;
  SaveState? _lastAutosaveState;
  PaperHandler? _observedAutosaveHandler;
  InstalledAccount? _installed;
  ReportsEmbedSource? _reportsSource;
  InstalledAccount? _reportsSourceInstalled;
  NativeSession? _reportsSourceSession;
  String? _reportsSourceAccountId;
  ExportHandler? _activeExport;
  int _openGeneration = 0;
  final TextEditingController _titleController = TextEditingController();
  final FocusNode _titleFocus = FocusNode();
  final ValueNotifier<int> _reportsOwnerScopeRevision = ValueNotifier(0);
  int _returnCheckSerial = 0;
  _PreparedQuizReturn? _pendingQuizReturn;
  bool _hasOpened = false;

  String _newCardId() {
    final random = math.Random.secure();
    return List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  bool _ownerMatchesInstalled(
    LocalNote? note,
    InstalledAccount? installed,
    NativeSession? session,
  ) {
    if (note == null ||
        installed == null ||
        !installed.signedIn ||
        session == null) {
      return false;
    }
    final ownerId = installed.localOwnerId;
    if (ownerId == null ||
        ownerId.isEmpty ||
        installed.userUuidId != ownerId ||
        session.verifiedUserUuidId != ownerId) {
      return false;
    }
    return note.accountId == null || note.accountId == ownerId;
  }

  bool _reportsOwnerIsCurrent({
    required int generation,
    required PaperHandler handler,
    required LocalNote note,
    required InstalledAccount installed,
    required NativeSession session,
  }) =>
      mounted &&
      generation == _openGeneration &&
      identical(handler, _handler) &&
      identical(note, _note) &&
      identical(installed, _installed) &&
      identical(session, installed.activeSession) &&
      _ownerMatchesInstalled(note, installed, session);

  ({double width, double height, Offset? at}) _structuredCardFrame(
    PaperHandler handler, {
    required bool isReport,
  }) {
    final profile = mounted ? AppScope.of(context).workspace?.profile : null;
    if (profile == PlatformProfile.phone) {
      final width = math.min(880.0, math.max(1.0, handler.pageWidth - 48));
      final height = isReport
          ? phoneReportCardHeight(
              viewWidth: handler.view.value?.size.width,
              pageWidth: handler.pageWidth,
              textScale: MediaQuery.textScalerOf(context).scale(1),
            )
          : 288.0;
      final top = (handler.view.value?.visiblePage.top ?? 0) + 24;
      final x = math.max(0.0, (handler.pageWidth - width) / 2);
      return (width: width, height: height, at: Offset(x, top));
    }
    return (
      width: math.min(360.0, math.max(1.0, handler.pageWidth - 48)),
      height: isReport ? 224.0 : 160.0,
      at: null,
    );
  }

  Future<void> _addReportsCard(
    BuildContext dialogContext,
    PaperHandler handler,
    AttachmentHandler attachments,
  ) async {
    final note = _note;
    final installed = _installed;
    final source = _reportsSource;
    final session = installed?.activeSession;
    if (note == null ||
        installed == null ||
        source == null ||
        session == null) {
      return;
    }
    final generation = _openGeneration;
    bool current() => _reportsOwnerIsCurrent(
      generation: generation,
      handler: handler,
      note: note,
      installed: installed,
      session: session,
    );
    if (!current()) return;
    try {
      final language = AppScope.of(dialogContext).preferences.locale;
      final reference = await showReportsDiscoveryScreen(
        dialogContext,
        source: source,
        language: language,
        isOwnerScopeCurrent: current,
        ownerScopeRevision: _reportsOwnerScopeRevision,
        expectedOwnerScopeRevision: generation,
      );
      if (!current() || reference == null) return;

      final frame = _structuredCardFrame(handler, isReport: true);
      final item = <String, Object?>{
        'id': _newCardId(),
        'kind': 'reports_embed',
        'width': frame.width,
        'height': frame.height,
        ...reference.toDocumentFields(),
      };
      if (!attachments.addStructuredCard(item, at: frame.at)) {
        if (mounted) {
          showAppToast(
            context,
            context.tr('reportsSearchError'),
            tone: AppToastTone.danger,
          );
        }
        return;
      }
      await handler.autosave.flush();
    } on Object {
      if (mounted && current()) {
        showAppToast(
          context,
          context.tr('reportsSearchError'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<void> _addTaskCard(
    BuildContext dialogContext,
    PaperHandler handler,
    AttachmentHandler attachments,
  ) async {
    final note = _note;
    final installed = _installed;
    final session = installed?.activeSession;
    if (note == null || installed == null || session == null) return;

    final generation = _openGeneration;
    bool current() => _reportsOwnerIsCurrent(
      generation: generation,
      handler: handler,
      note: note,
      installed: installed,
      session: session,
    );

    if (!current()) return;
    final service = TaskCardService(
      ApiAdapter(client: SessionClient(installed, installed.client)),
    );
    try {
      final firstPage = await service.listOwnTaskPage();
      if (!current() || !dialogContext.mounted) return;
      final task = await showTaskCardPicker(
        dialogContext,
        tasks: firstPage.items,
        nextCursor: firstPage.nextCursor,
        createTask:
            ({required title, description, dueDate, required completed}) async {
              if (!current()) throw StateError('The active note changed.');
              final created = await service.createTask(
                title: title,
                description: description,
                dueDate: dueDate,
                completed: completed,
                isInstant: false,
              );
              if (!current()) throw StateError('The active note changed.');
              return created;
            },
        loadTaskPage: ({String? cursor}) async {
          if (!current()) throw StateError('The active note changed.');
          final refreshed = await service.listOwnTaskPage(cursor: cursor);
          if (!current()) throw StateError('The active note changed.');
          return refreshed;
        },
        isOwnerScopeCurrent: current,
        ownerScopeRevision: _reportsOwnerScopeRevision,
        expectedOwnerScopeRevision: generation,
      );
      if (!current() || task == null) return;

      final frame = _structuredCardFrame(handler, isReport: false);
      final item = <String, Object?>{
        'id': _newCardId(),
        'kind': 'task_card',
        'width': frame.width,
        'height': frame.height,
        'task_id': task.taskId,
      };
      if (!attachments.addStructuredCard(item, at: frame.at)) {
        if (mounted && current()) {
          showAppToast(
            context,
            context.tr('taskUnavailable'),
            tone: AppToastTone.warning,
          );
        }
      }
    } on Object {
      if (mounted && current()) {
        showAppToast(
          context,
          context.tr('taskUnavailable'),
          tone: AppToastTone.warning,
        );
      }
    }
  }

  Future<void> _createReportsChart(
    BuildContext dialogContext,
    PaperHandler handler,
    AttachmentHandler attachments,
  ) async {
    final note = _note;
    final installed = _installed;
    final source = _reportsSource;
    final session = installed?.activeSession;
    final serverNoteId = note?.serverNoteId;
    if (note == null ||
        installed == null ||
        source == null ||
        session == null ||
        serverNoteId == null) {
      if (mounted) {
        showAppToast(
          context,
          context.tr('reportsCreateRequiresSavedNote'),
          tone: AppToastTone.warning,
        );
      }
      return;
    }
    final generation = _openGeneration;
    bool current() => _reportsOwnerIsCurrent(
      generation: generation,
      handler: handler,
      note: note,
      installed: installed,
      session: session,
    );
    if (!current()) return;
    try {
      final language = AppScope.of(dialogContext).preferences.locale;
      final noteReports = NoteReportsService(
        api: ApiAdapter(client: SessionClient(installed, installed.client)),
        session: session,
      );
      final destination = await noteReports.destination();
      if (!current() || !dialogContext.mounted) return;
      final project = destination.canChooseProject
          ? await showReportsProjectPicker(
              dialogContext,
              source: source,
              language: language,
              isOwnerScopeCurrent: current,
              ownerScopeRevision: _reportsOwnerScopeRevision,
              expectedOwnerScopeRevision: generation,
            )
          : ReportsProjectChoice(
              slug: destination.project,
              name: destination.name,
              reportCount: 0,
            );
      if (!current() || project == null || !dialogContext.mounted) return;
      final templates = await source.templatesForProject(
        project.slug,
        language: language,
      );
      if (!current()) return;
      final tables = await _reportsChartTables(handler);
      if (!current() || !dialogContext.mounted) return;

      Future<ReportsEmbedReference> create({
        required Map<String, Object?> item,
        required String operationKey,
      }) async {
        if (!current()) throw StateError('The active note changed.');
        final service = NoteReportsService(
          api: ApiAdapter(client: SessionClient(installed, installed.client)),
          session: session,
        );
        return service.createChart(
          serverNoteId: serverNoteId,
          project: project.slug,
          operationKey: operationKey,
          item: item,
        );
      }

      final reference = await showReportsCreateDialog(
        dialogContext,
        projectName: destination.canChooseProject ? project.name : '',
        templates: templates,
        tables: tables,
        create: create,
        preview: (reference) async {
          if (!current()) throw StateError('The active note changed.');
          final item =
              DocumentItem.fromJson({
                    'id': 'chart-preview',
                    'kind': 'reports_embed',
                    'x': 0,
                    'y': 0,
                    'width': 480,
                    'height': 320,
                    ...reference.toDocumentFields(),
                  }, family: DocumentFamily.original)
                  as ReportsEmbed;
          return source.loadEmbed(
            item,
            trustedAccountId: note.accountId ?? installed.localOwnerId!,
            language: language,
          );
        },
        isOwnerScopeCurrent: current,
        ownerScopeRevision: _reportsOwnerScopeRevision,
        expectedOwnerScopeRevision: generation,
      );
      if (!current() || reference == null) return;
      final frame = _structuredCardFrame(handler, isReport: true);
      final item = <String, Object?>{
        'id': _newCardId(),
        'kind': 'reports_embed',
        'width': frame.width,
        'height': frame.height,
        ...reference.toDocumentFields(),
      };
      if (!attachments.addStructuredCard(item, at: frame.at)) {
        throw StateError(
          'The report was created but the note card could not be placed.',
        );
      }
      await handler.autosave.flush();
    } on Object {
      if (mounted && current()) {
        showAppToast(
          context,
          context.tr('reportsCreateFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<List<ReportsChartSourceTable>> _reportsChartTables(
    PaperHandler handler,
  ) async {
    final document = handler.document;
    if (document is! PaperDocument) return const [];
    final tables = <ReportsChartSourceTable>[];
    final tableLabel = context.tr('tableEditor');
    final seen = <String>{};
    for (final item in document.itemsJson) {
      final kind = item['kind'];
      final standalone = ChartTableDraft.standaloneSource(
        document,
        item,
        tableLabel,
      );
      if (standalone != null) {
        tables.add(standalone);
        continue;
      }
      if (kind != 'csv_table' && kind != 'file_card') continue;
      final fileId = item['file_id'];
      if (fileId is! String || !seen.add(fileId)) continue;
      final file = await handler.autosave.files.attachment(fileId);
      if (file == null) {
        if (kind == 'csv_table') {
          throw const FormatException('The selected table file is missing.');
        }
        continue;
      }
      if (kind == 'file_card' && !file.name.toLowerCase().endsWith('.xlsx')) {
        continue;
      }
      final bytes = await handler.autosave.files.readAttachment(fileId);
      if (bytes == null) {
        throw const FormatException('The selected table file cannot be read.');
      }
      if (kind == 'csv_table') {
        tables.add(
          ReportsChartSourceTable.parse(
            fileId: fileId,
            name: file.name,
            bytes: bytes,
          ),
        );
      } else {
        tables.addAll(
          ReportsXlsxData.parse(fileId: fileId, name: file.name, bytes: bytes),
        );
      }
    }
    return List.unmodifiable(tables);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final pending = _pendingQuizReturn;
    if (pending == null) return;
    _pendingQuizReturn = null;
    unawaited(_checkPreparedQuizReturn(pending));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final installed = AppScope.of(context).installed;
    if (_hasOpened && identical(installed, _installed)) return;
    _hasOpened = true;
    _installed?.removeListener(_accountChanged);
    _installed = installed;
    _installed?.addListener(_accountChanged);
    _open();
  }

  void _accountChanged() => _open();

  Future<void> _openStudySource(String sourceNoteId) async {
    final handler = _handler;
    final note = _note;
    final generation = _openGeneration;
    if (handler == null ||
        note == null ||
        note.studySource?.noteId != sourceNoteId) {
      return;
    }
    try {
      await handler.autosave.flush();
    } on Object {
      // The save indicator remains the retry surface for the open note.
    }
    if (!mounted ||
        generation != _openGeneration ||
        widget.noteId != note.id ||
        !identical(handler, _handler) ||
        !identical(note, _note) ||
        note.studySource?.noteId != sourceNoteId) {
      return;
    }
    if (handler.saveState.value != SaveState.saved) {
      showAppToast(context, context.tr('saveFailed'));
      return;
    }
    context.go('/v1/notes/${Uri.encodeComponent(sourceNoteId)}?view=typed');
  }

  Future<void> _open() async {
    final generation = ++_openGeneration;
    _reportsOwnerScopeRevision.value = generation;
    _pendingQuizReturn = null;
    final reportsSource = _reportsSource;
    final clearReportsSource =
        reportsSource != null &&
        (!identical(_reportsSourceInstalled, _installed) ||
            !identical(_reportsSourceSession, _installed?.activeSession));
    final reportsSourceToClear = clearReportsSource ? reportsSource : null;
    if (clearReportsSource) {
      _reportsSource = null;
      _reportsSourceInstalled = null;
      _reportsSourceSession = null;
      _reportsSourceAccountId = null;
    }
    final activeExport = _activeExport;
    activeExport?.invalidate();
    _activeExport = null;
    if (activeExport != null && mounted) {
      final navigator = Navigator.of(context, rootNavigator: true);
      if (navigator.canPop()) navigator.pop();
    }
    final prior = _handler;
    _detachAutosaveListener();
    _handler = null;
    _note = null;
    _missing = false;
    if (mounted) setState(() {});
    if (reportsSourceToClear != null) {
      await reportsSourceToClear.clearRestrictedCache();
    }
    if (prior != null) {
      await prior.autosave.flush();
      prior.autosave.dispose();
      prior.dispose();
    }
    if (!mounted || generation != _openGeneration) return;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final accountId = scope.installed?.localOwnerId;
    // Held before the load, so a cloud pull cannot replace the note under
    // this editor (#85).
    if (_heldIn == null && workspace != null) {
      workspace.hold(widget.noteId);
      _heldIn = workspace;
    }
    final note = await workspace?.loadNoteForAccount(widget.noteId, accountId);
    if (!mounted || generation != _openGeneration) return;
    if (workspace == null || note == null) {
      setState(() => _missing = true);
      return;
    }
    final representations = await workspace.representations(note, accountId);
    if (!mounted || generation != _openGeneration) return;
    setState(() {
      _note = note;
      _originalRepresentation = representations.original;
      _typedRepresentation = representations.typed;
      final opened = PaperHandler.open(note, NoteAutosave(workspace.store));
      _handler = opened;
      _attachAutosaveListener(opened, generation);
      if (!_titleFocus.hasFocus) {
        _titleController.text = note.title ?? '';
      }
    });
  }

  void _attachAutosaveListener(PaperHandler handler, int generation) {
    _detachAutosaveListener();
    _observedAutosaveHandler = handler;
    _lastAutosaveState = handler.autosave.state.value;
    handler.autosave.state.addListener(_onAutosaveStateChanged);
  }

  void _detachAutosaveListener() {
    _observedAutosaveHandler?.autosave.state.removeListener(
      _onAutosaveStateChanged,
    );
    _observedAutosaveHandler = null;
    _lastAutosaveState = null;
  }

  void _onAutosaveStateChanged() {
    final handler = _observedAutosaveHandler;
    if (handler == null) return;
    final state = handler.autosave.state.value;
    final justSaved =
        state == SaveState.saved && _lastAutosaveState == SaveState.saving;
    _lastAutosaveState = state;
    if (justSaved) unawaited(_refreshNoteSyncState());
  }

  Future<void> _refreshNoteSyncState() async {
    final generation = _openGeneration;
    final workspace = mounted ? AppScope.of(context).workspace : null;
    if (workspace == null) return;
    final accountId = _installed?.localOwnerId;
    final latest = await workspace.loadNoteForAccount(widget.noteId, accountId);
    if (!mounted || generation != _openGeneration || latest == null) return;
    setState(() => _note = latest);
  }

  String _syncStatusKey(LocalNote note) => switch (note.syncState) {
    LocalSyncState.local => 'stateLocal',
    LocalSyncState.changed => 'stateChanged',
    LocalSyncState.synced => 'stateSynced',
  };

  Future<void> _syncNote() async {
    if (_syncing) return;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final handler = _handler;
    final note = _note;
    final installed = _installed;
    if (workspace == null || handler == null || note == null) return;
    if (installed == null ||
        !installed.signedIn ||
        installed.userUuidId.isEmpty) {
      context.go('/v1/sign-in');
      return;
    }
    final generation = _openGeneration;
    final accountId = installed.userUuidId;
    final localOwnerId = installed.localOwnerId;
    setState(() => _syncing = true);
    try {
      await handler.autosave.flush();
      if (!mounted || generation != _openGeneration) return;
      final latest = await workspace.loadNoteForAccount(
        widget.noteId,
        localOwnerId,
      );
      final target = latest == null
          ? null
          : await workspace.syncTarget(latest, localOwnerId);
      if (!mounted ||
          generation != _openGeneration ||
          !installed.signedIn ||
          installed.userUuidId != accountId) {
        return;
      }
      final result = await NoteSyncService(
        store: workspace.store,
        api: ApiAdapter(client: SessionClient(installed, installed.client)),
      ).syncNote(target ?? latest ?? note, accountId: accountId);
      final refreshed = await workspace.loadNoteForAccount(
        widget.noteId,
        accountId,
      );
      final representations = refreshed == null
          ? null
          : await workspace.representations(refreshed, accountId);
      if (!mounted || generation != _openGeneration) return;
      setState(() {
        if (refreshed != null) {
          _note = refreshed;
          _originalRepresentation = representations?.original;
          _typedRepresentation = representations?.typed;
        }
      });
      showAppToast(
        context,
        result.isConflict
            ? context.tr('syncConflictSaved')
            : context.tr('stateSynced'),
        tone: result.isConflict ? AppToastTone.warning : AppToastTone.neutral,
      );
    } catch (error) {
      if (!mounted || generation != _openGeneration) return;
      final failure = describeCloudFailure(error);
      final message = context.tr(failure.key);
      showAppToast(
        context,
        failure.detail == null ? message : '$message: ${failure.detail}',
        tone: AppToastTone.danger,
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _prepareQuiz() async {
    if (_preparingQuiz) return;
    setState(() => _preparingQuiz = true);
    try {
      await _runPrepareQuiz();
    } finally {
      if (mounted) setState(() => _preparingQuiz = false);
    }
  }

  Future<void> _runPrepareQuiz() async {
    final scope = AppScope.of(context);
    final requiresSyncMessage = context.tr('quizRequiresSync');
    final noEligibleSourceMessage = context.tr('quizNoEligibleSource');
    final sourceLimitMessage = context.tr('quizSourceLimit');
    final prepareFailedMessage = context.tr('quizPrepareFailed');
    final openFailedMessage = context.tr('quizOpenFailed');
    final studyUnavailableMessage = context.tr('quizStudyUnavailable');
    final prepareFailedDialogMessage = context.tr('quizPrepareFailed');
    final handler = _handler;
    final note = _note;
    final generation = _openGeneration;
    final installed = _installed;
    final session = installed?.activeSession;
    final workspace = scope.workspace;
    bool isCurrent() =>
        installed != null &&
        session != null &&
        _isCurrentPrepare(generation, installed, session);
    if (handler == null ||
        note == null ||
        workspace == null ||
        installed == null ||
        session == null ||
        !installed.signedIn ||
        session.verifiedUserUuidId == null ||
        note.accountId != session.verifiedUserUuidId ||
        note.serverNoteId == null ||
        note.serverRevision == null ||
        note.syncState != LocalSyncState.synced) {
      _showMessage(requiresSyncMessage);
      return;
    }

    final latest = await workspace.store.load(note.id);
    if (!isCurrent()) return;
    if (latest == null ||
        latest.syncState != LocalSyncState.synced ||
        latest.accountId != session.verifiedUserUuidId ||
        latest.serverNoteId == null ||
        latest.serverRevision == null) {
      _showMessage(requiresSyncMessage);
      return;
    }
    final service = PreparedCertificationService(
      api: scope.service.api,
      session: session,
    );
    PreparedCertificationNoteSourceCatalog catalog;
    try {
      catalog = await service.readNoteSourceCatalog(latest.serverNoteId!);
    } on ApiError catch (error) {
      if (!isCurrent()) return;
      final staleStudyId = latest.preparedStudyId;
      if (staleStudyId != null &&
          (error.status == 401 || error.status == 403 || error.status == 404)) {
        await workspace.store.clearPreparedStudyReference(
          latest.id,
          accountId: session.verifiedUserUuidId!,
          serverNoteId: latest.serverNoteId!,
          studyId: staleStudyId,
        );
      }
      if (isCurrent()) {
        _showMessage(
          error.status == 401 || error.status == 403 || error.status == 404
              ? studyUnavailableMessage
              : prepareFailedDialogMessage,
        );
      }
      return;
    }
    if (!isCurrent()) return;
    if (catalog.revision != latest.serverRevision) {
      _showMessage(requiresSyncMessage);
      return;
    }
    final studyId = latest.preparedStudyId;
    if (studyId != null) {
      try {
        final saved = await service.read(studyId);
        if (!isCurrent()) return;
        if (saved.config == null) {
          _showMessage(prepareFailedDialogMessage);
          return;
        }
        await _continueInBrowser(
          saved.id,
          session,
          installed: installed,
          note: latest,
          generation: generation,
          isCurrent: isCurrent,
        );
      } on ApiError catch (error) {
        if (!isCurrent()) return;
        if (error.status == 401 || error.status == 403 || error.status == 404) {
          await workspace.store.clearPreparedStudyReference(
            latest.id,
            accountId: session.verifiedUserUuidId!,
            serverNoteId: latest.serverNoteId!,
            studyId: studyId,
          );
          if (isCurrent()) _showMessage(studyUnavailableMessage);
        } else if (mounted) {
          _showMessage(prepareFailedDialogMessage);
        }
      } on Object {
        if (isCurrent()) _showMessage(prepareFailedDialogMessage);
      }
      return;
    }
    final options = await _quizSources(catalog, workspace.store);
    if (!isCurrent()) return;
    if (options.isEmpty) {
      _showMessage(noEligibleSourceMessage);
      return;
    }
    final choice = await _chooseQuizSources(
      latest,
      catalog.title,
      sourceLimitMessage,
      options,
    );
    if (!isCurrent() || choice == null) return;

    var prepared = false;
    try {
      await handler.autosave.flush();
      if (!isCurrent()) return;
      final current = await workspace.store.load(latest.id);
      if (!isCurrent()) return;
      if (current == null ||
          current.syncState != LocalSyncState.synced ||
          current.accountId != session.verifiedUserUuidId ||
          current.serverRevision != latest.serverRevision ||
          current.serverNoteId != latest.serverNoteId) {
        _showMessage(requiresSyncMessage);
        return;
      }
      final selectedSources = <PreparedCertificationSource>[];
      for (final option in choice.sources) {
        final attachment = option.attachment;
        if (option.source != null) {
          selectedSources.add(option.source!);
          continue;
        }
        final bytes = attachment == null
            ? null
            : await workspace.store.readAttachment(attachment.id);
        if (!isCurrent()) return;
        final fileId = await service.prepareAttachmentSource(
          fileId: option.fileId!,
          attachment: attachment,
          bytes: bytes,
          isCurrent: isCurrent,
        );
        if (!isCurrent()) return;
        selectedSources.add(
          PreparedCertificationSource(kind: 'file', fileId: fileId),
        );
      }
      if (!isCurrent()) return;
      final study = await service.create(
        noteId: current.serverNoteId!,
        title: choice.title,
        expectedRevision: catalog.revision,
        sources: selectedSources,
        config: choice.config,
      );
      if (!isCurrent()) return;
      await workspace.store.savePreparedStudyReference(
        current.id,
        accountId: session.verifiedUserUuidId!,
        serverNoteId: current.serverNoteId!,
        serverRevision: catalog.revision,
        studyId: study.id,
      );
      if (!isCurrent()) return;
      prepared = true;
      final withStudy = await workspace.store.load(current.id);
      if (!isCurrent()) return;
      if (mounted && withStudy != null) setState(() => _note = withStudy);
      final saved = await service.read(study.id);
      if (!isCurrent()) return;
      if (saved.config?.language != choice.config.language ||
          saved.config?.count != choice.config.count) {
        throw const PreparedCertificationPersistenceException();
      }
      final returnNote = withStudy ?? await workspace.store.load(current.id);
      if (!isCurrent() || returnNote == null) return;
      await _continueInBrowser(
        saved.id,
        session,
        installed: installed,
        note: returnNote,
        generation: generation,
        isCurrent: isCurrent,
      );
    } on Object {
      if (isCurrent()) {
        _showMessage(prepared ? openFailedMessage : prepareFailedMessage);
      }
    }
  }

  bool _isCurrentPrepare(
    int generation,
    InstalledAccount installed,
    NativeSession session,
  ) {
    final active = installed.activeSession;
    return mounted &&
        generation == _openGeneration &&
        identical(_installed, installed) &&
        installed.signedIn &&
        active != null &&
        active.sessionId == session.sessionId &&
        active.csrfToken == session.csrfToken &&
        active.verifiedUserUuidId == session.verifiedUserUuidId;
  }

  Future<void> _continueInBrowser(
    String studyId,
    NativeSession session, {
    required InstalledAccount installed,
    required LocalNote note,
    required int generation,
    required bool Function() isCurrent,
  }) async {
    String? handoffId;
    try {
      if (!isCurrent()) return;
      final handoff = await CertificationsBrowserHandoffService().create(
        session: session,
        studyId: studyId,
      );
      handoffId = handoff.handoffId;
      if (!isCurrent()) {
        await _cancelHandoff(session, handoffId);
        return;
      }
      final opened = await launchUrl(
        handoff.launchUri,
        mode: LaunchMode.externalApplication,
      );
      if (!opened) throw StateError('browser launch was not accepted');
      if (isCurrent()) {
        _pendingQuizReturn = _PreparedQuizReturn(
          serial: ++_returnCheckSerial,
          studyId: studyId,
          installed: installed,
          session: session,
          noteId: note.id,
          ownerId: session.verifiedUserUuidId!,
          serverNoteId: note.serverNoteId!,
          serverRevision: note.serverRevision!,
          localRevision: note.revision,
          generation: generation,
        );
      }
    } on Object {
      if (handoffId != null) {
        await _cancelHandoff(session, handoffId);
      }
      rethrow;
    }
  }

  Future<void> _cancelHandoff(NativeSession session, String handoffId) async {
    try {
      await CertificationsBrowserHandoffService().cancel(
        session: session,
        handoffId: handoffId,
      );
    } on Object {
      // The continuation expires server-side if cancellation also fails.
    }
  }

  bool _isCurrentQuizReturn(_PreparedQuizReturn pending) {
    final active = pending.installed.activeSession;
    return mounted &&
        pending.serial == _returnCheckSerial &&
        pending.generation == _openGeneration &&
        identical(_installed, pending.installed) &&
        pending.installed.signedIn &&
        pending.installed.localOwnerId == pending.ownerId &&
        active != null &&
        active.sessionId == pending.session.sessionId &&
        active.csrfToken == pending.session.csrfToken &&
        active.verifiedUserUuidId == pending.ownerId &&
        widget.noteId == pending.noteId &&
        _note?.id == pending.noteId &&
        _handler != null;
  }

  bool _matchesQuizReturnNote(LocalNote? note, _PreparedQuizReturn pending) =>
      note != null &&
      note.id == pending.noteId &&
      note.revision == pending.localRevision &&
      note.accountId == pending.ownerId &&
      note.serverNoteId == pending.serverNoteId &&
      note.serverRevision == pending.serverRevision &&
      note.preparedStudyId == pending.studyId;

  Future<void> _checkPreparedQuizReturn(_PreparedQuizReturn pending) async {
    final handler = _handler;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final api = scope.service.api;
    if (!_isCurrentQuizReturn(pending) ||
        handler == null ||
        workspace == null) {
      return;
    }
    try {
      await handler.autosave.flush();
      if (!_isCurrentQuizReturn(pending)) return;
      final before = await workspace.store.load(pending.noteId);
      if (!_isCurrentQuizReturn(pending) ||
          !_matchesQuizReturnNote(before, pending)) {
        return;
      }
      final study = await PreparedCertificationService(
        api: api,
        session: pending.session,
      ).read(pending.studyId);
      final quizId = study.quizId;
      if (!_isCurrentQuizReturn(pending) || quizId == null) return;

      await handler.autosave.flush();
      if (!_isCurrentQuizReturn(pending)) return;
      final current = await workspace.store.load(pending.noteId);
      if (!_isCurrentQuizReturn(pending) ||
          !_matchesQuizReturnNote(current, pending)) {
        return;
      }
      final document = handler.document;
      if (document is! PaperDocument) return;
      final existing = document.itemsJson.cast<Map<String, Object?>>().where(
        (item) =>
            item['kind'] == 'quiz_card' &&
            (item['study_id'] == pending.studyId || item['quiz_id'] == quizId),
      );
      final Map<String, Object?> operation;
      final match = existing.firstOrNull;
      if (match != null) {
        if (match['study_id'] == pending.studyId &&
            match['quiz_id'] == quizId) {
          return;
        }
        operation = {
          'op': 'update',
          'id': match['id'],
          'changes': {'study_id': pending.studyId, 'quiz_id': quizId},
        };
      } else {
        final width = math.max(
          EditorGrid.cell,
          math.min(320, EditorGrid.floor(handler.pageWidth)),
        );
        final x = EditorGrid.floor((handler.pageWidth - width) / 2);
        final y = EditorGrid.ceil(
          handler.page.contentBottom(document) + EditorGrid.cell,
        );
        operation = {
          'op': 'add',
          'item': {
            'id':
                'quiz-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
            'kind': 'quiz_card',
            'x': x,
            'y': y,
            'width': width,
            'height': 120,
            'study_id': pending.studyId,
            'quiz_id': quizId,
          },
        };
      }
      final decision = handler.apply(
        HistoryCommand(CommandKind.card),
        (rules, document) => rules.check(document, operation),
      );
      if (!decision.accepted) return;
      await handler.autosave.flush();
    } on Object {
      // A failed status read leaves the local note unchanged; Continue can
      // perform another one-shot check on the next browser return.
    }
  }

  Future<QuizSummary?> _loadQuizCard(String quizId) async {
    final note = _note;
    final installed = _installed;
    final session = installed?.activeSession;
    if (!mounted ||
        note == null ||
        installed == null ||
        !_ownerMatchesInstalled(note, installed, session)) {
      return null;
    }
    return QuizCardService(
      ApiAdapter(client: SessionClient(installed, installed.client)),
    ).readOwnerSummary(quizId);
  }

  bool _hasTrustedOwnerSession() {
    final installed = _installed;
    return mounted &&
        _ownerMatchesInstalled(_note, installed, installed?.activeSession);
  }

  Future<void> _openTranscriptionReview() async {
    final access =
        widget.transcriptionReviewForTesting ??
        AppScope.of(context).transcriptionAccess;
    final handler = _handler;
    final noteBefore = _note;
    final installed = _installed;
    final session = installed?.activeSession;
    final workspace = AppScope.of(context).workspace;
    final generation = _openGeneration;
    if (access == null ||
        handler == null ||
        noteBefore == null ||
        workspace == null ||
        installed == null ||
        session == null ||
        !_hasTrustedOwnerSession() ||
        noteBefore.document.schema.family != DocumentFamily.original) {
      return;
    }
    bool isCurrent() =>
        mounted &&
        generation == _openGeneration &&
        identical(handler, _handler) &&
        identical(noteBefore, _note) &&
        identical(installed, _installed) &&
        identical(session, installed.activeSession) &&
        identical(workspace, AppScope.of(context).workspace) &&
        _ownerMatchesInstalled(noteBefore, installed, session);

    if (!isCurrent()) return;
    if (handler.autosave.state.value == SaveState.failed) {
      await handler.autosave.retry();
    } else {
      await handler.autosave.flush();
    }
    if (!isCurrent() || handler.autosave.state.value != SaveState.saved) {
      if (mounted && handler.autosave.state.value == SaveState.failed) {
        showAppToast(context, context.tr('saveFailed'));
      }
      return;
    }
    final currentNote = await workspace.loadNoteForAccount(
      noteBefore.id,
      installed.localOwnerId,
    );
    if (!mounted ||
        !isCurrent() ||
        currentNote == null ||
        !_ownerMatchesInstalled(currentNote, installed, session)) {
      return;
    }
    final accepted = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (context) => TranscriptionReviewPage(
          note: currentNote,
          access: access,
          store: workspace.store,
          ownerAccountId: currentNote.accountId ?? installed.localOwnerId!,
          initialSelectedItemIds: handler.selection.value.ids,
          isOwnerScopeCurrent: isCurrent,
        ),
      ),
    );
    if (accepted == true && mounted && isCurrent()) {
      final representations = await workspace.representations(
        currentNote,
        installed.localOwnerId,
      );
      if (!mounted || !isCurrent()) return;
      if (representations.typed case final typed?) {
        context.go('/v1/write/${Uri.encodeComponent(typed.id)}');
      } else {
        showAppToast(context, context.tr('transcriptionTypedSaved'));
      }
    }
  }

  Future<void> _switchRepresentation(LocalNote target) async {
    final handler = _handler;
    final generation = _openGeneration;
    if (handler == null || _pageLocked) return;
    await handler.autosave.flush();
    if (!mounted || generation != _openGeneration) return;
    if (handler.saveState.value != SaveState.saved) {
      showAppToast(context, context.tr('saveFailed'));
      return;
    }
    context.go('/v1/write/${Uri.encodeComponent(target.id)}');
  }

  Future<void> _openContentJobs() async {
    final access =
        widget.contentJobsForTesting ?? AppScope.of(context).contentJobsAccess;
    final handler = _handler;
    final note = _note;
    final installed = _installed;
    final session = installed?.activeSession;
    final workspace = AppScope.of(context).workspace;
    final generation = _openGeneration;
    if (access == null ||
        !access.service.enabled ||
        handler == null ||
        note == null ||
        workspace == null ||
        installed == null ||
        session == null ||
        !_hasTrustedOwnerSession()) {
      return;
    }
    bool isCurrent() =>
        mounted &&
        generation == _openGeneration &&
        identical(handler, _handler) &&
        identical(note, _note) &&
        identical(installed, _installed) &&
        identical(session, installed.activeSession) &&
        identical(workspace, AppScope.of(context).workspace) &&
        _ownerMatchesInstalled(note, installed, session);

    if (!isCurrent()) return;
    await handler.autosave.flush();
    if (!isCurrent() || handler.saveState.value != SaveState.saved) return;
    final snapshot = await workspace.loadNoteForAccount(
      note.id,
      installed.localOwnerId,
    );
    if (!isCurrent() || snapshot == null) return;
    final resources = <ContentJobSelectedFile>[];
    for (final id in referencedFiles(snapshot.document)) {
      final file = await workspace.store.attachment(id);
      if (!isCurrent()) return;
      if (file == null) continue;
      resources.add(
        ContentJobSelectedFile(
          filename: file.name,
          contentType: file.type,
          size: file.size,
          readBytes: () async {
            if (!isCurrent()) throw StateError('Note owner changed');
            final bytes = await workspace.store.readAttachment(id);
            if (!isCurrent() || bytes == null) {
              throw StateError('Note resource unavailable');
            }
            return bytes;
          },
        ),
      );
    }
    if (!mounted || !isCurrent()) return;
    final snapshotUnavailable = context.tr('noteQuestionSnapshotUnavailable');
    Future<ContentJobSelectedFile> prepareSnapshot() =>
        access.service.prepareNoteSnapshot(
          noteId: snapshot.id,
          revision: snapshot.revision,
          buildPdf: () async {
            if (!isCurrent()) throw StateError('Note owner changed');
            final reports = _reportsSourceFor(snapshot, installed);
            final language = AppScope.of(context).preferences.locale;
            final sessionApi = ApiAdapter(
              client: SessionClient(installed, installed.client),
            );
            final tasks = TaskCardService(sessionApi);
            final quizzes = QuizCardService(sessionApi);
            final export = ExportHandler(
              note: snapshot,
              store: workspace.store,
              renderPreview: false,
              loadTaskSummary: (taskId) async {
                if (!isCurrent()) return null;
                final card = 'question-$taskId';
                tasks.attachCard(card, taskId, isInstant: false);
                await tasks.refreshTask(taskId);
                return isCurrent() ? tasks.card(card)?.cached : null;
              },
              loadQuizSummary: (quizId) async {
                if (!isCurrent()) return null;
                final summary = await quizzes.readOwnerSummary(quizId);
                return isCurrent() ? summary : null;
              },
              loadReportsEmbed: reports == null
                  ? null
                  : (item) => reports.loadDocument(
                      item,
                      trustedAccountId:
                          snapshot.accountId ?? installed.localOwnerId,
                      language: language,
                    ),
              renderReportsChart:
                  (
                    data, {
                    required partial,
                    required snapshot,
                    required size,
                  }) => captureReportsPdfChart(
                    context,
                    data,
                    size: size,
                    snapshot: snapshot,
                    language: language,
                  ),
            );
            try {
              export.mode = snapshot.schema.family == DocumentFamily.typed
                  ? PdfExportMode.typed
                  : PdfExportMode.original;
              await export.build();
              if (!isCurrent() ||
                  export.stage != ExportStage.ready ||
                  export.output?.pdfs.length != 1) {
                throw StateError(snapshotUnavailable);
              }
              return export.output!.pdfs.single.bytes;
            } finally {
              export.dispose();
            }
          },
        );
    if (!mounted || !isCurrent()) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ContentJobReviewPage(
          noteId: note.id,
          service: access.service,
          noteContext: {
            'title': snapshot.title ?? context.tr('untitledNote'),
            'representation': snapshot.schema.family == DocumentFamily.typed
                ? 'Typed'
                : 'Original',
            'local_revision': snapshot.revision,
            'note_id': snapshot.id,
          },
          prepareNoteSnapshot: prepareSnapshot,
          noteResources: resources,
          allowInsertion: snapshot.schema.family == DocumentFamily.original,
          isOwnerScopeCurrent: isCurrent,
          ownerScopeRevision: _reportsOwnerScopeRevision,
          expectedOwnerScopeRevision: generation,
          insertText: (jobId, text) async {
            if (!isCurrent()) return false;
            if (handler.autosave.state.value == SaveState.failed) {
              await handler.autosave.retry();
              if (!isCurrent() ||
                  handler.autosave.state.value != SaveState.saved) {
                return false;
              }
            }
            if (!handler.insertContentJobText(jobId, text)) return false;
            await handler.autosave.flush();
            return isCurrent() &&
                handler.autosave.state.value == SaveState.saved;
          },
        ),
      ),
    );
  }

  ReportsEmbedSource? _reportsSourceFor(
    LocalNote note,
    InstalledAccount? installed,
  ) {
    final session = installed?.activeSession;
    if (installed == null ||
        !_ownerMatchesInstalled(note, installed, session)) {
      return null;
    }
    final accountId = note.accountId ?? installed.localOwnerId!;
    if (_reportsSource == null ||
        !identical(_reportsSourceInstalled, installed) ||
        !identical(_reportsSourceSession, session) ||
        _reportsSourceAccountId != accountId) {
      _reportsSource = ReportsEmbedSource(
        api: ReportsApiAdapter(
          headersProvider: ReportsApiAdapter.nativeSessionHeaders(
            installed.auth,
          ),
          client: installed.client,
        ),
        hasStoredViewerSession: () async {
          final stored = await installed.auth.storage.readSession();
          return stored?.verifiedUserUuidId == accountId;
        },
      );
      _reportsSourceInstalled = installed;
      _reportsSourceSession = session;
      _reportsSourceAccountId = accountId;
    }
    return _reportsSource;
  }

  Future<TaskSummary?> _loadTaskCard(String taskId) async {
    final note = _note;
    final installed = _installed;
    final session = installed?.activeSession;
    if (!mounted ||
        note == null ||
        installed == null ||
        !_ownerMatchesInstalled(note, installed, session)) {
      return null;
    }
    final service = TaskCardService(
      ApiAdapter(client: SessionClient(installed, installed.client)),
    );
    const cardId = 'note-live-task-card';
    service.attachCard(cardId, taskId, isInstant: false);
    await service.refreshTask(taskId);
    return service.card(cardId)?.cached;
  }

  /// Saves a task change from the dialog of its card (annotations#88),
  /// only for the owner of the note in the live session.
  Future<TaskSummary> _updateTaskCard(
    String taskId,
    Map<String, Object?> changes,
  ) async {
    final note = _note;
    final installed = _installed;
    final session = installed?.activeSession;
    if (!mounted ||
        note == null ||
        installed == null ||
        !_ownerMatchesInstalled(note, installed, session)) {
      throw StateError('The task belongs to another session.');
    }
    return TaskCardService(
      ApiAdapter(client: SessionClient(installed, installed.client)),
    ).updateTask(taskId, changes);
  }

  Future<List<_QuizSourceOption>> _quizSources(
    PreparedCertificationNoteSourceCatalog catalog,
    LocalNoteStore store,
  ) async {
    final options = <_QuizSourceOption>[];
    for (final source in catalog.noteSources) {
      final original = source.kind == 'note_original';
      options.add(
        _QuizSourceOption(
          id: source.kind,
          label: context.tr(original ? 'quizOriginal' : 'quizTyped'),
          source: source,
        ),
      );
    }
    var fileIndex = 0;
    final attachedFileLabel = context.tr('quizAttachedFile');
    for (final id in catalog.fileIds) {
      final attachment = await store.attachment(id);
      fileIndex++;
      options.add(
        _QuizSourceOption(
          id: 'file:$id',
          fileId: id,
          label: attachment?.name ?? '$attachedFileLabel $fileIndex',
          attachment: attachment,
        ),
      );
    }
    return options;
  }

  Future<
    ({
      String title,
      PreparedCertificationConfig config,
      List<_QuizSourceOption> sources,
    })?
  >
  _chooseQuizSources(
    LocalNote note,
    String? serverTitle,
    String sourceLimitMessage,
    List<_QuizSourceOption> options,
  ) {
    final selected = <String>{};
    final title = TextEditingController(
      text: serverTitle ?? note.title ?? 'Study',
    );
    var language = 'en';
    var count = 10;
    return showAppDialog<
          ({
            String title,
            PreparedCertificationConfig config,
            List<_QuizSourceOption> sources,
          })
        >(
          context,
          (dialogContext) => StatefulBuilder(
            builder: (context, setDialogState) => AppDialog(
              title: context.tr('prepareQuiz'),
              content: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .68,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(context.tr('quizSources')),
                      const SizedBox(height: 8),
                      Text(sourceLimitMessage),
                      const SizedBox(height: 8),
                      for (final option in options)
                        CheckboxListTile(
                          key: Key('quiz-source-${option.id}'),
                          value: selected.contains(option.id),
                          title: Text(option.label),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          onChanged: (value) => setDialogState(() {
                            if (value == true) {
                              selected.add(option.id);
                            } else {
                              selected.remove(option.id);
                            }
                          }),
                        ),
                      TextField(
                        key: const Key('quiz-study-title'),
                        controller: title,
                        decoration: InputDecoration(
                          labelText: context.tr('quizTitle'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        key: const Key('quiz-language'),
                        initialValue: language,
                        decoration: InputDecoration(
                          labelText: context.tr('quizLanguage'),
                        ),
                        items: const [
                          DropdownMenuItem(value: 'en', child: Text('English')),
                          DropdownMenuItem(
                            value: 'pt-BR',
                            child: Text('Português (Brasil)'),
                          ),
                          DropdownMenuItem(value: 'th', child: Text('ไทย')),
                        ],
                        onChanged: (value) =>
                            setDialogState(() => language = value ?? 'en'),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<int>(
                        key: const Key('quiz-count'),
                        initialValue: count,
                        decoration: InputDecoration(
                          labelText: context.tr('quizQuestionCount'),
                        ),
                        items: [
                          for (var value = 1; value <= 20; value++)
                            DropdownMenuItem(
                              value: value,
                              child: Text('$value'),
                            ),
                        ],
                        onChanged: (value) =>
                            setDialogState(() => count = value ?? 10),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                AppButton.subtle(
                  label: context.tr('cancel'),
                  onPressed: () => Navigator.pop(dialogContext),
                ),
                AppButton.primary(
                  label: context.tr('quizBrowserContinue'),
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(dialogContext, (
                          title: title.text.trim().isEmpty
                              ? 'Study'
                              : title.text.trim(),
                          config: PreparedCertificationConfig(
                            language: language,
                            count: count,
                          ),
                          sources: [
                            for (final option in options)
                              if (selected.contains(option.id)) option,
                          ],
                        )),
                ),
              ],
            ),
          ),
        )
        .whenComplete(title.dispose);
  }

  /// Quiz preparation messages: they explain why nothing opened.
  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(appToastSnackBar(message, tone: AppToastTone.warning));
  }

  Future<void> _openExportPdf(
    PaperHandler handler,
    LocalWorkspace workspace,
  ) async {
    final exportGeneration = _openGeneration;
    final exportHandler = handler;
    final exportNoteBeforeLoad = _note;
    final exportNoteId = widget.noteId;
    final exportWorkspace = workspace;
    final exportScope = AppScope.of(context);
    final exportInstalled = exportScope.installed;
    final exportSession = exportInstalled?.activeSession;
    bool exportEntryIsCurrent() {
      if (!mounted ||
          _openGeneration != exportGeneration ||
          !identical(_handler, exportHandler) ||
          _note?.id != exportNoteBeforeLoad?.id ||
          widget.noteId != exportNoteId ||
          !identical(_installed, exportInstalled)) {
        return false;
      }
      final currentScope = AppScope.of(context);
      return identical(currentScope.workspace, exportWorkspace) &&
          identical(currentScope.installed, exportInstalled) &&
          (exportInstalled == null ||
              identical(exportInstalled.activeSession, exportSession));
    }

    if (!exportEntryIsCurrent()) return;
    await handler.autosave.flush();
    if (!exportEntryIsCurrent()) return;
    final note = await workspace.store.load(exportNoteId);
    if (!exportEntryIsCurrent()) return;
    if (note == null ||
        note.id != exportNoteId ||
        note.accountId != exportNoteBeforeLoad?.accountId) {
      return;
    }
    if (!mounted) return;
    final scope = AppScope.of(context);
    final installed = exportInstalled;
    final reportsSource = _reportsSourceFor(note, installed);
    final taskCards =
        installed != null &&
            _ownerMatchesInstalled(note, installed, exportSession)
        ? TaskCardService(
            ApiAdapter(client: SessionClient(installed, installed.client)),
          )
        : null;
    final quizCards =
        installed != null &&
            _ownerMatchesInstalled(note, installed, exportSession)
        ? QuizCardService(
            ApiAdapter(client: SessionClient(installed, installed.client)),
          )
        : null;
    bool exportQuizScopeIsCurrent() =>
        mounted &&
        _openGeneration == exportGeneration &&
        identical(_installed, installed) &&
        _note?.id == note.id &&
        installed != null &&
        identical(installed.activeSession, exportSession) &&
        _ownerMatchesInstalled(_note, installed, exportSession);
    final language = scope.preferences.locale;
    final export = ExportHandler(
      note: note,
      store: workspace.store,
      untitledTitle: context.tr('untitledNote'),
      loadReportsEmbed: reportsSource == null
          ? null
          : (item) async {
              if (installed == null ||
                  !_ownerMatchesInstalled(note, installed, exportSession)) {
                return const ReportsEmbedData(
                  state: ReportsEmbedState.signInRequired,
                  reference: null,
                );
              }
              return reportsSource.loadDocument(
                item,
                trustedAccountId: note.accountId ?? installed.localOwnerId,
                language: language,
              );
            },
      renderReportsChart:
          (data, {required partial, required snapshot, required size}) =>
              captureReportsPdfChart(
                context,
                data,
                size: size,
                snapshot: snapshot,
                language: language,
              ),
      loadTaskSummary: taskCards == null
          ? null
          : (taskId) async {
              final cardId = 'pdf-export-$taskId';
              taskCards.attachCard(cardId, taskId, isInstant: false);
              await taskCards.refreshTask(taskId);
              return taskCards.card(cardId)?.cached;
            },
      loadQuizSummary: quizCards == null
          ? null
          : (quizId) async {
              if (!exportQuizScopeIsCurrent()) return null;
              final summary = await quizCards.readOwnerSummary(quizId);
              return exportQuizScopeIsCurrent() ? summary : null;
            },
    );
    if (!exportEntryIsCurrent() || !mounted) {
      export.dispose();
      return;
    }
    _activeExport?.invalidate();
    _activeExport = export;
    try {
      await showExportDialog(context, export);
    } finally {
      if (identical(_activeExport, export)) {
        _activeExport = null;
      }
      export.dispose();
    }
  }

  @override
  void dispose() {
    _openGeneration++;
    _pendingQuizReturn = null;
    _activeExport?.invalidate();
    _activeExport = null;
    WidgetsBinding.instance.removeObserver(this);
    _detachAutosaveListener();
    _reportsOwnerScopeRevision.dispose();
    _installed?.removeListener(_accountChanged);
    _titleController.dispose();
    _titleFocus.dispose();
    final handler = _handler;
    final heldIn = _heldIn;
    _heldIn = null;
    // Keep the last edit, then release the editor and the note.
    if (handler == null) {
      heldIn?.release(widget.noteId);
    } else {
      handler.autosave.flush().whenComplete(() {
        handler.autosave.dispose();
        heldIn?.release(widget.noteId);
      });
    }
    handler?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final handler = _handler;
    final note = _note;
    final transcriptionAccess =
        widget.transcriptionReviewForTesting ?? scope.transcriptionAccess;
    final transcriptionEntryVisible =
        workspace?.profile == PlatformProfile.fullWriter &&
        transcriptionAccess != null &&
        (FeatureSwitches.transcription || kDebugMode) &&
        note?.document.schema.family == DocumentFamily.original &&
        _hasTrustedOwnerSession();
    final contentJobsVisible =
        workspace != null &&
        (widget.contentJobsForTesting ?? scope.contentJobsAccess)
                ?.service
                .enabled ==
            true &&
        _hasTrustedOwnerSession();
    final reportsSource = note == null
        ? null
        : _reportsSourceFor(note, _installed);
    return PopScope(
      canPop: !_pageLocked,
      child: Focus(
        onKeyEvent: (_, event) {
          if (_pageLocked &&
              event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.goBack ||
                  (HardwareKeyboard.instance.isAltPressed &&
                      event.logicalKey == LogicalKeyboardKey.arrowLeft) ||
                  (HardwareKeyboard.instance.isMetaPressed &&
                      event.logicalKey == LogicalKeyboardKey.bracketLeft))) {
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Scaffold(
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!_focusMode)
                  ExcludeFocus(
                    excluding: _pageLocked,
                    child: IgnorePointer(
                      ignoring: _pageLocked,
                      child: Opacity(
                        opacity: _pageLocked ? 0.45 : 1,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final useCompactActions =
                                  constraints.maxWidth < 480;
                              final showInlineRepresentations =
                                  constraints.maxWidth >= 720;
                              final useWrappedActions =
                                  MediaQuery.textScalerOf(context).scale(14) >
                                  14.5;
                              final hasBothRepresentations =
                                  _originalRepresentation != null &&
                                  _typedRepresentation != null;

                              final overflowEntries = <AppMenuEntry>[
                                if (workspace != null && note != null)
                                  AppMenuEntry(
                                    key: const Key('editor-project'),
                                    label:
                                        workspace.catalog.projects[workspace
                                            .catalog
                                            .projectForNote(note.id)] ??
                                        context.tr('setProject'),
                                    icon: AppIcons.project,
                                    onSelected: () => showNoteProjectDialog(
                                      context,
                                      workspace: workspace,
                                      note: note,
                                      onUpdated: () {
                                        if (mounted) setState(() {});
                                      },
                                    ),
                                  ),
                                if (!showInlineRepresentations &&
                                    hasBothRepresentations) ...[
                                  AppMenuEntry(
                                    key: const Key('editor-view-original'),
                                    label: context.tr('noteOriginalView'),
                                    icon: AppIcons.fileText,
                                    checked:
                                        _note?.id ==
                                        _originalRepresentation!.id,
                                    dividerBefore: true,
                                    onSelected:
                                        _note?.id == _originalRepresentation!.id
                                        ? null
                                        : () => _switchRepresentation(
                                            _originalRepresentation!,
                                          ),
                                  ),
                                  AppMenuEntry(
                                    key: const Key('editor-view-typed'),
                                    label: context.tr('noteTypedView'),
                                    icon: AppIcons.type,
                                    checked:
                                        _note?.id == _typedRepresentation!.id,
                                    onSelected:
                                        _note?.id == _typedRepresentation!.id
                                        ? null
                                        : () => _switchRepresentation(
                                            _typedRepresentation!,
                                          ),
                                  ),
                                ],
                                if (transcriptionEntryVisible)
                                  AppMenuEntry(
                                    key: const Key(
                                      'editor-convert-handwriting',
                                    ),
                                    label: context.tr('transcriptionConvert'),
                                    icon: AppIcons.edit,
                                    dividerBefore:
                                        showInlineRepresentations ||
                                        !hasBothRepresentations,
                                    onSelected: _openTranscriptionReview,
                                  ),
                                if (handler != null && workspace != null)
                                  AppMenuEntry(
                                    key: const Key('editor-export'),
                                    label: context.tr('exportPdf'),
                                    icon: AppIcons.download,
                                    dividerBefore: true,
                                    onSelected: () =>
                                        _openExportPdf(handler, workspace),
                                  ),
                                if (note != null && _installed != null)
                                  AppMenuEntry(
                                    key: const Key('editor-sync-menu'),
                                    label: _hasTrustedOwnerSession()
                                        ? '${context.tr('syncNow')} (${context.tr(_syncStatusKey(note))})'
                                        : context.tr('signInToSync'),
                                    icon: AppIcons.cloud,
                                    onSelected: _syncing ? null : _syncNote,
                                  ),
                              ];

                              final backControl = track(
                                'workspace.note.back',
                                useCompactActions
                                    ? AppIconButton.navigation(
                                        key: const Key('editor-back'),
                                        icon: AppIcons.chevronLeft,
                                        label: context.tr('workspaceTitle'),
                                        onPressed: () async {
                                          await _handler?.autosave.flush();
                                          if (context.mounted) {
                                            context.go('/v1/write');
                                          }
                                        },
                                      )
                                    : AppButton.subtle(
                                        key: const Key('editor-back'),
                                        label: context.tr('workspaceTitle'),
                                        icon: AppIcons.chevronLeft,
                                        onPressed: () async {
                                          await _handler?.autosave.flush();
                                          if (context.mounted) {
                                            context.go('/v1/write');
                                          }
                                        },
                                      ),
                              );

                              Widget buildTitleField() => TextField(
                                key: const Key('editor-note-title'),
                                controller: _titleController,
                                focusNode: _titleFocus,
                                textInputAction: TextInputAction.done,
                                style: Theme.of(context).textTheme.titleSmall,
                                decoration: InputDecoration(
                                  hintText: context.tr('noteTitle'),
                                  isDense: true,
                                  filled: false,
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 8,
                                  ),
                                ),
                                onChanged: (value) => _handler?.rename(value),
                              );

                              final children = <Widget>[
                                backControl,
                                if (_handler != null) ...[
                                  const SizedBox(width: 4),
                                  if (useWrappedActions)
                                    SizedBox(
                                      width: useCompactActions ? 132 : 200,
                                      child: buildTitleField(),
                                    )
                                  else
                                    Expanded(
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            maxWidth: 280,
                                          ),
                                          child: buildTitleField(),
                                        ),
                                      ),
                                    ),
                                ] else if (!useWrappedActions)
                                  const Spacer(),
                                if (showInlineRepresentations &&
                                    hasBothRepresentations) ...[
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      AppButton(
                                        key: const Key('editor-view-original'),
                                        label: context.tr('noteOriginalView'),
                                        onPressed:
                                            _note?.id ==
                                                _originalRepresentation!.id
                                            ? null
                                            : () => _switchRepresentation(
                                                _originalRepresentation!,
                                              ),
                                      ),
                                      const SizedBox(width: 4),
                                      AppButton(
                                        key: const Key('editor-view-typed'),
                                        label: context.tr('noteTypedView'),
                                        onPressed:
                                            _note?.id ==
                                                _typedRepresentation!.id
                                            ? null
                                            : () => _switchRepresentation(
                                                _typedRepresentation!,
                                              ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (contentJobsVisible) ...[
                                  track(
                                    'workspace.note.content_jobs',
                                    useCompactActions
                                        ? AppIconButton(
                                            key: const Key(
                                              'editor-content-jobs',
                                            ),
                                            icon: AppIcons.chat,
                                            label: context.tr(
                                              'noteQuestionTitle',
                                            ),
                                            onPressed: _openContentJobs,
                                          )
                                        : AppButton(
                                            key: const Key(
                                              'editor-content-jobs',
                                            ),
                                            label: context.tr(
                                              'noteQuestionOpen',
                                            ),
                                            icon: AppIcons.chat,
                                            accessibilityLabel: context.tr(
                                              'noteQuestionTitle',
                                            ),
                                            onPressed: _openContentJobs,
                                          ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (note != null &&
                                    _hasTrustedOwnerSession()) ...[
                                  if (showInlineRepresentations) ...[
                                    Builder(
                                      builder: (context) {
                                        final c = context.colors;
                                        final synced =
                                            note.syncState ==
                                            LocalSyncState.synced;
                                        return Container(
                                          key: const Key('editor-sync-status'),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: synced
                                                ? c.selection
                                                : c.subtle,
                                            borderRadius: BorderRadius.circular(
                                              6,
                                            ),
                                            border: Border.all(
                                              color: synced
                                                  ? c.selectionOutline
                                                  : c.border,
                                            ),
                                          ),
                                          child: Text(
                                            context.tr(
                                              _syncing
                                                  ? 'stateWorking'
                                                  : _syncStatusKey(note),
                                            ),
                                            style: Theme.of(context)
                                                .textTheme
                                                .labelMedium!
                                                .copyWith(
                                                  color: synced
                                                      ? c.onSelection
                                                      : c.text,
                                                ),
                                          ),
                                        );
                                      },
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  track(
                                    'workspace.note.sync',
                                    useCompactActions
                                        ? AppIconButton(
                                            key: const Key('editor-sync'),
                                            icon: AppIcons.cloud,
                                            label:
                                                '${context.tr('syncNow')}: ${context.tr(_syncStatusKey(note))}',
                                            onPressed:
                                                _syncing ? null : _syncNote,
                                          )
                                        : AppButton(
                                            key: const Key('editor-sync'),
                                            label: context.tr(
                                              _syncing
                                                  ? 'stateWorking'
                                                  : 'syncNow',
                                            ),
                                            icon: AppIcons.cloud,
                                            onPressed:
                                                _syncing ? null : _syncNote,
                                          ),
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (workspace != null &&
                                    Features(
                                      workspace.profile,
                                    ).isAvailable(Feature.quizPreparation)) ...[
                                  track(
                                    'workspace.note.prepare_quiz',
                                    useCompactActions
                                        ? AppIconButton(
                                            key: const Key(
                                              'editor-prepare-quiz',
                                            ),
                                            icon: AppIcons.education,
                                            label:
                                                _note?.preparedStudyId == null
                                                ? context.tr('prepareQuiz')
                                                : context.tr('continueQuiz'),
                                            onPressed: _preparingQuiz
                                                ? null
                                                : _prepareQuiz,
                                          )
                                        : AppButton.primary(
                                            key: const Key(
                                              'editor-prepare-quiz',
                                            ),
                                            label:
                                                _note?.preparedStudyId == null
                                                ? context.tr('prepareQuiz')
                                                : context.tr('continueQuiz'),
                                            onPressed: _preparingQuiz
                                                ? null
                                                : _prepareQuiz,
                                          ),
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                if (overflowEntries.isNotEmpty)
                                  AppMenuButton(
                                    buttonKey: const Key('editor-more'),
                                    icon: AppIcons.more,
                                    label: context.tr('editorMoreActions'),
                                    entries: overflowEntries,
                                  ),
                              ];
                              if (useWrappedActions) {
                                return Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: children,
                                );
                              }
                              return Row(children: children);
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: _missing
                      ? Center(
                          key: const Key('editor-missing'),
                          child: Text(context.tr('notFound')),
                        )
                      : handler == null || workspace == null || note == null
                      ? const Center(child: CircularProgressIndicator())
                      : NoteScreen(
                          handler: handler,
                          onFocusChanged: (value) =>
                              setState(() => _focusMode = value),
                          onLockChanged: (value) =>
                              setState(() => _pageLocked = value),
                          focusMode: _focusMode,
                          profile: workspace.profile,
                          studySource: note.studySource,
                          onOpenStudySource: note.studySource == null
                              ? null
                              : _openStudySource,
                          reportsSource: reportsSource,
                          trustedReportsAccountId: reportsSource == null
                              ? null
                              : (note.accountId ?? _installed?.localOwnerId),
                          reportsLanguage: scope.preferences.locale,
                          onAddReport:
                              reportsSource != null && _hasTrustedOwnerSession()
                              ? _addReportsCard
                              : null,
                          onAddTaskCard: _hasTrustedOwnerSession()
                              ? _addTaskCard
                              : null,
                          onCreateReport:
                              reportsSource != null && _hasTrustedOwnerSession()
                              ? _createReportsChart
                              : null,
                          loadQuizCard: _hasTrustedOwnerSession()
                              ? _loadQuizCard
                              : null,
                          loadTaskCard: _hasTrustedOwnerSession()
                              ? _loadTaskCard
                              : null,
                          updateTaskCard: _hasTrustedOwnerSession()
                              ? _updateTaskCard
                              : null,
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

final class _QuizSourceOption {
  const _QuizSourceOption({
    required this.id,
    required this.label,
    this.fileId,
    this.source,
    this.attachment,
  });

  final String id;
  final String label;
  final String? fileId;
  final PreparedCertificationSource? source;
  final LocalAttachment? attachment;
}

final class _PreparedQuizReturn {
  const _PreparedQuizReturn({
    required this.serial,
    required this.studyId,
    required this.installed,
    required this.session,
    required this.noteId,
    required this.ownerId,
    required this.serverNoteId,
    required this.serverRevision,
    required this.localRevision,
    required this.generation,
  });

  final int serial;
  final String studyId;
  final InstalledAccount installed;
  final NativeSession session;
  final String noteId;
  final String ownerId;
  final String serverNoteId;
  final int serverRevision;
  final int localRevision;
  final int generation;
}
