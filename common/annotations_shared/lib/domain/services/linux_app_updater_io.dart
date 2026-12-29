import 'dart:io';

import 'package:asodya_ui/asodya_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../core/landing_settings.dart';
import '../../dal/remote/app_release_api_adapter.dart';
import 'linux_app_updater.dart';

LinuxAppUpdater createLinuxAppUpdater() => _IoLinuxAppUpdater();

final class _IoLinuxAppUpdater implements LinuxAppUpdater {
  @override
  bool get supported => Platform.isLinux || Platform.isMacOS;

  @override
  Future<LinuxUpdateStatus> checkForUpdate({
    required AppReleaseApiAdapter api,
    String? currentVersion,
  }) async {
    var current = runningAppVersion(currentVersion);
    if (currentVersion == null && Platform.isLinux) {
      try {
        final bundleRoot = Directory(Platform.resolvedExecutable).parent.parent;
        final versionFile = File('${bundleRoot.path}/VERSION');
        if (await versionFile.exists()) {
          final text = (await versionFile.readAsString()).trim();
          if (text.isNotEmpty) current = text;
        }
      } catch (_) {}
    }
    final catalog = await api.load();
    final targetRelease = Platform.isMacOS
        ? (catalog.platforms[DownloadPlatform.mac]?.release ??
              catalog.development[DownloadPlatform.mac]?.release)
        : catalog.platforms[DownloadPlatform.linux]?.release;
    final available =
        targetRelease != null &&
        targetRelease.version != null &&
        targetRelease.downloadUrl != null &&
        compareReleaseVersions(targetRelease.version!, current) > 0;
    return LinuxUpdateStatus(
      currentVersion: current,
      release: targetRelease,
      updateAvailable: available,
    );
  }

