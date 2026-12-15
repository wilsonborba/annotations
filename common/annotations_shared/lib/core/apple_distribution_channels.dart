import 'landing_settings.dart';

/// Owner configuration. Empty values never create an installation claim.
abstract final class AppleDistributionChannels {
  static const macProductionTag = '';
  static const macAppStoreUrl = '';
  static const iosAppStoreUrl = '';
  static const iosTestFlightUrl = '';
  static const productionMacAssetLabel =
      'annotations-production:macos:developer-id:notarized:com.asodya.annotations';

  static PlatformRelease? official({
    required String appStoreUrl,
    String testFlightUrl = '',
  }) {
    final store = validatedOfficialUrl(
      appStoreUrl,
      AppDistributionChannel.appStore,
    );
    if (store != null) {
      return PlatformRelease(
        downloadUrl: store,
        channel: AppDistributionChannel.appStore,
      );
    }
    final beta = validatedOfficialUrl(
      testFlightUrl,
      AppDistributionChannel.testFlight,
    );
    return beta == null
        ? null
        : PlatformRelease(
            downloadUrl: beta,
            channel: AppDistributionChannel.testFlight,
          );
  }

  static Uri? validatedOfficialUrl(String raw, AppDistributionChannel channel) {
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    final valid = channel == AppDistributionChannel.appStore
        ? uri.host == 'apps.apple.com' &&
              RegExp(
                r'^/(?:[a-z]{2}/)?app/(?:[^/]+/)?id[0-9]+$',
              ).hasMatch(uri.path)
        : channel == AppDistributionChannel.testFlight &&
              uri.host == 'testflight.apple.com' &&
              RegExp(r'^/join/[A-Za-z0-9]+$').hasMatch(uri.path);
    return valid ? uri : null;
  }
}
