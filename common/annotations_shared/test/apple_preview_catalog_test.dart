import 'dart:convert';

import 'package:annotations_shared/core/landing_settings.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/apple_preview_catalog.dart';
import 'package:annotations_shared/dal/remote/app_release_api_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> _macMetadata({
  String version = '2.11.0',
  String filename = 'annotations-2.11.0-macos-universal-development.dmg',
  int sizeBytes = 38912602,
  String? sha256,
  String downloadPath = ApplePreviewCatalog.macDownloadPath,
}) => {
  'available': true,
  'version': version,
  'filename': filename,
  'size_bytes': sizeBytes,
  'sha256': sha256 ?? 'c' * 64,
  'download_path': downloadPath,
};

Map<String, dynamic> _iosMetadata({
  String version = '2.11.0',
  String filename = 'annotations-2.11.0-ios-universal-manual.ipa',
  int sizeBytes = 18458523,
  String? sha256,
  String downloadPath = ApplePreviewCatalog.iosDownloadPath,
}) => {
  'available': true,
  'version': version,
  'filename': filename,
  'size_bytes': sizeBytes,
  'sha256': sha256 ?? 'd' * 64,
  'download_path': downloadPath,
};

void main() {
  test('loads dynamic Apple development and manual metadata via ApiAdapter', () async {
    final requests = <http.Request>[];
    final found = await ApplePreviewCatalog.load(
      api: ApiAdapter(
        base: 'https://api.example/apps/annotations/v1',
        client: MockClient((request) async {
          requests.add(request);
          expect(request.method, 'GET');
          expect(request.headers.containsKey('authorization'), isFalse);
          expect(request.headers.containsKey('cookie'), isFalse);
          final payload = request.url.path.endsWith('/downloads/ios')
              ? _iosMetadata()
              : _macMetadata();
          return http.Response(jsonEncode(payload), 200);
        }),
      ),
    );
    expect(requests.map((r) => r.url.path).toSet(), {
      '/apps/annotations/v1/downloads/macos/installer',
      '/apps/annotations/v1/downloads/ios',
    });
    expect(found[DownloadPlatform.mac]!.status, AppReleaseStatus.available);
    expect(
      found[DownloadPlatform.mac]!.release!.downloadUrl.toString(),
      'https://api.example/apps/annotations/v1/downloads/macos/installer.dmg',
    );
    expect(found[DownloadPlatform.mac]!.release!.version, '2.11.0');
    expect(
      found[DownloadPlatform.mac]!.release!.channel,
      AppDistributionChannel.development,
    );
    expect(
      found[DownloadPlatform.iosIpados]!.status,
      AppReleaseStatus.available,
    );
    expect(
      found[DownloadPlatform.iosIpados]!.release!.downloadUrl.toString(),
      'https://api.example/apps/annotations/v1/downloads/ios/manual.ipa',
    );
    expect(found[DownloadPlatform.iosIpados]!.release!.version, '2.11.0');
    expect(
      found[DownloadPlatform.iosIpados]!.release!.channel,
      AppDistributionChannel.manualInstallation,
    );
  });

  test('legacy ZIP metadata cannot enable the DMG action', () async {
    for (final mac in [
      _macMetadata(filename: 'annotations-2.11.0-macos-universal-development.zip'),
      _macMetadata(downloadPath: '/downloads/macos/development.zip'),
    ]) {
      final found = await ApplePreviewCatalog.load(
        api: ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient(
            (r) async => http.Response(
              jsonEncode(r.url.path.endsWith('/downloads/ios') ? _iosMetadata() : mac),
              200,
            ),
          ),
        ),
      );
      expect(found[DownloadPlatform.mac]!.status, AppReleaseStatus.error);
      expect(found[DownloadPlatform.mac]!.release, isNull);
      expect(found[DownloadPlatform.iosIpados]!.status, AppReleaseStatus.available);
    }
  });

  test('malformed Apple metadata fails closed without enabling downloads', () async {
    for (final payload in [
      _iosMetadata(sizeBytes: 0),
      _iosMetadata(sha256: '0' * 10),
      _iosMetadata(downloadPath: '/downloads/other/manual.ipa'),
      _iosMetadata(filename: 'annotations.zip'),
    ]) {
      final found = await ApplePreviewCatalog.load(
        api: ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient(
            (request) async => http.Response(
              jsonEncode(
                request.url.path.endsWith('/downloads/ios')
                    ? payload
                    : _macMetadata(sizeBytes: 0),
              ),
              200,
            ),
          ),
        ),
      );
      expect(
        found.values.every(
          (entry) =>
              entry.status == AppReleaseStatus.error && entry.release == null,
        ),
        isTrue,
      );
    }
  });

  test('unpublished Apple preview is unavailable without affecting official channels', () async {
    final found = await ApplePreviewCatalog.load(
      api: ApiAdapter(
        base: 'https://api.example/apps/annotations/v1',
        client: MockClient(
          (_) async => http.Response(jsonEncode({'available': false}), 200),
        ),
      ),
    );
    expect(
      found.values.every(
        (entry) => entry.status == AppReleaseStatus.unavailable,
      ),
      isTrue,
    );
  });
}
