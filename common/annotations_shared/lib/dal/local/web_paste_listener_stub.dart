import 'package:flutter/foundation.dart' show VoidCallback;

typedef WebPasteHandler = bool Function(String plainText);

/// Native platforms rely on system clipboard APIs instead of DOM paste events.
VoidCallback subscribeWebPaste(WebPasteHandler onPaste) => () {};
