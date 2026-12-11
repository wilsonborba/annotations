import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Opens [bytes] with [mimeType] in a new browser tab using a temporary Blob URL.
bool openBytesInNewTab(Uint8List bytes, String mimeType) {
  final blob = web.Blob(
    <JSAny>[bytes.toJS].toJS,
    web.BlobPropertyBag(type: mimeType),
  );
  final url = web.URL.createObjectURL(blob);
  final opened = web.window.open(url, '_blank', 'noopener,noreferrer');
  Timer(const Duration(minutes: 2), () => web.URL.revokeObjectURL(url));
  return opened != null;
}
