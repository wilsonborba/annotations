import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/tracking_manifest.dart';
import '../../../../dal/local/reports_private_cache.dart';
import '../../../../dal/remote/api_adapter.dart';
import '../../../../dal/remote/reports_api_adapter.dart';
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
          constraints: const BoxConstraints(maxWidth: 860),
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
    _papers = const {};
    _papersOf = null;
    _view = null;
    if (old.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final paper in old) {
          paper.dispose();
        }
      });
    }
  }

  @override
  void dispose() {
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
      final typed = view == 'typed';
      final text = Theme.of(context).textTheme;
      final accountId = _account?.userUuidId ?? '';
      final height = MediaQuery.sizeOf(context).height * .8;
      final reader = NoteReader(
        // A new reader for each view: its card handler belongs to one paper.
        key: ObjectKey(paper),
        handler: paper,
        reportsSource: _reportsSource,
        trustedReportsAccountId: accountId.isEmpty ? null : accountId,
        reportsLanguage: scope.preferences.locale,
        loadTaskCard: _loadTask,
        loadQuizCard: _loadQuiz,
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
          ReaderResources(
            key: ValueKey(('own-reader-resources', paper)),
            paper: paper,
            onOpen: (id) async {
              if (paper.locked) return;
              final attachments = AttachmentHandler(paper: paper);
              try {
                await openCard(context, attachments, id);
              } finally {
                attachments.dispose();
              }
            },
          ),
          SizedBox(
            key: Key('my-note-$view'),
            height: height < 480 ? 480 : height,
            child: typed
                ? Align(
                    // The formal page lines up with the title above it.
                    alignment: Alignment.topLeft,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 760),
                      child: reader,
                    ),
                  )
                : reader,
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
