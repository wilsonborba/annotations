import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb, Uint8List;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../../../core/tracking_manifest.dart';
import '../../../../dal/local/reports_private_cache.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/browser/browser_blob.dart';
import '../../../../dal/remote/reports_api_adapter.dart';
import '../../../../domain/models/local_note.dart';
import '../../../../domain/models/note_document.dart';
import '../../../../domain/models/note_provenance.dart';
import '../../../../domain/services/account_service.dart';
import '../../../../domain/services/my_notes_service.dart';
import '../../../../domain/services/note_autosave.dart';
import '../../../../domain/services/quiz_card_service.dart';
import '../../../../domain/services/read_only_store.dart';
import '../../../../domain/services/reports_embed_source.dart';
import '../../../../domain/services/task_card_service.dart';
import '../../components/account_menu.dart';
import '../../components/controls.dart';
import '../../components/icons.dart';
import '../../components/scope.dart';
import '../../components/shell.dart';
import '../../components/theme.dart';
import '../../components/tokens.dart';
import '../../handlers/paper_handler.dart';
import '../landing/landing_blocks.dart' show isPhone;
import '../typed/note_screen.dart';
import '../typed/reader_resources.dart';
import '../../handlers/attachment_handler.dart';
import '../paper/attachment_layer.dart' show openCard;

/// The address of the browser reader of the own note [id] (annotations#86).
String myNotePath(String id) =>
    '${AccountService.myNotesPath}/${Uri.encodeComponent(id)}';

/// Private data of the live session: it loads when the session is signed in,
/// loads again when the session changes, and is dropped when it ends. A
/// refused call signs out once, with no loop.
mixin _SessionData<W extends StatefulWidget, T> on State<W> {
  Future<T>? _data;
  int? _dataRevision;
  AccountService? _account;

  /// The private request of this page.
  Future<T> fetch(MyNotesService service);

  /// The data of the old session is gone: drop what was made from it.
  void forget() {}

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final account = AppScope.of(context).account;
    if (account != _account) {
      _account?.removeListener(_changed);
      _data = null;
      _dataRevision = null;
      forget();
      _account = account?..addListener(_changed);
      _changed();
    }
  }

  @override
  void dispose() {
    _account?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    final account = _account;
    if (account?.signedIn == true) {
      if (_data == null || _dataRevision != account!.sessionRevision) {
        load();
      }
    } else if (_data != null || _dataRevision != null) {
      forget();
      setState(() {
        _data = null;
        _dataRevision = null;
      });
    }
  }

  void load() {
    final account = _account;
    final service = AppScope.of(context).myNotes;
    if (service == null) return;
    if (account?.signedIn != true) return;
    final guard = account!.captureSessionGuard();
    final data = fetch(service).then((value) {
      if (!account.isCurrentSession(guard)) {
        unawaited(account.check());
        throw const MyNotesError(0);
      }
      return value;
    });
    // A refused call: the session is dead. Signed out once, no loop.
    data.then(
      (_) {},
      onError: (Object e) {
        if (!account.isCurrentSession(guard)) {
          unawaited(account.check());
        } else if (e is MyNotesError && e.refused) {
          account.expireIfCurrent(guard);
        }
      },
    );
    forget();
    setState(() {
      _data = data;
      _dataRevision = guard.revision;
    });
  }

  /// The page column, with the checking, signed-out, error and loading
  /// states of the session data around [content].
  Widget sessionPage(
    BuildContext context, {
    required String returnTo,
    required Widget Function(BuildContext context, T data) content,
    Widget? header,
    double maxWidth = 860,
  }) {
    final account = _account;
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isPhone(context) ? 20 : 48,
        vertical: 40,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ?header,
              if (account == null || account.status == AccountStatus.checking)
                const SizedBox(key: Key('my-notes-checking'), height: 40)
              else if (!account.signedIn)
                _SignedOut(returnTo: returnTo)
              else
                FutureBuilder<T>(
                  key: ValueKey((account, account.sessionRevision)),
                  future: _data,
                  builder: (context, snap) {
                    if (snap.hasError) {
                      final error = snap.error;
                      if (error is MyNotesError && error.missing) {
                        return const _MissingNote();
                      }
                      return track(
                        'account.notes.retry',
                        LoadError(
                          key: const Key('my-notes-error'),
                          retry: load,
                        ),
                      );
                    }
                    if (!snap.hasData) {
                      return const Center(
                        key: Key('my-notes-loading'),
                        child: CircularProgressIndicator(),
                      );
                    }
                    return content(context, snap.data as T);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `/v1/me/notes`: the signed-in user's synced notes, read only in the
/// browser (F2 point 4: the browser gains no private-note editing). A note
/// opens in the reader (annotations#86).
class MyNotesPage extends StatefulWidget {
  const MyNotesPage({super.key});

  @override
  State<MyNotesPage> createState() => _MyNotesPageState();
}

class _MyNotesPageState extends State<MyNotesPage>
    with _SessionData<MyNotesPage, List<MyNoteSummary>> {
  @override
  Future<List<MyNoteSummary>> fetch(MyNotesService service) => service.list();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return sessionPage(
      context,
      returnTo: AccountService.myNotesPath,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(context.tr('myNotes'), style: text.headlineMedium),
          const SizedBox(height: 8),
          Text(
            context.tr('myNotesLead'),
            style: text.bodyLarge!.copyWith(
              color: context.colors.textSecondary,
            ),
          ),
          const SizedBox(height: 32),
        ],
      ),
      content: (context, notes) => notes.isEmpty
          ? Text(
              context.tr('myNotesEmpty'),
              key: const Key('my-notes-empty'),
              style: text.bodyLarge,
            )
          : Column(
              key: const Key('my-notes-list'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final note in notes) _NoteRow(note)],
            ),
    );
  }
}

