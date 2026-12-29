import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;

import '../../../../core/features.dart';
import '../../../../core/note_limits.dart';
import '../../../../core/platform_profile.dart';
import '../../../../core/tracking_manifest.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/browser_session_client.dart';
import '../../../../dal/remote/reports_api_adapter.dart';
import '../../../../dal/remote/reports_http_client.dart';
import '../../../../domain/models/local_note.dart';
import '../../../../domain/models/note_document.dart';
import '../../../../domain/models/reports_embed_data.dart';
import '../../../../domain/services/account_service.dart';
import '../../../../domain/services/card_content.dart'
    show encodeCsvBytes, parseCsvBytes;
import '../../../../domain/services/certifications_browser_handoff.dart';
import '../../../../domain/services/certifications_handoff_launcher.dart';
import '../../../../domain/services/installed_account.dart';
import '../../../../domain/services/local_note_store.dart';
import '../../../../domain/services/content_job_service.dart';
import '../../../../domain/services/my_notes_service.dart';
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
import '../../../../domain/services/web_cloud_note_store.dart';
import '../../components/account_menu.dart' show signInOrOpen;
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
import '../../components/sync_conflict_dialog.dart';
import '../../components/sync_status_control.dart';
import '../../components/ai_task_extract_dialog.dart';
import '../../components/task_card_picker.dart';
import '../typed/note_screen.dart';
import 'content_job_review_page.dart';
import 'quiz_prepare_widgets.dart';
import 'tasks_workspace_page.dart';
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
    this.workspacePath = '/v1/write',
    this.backLabelKey = 'workspaceTitle',
    this.transcriptionReviewForTesting,
    this.contentJobsForTesting,
    this.certificationsLauncherForTesting,
    this.autoSyncDelay = const Duration(seconds: 2),
    this.autoSyncPollIntervalForTesting,
  });

  final String noteId;
  final String workspacePath;
  final String backLabelKey;

  /// Debounce delay before opt-in auto-sync uploads a newly saved edit.
  @visibleForTesting
  final Duration autoSyncDelay;

  /// Fixture-only injection while no reviewed runtime is released. The
  /// production entry remains hidden with [FeatureSwitches.transcription].
  @visibleForTesting
  final TranscriptionReviewAccess? transcriptionReviewForTesting;

  /// Fixture-only optional adapter while Cortex content jobs remain off by
  /// default and no runtime activation is released.
  @visibleForTesting
  final ContentJobReviewAccess? contentJobsForTesting;

  /// Optional launcher override for cross-app Certifications handoff tests.
  @visibleForTesting
  final CertificationsHandoffLauncher? certificationsLauncherForTesting;

  @visibleForTesting
  final Duration? autoSyncPollIntervalForTesting;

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
  bool _quizToolbarSpinning = false;
  bool _syncing = false;
  bool _deleted = false;
  bool _pollingCloud = false;
  bool _askingConflict = false;
  int? _promptedWebConflictRevision;
  int _editorGeneration = 0;
  Timer? _autoSyncTimer;
  Timer? _inboundPollTimer;
  bool _autoSyncQueued = false;
  SaveState? _lastAutosaveState;
  PaperHandler? _observedAutosaveHandler;
  InstalledAccount? _installed;
  AccountService? _browserAccount;
  WebCloudNoteStore? _observedCloudStore;
  ReportsEmbedSource? _reportsSource;
  InstalledAccount? _reportsSourceInstalled;
  NativeSession? _reportsSourceSession;
  AccountService? _reportsSourceBrowserAccount;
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

  bool _ownerMatchesCurrent(
    LocalNote? note, {
    InstalledAccount? installed,
    NativeSession? session,
    AccountService? browserAccount,
  }) {
    final inst = installed ?? _installed;
    if (inst != null) {
      return _ownerMatchesInstalled(note, inst, session ?? inst.activeSession);
    }
    final acct = browserAccount ?? _browserAccount;
    if (note == null ||
        acct == null ||
        !acct.signedIn ||
        acct.userUuidId.isEmpty) {
      return false;
    }
    return note.accountId == null || note.accountId == acct.userUuidId;
  }

  String? _activeLocalOwnerId() {
    final inst = _installed;
    if (inst != null) return inst.localOwnerId;
    final acct = _browserAccount;
    if (acct != null && acct.signedIn && acct.userUuidId.isNotEmpty) {
      return acct.userUuidId;
    }
    return null;
  }

  http.Client? _ownerHttpClient(AppScope scope) {
    final inst = _installed;
    if (inst != null) return SessionClient(inst, inst.client);
    final acct = _browserAccount;
    if (acct != null && acct.signedIn) {
      return BrowserSessionClient(
        acct,
        scope.myNotes?.client ?? acct.httpClient,
      );
    }
    return null;
  }

  bool _sameOpenNote(LocalNote expected) {
    final current = _note;
    return current != null &&
        current.id == expected.id &&
        current.accountId == expected.accountId;
  }

  bool _reportsOwnerIsCurrent({
    required int generation,
    required PaperHandler handler,
    required LocalNote note,
    InstalledAccount? installed,
    NativeSession? session,
    AccountService? browserAccount,
    int? browserSessionRevision,
  }) {
    if (!mounted ||
        generation != _openGeneration ||
        !identical(handler, _handler) ||
        !_sameOpenNote(note)) {
      return false;
    }
    if (installed != null) {
      return session != null &&
          identical(installed, _installed) &&
          identical(session, installed.activeSession) &&
          _ownerMatchesInstalled(_note!, installed, session);
    }
    return browserAccount != null &&
        identical(browserAccount, _browserAccount) &&
        browserAccount.signedIn &&
        browserAccount.sessionRevision == browserSessionRevision &&
        _ownerMatchesCurrent(_note!, browserAccount: browserAccount);
  }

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
    final browserAccount = installed == null ? _browserAccount : null;
    final source = note == null ? null : _reportsSourceFor(note, installed);
    final session = installed?.activeSession;
    final browserRev = browserAccount?.sessionRevision;
    if (note == null ||
        source == null ||
        (installed == null && browserAccount == null) ||
        (installed != null && session == null)) {
      return;
    }
    final generation = _openGeneration;
    bool current() => _reportsOwnerIsCurrent(
      generation: generation,
      handler: handler,
      note: note,
      installed: installed,
      session: session,
      browserAccount: browserAccount,
      browserSessionRevision: browserRev,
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
    final browserAccount = installed == null ? _browserAccount : null;
    final session = installed?.activeSession;
    final browserRev = browserAccount?.sessionRevision;
    final client = _ownerHttpClient(AppScope.of(dialogContext));
    if (note == null ||
        client == null ||
        (installed == null && browserAccount == null) ||
        (installed != null && session == null)) {
      return;
    }

    final generation = _openGeneration;
    bool current() => _reportsOwnerIsCurrent(
      generation: generation,
      handler: handler,
      note: note,
      installed: installed,
      session: session,
      browserAccount: browserAccount,
      browserSessionRevision: browserRev,
    );

    if (!current()) return;
    final api = AppScope.of(dialogContext).service.api;
    final service = TaskCardService(ApiAdapter(client: client, base: api.base));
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
        createTaskWithStatus:
            ({required title, description, dueDate, required status}) async {
              if (!current()) throw StateError('The active note changed.');
              final created = await service.createTask(
                title: title,
                description: description,
                dueDate: dueDate,
                status: status,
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
        onOpenFullScreen: () => showTasksWorkspaceScreen(
          dialogContext,
          service: service,
          isOwnerScopeCurrent: current,
          ownerScopeRevision: _reportsOwnerScopeRevision,
          expectedOwnerScopeRevision: generation,
        ),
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
    final browserAccount = installed == null ? _browserAccount : null;
    final source = note == null ? null : _reportsSourceFor(note, installed);
    final session = installed?.activeSession;
    final browserRev = browserAccount?.sessionRevision;
    final serverNoteId = note?.serverNoteId;
    final ownerId = _activeLocalOwnerId();
    final client = _ownerHttpClient(AppScope.of(dialogContext));
    if (note == null ||
        source == null ||
        serverNoteId == null ||
        ownerId == null ||
        client == null ||
        (installed == null && browserAccount == null) ||
        (installed != null && session == null)) {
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
      browserAccount: browserAccount,
      browserSessionRevision: browserRev,
    );
    if (!current()) return;
    try {
      final apiBase = AppScope.of(dialogContext).service.api.base;
      final language = AppScope.of(dialogContext).preferences.locale;
      final noteReports = NoteReportsService(
        api: ApiAdapter(client: client, base: apiBase),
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
          api: ApiAdapter(client: client, base: apiBase),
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
        onTableEdited: (previous, edited) =>
            _persistEditedChartTable(handler, attachments, previous, edited),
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
            trustedAccountId: note.accountId ?? ownerId,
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

  Future<ReportsChartSourceTable?> _persistEditedChartTable(
    PaperHandler handler,
    AttachmentHandler attachments,
    ReportsChartSourceTable previous,
    ReportsChartSourceTable edited,
  ) async {
    final document = handler.document;
    if (document is! PaperDocument || !handler.editingEnabled) return edited;
    final draft = ChartTableDraft(source: edited);

    for (final item in document.itemsJson) {
      final kind = item['kind'];
      final itemId = item['id'] as String?;
      if (itemId == null) continue;

      if (kind == 'table' && itemId == previous.fileId) {
        final updatedItem = <String, Object?>{
          ...item,
          ...draft.toItem(
            id: itemId,
            x: (item['x'] as num?)?.toDouble() ?? 0,
            y: (item['y'] as num?)?.toDouble() ?? 0,
            width: (item['width'] as num?)?.toDouble() ?? 800,
          ),
          'title': edited.name,
        };
        await handler.saveStandaloneTable(updatedItem);
        return edited;
      }

      if ((kind == 'csv_table' || kind == 'file_card') &&
          item['file_id'] == previous.fileId) {
        final info = await handler.autosave.files.attachment(previous.fileId);
        if (info == null) return edited;
        if (kind == 'csv_table') {
          final encoded = encodeCsvBytes(draft.headers, draft.cells);
          final ok = await attachments.replaceAttachmentBytes(
            itemId,
            encoded,
            name: info.name,
            type: info.type,
          );
          if (!ok) return edited;
          final refreshedItem = attachments.attachmentItem(itemId);
          final newFileId = refreshedItem?['file_id'] as String? ?? previous.fileId;
          return ReportsChartSourceTable(
            fileId: newFileId,
            selectionId: newFileId,
            name: edited.name,
            columns: edited.columns,
            rows: edited.rows,
            editorCells: edited.editorCells,
            editorCellTypes: edited.editorCellTypes,
            editorStyles: edited.editorStyles,
          );
        }
        if (info.name.toLowerCase().endsWith('.xlsx')) {
          final bytes = await handler.autosave.files.readAttachment(previous.fileId);
          if (bytes == null) return edited;
          final sheets = ReportsXlsxData.readRawSheets(bytes);
          final sheetName = previous.selectionId.contains('::')
              ? previous.selectionId.split('::').last
              : (sheets.isNotEmpty ? sheets.first.name : 'Sheet1');
          final updatedSheets = [
            for (final sheet in sheets)
              sheet.name == sheetName
                  ? (name: sheet.name, rows: [draft.headers, ...draft.cells])
                  : sheet,
          ];
          final encoded = ReportsXlsxData.encodeWorkbook(updatedSheets);
          final ok = await attachments.replaceAttachmentBytes(
            itemId,
            encoded,
            name: info.name,
            type: info.type,
          );
          if (!ok) return edited;
          final refreshedItem = attachments.attachmentItem(itemId);
          final newFileId = refreshedItem?['file_id'] as String? ?? previous.fileId;
          return ReportsChartSourceTable(
            fileId: newFileId,
            selectionId: '$newFileId::$sheetName',
            name: edited.name,
            columns: edited.columns,
            rows: edited.rows,
            editorCells: edited.editorCells,
            editorCellTypes: edited.editorCellTypes,
            editorStyles: edited.editorStyles,
          );
        }
      }
    }
    return edited;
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
        try {
          tables.add(
            ReportsChartSourceTable.parse(
              fileId: fileId,
              name: file.name,
              bytes: bytes,
            ),
          );
        } on FormatException {
          final matrix = parseCsvBytes(bytes, maxRows: 1001);
          if (matrix.isNotEmpty) {
            tables.add(
              ChartTableDraft.fromRawMatrixForChart(
                matrix,
                sourceId: fileId,
              ).editableSource(file.name),
            );
          }
        }
      } else {
        try {
          tables.addAll(
            ReportsXlsxData.parse(fileId: fileId, name: file.name, bytes: bytes),
          );
        } on FormatException {
          final sheets = ReportsXlsxData.readRawSheets(bytes);
          for (final sheet in sheets) {
            if (sheet.rows.isNotEmpty) {
              tables.add(
                ChartTableDraft.fromRawMatrixForChart(
                  sheet.rows,
                  sourceId: '$fileId::${sheet.name}',
                ).editableSource(
                  sheets.length == 1
                      ? file.name
                      : '${file.name} - ${sheet.name}',
                ),
              );
            }
          }
        }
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
    if (pending != null) {
      _pendingQuizReturn = null;
      unawaited(_checkPreparedQuizReturn(pending));
    }
    unawaited(_pollOpenNoteFromCloud());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = AppScope.of(context);
    final installed = scope.installed;
    final browserAccount = installed == null ? scope.account : null;
    final cloudStore = scope.workspace?.store is WebCloudNoteStore
        ? scope.workspace!.store as WebCloudNoteStore
        : null;
    if (!identical(cloudStore, _observedCloudStore)) {
      _observedCloudStore?.conflictsRevision.removeListener(
        _cloudConflictChanged,
      );
      _observedCloudStore?.remoteSyncRevision.removeListener(
        _onCloudRemoteSync,
      );
      _observedCloudStore = cloudStore;
      _observedCloudStore?.conflictsRevision.addListener(_cloudConflictChanged);
      _observedCloudStore?.remoteSyncRevision.addListener(_onCloudRemoteSync);
    }
    if (_hasOpened &&
        identical(installed, _installed) &&
        identical(browserAccount, _browserAccount)) {
      return;
    }
    _hasOpened = true;
    _installed?.removeListener(_accountChanged);
    _browserAccount?.removeListener(_accountChanged);
    _observedCloudStore?.conflictsRevision.removeListener(
      _cloudConflictChanged,
    );
    _observedCloudStore?.remoteSyncRevision.removeListener(_onCloudRemoteSync);
    _installed = installed;
    _installed?.addListener(_accountChanged);
    _browserAccount?.removeListener(_accountChanged);
    _browserAccount = browserAccount;
    _browserAccount?.addListener(_accountChanged);
    _observedCloudStore?.conflictsRevision.addListener(_cloudConflictChanged);
    _observedCloudStore?.remoteSyncRevision.addListener(_onCloudRemoteSync);
    _open();
  }

  void _cloudConflictChanged() {
    if (!mounted) return;
    setState(() {});
    final cloudStore = _observedCloudStore;
    final note = _note;
    if (cloudStore == null || note == null) return;
    final conflict = cloudStore.conflictFor(note.id);
    if (conflict == null) {
      _promptedWebConflictRevision = null;
      return;
    }
    final scope = AppScope.of(context);
    if (scope.preferences.syncConflictPolicy == SyncConflictPolicy.ask &&
        !_askingConflict &&
        _promptedWebConflictRevision != (conflict.serverRevision ?? -1)) {
      _promptedWebConflictRevision = conflict.serverRevision ?? -1;
      unawaited(_promptWebConflictDialog(cloudStore, note, conflict));
    }
  }

  void _onCloudRemoteSync() {
    if (!mounted || _deleted) return;
    final cloudStore = _observedCloudStore;
    final note = _note;
    if (cloudStore == null || note == null) return;
    unawaited(_applyRemoteWebStoreUpdate(cloudStore));
  }

  Future<void> _applyRemoteWebStoreUpdate(WebCloudNoteStore cloudStore) async {
    final generation = _openGeneration;
    final latest = await cloudStore.load(widget.noteId);
    if (!mounted ||
        generation != _openGeneration ||
        _deleted ||
        latest == null) {
      return;
    }
    final current = _note;
    if (current != null &&
        (latest.serverRevision != current.serverRevision ||
            latest.title != current.title ||
            latest.document != current.document)) {
      await _reloadEditorNoteInPlace(latest);
      return;
    }
    if (mounted) {
      setState(() => _note = latest);
      _syncInboundPollTimer(latest);
    }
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
      await handler.flushAll();
    } on Object {
      // The save indicator remains the retry surface for the open note.
    }
    if (!mounted ||
        generation != _openGeneration ||
        widget.noteId != note.id ||
        !identical(handler, _handler) ||
        !_sameOpenNote(note) ||
        _note!.studySource?.noteId != sourceNoteId) {
      return;
    }
    if (handler.saveState.value != SaveState.saved) {
      showAppToast(context, context.tr('saveFailed'));
      return;
    }
    context.go(
      '/v1/public/notes/${Uri.encodeComponent(sourceNoteId)}?view=typed',
    );
  }

  void _cancelAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    _autoSyncQueued = false;
  }

  void _cancelInboundPollTimer() {
    _inboundPollTimer?.cancel();
    _inboundPollTimer = null;
  }

  bool _isAutoSyncEligible(LocalWorkspace? workspace, LocalNote? note) {
    if (workspace == null || note == null) return false;
    final serverId = note.serverNoteId;
    if (serverId == null || serverId.isEmpty) return false;
    if (workspace.store is WebCloudNoteStore) {
      return _browserAccount?.signedIn == true;
    }
    final installed = _installed;
    if (installed == null ||
        !installed.signedIn ||
        installed.userUuidId.isEmpty) {
      return false;
    }
    final ownerId = installed.localOwnerId;
    return note.accountId == null || note.accountId == ownerId;
  }

  bool _isAutoSyncEnabledFor(LocalWorkspace? workspace, LocalNote? note) =>
      _isAutoSyncEligible(workspace, note) && (note?.autoSyncEnabled ?? false);

  bool _canDeleteEverywhere(LocalWorkspace? workspace, LocalNote? note) {
    if (workspace == null || note == null || !_hasTrustedOwnerSession()) {
      return false;
    }
    if (workspace.store is WebCloudNoteStore) return true;
    final serverId = note.serverNoteId;
    return note.accountId != null && serverId != null && serverId.isNotEmpty;
  }

  void _syncInboundPollTimer(LocalNote? note) {
    if (!mounted || _deleted) {
      _cancelInboundPollTimer();
      return;
    }
    final workspace = AppScope.of(context).workspace;
    if (!_isAutoSyncEnabledFor(workspace, note)) {
      _cancelInboundPollTimer();
      return;
    }
    if (_inboundPollTimer != null) return;
    final interval =
        widget.autoSyncPollIntervalForTesting ?? const Duration(seconds: 12);
    _inboundPollTimer = Timer.periodic(interval, (_) {
      if (mounted && !_deleted) {
        unawaited(_pollOpenNoteFromCloud());
      }
    });
  }

  void _scheduleAutoSyncIfNeeded(LocalNote latest) {
    if (!mounted || _deleted) return;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    if (workspace == null || workspace.store is WebCloudNoteStore) return;
    if (!_isAutoSyncEnabledFor(workspace, latest) ||
        latest.syncState != LocalSyncState.changed) {
      return;
    }
    if (_syncing) {
      _autoSyncQueued = true;
      return;
    }
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer(widget.autoSyncDelay, () {
      _autoSyncTimer = null;
      if (mounted && !_deleted) unawaited(_syncNote(silent: true));
    });
  }

  Future<void> _toggleAutoSync(bool enabled) async {
    final note = _note;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    if (!_isAutoSyncEligible(workspace, note) ||
        workspace == null ||
        note == null) {
      return;
    }
    final generation = _openGeneration;
    try {
      final LocalNote updated;
      if (workspace.store is WebCloudNoteStore) {
        final cloudStore = workspace.store as WebCloudNoteStore;
        updated = await cloudStore.setNoteAutoSync(note.id, enabled);
      } else {
        final installed = _installed;
        if (installed == null ||
            !installed.signedIn ||
            installed.userUuidId.isEmpty) {
          return;
        }
        updated =
            await NoteSyncService(
              store: workspace.store,
              api: ApiAdapter(
                client: SessionClient(installed, installed.client),
              ),
            ).setNoteAutoSync(
              note,
              accountId: installed.userUuidId,
              enabled: enabled,
            );
      }
      if (!mounted || generation != _openGeneration || _deleted) return;
      setState(() => _note = updated);
      _syncInboundPollTimer(updated);
      showAppToast(
        context,
        context.tr(enabled ? 'autoSyncEnabled' : 'autoSyncDisabled'),
      );
      if (enabled) {
        if (workspace.store is! WebCloudNoteStore &&
            updated.syncState == LocalSyncState.changed) {
          _cancelAutoSyncTimer();
          unawaited(_syncNote(silent: true));
        } else {
          unawaited(_pollOpenNoteFromCloud());
        }
      } else {
        _cancelAutoSyncTimer();
      }
    } on Object catch (error) {
      if (!mounted || generation != _openGeneration) return;
      showAppToast(
        context,
        error is MyNotesError && error.message != null
            ? error.message!
            : context.tr('cloudFailed'),
        tone: AppToastTone.danger,
      );
    }
  }

  Future<void> _setConflictPolicy(SyncConflictPolicy policy) async {
    await AppScope.of(context).preferences.setSyncConflictPolicy(policy);
    if (mounted) setState(() {});
  }

  Future<SyncConflictChoice?> _promptSyncConflict(SyncConflictInfo info) async {
    if (!mounted || _askingConflict) return null;
    _askingConflict = true;
    try {
      final choice = await showSyncConflictDialog(context, info);
      if (choice != null && choice.rememberForNextSync && mounted) {
        final remembered =
            choice.resolution == SyncConflictResolution.overrideCloud
            ? SyncConflictPolicy.overrideCloud
            : SyncConflictPolicy.pullCloud;
        await AppScope.of(
          context,
        ).preferences.setSyncConflictPolicy(remembered);
      }
      return choice;
    } finally {
      _askingConflict = false;
    }
  }

  Future<void> _promptWebConflictDialog(
    WebCloudNoteStore cloudStore,
    LocalNote note,
    WebCloudConflictState conflict,
  ) async {
    final choice = await _promptSyncConflict(
      SyncConflictInfo(
        noteTitle: note.title ?? '',
        localUpdatedAt: note.updatedAt,
        serverRevision: conflict.serverRevision ?? (note.serverRevision ?? 1),
      ),
    );
    if (!mounted || _deleted || choice == null) return;
    if (choice.resolution == SyncConflictResolution.pullCloud) {
      final reloaded = await cloudStore.reloadNoteFromCloud(note.id);
      if (!mounted || reloaded == null) return;
      await _reloadEditorNoteInPlace(reloaded);
      if (mounted) {
        showAppToast(context, context.tr('syncConflictPulledToast'));
      }
      return;
    }
    final saved = await cloudStore.overwriteCloudNote(note.id);
    if (!mounted) return;
    setState(() => _note = saved);
    showAppToast(context, context.tr('syncConflictOverriddenToast'));
  }

  Future<void> _reloadEditorNoteInPlace(LocalNote updated) async {
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    if (workspace == null || !mounted || _deleted) return;
    final generation = _openGeneration;
    final representations = await workspace.representations(
      updated,
      _activeLocalOwnerId(),
    );
    if (!mounted || generation != _openGeneration || _deleted) return;
    final prior = _handler;
    _detachAutosaveListener();
    final opened = PaperHandler.open(updated, NoteAutosave(workspace.store));
    opened.setPageMode(
      scope.preferences.paperPageModeFor(updated.id),
      preserveViewportPage: false,
      notifyExternal: false,
    );
    opened.onPageModeChanged = (mode) =>
        unawaited(scope.preferences.setPaperPageMode(updated.id, mode));
    setState(() {
      _note = updated;
      _originalRepresentation = representations.original;
      _typedRepresentation = representations.typed;
      _handler = opened;
      _editorGeneration++;
      _attachAutosaveListener(opened, generation);
      if (!_titleFocus.hasFocus) {
        _titleController.text = updated.title ?? '';
      }
    });
    if (prior != null) {
      prior.autosave.dispose();
      prior.dispose();
    }
    _syncInboundPollTimer(updated);
  }

  Future<void> _pollOpenNoteFromCloud() async {
    if (!mounted || _deleted || _pollingCloud || _syncing) return;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final note = _note;
    final handler = _handler;
    if (workspace == null ||
        note == null ||
        handler == null ||
        note.serverNoteId == null ||
        note.serverNoteId!.isEmpty ||
        note.isConflictCopy ||
        !_hasTrustedOwnerSession()) {
      return;
    }
    final generation = _openGeneration;
    _pollingCloud = true;
    try {
      if (workspace.store is WebCloudNoteStore) {
        final cloudStore = workspace.store as WebCloudNoteStore;
        if (cloudStore.hasInFlightSave(note.id) ||
            cloudStore.conflictFor(note.id) != null) {
          return;
        }
        final result = await cloudStore.refreshOpenCloudNote(note.id);
        if (!mounted || generation != _openGeneration || _deleted) return;
        if (result.deletedOnServer) {
          await _handleDeletedOnCloud(cloudStore: cloudStore, noteId: note.id);
          return;
        }
        final next = result.note;
        if (next != null) {
          if (result.pulledCloud) {
            await _reloadEditorNoteInPlace(next);
          } else if (next.autoSyncEnabled != note.autoSyncEnabled ||
              next.serverRevision != note.serverRevision) {
            setState(() => _note = next);
            _syncInboundPollTimer(next);
          }
        }
        return;
      }
      if (handler.autosave.state.value == SaveState.saving) return;
      final installed = _installed;
      if (installed == null ||
          !installed.signedIn ||
          installed.userUuidId.isEmpty) {
        return;
      }
      final result =
          await NoteSyncService(
            store: workspace.store,
            api: ApiAdapter(client: SessionClient(installed, installed.client)),
          ).refreshOpenNoteState(
            note,
            accountId: installed.userUuidId,
            conflictPolicy: scope.preferences.syncConflictPolicy,
            onConflict: _promptSyncConflict,
          );
      if (!mounted || generation != _openGeneration || _deleted) return;
      if (result.deletedOnServer) {
        await _handleDeletedOnCloud(store: workspace.store, noteId: note.id);
        return;
      }
      final next = result.note;
      if (next != null) {
        if (result.pulledCloud) {
          await _reloadEditorNoteInPlace(next);
        } else if (next.autoSyncEnabled != note.autoSyncEnabled ||
            next.serverRevision != note.serverRevision) {
          setState(() => _note = next);
          _syncInboundPollTimer(next);
        }
      }
    } on Object {
      // Transient background poll failures remain silent so editing is never interrupted.
    } finally {
      _pollingCloud = false;
    }
  }

  Future<void> _handleDeletedOnCloud({
    WebCloudNoteStore? cloudStore,
    LocalNoteStore? store,
    required String noteId,
  }) async {
    _deleted = true;
    _cancelAutoSyncTimer();
    _cancelInboundPollTimer();
    final saver = _handler?.autosave;
    if (saver is NoteAutosave) saver.cancelPending();
    if (cloudStore != null) {
      cloudStore.evictCachedNote(noteId);
    } else if (store is DeletableLocalNoteStore) {
      await store.deleteNote(noteId);
    }
    if (!mounted) return;
    showAppToast(
      context,
      context.tr('syncDeletedOnCloudToast'),
      tone: AppToastTone.warning,
    );
    context.go(widget.workspacePath);
  }

  Future<void> _open() async {
    final generation = ++_openGeneration;
    _deleted = false;
    _cancelAutoSyncTimer();
    _cancelInboundPollTimer();
    _reportsOwnerScopeRevision.value = generation;
    _pendingQuizReturn = null;
    final reportsSource = _reportsSource;
    final clearReportsSource =
        reportsSource != null &&
        (!identical(_reportsSourceInstalled, _installed) ||
            !identical(_reportsSourceSession, _installed?.activeSession) ||
            !identical(_reportsSourceBrowserAccount, _browserAccount));
    final reportsSourceToClear = clearReportsSource ? reportsSource : null;
    if (clearReportsSource) {
      _reportsSource = null;
      _reportsSourceInstalled = null;
      _reportsSourceSession = null;
      _reportsSourceBrowserAccount = null;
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
      await prior.flushAll();
      prior.autosave.dispose();
      prior.dispose();
    }
    if (!mounted || generation != _openGeneration) return;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final accountId = _activeLocalOwnerId();
    // Held before the load, so a cloud pull cannot replace the note under
    // this editor (#85).
    if (_heldIn == null && workspace != null) {
      workspace.hold(widget.noteId);
      _heldIn = workspace;
    }
    LocalNote? note;
    if (workspace?.store is WebCloudNoteStore &&
        _browserAccount?.signedIn == true) {
      await Future<void>.value();
      if (!mounted || generation != _openGeneration) return;
      final cloudStore = workspace!.store as WebCloudNoteStore;
      if (cloudStore.conflictFor(widget.noteId) == null) {
        try {
          note = await cloudStore.openCloudNote(widget.noteId);
        } on MyNotesError catch (error) {
          if (error.missing) {
            cloudStore.evictCachedNote(widget.noteId);
            note = null;
          } else if (error.status == 0) {
            note = await workspace.loadNoteForAccount(widget.noteId, accountId);
          } else {
            note = null;
          }
        } on Object {
          note = null;
        }
      } else {
        note = await workspace.loadNoteForAccount(widget.noteId, accountId);
      }
    } else {
      note = await workspace?.loadNoteForAccount(widget.noteId, accountId);
    }
    if (!mounted || generation != _openGeneration) return;
    final resolvedNote = note;
    if (workspace == null || resolvedNote == null) {
      setState(() => _missing = true);
      return;
    }
    final representations = await workspace.representations(
      resolvedNote,
      accountId,
    );
    if (!mounted || generation != _openGeneration) return;
    setState(() {
      _note = resolvedNote;
      _originalRepresentation = representations.original;
      _typedRepresentation = representations.typed;
      final opened = PaperHandler.open(
        resolvedNote,
        NoteAutosave(workspace.store),
      );
      opened.setPageMode(
        scope.preferences.paperPageModeFor(resolvedNote.id),
        preserveViewportPage: false,
        notifyExternal: false,
      );
      opened.onPageModeChanged = (mode) =>
          unawaited(scope.preferences.setPaperPageMode(resolvedNote.id, mode));
      _handler = opened;
      _editorGeneration++;
      _attachAutosaveListener(opened, generation);
      if (!_titleFocus.hasFocus) {
        _titleController.text = resolvedNote.title ?? '';
      }
    });
    _syncInboundPollTimer(resolvedNote);
    _scheduleAutoSyncIfNeeded(resolvedNote);
    if (workspace.store is! WebCloudNoteStore &&
        resolvedNote.serverNoteId != null &&
        resolvedNote.serverNoteId!.isNotEmpty &&
        !resolvedNote.isConflictCopy &&
        _hasTrustedOwnerSession()) {
      unawaited(_pollOpenNoteFromCloud());
    }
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
    final accountId = _activeLocalOwnerId();
    final latest = await workspace.loadNoteForAccount(widget.noteId, accountId);
    if (!mounted || generation != _openGeneration || latest == null) return;
    setState(() => _note = latest);
    _scheduleAutoSyncIfNeeded(latest);
  }

  Future<void> _syncNote({bool silent = false}) async {
    if (_syncing) {
      if (silent) _autoSyncQueued = true;
      return;
    }
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    final scope = AppScope.of(context);
    final workspace = scope.workspace;
    final handler = _handler;
    final note = _note;
    if (workspace == null || handler == null || note == null) return;
    if (workspace.store is WebCloudNoteStore) {
      final cloudStore = workspace.store as WebCloudNoteStore;
      if (_browserAccount?.signedIn != true) {
        signInOrOpen(
          context,
          returnTo:
              '${widget.workspacePath}/${Uri.encodeComponent(widget.noteId)}',
        );
        return;
      }
      setState(() => _syncing = true);
      final generation = _openGeneration;
      try {
        await handler.flushAll();
        if (!mounted || generation != _openGeneration) return;
        if (cloudStore.conflictFor(note.id) != null) {
          showAppToast(
            context,
            context.tr('cloudConflictTitle'),
            tone: AppToastTone.warning,
          );
          return;
        }
        final refreshed = await cloudStore.reloadNoteFromCloud(note.id);
        final representations = refreshed == null
            ? null
            : await workspace.representations(refreshed, _activeLocalOwnerId());
        if (!mounted || generation != _openGeneration) return;
        setState(() {
          if (refreshed != null) {
            _note = refreshed;
            _originalRepresentation = representations?.original;
            _typedRepresentation = representations?.typed;
          }
        });
        showAppToast(context, context.tr('stateSynced'));
      } on Object catch (error) {
        if (!mounted || generation != _openGeneration) return;
        showAppToast(
          context,
          error is MyNotesError && error.message != null
              ? error.message!
              : context.tr('cloudSyncError'),
          tone: AppToastTone.danger,
        );
      } finally {
        if (mounted) setState(() => _syncing = false);
      }
      return;
    }
    final installed = _installed;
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
      await handler.flushAll();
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
      final result =
          await NoteSyncService(
            store: workspace.store,
            api: ApiAdapter(client: SessionClient(installed, installed.client)),
          ).syncNote(
            target ?? latest ?? note,
            accountId: accountId,
            conflictPolicy: scope.preferences.syncConflictPolicy,
            onConflict: _promptSyncConflict,
          );
      if (result.isCancelled) {
        final reloaded = await workspace.loadNoteForAccount(
          widget.noteId,
          accountId,
        );
        if (mounted && generation == _openGeneration && reloaded != null) {
          setState(() => _note = reloaded);
        }
        return;
      }
      final refreshed = await workspace.loadNoteForAccount(
        widget.noteId,
        accountId,
      );
      final representations = refreshed == null
          ? null
          : await workspace.representations(refreshed, accountId);
      if (!mounted || generation != _openGeneration) return;
      if (result.resolution == SyncConflictResolution.pullCloud &&
          refreshed != null) {
        await _reloadEditorNoteInPlace(refreshed);
        if (!mounted || generation != _openGeneration) return;
      } else {
        setState(() {
          if (refreshed != null) {
            _note = refreshed;
            _originalRepresentation = representations?.original;
            _typedRepresentation = representations?.typed;
          }
        });
        _syncInboundPollTimer(refreshed);
      }
      if (!silent || result.isConflict) {
        final String toastMessage;
        if (result.resolution == SyncConflictResolution.pullCloud) {
          toastMessage = context.tr('syncConflictPulledToast');
        } else if (result.resolution == SyncConflictResolution.overrideCloud) {
          toastMessage = context.tr('syncConflictOverriddenToast');
        } else {
          toastMessage = context.tr('stateSynced');
        }
        showAppToast(context, toastMessage, tone: AppToastTone.neutral);
      }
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
      if (mounted) {
        setState(() => _syncing = false);
      } else {
        _syncing = false;
      }
      final queued = _autoSyncQueued;
      _autoSyncQueued = false;
      if (queued && mounted && !_deleted) {
        final latestScope = AppScope.of(context);
        final latestNote = _note;
        if (_isAutoSyncEnabledFor(latestScope.workspace, latestNote) &&
            latestNote?.syncState == LocalSyncState.changed) {
          unawaited(_syncNote(silent: true));
        }
      }
    }
  }

  Future<void> _prepareQuiz() async {
    if (_preparingQuiz) return;
    setState(() {
      _preparingQuiz = true;
      _quizToolbarSpinning = true;
    });
    try {
      await _runPrepareQuiz();
    } finally {
      if (mounted) {
        setState(() {
          _preparingQuiz = false;
          _quizToolbarSpinning = false;
        });
      }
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
    final checkingSavedStage = context.tr('quizDialogCheckingSaved');
    final preparingSourcesStage = context.tr('quizDialogPreparingSources');
    final creatingStudyStage = context.tr('quizDialogCreatingStudy');
    final readyStage = context.tr('quizDialogReadyStage');
    final handler = _handler;
    final note = _note;
    final generation = _openGeneration;
    final installed = _installed;
    final browserAccount = installed == null ? _browserAccount : null;
    final session = installed?.activeSession;
    final browserRev = browserAccount?.sessionRevision;
    final workspace = scope.workspace;
    final ownerId = _activeLocalOwnerId();
    final ownerClient = _ownerHttpClient(scope);
    bool isCurrent() {
      if (!mounted ||
          generation != _openGeneration ||
          !identical(workspace, AppScope.of(context).workspace)) {
        return false;
      }
      if (installed != null) {
        return session != null &&
            _isCurrentPrepare(generation, installed, session);
      }
      return browserAccount != null &&
          identical(_browserAccount, browserAccount) &&
          browserAccount.signedIn &&
          browserAccount.sessionRevision == browserRev &&
          browserAccount.userUuidId == ownerId;
    }

    if (handler == null ||
        note == null ||
        workspace == null ||
        ownerId == null ||
        ownerClient == null ||
        (installed == null && browserAccount == null) ||
        (installed != null && (session == null || !installed.signedIn)) ||
        note.accountId != ownerId ||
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
        latest.accountId != ownerId ||
        latest.serverNoteId == null ||
        latest.serverRevision == null) {
      _showMessage(requiresSyncMessage);
      return;
    }
    final service = PreparedCertificationService(
      api: installed != null
          ? scope.service.api
          : ApiAdapter(client: ownerClient, base: scope.service.api.base),
      session: session,
      ownerAccountId: ownerId,
    );

    final existingStudyId = latest.preparedStudyId;
    if (existingStudyId != null) {
      await _runPreparedQuizModalFlow(
        isContinue: true,
        initialStage: checkingSavedStage,
        isCurrent: isCurrent,
        work: (controller, setOpenAction) async {
          if (!CertificationsHandoffLauncher.isCanonicalStudyId(
            existingStudyId,
          )) {
            await workspace.store.clearPreparedStudyReference(
              latest.id,
              accountId: ownerId,
              serverNoteId: latest.serverNoteId!,
              studyId: existingStudyId,
            );
            if (isCurrent()) controller.setError(studyUnavailableMessage);
            if (mounted) setState(() => _quizToolbarSpinning = false);
            return false;
          }
          PreparedCertificationNoteSourceCatalog catalog;
          try {
            catalog = await service.readNoteSourceCatalog(latest.serverNoteId!);
          } on ApiError catch (error) {
            if (!isCurrent()) return false;
            if (error.status == 401 ||
                error.status == 403 ||
                error.status == 404) {
              await workspace.store.clearPreparedStudyReference(
                latest.id,
                accountId: ownerId,
                serverNoteId: latest.serverNoteId!,
                studyId: existingStudyId,
              );
              if (isCurrent()) controller.setError(studyUnavailableMessage);
            } else {
              controller.setError(prepareFailedMessage);
            }
            return false;
          }
          if (!isCurrent()) return false;
          if (catalog.revision != latest.serverRevision) {
            controller.setError(requiresSyncMessage);
            return false;
          }
          try {
            final saved = await service.read(existingStudyId);
            if (!isCurrent()) return false;
            if (saved.config == null ||
                !CertificationsHandoffLauncher.isCanonicalStudyId(saved.id)) {
              controller.setError(studyUnavailableMessage);
              if (mounted) setState(() => _quizToolbarSpinning = false);
              return false;
            }
            setOpenAction(
              () => _openStudyWithLauncher(
                studyId: saved.id,
                installed: installed,
                session: session,
                note: latest,
                generation: generation,
                isCurrent: isCurrent,
              ),
            );
            controller.setConcluded(
              studyTitle: saved.title.trim().isEmpty
                  ? (catalog.title ?? latest.title ?? 'Study')
                  : saved.title,
              stageText: readyStage,
            );
            if (mounted) setState(() => _quizToolbarSpinning = false);
            return true;
          } on ApiError catch (error) {
            if (!isCurrent()) return false;
            if (error.status == 401 ||
                error.status == 403 ||
                error.status == 404) {
              await workspace.store.clearPreparedStudyReference(
                latest.id,
                accountId: ownerId,
                serverNoteId: latest.serverNoteId!,
                studyId: existingStudyId,
              );
              if (isCurrent()) controller.setError(studyUnavailableMessage);
            } else {
              controller.setError(prepareFailedMessage);
            }
            if (mounted) setState(() => _quizToolbarSpinning = false);
            return false;
          } on Object {
            if (isCurrent()) controller.setError(prepareFailedMessage);
            if (mounted) setState(() => _quizToolbarSpinning = false);
            return false;
          }
        },
        openFailedMessage: openFailedMessage,
      );
      return;
    }

    PreparedCertificationNoteSourceCatalog catalog;
    try {
      catalog = await service.readNoteSourceCatalog(latest.serverNoteId!);
    } on ApiError catch (error) {
      if (!isCurrent()) return;
      _showMessage(
        error.status == 401 || error.status == 403 || error.status == 404
            ? studyUnavailableMessage
            : prepareFailedMessage,
      );
      return;
    }
    if (!isCurrent()) return;
    if (catalog.revision != latest.serverRevision) {
      _showMessage(requiresSyncMessage);
      return;
    }
    final options = await _quizSources(catalog, workspace.store);
    if (!isCurrent()) return;
    if (options.isEmpty) {
      _showMessage(noEligibleSourceMessage);
      return;
    }
    if (mounted) setState(() => _quizToolbarSpinning = false);
    final choice = await _chooseQuizSources(
      latest,
      catalog.title,
      sourceLimitMessage,
      options,
    );
    if (!isCurrent() || choice == null) return;
    if (mounted) setState(() => _quizToolbarSpinning = true);

    await _runPreparedQuizModalFlow(
      isContinue: false,
      initialStage: preparingSourcesStage,
      isCurrent: isCurrent,
      work: (controller, setOpenAction) async {
        try {
          await handler.autosave.flush();
          if (!isCurrent()) return false;
          final current = await workspace.store.load(latest.id);
          if (!isCurrent()) return false;
          if (current == null ||
              current.syncState != LocalSyncState.synced ||
              current.accountId != ownerId ||
              current.serverRevision != latest.serverRevision ||
              current.serverNoteId != latest.serverNoteId) {
            controller.setError(requiresSyncMessage);
            return false;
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
            if (!isCurrent()) return false;
            final fileId = await service.prepareAttachmentSource(
              fileId: option.fileId!,
              attachment: attachment,
              bytes: bytes,
              isCurrent: isCurrent,
            );
            if (!isCurrent()) return false;
            selectedSources.add(
              PreparedCertificationSource(kind: 'file', fileId: fileId),
            );
          }
          if (!isCurrent()) return false;
          controller.setStage(creatingStudyStage);
          final study = await service.create(
            noteId: current.serverNoteId!,
            title: choice.title,
            expectedRevision: catalog.revision,
            sources: selectedSources,
            config: choice.config,
          );
          if (!isCurrent()) return false;
          await workspace.store.savePreparedStudyReference(
            current.id,
            accountId: ownerId,
            serverNoteId: current.serverNoteId!,
            serverRevision: catalog.revision,
            studyId: study.id,
          );
          if (!isCurrent()) return false;
          final withStudy = await workspace.store.load(current.id);
          if (!isCurrent()) return false;
          if (mounted && withStudy != null) setState(() => _note = withStudy);
          final saved = await service.read(study.id);
          if (!isCurrent()) return false;
          if (!CertificationsHandoffLauncher.isCanonicalStudyId(saved.id) ||
              saved.config?.language != choice.config.language ||
              saved.config?.count != choice.config.count) {
            throw const PreparedCertificationPersistenceException();
          }
          final returnNote =
              withStudy ?? await workspace.store.load(current.id);
          if (!isCurrent() || returnNote == null) return false;
          setOpenAction(
            () => _openStudyWithLauncher(
              studyId: saved.id,
              installed: installed,
              session: session,
              note: returnNote,
              generation: generation,
              isCurrent: isCurrent,
            ),
          );
          controller.setConcluded(
            studyTitle: saved.title.trim().isEmpty ? choice.title : saved.title,
            stageText: readyStage,
          );
          if (mounted) setState(() => _quizToolbarSpinning = false);
          return true;
        } on Object {
          if (isCurrent()) controller.setError(prepareFailedMessage);
          if (mounted) setState(() => _quizToolbarSpinning = false);
          return false;
        }
      },
      openFailedMessage: openFailedMessage,
    );
  }

  Future<void> _runPreparedQuizModalFlow({
    required bool isContinue,
    required String initialStage,
    required bool Function() isCurrent,
    required Future<bool> Function(
      QuizHandoffController controller,
      void Function(Future<void> Function() action) setOpenAction,
    )
    work,
    required String openFailedMessage,
  }) async {
    if (!mounted || !isCurrent()) return;
    final controller = QuizHandoffController(
      isContinue: isContinue,
      initialStage: initialStage,
    );
    Future<void> Function()? openAction;
    BuildContext? dialogContext;

    void closeDialog() {
      final ctx = dialogContext;
      dialogContext = null;
      if (ctx != null && ctx.mounted) {
        Navigator.of(ctx).pop();
      }
    }

    final strings = QuizHandoffStrings.of(context);
    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.transparent,
      builder: (ctx) {
        dialogContext = ctx;
        return QuizHandoffDialog(
          controller: controller,
          strings: strings,
          onClose: closeDialog,
          onOpen: () async {
            final action = openAction;
            if (action == null || !isCurrent()) {
              closeDialog();
              return;
            }
            controller.setOpening(true);
            try {
              await action();
              closeDialog();
            } on Object {
              if (isCurrent()) {
                controller.setError(openFailedMessage);
              } else {
                closeDialog();
              }
            }
          },
        );
      },
    );

    try {
      final ready = await work(controller, (action) => openAction = action);
      if (!isCurrent()) {
        closeDialog();
      } else if (!ready && controller.phase == QuizHandoffPhase.preparing) {
        closeDialog();
      }
      await dialogFuture;
    } finally {
      dialogContext = null;
      controller.dispose();
    }
  }

  Future<void> _openStudyWithLauncher({
    required String studyId,
    required InstalledAccount? installed,
    required NativeSession? session,
    required LocalNote note,
    required int generation,
    required bool Function() isCurrent,
  }) async {
    final launcher =
        widget.certificationsLauncherForTesting ??
        CertificationsHandoffLauncher();
    final result = await launcher.openStudy(
      studyId: studyId,
      session: session,
      installed: installed,
      isCurrent: isCurrent,
      launchBrowserFallback: (session != null && installed != null)
          ? () => _continueInBrowser(
              studyId,
              session,
              installed: installed,
              note: note,
              generation: generation,
              isCurrent: isCurrent,
            )
          : null,
    );
    if (!isCurrent()) return;
    if (result.launchedNativeApp && session != null && installed != null) {
      _armPendingQuizReturn(
        studyId,
        session,
        installed: installed,
        note: note,
        generation: generation,
      );
    }
  }

  void _armPendingQuizReturn(
    String studyId,
    NativeSession session, {
    required InstalledAccount installed,
    required LocalNote note,
    required int generation,
  }) {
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
      final launcher =
          widget.certificationsLauncherForTesting ??
          CertificationsHandoffLauncher();
      final opened = await launcher.openBrowserContinuation(handoff.launchUri);
      if (!opened) throw StateError('browser launch was not accepted');
      if (isCurrent()) {
        _armPendingQuizReturn(
          studyId,
          session,
          installed: installed,
          note: note,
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
    if (!mounted) return null;
    final scope = AppScope.of(context);
    final client = _ownerHttpClient(scope);
    if (!mounted ||
        note == null ||
        client == null ||
        !_ownerMatchesCurrent(note)) {
      return null;
    }
    return QuizCardService(
      ApiAdapter(client: client, base: scope.service.api.base),
    ).readOwnerSummary(quizId);
  }

  bool _hasTrustedOwnerSession() {
    if (!mounted) return false;
    final installed = _installed;
    if (installed != null) {
      return _ownerMatchesInstalled(_note, installed, installed.activeSession);
    }
    return _ownerMatchesCurrent(_note);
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
        _sameOpenNote(noteBefore) &&
        identical(installed, _installed) &&
        identical(session, installed.activeSession) &&
        identical(workspace, AppScope.of(context).workspace) &&
        _ownerMatchesInstalled(_note!, installed, session);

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
    context.go('${widget.workspacePath}/${Uri.encodeComponent(target.id)}');
  }

  Future<void> _openContentJobs() async {
    final scope = AppScope.of(context);
    final access = widget.contentJobsForTesting ?? scope.contentJobsAccess;
    final handler = _handler;
    final note = _note;
    final installed = _installed;
    final browserAccount = installed == null ? _browserAccount : null;
    final session = installed?.activeSession;
    final browserRev = browserAccount?.sessionRevision;
    final workspace = scope.workspace;
    final ownerId = _activeLocalOwnerId();
    final client = _ownerHttpClient(scope);
    final generation = _openGeneration;
    if (access == null ||
        !access.service.enabled ||
        handler == null ||
        note == null ||
        workspace == null ||
        ownerId == null ||
        client == null ||
        (installed == null && browserAccount == null) ||
        (installed != null && session == null) ||
        !_hasTrustedOwnerSession()) {
      return;
    }
    bool isCurrent() =>
        mounted &&
        generation == _openGeneration &&
        identical(handler, _handler) &&
        _sameOpenNote(note) &&
        identical(workspace, AppScope.of(context).workspace) &&
        (installed != null
            ? session != null &&
                  identical(installed, _installed) &&
                  identical(session, installed.activeSession) &&
                  _ownerMatchesInstalled(_note!, installed, session)
            : browserAccount != null &&
                  identical(browserAccount, _browserAccount) &&
                  browserAccount.signedIn &&
                  browserAccount.sessionRevision == browserRev &&
                  _ownerMatchesCurrent(_note!, browserAccount: browserAccount));

    if (!isCurrent()) return;
    await handler.autosave.flush();
    if (!isCurrent() || handler.saveState.value != SaveState.saved) return;
    final snapshot = await workspace.loadNoteForAccount(note.id, ownerId);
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
              client: client,
              base: scope.service.api.base,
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
                      trustedAccountId: snapshot.accountId ?? ownerId,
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
          myNotesPath: widget.workspacePath == AccountService.myNotesPath
              ? widget.workspacePath
              : null,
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
    if (installed != null) {
      final session = installed.activeSession;
      if (!_ownerMatchesInstalled(note, installed, session)) {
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
        _reportsSourceBrowserAccount = null;
        _reportsSourceAccountId = accountId;
      }
      return _reportsSource;
    }
    final acct = _browserAccount;
    if (acct == null || !_ownerMatchesCurrent(note, browserAccount: acct)) {
      return null;
    }
    final accountId = note.accountId ?? acct.userUuidId;
    if (_reportsSource == null ||
        !identical(_reportsSourceBrowserAccount, acct) ||
        _reportsSourceAccountId != accountId) {
      _reportsSource = ReportsEmbedSource(
        api: ReportsApiAdapter(
          headersProvider: ({required bool mutation}) async =>
              ReportsApiAdapter.browserSessionHeaders(mutation: mutation),
          client: createReportsHttpClient(),
        ),
        hasStoredViewerSession: () async =>
            acct.signedIn && acct.userUuidId == accountId,
      );
      _reportsSourceInstalled = null;
      _reportsSourceSession = null;
      _reportsSourceBrowserAccount = acct;
      _reportsSourceAccountId = accountId;
    }
    return _reportsSource;
  }

  Future<TaskSummary?> _loadTaskCard(String taskId) async {
    final note = _note;
    final scope = mounted ? AppScope.of(context) : null;
    final client = scope != null ? _ownerHttpClient(scope) : null;
    if (!mounted ||
        note == null ||
        scope == null ||
        client == null ||
        !_ownerMatchesCurrent(note)) {
      return null;
    }
    final service = TaskCardService(
      ApiAdapter(client: client, base: scope.service.api.base),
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
    final scope = mounted ? AppScope.of(context) : null;
    final client = scope != null ? _ownerHttpClient(scope) : null;
    if (!mounted ||
        note == null ||
        scope == null ||
        client == null ||
        !_ownerMatchesCurrent(note)) {
      throw StateError('The task belongs to another session.');
    }
    return TaskCardService(
      ApiAdapter(client: client, base: scope.service.api.base),
    ).updateTask(taskId, changes);
  }

  Future<void> _extractAiTasksFromNoteText(
    BuildContext dialogContext,
    String selectionText,
  ) async {
    final note = _note;
    final scope = mounted ? AppScope.of(context) : null;
    final client = scope != null ? _ownerHttpClient(scope) : null;
    final trimmed = selectionText.trim();
    if (!mounted ||
        note == null ||
        scope == null ||
        client == null ||
        !_ownerMatchesCurrent(note)) {
      return;
    }
    if (trimmed.isEmpty) {
      showAppToast(dialogContext, context.tr('tasksAiNoTextSelected'));
      return;
    }
    final service = TaskCardService(
      ApiAdapter(client: client, base: scope.service.api.base),
    );
    await showAiTaskExtractDialog(
      dialogContext,
      service: service,
      initialText: trimmed,
      sourceNoteId: note.id,
    );
  }

  Future<void> _deleteTaskCard(String cardId, String taskId) async {
    final note = _note;
    final scope = mounted ? AppScope.of(context) : null;
    final client = scope != null ? _ownerHttpClient(scope) : null;
    final handler = _handler;
    if (!mounted ||
        note == null ||
        scope == null ||
        client == null ||
        !_ownerMatchesCurrent(note)) {
      throw StateError('The task belongs to another session.');
    }
    await TaskCardService(
      ApiAdapter(client: client, base: scope.service.api.base),
    ).deleteTask(taskId, isInstant: false);
    if (!mounted || handler == null || handler.isDisposed) return;
    if (handler.document is PaperDocument) {
      handler.apply(
        HistoryCommand(CommandKind.remove),
        (rules, doc) => rules.remove(doc, [cardId]),
      );
    }
  }

  Future<List<QuizSourceOption>> _quizSources(
    PreparedCertificationNoteSourceCatalog catalog,
    LocalNoteStore store,
  ) async {
    final options = <QuizSourceOption>[];
    for (final source in catalog.noteSources) {
      final original = source.kind == 'note_original';
      options.add(
        QuizSourceOption(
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
        QuizSourceOption(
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
      List<QuizSourceOption> sources,
    })?
  >
  _chooseQuizSources(
    LocalNote note,
    String? serverTitle,
    String sourceLimitMessage,
    List<QuizSourceOption> options,
  ) {
    final noteTitle = (serverTitle ?? note.title ?? '').trim().isEmpty
        ? context.tr('untitledNote')
        : (serverTitle ?? note.title ?? '').trim();
    final repLabel = context.tr(
      note.schema.family == DocumentFamily.typed
          ? 'publishTyped'
          : 'publishOriginal',
    );
    final strings = QuizSourceDialogStrings.of(context);
    return showAppDialog<
      ({
        String title,
        PreparedCertificationConfig config,
        List<QuizSourceOption> sources,
      })
    >(
      context,
      (_) => QuizSourceSelectorDialog(
        noteTitle: noteTitle,
        representationLabel: repLabel,
        initialStudyTitle: serverTitle ?? note.title ?? 'Study',
        sourceLimitMessage: sourceLimitMessage,
        options: options,
        strings: strings,
      ),
    );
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
    await handler.flushAll();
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
    final browserAccount = installed == null ? _browserAccount : null;
    final browserRev = browserAccount?.sessionRevision;
    final ownerId = _activeLocalOwnerId();
    final ownerClient = _ownerHttpClient(scope);
    final reportsSource = _reportsSourceFor(note, installed);
    final hasOwner =
        ownerClient != null &&
        _ownerMatchesCurrent(
          note,
          installed: installed,
          session: exportSession,
          browserAccount: browserAccount,
        );
    final taskCards = hasOwner
        ? TaskCardService(
            ApiAdapter(client: ownerClient, base: scope.service.api.base),
          )
        : null;
    final quizCards = hasOwner
        ? QuizCardService(
            ApiAdapter(client: ownerClient, base: scope.service.api.base),
          )
        : null;
    bool exportQuizScopeIsCurrent() {
      if (!mounted ||
          _openGeneration != exportGeneration ||
          _note?.id != note.id) {
        return false;
      }
      if (installed != null) {
        return identical(_installed, installed) &&
            identical(installed.activeSession, exportSession) &&
            _ownerMatchesInstalled(_note, installed, exportSession);
      }
      return browserAccount != null &&
          identical(_browserAccount, browserAccount) &&
          browserAccount.signedIn &&
          browserAccount.sessionRevision == browserRev &&
          _ownerMatchesCurrent(_note, browserAccount: browserAccount);
    }

    final language = scope.preferences.locale;
    final export = ExportHandler(
      note: note,
      store: workspace.store,
      untitledTitle: context.tr('untitledNote'),
      loadReportsEmbed: reportsSource == null
          ? null
          : (item) async {
              if (!hasOwner || ownerId == null) {
                return const ReportsEmbedData(
                  state: ReportsEmbedState.signInRequired,
                  reference: null,
                );
              }
              return reportsSource.loadDocument(
                item,
                trustedAccountId: note.accountId ?? ownerId,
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
    _cancelAutoSyncTimer();
    _pendingQuizReturn = null;
    _activeExport?.invalidate();
    _activeExport = null;
    WidgetsBinding.instance.removeObserver(this);
    _detachAutosaveListener();
    _reportsOwnerScopeRevision.dispose();
    _cancelAutoSyncTimer();
    _cancelInboundPollTimer();
    _installed?.removeListener(_accountChanged);
    _browserAccount?.removeListener(_accountChanged);
    _observedCloudStore?.conflictsRevision.removeListener(
      _cloudConflictChanged,
    );
    _observedCloudStore?.remoteSyncRevision.removeListener(_onCloudRemoteSync);
    _titleController.dispose();
    _titleFocus.dispose();
    final handler = _handler;
    final heldIn = _heldIn;
    _heldIn = null;
    // Keep the last edit, unless the note was explicitly deleted everywhere.
    if (handler == null) {
      heldIn?.release(widget.noteId);
    } else if (_deleted) {
      handler.autosave.dispose();
      heldIn?.release(widget.noteId);
    } else {
      handler.flushAll().whenComplete(() {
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
    return ListenableBuilder(
      listenable: scope.preferences,
      builder: (context, _) => PopScope(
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

                                final cloudStore =
                                    workspace?.store is WebCloudNoteStore
                                    ? workspace!.store as WebCloudNoteStore
                                    : null;
                                final overflowEntries = <AppMenuEntry>[
                                  if (workspace != null && note != null)
                                    AppMenuEntry(
                                      key: const Key('editor-project'),
                                      label: cloudStore != null
                                          ? context.tr('assignGroupAndTags')
                                          : workspace.catalog.projects[workspace
                                                    .catalog
                                                    .projectForNote(note.id)] ??
                                                context.tr('setProject'),
                                      icon: AppIcons.project,
                                      onSelected: () async {
                                        if (cloudStore != null) {
                                          await _showWebGroupAndTagsDialog(
                                            context,
                                            cloudStore,
                                            note,
                                          );
                                        } else {
                                          await showNoteProjectDialog(
                                            context,
                                            workspace: workspace,
                                            note: note,
                                            onUpdated: () {
                                              if (mounted) setState(() {});
                                            },
                                          );
                                        }
                                      },
                                    ),
                                  if (cloudStore != null && note != null) ...[
                                    if (cloudStore.isPublished(note.id)) ...[
                                      AppMenuEntry(
                                        key: const Key(
                                          'editor-web-update-published',
                                        ),
                                        label: context.tr('updatePublished'),
                                        icon: AppIcons.upload,
                                        onSelected: () => _publishWebNote(
                                          cloudStore,
                                          note,
                                          updating: true,
                                        ),
                                      ),
                                      AppMenuEntry(
                                        key: const Key('editor-web-publish'),
                                        label: context.tr('unpublish'),
                                        icon: AppIcons.lock,
                                        onSelected: () => _unpublishWebNote(
                                          cloudStore,
                                          note,
                                        ),
                                      ),
                                    ] else
                                      AppMenuEntry(
                                        key: const Key('editor-web-publish'),
                                        label: context.tr('publish'),
                                        icon: AppIcons.openIn,
                                        onSelected: () => _publishWebNote(
                                          cloudStore,
                                          note,
                                          updating: false,
                                        ),
                                      ),
                                    AppMenuEntry(
                                      key: const Key('editor-web-delete'),
                                      label: context.tr('delete'),
                                      icon: AppIcons.delete,
                                      onSelected: () => _deleteWebNote(
                                        cloudStore,
                                        workspace!,
                                        note,
                                      ),
                                    ),
                                  ],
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
                                          _note?.id ==
                                              _originalRepresentation!.id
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
                                  if (note != null &&
                                      (_installed != null ||
                                          _browserAccount != null))
                                    AppMenuEntry(
                                      key: const Key('editor-sync-menu'),
                                      label: _hasTrustedOwnerSession()
                                          ? context.tr('syncNow')
                                          : context.tr('signInToSync'),
                                      icon: AppIcons.cloud,
                                      onSelected: _syncing
                                          ? null
                                          : () {
                                              trackChoice(
                                                context,
                                                'workspace.note.sync',
                                                _hasTrustedOwnerSession()
                                                    ? 'sync'
                                                    : 'sign_in',
                                              );
                                              _syncNote();
                                            },
                                    ),
                                  if (_isAutoSyncEligible(workspace, note))
                                    AppMenuEntry(
                                      key: const Key('editor-auto-sync-menu'),
                                      label: context.tr('autoSync'),
                                      icon: AppIcons.cloud,
                                      checked: note?.autoSyncEnabled ?? false,
                                      onSelected: () => _toggleAutoSync(
                                        !(note?.autoSyncEnabled ?? false),
                                      ),
                                    ),
                                ];

                                final backControl = track(
                                  'workspace.note.back',
                                  useCompactActions
                                      ? AppIconButton.navigation(
                                          key: const Key('editor-back'),
                                          icon: AppIcons.chevronLeft,
                                          label: context.tr(
                                            widget.backLabelKey,
                                          ),
                                          onPressed: () async {
                                            await _handler?.flushAll();
                                            if (context.mounted) {
                                              context.go(widget.workspacePath);
                                            }
                                          },
                                        )
                                      : AppButton.subtle(
                                          key: const Key('editor-back'),
                                          label: context.tr(
                                            widget.backLabelKey,
                                          ),
                                          icon: AppIcons.chevronLeft,
                                          onPressed: () async {
                                            await _handler?.flushAll();
                                            if (context.mounted) {
                                              context.go(widget.workspacePath);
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
                                          key: const Key(
                                            'editor-view-original',
                                          ),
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
                                  if (workspace != null &&
                                      Features(workspace.profile).isAvailable(
                                        Feature.quizPreparation,
                                      )) ...[
                                    track(
                                      'workspace.note.prepare_quiz',
                                      QuizPrepareToolbarButton(
                                        key: const Key('editor-prepare-quiz'),
                                        compact: useCompactActions,
                                        busy: _preparingQuiz,
                                        animateSpinner: _quizToolbarSpinning,
                                        isContinue:
                                            _note?.preparedStudyId != null,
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
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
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
                  if (note != null &&
                      workspace?.store is WebCloudNoteStore &&
                      (workspace!.store as WebCloudNoteStore).conflictFor(
                            note.id,
                          ) !=
                          null)
                    _buildWebConflictBanner(
                      context,
                      workspace.store as WebCloudNoteStore,
                      note,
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
                            key: ValueKey(
                              'note-screen-${widget.noteId}-$_editorGeneration',
                            ),
                            handler: handler,
                            status: EditorSyncStatusPill(
                              saveState: handler.saveState,
                              onRetrySave: handler.retrySave,
                              snapshot: SyncStatusSnapshot(
                                noteSyncState: note.syncState,
                                isWebCloud:
                                    workspace.store is WebCloudNoteStore,
                                hasWebConflict:
                                    workspace.store is WebCloudNoteStore &&
                                    (workspace.store as WebCloudNoteStore)
                                            .conflictFor(note.id) !=
                                        null,
                                syncing: _syncing,
                                canSync: _hasTrustedOwnerSession(),
                                autoSyncAvailable: _isAutoSyncEligible(
                                  workspace,
                                  note,
                                ),
                                autoSyncEnabled: note.autoSyncEnabled,
                                cloudRevision: note.serverRevision,
                                conflictPolicy:
                                    scope.preferences.syncConflictPolicy,
                                canDeleteEverywhere: _canDeleteEverywhere(
                                  workspace,
                                  note,
                                ),
                              ),
                              onSyncNow: _syncNote,
                              onAutoSyncChanged:
                                  _isAutoSyncEligible(workspace, note)
                                  ? _toggleAutoSync
                                  : null,
                              onConflictPolicyChanged: (policy) =>
                                  unawaited(_setConflictPolicy(policy)),
                              onDeleteEverywhere:
                                  _canDeleteEverywhere(workspace, note)
                                  ? () => unawaited(
                                      _deleteEverywhere(workspace, note),
                                    )
                                  : null,
                            ),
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
                                : (note.accountId ?? _activeLocalOwnerId()),
                            reportsLanguage: scope.preferences.locale,
                            onAddReport:
                                reportsSource != null &&
                                    _hasTrustedOwnerSession()
                                ? _addReportsCard
                                : null,
                            onAddTaskCard: _hasTrustedOwnerSession()
                                ? _addTaskCard
                                : null,
                            onExtractAiTasks: _hasTrustedOwnerSession()
                                ? _extractAiTasksFromNoteText
                                : null,
                            onCreateReport:
                                reportsSource != null &&
                                    _hasTrustedOwnerSession()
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
                            deleteTaskCard: _hasTrustedOwnerSession()
                                ? _deleteTaskCard
                                : null,
                            autoSyncAvailable: _isAutoSyncEligible(
                              workspace,
                              note,
                            ),
                            autoSyncEnabled: note.autoSyncEnabled,
                            onAutoSyncChanged:
                                _isAutoSyncEligible(workspace, note)
                                ? _toggleAutoSync
                                : null,
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWebConflictBanner(
    BuildContext bannerContext,
    WebCloudNoteStore cloudStore,
    LocalNote note,
  ) {
    final c = bannerContext.colors;
    final conflict = cloudStore.conflictFor(note.id)!;
    final serverRev = conflict.serverRevision?.toString() ?? '?';
    return Container(
      key: const Key('editor-cloud-conflict-banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: c.warning.withValues(alpha: 0.14),
        border: Border(bottom: BorderSide(color: c.warning)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          AppIcon(AppIcons.alertTriangle, size: 18, color: c.warning),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  bannerContext.tr('cloudConflictTitle'),
                  style: Theme.of(bannerContext).textTheme.labelLarge,
                ),
                Text(
                  bannerContext.tr('cloudConflictBody', {
                    'serverRevision': serverRev,
                  }),
                  style: Theme.of(bannerContext).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          AppButton.subtle(
            key: const Key('editor-conflict-reload'),
            label: bannerContext.tr('reloadCloudCopy'),
            onPressed: () async {
              final reloaded = await cloudStore.reloadNoteFromCloud(note.id);
              if (!mounted || reloaded == null) return;
              await _reloadEditorNoteInPlace(reloaded);
            },
          ),
          AppButton.primary(
            key: const Key('editor-conflict-overwrite'),
            label: bannerContext.tr('overwriteCloudCopy'),
            onPressed: () async {
              final saved = await cloudStore.overwriteCloudNote(note.id);
              if (!mounted) return;
              setState(() => _note = saved);
              showAppToast(context, context.tr('stateSynced'));
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showWebGroupAndTagsDialog(
    BuildContext hostContext,
    WebCloudNoteStore cloudStore,
    LocalNote note,
  ) async {
    List<CloudProject> projects = const [];
    try {
      projects = await cloudStore.myNotes.listProjects();
    } on Object {
      projects = const [];
    }
    if (!hostContext.mounted) return;
    await showAppDialog<void>(
      hostContext,
      (_) => _WebGroupTagsDialog(
        cloudStore: cloudStore,
        note: note,
        initialProjects: projects,
        onSaved: () {
          if (mounted) {
            showAppToast(context, context.tr('stateSynced'));
            setState(() {});
          }
        },
      ),
    );
  }

  Future<void> _unpublishWebNote(
    WebCloudNoteStore cloudStore,
    LocalNote note,
  ) async {
    final serverId = note.serverNoteId;
    if (serverId == null) return;
    try {
      await _handler?.flushAll();
      final pub = await cloudStore.myNotes.getPublication(serverId);
      final pubRev = (pub?['revision'] as num?)?.toInt() ?? 0;
      await cloudStore.myNotes.unpublishNote(
        serverId,
        publicationRevision: pubRev,
      );
      await cloudStore.reloadNoteFromCloud(note.id);
      if (mounted) {
        showAppToast(context, context.tr('notePrivate'));
        setState(() {});
      }
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<void> _publishWebNote(
    WebCloudNoteStore cloudStore,
    LocalNote note, {
    required bool updating,
  }) async {
    final serverId = note.serverNoteId;
    if (serverId == null) return;
    try {
      await _handler?.flushAll();
      final pub = await cloudStore.myNotes.getPublication(serverId);
      final pubRev = (pub?['revision'] as num?)?.toInt() ?? 0;
      final detail = await cloudStore.myNotes.detail(serverId);
      if (detail.revisionIds.isEmpty) {
        if (mounted) {
          showAppToast(
            context,
            context.tr('cloudFailed'),
            tone: AppToastTone.warning,
          );
        }
        return;
      }
      if (!mounted) return;
      final payload = publicationUpdatePayload(
        publication: pub,
        latestRevisions: detail.revisionIds,
        fallbackLanguage: AppScope.of(context).preferences.locale,
        updating: updating,
      );
      await cloudStore.myNotes.publishNote(
        serverId,
        publicationRevision: pubRev,
        language: payload.language,
        representations: payload.representations,
      );
      await cloudStore.reloadNoteFromCloud(note.id);
      if (mounted) {
        showAppToast(
          context,
          context.tr(updating ? 'statePublishedUpdated' : 'statePublished'),
        );
        setState(() {});
      }
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    }
  }

  Future<void> _deleteEverywhere(
    LocalWorkspace workspace,
    LocalNote note,
  ) async {
    if (workspace.store is WebCloudNoteStore) {
      await _deleteWebNote(
        workspace.store as WebCloudNoteStore,
        workspace,
        note,
      );
      return;
    }
    final installed = _installed;
    if (installed == null ||
        !installed.signedIn ||
        installed.userUuidId.isEmpty) {
      return;
    }
    final ok = await showAppDialog<bool>(
      context,
      (dialogContext) => AppDialog(
        title: dialogContext.tr('deleteEverywhere'),
        content: Text(dialogContext.tr('deleteEverywhereText')),
        actions: [
          AppButton.subtle(
            key: const Key('delete-cancel'),
            label: dialogContext.tr('cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          AppButton.danger(
            key: const Key('delete-confirm'),
            label: dialogContext.tr('delete'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _cancelAutoSyncTimer();
    _cancelInboundPollTimer();
    setState(() => _syncing = true);
    try {
      await NoteSyncService(
        store: workspace.store,
        api: ApiAdapter(client: SessionClient(installed, installed.client)),
      ).deleteEverywhere(note.id, accountId: installed.userUuidId);
      _deleted = true;
      final saver = _handler?.autosave;
      if (saver is NoteAutosave) saver.cancelPending();
      if (mounted) context.go(widget.workspacePath);
    } on Object catch (error) {
      if (!mounted) return;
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

  Future<void> _deleteWebNote(
    WebCloudNoteStore cloudStore,
    LocalWorkspace workspace,
    LocalNote note,
  ) async {
    final confirm = await showAppDialog<bool>(
      context,
      (dialogContext) => AppDialog(
        title: dialogContext.tr('deleteEverywhere'),
        content: Text(dialogContext.tr('deleteEverywhereText')),
        actions: [
          AppButton.subtle(
            key: const Key('delete-cancel'),
            label: dialogContext.tr('cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
          ),
          AppButton.danger(
            key: const Key('delete-confirm'),
            label: dialogContext.tr('delete'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    _cancelAutoSyncTimer();
    _cancelInboundPollTimer();
    setState(() => _syncing = true);
    try {
      await cloudStore.deleteNote(note.id);
      _deleted = true;
      final saver = _handler?.autosave;
      if (saver is NoteAutosave) saver.cancelPending();
      if (mounted) context.go(widget.workspacePath);
    } on MyNotesError catch (e) {
      if (mounted) {
        showAppToast(
          context,
          e.message ?? context.tr('cloudFailed'),
          tone: AppToastTone.danger,
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }
}

final class _WebGroupTagsDialog extends StatefulWidget {
  const _WebGroupTagsDialog({
    required this.cloudStore,
    required this.note,
    required this.initialProjects,
    required this.onSaved,
  });

  final WebCloudNoteStore cloudStore;
  final LocalNote note;
  final List<CloudProject> initialProjects;
  final VoidCallback onSaved;

  @override
  State<_WebGroupTagsDialog> createState() => _WebGroupTagsDialogState();
}

class _WebGroupTagsDialogState extends State<_WebGroupTagsDialog> {
  final TextEditingController _tagController = TextEditingController();
  final TextEditingController _newGroupController = TextEditingController();
  late List<CloudProject> _projects = List<CloudProject>.of(
    widget.initialProjects,
  );
  late String? _selectedProjectId = widget.cloudStore
      .projectIdsFor(widget.note.id)
      .firstOrNull;
  late final List<String> _tags = List<String>.of(
    widget.cloudStore.tagsFor(widget.note.id),
  );
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _tagController.dispose();
    _newGroupController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.tr('assignGroupAndTags')),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String?>(
              key: const Key('editor-group-select'),
              initialValue: _projects.any((p) => p.id == _selectedProjectId)
                  ? _selectedProjectId
                  : null,
              decoration: InputDecoration(labelText: context.tr('navGroups')),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(context.tr('noGroup')),
                ),
                for (final p in _projects)
                  DropdownMenuItem<String?>(value: p.id, child: Text(p.name)),
              ],
              onChanged: _busy
                  ? null
                  : (v) => setState(() => _selectedProjectId = v),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('editor-new-group-input'),
                    controller: _newGroupController,
                    decoration: InputDecoration(
                      hintText: context.tr('groupNameHint'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AppButton.subtle(
                  key: const Key('editor-create-group-btn'),
                  label: context.tr('createGroup'),
                  onPressed: _busy
                      ? null
                      : () async {
                          final name = _newGroupController.text.trim();
                          if (name.isEmpty) return;
                          setState(() {
                            _busy = true;
                            _error = null;
                          });
                          try {
                            final created = await widget.cloudStore.myNotes
                                .createProject(name);
                            _newGroupController.clear();
                            if (mounted) {
                              setState(() {
                                _projects = [..._projects, created];
                                _selectedProjectId = created.id;
                              });
                            }
                          } on MyNotesError catch (e) {
                            if (mounted) {
                              setState(() => _error = e.message ?? 'Error');
                            }
                          } finally {
                            if (mounted) setState(() => _busy = false);
                          }
                        },
                ),
              ],
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in _tags)
                  Chip(
                    label: Text(t),
                    onDeleted: _busy
                        ? null
                        : () => setState(() => _tags.remove(t)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('editor-add-tag-input'),
                    controller: _tagController,
                    decoration: InputDecoration(
                      hintText: context.tr('addTagHint'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AppButton.subtle(
                  key: const Key('editor-add-tag-btn'),
                  label: '+',
                  onPressed: _busy
                      ? null
                      : () {
                          final clean = _tagController.text
                              .trim()
                              .toLowerCase();
                          if (clean.isEmpty || _tags.contains(clean)) return;
                          setState(() {
                            _tags.add(clean);
                            _tagController.clear();
                          });
                        },
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: TextStyle(color: context.colors.danger)),
            ],
          ],
        ),
      ),
      actions: [
        AppButton.subtle(
          label: context.tr('cancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
        ),
        AppButton.primary(
          key: const Key('editor-group-tags-save'),
          label: context.tr('save'),
          onPressed: _busy
              ? null
              : () async {
                  setState(() {
                    _busy = true;
                    _error = null;
                  });
                  try {
                    await widget.cloudStore.saveTagsAndGroup(
                      widget.note.id,
                      tags: _tags,
                      projectId: _selectedProjectId,
                    );
                    if (context.mounted) Navigator.of(context).pop();
                    widget.onSaved();
                  } on Object catch (e) {
                    if (mounted) setState(() => _error = '$e');
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
        ),
      ],
    );
  }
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
