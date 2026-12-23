import 'dart:convert';

import 'package:annotations_shared/core/landing_settings.dart';
import 'package:annotations_shared/dal/remote/api_adapter.dart';
import 'package:annotations_shared/dal/remote/app_release_api_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> androidMetadata({
  String path = '/downloads/android/apk',
  String version = '2.4.0+1',
  String filename = 'annotations-2.4.0.apk',
  int sizeBytes = 4096,
  String? sha256,
}) => {
  'available': true,
  'version': version,
  'filename': filename,
  'size_bytes': sizeBytes,
  'sha256': sha256 ?? List.filled(64, 'a').join(),
  'download_path': path,
  'fsm_reference': 'private-reference-must-not-be-used',
};

Map<String, dynamic> linuxMetadata() => {
  'available': true,
  'version': '2.4.0',
  'filename': 'annotations-linux-x64.tar.gz',
  'size_bytes': 8192,
  'sha256': 'b' * 64,
  'download_path': '/downloads/linux-x64/tar.gz',
};

void main() {
  test(
    'uses public metadata and builds URLs beneath the configured API base',
    () async {
      final requests = <http.Request>[];
      final adapter = AppReleaseApiAdapter(
        ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient((request) async {
            requests.add(request);
            expect(request.method, 'GET');
            expect(request.headers.containsKey('authorization'), isFalse);
            expect(request.headers.containsKey('cookie'), isFalse);
            final value = request.url.path.endsWith('/downloads/android')
                ? androidMetadata()
                : linuxMetadata();
            return http.Response(jsonEncode(value), 200);
          }),
        ),
      );

      final catalog = await adapter.load();
      final android = catalog.platforms[DownloadPlatform.android]!;
      final linux = catalog.platforms[DownloadPlatform.linux]!;
      expect(requests.map((request) => request.url.path).toSet(), {
        '/apps/annotations/v1/downloads/android',
        '/apps/annotations/v1/downloads/linux-x64',
      });
      expect(android.status, AppReleaseStatus.available);
      expect(
        android.release?.downloadUrl?.toString(),
        'https://api.example/apps/annotations/v1/downloads/android/apk',
      );
      expect(android.release?.filename, 'annotations-2.4.0.apk');
      expect(android.release?.installCommand, isNull);
      expect(android.release?.sizeBytes, 4096);
      expect(android.release?.checksum, 'a' * 64);
      expect(
        android.release?.downloadUrl.toString().contains('private-reference'),
        isFalse,
      );
      expect(linux.status, AppReleaseStatus.available);
      expect(linux.release?.installCommand, LandingSettings.linuxInstallCommand);
      expect(
        linux.release?.downloadUrl?.path,
        '/apps/annotations/v1/downloads/linux-x64/tar.gz',
      );
    },
  );

  test(
    'unavailable and failed metadata remain distinct and fail closed',
    () async {
      final unavailable = AppReleaseApiAdapter(
        ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient(
            (_) async => http.Response(jsonEncode({'available': false}), 200),
          ),
        ),
      );
      final noRelease = await unavailable.load();
      expect(
        noRelease.platforms.values,
        everyElement(
          isA<AppReleaseLookup>().having(
            (lookup) => lookup.status,
            'status',
            AppReleaseStatus.unavailable,
          ),
        ),
      );

      final outage = AppReleaseApiAdapter(
        ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient((_) async => http.Response('{}', 503)),
        ),
      );
      final failed = await outage.load();
      expect(
        failed.platforms.values,
        everyElement(
          isA<AppReleaseLookup>().having(
            (lookup) => lookup.status,
            'status',
            AppReleaseStatus.error,
          ),
        ),
      );
    },
  );

  test('rejects mismatched paths and malformed release fields', () async {
    final malformed = [
      androidMetadata(path: '/redirect/outside'),
      androidMetadata(version: '../2.4.0'),
      androidMetadata(filename: '../release.apk'),
      androidMetadata(filename: 'release.tar.gz'),
      androidMetadata(sizeBytes: 0),
      androidMetadata(sha256: 'A' * 64),
    ];
    for (final response in malformed) {
      final adapter = AppReleaseApiAdapter(
        ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient(
            (request) async => http.Response(
              jsonEncode(
                request.url.path.endsWith('/downloads/android')
                    ? response
                    : linuxMetadata(),
              ),
              200,
            ),
          ),
        ),
      );
      final catalog = await adapter.load();
      expect(
        catalog.platforms[DownloadPlatform.android]?.status,
        AppReleaseStatus.error,
      );
      expect(catalog.platforms[DownloadPlatform.android]?.release, isNull);
    }
  });

  test(
    'includeMac loads dynamic macOS and iOS development releases via api',
    () async {
      final requests = <http.Request>[];
      final adapter = AppReleaseApiAdapter(
        ApiAdapter(
          base: 'https://api.example/apps/annotations/v1',
          client: MockClient((request) async {
            requests.add(request);
            final path = request.url.path;
            final payload = switch (path) {
              '/apps/annotations/v1/downloads/android' => androidMetadata(),
              '/apps/annotations/v1/downloads/linux-x64' => linuxMetadata(),
              '/apps/annotations/v1/downloads/macos/installer' => {
                'available': true,
                'version': '2.11.0',
                'filename': 'annotations-2.11.0-macos-universal-development.dmg',
                'size_bytes': 38912602,
                'sha256': 'c' * 64,
                'download_path': '/downloads/macos/installer.dmg',
              },
              '/apps/annotations/v1/downloads/ios' => {
                'available': true,
                'version': '2.11.0',
                'filename': 'annotations-2.11.0-ios-universal-manual.ipa',
                'size_bytes': 18458523,
                'sha256': 'd' * 64,
                'download_path': '/downloads/ios/manual.ipa',
              },
              _ => throw StateError('Unexpected path $path'),
            };
            return http.Response(jsonEncode(payload), 200);
          }),
        ),
        macReleaseLookup: () async =>
            const AppReleaseLookup(AppReleaseStatus.unavailable),
      );

      final catalog = await adapter.load(includeMac: true);
      expect(requests.map((r) => r.url.path).toSet(), {
        '/apps/annotations/v1/downloads/android',
        '/apps/annotations/v1/downloads/linux-x64',
        '/apps/annotations/v1/downloads/macos/installer',
        '/apps/annotations/v1/downloads/ios',
      });
      final mac = catalog.development[DownloadPlatform.mac]!;
      final ios = catalog.development[DownloadPlatform.iosIpados]!;
      expect(mac.status, AppReleaseStatus.available);
      expect(mac.release?.version, '2.11.0');
      expect(mac.release?.channel, AppDistributionChannel.development);
      expect(
        mac.release?.downloadUrl?.toString(),
        'https://api.example/apps/annotations/v1/downloads/macos/installer.dmg',
      );
      expect(ios.status, AppReleaseStatus.available);
      expect(ios.release?.version, '2.11.0');
      expect(ios.release?.channel, AppDistributionChannel.manualInstallation);
      expect(
        ios.release?.downloadUrl?.toString(),
        'https://api.example/apps/annotations/v1/downloads/ios/manual.ipa',
      );
      expect(
        catalog.platforms[DownloadPlatform.mac]?.status,
        AppReleaseStatus.unavailable,
      );
      expect(
        catalog.platforms[DownloadPlatform.iosIpados]?.status,
        AppReleaseStatus.unavailable,
      );
    },
  );
}