/// `/v1/me/notes/<id>` (annotations#86): one synced note of the signed-in
/// user, read only in the browser. It shows what the installed apps show:
/// handwriting, drawings, typed text, images, tables, links, files, tasks,
/// quizzes and Reports cards. Files come from the account's file routes;
/// Reports data is kept only while the page is open.
class MyNotePage extends StatefulWidget {
  const MyNotePage({super.key, required this.noteId});

  final String noteId;

  @override
  State<MyNotePage> createState() => _MyNotePageState();
}

class _MyNotePageState extends State<MyNotePage>
    with _SessionData<MyNotePage, MyNoteDetail> {
  MyNoteDetail? _papersOf;
  Map<String, PaperHandler> _papers = const {};
  OwnerNoteMedia? _media;

  /// The representation on screen; null until the note loads.
  String? _view;
  ReportsEmbedSource? _reports;

  @override
  Future<MyNoteDetail> fetch(MyNotesService service) =>
      service.detail(widget.noteId);

  @override
  void forget() {
    // The readers of the old data leave the tree in the next frame.
    final old = _papers.values.toList();
    final oldMedia = _media;
    _papers = const {};
    _papersOf = null;
    _media = null;
    _view = null;
    if (old.isNotEmpty || oldMedia != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldMedia?.dispose();
        for (final paper in old) {
          paper.dispose();
        }
      });
    }
  }

  @override
  void dispose() {
    _media?.dispose();
    _media = null;
    for (final paper in _papers.values) {
      paper.dispose();
    }
    super.dispose();
  }

  /// One read-only handler per representation of [note], made once.
  Map<String, PaperHandler> _papersFor(MyNoteDetail note, MyNotesService api) {
    if (!identical(_papersOf, note)) {
      forget();
      final media = OwnerNoteMedia(api);
      _media = media;
      _papersOf = note;
      _papers = {
        for (final MapEntry(key: name, value: doc) in note.documents.entries)
          name: PaperHandler(
            noteId: note.summary.id,
            title: note.summary.title,
            document: NoteDocument.fromJson(
              doc.document,
              schema: DocumentSchema(
                name == 'typed'
                    ? DocumentFamily.typed.schemaName
                    : DocumentFamily.original.schemaName,
                doc.schemaVersion,
              ),
            ),
            autosave: NoteAutosave(ReadOnlyNoteStore(media: media)),
          ),
      };
    }
    return _papers;
  }

  Future<void> _retryFile(PaperHandler paper, String fileId) async {
    _media?.retry(fileId);
    paper.files.reload(fileId);
  }

  Future<void> _retryAllFailedFiles(PaperHandler paper) async {
    final ids = _media?.failedFileIds ?? const <String>[];
    for (final fileId in ids) {
      _media?.retry(fileId);
      paper.files.reload(fileId);
    }
  }

  static bool _isPreviewableAttachment(LocalAttachment file) {
    final type = file.type.toLowerCase();
    final lowerName = file.name.toLowerCase();
    return type.startsWith('image/') ||
        type == 'application/pdf' ||
        type.startsWith('text/') ||
        type == 'application/json' ||
        lowerName.endsWith('.txt') ||
        lowerName.endsWith('.csv') ||
        lowerName.endsWith('.md') ||
        lowerName.endsWith('.json') ||
        lowerName.endsWith('.pdf');
  }

  Future<void> _openCardOrPreview(
    BuildContext context,
    PaperHandler paper,
    String id,
  ) async {
    if (paper.locked) return;
    final doc = paper.document.toJson();
    final rawList = doc['items'] ?? doc['blocks'];
    Map<String, Object?>? item;
    if (rawList is List) {
      for (final entry in rawList.whereType<Map>()) {
        if (entry['id'] == id) {
          item = Map<String, Object?>.from(entry);
          break;
        }
      }
    }
    final fileId = item?['file_id'] as String?;
    if (fileId == null) {
      final attachments = AttachmentHandler(paper: paper);
      try {
        await openCard(context, attachments, id);
      } finally {
        attachments.dispose();
      }
      return;
    }

    final file = await paper.autosave.files.attachment(fileId);
    final bytes = file == null
        ? null
        : await paper.autosave.files.readAttachment(fileId);
    if (!context.mounted) return;
    if (file == null || bytes == null || _media?.hasFailed(fileId) == true) {
      showAppToast(
        context,
        context.tr('cardOpenFailed'),
        tone: AppToastTone.warning,
      );
      return;
    }
    if (!_isPreviewableAttachment(file)) {
      final attachments = AttachmentHandler(paper: paper);
      try {
        await openCard(context, attachments, id);
      } finally {
        attachments.dispose();
      }
      return;
    }

    await showAppDialog<void>(
      context,
      (dialogContext) => _AttachmentPreviewDialog(
        file: file,
        bytes: bytes,
        onOpenInNewTab: kIsWeb
            ? () => openBytesInNewTab(bytes, file.type)
            : null,
        onDownload: () async {
          final attachments = AttachmentHandler(paper: paper);
          try {
            await attachments.saveCopy(id);
          } finally {
            attachments.dispose();
          }
        },
      ),
    );
  }

  ReportsEmbedSource get _reportsSource => _reports ??= ReportsEmbedSource(
    api: ReportsApiAdapter(
      headersProvider: ({required bool mutation}) async =>
          ReportsApiAdapter.browserSessionHeaders(mutation: mutation),
    ),
    cache: const NoReportsPrivateCache(),
  );

  Future<TaskSummary?> _loadTask(String taskId) async {
    final api = AppScope.of(context).myNotes;
    if (api == null) return null;
    final service = TaskCardService(
      ApiAdapter(client: api.client, base: api.apiBase),
    );
    const cardId = 'my-note-task-card';
    service.attachCard(cardId, taskId, isInstant: false);
    await service.refreshTask(taskId);
    return service.card(cardId)?.cached;
  }

  Future<QuizSummary?> _loadQuiz(String quizId) async {
    final api = AppScope.of(context).myNotes;
    if (api == null) return null;
    return QuizCardService(
      ApiAdapter(client: api.client, base: api.apiBase),
    ).readOwnerSummary(quizId);
  }

  @override
  Widget build(BuildContext context) => sessionPage(
    context,
    returnTo: myNotePath(widget.noteId),
    maxWidth: 1160,
    content: (context, note) {
      final scope = AppScope.of(context);
      final papers = _papersFor(note, scope.myNotes!);
      if (papers.isEmpty) return const _MissingNote();
      final view = papers.containsKey(_view)
          ? _view!
          : papers.containsKey(note.main)
          ? note.main
          : papers.keys.first;
      final paper = papers[view]!;
      final media = _media;
      final typed = view == 'typed';
      final text = Theme.of(context).textTheme;
      final accountId = _account?.userUuidId ?? '';
      final viewportHeight = (MediaQuery.sizeOf(context).height - 200).clamp(
        560.0,
        920.0,
      );
      final reader = NoteReader(
        // A new reader for each view: its card handler belongs to one paper.
        key: ObjectKey(paper),
        handler: paper,
        reportsSource: _reportsSource,
        trustedReportsAccountId: accountId.isEmpty ? null : accountId,
        reportsLanguage: scope.preferences.locale,
        loadTaskCard: _loadTask,
        loadQuizCard: _loadQuiz,
        onOpenCard: (id) => _openCardOrPreview(context, paper, id),
        shrinkWrap: typed,
      );
      return Column(
        key: const Key('my-note'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            note.summary.title.isEmpty
                ? context.tr('untitledNote')
                : note.summary.title,
            key: const Key('my-note-title'),
            style: text.headlineMedium,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _NoteHistory(note.summary),
              _StateChip(published: note.summary.published),
            ],
          ),
          if (papers.length > 1) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: track(
                'account.note.view',
                SegmentedButton<String>(
                  key: const Key('my-note-switch'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 'original',
                      label: Text(context.tr('viewOriginal')),
                    ),
                    ButtonSegment(
                      value: 'typed',
                      label: Text(context.tr('viewTyped')),
                    ),
                  ],
                  selected: {view},
                  onSelectionChanged: (v) => setState(() => _view = v.first),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (media != null)
            ListenableBuilder(
              listenable: media,
              builder: (context, _) {
                if (!media.hasFailures) return const SizedBox.shrink();
                final c = context.colors;
                return Container(
                  key: const Key('my-note-media-error'),
                  padding: const EdgeInsets.all(12),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: c.subtle,
                    borderRadius: BorderRadius.circular(appRadius),
                    border: Border.all(color: c.danger),
                  ),
                  child: Row(
                    children: [
                      AppIcon(AppIcons.alertDiamond, size: 18, color: c.danger),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr('readerMediaLoadError'),
                          style: text.bodyMedium,
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: const Key('my-note-media-retry'),
                        onPressed: () => _retryAllFailedFiles(paper),
                        child: Text(context.tr('retry')),
                      ),
                    ],
                  ),
                );
              },
            ),
          ReaderResources(
            key: ValueKey(('own-reader-resources', paper)),
            paper: paper,
            isFileFailed: (fileId) => _media?.hasFailed(fileId) == true,
            onRetryFile: (fileId) => _retryFile(paper, fileId),
            onOpen: (id) => _openCardOrPreview(context, paper, id),
          ),
          if (typed)
            Align(
              key: Key('my-note-$view'),
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: reader,
              ),
            )
          else
            SizedBox(
              key: Key('my-note-$view'),
              height: viewportHeight,
              child: reader,
            ),
        ],
      );
    },
  );
}

