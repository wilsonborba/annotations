import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../core/landing_settings.dart';
import '../../core/apple_distribution_channels.dart';
import 'app_release_api_adapter.dart';

/// Anonymous reads of this repository's published stable Mac release only.
/// No authenticated Asodya client or server-provided artifact origin is used.
Future<AppReleaseLookup> loadPublishedMacRelease({
  http.Client? client,
  String releaseTag = AppleDistributionChannels.macProductionTag,
}) async {
  final store = AppleDistributionChannels.official(
    appStoreUrl: AppleDistributionChannels.macAppStoreUrl,
  );
  if (store != null) {
    return AppReleaseLookup(AppReleaseStatus.available, release: store);
  }
  if (releaseTag.isEmpty) {
    return const AppReleaseLookup(AppReleaseStatus.unavailable);
  }
  if (!RegExp(r'^v[0-9]+\.[0-9]+\.[0-9]+$').hasMatch(releaseTag)) {
    return const AppReleaseLookup(AppReleaseStatus.error);
  }
  final transport = client ?? http.Client();
  try {
    final request =
        http.Request(
            'GET',
            Uri.https(
              'api.github.com',
              '/repos/wilsonborba/annotations/releases/tags/$releaseTag',
            ),
          )
          ..followRedirects = false
          ..headers['Accept'] = 'application/vnd.github+json';
    final response = await transport
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 404) {
      return const AppReleaseLookup(AppReleaseStatus.unavailable);
    }
    if (response.statusCode != 200) {
      return const AppReleaseLookup(AppReleaseStatus.error);
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 15),
    )) {
      if (bytes.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Release metadata too large');
      }
      bytes.addAll(chunk);
    }
    final value = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (value['draft'] != false || value['prerelease'] != false) {
      return const AppReleaseLookup(AppReleaseStatus.unavailable);
    }
    final tag = value['tag_name'];
    if (tag is! String || !RegExp(r'^v[0-9]+\.[0-9]+\.[0-9]+$').hasMatch(tag)) {
      throw const FormatException('Invalid release tag');
    }
    if (tag != releaseTag) {
      return const AppReleaseLookup(AppReleaseStatus.error);
    }
    final assets = value['assets'];
    if (assets is! List) throw const FormatException('Invalid release assets');
    final matches = assets
        .whereType<Map>()
        .where((a) => a['name'] == 'annotations-macos-universal.zip')
        .toList();
    if (matches.isEmpty) {
      return const AppReleaseLookup(AppReleaseStatus.unavailable);
    }
    if (matches.length != 1) {
      throw const FormatException('Ambiguous Mac release');
    }
    final asset = matches.single;
    if (asset['label'] != AppleDistributionChannels.productionMacAssetLabel) {
      return const AppReleaseLookup(AppReleaseStatus.unavailable);
    }
    final size = asset['size'], digest = asset['digest'];
    final destination = Uri.https(
      'github.com',
      '/wilsonborba/annotations/releases/download/$tag/annotations-macos-universal.zip',
    );
    if (size is! int ||
        size <= 0 ||
        digest is! String ||
        !RegExp(r'^sha256:[a-f0-9]{64}$').hasMatch(digest) ||
        asset['browser_download_url'] != destination.toString()) {
      throw const FormatException('Invalid Mac release integrity');
    }
    final published = DateTime.tryParse(value['published_at'] as String? ?? '');
    if (published == null) {
      throw const FormatException('Unpublished Mac release');
    }
    return AppReleaseLookup(
      AppReleaseStatus.available,
      release: PlatformRelease(
        version: tag.substring(1),
        date: published.toIso8601String().substring(0, 10),
        checksum: digest.substring(7),
        filename: 'annotations-macos-universal.zip',
        sizeBytes: size,
        downloadUrl: destination,
        installCommand:
            '${LandingSettings.linuxInstallCommand.replaceFirst(' | bash', '')} | ANNOTATIONS_MACOS_RELEASE_TAG=$releaseTag bash',
      ),
    );
  } catch (_) {
    return const AppReleaseLookup(AppReleaseStatus.error);
  } finally {
    if (client == null) transport.close();
  }
}
