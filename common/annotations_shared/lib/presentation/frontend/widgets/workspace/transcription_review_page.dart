import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/transcription_api_adapter.dart';
import '../../../../domain/models/local_note.dart';
import '../../../../domain/models/note_document.dart';
import '../../../../domain/models/transcription_session.dart';
import '../../../../domain/services/local_note_store.dart';
import '../../../../domain/services/editor_rules.dart';
import '../../../../domain/services/model_download_service.dart';
import '../../../../domain/services/transcription_draft_service.dart';
import '../../../../domain/services/transcription_run_service.dart';
import '../../../../domain/services/transcription_workflow_service.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/tokens.dart';
import 'handwriting_page_view.dart';

/// Dependencies supplied only by the fixture-enabled editor entry point while
/// the released feature switch remains off. A real runtime is supplied by a
/// reviewed model release; this page never constructs or activates one.
final class TranscriptionReviewAccess {
  const TranscriptionReviewAccess({
    required this.workflow,
    required this.runtime,
    required this.platform,
    this.canRunLocal,
  });

  final TranscriptionWorkflowService workflow;
  final TranscriptionRuntime runtime;
  final String platform;
  final Future<bool> Function()? canRunLocal;
}

/// The steps of the handwriting conversion (Hippo D5, annotations#73).
enum _Step { select, check, convert, failed, review }

/// Converts selected handwriting of an Original note into a saved draft, then
/// reviews it (Hippo D5, annotations#73):
///
/// 1. Select: the real page, read only. The handwriting parts are marked and
///    numbered; a tap selects or clears one. Select all and Clear.
/// 2. Check: only the selected parts, the model, and Convert.
/// 3. Convert: the real stages, no invented percentage. A failure names its
///    cause and offers Try again and Back to selection.
/// 4. Review: each passage shows its source on the page. Correct, accept or
///    keep handwriting, then Accept as Typed note. Publishing stays separate.
///
/// The Original note never changes here.
class TranscriptionReviewPage extends StatefulWidget {
  const TranscriptionReviewPage({
    super.key,
    required this.note,
    required this.access,
    required this.store,
    required this.ownerAccountId,
    required this.isOwnerScopeCurrent,
    this.initialSelectedItemIds = const [],
  });

  final LocalNote note;
  final TranscriptionReviewAccess access;
  final LocalNoteStore store;
  final String ownerAccountId;
  final bool Function() isOwnerScopeCurrent;
  final List<String> initialSelectedItemIds;

  @override
  State<TranscriptionReviewPage> createState() =>
      _TranscriptionReviewPageState();
}

class _TranscriptionReviewPageState extends State<TranscriptionReviewPage> {
  late final PaperDocument _document;
  late final DocumentLayout _layout;
  late final List<HandwritingPart> _parts;
  late final Map<String, Map<String, Object?>> _itemsById;
  late final String _documentHash;
  late final String? _sourceRevisionId;

  /// The selected top-level units.
  final Set<String> _selected = {};
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, TextEditingController> _translationControllers = {};
  final Set<String> _reviewSelected = {};
  _Step _step = _Step.select;
  ModelListing? _listing;
  String? _modelVersion;
  String? _runLanguage;
  bool _modelsLoading = false;
  String? _modelsError;

  /// The current conversion stage: 0 model, 1 prepare, 2 recognize.
  int _stage = 0;

  /// True while the device runs the model, so an engine failure is named.
  bool _local = false;
  String? _failure;
  String? _notice;
  TranscriptionDraft? _draft;
  String? _error;
  String? _focusPassage;
  bool _busy = false;
  bool _checkingSavedDraft = true;
  bool _sourceChanged = false;
  bool _invalidInitialSelection = false;

  TranscriptionWorkflowService get _workflow => widget.access.workflow;

  @override
  void initState() {
    super.initState();
    final document = widget.note.document;
    if (document is! PaperDocument ||
        document.schema.family != DocumentFamily.original) {
      throw ArgumentError('Transcription requires an Original paper note.');
    }
    _document = document;
    _layout = DocumentLayout.of(document)!;
    _parts = handwritingParts(document);
    _itemsById = {for (final item in document.itemsJson) '${item['id']}': item};
    final handwriting = {for (final part in _parts) ...part.unitIds};
    final selectedInEditor = widget.initialSelectedItemIds.toSet();
    if (selectedInEditor.isNotEmpty) {
      final units = {for (final id in selectedInEditor) _layout.unitOf(id)};
      if (units.contains(null)) {
        // A stale editor selection is not permission to convert other
        // parts. Require a fresh explicit choice.
        _invalidInitialSelection = true;
      } else {
        _selected.addAll(units.whereType<String>().where(handwriting.contains));
      }
    }
    _documentHash = sha256
        .convert(utf8.encode(jsonEncode(document.toJson())))
        .toString();
    _sourceRevisionId = widget.note.syncState == LocalSyncState.synced
        ? widget.note.serverOriginalRevisionId
        : null;
    WidgetsBinding.instance.addPostFrameCallback((_) => _resumeSavedDraft());
  }

  TranscriptionDraft? get _savedDraft => _workflow.drafts.reopenDraft(
    widget.note.id,
    accountId: widget.ownerAccountId,
  );

