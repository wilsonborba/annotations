import '../../core/landing_settings.dart';
import 'api_adapter.dart';
import 'mac_release_catalog.dart';
import 'apple_preview_catalog.dart';
import '../../core/apple_distribution_channels.dart';

enum AppReleaseStatus { loading, available, unavailable, error }

class AppReleaseLookup {
  const AppReleaseLookup(this.status, {this.release});

  final AppReleaseStatus status;
  final PlatformRelease? release;
}

class AppReleaseCatalog {
  const AppReleaseCatalog(this.platforms, {this.development = const {}});

  final Map<DownloadPlatform, AppReleaseLookup> platforms;
  final Map<DownloadPlatform, AppReleaseLookup> development;

  static const loading = AppReleaseCatalog(
    {
      DownloadPlatform.mac: AppReleaseLookup(AppReleaseStatus.loading),
      DownloadPlatform.android: AppReleaseLookup(AppReleaseStatus.loading),
      DownloadPlatform.linux: AppReleaseLookup(AppReleaseStatus.loading),
    },
    development: {
      DownloadPlatform.mac: AppReleaseLookup(AppReleaseStatus.loading),
      DownloadPlatform.iosIpados: AppReleaseLookup(AppReleaseStatus.loading),
    },
  );
}

/// Reads public Annotations release metadata. Artifact URLs are assembled from
/// the configured API base and a platform-specific allowlisted route; server
/// supplied paths and private storage references are never followed.
class AppReleaseApiAdapter {
  const AppReleaseApiAdapter(this.api, {this.macReleaseLookup});

  final ApiAdapter api;
  final Future<AppReleaseLookup> Function()? macReleaseLookup;

  Future<AppReleaseCatalog> load({bool includeMac = false}) async {
    final preview = includeMac
        ? loadAppleDevelopment()
        : Future.value(<DownloadPlatform, AppReleaseLookup>{});
    final results = await Future.wait([
      _loadPlatform(
        endpoint: '/downloads/android',
        downloadPath: '/downloads/android/apk',
        extension: '.apk',
      ),
      _loadPlatform(
        endpoint: '/downloads/linux-x64',
        downloadPath: '/downloads/linux-x64/tar.gz',
        extension: '.tar.gz',
        installCommand: LandingSettings.linuxInstallCommand,
      ),
      if (includeMac) (macReleaseLookup?.call() ?? loadPublishedMacRelease()),
    ]);
    final ios = includeMac
        ? AppleDistributionChannels.official(
            appStoreUrl: AppleDistributionChannels.iosAppStoreUrl,
            testFlightUrl: AppleDistributionChannels.iosTestFlightUrl,
          )
        : null;
    return AppReleaseCatalog({
      DownloadPlatform.android: results[0],
      DownloadPlatform.linux: results[1],
      if (includeMac) DownloadPlatform.mac: results[2],
      if (includeMac)
        DownloadPlatform.iosIpados: AppReleaseLookup(
          ios == null
              ? AppReleaseStatus.unavailable
              : AppReleaseStatus.available,
          release: ios,
        ),
    }, development: await preview);
  }

  Future<Map<DownloadPlatform, AppReleaseLookup>> loadAppleDevelopment() async {
    final results = await Future.wait([
      _loadPlatform(
        endpoint: ApplePreviewCatalog.macEndpoint,
        downloadPath: ApplePreviewCatalog.macDownloadPath,
        extension: '.zip',
        channel: AppDistributionChannel.development,
      ),
      _loadPlatform(
        endpoint: ApplePreviewCatalog.iosEndpoint,
        downloadPath: ApplePreviewCatalog.iosDownloadPath,
        extension: '.ipa',
        channel: AppDistributionChannel.manualInstallation,
      ),
    ]);
    return {
      DownloadPlatform.mac: results[0],
      DownloadPlatform.iosIpados: results[1],
    };
  }

  Future<AppReleaseLookup> _loadPlatform({
    required String endpoint,
    required String downloadPath,
    required String extension,
    String? installCommand,
    AppDistributionChannel? channel,
  }) async {
    try {
      final metadata = await api.request(endpoint);
      if (metadata['available'] == false) {
        return const AppReleaseLookup(AppReleaseStatus.unavailable);
      }
      if (metadata['available'] != true ||
          metadata['download_path'] != downloadPath) {
        return const AppReleaseLookup(AppReleaseStatus.error);
      }

      final version = metadata['version'];
      final filename = metadata['filename'];
      final sizeBytes = metadata['size_bytes'];
      final sha256 = metadata['sha256'];
      if (version is! String ||
          !_validVersion(version) ||
          filename is! String ||
          !_validFilename(filename, extension) ||
          sizeBytes is! int ||
          sizeBytes <= 0 ||
          sha256 is! String ||
          !_validSha256(sha256)) {
        return const AppReleaseLookup(AppReleaseStatus.error);
      }

      final base = Uri.tryParse(api.base);
      if (base == null ||
          !base.hasAuthority ||
          (base.scheme != 'https' && base.scheme != 'http') ||
          base.userInfo.isNotEmpty ||
          base.hasQuery ||
          base.hasFragment) {
        return const AppReleaseLookup(AppReleaseStatus.error);
      }
      final basePath = base.path.endsWith('/')
          ? base.path.substring(0, base.path.length - 1)
          : base.path;
      final uri = base.replace(path: '$basePath$downloadPath');
      return AppReleaseLookup(
        AppReleaseStatus.available,
        release: PlatformRelease(
          version: version,
          checksum: sha256,
          installCommand: installCommand,
          filename: filename,
          sizeBytes: sizeBytes,
          downloadUrl: uri,
          channel: channel ?? AppDistributionChannel.direct,
        ),
      );
    } catch (_) {
      return const AppReleaseLookup(AppReleaseStatus.error);
    }
  }

  static bool _validVersion(String value) =>
      value.length <= 80 && RegExp(r'^[A-Za-z0-9.+_-]+$').hasMatch(value);

  static bool _validFilename(String value, String extension) =>
      value.length <= 180 &&
      RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(value) &&
      value.endsWith(extension);

  static bool _validSha256(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value);
}
