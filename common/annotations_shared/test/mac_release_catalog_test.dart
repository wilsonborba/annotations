import 'dart:convert';
import 'package:annotations_shared/core/apple_distribution_channels.dart';
import 'package:annotations_shared/core/landing_settings.dart';
import 'package:annotations_shared/dal/remote/app_release_api_adapter.dart';
import 'package:annotations_shared/dal/remote/mac_release_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  Map<String, dynamic> release() => {
    'tag_name': 'v2.10.0',
    'draft': false,
    'prerelease': false,
    'published_at': '2026-12-15T00:00:00Z',
    'assets': [
      {
        'name': 'annotations-macos-universal.zip',
        'label': AppleDistributionChannels.productionMacAssetLabel,
        'size': 12345,
        'digest': 'sha256:${'a' * 64}',
        'browser_download_url':
            'https://github.com/wilsonborba/annotations/releases/download/v2.10.0/annotations-macos-universal.zip',
      },
    ],
  };
  test(
    'Mac stable discovery is anonymous and pins canonical release bytes',
    () async {
      final result = await loadPublishedMacRelease(
        releaseTag: 'v2.10.0',
        client: MockClient((r) async {
          expect(
            r.url,
            Uri.parse(
              'https://api.github.com/repos/wilsonborba/annotations/releases/tags/v2.10.0',
            ),
          );
          expect(r.headers.containsKey('authorization'), isFalse);
          expect(r.headers.containsKey('cookie'), isFalse);
          expect(r.headers.containsKey('x-uuid'), isFalse);
          return http.Response(jsonEncode(release()), 200);
        }),
      );
      expect(result.status, AppReleaseStatus.available);
      expect(result.release!.version, '2.10.0');
      expect(result.release!.checksum, 'a' * 64);
      expect(result.release!.filename, 'annotations-macos-universal.zip');
    },
  );
  test(
    'QA prereleases, missing assets and unavailable releases never enable Mac',
    () async {
      for (final value in [
        {...release(), 'prerelease': true},
        {...release(), 'draft': true},
        {...release(), 'assets': []},
      ]) {
        final result = await loadPublishedMacRelease(
          releaseTag: 'v2.10.0',
          client: MockClient(
            (_) async => http.Response(jsonEncode(value), 200),
          ),
        );
        expect(result.status, AppReleaseStatus.unavailable);
        expect(result.release, isNull);
      }
    },
  );
  test(
    'untrusted origin, missing integrity and malformed metadata fail closed',
    () async {
      for (final value in [
        {
          ...release(),
          'assets': [
            {
              'name': 'annotations-macos-universal.zip',
              'label': AppleDistributionChannels.productionMacAssetLabel,
              'size': 12345,
              'digest': 'sha256:${'a' * 64}',
              'browser_download_url': 'https://untrusted.example/app.zip',
            },
          ],
        },
        {
          ...release(),
          'assets': [
            {
              'name': 'annotations-macos-universal.zip',
              'label': AppleDistributionChannels.productionMacAssetLabel,
              'size': 12345,
              'browser_download_url':
                  'https://github.com/wilsonborba/annotations/releases/download/v2.10.0/annotations-macos-universal.zip',
            },
          ],
        },
        {...release(), 'tag_name': '../other'},
      ]) {
        final result = await loadPublishedMacRelease(
          releaseTag: 'v2.10.0',
          client: MockClient(
            (_) async => http.Response(jsonEncode(value), 200),
          ),
        );
        expect(result.status, AppReleaseStatus.error);
        expect(result.release, isNull);
      }
    },
  );
  test('no configured production channel performs no discovery', () async {
    final result = await loadPublishedMacRelease(
      client: MockClient((_) async {
        fail('Unconfigured Mac channel must not read latest');
      }),
    );
    expect(result.status, AppReleaseStatus.unavailable);
  });
  test('stable QA zip without operator approval remains unavailable', () async {
    final value = release();
    (value['assets'] as List).single.remove('label');
    final result = await loadPublishedMacRelease(
      releaseTag: 'v2.10.0',
      client: MockClient((_) async => http.Response(jsonEncode(value), 200)),
    );
    expect(result.status, AppReleaseStatus.unavailable);
  });
  test(
    'official Apple channels accept only canonical store or TestFlight URLs',
    () {
      expect(
        AppleDistributionChannels.official(
          appStoreUrl: 'https://apps.apple.com/us/app/annotations/id123456',
        )?.channel,
        AppDistributionChannel.appStore,
      );
      expect(
        AppleDistributionChannels.official(
          appStoreUrl: '',
          testFlightUrl: 'https://testflight.apple.com/join/Ab123',
        )?.channel,
        AppDistributionChannel.testFlight,
      );
      for (final url in [
        '',
        'https://example.com/app/id123',
        'https://apps.apple.com/us/app/a/id123?token=secret',
        'https://user@apps.apple.com/app/id123',
        'http://apps.apple.com/app/id123',
      ]) {
        expect(AppleDistributionChannels.official(appStoreUrl: url), isNull);
      }
    },
  );
}
