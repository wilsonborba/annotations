/// In-app Linux desktop updater (checks release API metadata, verifies
/// SHA-256 of the downloaded tarball, swaps the user install directory, and
/// relaunches the updated binary).
library;

import '../../core/landing_settings.dart';
import '../../core/settings.dart';
import '../../dal/remote/app_release_api_adapter.dart';
import 'linux_app_updater_stub.dart'
    if (dart.library.io) 'linux_app_updater_io.dart'
    as impl;

/// Result of comparing the running version against the published Linux release.
final class LinuxUpdateStatus {
  const LinuxUpdateStatus({
    required this.currentVersion,
    required this.release,
    required this.updateAvailable,
  });

  final String currentVersion;
  final PlatformRelease? release;
  final bool updateAvailable;
}

enum LinuxUpdateStage {
  downloading,
  verifying,
  extracting,
  installing,
  restarting,
}

final class LinuxUpdateProgress {
  const LinuxUpdateProgress(
    this.stage, {
    this.receivedBytes = 0,
    this.totalBytes,
  });
  final LinuxUpdateStage stage;
  final int receivedBytes;
  final int? totalBytes;
  double? get fraction =>
      stage == LinuxUpdateStage.downloading && (totalBytes ?? 0) > 0
      ? (receivedBytes / totalBytes!).clamp(0.0, 1.0)
      : null;
}

typedef LinuxUpdateProgressCallback =
    void Function(LinuxUpdateProgress progress);

/// Abstract updater implemented on Linux IO platforms and no-op elsewhere.
abstract interface class LinuxAppUpdater {
  factory LinuxAppUpdater() => impl.createLinuxAppUpdater();

  bool get supported;

  Future<LinuxUpdateStatus> checkForUpdate({
    required AppReleaseApiAdapter api,
    String? currentVersion,
  });

  Future<void> installAndRestart(
    PlatformRelease release, {
    LinuxUpdateProgressCallback? onProgress,
  });
}

/// Compares dotted semantic version prefixes (ignoring `+build` metadata).
int compareReleaseVersions(String a, String b) {
  List<int> parse(String raw) {
    final core = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    final clean = core.split('-').first;
    return [for (final part in clean.split('.')) int.tryParse(part) ?? 0];
  }

  final pa = parse(a);
  final pb = parse(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final va = i < pa.length ? pa[i] : 0;
    final vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

/// Resolves the running app version from [Settings.current].
String runningAppVersion([String? override]) =>
    (override ?? Settings.current.version).trim();
