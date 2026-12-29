import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/landing_settings.dart';
import '../../dal/remote/api_adapter.dart';
import '../models/local_note.dart';
import '../models/note_document.dart';
import 'local_note_store.dart';

/// Live step notification emitted by `POST /tasks/ai-extract/stream`.
final class AiTaskExtractProgress {
  const AiTaskExtractProgress({
    required this.stage,
    required this.label,
    this.chars,
    this.elapsedMs = 0,
  });

  final String stage;
  final String label;
  final int? chars;
  final int elapsedMs;

  factory AiTaskExtractProgress.fromJson(Map<String, dynamic> j) {
    return AiTaskExtractProgress(
      stage: '${j['stage'] ?? 'extracting'}',
      label: '${j['label'] ?? ''}',
      chars: (j['chars'] as num?)?.toInt(),
      elapsedMs: (j['elapsed_ms'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Exception thrown when the owner cancels an in-flight AI task extraction.
final class AiTaskExtractCancelledException implements Exception {
  const AiTaskExtractCancelledException();
  @override
  String toString() => 'AI task extraction cancelled.';
}

/// Cooperative cancellation handle for `extractAiTaskDraftStream`.
final class AiTaskExtractCancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void onCancel(void Function() cb) {
    if (_cancelled) {
      cb();
      return;
    }
    _listeners.add(cb);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final cb in copy) {
      try {
        cb();
      } catch (_) {}
    }
  }
}

/// Workflow statuses supported by `/tasks` (`annotations_api` backed by `tasks_api`).
enum TaskStatus {
  idea('idea'),
  open('open'),
  inProgress('in_progress'),
  completed('completed'),
  cancelled('cancelled');

  const TaskStatus(this.apiValue);
  final String apiValue;

  static TaskStatus fromApi(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'idea':
        return TaskStatus.idea;
      case 'in_progress':
        return TaskStatus.inProgress;
      case 'completed':
        return TaskStatus.completed;
      case 'cancelled':
      case 'canceled':
        return TaskStatus.cancelled;
      case 'todo':
      case 'open':
      default:
        return TaskStatus.open;
    }
  }
}

final class TaskSummary {
  final String taskId;
  final String title;
  final String? description;
  final String? dueDate;
  final TaskStatus status;
  final String? visibility;
  final String? publicShareId;
  final int? revision;
  final String? createdAt;
  final String? updatedAt;

  bool get completed => status == TaskStatus.completed;
  bool get isPublic =>
      visibility == 'public' || (publicShareId?.trim().isNotEmpty ?? false);

  const TaskSummary({
    required this.taskId,
    required this.title,
    this.description,
    this.dueDate,
    bool completed = false,
    TaskStatus? status,
    this.visibility,
    this.publicShareId,
    this.revision,
    this.createdAt,
    this.updatedAt,
  }) : status = status ?? (completed ? TaskStatus.completed : TaskStatus.open);

  factory TaskSummary.fromJson(Map<String, dynamic> j) {
    final rawStatus = j['status']?.toString().trim();
    final status = rawStatus != null && rawStatus.isNotEmpty
        ? TaskStatus.fromApi(rawStatus)
        : (j['completed'] == true ? TaskStatus.completed : TaskStatus.open);
    final rawShareId = j['public_share_id']?.toString().trim();
    return TaskSummary(
      taskId: '${j['task_id'] ?? j['id'] ?? ''}',
      title: '${j['title'] ?? ''}',
      description: j['description'] as String?,
      dueDate: j['due_date'] as String?,
      status: status,
      visibility: j['visibility'] as String?,
      publicShareId: rawShareId != null && rawShareId.isNotEmpty
          ? rawShareId
          : null,
      revision: (j['revision'] as num?)?.toInt(),
      createdAt: j['created_at'] as String?,
      updatedAt: j['updated_at'] as String?,
    );
  }

  /// Extracts a safe read-only public task card projection from a published note
  /// item (`T2.25.D`). Returns `null` when the task is private (`restricted != false`)
  /// or lacks an explicit `public_share_id` and `title`.
  static TaskSummary? tryFromPublicTaskCard(Map<Object?, Object?> item) {
    if (item['kind'] != 'task_card' || item['restricted'] != false) {
      return null;
    }
    final shareId = item['public_share_id']?.toString().trim() ?? '';
    final title = item['title']?.toString().trim() ?? '';
    if (shareId.isEmpty || title.isEmpty) {
      return null;
    }
    final taskId = item['task_id']?.toString().trim();
    final dueDate = item['due_date']?.toString().trim();
    return TaskSummary(
      taskId: taskId != null && taskId.isNotEmpty ? taskId : shareId,
      title: title,
      dueDate: dueDate != null && dueDate.isNotEmpty ? dueDate : null,
      status: TaskStatus.fromApi(item['status']?.toString()),
      visibility: 'public',
      publicShareId: shareId,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TaskSummary &&
          other.taskId == taskId &&
          other.title == title &&
          other.description == description &&
          other.dueDate == dueDate &&
          other.status == status &&
          other.visibility == visibility &&
          other.publicShareId == publicShareId &&
          other.revision == revision &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    taskId,
    title,
    description,
    dueDate,
    status,
    visibility,
    publicShareId,
    revision,
    createdAt,
    updatedAt,
  );
}

/// One proposed task item inside an AI task draft (`T2.12`).
final class AiTaskDraftItem {
  final String title;
  final String? description;
  final String? suggestedStartDate;
  final String? suggestedDueDate;
  final int subtaskCount;
  final String? linkReason;

  const AiTaskDraftItem({
    required this.title,
    this.description,
    this.suggestedStartDate,
    this.suggestedDueDate,
    this.subtaskCount = 0,
    this.linkReason,
  });

  factory AiTaskDraftItem.fromJson(Map<String, dynamic> j) {
    final rawSubtasks = j['subtasks'];
    final int subCount = rawSubtasks is List ? rawSubtasks.length : 0;
    final rawReason = (j['link_reason'] as String?)?.trim();
    return AiTaskDraftItem(
      title: '${j['title'] ?? ''}',
      description: j['description'] as String?,
      suggestedStartDate: j['suggested_start_date'] as String?,
      suggestedDueDate: j['suggested_due_date'] as String?,
      subtaskCount: subCount,
      linkReason: rawReason != null && rawReason.isNotEmpty ? rawReason : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    if (description != null && description!.trim().isNotEmpty)
      'description': description!.trim(),
    if (suggestedStartDate != null && suggestedStartDate!.trim().isNotEmpty)
      'suggested_start_date': suggestedStartDate!.trim(),
    if (suggestedDueDate != null && suggestedDueDate!.trim().isNotEmpty)
      'suggested_due_date': suggestedDueDate!.trim(),
  };
}

/// Synchronized AI task draft shared between Annotations and `tasks.asodya.com`.
final class AiTaskDraft {
  final String draftId;
  final String status;
  final String draftKind;
  final String? sourceNoteId;
  final String? sourceExcerpt;
  final List<AiTaskDraftItem> items;
  final String? expiresAt;
  final String? createdAt;
  final String? updatedAt;

  const AiTaskDraft({
    required this.draftId,
    required this.status,
    this.draftKind = 'simple_tasks',
    this.sourceNoteId,
    this.sourceExcerpt,
    this.items = const [],
    this.expiresAt,
    this.createdAt,
    this.updatedAt,
  });

  factory AiTaskDraft.fromJson(Map<String, dynamic> j) {
    final rawItems = (j['items'] as List?) ?? const [];
    return AiTaskDraft(
      draftId: '${j['draft_id'] ?? j['id'] ?? ''}',
      status: '${j['status'] ?? 'pending_review'}',
      draftKind: '${j['draft_kind'] ?? 'simple_tasks'}',
      sourceNoteId: j['source_note_id'] as String?,
      sourceExcerpt: j['source_excerpt'] as String?,
      items: [
        for (final raw in rawItems)
          if (raw is Map)
            AiTaskDraftItem.fromJson(Map<String, dynamic>.from(raw)),
      ],
      expiresAt: j['expires_at'] as String?,
      createdAt: j['created_at'] as String?,
      updatedAt: j['updated_at'] as String?,
    );
  }
}

/// Outcome returned by `POST /tasks/drafts/{draft_id}/apply`.
final class AiTaskDraftApplyResult {
  final AiTaskDraft draft;
  final List<TaskSummary> createdTasks;

  const AiTaskDraftApplyResult({
    required this.draft,
    required this.createdTasks,
  });

  factory AiTaskDraftApplyResult.fromJson(Map<String, dynamic> j) {
    final draftMap = j['draft'] is Map
        ? Map<String, dynamic>.from(j['draft'] as Map)
        : j;
    final rawTasks =
        (j['created_tasks'] as List?) ?? (j['tasks'] as List?) ?? const [];
    return AiTaskDraftApplyResult(
      draft: AiTaskDraft.fromJson(draftMap),
      createdTasks: [
        for (final raw in rawTasks)
          if (raw is Map) TaskSummary.fromJson(Map<String, dynamic>.from(raw)),
      ],
    );
  }
}

final class TaskSummaryPage {
  final List<TaskSummary> items;
  final String? nextCursor;

  const TaskSummaryPage({required this.items, required this.nextCursor});

  factory TaskSummaryPage.fromJson(Map<String, dynamic> json) =>
      TaskSummaryPage(
        items: [
          for (final item in (json['items'] as List?) ?? const [])
            TaskSummary.fromJson(Map<String, dynamic>.from(item as Map)),
        ],
        nextCursor: (json['next_cursor'] as String?)?.trim().isNotEmpty == true
            ? (json['next_cursor'] as String).trim()
            : null,
      );
}

final class TaskCardRef {
  final String cardId;
  final String taskId;
  final TaskSummary? cached;
  final bool unavailable;
  final Map<String, Object?>? pendingUpdate;

  const TaskCardRef({
    required this.cardId,
    required this.taskId,
    this.cached,
    this.unavailable = false,
    this.pendingUpdate,
  });

  TaskCardRef copyWith({
    TaskSummary? cached,
    bool? unavailable,
    Map<String, Object?>? pendingUpdate,
    bool clearPending = false,
  }) => TaskCardRef(
    cardId: cardId,
    taskId: taskId,
    cached: cached ?? this.cached,
    unavailable: unavailable ?? this.unavailable,
    pendingUpdate: clearPending ? null : (pendingUpdate ?? this.pendingUpdate),
  );
}

/// Adapter and card state manager for owner tasks (`/tasks`, annotations#50).
/// Notes only (no tasks in Instant). Cards store only the task reference.
class TaskCardService {
  final ApiAdapter api;
  final Map<String, TaskCardRef> _cards = {};

  TaskCardService(this.api);

  void attachCard(
    String cardId,
    String taskId, {
    required bool isInstant,
    TaskSummary? cached,
  }) {
    if (isInstant) {
      throw StateError(
        'Tasks are allowed in notes only, never in Instant rooms.',
      );
    }
    _cards[cardId] = TaskCardRef(
      cardId: cardId,
      taskId: taskId,
      cached: cached,
    );
  }

  /// Removing a card removes only the card reference; the task remains on the server.
  void removeCardOnly(String cardId) {
    _cards.remove(cardId);
  }

  TaskCardRef? card(String cardId) => _cards[cardId];

  /// Attaches a `task_card` reference item (`{id, kind: 'task_card', x, y, width, height, task_id}`)
  /// inside the note document persisted in [store]. Never stores task body fields in the note.
  Future<void> attachCardToNote(
    LocalNoteStore store, {
    required String noteId,
    required String cardId,
    required String taskId,
    int x = 0,
    int y = 0,
    int width = 300,
    int height = 120,
    TaskSummary? cached,
  }) async {
    final note = await store.load(noteId);
    if (note == null) throw StateError('Note $noteId not found');
    final docJson = Map<String, dynamic>.from(note.document.toJson());
    final items = List<Map<String, dynamic>>.from(
      ((docJson['items'] as List?) ?? const []).map(
        (e) => Map<String, dynamic>.from(e as Map),
      ),
    );
    items.removeWhere((it) => '${it['id']}' == cardId);
    items.add({
      'id': cardId,
      'kind': 'task_card',
      'x': x,
      'y': y,
      'width': width,
      'height': height,
      'task_id': taskId,
    });
    docJson['items'] = items;
    await store.save(
      LocalNoteDraft(
        id: note.id,
        schema: note.schema,
        document: NoteDocument.fromJson(docJson, schema: note.schema),
        title: note.title,
      ),
    );
    attachCard(cardId, taskId, isInstant: false, cached: cached);
  }

  /// Removes only the `task_card` reference item from the note document in [store].
  Future<void> removeCardFromNote(
    LocalNoteStore store, {
    required String noteId,
    required String cardId,
  }) async {
    final note = await store.load(noteId);
    if (note != null) {
      final docJson = Map<String, dynamic>.from(note.document.toJson());
      final items = List<Map<String, dynamic>>.from(
        ((docJson['items'] as List?) ?? const []).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      items.removeWhere((it) => '${it['id']}' == cardId);
      docJson['items'] = items;
      await store.save(
        LocalNoteDraft(
          id: note.id,
          schema: note.schema,
          document: NoteDocument.fromJson(docJson, schema: note.schema),
          title: note.title,
        ),
      );
    }
    removeCardOnly(cardId);
  }

  /// Loads `task_card` references from the persisted note document in [store].
  Future<List<TaskCardRef>> loadCardsFromNote(
    LocalNoteStore store,
    String noteId,
  ) async {
    final note = await store.load(noteId);
    if (note == null) return const [];
    final items = (note.document.toJson()['items'] as List?) ?? const [];
    final loaded = <TaskCardRef>[];
    for (final raw in items) {
      if (raw is Map && '${raw['kind'] ?? ''}' == 'task_card') {
        final cardId = '${raw['id']}';
        final taskId = '${raw['task_id']}';
        final ref = TaskCardRef(
          cardId: cardId,
          taskId: taskId,
          cached: _cards[cardId]?.cached,
        );
        _cards[cardId] = ref;
        loaded.add(ref);
      }
    }
    return loaded;
  }

  Future<TaskSummary> createTask({
    required String title,
    String? description,
    String? dueDate,
    bool completed = false,
    TaskStatus? status,
    required bool isInstant,
  }) async {
    if (isInstant) {
      throw StateError(
        'Tasks are allowed in notes only, never in Instant rooms.',
      );
    }
    final effectiveStatus =
        status ?? (completed ? TaskStatus.completed : TaskStatus.open);
    final resp = await api.request(
      '/tasks',
      method: 'POST',
      body: {
        'title': title,
        'description': ?description,
        'due_date': ?dueDate,
        'status': effectiveStatus.apiValue,
      },
    );
    return TaskSummary.fromJson(resp);
  }

  Future<List<TaskSummary>> listOwnTasks() async {
    return (await listOwnTaskPage()).items;
  }

  Future<TaskSummaryPage> listOwnTaskPage({
    String? cursor,
    int limit = 50,
    String? query,
    TaskStatus? status,
  }) async {
    final params = <String, String>{'limit': '$limit'};
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    final trimmedQuery = query?.trim();
    if (trimmedQuery != null && trimmedQuery.isNotEmpty) {
      params['q'] = trimmedQuery;
    }
    if (status != null) {
      params['status'] = status.apiValue;
    }
    final response = await api.request(
      '/tasks',
      method: 'GET',
      query: params,
    );
    return TaskSummaryPage.fromJson(response);
  }

  /// Refreshes all cards referencing [taskId]. Marks them unavailable on 404/410.
  Future<void> refreshTask(String taskId) async {
    try {
      final resp = await api.request('/tasks/$taskId', method: 'GET');
      final fresh = TaskSummary.fromJson(resp);
      for (final entry in _cards.entries.toList()) {
        if (entry.value.taskId == taskId) {
          _cards[entry.key] = entry.value.copyWith(
            cached: fresh,
            unavailable: false,
          );
        }
      }
    } on ApiError catch (err) {
      if (err.status == 404 || err.status == 410) {
        for (final entry in _cards.entries.toList()) {
          if (entry.value.taskId == taskId) {
            _cards[entry.key] = entry.value.copyWith(unavailable: true);
          }
        }
        return;
      }
      rethrow;
    }
  }

  /// Updates a task; normalizes `completed` to canonical `status` string.
  /// When offline/failing, keeps entered changes in `pendingUpdate` and never claims success.
  Future<bool> updateTaskForCard(
    String cardId,
    Map<String, Object?> patch,
  ) async {
    final existing = _cards[cardId];
    if (existing == null) return false;
    final body = Map<String, Object?>.from(patch);
    if (body.containsKey('completed')) {
      final done = body.remove('completed') == true;
      body.putIfAbsent('status', () => done ? 'completed' : 'open');
    }
    try {
      final resp = await api.request(
        '/tasks/${existing.taskId}',
        method: 'PATCH',
        body: body,
      );
      final updated = TaskSummary.fromJson(resp);
      _cards[cardId] = existing.copyWith(
        cached: updated,
        unavailable: false,
        clearPending: true,
      );
      return true;
    } catch (_) {
      _cards[cardId] = existing.copyWith(pendingUpdate: body);
      return false;
    }
  }

  /// Changes the task [taskId] (`title`, `description`, `due_date`,
  /// `status`) and returns it as the API saved it (annotations#88: the
  /// task dialog of a card). Throws when the change is not saved.
  Future<TaskSummary> updateTask(
    String taskId,
    Map<String, Object?> patch,
  ) async {
    final body = Map<String, Object?>.from(patch);
    if (body.containsKey('completed')) {
      final done = body.remove('completed') == true;
      body.putIfAbsent('status', () => done ? 'completed' : 'open');
    }
    final updated = TaskSummary.fromJson(
      await api.request('/tasks/$taskId', method: 'PATCH', body: body),
    );
    for (final entry in _cards.entries.toList()) {
      if (entry.value.taskId == taskId) {
        _cards[entry.key] = entry.value.copyWith(
          cached: updated,
          unavailable: false,
          clearPending: true,
        );
      }
    }
    return updated;
  }

  /// Separate confirmed deletion of the task itself.
  Future<void> deleteTask(String taskId, {bool isInstant = false}) async {
    if (isInstant) {
      throw StateError(
        'Tasks are allowed in notes only, never in Instant rooms.',
      );
    }
    await api.request('/tasks/$taskId', method: 'DELETE');
    for (final entry in _cards.entries.toList()) {
      if (entry.value.taskId == taskId) {
        _cards[entry.key] = entry.value.copyWith(
          unavailable: true,
          clearPending: true,
        );
      }
    }
  }

  /// Unwraps Rule 28 Option 2 envelopes (`{"message":{...},"data":{...}}`)
  /// defensively while still accepting raw object bodies.
  static Map<String, dynamic> unwrapEnvelopeData(Map<String, dynamic> raw) {
    final data = raw['data'];
    if (data is Map) return Map<String, dynamic>.from(data);
    return raw;
  }

  static AiTaskDraft _parseDraftEnvelope(Map<String, dynamic> raw) {
    final data = unwrapEnvelopeData(raw);
    final inner = data['draft'] is Map
        ? Map<String, dynamic>.from(data['draft'] as Map)
        : data;
    return AiTaskDraft.fromJson(inner);
  }

  /// Canonical web handoff URL for `tasks.asodya.com`.
  static Uri tasksAppUri({String? taskId, String? draftId}) =>
      LandingSettings.tasksUri(taskId: taskId, draftId: draftId);

  /// Extracts simple task proposals from selected note text via Cortex
  /// (`POST /tasks/ai-extract`, returning HTTP 201 with Option 2 envelope).
  Future<AiTaskDraft> extractAiTaskDraft({
    required String selectionText,
    String? sourceNoteId,
    bool isInstant = false,
  }) async {
    if (isInstant) {
      throw StateError(
        'Tasks are allowed in notes only, never in Instant rooms.',
      );
    }
    final trimmed = selectionText.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        selectionText,
        'selectionText',
        'Selection text must not be empty.',
      );
    }
    final resp = await api.request(
      '/tasks/ai-extract',
      method: 'POST',
      body: {
        'selection_text': trimmed,
        'draft_kind': 'simple_tasks',
        if (sourceNoteId != null && sourceNoteId.trim().isNotEmpty)
          'source_note_id': sourceNoteId.trim(),
      },
    );
    return _parseDraftEnvelope(resp);
  }

  /// Extracts simple task proposals with live Cortex step-progress notifications
  /// via `POST /tasks/ai-extract/stream` (SSE), with cooperative cancellation
  /// and automatic fallback to `POST /tasks/ai-extract` on 404/405.
  Future<AiTaskDraft> extractAiTaskDraftStream({
    required String selectionText,
    String? sourceNoteId,
    bool isInstant = false,
    void Function(AiTaskExtractProgress progress)? onProgress,
    AiTaskExtractCancelToken? cancelToken,
  }) async {
    if (isInstant) {
      throw StateError(
        'Tasks are allowed in notes only, never in Instant rooms.',
      );
    }
    final trimmed = selectionText.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        selectionText,
        'selectionText',
        'Selection text must not be empty.',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const AiTaskExtractCancelledException();
    }

    final uri = Uri.parse('${api.base}/tasks/ai-extract/stream');
    final req = http.Request('POST', uri)
      ..headers['content-type'] = 'application/json'
      ..headers['accept'] = 'text/event-stream'
      ..body = jsonEncode({
        'selection_text': trimmed,
        'draft_kind': 'simple_tasks',
        if (sourceNoteId != null && sourceNoteId.trim().isNotEmpty)
          'source_note_id': sourceNoteId.trim(),
      });

    final http.StreamedResponse response;
    try {
      response = await api.client.send(req);
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        throw const AiTaskExtractCancelledException();
      }
      rethrow;
    }

    if (response.statusCode == 404 || response.statusCode == 405) {
      await response.stream.drain<void>();
      if (cancelToken?.isCancelled == true) {
        throw const AiTaskExtractCancelledException();
      }
      return extractAiTaskDraft(
        selectionText: trimmed,
        sourceNoteId: sourceNoteId,
        isInstant: isInstant,
      );
    }

    if (response.statusCode >= 400) {
      final raw = await response.stream.bytesToString();
      String msg = 'Request failed';
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final m = decoded['message'];
          msg = (decoded['error'] ??
                  (m is Map<String, dynamic> ? m['text'] : m) ??
                  msg)
              .toString();
        }
      } catch (_) {}
      throw ApiError(response.statusCode, msg);
    }

