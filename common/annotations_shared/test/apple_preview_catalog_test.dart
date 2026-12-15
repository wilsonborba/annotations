import 'package:annotations_shared/core/landing_settings.dart';
import 'package:annotations_shared/dal/remote/apple_preview_catalog.dart';
import 'package:annotations_shared/dal/remote/app_release_api_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'only verified fixed gateway HEAD metadata enables preview downloads',
    () async {
      final found = await ApplePreviewCatalog.load(
        client: MockClient((request) async {
          expect(request.method, 'HEAD');
          expect(request.followRedirects, isFalse);
          expect(request.headers.containsKey('authorization'), isFalse);
          expect(request.headers.containsKey('cookie'), isFalse);
          expect(request.url.host, 'api.asodya.com');
          final ios = request.url.toString() == ApplePreviewCatalog.iosUrl;
          return http.Response(
            '',
            200,
            headers: {
              'content-length':
                  '${ios ? ApplePreviewCatalog.iosSize : ApplePreviewCatalog.macSize}',
              'x-content-sha256': ios
                  ? ApplePreviewCatalog.iosSha256
                  : ApplePreviewCatalog.macSha256,
            },
          );
        }),
      );
      expect(
        found[DownloadPlatform.iosIpados]!.status,
        AppReleaseStatus.available,
      );
      expect(
        found[DownloadPlatform.iosIpados]!.release!.downloadUrl.toString(),
        ApplePreviewCatalog.iosUrl,
      );
      expect(found[DownloadPlatform.iosIpados]!.release!.version, '2.9.2+69');
      expect(
        found[DownloadPlatform.mac]!.release!.channel,
        AppDistributionChannel.development,
      );
    },
  );
  test(
    'missing or incorrect digest and length never enable manual installation',
    () async {
      for (final headers in [
        {},
        {
          'content-length': '1',
          'x-content-sha256': ApplePreviewCatalog.iosSha256,
        },
        {
          'content-length': '${ApplePreviewCatalog.iosSize}',
          'x-content-sha256': '0' * 64,
        },
      ]) {
        final found = await ApplePreviewCatalog.load(
          client: MockClient(
            (_) async =>
                http.Response('', 200, headers: headers.cast<String, String>()),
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
    },
  );
  test(
    'unpublished preview is unavailable without affecting official channels',
    () async {
      final found = await ApplePreviewCatalog.load(
        client: MockClient((_) async => http.Response('', 404)),
      );
      expect(
        found.values.every(
          (entry) => entry.status == AppReleaseStatus.unavailable,
        ),
        isTrue,
      );
    },
  );
}
