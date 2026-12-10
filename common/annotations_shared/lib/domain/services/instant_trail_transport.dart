import 'dart:convert';
import 'package:screen_trail/screen_trail.dart';
import 'instant_visit_context.dart';

/// Adds only a private header to existing, already queued usage batches.
/// It never creates events or a visitor identifier, and never changes errors.
class InstantTrailTransport extends HttpTrailTransport {
  InstantTrailTransport({
    required super.eventsUri,
    required super.errorsUri,
    super.includeCredentials,
    super.client,
    InstantVisitContext? context,
  }) : context = context ?? instantVisitContext,
       super(headers: <String, String>{});
  final InstantVisitContext context;
  @override
  Future<TrailSendResult> sendEvents(Map<String, dynamic> batch) async {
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
