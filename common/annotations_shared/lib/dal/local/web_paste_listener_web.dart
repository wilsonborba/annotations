import 'dart:js_interop';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:web/web.dart' as web;

typedef WebPasteHandler = bool Function(String plainText);

/// Listens to browser DOM `paste` events so `Ctrl+V`/`Cmd+V` and Edit -> Paste
/// work even when the browser denies `navigator.clipboard.readText()`.
VoidCallback subscribeWebPaste(WebPasteHandler onPaste) {
  final listener = ((web.Event event) {
    if (!event.isA<web.ClipboardEvent>()) return;
    final clipboardEvent = event as web.ClipboardEvent;
    final plainText = clipboardEvent.clipboardData?.getData('text/plain') ?? '';
    if (plainText.isEmpty) return;
    if (onPaste(plainText)) {
      clipboardEvent.preventDefault();
    }
  }).toJS;
  web.window.addEventListener('paste', listener);
  return () => web.window.removeEventListener('paste', listener);
}
