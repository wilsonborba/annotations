/// In-memory plain-text clipboard fallback used when Web browsers block
/// programmatic clipboard reads (`navigator.clipboard.readText()`).
final class InAppClipboardFallback {
  InAppClipboardFallback._();

  static String? _lastText;

  static String? get lastText => _lastText;

  static void recordText(String text) {
    if (text.isEmpty) return;
    _lastText = text;
  }

  static void clear() {
    _lastText = null;
  }
}
