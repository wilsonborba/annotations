import 'dart:math' as math;
import 'dart:typed_data';

import '../../domain/models/audio_note_media.dart';

/// Read real PCM frames so duration and peak bars match the saved audio.
RecordedAudioNote inspectAudioNoteWav(Uint8List bytes) {
  const invalid = FormatException('Unsupported or empty WAV capture');
  if (bytes.length < 44 || bytes.length > audioNoteMaxBytes) throw invalid;
  final data = ByteData.sublistView(bytes);
  bool tag(int at, String value) =>
      at + 4 <= bytes.length &&
      value.codeUnits.asMap().entries.every(
        (e) => bytes[at + e.key] == e.value,
      );
  if (!tag(0, 'RIFF') || !tag(8, 'WAVE')) throw invalid;
  int? formatOffset, samplesOffset, samplesSize;
  final riffEnd = data.getUint32(4, Endian.little) + 8;
  if (riffEnd > bytes.length) throw invalid;
  for (var offset = 12; offset + 8 <= riffEnd;) {
    final size = data.getUint32(offset + 4, Endian.little);
    final payload = offset + 8;
    if (size > riffEnd - payload) throw invalid;
    if (tag(offset, 'fmt ') && size >= 16) formatOffset = payload;
    if (tag(offset, 'data')) {
      samplesOffset = payload;
      samplesSize = size;
    }
    offset = payload + size + (size.isOdd ? 1 : 0);
  }
  if (formatOffset == null || samplesOffset == null || samplesSize == null) {
    throw invalid;
  }
  final encoding = data.getUint16(formatOffset, Endian.little);
  final channels = data.getUint16(formatOffset + 2, Endian.little);
  final rate = data.getUint32(formatOffset + 4, Endian.little);
  final frameBytes = data.getUint16(formatOffset + 12, Endian.little);
  final bits = data.getUint16(formatOffset + 14, Endian.little);
  if (encoding != 1 ||
      channels < 1 ||
      channels > 2 ||
      rate < 8000 ||
      rate > 192000 ||
      bits != 16 ||
      frameBytes != 2 * channels ||
      samplesSize < frameBytes ||
      samplesSize % frameBytes != 0) {
    throw invalid;
  }
  final frames = samplesSize ~/ frameBytes;
  final duration = Duration(microseconds: frames * 1000000 ~/ rate);
  // Allow the final native callback to finish at the foreground timer edge.
  if (duration > audioNoteMaxDuration + const Duration(seconds: 2)) {
    throw invalid;
  }
  final peaks = List<double>.filled(math.min(frames, 96), 0);
  for (var i = 0; i < frames; i++) {
    final bin = i * peaks.length ~/ frames;
    final at = samplesOffset + i * frameBytes;
    for (var ch = 0; ch < channels; ch++) {
      final value = data.getInt16(at + ch * 2, Endian.little).abs() / 32768;
      if (value > peaks[bin]) peaks[bin] = value;
    }
  }
  return RecordedAudioNote(
    bytes: bytes,
    duration: duration,
    peaks: List.unmodifiable(peaks),
  );
}
