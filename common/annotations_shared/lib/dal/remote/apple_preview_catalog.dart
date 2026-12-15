import 'package:http/http.dart' as http;
import '../../core/landing_settings.dart';
import 'app_release_api_adapter.dart';

/// Fixed first-party development artifacts, independently gated from official
/// channels. All bytes traverse the verified api_for_apps download gateway.
abstract final class ApplePreviewCatalog {
  static const version = '2.9.2+69';
  static const macUrl =
      'https://api.asodya.com/apps/annotations/v1/downloads/macos/development.zip';
  static const iosUrl =
      'https://api.asodya.com/apps/annotations/v1/downloads/ios/manual.ipa';
  static const macSha256 =
      'f0f7385fca9df2f14e2b3e66fcbf291f53cb0f4e20a5ead90bd7fafd59f2be01';
  static const iosSha256 =
      '71cca1aeed4eba997817a65833942f6211f16d107a87eb03d98defad0aba55ef';
  static const macSize = 39207230;
  static const iosSize = 18453942;

  static Future<Map<DownloadPlatform, AppReleaseLookup>> load({
    http.Client? client,
  }) async {
    final transport = client ?? http.Client();
    Future<AppReleaseLookup> check(
      String url,
      String sha,
      int size,
      String filename,
      AppDistributionChannel channel,
    ) async {
      try {
        final response = await transport
            .send(http.Request('HEAD', Uri.parse(url))..followRedirects = false)
            .timeout(const Duration(seconds: 15));
        await response.stream.drain<void>().timeout(
          const Duration(seconds: 15),
        );
        if (response.statusCode == 404) {
          return const AppReleaseLookup(AppReleaseStatus.unavailable);
        }
        if (response.statusCode != 200 ||
            response.headers['x-content-sha256']?.toLowerCase() != sha ||
            int.tryParse(response.headers['content-length'] ?? '') != size) {
          return const AppReleaseLookup(AppReleaseStatus.error);
        }
        return AppReleaseLookup(
          AppReleaseStatus.available,
          release: PlatformRelease(
            version: version,
            checksum: sha,
            sizeBytes: size,
            filename: filename,
            downloadUrl: Uri.parse(url),
            channel: channel,
          ),
        );
      } catch (_) {
        return const AppReleaseLookup(AppReleaseStatus.error);
      }
    }

    try {
      final found = await Future.wait([
        check(
          macUrl,
          macSha256,
          macSize,
          'annotations-2.9.2-macos-universal-development.zip',
          AppDistributionChannel.development,
        ),
        check(
          iosUrl,
          iosSha256,
          iosSize,
          'annotations-2.9.2-ios-universal-manual.ipa',
          AppDistributionChannel.manualInstallation,
        ),
      ]);
      return {
        DownloadPlatform.mac: found[0],
        DownloadPlatform.iosIpados: found[1],
      };
    } finally {
      if (client == null) transport.close();
    }
  }
}
