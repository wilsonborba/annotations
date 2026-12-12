import 'linux_scheme_probe_stub.dart'
    if (dart.library.io) 'linux_scheme_probe_io.dart'
    as impl;

/// Probes whether the current Linux desktop has a default application
/// registered for the given custom URI [scheme].
Future<bool> hasLinuxDesktopSchemeHandler(String scheme) =>
    impl.hasLinuxDesktopSchemeHandler(scheme);