  Future<void> _resumeSavedDraft() async {
    if (!widget.isOwnerScopeCurrent()) return;
    final existing = _savedDraft;
    if (existing == null) {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() => _checkingSavedDraft = false);
      }
      return;
    }
    _selected
      ..clear()
      ..addAll(existing.selectedSourceItemIds);
    _invalidInitialSelection = false;
    final sourceHash = _sourceRevisionId == null ? _documentHash : null;
    final changed =
        existing.sourceRevision != widget.note.revision ||
        existing.baseSourceRevisionId != _sourceRevisionId ||
        existing.baseSourceHash != sourceHash;
    if (changed) {
      _workflow.drafts.markSourceChanged(
        widget.note.id,
        newSourceRevision: widget.note.revision,
        newSourceRevisionId: _sourceRevisionId,
        newSourceHash: sourceHash,
        accountId: widget.ownerAccountId,
      );
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _draft = _savedDraft;
          _sourceChanged = true;
          _checkingSavedDraft = false;
          _step = _Step.review;
          _syncControllers();
        });
      }
      return;
    }
    await _resume();
  }

  /// Continues the saved run: a completed result is read back, never
  /// recognized a second time.
  Future<void> _resume() async {
    final existing = _savedDraft;
    if (existing == null || !mounted || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _checkingSavedDraft = false;
      _step = _Step.convert;
      _stage = 0;
      _local = existing.mode != 'cloud';
      _failure = null;
      _notice = null;
    });
    try {
      final recovered = existing.mode == 'cloud'
          ? await _workflow.resumeCloud(
              noteId: widget.note.id,
              onStage: _setStage,
            )
          : await _workflow.resumeLocal(
              noteId: widget.note.id,
              runtime: widget.access.runtime,
              onStage: _setStage,
            );
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _draft = recovered;
        _busy = false;
        _step = _Step.review;
        _syncControllers();
      });
    } on Object catch (error) {
      _fail(error);
    }
  }

  void _setStage(String stage) {
    if (!mounted || !widget.isOwnerScopeCurrent()) return;
    final step = switch (stage) {
      'registered' || 'preparing' => 1,
      'recognizing' || 'result_received' => 2,
      _ => null,
    };
    if (step != null && step > _stage) setState(() => _stage = step);
  }

  /// The message for a failure: its cause in words, never a raw error.
  String _messageKey(Object error, {required String fallback}) =>
      switch (error) {
        TranscriptionSignInRequiredException() ||
        TranscriptionSessionChangedException() ||
        ApiError(status: 401 || 403) => 'transcriptionErrorSignIn',
        ApiError(status: final status) when status >= 500 =>
          'transcriptionErrorServer',
        ModelArtifactUnavailableException() ||
        ModelManifestChangedException() => 'transcriptionErrorNoModel',
        ModelChecksumMismatchException() ||
        ModelIncompleteDownloadException() ||
        ModelRangeResponseException() => 'transcriptionErrorDownload',
        http.ClientException() ||
        TimeoutException() => 'transcriptionErrorOffline',
        StateError() || FormatException() when _local && _stage >= 1 =>
          'transcriptionErrorRuntime',
        _ => fallback,
      };

  void _fail(Object error) {
    if (!mounted || !widget.isOwnerScopeCurrent()) return;
    final key = _messageKey(error, fallback: 'transcriptionConvertFailed');
    setState(() {
      _busy = false;
      _step = _Step.failed;
      _failure = context.tr(key);
      if (key == 'transcriptionErrorNoModel') {
        // The release changed: choose the model again.
        _listing = null;
        _modelVersion = null;
      }
    });
  }

  String get _language {
    if (_runLanguage != null) return _runLanguage!;
    final locale = AppScope.of(context).preferences.locale;
    return switch (locale) {
      'pt' || 'pt_BR' || 'pt-BR' => 'pt-BR',
      'th' => 'th',
      _ => 'en',
    };
  }

  // Select ----------------------------------------------------------------

  HandwritingPartState _stateOf(HandwritingPart part) {
    final chosen = part.unitIds.where(_selected.contains).length;
    return chosen == 0
        ? HandwritingPartState.none
        : chosen == part.unitIds.length
        ? HandwritingPartState.all
        : HandwritingPartState.some;
  }

  int get _selectedParts =>
      _parts.where((p) => _stateOf(p) != HandwritingPartState.none).length;

  void _toggle(HandwritingPart part) {
    if (_busy) return;
    setState(() {
      _invalidInitialSelection = false;
      if (_stateOf(part) == HandwritingPartState.all) {
        _selected.removeAll(part.unitIds);
      } else {
        _selected.addAll(part.unitIds);
      }
    });
  }

  void _selectAll() => setState(() {
    _invalidInitialSelection = false;
    for (final part in _parts) {
      _selected.addAll(part.unitIds);
    }
  });

  void _clearSelection() => setState(() {
    _invalidInitialSelection = false;
    _selected.clear();
  });

  // Check -----------------------------------------------------------------

  void _enterCheck() {
    if (_busy || _selected.isEmpty) return;
    setState(() {
      _step = _Step.check;
      _invalidInitialSelection = false;
      _failure = null;
      _notice = null;
    });
    if (_listing == null && !_modelsLoading) _loadModels();
  }

  Future<void> _loadModels() async {
    if (_modelsLoading || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _modelsLoading = true;
      _modelsError = null;
    });
    try {
      final session = await _workflow.downloads.sessionProvider();
      if (session == null) throw const TranscriptionSignInRequiredException();
      session.requireCurrent();
      final listing = await _workflow.downloads.api.listModels(
        session,
        platform: widget.access.platform,
        language: _language,
      );
      session.requireCurrent();
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      final available = listing.models.where(
        (model) =>
            (model.status == 'active' || model.status == 'published') &&
            model.artifactFor(widget.access.platform) != null &&
            model.languages.contains(_language),
      );
      if (available.isEmpty) throw const ModelArtifactUnavailableException();
      setState(() {
        _listing = ModelListing(
          defaultVersion: listing.defaultVersion,
          models: available.toList(growable: false),
        );
        // The release default is chosen; another version stays one tap away.
        _modelVersion =
            listing.defaultVersion != null &&
                available.any((m) => m.version == listing.defaultVersion)
            ? listing.defaultVersion
            : available.first.version;
      });
    } on Object catch (error) {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(
          () => _modelsError = context.tr(
            _messageKey(error, fallback: 'transcriptionModelsFailed'),
          ),
        );
      }
    } finally {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() => _modelsLoading = false);
      }
    }
  }

  // Convert ---------------------------------------------------------------

  Future<void> _convert() async {
    if (_checkingSavedDraft ||
        _busy ||
        _selected.isEmpty ||
        !widget.isOwnerScopeCurrent()) {
      return;
    }
    final version = _modelVersion;
    if (version == null) return;
    setState(() {
      _busy = true;
      _step = _Step.convert;
      _stage = 0;
      _local = false;
      _failure = null;
      _notice = null;
    });
    try {
      final selectedIds = [
        for (final id in _layout.units)
          if (_selected.contains(id)) id,
      ];
      final include = <String>{};
      for (final id in selectedIds) {
        include.addAll(_layout.withDescendants(id));
      }
      final sourceItems = [for (final id in selectedIds) _itemsById[id]!];
      final selectedDocument = <String, Object?>{
        ..._document.toJson(),
        'items': [
          for (final item in _document.itemsJson)
            if (include.contains('${item['id']}')) item,
        ],
      };
      final manifest = (_listing?.models ?? const <ModelReleaseManifest>[])
          .cast<ModelReleaseManifest?>()
          .firstWhere((m) => m?.version == version, orElse: () => null);
      final localSupported =
          manifest != null &&
          manifest.capabilities.contains('local') &&
          (widget.access.canRunLocal == null ||
              await widget.access.canRunLocal!());
      final TranscriptionDraft draft;
      if (localSupported) {
        _local = true;
        final downloaded = await _workflow.downloads.download(
          version: version,
          platform: widget.access.platform,
        );
        if (!widget.isOwnerScopeCurrent()) return;
        draft = await _workflow.startLocal(
          noteId: widget.note.id,
          localSourceRevision: widget.note.revision,
          sourceRevisionId: _sourceRevisionId,
          sourceHash: _sourceRevisionId == null ? _documentHash : null,
          selectedSourceItems: sourceItems,
          selectedSourceItemIds: selectedIds,
          selectedInkDocument: selectedDocument,
          downloaded: downloaded,
          language: _language,
          schemaVersion: widget.note.schema.version,
          runtime: widget.access.runtime,
          onStage: _setStage,
        );
      } else if (manifest != null && manifest.capabilities.contains('cloud')) {
        final authorized = await _workflow.downloads.authorize(
          version: version,
          platform: widget.access.platform,
        );
        if (!widget.isOwnerScopeCurrent()) return;
        draft = await _workflow.startCloud(
          noteId: widget.note.id,
          localSourceRevision: widget.note.revision,
          sourceRevisionId: _sourceRevisionId,
          sourceHash: _sourceRevisionId == null ? _documentHash : null,
          selectedSourceItems: sourceItems,
          selectedSourceItemIds: selectedIds,
          selectedInkDocument: selectedDocument,
          grant: authorized.grant,
          manifest: authorized.manifest,
          language: _language,
          schemaVersion: widget.note.schema.version,
          onStage: _setStage,
        );
      } else {
        throw const ModelManifestChangedException();
      }
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _draft = draft;
        _busy = false;
        _step = _Step.review;
        _syncControllers();
      });
    } on Object catch (error) {
      _fail(error);
    }
  }

  /// Try again: a saved run continues; otherwise the conversion starts again
  /// with the same selection, or the model is chosen again first.
  Future<void> _retry() async {
    if (_busy) return;
    if (_savedDraft != null) return _resume();
    if (_listing == null || _modelVersion == null) {
      _enterCheck();
      return;
    }
    return _convert();
  }

  /// Back to selection ends an unfinished run first. A recognized result that
  /// still waits to be sent is kept, and the owner is told why.
  Future<void> _backToSelection() async {
    if (_busy) return;
    if (_savedDraft != null) {
      setState(() => _busy = true);
      final bool dropped;
      try {
        dropped = await _workflow.discardUnfinished(noteId: widget.note.id);
      } on Object catch (error) {
        _fail(error);
        return;
      }
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      if (!dropped) {
        setState(() {
          _busy = false;
          _notice = context.tr('transcriptionResultWaiting');
        });
        return;
      }
    }
    setState(() {
      _busy = false;
      _step = _Step.select;
      _failure = null;
      _notice = null;
    });
  }

  // Review ----------------------------------------------------------------

  bool _canReviewLanguage(TranscriptionPassage p) =>
      !p.keepAsInk &&
      (p.kind == TranscriptionPassageKind.text ||
          p.kind == TranscriptionPassageKind.inkFallback);

  static const _reviewLanguages = {
    'en': 'English',
    'pt-BR': 'Português (Brasil)',
    'th': 'ไทย',
  };

  void _setReviewMetadata(
    Set<String> ids, {
    String? recognitionLanguage,
    String? translationLanguage,
    String? translation,
    bool clearTranslation = false,
  }) {
    if (_busy || _sourceChanged || !widget.isOwnerScopeCurrent()) return;
    try {
      final previousTargets = {
        for (final p in _draft!.passages) p.partId: p.translationLanguage,
      };
      final updated = _workflow.drafts.configurePassages(
        widget.note.id,
        ids,
        accountId: widget.ownerAccountId,
        recognitionLanguage: recognitionLanguage,
        translationLanguage: translationLanguage,
        translation: translation,
        clearTranslation: clearTranslation,
      );
      setState(() {
        _draft = updated;
        _error = null;
        for (final p in updated.passages.where((p) => ids.contains(p.partId))) {
          final controller = _translationControllers[p.partId];
          if (controller != null &&
              (translation != null ||
                  clearTranslation ||
                  previousTargets[p.partId] != p.translationLanguage) &&
              controller.text != (p.translation ?? '')) {
            controller.text = p.translation ?? '';
          }
        }
      });
    } on Object {
      setState(() => _error = context.tr('transcriptionReviewSaveFailed'));
    }
  }

  Future<void> _configureLanguages(Set<String> ids) async {
    if (ids.isEmpty || _busy || _sourceChanged) return;
    var recognition = 'unchanged', translation = 'unchanged';
    final result = await showDialog<bool>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (dialog, update) => AlertDialog(
          title: Text(context.tr('transcriptionLanguages')),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.tr('transcriptionReviewLanguageNote')),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  key: const Key('transcription-bulk-recognition'),
                  initialValue: recognition,
                  decoration: InputDecoration(
                    labelText: context.tr('transcriptionLabelLanguage'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'unchanged',
                      child: Text(context.tr('keepCurrent')),
                    ),
                    for (final e in _reviewLanguages.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) => update(() => recognition = v!),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  key: const Key('transcription-bulk-translation'),
                  initialValue: translation,
                  decoration: InputDecoration(
                    labelText: context.tr('transcriptionTranslationLanguage'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'unchanged',
                      child: Text(context.tr('keepCurrent')),
                    ),
                    DropdownMenuItem(
                      value: 'none',
                      child: Text(context.tr('transcriptionNoTranslation')),
                    ),
                    for (final e in _reviewLanguages.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) => update(() => translation = v!),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(context.tr('cancel')),
            ),
            TextButton(
              key: const Key('transcription-apply-languages'),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(context.tr('apply')),
            ),
          ],
        ),
      ),
    );
    if (!mounted || result != true || !widget.isOwnerScopeCurrent()) return;
    _setReviewMetadata(
      ids,
      recognitionLanguage: recognition == 'unchanged' ? null : recognition,
      translationLanguage: translation == 'unchanged' || translation == 'none'
          ? null
          : translation,
      clearTranslation: translation == 'none',
    );
  }

  Future<bool> _correct(TranscriptionPassage passage) async {
    if (_busy || !widget.isOwnerScopeCurrent()) return false;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _workflow.correctPassage(
        noteId: widget.note.id,
        partId: passage.partId,
        correctedText: _controllers[passage.partId]?.text ?? passage.text,
      );
      if (!mounted || !widget.isOwnerScopeCurrent()) return false;
      setState(() {
        _draft = _workflow.drafts.reopenDraft(
          widget.note.id,
          accountId: widget.ownerAccountId,
        );
        _busy = false;
        _syncControllers(onlyPartId: passage.partId);
      });
      return true;
    } on Object {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _reloadDurableDraft();
          _busy = false;
          _error = context.tr('transcriptionFeedbackFailed');
        });
      }
      return false;
    }
  }

  Future<void> _acceptText(TranscriptionPassage passage) async {
    if (passage.translationLanguage != null) {
      _setReviewMetadata(
        {passage.partId},
        translation:
            _translationControllers[passage.partId]?.text ??
            passage.translation ??
            '',
      );
      if (_error != null) return;
    }
    if (!await _correct(passage)) return;
    if (!mounted || !widget.isOwnerScopeCurrent()) return;
    final current = _workflow.drafts.reopenDraft(
      widget.note.id,
      accountId: widget.ownerAccountId,
    );
    final corrected = current?.passages.where(
      (p) => p.partId == passage.partId,
    );
    if (corrected == null || corrected.length != 1) return;
    await _acceptCorrection(corrected.single);
  }

  Future<void> _acceptCorrection(TranscriptionPassage passage) async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _workflow.acceptCorrection(
        noteId: widget.note.id,
        partId: passage.partId,
      );
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _draft = _workflow.drafts.reopenDraft(
          widget.note.id,
          accountId: widget.ownerAccountId,
        );
        _busy = false;
      });
    } on Object {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _reloadDurableDraft();
          _busy = false;
          _error = context.tr('transcriptionFeedbackFailed');
        });
      }
    }
  }

  Future<void> _keepInk(TranscriptionPassage passage) async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _workflow.keepPassageAsInk(
        noteId: widget.note.id,
        partId: passage.partId,
      );
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _draft = _workflow.drafts.reopenDraft(
          widget.note.id,
          accountId: widget.ownerAccountId,
        );
        _busy = false;
      });
    } on Object {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _reloadDurableDraft();
          _busy = false;
          _error = context.tr('transcriptionFeedbackFailed');
        });
      }
    }
  }

  void _move(int index, int delta) {
    final draft = _draft;
    final target = index + delta;
    if (draft == null ||
        _busy ||
        target < 0 ||
        target >= draft.passages.length ||
        !widget.isOwnerScopeCurrent()) {
      return;
    }
    setState(() {
      _draft = _workflow.drafts.reorderPassage(
        widget.note.id,
        index,
        target,
        accountId: widget.ownerAccountId,
      );
    });
  }

  bool _savingTyped = false;

  Future<void> _acceptTyped() async {
    final draft = _draft;
    if (draft == null ||
        _busy ||
        _sourceChanged ||
        draft.needsReview ||
        draft.passages.isEmpty ||
        draft.passages.any((p) => !p.feedbackAccepted) ||
        !widget.isOwnerScopeCurrent()) {
      return;
    }
    setState(() {
      _busy = true;
      _savingTyped = true;
      _error = null;
    });
    try {
      await _workflow.drafts.acceptToTypedNote(
        widget.note.id,
        store: widget.store,
        accountId: widget.ownerAccountId,
      );
      if (mounted && widget.isOwnerScopeCurrent()) {
        Navigator.of(context).pop(true);
      }
    } on Object {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _busy = false;
          _savingTyped = false;
          _error = context.tr('transcriptionAcceptFailed');
        });
      }
    }
  }

  Future<void> _retryFeedback() async {
    if (_busy || !widget.isOwnerScopeCurrent()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _workflow.retryPendingFeedback();
      if (!mounted || !widget.isOwnerScopeCurrent()) return;
      setState(() {
        _draft = _workflow.drafts.reopenDraft(
          widget.note.id,
          accountId: widget.ownerAccountId,
        );
        _busy = false;
      });
    } on Object {
      if (mounted && widget.isOwnerScopeCurrent()) {
        setState(() {
          _reloadDurableDraft();
          _busy = false;
          _error = context.tr('transcriptionFeedbackFailed');
        });
      }
    }
  }

  void _syncControllers({String? onlyPartId}) {
    final draft = _draft;
    if (draft == null) return;
    for (final passage in draft.passages) {
      if (onlyPartId != null && passage.partId != onlyPartId) continue;
      final controller = _controllers.putIfAbsent(
        passage.partId,
        TextEditingController.new,
      );
      if (controller.text != passage.text) controller.text = passage.text;
      _translationControllers.putIfAbsent(
        passage.partId,
        () => TextEditingController(text: passage.translation ?? ''),
      );
    }
  }

  void _reloadDurableDraft() {
    final saved = _workflow.drafts.reopenDraft(
      widget.note.id,
      accountId: widget.ownerAccountId,
    );
    if (saved == null) return;
    _draft = saved;
    for (final passage in saved.passages) {
      // Reload durable event state without discarding edits in another
      // passage. A failed request may follow an edit that has not yet been
      // committed; only create missing controllers from the durable snapshot.
      _controllers.putIfAbsent(
        passage.partId,
        () => TextEditingController(text: passage.text),
      );
    }
  }

  @override
  void dispose() {
    for (final controller in [
      ..._controllers.values,
      ..._translationControllers.values,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  int get _stepIndex => switch (_step) {
    _Step.select => 0,
    _Step.check => 1,
    _Step.convert || _Step.failed => 2,
    _Step.review => 3,
  };

  @override
  Widget build(BuildContext context) {
    if (!widget.isOwnerScopeCurrent()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && Navigator.of(context).canPop()) {
          Navigator.of(context).pop(false);
        }
      });
      return Scaffold(
        body: Center(child: Text(context.tr('transcriptionSessionChanged'))),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('transcriptionTitle')),
        leading: IconButton(
          key: const Key('transcription-cancel'),
          tooltip: context.tr('transcriptionCancel'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          icon: const AppIcon(AppIcons.close),
        ),
      ),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _StepBar(current: _stepIndex),
            const Divider(height: 1),
            Expanded(
              child: _checkingSavedDraft
                  ? const Center(child: CircularProgressIndicator())
                  : switch (_step) {
                      _Step.select => _selectBody(context),
                      _Step.check => _checkBody(context),
                      _Step.convert => _convertBody(context),
                      _Step.failed => _failedBody(context),
                      _Step.review => _reviewBody(context),
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _pageView({
    Set<String>? selected,
    ValueChanged<HandwritingPart>? onToggle,
    Set<String> focus = const {},
    bool marksAll = true,
  }) => ClipRect(
    child: HandwritingPageView(
      noteId: widget.note.id,
      document: _document,
      files: widget.store,
      parts: _parts,
      selected: selected ?? _selected,
      onToggle: onToggle,
      focus: focus,
      marksAll: marksAll,
    ),
  );

  /// The actions of a step: secondary first, the one main action last, at
  /// the trailing edge.
  Widget _actionBar(BuildContext context, List<Widget> actions) {
    final c = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: actions,
        ),
      ),
    );
  }

  Widget _problem(BuildContext context, String message, {Key? key}) {
    final c = context.colors;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: AppIcon(AppIcons.alertTriangle, size: 16, color: c.danger),
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(message, key: key)),
        ],
      ),
    );
  }

  Widget _selectBody(BuildContext context) {
    final c = context.colors;
    if (_parts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            context.tr('transcriptionNoHandwriting'),
            key: const Key('transcription-no-handwriting'),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    final allSelected = _parts.every(
      (p) => _stateOf(p) == HandwritingPartState.all,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(context.tr('transcriptionSelectHint')),
              if (_invalidInitialSelection) ...[
                const SizedBox(height: 8),
                _problem(
                  context,
                  context.tr('transcriptionSelectionInvalid'),
                  key: const Key('transcription-selection-invalid'),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  AppButton(
                    key: const Key('transcription-select-all'),
                    label: context.tr('transcriptionSelectAll'),
                    onPressed: allSelected ? null : _selectAll,
                  ),
                  AppButton.subtle(
                    key: const Key('transcription-select-none'),
                    label: context.tr('transcriptionSelectNone'),
                    onPressed: _selected.isEmpty ? null : _clearSelection,
                  ),
                  Text(
                    context
                        .tr('transcriptionSelectedCount')
                        .replaceAll('{n}', '$_selectedParts')
                        .replaceAll('{total}', '${_parts.length}'),
                    key: const Key('transcription-selected-count'),
                    style: TextStyle(color: c.textSecondary),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(child: _pageView(onToggle: _toggle)),
        _actionBar(context, [
          AppButton.primary(
            key: const Key('transcription-continue'),
            label: context.tr('transcriptionContinue'),
            onPressed: _selected.isEmpty ? null : _enterCheck,
          ),
        ]),
      ],
    );
  }

  Widget _checkBody(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('transcriptionCheckTitle'),
                key: const Key('transcription-check-title'),
                style: text.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                context
                    .tr('transcriptionCheckHint')
                    .replaceAll('{n}', '$_selectedParts')
                    .replaceAll('{total}', '${_parts.length}'),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: 360,
                child: DropdownButtonFormField<String>(
                  key: ValueKey('transcription-run-language-$_language'),
                  initialValue: _language,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: context.tr('transcriptionRunLanguage'),
                  ),
                  items: [
                    for (final e in _reviewLanguages.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: _busy || _modelsLoading || _savedDraft != null
                      ? null
                      : (value) {
                          if (value == null || value == _language) return;
                          setState(() {
                            _runLanguage = value;
                            _listing = null;
                            _modelVersion = null;
                            _modelsError = null;
                          });
                          _loadModels();
                        },
                ),
              ),
              const SizedBox(height: 8),
              _modelLine(context),
            ],
          ),
        ),
        Expanded(child: _pageView(marksAll: false)),
        _actionBar(context, [
          AppButton(
            key: const Key('transcription-back'),
            label: context.tr('transcriptionBack'),
            onPressed: _busy
                ? null
                : () => setState(() => _step = _Step.select),
          ),
          AppButton.primary(
            key: const Key('transcription-convert'),
            label: context.tr('transcriptionStart'),
            onPressed:
                _busy ||
                    _modelsLoading ||
                    _selected.isEmpty ||
                    _modelVersion == null
                ? null
                : _convert,
          ),
        ]),
      ],
    );
  }

  Widget _modelLine(BuildContext context) {
    if (_modelsLoading) {
      return Row(
        key: const Key('transcription-models-loading'),
        children: [
          const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Text(context.tr('transcriptionModelsLoading')),
        ],
      );
    }
    if (_modelsError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _problem(
            context,
            _modelsError!,
            key: const Key('transcription-models-error'),
          ),
          const SizedBox(height: 8),
          AppButton(
            key: const Key('transcription-load-models'),
            label: context.tr('transcriptionRetry'),
            onPressed: _loadModels,
          ),
        ],
      );
    }
    final models = _listing?.models ?? const <ModelReleaseManifest>[];
    if (models.length > 1) {
      return SizedBox(
        width: 320,
        child: DropdownButtonFormField<String>(
          isExpanded: true,
          key: const Key('transcription-model'),
          initialValue: _modelVersion,
          decoration: InputDecoration(
            labelText: context.tr('transcriptionModel'),
          ),
          items: [
            for (final model in models)
              DropdownMenuItem(
                value: model.version,
                child: Text(model.version),
              ),
          ],
          onChanged: _busy
              ? null
              : (value) => setState(() => _modelVersion = value),
        ),
      );
    }
    if (_modelVersion == null) return const SizedBox.shrink();
    return Text(
      context
          .tr('transcriptionModelVersion')
          .replaceAll('{version}', _modelVersion!),
      key: const Key('transcription-model'),
      style: TextStyle(color: context.colors.textSecondary),
    );
  }

  Widget _convertBody(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    const stages = [
      'transcriptionStageModel',
      'transcriptionStagePrepare',
      'transcriptionStageRecognize',
    ];
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('transcriptionProgressTitle'),
                style: text.titleLarge,
              ),
              const SizedBox(height: 4),
              Text(
                context.tr('transcriptionProgressHint'),
                style: TextStyle(color: c.textSecondary),
              ),
              const SizedBox(height: 16),
              Semantics(
                liveRegion: true,
                container: true,
                child: Column(
                  key: const Key('transcription-progress'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < stages.length; i++)
                      _stageRow(context, i, context.tr(stages[i])),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stageRow(BuildContext context, int index, String label) {
    final c = context.colors;
    final done = index < _stage, active = index == _stage;
    final status = context.tr(
      done
          ? 'transcriptionStageDone'
          : active
          ? 'transcriptionStageActive'
          : 'transcriptionStageWaiting',
    );
    return Semantics(
      key: Key('transcription-stage-$index'),
      label: '$label, $status',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 20,
              child: done
                  ? AppIcon(AppIcons.checkmarkCircle, size: 20, color: c.icon)
                  : active
                  ? const Padding(
                      padding: EdgeInsets.all(2),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : AppIcon(AppIcons.circle, size: 20, color: c.iconSecondary),
            ),
            const SizedBox(width: 12),
            Text(
              label,
              style: TextStyle(
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                color: index > _stage ? c.textSecondary : c.text,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failedBody(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('transcriptionFailedTitle'),
                style: text.titleLarge,
              ),
              const SizedBox(height: 12),
              _problem(
                context,
                _failure ?? context.tr('transcriptionConvertFailed'),
                key: const Key('transcription-failure'),
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 24),
                child: Text(
                  context.tr('transcriptionNoteUnchanged'),
                  style: TextStyle(color: c.textSecondary),
                ),
              ),
              if (_notice != null) ...[
                const SizedBox(height: 12),
                Text(_notice!, key: const Key('transcription-notice')),
              ],
              const SizedBox(height: 20),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  AppButton(
                    key: const Key('transcription-back-to-selection'),
                    label: context.tr('transcriptionBackToSelection'),
                    onPressed: _busy ? null : _backToSelection,
                  ),
                  AppButton.primary(
                    key: const Key('transcription-retry'),
                    label: context.tr('transcriptionRetry'),
                    onPressed: _busy ? null : _retry,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The units of [passage] on the page: an inner item stands for its unit.
  Set<String> _unitsOf(TranscriptionPassage passage) => {
    for (final id in passage.sourceItemIds) _layout.unitOf(id) ?? id,
  };

  List<int> _partNumbers(TranscriptionPassage passage) {
    final units = _unitsOf(passage);
    return [
      for (final part in _parts)
        if (part.unitIds.any(units.contains)) part.number,
    ];
  }

  Widget _reviewBody(BuildContext context) {
    final draft = _draft!;
    final focused = draft.passages.where((p) => p.partId == _focusPassage);
    final focus = focused.isEmpty ? <String>{} : _unitsOf(focused.first);
    return LayoutBuilder(
      builder: (context, constraints) {
        final page = _pageView(
          selected: draft.selectedSourceItemIds.toSet(),
          focus: focus,
          marksAll: false,
        );
        final list = _reviewList(context, draft);
        if (constraints.maxWidth >= 900) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: page),
              const VerticalDivider(width: 1),
              SizedBox(width: 440, child: list),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: constraints.maxHeight * 0.4, child: page),
            const Divider(height: 1),
            Expanded(child: list),
          ],
        );
      },
    );
  }

  Widget _reviewList(BuildContext context, TranscriptionDraft draft) {
    final c = context.colors;
    final ready =
        !_sourceChanged &&
        !draft.needsReview &&
        draft.passages.isNotEmpty &&
        draft.passages.every((p) => p.feedbackAccepted);
    final list = ListView(
      key: const Key('transcription-review-passages'),
      padding: const EdgeInsets.all(16),
      children: [
        if (_sourceChanged || draft.needsReview)
          Card(
            key: const Key('transcription-source-changed'),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(context.tr('transcriptionSourceChanged')),
            ),
          ),
        Text(
          context.tr('transcriptionReviewSaved'),
          key: const Key('transcription-draft-saved'),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            AppButton(
              key: const Key('transcription-language-selected'),
              label: context.tr('transcriptionLanguagesSelected'),
              onPressed: _busy || _sourceChanged || _reviewSelected.isEmpty
                  ? null
                  : () => _configureLanguages({..._reviewSelected}),
            ),
            AppButton(
              key: const Key('transcription-language-all'),
              label: context.tr('transcriptionLanguagesAll'),
              onPressed: _busy || _sourceChanged
                  ? null
                  : () => _configureLanguages(
                      draft.passages
                          .where(_canReviewLanguage)
                          .map((p) => p.partId)
                          .toSet(),
                    ),
            ),
          ],
        ),
        for (var i = 0; i < draft.passages.length; i++)
          _passageCard(context, draft, i),
        const SizedBox(height: 16),
        if (!ready && !_sourceChanged && !draft.needsReview) ...[
          Text(
            context.tr('transcriptionAcceptEachFirst'),
            key: const Key('transcription-accept-hint'),
            style: TextStyle(color: c.textSecondary),
          ),
          const SizedBox(height: 8),
        ],
      ],
    );
    // A failed action and its retry stay in view while the passages scroll.
    // The list keeps its place in the tree, so its scroll position survives.
    final pending = draft.pendingFeedbackEvents.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_busy)
          Padding(
            key: const Key('transcription-submitting'),
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.tr(
                      _savingTyped
                          ? 'transcriptionSavingTyped'
                          : 'transcriptionSubmitting',
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (ready)
          Padding(
            key: const Key('transcription-submitted'),
            padding: const EdgeInsets.all(16),
            child: Text(context.tr('transcriptionSubmitted')),
          ),
        if (_error != null || pending)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_error != null)
                  _problem(
                    context,
                    _error!,
                    key: const Key('transcription-error'),
                  ),
                if (pending) ...[
                  const SizedBox(height: 8),
                  AppButton(
                    key: const Key('transcription-retry-feedback'),
                    label: context.tr('transcriptionRetryFeedback'),
                    onPressed: _busy ? null : _retryFeedback,
                  ),
                ],
              ],
            ),
          ),
        Expanded(child: list),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Align(
            alignment: Alignment.centerRight,
            child: AppButton.primary(
              key: const Key('transcription-accept-typed'),
              label: context.tr('transcriptionAcceptTyped'),
              onPressed: _busy || !ready ? null : _acceptTyped,
            ),
          ),
        ),
      ],
    );
  }

  Widget _passageCard(
    BuildContext context,
    TranscriptionDraft draft,
    int index,
  ) {
    final c = context.colors;
    final passage = draft.passages[index];
    final controller = _controllers.putIfAbsent(
      passage.partId,
      () => TextEditingController(text: passage.text),
    );
    final accepted = passage.feedbackAccepted;
    final focused = _focusPassage == passage.partId;
    final numbers = _partNumbers(passage);
    void show() => setState(() => _focusPassage = passage.partId);
    return Card(
      key: Key('transcription-passage-${passage.partId}'),
      margin: const EdgeInsets.only(top: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: focused ? c.selectionOutline : c.border,
          width: focused ? 2 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_canReviewLanguage(passage))
                  Checkbox(
                    key: Key('transcription-review-select-${passage.partId}'),
                    value: _reviewSelected.contains(passage.partId),
                    onChanged: _busy || _sourceChanged
                        ? null
                        : (value) => setState(() {
                            value == true
                                ? _reviewSelected.add(passage.partId)
                                : _reviewSelected.remove(passage.partId);
                          }),
                  ),
                Expanded(
                  child: Semantics(
                    button: true,
                    label: context.tr('transcriptionShowSource'),
                    child: InkWell(
                      key: Key('transcription-show-${passage.partId}'),
                      onTap: show,
                      borderRadius: BorderRadius.circular(4),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context
                                  .tr('transcriptionPassage')
                                  .replaceAll('{n}', '${index + 1}'),
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (numbers.isNotEmpty)
                              Text(
                                context
                                    .tr('transcriptionFromParts')
                                    .replaceAll('{parts}', numbers.join(', ')),
                                key: Key(
                                  'transcription-from-${passage.partId}',
                                ),
                                style: TextStyle(color: c.textSecondary),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  key: Key('transcription-up-${passage.partId}'),
                  tooltip: context.tr('transcriptionMoveUp'),
                  onPressed: _busy || index == 0
                      ? null
                      : () => _move(index, -1),
                  icon: const AppIcon(AppIcons.chevronUp),
                ),
                IconButton(
                  key: Key('transcription-down-${passage.partId}'),
                  tooltip: context.tr('transcriptionMoveDown'),
                  onPressed: _busy || index == draft.passages.length - 1
                      ? null
                      : () => _move(index, 1),
                  icon: const AppIcon(AppIcons.chevronDown),
                ),
              ],
            ),
            if (passage.uncertain)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  children: [
                    AppIcon(AppIcons.alertTriangle, size: 14, color: c.warning),
                    const SizedBox(width: 6),
                    Text(
                      context.tr('transcriptionUncertain'),
                      key: Key('transcription-uncertain-${passage.partId}'),
                    ),
                  ],
                ),
              ),
            if (passage.keepAsInk)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  context.tr('transcriptionKeptAsInk'),
                  key: Key('transcription-kept-ink-${passage.partId}'),
                ),
              )
            else ...[
              const SizedBox(height: 8),
              Text(
                context.tr('transcriptionPrediction'),
                style: TextStyle(color: c.textSecondary),
              ),
              const SizedBox(height: 4),
              SelectableText(
                passage.modelPrediction ??
                    context.tr('transcriptionPredictionUnavailable'),
                key: Key('transcription-prediction-${passage.partId}'),
              ),
              if (draft.language != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    context.tr('transcriptionRecognitionLanguage', {
                      'language': draft.language!,
                    }),
                    style: TextStyle(color: c.textSecondary),
                  ),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                key: ValueKey(
                  'transcription-label-language-${passage.partId}-${passage.recognitionLanguage ?? draft.language}',
                ),
                initialValue:
                    passage.recognitionLanguage ?? draft.language ?? 'en',
                decoration: InputDecoration(
                  labelText: context.tr('transcriptionLabelLanguage'),
                ),
                items: [
                  for (final e in {
                    ..._reviewLanguages,
                    if (passage.recognitionLanguage != null)
                      passage.recognitionLanguage!:
                          _reviewLanguages[passage.recognitionLanguage] ??
                          passage.recognitionLanguage!,
                    if (draft.language != null)
                      draft.language!:
                          _reviewLanguages[draft.language] ?? draft.language!,
                  }.entries)
                    DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: _busy || _sourceChanged
                    ? null
                    : (value) => _setReviewMetadata({
                        passage.partId,
                      }, recognitionLanguage: value),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                key: ValueKey(
                  'transcription-translation-language-${passage.partId}-${passage.translationLanguage}',
                ),
                initialValue: passage.translationLanguage ?? 'none',
                decoration: InputDecoration(
                  labelText: context.tr('transcriptionTranslationLanguage'),
                ),
                items: [
                  DropdownMenuItem(
                    value: 'none',
                    child: Text(context.tr('transcriptionNoTranslation')),
                  ),
                  for (final e in {
                    ..._reviewLanguages,
                    if (passage.translationLanguage != null)
                      passage.translationLanguage!:
                          _reviewLanguages[passage.translationLanguage] ??
                          passage.translationLanguage!,
                  }.entries)
                    DropdownMenuItem(value: e.key, child: Text(e.value)),
                ],
                onChanged: _busy || _sourceChanged
                    ? null
                    : (value) => _setReviewMetadata(
                        {passage.partId},
                        translationLanguage: value == 'none' ? null : value,
                        clearTranslation: value == 'none',
                      ),
              ),
              if (passage.translationLanguage != null) ...[
                const SizedBox(height: 12),
                TextField(
                  key: Key('transcription-translation-${passage.partId}'),
                  controller: _translationControllers.putIfAbsent(
                    passage.partId,
                    () =>
                        TextEditingController(text: passage.translation ?? ''),
                  ),
                  enabled: !_busy && !accepted && !_sourceChanged,
                  minLines: 1,
                  maxLines: 4,
                  decoration: InputDecoration(
                    labelText: context.tr('transcriptionTranslationText'),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                key: Key('transcription-text-${passage.partId}'),
                controller: controller,
                enabled: !_busy && !accepted && !_sourceChanged,
                minLines: 1,
                maxLines: 5,
                onTap: show,
                decoration: InputDecoration(
                  labelText: context.tr('transcriptionCorrectedText'),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (passage.kind == TranscriptionPassageKind.inkFallback)
                    AppButton(
                      key: Key('transcription-keep-ink-${passage.partId}'),
                      label: context.tr('transcriptionKeepInk'),
                      onPressed: _busy || accepted || _sourceChanged
                          ? null
                          : () => _keepInk(passage),
                    ),
                  AppButton(
                    key: Key('transcription-accept-text-${passage.partId}'),
                    label: accepted
                        ? context.tr('transcriptionTextAccepted')
                        : context.tr('transcriptionAcceptText'),
                    icon: accepted ? AppIcons.checkmarkCircle : null,
                    onPressed: _busy || accepted || _sourceChanged
                        ? null
                        : () => _acceptText(passage),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Where the owner is in the conversion: the current step is a green fill
/// with dark text (H7), done steps carry a check.
class _StepBar extends StatelessWidget {
  const _StepBar({required this.current});

  final int current;

  static const _labels = [
    'transcriptionStepSelect',
    'transcriptionStepCheck',
    'transcriptionStepConvert',
    'transcriptionStepReview',
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final summary = context
        .tr('transcriptionStepOf')
        .replaceAll('{n}', '${current + 1}')
        .replaceAll('{total}', '${_labels.length}')
        .replaceAll('{name}', context.tr(_labels[current]));
    return Semantics(
      key: const Key('transcription-steps'),
      container: true,
      label: summary,
      excludeSemantics: true,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            for (var i = 0; i < _labels.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: AppIcon(
                    AppIcons.chevronRight,
                    size: 12,
                    color: c.iconSecondary,
                  ),
                ),
              Container(
                key: Key('transcription-step-$i'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: i == current
                    ? BoxDecoration(
                        color: c.selection,
                        borderRadius: BorderRadius.circular(4),
                      )
                    : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (i < current) ...[
                      AppIcon(
                        AppIcons.checkmarkCircle,
                        size: 14,
                        color: c.icon,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      '${i + 1}. ${context.tr(_labels[i])}',
                      style: TextStyle(
                        fontWeight: i == current
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: i == current
                            ? c.onSelection
                            : i < current
                            ? c.text
                            : c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
