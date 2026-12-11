/// In-memory links from existing view-event sequence numbers to successful room loads.
/// Codes and opaque generation references never enter usage event payloads.
library;

final instantVisitContext = InstantVisitContext();

final class PendingInstantVisit {
  PendingInstantVisit(this.key, this.code, this.started);
  final String key, code;
  final DateTime started;
  bool settled = false;
  String? reference;
}

final class InstantVisitContext {
  final _entries = <String, PendingInstantVisit>{};
  final _events = Expando<PendingInstantVisit>();
  void route(String path) {
    // Navigator observers report the already-redacted route template. It is
    // the same room, not navigation back home; keep the pending concrete view.
    if (path == '/v1/instant/:code') {
      return;
    }
    final room = _room(path);
    for (final entry in _entries.values) {
      if (entry.code != room && !entry.settled) entry.settled = true;
    }
  }

  static String? _room(String path) {
    final parts = Uri.tryParse(path)?.pathSegments;
    if (parts == null ||
        parts.length != 3 ||
        parts[0] != 'v1' ||
        parts[1] != 'instant') {
      return null;
    }
    return RegExp(r'^[A-Za-z0-9_-]{1,100}$').hasMatch(parts[2])
        ? parts[2]
        : null;
  }

  void view(String path, String? session, int? sequence) {
    final code = _room(path);
    if (code == null || session == null || sequence == null) return;
    final key = '$session:$sequence';
    _entries[key] = PendingInstantVisit(key, code, DateTime.now());
    while (_entries.length > 200) {
      _entries.remove(_entries.keys.first);
    }
  }

  void loaded(String code, String? reference) {
    for (final entry in _entries.values) {
      if (entry.code == code && !entry.settled) {
        entry.reference = reference;
        entry.settled = true;
      }
    }
  }

  PendingInstantVisit? entry(String session, Map<String, dynamic> event) {
    final pending = _events[event] ?? _entries['$session:${event['seq']}'];
    if (pending != null) _events[event] = pending;
    return pending;
  }

  void sent(Iterable<PendingInstantVisit> entries) {
    for (final entry in entries) {
      _entries.remove(entry.key);
    }
  }
}
