import 'dart:io';
import 'package:annotations_shared/domain/services/linux_app_updater.dart';
import 'package:annotations_shared/domain/services/linux_app_updater_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late Directory directory;
  setUp(
    () => directory = Directory.systemTemp.createTempSync(
      'annotations-update-progress-',
    ),
  );
  tearDown(() => directory.deleteSync(recursive: true));
  final bytes = [1, 2, 3, 4, 5, 6];
  http.Client client({int? length}) => MockClient.streaming(
    (request, body) async => http.StreamedResponse(
      Stream<List<int>>.fromIterable([
        [1, 2],
        [3, 4, 5],
        [6],
      ]),
      200,
      contentLength: length,
    ),
  );

  test(
    'download progress reflects received bytes, then checksum verification',
    () async {
      final progress = <LinuxUpdateProgress>[];
      final target = File('${directory.path}/release.tar.gz');
      await downloadLinuxReleaseArchive(
        client: client(length: 6),
        url: Uri.parse('https://example.test/release'),
        target: target,
        expectedSha256: sha256.convert(bytes).toString(),
        expectedBytes: 6,
        onProgress: progress.add,
      );
      expect(target.readAsBytesSync(), bytes);
      final download = progress
          .where((p) => p.stage == LinuxUpdateStage.downloading)
          .toList();
      expect(download.first.receivedBytes, 0);
      expect(download.last.receivedBytes, 6);
      expect(download.last.fraction, 1);
      expect(
        download.map((p) => p.receivedBytes),
        orderedEquals(download.map((p) => p.receivedBytes).toList()..sort()),
      );
      expect(progress.last.stage, LinuxUpdateStage.verifying);
      expect(progress.last.fraction, isNull);
    },
  );

  test('unknown download size stays indeterminate', () async {
    final progress = <LinuxUpdateProgress>[];
    await downloadLinuxReleaseArchive(
      client: client(),
      url: Uri.parse('https://example.test/release'),
      target: File('${directory.path}/release.tar.gz'),
      expectedSha256: sha256.convert(bytes).toString(),
      onProgress: progress.add,
    );
    expect(progress.every((p) => p.fraction == null), isTrue);
    expect(
      progress
          .where((p) => p.stage == LinuxUpdateStage.downloading)
          .last
          .receivedBytes,
      6,
    );
  });

  test(
    'wrong size and wrong checksum stop the update before installation',
    () async {
      for (final expectedBytes in [5, 7]) {
        await expectLater(
          downloadLinuxReleaseArchive(
            client: client(length: 6),
            url: Uri.parse('https://example.test/release'),
            target: File('${directory.path}/release.tar.gz'),
            expectedSha256: sha256.convert(bytes).toString(),
            expectedBytes: expectedBytes,
          ),
          throwsStateError,
        );
      }
      await expectLater(
        downloadLinuxReleaseArchive(
          client: client(length: 6),
          url: Uri.parse('https://example.test/release'),
          target: File('${directory.path}/release.tar.gz'),
          expectedSha256: '0' * 64,
          expectedBytes: 6,
        ),
        throwsStateError,
      );
    },
  );
}