    final contentType = (response.headers['content-type'] ?? '').toLowerCase();
    if (contentType.contains('application/json')) {
      final raw = await response.stream.bytesToString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return _parseDraftEnvelope(decoded);
    }

    final completer = Completer<AiTaskDraft>();
    final buffer = StringBuffer();
    late final StreamSubscription<String> sub;

    void handleFrame(String frame) {
      if (completer.isCompleted) return;
      String eventName = 'message';
      final dataLines = <String>[];
      for (final rawLine in frame.split('\n')) {
        final line = rawLine.endsWith('\r')
            ? rawLine.substring(0, rawLine.length - 1)
            : rawLine;
        if (line.isEmpty || line.startsWith(':')) continue;
        if (line.startsWith('event:')) {
          eventName = line.substring(6).trim();
        } else if (line.startsWith('data:')) {
          dataLines.add(line.substring(5).trimLeft());
        }
      }
      if (dataLines.isEmpty) return;
      final payload = dataLines.join('\n').trim();
      if (payload.isEmpty) return;
      try {
        final decoded = jsonDecode(payload);
        if (decoded is! Map<String, dynamic>) return;
        if (eventName == 'progress') {
          onProgress?.call(AiTaskExtractProgress.fromJson(decoded));
        } else if (eventName == 'draft') {
          completer.complete(_parseDraftEnvelope(decoded));
        } else if (eventName == 'error') {
          final m = decoded['message'];
          final text = (m is Map<String, dynamic> ? m['text'] : m)?.toString() ??
              'Could not process the AI task draft.';
          completer.completeError(ApiError(422, text, details: decoded));
        }
      } catch (e, st) {
        if (eventName == 'draft' && !completer.isCompleted) {
          completer.completeError(e, st);
        }
      }
    }

