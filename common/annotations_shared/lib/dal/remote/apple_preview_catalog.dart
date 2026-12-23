import 'package:http/http.dart' as http;
import '../../core/landing_settings.dart';
import 'api_adapter.dart';
import 'app_release_api_adapter.dart';

/// Dynamic Apple development release metadata paths. All bytes traverse the
/// verified api_for_apps download gateway.
abstract final class ApplePreviewCatalog {
  static const macEndpoint = '/downloads/macos/installer';
  static const iosEndpoint = '/downloads/ios';
  static const macDownloadPath = '/downloads/macos/installer.dmg';
  static const iosDownloadPath = '/downloads/ios/manual.ipa';

  static Future<Map<DownloadPlatform, AppReleaseLookup>> load({
    ApiAdapter? api,
    http.Client? client,
  }) {
    final ownedClient = api == null && client == null ? http.Client() : null;
    final adapter = AppReleaseApiAdapter(
      api ?? ApiAdapter(client: client ?? ownedClient),
    );
    return adapter.loadAppleDevelopment().whenComplete(() {
      ownedClient?.close();
    });
  }
}