String _day(DateTime time) => time.toIso8601String().split('T').first;

class _SignedOut extends StatelessWidget {
  const _SignedOut({required this.returnTo});

  /// The page to show after the sign in.
  final String returnTo;

  @override
  Widget build(BuildContext context) => Column(
    key: const Key('my-notes-signed-out'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        context.tr('myNotesSignedOut'),
        style: Theme.of(context).textTheme.bodyLarge,
      ),
      const SizedBox(height: 16),
      track(
        'account.notes.sign_in',
        AppButton.primary(
          key: const Key('my-notes-sign-in'),
          label: context.tr('signIn'),
          onPressed: () => signInOrOpen(context, returnTo: returnTo),
        ),
      ),
    ],
  );
}

/// The note is not in this account, or it was deleted: no retry, because
/// trying again cannot show it.
class _MissingNote extends StatelessWidget {
  const _MissingNote();

  @override
  Widget build(BuildContext context) => Padding(
    key: const Key('my-note-missing'),
    padding: const EdgeInsets.symmetric(vertical: 48),
    child: Column(
      children: [
        Text(context.tr('notFound')),
        const SizedBox(height: 12),
        track(
          'account.note.back',
          AppButton(
            label: context.tr('myNotes'),
            icon: AppIcons.chevronLeft,
            onPressed: () => context.go(AccountService.myNotesPath),
          ),
        ),
      ],
    ),
  );
}