    sub = response.stream.transform(utf8.decoder).listen(
      (chunk) {
        buffer.write(chunk);
        var text = buffer.toString();
        while (true) {
          final idxLf = text.indexOf('\n\n');
          final idxCrlf = text.indexOf('\r\n\r\n');
          int sep = -1;
          int sepLen = 0;
          if (idxLf >= 0 && (idxCrlf < 0 || idxLf < idxCrlf)) {
            sep = idxLf;
            sepLen = 2;
          } else if (idxCrlf >= 0) {
            sep = idxCrlf;
            sepLen = 4;
          }
          if (sep < 0) break;
          final frame = text.substring(0, sep);
          text = text.substring(sep + sepLen);
          handleFrame(frame);
        }
        buffer
          ..clear()
          ..write(text);
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) {
          if (cancelToken?.isCancelled == true) {
            completer.completeError(const AiTaskExtractCancelledException());
          } else {
            completer.completeError(error, stack);
          }
        }
      },
      onDone: () {
        final trailing = buffer.toString().trim();
        if (trailing.isNotEmpty) {
          handleFrame(trailing);
        }
        if (!completer.isCompleted) {
          if (cancelToken?.isCancelled == true) {
            completer.completeError(const AiTaskExtractCancelledException());
          } else {
            completer.completeError(
              ApiError(502, 'AI task extraction stream ended unexpectedly.'),
            );
          }
        }
      },
      cancelOnError: true,
    );

    cancelToken?.onCancel(() {
      unawaited(sub.cancel());
      if (!completer.isCompleted) {
        completer.completeError(const AiTaskExtractCancelledException());
      }
    });

    try {
      return await completer.future;
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// Lists synchronized AI task drafts (`GET /tasks/drafts`).
  Future<List<AiTaskDraft>> listAiTaskDrafts({String? status}) async {
    final resp = await api.request(
      '/tasks/drafts',
      method: 'GET',
      query: {
        if (status != null && status.trim().isNotEmpty)
          'status': status.trim(),
      },
    );
    final data = unwrapEnvelopeData(resp);
    final rawList =
        (data['drafts'] as List?) ?? (data['items'] as List?) ?? const [];
    return [
      for (final raw in rawList)
        if (raw is Map) AiTaskDraft.fromJson(Map<String, dynamic>.from(raw)),
    ];
  }

  /// Loads one AI task draft with full proposed items (`GET /tasks/drafts/{id}`).
  Future<AiTaskDraft> getAiTaskDraft(String draftId) async {
    final resp = await api.request(
      '/tasks/drafts/${Uri.encodeComponent(draftId)}',
      method: 'GET',
    );
    return _parseDraftEnvelope(resp);
  }

  /// Updates items inside a pending AI task draft (`PATCH /tasks/drafts/{id}`).
  Future<AiTaskDraft> updateAiTaskDraft(
    String draftId, {
    required List<AiTaskDraftItem> items,
    String? sourceExcerpt,
  }) async {
    final resp = await api.request(
      '/tasks/drafts/${Uri.encodeComponent(draftId)}',
      method: 'PATCH',
      body: {
        'draft_kind': 'simple_tasks',
        'source_excerpt': ?sourceExcerpt,
        'items': [for (final item in items) item.toJson()],
      },
    );
    return _parseDraftEnvelope(resp);
  }

  /// Applies a pending AI task draft into real tasks (`POST /tasks/drafts/{id}/apply`).
  Future<AiTaskDraftApplyResult> applyAiTaskDraft(
    String draftId, {
    List<int>? selectedIndices,
  }) async {
    final resp = await api.request(
      '/tasks/drafts/${Uri.encodeComponent(draftId)}/apply',
      method: 'POST',
      body: {'selected_indices': ?selectedIndices},
    );
    return AiTaskDraftApplyResult.fromJson(unwrapEnvelopeData(resp));
  }

  /// Discards a pending AI task draft (`POST /tasks/drafts/{id}/discard`).
  Future<AiTaskDraft> discardAiTaskDraft(String draftId) async {
    final resp = await api.request(
      '/tasks/drafts/${Uri.encodeComponent(draftId)}/discard',
      method: 'POST',
      body: const <String, dynamic>{},
    );
    return _parseDraftEnvelope(resp);
  }
}
