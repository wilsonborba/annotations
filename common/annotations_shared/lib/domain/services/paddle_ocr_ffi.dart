import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

typedef _AllocNative = Pointer<Uint8> Function(IntPtr size);
typedef _AllocDart = Pointer<Uint8> Function(int size);

typedef _FreeNative = Void Function(Pointer<Uint8> ptr, IntPtr len);
typedef _FreeDart = void Function(Pointer<Uint8> ptr, int len);

typedef _StatusNative = Int32 Function();
typedef _StatusDart = int Function();

typedef _RecognizeNative =
    Int32 Function(
      Pointer<Uint8> payloadPtr,
      IntPtr payloadLen,
      Pointer<Pointer<Uint8>> outPtr,
      Pointer<IntPtr> outLen,
    );
typedef _RecognizeDart =
    int Function(
      Pointer<Uint8> payloadPtr,
      int payloadLen,
      Pointer<Pointer<Uint8>> outPtr,
      Pointer<IntPtr> outLen,
    );

DynamicLibrary? _cachedLib;
bool _searchedLib = false;
String? _resolvedLibPath;

DynamicLibrary? _loadLibrary() {
  if (_searchedLib) return _cachedLib;
  _searchedLib = true;

  if (Platform.isIOS || Platform.isMacOS) {
    final lib = DynamicLibrary.process();
    _cachedLib = lib;
    return lib;
  }

  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final candidates = <String>[
    'libhandwriting_ocr.so',
    '$exeDir/lib/libhandwriting_ocr.so',
    '$exeDir/libhandwriting_ocr.so',
  ];
  for (final candidate in candidates) {
    try {
      final lib = DynamicLibrary.open(candidate);
      _cachedLib = lib;
      if (candidate.contains('/')) _resolvedLibPath = candidate;
      return lib;
    } on Object {
      // Try next location.
    }
  }

  var dir = Directory.current;
  for (var i = 0; i < 6; i++) {
    final candidate = File(
      '${dir.path}/native/handwriting_ocr/target/release/libhandwriting_ocr.so',
    );
    if (candidate.existsSync()) {
      try {
        final lib = DynamicLibrary.open(candidate.path);
        _cachedLib = lib;
        _resolvedLibPath = candidate.path;
        return lib;
      } on Object {
        // Ignore and continue walking up.
      }
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

Future<bool> paddleOcrIsAvailable() async {
  final lib = _loadLibrary();
  if (lib == null) return false;
  try {
    final ping = lib.lookupFunction<_StatusNative, _StatusDart>(
      'asodya_ocr_ping',
    );
    final available = lib.lookupFunction<_StatusNative, _StatusDart>(
      'asodya_ocr_is_available',
    );
    return ping() == 42 && available() == 1;
  } on Object {
    return false;
  }
}

Future<Uint8List?> paddleOcrRecognizeJson(String payloadJson) async {
  if (!await paddleOcrIsAvailable()) return null;
  final path = _resolvedLibPath;
  return Isolate.run(() => _runRecognizeInIsolate(path, payloadJson));
}

Uint8List? _runRecognizeInIsolate(String? resolvedPath, String payloadJson) {
  final lib = resolvedPath != null
      ? DynamicLibrary.open(resolvedPath)
      : _loadLibrary();
  if (lib == null) return null;

  final alloc = lib.lookupFunction<_AllocNative, _AllocDart>(
    'asodya_ocr_alloc',
  );
  final free = lib.lookupFunction<_FreeNative, _FreeDart>(
    'asodya_ocr_free_buffer',
  );
  final recognize = lib.lookupFunction<_RecognizeNative, _RecognizeDart>(
    'asodya_ocr_recognize',
  );

  final payloadBytes = Uint8List.fromList(utf8.encode(payloadJson));
  final payloadPtr = alloc(payloadBytes.length);
  if (payloadPtr == nullptr) {
    throw StateError('Unable to allocate OCR payload buffer.');
  }
  final outPtrSlot = alloc(sizeOf<Pointer<Uint8>>()).cast<Pointer<Uint8>>();
  final outLenSlot = alloc(sizeOf<IntPtr>()).cast<IntPtr>();
  outPtrSlot.value = nullptr;
  outLenSlot.value = 0;

  try {
    payloadPtr.asTypedList(payloadBytes.length).setAll(0, payloadBytes);
    final rc = recognize(
      payloadPtr,
      payloadBytes.length,
      outPtrSlot,
      outLenSlot,
    );
    if (rc != 0) {
      throw StateError('PaddleOCR FFI recognition failed with code $rc.');
    }
    final resultPtr = outPtrSlot.value;
    final resultLen = outLenSlot.value;
    if (resultPtr == nullptr || resultLen <= 0) {
      throw StateError('PaddleOCR FFI returned empty output.');
    }
    try {
      return Uint8List.fromList(resultPtr.asTypedList(resultLen));
    } finally {
      free(resultPtr, resultLen);
    }
  } finally {
    free(payloadPtr, payloadBytes.length);
    free(outPtrSlot.cast<Uint8>(), sizeOf<Pointer<Uint8>>());
    free(outLenSlot.cast<Uint8>(), sizeOf<IntPtr>());
  }
}