class _StateChip extends StatelessWidget {
  const _StateChip({required this.published});

  final bool published;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: published ? c.selection : c.subtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: published ? c.selectionOutline : c.border),
      ),
      child: Text(
        context.tr(published ? 'notePublished' : 'notePrivate'),
        style: Theme.of(context).textTheme.labelMedium!.copyWith(
          color: published ? c.onSelection : c.text,
        ),
      ),
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow(this.note);

  final MyNoteSummary note;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    return track(
      'account.notes.open',
      InkWell(
        key: Key('my-note-${note.id}'),
        onTap: () => context.go(myNotePath(note.id)),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 16),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      note.title.isEmpty
                          ? context.tr('untitledNote')
                          : note.title,
                      style: text.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    _NoteHistory(note),
                  ],
                ),
              ),
              _StateChip(published: note.published),
              const SizedBox(width: 12),
              AppIcon(AppIcons.chevronRight, size: 18, color: c.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

/// Read-only cloud history never claims that every device has finished syncing.
class _NoteHistory extends StatelessWidget {
  const _NoteHistory(this.note);
  final MyNoteSummary note;

  String _stamp(DateTime value) {
    final local = value.toLocal();
    return '${_day(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  String _activity(BuildContext context, NoteActivity? activity) {
    final unknown = context.tr('noteHistoryUnavailable');
    if (activity == null) return unknown;
    final platform = switch (activity.platform) {
      'linux' => 'Linux',
      'android' => 'Android',
      'macos' => 'macOS',
      'windows' => 'Windows',
      'ios' => 'iOS',
      'web' => 'Web',
      _ => activity.platform,
    };
    final actor = activity.actorName?.trim().isNotEmpty == true
        ? activity.actorName!
        : activity.actorId?.trim().isNotEmpty == true
        ? activity.actorId!
        : unknown;
    return '${_stamp(activity.at)} · $platform · $actor';
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.bodySmall!.copyWith(color: context.colors.textSecondary);
    final cloud = [
      context.tr('noteHistoryCloud'),
      if (note.revision != null)
        context.tr('noteHistoryRevision', {'revision': '${note.revision}'}),
    ].join(' · ');
    return Tooltip(
      message: context.tr('noteHistoryHelp'),
      child: Column(
        key: Key('note-history-${note.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${context.tr('noteHistoryCreated')}: ${_activity(context, note.provenance?.origin)}',
            style: style,
          ),
          Text(
            '${context.tr('noteHistoryEdited')}: ${_activity(context, note.provenance?.lastContentEdit)}',
            style: style,
          ),
          const SizedBox(height: 4),
          Text(cloud, style: style.copyWith(fontWeight: FontWeight.w600)),
          Text(
            '${context.tr('noteHistoryReceived')}: ${note.createdAt == null ? context.tr('noteHistoryUnavailable') : _stamp(note.createdAt!)}',
            style: style,
          ),
          Text(
            '${context.tr('noteHistorySaved')}: ${note.updatedAt.millisecondsSinceEpoch <= 0 ? context.tr('noteHistoryUnavailable') : _stamp(note.updatedAt)}',
            style: style,
          ),
        ],
      ),
    );
  }
}

