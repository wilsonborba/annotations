import '../../core/landing_settings.dart';
import '../../dal/remote/app_release_api_adapter.dart';
import 'linux_app_updater.dart';

LinuxAppUpdater createLinuxAppUpdater() => const _StubLinuxAppUpdater();

final class _StubLinuxAppUpdater implements LinuxAppUpdater {
  const _StubLinuxAppUpdater();

  @override
  bool get supported => false;

  @override
  Future<LinuxUpdateStatus> checkForUpdate({
    required AppReleaseApiAdapter api,
    String? currentVersion,
  }) async => LinuxUpdateStatus(
    currentVersion: runningAppVersion(currentVersion),
    release: null,
    updateAvailable: false,
  );

  @override
  Future<void> installAndRestart(
    PlatformRelease release, {
    LinuxUpdateProgressCallback? onProgress,
  }) {
    throw UnsupportedError('Linux in-app updates are only supported on Linux.');
  }
}
