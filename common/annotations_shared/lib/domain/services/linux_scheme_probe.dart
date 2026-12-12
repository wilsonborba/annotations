import 'linux_scheme_probe_stub.dart'
    if (dart.library.io) 'linux_scheme_probe_io.dart'
    as impl;

/// Known Linux desktop entry for the installed Certifications receiver.
const certificationsDesktopEntry = 'com.asodya.certifications.desktop';

/// Returns true only when `xdg-mime` stdout matches [expectedDesktopEntry]
/// after trimming whitespace/newlines.
bool isExpectedLinuxDesktopHandler(
  String stdoutText, {
  String expectedDesktopEntry = certificationsDesktopEntry,
}) {
  final normalized = stdoutText.trim().toLowerCase();
  return normalized.isNotEmpty &&
      normalized == expectedDesktopEntry.trim().toLowerCase();
}

/// Probes whether the current Linux desktop registers [expectedDesktopEntry]
/// as the default handler for the custom URI [scheme].
Future<bool> hasLinuxDesktopSchemeHandler(
  String scheme, {
  String expectedDesktopEntry = certificationsDesktopEntry,
}) => impl.hasLinuxDesktopSchemeHandler(
  scheme,
  expectedDesktopEntry: expectedDesktopEntry,
);