class _AttachmentPreviewDialog extends StatelessWidget {
  const _AttachmentPreviewDialog({
    required this.file,
    required this.bytes,
    required this.onDownload,
    this.onOpenInNewTab,
  });

  final LocalAttachment file;
  final Uint8List bytes;
  final Future<void> Function() onDownload;
  final bool Function()? onOpenInNewTab;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Theme.of(context).textTheme;
    final type = file.type.toLowerCase();
    final lowerName = file.name.toLowerCase();
    final isImage = type.startsWith('image/');
    final isPdf = type == 'application/pdf' || lowerName.endsWith('.pdf');
    final size = MediaQuery.sizeOf(context);
    final dialogWidth = (size.width * 0.85).clamp(280.0, 960.0);
    final dialogHeight = (size.height * 0.72).clamp(280.0, 720.0);

    Widget content;
    if (isImage) {
      content = InteractiveViewer(
        minScale: 0.5,
        maxScale: 4,
        child: Center(
          child: Image.memory(
            bytes,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => Center(
              child: Text(context.tr('readerFileLoadFailed')),
            ),
          ),
        ),
      );
    } else if (isPdf) {
      content = PdfViewer.data(
        bytes,
        sourceName: file.name,
        params: PdfViewerParams(
          errorBannerBuilder: (context, error, stackTrace, documentRef) =>
              Center(
                child: Text(
                  context.tr('readerFileLoadFailed'),
                  style: text.bodyMedium,
                ),
              ),
        ),
      );
    } else {
      content = SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SelectableText(
          utf8.decode(bytes, allowMalformed: true),
          style: text.bodyMedium?.copyWith(fontFamily: 'monospace'),
        ),
      );
    }

    return AppDialog(
      key: const Key('reader-attachment-preview-dialog'),
      title: file.name,
      content: SizedBox(
        width: dialogWidth,
        height: dialogHeight,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: c.page,
            borderRadius: BorderRadius.circular(appRadius),
            border: Border.all(color: c.border),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(appRadius),
            child: content,
          ),
        ),
      ),
      actions: [
        if (onOpenInNewTab != null)
          AppButton(
            key: const Key('reader-preview-open-tab'),
            label: context.tr('readerOpenInNewTab'),
            icon: AppIcons.openIn,
            onPressed: () => onOpenInNewTab!.call(),
          ),
        AppButton(
          key: const Key('reader-preview-download'),
          label: context.tr('download'),
          icon: AppIcons.download,
          onPressed: () => onDownload(),
        ),
        AppButton(
          key: const Key('reader-preview-close'),
          label: context.tr('close'),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
