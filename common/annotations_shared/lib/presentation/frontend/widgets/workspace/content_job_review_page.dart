import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart'
    show ValueListenable, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/platform_profile.dart';
import '../../../../dal/local/in_app_clipboard_fallback.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../domain/services/content_job_service.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import 'ask_cortex_web_widgets.dart';

final class ContentJobReviewAccess {
  const ContentJobReviewAccess({required this.service});

  final ContentJobService service;
}

/// The optional content-job review surface. The host supplies an enabled
/// service only from an explicitly released runtime; the service itself stays
/// off by default.
class ContentJobReviewPage extends StatefulWidget {
  const ContentJobReviewPage({
    super.key,
    required this.noteId,
    required this.service,
    required this.isOwnerScopeCurrent,
    required this.ownerScopeRevision,
    required this.expectedOwnerScopeRevision,
    required this.insertText,
    this.pickFiles,
    this.readFileForTesting,
    this.fileLengthForTesting,
    this.noteContext,
    this.prepareNoteSnapshot,
    this.noteResources = const [],
    this.allowInsertion = true,
    this.webPresentation = true,
    this.useWebShell = kIsWeb,
    this.myNotesPath,
  });

  final String noteId;
  final Map<String, Object?>? noteContext;
  final Future<ContentJobSelectedFile> Function()? prepareNoteSnapshot;
  final List<ContentJobSelectedFile> noteResources;
  final bool allowInsertion;
  final bool webPresentation;
  final bool useWebShell;
  final String? myNotesPath;
  final ContentJobService service;
  final bool Function() isOwnerScopeCurrent;
  final ValueListenable<int> ownerScopeRevision;
  final int expectedOwnerScopeRevision;
  final Future<bool> Function(String jobId, String text) insertText;
  final Future<List<fs.XFile>> Function()? pickFiles;

  /// Lets widget tests supply bytes without invoking the platform file API.
  @visibleForTesting
  final Future<List<int>> Function(fs.XFile file)? readFileForTesting;

  @visibleForTesting
  final Future<int> Function(fs.XFile file)? fileLengthForTesting;

  @override
  State<ContentJobReviewPage> createState() => _ContentJobReviewPageState();
}

