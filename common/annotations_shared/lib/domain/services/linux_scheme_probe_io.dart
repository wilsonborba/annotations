import 'dart:async';
import 'dart:io';

import 'linux_scheme_probe.dart'
    show certificationsDesktopEntry, isExpectedLinuxDesktopHandler;

/// Queries `xdg-mime` for the default `.desktop` handler of [scheme] and
/// returns true only when it matches [expectedDesktopEntry].
Future<bool> hasLinuxDesktopSchemeHandler(
  String scheme, {
  String expectedDesktopEntry = certificationsDesktopEntry,
}) async {
  try {
    final result = await Process.run('xdg-mime', [
      'query',
      'default',
      'x-scheme-handler/$scheme',
    ]).timeout(const Duration(seconds: 3));
    if (result.exitCode != 0) return false;
    return isExpectedLinuxDesktopHandler(
      '${result.stdout}',
      expectedDesktopEntry: expectedDesktopEntry,
    );
  } on Object {
    return false;
  }
}
