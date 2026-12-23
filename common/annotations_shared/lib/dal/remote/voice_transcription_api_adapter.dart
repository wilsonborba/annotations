import '../../domain/models/transcription_session.dart';
import 'api_adapter.dart';

final class VoicePhrase {
  const VoicePhrase({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  final int startMs;
  final int endMs;
  final String text;
}

final class VoiceTranscriptionResult {
  const VoiceTranscriptionResult({required this.text, required this.segments});

  final String text;
  final List<VoicePhrase> segments;
}

/// Transcribes audio in flight without creating an attachment or note.
final class VoiceTranscriptionApiAdapter {
  const VoiceTranscriptionApiAdapter(this.api);

  final ApiAdapter api;

  Future<VoiceTranscriptionResult> transcribe(
    TranscriptionSession session,
    List<int> wavBytes,
  ) async {
    session.requireCurrent();
    final result = await api.request(
      '/transcriptions/voice',
      method: 'POST',
      bodyBytes: wavBytes,
      headers: {
        ...session.headers(mutation: true),
        'content-type': 'audio/wav',
      },
    );
    session.requireCurrent();
    final data = result['data'];
    final text = data is Map ? data['text'] : null;
    if (text is! String || text.trim().isEmpty) {
      throw const FormatException('Voice transcription returned no text.');
    }
    final segments = <VoicePhrase>[];
    final rawSegments = data is Map ? data['segments'] : null;
    if (rawSegments case final List<Object?> phrases) {
      for (final phrase in phrases) {
        if (phrase case {
          'start_ms': final int start,
          'end_ms': final int end,
          'text': final String phraseText,
        } when start >= 0 && end > start && phraseText.trim().isNotEmpty) {
          segments.add(
            VoicePhrase(startMs: start, endMs: end, text: phraseText),
          );
        }
      }
    }
    return VoiceTranscriptionResult(
      text: text.trim(),
      segments: List.unmodifiable(segments),
    );
  }
}
