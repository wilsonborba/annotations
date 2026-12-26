import '../../dal/remote/api_adapter.dart';

enum NoteViewMode { original, typed }

final class DiscoveryQuery {
  final String q;
  final String? authorId;
  final String? language;
  final String? tag;
  final String? projectId;
  final int limit;

  const DiscoveryQuery({
    this.q = '',
    this.authorId,
    this.language,
    this.tag,
    this.projectId,
    this.limit = 20,
  });

  Map<String, String> toQueryParams({String? browseToken, String? cursor}) => {
    if (q.trim().isNotEmpty) 'q': q.trim(),
    if (authorId != null && authorId!.isNotEmpty) 'author_id': authorId!,
    if (language != null && language!.isNotEmpty) 'language': language!,
    if (tag != null && tag!.isNotEmpty) 'tag': tag!,
    if (projectId != null && projectId!.isNotEmpty) 'project_id': projectId!,
    if (browseToken != null && browseToken.isNotEmpty)
      'browse_token': browseToken,
    if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
    'limit': '$limit',
  };
}

final class PublicNoteSummary {
  final String id;
  final String title;
  final String authorId;
  final String authorName;
  final String? projectId;
  final List<String> tags;

  /// Card fields of the public header (annotations#40): summary, language,
  /// published views and the publication time in Unix seconds.
  final String? summary;
  final String language;
  final List<String> views;
  final int publishedAt;

  const PublicNoteSummary({
    required this.id,
    required this.title,
    required this.authorId,
    required this.authorName,
    this.projectId,
    this.tags = const [],
    this.summary,
    this.language = '',
    this.views = const [],
    this.publishedAt = 0,
  });

  factory PublicNoteSummary.fromJson(Map<String, dynamic> j) =>
      PublicNoteSummary(
        id: '${j['note_id'] ?? j['id'] ?? ''}',
        title: '${j['title'] ?? 'Untitled note'}',
        authorId: '${j['author_id'] ?? ''}',
        authorName: '${j['author_name'] ?? ''}',
        projectId: j['project_id'] as String?,
        tags: ((j['tags'] as List?) ?? const []).map((e) => '$e').toList(),
        summary: j['summary'] as String?,
        language: '${j['language'] ?? ''}',
        views: ((j['views'] as List?) ?? const []).map((e) => '$e').toList(),
        publishedAt: (j['published_at'] as num?)?.toInt() ?? 0,
      );
}

final class DiscoveryPage {
  final List<PublicNoteSummary> items;
  final String? nextCursor;
  final String? browseToken;

  const DiscoveryPage({required this.items, this.nextCursor, this.browseToken});

  factory DiscoveryPage.fromJson(Map<String, dynamic> j) => DiscoveryPage(
    items: ((j['items'] as List?) ?? const [])
        .map(
          (e) =>
              PublicNoteSummary.fromJson(Map<String, dynamic>.from(e as Map)),
        )
        .toList(),
    nextCursor: j['next_cursor'] as String?,
    browseToken: j['browse_token'] as String?,
  );
}

final class ReaderEmbed {
  final String kind;
  final String refId;
  final bool restricted;
  final String? publicShareId;
  final Map<String, dynamic>? payload;

  const ReaderEmbed({
    required this.kind,
    required this.refId,
    required this.restricted,
    this.publicShareId,
    this.payload,
  });

  factory ReaderEmbed.fromJson(Map<String, dynamic> j) {
    final isRestricted = (j['restricted'] as bool?) ?? false;
    final shareId = (j['public_share_id'] as String?)?.trim();
    final hasPublicTask =
        !isRestricted &&
        j['kind'] == 'task_card' &&
        shareId != null &&
        shareId.isNotEmpty &&
        (j['title'] as String?)?.trim().isNotEmpty == true;
    Map<String, dynamic>? parsedPayload;
    if (!isRestricted) {
      if (j['payload'] is Map) {
        parsedPayload = Map<String, dynamic>.from(j['payload'] as Map);
      } else if (hasPublicTask) {
        parsedPayload = {
          'public_share_id': shareId,
          'title': j['title'],
          if (j['status'] != null) 'status': j['status'],
          if (j['due_date'] != null) 'due_date': j['due_date'],
        };
      }
    }
    return ReaderEmbed(
      kind: '${j['kind'] ?? 'embed'}',
      refId:
          '${j['report_id'] ?? j['task_id'] ?? j['quiz_id'] ?? j['ref_id'] ?? j['id'] ?? ''}',
      restricted: isRestricted,
      publicShareId: !isRestricted && shareId != null && shareId.isNotEmpty
          ? shareId
          : null,
      payload: parsedPayload,
    );
  }
}

