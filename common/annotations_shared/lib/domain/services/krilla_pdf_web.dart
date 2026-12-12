import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

@JS('WebAssembly.instantiate')
external JSPromise<_KrillaInstantiateResult> _wasmInstantiate(
  JSArrayBuffer bytes,
  JSObject importObject,
);

extension type _KrillaInstantiateResult(JSObject _) implements JSObject {
  external _KrillaInstance get instance;
}

extension type _KrillaInstance(JSObject _) implements JSObject {
  external _KrillaExports get exports;
}

extension type _KrillaWasmMemory(JSObject _) implements JSObject {
  external JSArrayBuffer get buffer;
}

extension type _KrillaExports(JSObject _) implements JSObject {
  external _KrillaWasmMemory get memory;

  @JS('asodya_krilla_wasm_alloc')
  external int wasmAlloc(int len);

  @JS('asodya_krilla_wasm_free')
  external void wasmFree(int ptr, int len);

  @JS('asodya_krilla_wasm_render_pdf')
  external JSBigInt wasmRenderPdf(
    int jsonPtr,
    int jsonLen,
    int regPtr,
    int regLen,
    int boldPtr,
    int boldLen,
  );
}

_KrillaInstance? _wasmInstance;

bool _hasWasmMagic(JSArrayBuffer buf) {
  final bytes = buf.toDart.asUint8List();
  return bytes.length >= 4 &&
      bytes[0] == 0x00 &&
      bytes[1] == 0x61 &&
      bytes[2] == 0x73 &&
      bytes[3] == 0x6d;
}

Future<_KrillaInstance?> _ensureWasm() async {
  if (_wasmInstance != null) return _wasmInstance;
  for (final url in [
    '/assets/packages/annotations_shared/lib/presentation/frontend/assets/wasm/pdf_krilla.wasm',
    'assets/packages/annotations_shared/lib/presentation/frontend/assets/wasm/pdf_krilla.wasm',
    '/assets/wasm/pdf_krilla.wasm',
    'assets/wasm/pdf_krilla.wasm',
  ]) {
    try {
      final candidate = await web.window.fetch(url.toJS).toDart;
      if (!candidate.ok) continue;
      final buf = await candidate.arrayBuffer().toDart;
      if (!_hasWasmMagic(buf)) continue;
      final result = await _wasmInstantiate(buf, JSObject()).toDart;
      _wasmInstance = result.instance;
      return _wasmInstance;
    } on Object {
      continue;
    }
  }
  return null;
}

Future<bool> krillaIsAvailable() async => (await _ensureWasm()) != null;

Future<Uint8List?> krillaRenderPdf({
  required Uint8List modelJsonBytes,
  required Uint8List regularFontBytes,
  Uint8List? boldFontBytes,
}) async {
  final instance = await _ensureWasm();
  if (instance == null) return null;

  final exports = instance.exports;

  Uint8List memView() => exports.memory.buffer.toDart.asUint8List();

  final jsonPtr = exports.wasmAlloc(modelJsonBytes.length);
  memView().setAll(jsonPtr, modelJsonBytes);

  final regPtr = exports.wasmAlloc(regularFontBytes.length);
  memView().setAll(regPtr, regularFontBytes);

  final boldLen = boldFontBytes?.length ?? 0;
  final boldPtr = boldLen > 0 ? exports.wasmAlloc(boldLen) : 0;
  if (boldLen > 0 && boldFontBytes != null) {
    memView().setAll(boldPtr, boldFontBytes);
  }

  try {
    final packed = exports.wasmRenderPdf(
      jsonPtr,
      modelJsonBytes.length,
      regPtr,
      regularFontBytes.length,
      boldPtr,
      boldLen,
    );
    // BigInt u64 packed as (ptr << 32) | len.
    final val = BigInt.parse(packed.toString());
    if (val == BigInt.zero) {
      throw StateError('krilla wasm32 render failed');
    }
    final outPtr = (val >> 32).toInt();
    final outLen = (val & BigInt.from(0xFFFFFFFF)).toInt();
    try {
      return Uint8List.fromList(memView().sublist(outPtr, outPtr + outLen));
    } finally {
      exports.wasmFree(outPtr, outLen);
    }
  } finally {
    exports.wasmFree(jsonPtr, modelJsonBytes.length);
    exports.wasmFree(regPtr, regularFontBytes.length);
    if (boldLen > 0) {
      exports.wasmFree(boldPtr, boldLen);
    }
  }
}