  @override
  Future<void> installAndRestart(
    PlatformRelease release, {
    LinuxUpdateProgressCallback? onProgress,
  }) async {
    if (Platform.isMacOS) {
      final downloadUrl = release.downloadUrl;
      final expectedSha = release.checksum?.trim().toLowerCase();
      final sizeBytes = release.sizeBytes ?? 0;
      if (downloadUrl == null ||
          downloadUrl.scheme != 'https' ||
          expectedSha == null ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha) ||
          sizeBytes <= 0) {
        throw StateError('Missing verified macOS download metadata.');
      }
      const config = AsodyaDesktopUpdateConfig(
        appSlug: 'annotations',
        linuxExecutableName: 'annotations_local',
        macosBundleId: 'com.asodya.annotations',
        macosAppBundleName: 'Annotations.app',
      );
      final filename = downloadUrl.pathSegments.isNotEmpty
          ? downloadUrl.pathSegments.last
          : 'annotations-macos.zip';
      await AsodyaDesktopUpdater().installAndRestart(
        config: config,
        release: AsodyaDesktopRelease(
          platform: AsodyaDesktopPlatform.macos,
          version: release.version ?? '0.0.0',
          filename: filename,
          downloadUrl: downloadUrl,
          sha256: expectedSha,
          sizeBytes: sizeBytes,
        ),
        onProgress: onProgress == null
            ? null
            : (AsodyaDesktopUpdateProgress p) {
                final stage = switch (p.stage) {
                  AsodyaDesktopUpdateStage.downloading =>
                    LinuxUpdateStage.downloading,
                  AsodyaDesktopUpdateStage.verifying =>
                    LinuxUpdateStage.verifying,
                  AsodyaDesktopUpdateStage.extracting =>
                    LinuxUpdateStage.extracting,
                  AsodyaDesktopUpdateStage.installing =>
                    LinuxUpdateStage.installing,
                  AsodyaDesktopUpdateStage.restarting =>
                    LinuxUpdateStage.restarting,
                };
                onProgress(
                  LinuxUpdateProgress(
                    stage,
                    receivedBytes: p.receivedBytes,
                    totalBytes: p.totalBytes,
                  ),
                );
              },
      );
      return;
    }
    if (!Platform.isLinux) {
      throw UnsupportedError(
        'Desktop in-app updates are only supported on Linux and macOS.',
      );
    }
    final downloadUrl = release.downloadUrl;
    final expectedSha = release.checksum?.trim().toLowerCase();
    if (downloadUrl == null ||
        downloadUrl.scheme != 'https' ||
        expectedSha == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha)) {
      throw StateError('Missing verified Linux download metadata.');
    }

    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) {
      throw StateError('HOME directory is not set.');
    }
    final xdgData = Platform.environment['XDG_DATA_HOME'];
    final dataHome = (xdgData != null && xdgData.isNotEmpty)
        ? xdgData
        : '$home/.local/share';
    final appHome = '$dataHome/annotations';
    final xdgBin = Platform.environment['XDG_BIN_HOME'];
    final binHome = (xdgBin != null && xdgBin.isNotEmpty)
        ? xdgBin
        : '$home/.local/bin';

    final tempDir = await Directory.systemTemp.createTemp(
      'annotations-update-',
    );
    try {
      final archiveFile = File('${tempDir.path}/annotations-linux-x64.tar.gz');
      final client = http.Client();
      try {
        await downloadLinuxReleaseArchive(
          client: client,
          url: downloadUrl,
          target: archiveFile,
          expectedSha256: expectedSha,
          expectedBytes: release.sizeBytes,
          onProgress: onProgress,
        );
      } finally {
        client.close();
      }

      onProgress?.call(const LinuxUpdateProgress(LinuxUpdateStage.extracting));
      final listResult = await Process.run('tar', ['-tvzf', archiveFile.path]);
      if (listResult.exitCode != 0) {
        throw StateError('Downloaded archive could not be inspected.');
      }
      final listing = (listResult.stdout as String)
          .split('\n')
          .where((l) => l.trim().isNotEmpty);
      for (final line in listing) {
        final kind = line[0];
        if (kind != '-' && kind != 'd') {
          throw StateError(
            'Links and special files are disallowed in archive.',
          );
        }
        final parts = line.trim().split(RegExp(r'\s+'));
        final member = parts.isEmpty ? '' : parts.last;
        if (member.isEmpty ||
            member.startsWith('/') ||
            member.contains('..') ||
            (!member.startsWith('bundle/') && member != 'VERSION')) {
          throw StateError('Unexpected archive path: $member');
        }
      }

      await Directory(appHome).create(recursive: true);
      final currentPath = '$appHome/current';
      if (await Link(currentPath).exists()) {
        throw StateError('Refusing to replace symlink application directory.');
      }

      final stagePath = '$appHome/.stage.$pid';
      final previousPath = '$appHome/.previous.$pid';
      final stageDir = Directory(stagePath);
      if (await stageDir.exists()) await stageDir.delete(recursive: true);
      await stageDir.create(recursive: true);

      try {
        final extractResult = await Process.run('tar', [
          '--no-same-owner',
          '--no-same-permissions',
          '-xzf',
          archiveFile.path,
          '-C',
          stagePath,
        ]);
        if (extractResult.exitCode != 0) {
          throw StateError('Archive extraction failed.');
        }
        final binary = File('$stagePath/bundle/annotations_local');
        final assetsDir = Directory('$stagePath/bundle/data/flutter_assets');
        if (!await binary.exists() || !await assetsDir.exists()) {
          throw StateError('Release archive is incomplete.');
        }
        await File('$stagePath/.asodya-installed').writeAsString('in-app\n');

        onProgress?.call(
          const LinuxUpdateProgress(LinuxUpdateStage.installing),
        );
        final currentDir = Directory(currentPath);
        final previousDir = Directory(previousPath);
        final hadCurrent = await currentDir.exists();
        if (hadCurrent) {
          if (await previousDir.exists()) {
            await previousDir.delete(recursive: true);
          }
          await currentDir.rename(previousPath);
        }
        try {
          await stageDir.rename(currentPath);
        } catch (err) {
          if (hadCurrent && await previousDir.exists()) {
            await previousDir.rename(currentPath);
          }
          rethrow;
        }
        if (await previousDir.exists()) {
          await previousDir.delete(recursive: true);
        }
      } catch (_) {
        if (await stageDir.exists()) await stageDir.delete(recursive: true);
        rethrow;
      }

      await Directory(binHome).create(recursive: true);
      final launcherFile = File('$binHome/annotations');
      if (!await launcherFile.exists() ||
          (await launcherFile.readAsString()).contains(
            'ASODYA_ANNOTATIONS_USER_LAUNCHER',
          )) {
        await launcherFile.writeAsString(
          '#!/usr/bin/env bash\n'
          '# ASODYA_ANNOTATIONS_USER_LAUNCHER\n'
          'set -euo pipefail\n'
          'export ASODYA_ANNOTATIONS_ICON="\${XDG_DATA_HOME:-\$HOME/.local/share}/annotations/current/bundle/data/native/annotations.png"\n'
          'exec "\${XDG_DATA_HOME:-\$HOME/.local/share}/annotations/current/bundle/annotations_local" "\$@"\n',
        );
        await Process.run('chmod', ['0755', launcherFile.path]);
      }

      // exit(0) below does not run Dart finally blocks. Release the verified
      // download before relaunching; extraction and all readers have finished.
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      onProgress?.call(const LinuxUpdateProgress(LinuxUpdateStage.restarting));
      final launchExec = File('$currentPath/bundle/annotations_local').path;
      await Process.start(
        launchExec,
        const [],
        mode: ProcessStartMode.detached,
      );
      exit(0);
    } finally {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  }
}

