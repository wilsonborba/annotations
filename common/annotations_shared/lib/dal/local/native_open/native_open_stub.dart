import '../../../domain/models/local_note.dart';

/// The browser has no device apps to open a file with.
final class NativeOpen {
  NativeOpen();

  /// Never in the browser.
  static bool get supported => false;

  Future<bool> open(LocalAttachment file) async => false;
}