class _ContentJobReviewPageState extends State<ContentJobReviewPage> {
  ContentJobReviewState _state = const ContentJobReviewState();
  ContentJobKind _kind = ContentJobKind.extraction;
  List<ContentJobSelectedFile> _selected = const [];
  String? _status;
  String? _error;
  final _question = TextEditingController();
  bool _consent = false;
  ContentJobSelectedFile? _noteSnapshot;
  bool _dismissedBackendError = false;
  bool get _canStart => widget.noteContext == null
      ? _selected.isNotEmpty
      : _consent && _question.text.trim().isNotEmpty;
  bool _busy = true;
  bool _ownerExpired = false;
  int _flowGeneration = 0;
  ModalRoute<dynamic>? _ownedRoute;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ownedRoute ??= ModalRoute.of(context);
  }

  String _failureText(Object error, String fallback) =>
      error is ApiError ? error.message : fallback;

  @override
  void initState() {
    super.initState();
    widget.ownerScopeRevision.addListener(_ownerScopeChanged);
    _reload();
  }

  void _ownerScopeChanged() {
    if (widget.ownerScopeRevision.value == widget.expectedOwnerScopeRevision &&
        widget.isOwnerScopeCurrent()) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _state = const ContentJobReviewState();
      _selected = const [];
      _status = null;
      _error = context.tr('contentJobUnavailable');
      _busy = false;
      _ownerExpired = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final route = _ownedRoute;
      if (mounted &&
          route != null &&
          route.isActive &&
          Navigator.of(context).canPop()) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  @override
  void dispose() {
    widget.ownerScopeRevision.removeListener(_ownerScopeChanged);
    _question.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (!widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
      _dismissedBackendError = false;
    });
    try {
      final state = await widget.service.loadReviewState(widget.noteId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = state;
        _busy = false;
        _status =
            state.ref != null &&
                ContentJobService.isActiveStatus(state.ref!.status)
            ? state.ref!.status
            : null;
        _kind = state.ref?.kind ?? _kind;
        final request = state.ref?.requestText;
        if (_question.text.isEmpty && request != null) {
          final restored = _restoreQuestionText(request);
          if (restored != null) _question.text = restored;
        }
      });
    } on Object catch (error) {
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _busy = false;
        _error = _failureText(error, context.tr('contentJobUnavailable'));
      });
    }
  }

  Future<void> _chooseFiles() async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    try {
      final files =
          await (widget.pickFiles ??
              () => fs.openFiles(
                acceptedTypeGroups: const [
                  fs.XTypeGroup(
                    label: 'Media and documents',
                    extensions: [
                      'pdf',
                      'txt',
                      'csv',
                      'png',
                      'jpg',
                      'jpeg',
                      'webp',
                      'gif',
                      'mp3',
                      'wav',
                      'm4a',
                      'mp4',
                      'mov',
                      'webm',
                    ],
                  ),
                ],
              ))();
      if (!mounted || !widget.isOwnerScopeCurrent() || files.isEmpty) return;
      if (files.length > ContentJobService.maxSelectedFiles) {
        setState(() => _error = context.tr('contentJobTooManyFiles'));
        return;
      }
      final chosen = <ContentJobSelectedFile>[];
      for (final file in files) {
        if (file.name.runes.length > ContentJobService.maxFilenameCharacters) {
          setState(() => _error = context.tr('contentJobFilenameTooLong'));
          return;
        }
        final size =
            await (widget.fileLengthForTesting ??
                (selected) => selected.length())(file);
        if (!mounted || !widget.isOwnerScopeCurrent()) return;
        if (size > ContentJobService.maxFileBytes) {
          setState(() => _error = context.tr('contentJobFileTooLarge'));
          return;
        }
        chosen.add(
          ContentJobSelectedFile(
            filename: file.name,
            contentType: _contentType(file.name),
            size: size,
            readBytes: () =>
                (widget.readFileForTesting ??
                (selected) => _readBoundedFile(selected))(file),
          ),
        );
      }
      final noteResourceSet = widget.noteResources.toSet();
      final keptResources = _selected
          .where((item) => noteResourceSet.contains(item))
          .toList(growable: false);
      setState(() {
        _selected = [...keptResources, ...chosen];
        _error = null;
        _dismissedBackendError = true;
      });
    } on Object catch (error) {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(
          () => _error = _failureText(
            error,
            context.tr('contentJobSelectionFailed'),
          ),
        );
      }
    }
  }

  void _removeSelectedFile(int index) {
    if (_busy || index < 0 || index >= _selected.length) return;
    setState(() {
      _selected = [
        for (var i = 0; i < _selected.length; i++)
          if (i != index) _selected[i],
      ];
      _error = null;
      _dismissedBackendError = true;
    });
  }

  String _contentType(String name) {
    final extension = name.split('.').last.toLowerCase();
    return switch (extension) {
      'pdf' => 'application/pdf',
      'txt' => 'text/plain',
      'csv' => 'text/csv',
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'm4a' => 'audio/mp4',
      'mp4' => 'video/mp4',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      _ => 'application/octet-stream',
    };
  }

  String? _restoreQuestionText(String request) {
    final legacyLine = request
        .split('\n')
        .where((line) => line.startsWith('OWNER_QUESTION: '))
        .firstOrNull;
    if (legacyLine != null) {
      try {
        final restored = jsonDecode(
          legacyLine.substring('OWNER_QUESTION: '.length),
        );
        if (restored is String) return restored;
      } on FormatException {
        return null;
      }
    }
    final trimmed = request.trim();
    if (trimmed.isEmpty) return null;
    final split = trimmed.lastIndexOf('\n\n(');
    if (split > 0 && trimmed.endsWith(')')) {
      final suffix = trimmed.substring(split + 3, trimmed.length - 1);
      if (suffix.contains('Note: ') ||
          suffix.contains('View: ') ||
          suffix.contains('Revision: ')) {
        return trimmed.substring(0, split).trim();
      }
    }
    return trimmed;
  }

  String _buildRequestText() {
    final ctx = widget.noteContext;
    if (ctx == null) return '';
    final question = _question.text.trim();
    final title = '${ctx['title'] ?? ''}'.trim();
    final rep = '${ctx['representation'] ?? ''}'.trim();
    final rev = ctx['local_revision'];
    final meta = [
      if (title.isNotEmpty) 'Note: $title',
      if (rep.isNotEmpty) 'View: $rep',
      if (rev != null) 'Revision: $rev',
    ].join(' | ');
    return meta.isEmpty ? question : '$question\n\n($meta)';
  }

  bool _needsPendingReplace(
    ContentJobRef? ref,
    List<ContentJobSelectedFile> selected,
    String requestText,
  ) {
    if (ref == null || ref.jobId != null) return false;
    if ((ref.requestText ?? '') != requestText) return true;
    if (ref.selectedFiles.length != selected.length) return true;
    for (var i = 0; i < selected.length; i++) {
      final prev = ref.selectedFiles[i];
      final next = selected[i];
      if (prev.filename != next.filename) return true;
      final nextSize = next.size ?? next.bytes?.length;
      if (nextSize != null && prev.size != nextSize) return true;
    }
    return false;
  }

  Future<void> _start() async {
    if (_busy || !_canStart || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
      _dismissedBackendError = false;
      _status = context.tr('contentJobStarting');
    });
    try {
      if (_state.ref?.inputCleanupPending == true) {
        await widget.service.dismissCleanupPending(widget.noteId);
        if (!mounted || !widget.isOwnerScopeCurrent()) return;
      }
      final selected = [..._selected];
      if (widget.prepareNoteSnapshot case final prepare?) {
        _noteSnapshot ??= await prepare();
        if (!mounted || !widget.isOwnerScopeCurrent()) return;
        selected.insert(0, _noteSnapshot!);
      }
      final request = _buildRequestText();
      final replacePending = _needsPendingReplace(
        _state.ref,
        selected,
        request,
      );
      final ref = await widget.service.startExplicitJob(
        noteId: widget.noteId,
        kind: _kind,
        selectedFiles: selected,
        requestText: request,
        temporaryInputs: widget.noteContext != null,
        replacePendingUpload: replacePending,
      );
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = ContentJobReviewState(ref: ref);
        _busy = false;
        _status = ref.status;
      });
      await _resume();
    } on Object catch (error) {
      ContentJobReviewState? refreshed;
      try {
        if (widget.isOwnerScopeCurrent()) {
          refreshed = await widget.service.loadReviewState(widget.noteId);
        }
      } on Object {
        refreshed = null;
      }
      if (mounted && widget.isOwnerScopeCurrent()) {
        final nextRef = refreshed?.ref;
        setState(() {
          if (refreshed != null) _state = refreshed;
          _busy = false;
          _status =
              (nextRef != null &&
                  ContentJobService.isActiveStatus(nextRef.status))
              ? nextRef.status
              : null;
          _error = _failureText(
            error,
            widget.prepareNoteSnapshot != null && _noteSnapshot == null
                ? context.tr('noteQuestionSnapshotUnavailable')
                : context.tr('contentJobStartFailed'),
          );
        });
      }
    }
  }

  Future<void> _startFresh() async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    final wasHandled =
        _state.draft?.accepted == true ||
        _state.ref?.status == 'result_inserted' ||
        _state.ref?.status == 'result_discarded';
    setState(() {
      _busy = true;
      _error = null;
      _dismissedBackendError = false;
    });
    try {
      await widget.service.clearPendingRequest(widget.noteId);
      final next = await widget.service.loadReviewState(widget.noteId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = next;
        _busy = false;
        _status = null;
        _noteSnapshot = null;
        _dismissedBackendError = true;
        if (wasHandled) {
          _question.clear();
          _consent = false;
        }
      });
    } on Object catch (error) {
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _busy = false;
        _status = null;
        _error = _failureText(error, context.tr('contentJobStartFailed'));
      });
    }
  }

  Future<void> _resume() async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    final flow = ++_flowGeneration;
    setState(() {
      _busy = true;
      _error = null;
      _dismissedBackendError = false;
    });
    try {
      await widget.service.resumeJob(
        widget.noteId,
        onProgress: (sequence, status) {
          if (flow != _flowGeneration ||
              !mounted ||
              !widget.isOwnerScopeCurrent()) {
            return;
          }
          setState(() => _status = status);
        },
      );
      if (flow != _flowGeneration ||
          !mounted ||
          !widget.isOwnerScopeCurrent()) {
        return;
      }
      final nextState = await widget.service.loadReviewState(widget.noteId);
      if (flow != _flowGeneration ||
          !mounted ||
          !widget.isOwnerScopeCurrent()) {
        return;
      }
      setState(() {
        _state = nextState;
        _busy = false;
        _status =
            nextState.draft == null &&
                nextState.ref != null &&
                ContentJobService.isActiveStatus(nextState.ref!.status)
            ? nextState.ref!.status
            : nextState.draft != null
            ? context.tr('contentJobReviewResult')
            : null;
      });
    } on Object catch (error, stack) {
      if (flow == _flowGeneration && mounted && widget.isOwnerScopeCurrent()) {
        widget.service.reportProgressFailure(error, stack);
        setState(() {
          _busy = false;
          _status = null;
          _error = _failureText(error, context.tr('contentJobResumeFailed'));
        });
      }
    }
  }

  Future<void> _cancel() async {
    if (!widget.isOwnerScopeCurrent()) return;
    final flow = ++_flowGeneration;
    setState(() {
      _busy = true;
      _error = null;
      _status = context.tr('contentJobCancelling');
    });
    try {
      final draft = await widget.service.cancelJob(widget.noteId);
      if (flow != _flowGeneration ||
          !mounted ||
          !widget.isOwnerScopeCurrent()) {
        return;
      }
      final next = await widget.service.loadReviewState(widget.noteId);
      if (flow != _flowGeneration ||
          !mounted ||
          !widget.isOwnerScopeCurrent()) {
        return;
      }
      setState(() {
        _state = ContentJobReviewState(
          ref: next.ref,
          draft: draft ?? next.draft,
        );
        _busy = false;
        _status = next.ref?.status;
      });
    } on Object catch (error) {
      if (flow == _flowGeneration && mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _busy = false;
          _error = _failureText(error, context.tr('contentJobCancelFailed'));
        });
      }
    }
  }

  Future<void> _insert(ContentJobDraft draft) async {
    if (_busy) return;
    if (!widget.isOwnerScopeCurrent()) {
      if (mounted) {
        setState(() => _error = context.tr('contentJobInsertFailed'));
      }
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await widget.insertText(draft.jobId, draft.extractedText)) {
        throw StateError('The result could not be inserted into this note.');
      }
      await widget.service.markDraftInserted(widget.noteId, draft.jobId);
      if (!mounted) return;
      if (!widget.isOwnerScopeCurrent()) {
        setState(() {
          _busy = false;
          _error = context.tr('contentJobInsertFailed');
        });
        return;
      }
      final next = await widget.service.loadReviewState(widget.noteId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = next;
        _busy = false;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = _failureText(error, context.tr('contentJobInsertFailed'));
        });
      }
    }
  }

  Future<void> _discard(ContentJobDraft draft) async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.discardDraft(widget.noteId, draft.jobId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      final next = await widget.service.loadReviewState(widget.noteId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = next;
        _busy = false;
      });
    } on Object catch (error) {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _busy = false;
          _error = _failureText(error, context.tr('contentJobDiscardFailed'));
        });
      }
    }
  }

  Future<void> _retryInputCleanup() async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.retryInputCleanup(widget.noteId);
      final next = await widget.service.loadReviewState(widget.noteId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = next;
        _busy = false;
      });
    } on Object catch (error) {
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _busy = false;
        _error = _failureText(error, context.tr('contentJobCleanupPending'));
      });
    }
  }

  Future<void> _dismissCleanupPending() async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.dismissCleanupPending(widget.noteId);
      final next = await widget.service.loadReviewState(widget.noteId);
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _state = next;
        _busy = false;
      });
    } on Object catch (error) {
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _busy = false;
        _error = _failureText(error, context.tr('contentJobCleanupPending'));
      });
    }
  }

  void _toggleResource(ContentJobSelectedFile resource, bool selected) {
    if (_busy || _hasActiveBackendJob(_state.ref)) return;
    setState(() {
      _selected = selected
          ? [..._selected, resource]
          : _selected.where((file) => !identical(file, resource)).toList();
      _error = null;
      _dismissedBackendError = true;
    });
  }

  Future<void> _copyDraft(ContentJobDraft draft) async {
    InAppClipboardFallback.recordText(draft.extractedText);
    try {
      await Clipboard.setData(ClipboardData(text: draft.extractedText));
    } on Object {
      // Fallback retains copied text for in-app paste on Web.
    }
    if (mounted) {
      showAppToast(context, context.tr('contentJobCopied'));
    }
  }

  bool _hasActiveBackendJob(ContentJobRef? ref) =>
      ref != null &&
      ref.jobId != null &&
      ContentJobService.isActiveStatus(ref.status);

  bool get _hasReviewableDraft =>
      _state.draft != null && !_state.draft!.accepted;

  bool _canResetPending(ContentJobRef? ref) {
    if (ref == null) return _error != null;
    return ref.jobId == null ||
        ref.status == 'failed' ||
        ref.status == 'cancelled' ||
        ref.status == 'result_inserted' ||
        ref.status == 'result_discarded';
  }

  @override
  Widget build(BuildContext context) {
    if (widget.webPresentation) {
      final ref = _state.ref;
      final restored = ref?.requestText == null
          ? null
          : _restoreQuestionText(ref!.requestText!);
      final replacePending = _needsPendingReplace(
        ref,
        _selected,
        _buildRequestText(),
      );
      return AskCortexWebView(
        props: AskCortexWebProps(
          noteContext: widget.noteContext,
          myNotesPath: widget.myNotesPath,
          useWebShell: widget.useWebShell,
          noteResources: widget.noteResources,
          selected: _selected,
          state: _state,
          kind: _kind,
          status: _status,
          error: _error,
          dismissedBackendError: _dismissedBackendError,
          busy: _busy,
          canStart: _canStart,
          allowInsertion: widget.allowInsertion,
          ownerExpired: _ownerExpired,
          ownerScopeCurrent: widget.isOwnerScopeCurrent(),
          questionController: _question,
          consent: _consent,
          needsPendingReplace: replacePending,
          restoredQuestion: restored,
          onBack: () => Navigator.of(context).maybePop(),
          onSelectFiles: _chooseFiles,
          onRemoveFile: _removeSelectedFile,
          onToggleResource: _toggleResource,
          onQuestionChanged: () => setState(() {
            _error = null;
            _dismissedBackendError = true;
          }),
          onConsentChanged: (value) => setState(() => _consent = value),
          onKindChanged: (value) => setState(() => _kind = value),
          onStart: _start,
          onStartFresh: _startFresh,
          onResume: _resume,
          onCancel: _cancel,
          onInsert: _insert,
          onCopy: _copyDraft,
          onDiscard: _discard,
          onClearError: () => setState(() => _error = null),
          onDismissBackendError: () =>
              setState(() => _dismissedBackendError = true),
          onRetryCleanup: _retryInputCleanup,
          onDismissCleanup: _dismissCleanupPending,
        ),
      );
    }
    final c = context.colors;
    if (_ownerExpired) {
      return Scaffold(
        backgroundColor: c.page,
        appBar: AppBar(
          title: Text(
            context.tr(
              widget.noteContext == null
                  ? 'contentJobTitle'
                  : 'noteQuestionTitle',
            ),
          ),
        ),
        body: Center(child: Text(context.tr('contentJobUnavailable'))),
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final desktop = width >= 840;
    return Scaffold(
      backgroundColor: c.page,
      appBar: AppBar(
        title: Text(
          context.tr(
            widget.noteContext == null
                ? 'contentJobTitle'
                : 'noteQuestionTitle',
          ),
        ),
      ),
      body: desktop
          ? _buildDesktopLayout(context)
          : _buildCompactLayout(context),
    );
  }

  Widget _buildDesktopLayout(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: 348, child: _desktopSourcesPane(context)),
              const SizedBox(width: 16),
              Expanded(child: _desktopWorkspacePane(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _desktopSourcesPane(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final ref = _state.ref;
    final lockedToActiveJob = _hasActiveBackendJob(ref);
    final noteTitle = (widget.noteContext?['title'] as String?)?.trim();
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              AppIcon(AppIcons.fileText, size: 18, color: c.icon),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  context.tr('contentJobSourcesTitle'),
                  style: text.titleSmall,
                ),
              ),
              if (_selected.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: c.subtle,
                    borderRadius: BorderRadius.circular(appRadius),
                    border: Border.all(color: c.border),
                  ),
                  child: Text('${_selected.length}', style: text.labelSmall),
                ),
            ],
          ),
          if (widget.noteContext != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.page,
                borderRadius: BorderRadius.circular(appRadius),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (noteTitle != null && noteTitle.isNotEmpty) ...[
                    Text(noteTitle, style: text.labelLarge),
                    const SizedBox(height: 4),
                  ],
                  Text(
                    context.tr('noteQuestionScope'),
                    style: text.bodySmall?.copyWith(color: c.textSecondary),
                  ),
                ],
              ),
            ),
          ],
          if (widget.noteResources.isNotEmpty) ...[
            const SizedBox(height: 14),
            for (final resource in widget.noteResources)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _selected.contains(resource),
                title: Text(
                  resource.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onChanged: _busy || lockedToActiveJob
                    ? null
                    : (value) => setState(() {
                        _selected = value == true
                            ? [..._selected, resource]
                            : _selected
                                  .where((file) => !identical(file, resource))
                                  .toList();
                        _error = null;
                        _dismissedBackendError = true;
                      }),
              ),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('contentJobSelectedFiles'),
                  style: text.labelLarge,
                ),
              ),
              OutlinedButton.icon(
                key: const Key('content-job-select-files'),
                onPressed: _busy || lockedToActiveJob ? null : _chooseFiles,
                icon: AppIcon(AppIcons.upload, size: 16),
                label: Text(context.tr('contentJobSelectFiles')),
              ),
            ],
          ),
          if (_selected.isNotEmpty) ...[
            const SizedBox(height: 10),
            ..._selectedFileRows(context),
          ],
          const SizedBox(height: 12),
          Divider(height: 1, thickness: 1, color: c.border),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              key: const Key('content-job-options-toggle'),
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(top: 4, bottom: 8),
              title: Text(
                context.tr('contentJobOptionsTitle'),
                style: text.labelLarge,
              ),
              children: [
                if (widget.noteContext == null)
                  _kindDropdown(context)
                else
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      context.tr('noteQuestionScope'),
                      style: text.bodySmall?.copyWith(color: c.textSecondary),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopWorkspacePane(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final draft = _state.draft;
    final ref = _state.ref;
    final resultHandled =
        ref?.status == 'result_inserted' || ref?.status == 'result_discarded';
    final statusAlreadyInBody = ref != null && draft == null && !resultHandled;
    final activeJob = _hasActiveBackendJob(ref);

    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(appPanelRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                ..._statusAndBanners(
                  context,
                  statusAlreadyInBody: statusAlreadyInBody,
                  resultHandled: resultHandled,
                ),
                if (draft != null && !draft.accepted)
                  _draftCard(context, draft)
                else if (draft?.accepted == true || resultHandled)
                  _handledResultCard(context, ref)
                else if (!activeJob &&
                    _error == null &&
                    ref?.errorMessage == null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(
                          AppIcons.chat,
                          size: 28,
                          color: c.iconSecondary,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          context.tr('contentJobEmptyHint'),
                          textAlign: TextAlign.center,
                          style: text.bodyMedium?.copyWith(
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (_busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
          if (!activeJob)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: c.page,
                border: Border(top: BorderSide(color: c.border)),
                borderRadius: const BorderRadius.vertical(
                  bottom: Radius.circular(appPanelRadius),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.noteContext != null) ...[
                    TextField(
                      key: const Key('note-question'),
                      controller: _question,
                      minLines: 2,
                      maxLines: 4,
                      decoration: InputDecoration(
                        labelText: context.tr('noteQuestion'),
                      ),
                      onChanged: (_) => setState(() {
                        _error = null;
                        _dismissedBackendError = true;
                      }),
                    ),
                    const SizedBox(height: 6),
                    CheckboxListTile(
                      key: const Key('note-question-consent'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: _consent,
                      onChanged: _busy
                          ? null
                          : (value) => setState(() => _consent = value == true),
                      title: Text(
                        context.tr('noteQuestionConsent'),
                        style: text.bodySmall,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (_canResetPending(ref)) ...[
                        OutlinedButton(
                          key: const Key('content-job-reset'),
                          onPressed: _busy ? null : _startFresh,
                          child: Text(context.tr('contentJobStartFresh')),
                        ),
                        const SizedBox(width: 8),
                      ],
                      _startButton(context),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCompactLayout(BuildContext context) {
    final draft = _state.draft;
    final ref = _state.ref;
    final resultHandled =
        ref?.status == 'result_inserted' || ref?.status == 'result_discarded';
    final statusAlreadyInBody = ref != null && draft == null && !resultHandled;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ..._statusAndBanners(
              context,
              statusAlreadyInBody: statusAlreadyInBody,
              resultHandled: resultHandled,
            ),
            if (draft != null && !draft.accepted) ...[
              _draftCard(context, draft),
            ] else if (draft?.accepted == true || resultHandled) ...[
              _handledResultCard(context, ref),
              const SizedBox(height: 12),
              ..._fileSelectionControls(context),
            ] else if (_hasActiveBackendJob(ref)) ...[
              const SizedBox(height: 8),
            ] else
              ..._fileSelectionControls(context),
            if (_busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
    );
  }

  List<Widget> _statusAndBanners(
    BuildContext context, {
    required bool statusAlreadyInBody,
    required bool resultHandled,
  }) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final draft = _state.draft;
    final ref = _state.ref;
    final activeJob = _hasActiveBackendJob(ref);

    return [
      if (_error != null) ...[
        Container(
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: c.subtle,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.danger),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppIcon(AppIcons.alertDiamond, size: 18, color: c.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        key: const Key('content-job-error'),
                        style: text.bodyMedium,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    key: const Key('content-job-clear-error'),
                    onPressed: () => setState(() => _error = null),
                    child: Text(context.tr('contentJobClearError')),
                  ),
                  if (ref != null && !activeJob)
                    OutlinedButton(
                      key: const Key('content-job-reset'),
                      onPressed: _busy ? null : _startFresh,
                      child: Text(context.tr('contentJobStartFresh')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
      if (ref?.errorMessage != null && !_dismissedBackendError)
        Container(
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: c.subtle,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.danger),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppIcon(AppIcons.alertDiamond, size: 18, color: c.danger),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        '${context.tr('contentJobBackendError')}: ${ref!.errorMessage}',
                        key: const Key('content-job-backend-error'),
                        style: text.bodyMedium,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton(
                    key: const Key('content-job-clear-backend-error'),
                    onPressed: () =>
                        setState(() => _dismissedBackendError = true),
                    child: Text(context.tr('contentJobClearError')),
                  ),
                  if (!activeJob)
                    OutlinedButton(
                      key: const Key('content-job-backend-reset'),
                      onPressed: _busy ? null : _startFresh,
                      child: Text(context.tr('contentJobStartFresh')),
                    ),
                ],
              ),
            ],
          ),
        ),
      if (ref != null &&
          ref.jobId == null &&
          (_busy || (_error == null && ref.errorMessage == null)))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            liveRegion: true,
            child: Text(
              '${context.tr('contentJobStatus')}: ${_status ?? ref.status}',
              key: const Key('content-job-progress'),
            ),
          ),
        )
      else if (activeJob) ...[
        Semantics(
          liveRegion: true,
          child: Text(
            '${context.tr('contentJobStatus')}: ${_status ?? ref!.status}',
            key: const Key('content-job-progress'),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton(
              key: const Key('content-job-resume'),
              onPressed: _busy ? null : _resume,
              child: Text(context.tr('contentJobResume')),
            ),
            OutlinedButton(
              key: const Key('content-job-cancel'),
              // Cancellation is deliberately available while SSE resume
              // is busy; it is a separate, owner-fenced request.
              onPressed: widget.isOwnerScopeCurrent() ? _cancel : null,
              child: Text(context.tr('contentJobCancel')),
            ),
          ],
        ),
        const SizedBox(height: 12),
      ] else if (ref != null &&
          draft == null &&
          !resultHandled &&
          (_busy ||
              (ref.status != 'failed' &&
                  _error == null &&
                  ref.errorMessage == null)))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Semantics(
            liveRegion: true,
            child: Text(
              '${context.tr('contentJobStatus')}: ${_status ?? ref.status}',
              key: const Key('content-job-progress'),
            ),
          ),
        ),
      if (ref?.inputCleanupPending == true) ...[
        Container(
          padding: const EdgeInsets.all(12),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: c.subtle,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.warning),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('contentJobCleanupPending'),
                key: const Key('content-job-cleanup-pending'),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    key: const Key('content-job-cleanup-retry'),
                    onPressed: _busy ? null : _retryInputCleanup,
                    child: Text(context.tr('contentJobCleanupRetry')),
                  ),
                  TextButton(
                    key: const Key('content-job-cleanup-dismiss'),
                    onPressed: _busy ? null : _dismissCleanupPending,
                    child: Text(context.tr('contentJobCleanupDismiss')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
      if (_status != null &&
          (ref != null || _busy) &&
          !statusAlreadyInBody &&
          (!resultHandled || _busy) &&
          (_busy ||
              (_error == null &&
                  ref?.errorMessage == null &&
                  ref?.status != 'failed')))
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Semantics(
            liveRegion: true,
            child: Text(
              '${context.tr('contentJobStatus')}: $_status',
              key: const Key('content-job-progress'),
            ),
          ),
        ),
    ];
  }

  Widget _draftCard(BuildContext context, ContentJobDraft draft) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.page,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.tr(
              widget.noteContext == null
                  ? 'contentJobResultTitle'
                  : 'noteQuestionAnswerDraft',
            ),
            style: text.titleSmall,
          ),
          const SizedBox(height: 8),
          SelectableText(
            draft.extractedText,
            key: const Key('content-job-result'),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (widget.allowInsertion)
                FilledButton(
                  key: const Key('content-job-insert'),
                  onPressed: _busy ? null : () => _insert(draft),
                  child: Text(context.tr('contentJobInsert')),
                ),
              OutlinedButton(
                key: const Key('content-job-copy'),
                onPressed: () => _copyDraft(draft),
                child: Text(context.tr('contentJobCopy')),
              ),
              OutlinedButton(
                key: const Key('content-job-discard'),
                onPressed: _busy ? null : () => _discard(draft),
                child: Text(context.tr('contentJobDiscard')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _handledResultCard(BuildContext context, ContentJobRef? ref) {
    final c = context.colors;
    final discarded = ref?.status == 'result_discarded';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.subtle,
        borderRadius: BorderRadius.circular(appRadius),
        border: Border.all(color: c.border),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            discarded
                ? context.tr('contentJobResultDiscarded')
                : context.tr('contentJobAlreadyInserted'),
          ),
          if (!discarded)
            OutlinedButton(
              key: const Key('content-job-back-to-note'),
              onPressed: () => Navigator.of(context).maybePop(),
              child: Text(context.tr('contentJobBackToNote')),
            ),
        ],
      ),
    );
  }

  Widget _kindDropdown(BuildContext context) =>
      DropdownButtonFormField<ContentJobKind>(
        key: const Key('content-job-kind'),
        initialValue: _kind,
        decoration: InputDecoration(labelText: context.tr('contentJobKind')),
        items: [
          for (final kind in ContentJobKind.values)
            DropdownMenuItem(
              value: kind,
              child: Text(
                context.tr(
                  kind == ContentJobKind.extraction
                      ? 'contentJobExtraction'
                      : 'contentJobStudyNotes',
                ),
              ),
            ),
        ],
        onChanged: _busy ? null : (value) => setState(() => _kind = value!),
      );

  List<Widget> _selectedFileRows(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return [
      for (var i = 0; i < _selected.length; i++)
        Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: c.page,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              AppIcon(AppIcons.file, size: 16, color: c.iconSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _selected[i].filename,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyMedium,
                    ),
                    Text(
                      '${_selected[i].size ?? _selected[i].bytes?.length ?? 0} bytes',
                      style: text.bodySmall?.copyWith(color: c.textSecondary),
                    ),
                  ],
                ),
              ),
              AppIconButton(
                key: Key('content-job-remove-file-$i'),
                icon: AppIcons.close,
                iconSize: 16,
                label: context.tr('contentJobRemoveFile'),
                onPressed: _busy ? null : () => _removeSelectedFile(i),
              ),
            ],
          ),
        ),
    ];
  }

  Widget _startButton(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final secondaryDueToDraft = _hasReviewableDraft && widget.allowInsertion;
    return FilledButton(
      key: const Key('content-job-start'),
      style: secondaryDueToDraft
          ? appButtonStyle(c, text, AppButtonKind.secondary)
          : null,
      onPressed: _busy || !_canStart ? null : _start,
      child: Text(
        context.tr(
          _state.ref?.jobId == null && _state.ref != null
              ? 'contentJobContinueUpload'
              : widget.noteContext != null
              ? 'noteQuestionSend'
              : 'contentJobStart',
        ),
      ),
    );
  }

  List<Widget> _fileSelectionControls(BuildContext context) => [
    if (widget.noteContext != null) ...[
      Text(context.tr('noteQuestionScope')),
      const SizedBox(height: 12),
      TextField(
        key: const Key('note-question'),
        controller: _question,
        minLines: 2,
        maxLines: 5,
        decoration: InputDecoration(labelText: context.tr('noteQuestion')),
        onChanged: (_) => setState(() {
          _error = null;
          _dismissedBackendError = true;
        }),
      ),
      CheckboxListTile(
        key: const Key('note-question-consent'),
        value: _consent,
        onChanged: _busy
            ? null
            : (value) => setState(() => _consent = value == true),
        title: Text(context.tr('noteQuestionConsent')),
      ),
      for (final resource in widget.noteResources)
        CheckboxListTile(
          value: _selected.contains(resource),
          title: Text(resource.filename),
          onChanged: _busy
              ? null
              : (value) => setState(() {
                  _selected = value == true
                      ? [..._selected, resource]
                      : _selected
                            .where((file) => !identical(file, resource))
                            .toList();
                  _error = null;
                  _dismissedBackendError = true;
                }),
        ),
    ],
    if (widget.noteContext == null) _kindDropdown(context),
    const SizedBox(height: 12),
    _profileAction(
      context,
      OutlinedButton.icon(
        key: const Key('content-job-select-files'),
        onPressed: _busy ? null : _chooseFiles,
        icon: AppIcon(AppIcons.upload, size: 18),
        label: Text(context.tr('contentJobSelectFiles')),
      ),
    ),
    if (_selected.isNotEmpty) ...[
      const SizedBox(height: 8),
      ..._selectedFileRows(context),
    ],
    const SizedBox(height: 8),
    _profileAction(context, _startButton(context)),
    if (_canResetPending(_state.ref)) ...[
      const SizedBox(height: 8),
      _profileAction(
        context,
        OutlinedButton(
          key: const Key('content-job-reset'),
          onPressed: _busy ? null : _startFresh,
          child: Text(context.tr('contentJobStartFresh')),
        ),
      ),
    ],
  ];

  Widget _profileAction(BuildContext context, Widget action) =>
      AppScope.of(context).workspace?.profile == PlatformProfile.fullWriter
      ? Align(alignment: AlignmentDirectional.centerStart, child: action)
      : SizedBox(width: double.infinity, child: action);
}

Future<List<int>> _readBoundedFile(fs.XFile file) async {
  final bytes = BytesBuilder(copy: false);
  var length = 0;
  await for (final chunk in file.openRead()) {
    length += chunk.length;
    if (length > ContentJobService.maxFileBytes) {
      throw StateError('Each selected file must be 100 MB or less.');
    }
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}