/// Downloads and verifies the same archive that the updater installs. Progress
/// comes from received bytes; later work is reported as named stages.
Future<void> downloadLinuxReleaseArchive({
  required http.Client client,
  required Uri url,
  required File target,
  required String expectedSha256,
  int? expectedBytes,
  LinuxUpdateProgressCallback? onProgress,
}) async {
  final response = await client
      .send(http.Request('GET', url))
      .timeout(const Duration(minutes: 5));
  if (response.statusCode != 200) {
    throw StateError('Download failed with HTTP ${response.statusCode}.');
  }
  final total = expectedBytes ?? response.contentLength;
  var received = 0;
  var lastReport = DateTime.fromMillisecondsSinceEpoch(0);
  onProgress?.call(
    LinuxUpdateProgress(LinuxUpdateStage.downloading, totalBytes: total),
  );
  final sink = target.openWrite();
  try {
    await for (final chunk in response.stream.timeout(
      const Duration(minutes: 5),
    )) {
      sink.add(chunk);
      received += chunk.length;
      if (expectedBytes != null && received > expectedBytes) {
        throw StateError('Release archive exceeds its declared size.');
      }
      final now = DateTime.now();
      if (now.difference(lastReport).inMilliseconds >= 125 ||
          received == total) {
        lastReport = now;
        onProgress?.call(
          LinuxUpdateProgress(
            LinuxUpdateStage.downloading,
            receivedBytes: received,
            totalBytes: total,
          ),
        );
      }
    }
    await sink.flush();
  } finally {
    await sink.close();
  }
  if (expectedBytes != null && received != expectedBytes) {
    throw StateError('Release archive is incomplete.');
  }
  onProgress?.call(
    LinuxUpdateProgress(
      LinuxUpdateStage.downloading,
      receivedBytes: received,
      totalBytes: total,
    ),
  );
  onProgress?.call(const LinuxUpdateProgress(LinuxUpdateStage.verifying));
  final digest = (await sha256.bind(target.openRead()).first)
      .toString()
      .toLowerCase();
  if (digest != expectedSha256.toLowerCase()) {
    throw StateError('Downloaded archive SHA-256 verification failed.');
  }
}
