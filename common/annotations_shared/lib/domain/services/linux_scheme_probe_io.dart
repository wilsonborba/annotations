import 'dart:async';
import 'dart:io';

/// Queries `xdg-mime` for a registered `.desktop` handler for [scheme].
Future<bool> hasLinuxDesktopSchemeHandler(String scheme) async {
  try {
    final result = await Process.run('xdg-mime', [
      'query',
      'default',
      'x-scheme-handler/$scheme',
    ]).timeout(const Duration(seconds: 3));
    if (result.exitCode != 0) return false;
    final desktop = '${result.stdout}'.trim();
    return desktop.isNotEmpty && desktop.endsWith('.desktop');
  } on Object {
    return false;
  }
}
