import 'dart:convert';
import 'dart:io';

import 'paddle_ocr_stub.dart'
    if (dart.library.ffi) 'paddle_ocr_ffi.dart'
    as impl;
import 'transcription_run_service.dart';

/// Local FFI handwriting runtime powered by `libhandwriting_ocr` and ONNX Runtime.
final class PaddleOcrLocalRuntime implements TranscriptionRuntime {
  const PaddleOcrLocalRuntime();

  Future<bool> isAvailable() => impl.paddleOcrIsAvailable();

  @override
  Future<LocalRecognitionResult> recognize({
    required File modelFile,
    required Map<String, Object?> selectedInkDocument,
    required String language,
    required void Function(String stage) onStage,
  }) async {
    onStage('preparing');
    if (!await isAvailable()) {
      throw StateError('Local ONNX handwriting runtime is unavailable.');
    }
    onStage('recognizing');
    final payload = jsonEncode({
      'model_path': modelFile.path,
      'language': language,
      'document': selectedInkDocument,
    });
    final raw = await impl.paddleOcrRecognizeJson(payload);
    if (raw == null) {
      throw StateError('Local ONNX handwriting runtime returned null.');
    }
    final decoded = jsonDecode(utf8.decode(raw));
    if (decoded is! Map) {
      throw const FormatException('Invalid local OCR result payload.');
    }
    final doc = decoded['document'];
    if (doc is! Map) {
      throw const FormatException('Missing document in local OCR result.');
    }
    return LocalRecognitionResult(
      document: Map<String, Object?>.from(doc),
      runtimeName: '${decoded['runtime_name'] ?? 'paddleocr-v5'}',
      runtimeVersion: '${decoded['runtime_version'] ?? '1.0.0'}',
      elapsedMilliseconds: (decoded['elapsed_ms'] as num?)?.toInt() ?? 0,
    );
  }
}
