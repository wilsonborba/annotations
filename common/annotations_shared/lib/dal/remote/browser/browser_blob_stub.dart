import 'dart:typed_data';

/// Opens [bytes] with [mimeType] in a new browser tab when supported.
bool openBytesInNewTab(Uint8List bytes, String mimeType) => false;

/// Triggers a file download of [bytes] on Web browsers when supported.
bool saveBrowserBlob(
  Uint8List bytes, {
  required String name,
  required String mimeType,
}) => false;
