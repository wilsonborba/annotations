import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show parseHttpDate;
import 'package:screen_trail/screen_trail.dart';
import 'package:screen_trail/dal/platform.dart' as platform;
import 'instant_visit_context.dart';

/// Adds only a private header to existing, already queued usage batches.
/// It never creates events or a visitor identifier, and never changes errors.
class InstantTrailTransport extends HttpTrailTransport {
  factory InstantTrailTransport({
    required Uri eventsUri,
    required Uri errorsUri,
    bool includeCredentials = false,
    http.Client? client,
    InstantVisitContext? context,
    DateTime Function()? now,
  }) {
    final retryClient = _RetryAfterClient(
      client ??
          platform.createTrailClient(includeCredentials: includeCredentials),
      ownsClient: client == null,
      now: now ?? DateTime.now,
    );
    return InstantTrailTransport._(
      eventsUri: eventsUri,
      errorsUri: errorsUri,
      includeCredentials: includeCredentials,
      retryClient: retryClient,
      context: context ?? instantVisitContext,
    );
  }

  InstantTrailTransport._({
    required super.eventsUri,
    required super.errorsUri,
    required super.includeCredentials,
    required _RetryAfterClient retryClient,
    required this.context,
  }) : _retryClient = retryClient,
       super(client: retryClient, headers: <String, String>{});

  final _RetryAfterClient _retryClient;
  final InstantVisitContext context;

  @override
  void close() => _retryClient.close();

  @override
  Future<TrailSendResult> sendErrors(Map<String, dynamic> batch) =>
      _retryClient.waiting
      ? Future.value(TrailSendResult.retry)
      : super.sendErrors(batch);

  @override
  Future<TrailSendResult> sendEvents(Map<String, dynamic> batch) async {
    if (_retryClient.waiting) return TrailSendResult.retry;
    final pending = <PendingInstantVisit>[];
    final refs = <String, String>{};
    for (final event
        in (batch['events'] as List).cast<Map<String, dynamic>>()) {
      final entry = context.entry(batch['session_id'] as String, event);
      if (entry == null) continue;
      pending.add(entry);
      if (!entry.settled &&
          DateTime.now().difference(entry.started) <
              const Duration(seconds: 30)) {
        return TrailSendResult.retry;
      }
      if (entry.reference != null) refs['${event['seq']}'] = entry.reference!;
    }
    // Keep private headers bounded without discarding any existing event. A
    // retry may resend an earlier chunk; the existing (session, seq) key makes
    // those inserts idempotent.
    final chunks =
        <({List<Map<String, dynamic>> events, Map<String, String> refs})>[];
    var events = <Map<String, dynamic>>[];
    var chunkRefs = <String, String>{};
    for (final event
        in (batch['events'] as List).cast<Map<String, dynamic>>()) {
      final seq = '${event['seq']}';
      final reference = refs[seq];
      final nextRefs = {...chunkRefs, seq: ?reference};
      if (events.isNotEmpty &&
          (nextRefs.length > 50 || jsonEncode(nextRefs).length > 15000)) {
        chunks.add((events: events, refs: chunkRefs));
        events = [];
        chunkRefs = {};
      }
      events.add(event);
      if (reference != null && reference.length <= 2048) {
        chunkRefs[seq] = reference;
      }
    }
    if (events.isNotEmpty) chunks.add((events: events, refs: chunkRefs));
    try {
      for (final chunk in chunks) {
        headers.remove('x-instant-entries');
        if (chunk.refs.isNotEmpty) {
          headers['x-instant-entries'] = jsonEncode(chunk.refs);
        }
        final result = await super.sendEvents({
          ...batch,
          'events': chunk.events,
        });
        if (result != TrailSendResult.sent &&
            result != TrailSendResult.discard) {
          return result;
        }
      }
      context.sent(pending);
      return TrailSendResult.sent;
    } finally {
      headers.remove('x-instant-entries');
    }
  }
}

/// The SDK keeps its bounded in-memory queues and normal exponential backoff.
/// This gate only prevents an HTTP retry earlier than an explicit service hint.
class _RetryAfterClient extends http.BaseClient {
  _RetryAfterClient(this.client, {required this.ownsClient, required this.now});
  final http.Client client;
  final bool ownsClient;
  final DateTime Function() now;
  DateTime? _until;

  bool get waiting => _until?.isAfter(now()) ?? false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await client.send(request);
    if (response.statusCode == 429 || response.statusCode == 503) {
      final raw = response.headers['retry-after'];
      if (raw != null) {
        try {
          final seconds = int.tryParse(raw.trim());
          final until = seconds != null && seconds >= 0
              ? now().add(Duration(seconds: seconds))
              : parseHttpDate(raw);
          if (until.isAfter(now()) &&
              (_until == null || until.isAfter(_until!))) {
            _until = until;
          }
        } on FormatException {
          // Invalid hints leave the SDK's existing backoff in control.
        } on RangeError {
          // An unrepresentable timestamp cannot be a valid retry deadline.
        }
      }
    }
    return response;
  }

  @override
  void close() {
    if (ownsClient) client.close();
  }
}