final class ReaderNoteView {
  final String noteId;
  final String title;
  final NoteViewMode activeView;
  final bool hasOriginal;
  final bool hasTyped;
  final bool canSwitchView;
  final bool isTypedStale;
  final Map<NoteViewMode, Map<String, dynamic>> documentsByView;
  final Map<NoteViewMode, int> schemaVersionsByView;
  final List<ReaderEmbed> embeds;
  final Map<String, dynamic> raw;

  const ReaderNoteView({
    required this.noteId,
    required this.title,
    required this.activeView,
    required this.hasOriginal,
    required this.hasTyped,
    required this.canSwitchView,
    required this.isTypedStale,
    this.documentsByView = const {},
    this.schemaVersionsByView = const {},
    required this.embeds,
    required this.raw,
  });

  Map<String, dynamic>? get activeDocument => documentsByView[activeView];
  int get activeSchemaVersion => schemaVersionsByView[activeView] ?? 1;

  static NoteViewMode selectView({
    required NoteViewMode mainView,
    required bool hasOriginal,
    required bool hasTyped,
    NoteViewMode? requestedView,
  }) {
    if (requestedView == NoteViewMode.original && hasOriginal) {
      return NoteViewMode.original;
    }
    if (requestedView == NoteViewMode.typed && hasTyped) {
      return NoteViewMode.typed;
    }
    if (mainView == NoteViewMode.original && hasOriginal) {
      return NoteViewMode.original;
    }
    if (mainView == NoteViewMode.typed && hasTyped) {
      return NoteViewMode.typed;
    }
    if (hasOriginal) return NoteViewMode.original;
    return NoteViewMode.typed;
  }

  static List<ReaderEmbed> _extractEmbedsFromDocument(
    Map<String, dynamic>? doc,
  ) {
    if (doc == null) return const [];
    const embedKinds = {
      'reports_embed',
      'report_embed',
      'task_card',
      'quiz_card',
    };
    final found = <ReaderEmbed>[];
    for (final key in const ['items', 'blocks']) {
      final list = doc[key];
      if (list is! List) continue;
      for (final rawItem in list) {
        if (rawItem is! Map) continue;
        final item = Map<String, dynamic>.from(rawItem);
        if (embedKinds.contains('${item['kind'] ?? ''}')) {
          found.add(ReaderEmbed.fromJson(item));
        }
      }
    }
    return found;
  }

  factory ReaderNoteView.fromJson(
    Map<String, dynamic> j, {
    NoteViewMode? requestedView,
  }) {
    final reps =
        (j['representations'] as List?)
            ?.whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList() ??
        const <Map<String, dynamic>>[];
    final docs = <NoteViewMode, Map<String, dynamic>>{};
    final schemaVersions = <NoteViewMode, int>{};
    for (final rep in reps) {
      final mode = '${rep['representation'] ?? ''}' == 'typed'
          ? NoteViewMode.typed
          : NoteViewMode.original;
      if (rep['document'] is Map) {
        docs[mode] = Map<String, dynamic>.from(rep['document'] as Map);
      }
      final version = (rep['schema_version'] as num?)?.toInt();
      if (version != null && version > 0) {
        schemaVersions[mode] = version;
      }
    }

    final viewsList = (j['views'] as List?)?.map((e) => '$e').toSet();
    final hasOriginal = viewsList != null
        ? viewsList.contains('original')
        : (docs.containsKey(NoteViewMode.original) ||
              ((j['has_original'] as bool?) ?? (j['original'] != null)));
    final hasTyped = viewsList != null
        ? viewsList.contains('typed')
        : (docs.containsKey(NoteViewMode.typed) ||
              ((j['has_typed'] as bool?) ?? (j['typed'] != null)));
    final mainView =
        '${j['default_view'] ?? j['main_view'] ?? 'original'}' == 'typed'
        ? NoteViewMode.typed
        : NoteViewMode.original;
    final activeView = selectView(
      mainView: mainView,
      hasOriginal: hasOriginal,
      hasTyped: hasTyped,
      requestedView: requestedView,
    );
    final docEmbeds = _extractEmbedsFromDocument(docs[activeView]);
    final embeds = docEmbeds.isNotEmpty
        ? docEmbeds
        : ((j['embeds'] as List?) ?? const [])
              .map(
                (e) =>
                    ReaderEmbed.fromJson(Map<String, dynamic>.from(e as Map)),
              )
              .toList();
    return ReaderNoteView(
      noteId: '${j['note_id'] ?? j['id'] ?? ''}',
      title: '${j['title'] ?? 'Untitled note'}',
      activeView: activeView,
      hasOriginal: hasOriginal,
      hasTyped: hasTyped,
      canSwitchView:
          (j['can_switch_view'] as bool?) ?? (hasOriginal && hasTyped),
      isTypedStale:
          (j['typed_uses_earlier_revision'] as bool?) ??
          (j['typed_stale'] as bool?) ??
          false,
      documentsByView: docs,
      schemaVersionsByView: schemaVersions,
      embeds: embeds,
      raw: j,
    );
  }
}

