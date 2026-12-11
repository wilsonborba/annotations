import '../models/stroke_samples_codec.dart';

/// training-feedback v1 uses sample columns, not note-original stroke envelopes.
/// The older client queued the latter, which the immutable v1 server contract
/// rejects before storage. Normalize that known invalid envelope on delivery;
/// preserve the durable decision ID, correction and original prediction.
Map<String, Object?> transcriptionFeedbackWireEvent(
  Map<String, Object?> event,
) {
  final strokes = event['strokes'];
  if (strokes is! List) return Map.from(event);
  return {
    ...event,
    'strokes': [
      for (final raw in strokes)
        if (raw is Map && raw['kind'] == 'stroke' && raw['samples'] is Map)
          _columns(Map<String, Object?>.from(raw['samples'] as Map))
        else
          raw,
    ],
  };
}

Map<String, Object?> _columns(Map<String, Object?> encoded) {
  final count = encoded['count'], data = encoded['data'];
  if (count is! int || data is! String) {
    throw const FormatException('Invalid queued handwriting samples.');
  }
  final samples = SampleCodec.decode(count, data);
  return {
    'x': samples.x,
    'y': samples.y,
    't': samples.t,
    if (samples.pressure != null) 'pressure': samples.pressure,
    if (samples.tilt != null) 'tilt': samples.tilt,
  };
}

/// New metadata selects the opt-in immutable v2 contract; frozen legacy events
/// keep v1 across durable queue reload and retry.
int transcriptionFeedbackSchemaVersion(Map<String, Object?> event) =>
    event.containsKey('recognition_language') ? 2 : 1;