/// Adapters for public discovery (`GET /public/notes`, authors, projects),
/// public reader, and read-only own synced notes (`GET /notes`) (annotations#39).
class DiscoveryReaderAdapter {
  final ApiAdapter api;

  DiscoveryReaderAdapter(this.api);

  Future<DiscoveryPage> listPublicNotes(
    DiscoveryQuery query, {
    String? browseToken,
    String? cursor,
  }) async {
    final json = await api.request(
      '/public/notes',
      query: query.toQueryParams(browseToken: browseToken, cursor: cursor),
    );
    return DiscoveryPage.fromJson(json);
  }

  Future<ReaderNoteView> getPublicNote(
    String noteId, {
    NoteViewMode? view,
    String? language,
  }) async {
    final json = await api.request(
      '/public/notes/$noteId',
      query: {
        if (view != null) 'view': view.name,
        if (language != null && language.isNotEmpty) 'language': language,
      },
    );
    return ReaderNoteView.fromJson(json, requestedView: view);
  }

  Future<Map<String, dynamic>> getAuthor(String authorId) =>
      api.request('/public/authors/$authorId');

  Future<Map<String, dynamic>> getAuthorProjects(
    String authorId, {
    String? cursor,
    int limit = 20,
  }) => api.request(
    '/public/authors/$authorId/projects',
    query: {
      if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      'limit': '$limit',
    },
  );

  Future<Map<String, dynamic>> getProject(String projectId) =>
      api.request('/public/projects/$projectId');

  Future<DiscoveryPage> listMySyncedNotes({
    String? cursor,
    int limit = 20,
  }) async {
    final json = await api.request(
      '/notes',
      query: {
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        'limit': '$limit',
      },
    );
    return DiscoveryPage.fromJson(json);
  }

  Future<ReaderNoteView> getMySyncedNote(
    String noteId, {
    NoteViewMode? view,
  }) async {
    final json = await api.request(
      '/notes/$noteId',
      query: {if (view != null) 'view': view.name},
    );
    return ReaderNoteView.fromJson(json, requestedView: view);
  }
}

/// Preserves search, filters, cursor, browse_token, items, and scroll offset
/// across navigation into a note and back (annotations#39 checklist).
class DiscoveryFeedController {
  final DiscoveryReaderAdapter adapter;
  DiscoveryQuery query;
  final List<PublicNoteSummary> items = [];
  final Set<String> _seenIds = {};
  String? browseToken;
  String? nextCursor;
  double scrollOffset = 0;

  DiscoveryFeedController({
    required this.adapter,
    this.query = const DiscoveryQuery(),
  });

  Future<void> refresh(DiscoveryQuery newQuery) async {
    query = newQuery;
    items.clear();
    _seenIds.clear();
    browseToken = null;
    nextCursor = null;
    scrollOffset = 0;
    final page = await adapter.listPublicNotes(query);
    _appendPage(page);
  }

  Future<void> loadMore() async {
    if (nextCursor == null || nextCursor!.isEmpty) return;
    final page = await adapter.listPublicNotes(
      query,
      browseToken: browseToken,
      cursor: nextCursor,
    );
    _appendPage(page);
  }

  void _appendPage(DiscoveryPage page) {
    browseToken = page.browseToken ?? browseToken;
    nextCursor = page.nextCursor;
    for (final item in page.items) {
      if (_seenIds.add(item.id)) {
        items.add(item);
      }
    }
  }
}

/// A public document the editor model can read: the public projection strips
/// private card payloads and leaves only id, kind, geometry, card reference, and
/// `restricted: true`. Client [NoteDocument.fromJson] still requires `mode` and
/// `source` on `reports_embed`, so this injects neutral `'live'` / `'reports'`
/// placeholders while preserving `restricted: true`. Paper/typed readers draw a
/// lock placeholder and block card open handlers on `restricted == true`.
Map<String, dynamic> readablePublicDocument(Map<String, dynamic> document) {
  Object? fix(Object? item) {
    if (item is! Map || item['restricted'] != true) return item;
    final kind = item['kind'];
    return {
      ...item,
      if (kind == 'reports_embed') ...{
        'report_id': item['report_id'] ?? '',
        'mode': item['mode'] ?? 'live',
        'source': item['source'] ?? 'reports',
      },
      if (kind == 'task_card') ...{
        'task_id': item['task_id'] ?? '',
      },
      if (kind == 'quiz_card' &&
          item['study_id'] == null &&
          item['quiz_id'] == null) ...{
        'quiz_id': '',
      },
    };
  }

  return {
    ...document,
    for (final key in ['items', 'blocks'])
      if (document[key] is List) key: [for (final i in document[key]) fix(i)],
  };
}
