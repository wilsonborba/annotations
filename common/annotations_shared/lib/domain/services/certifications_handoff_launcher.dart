import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/settings.dart';
import 'installed_account.dart';
import 'linux_scheme_probe.dart';
import 'native_auth_service.dart';

/// How a prepared study was handed off to Certifications.
enum CertificationsDispatchOutcome {
  web,
  androidNativeApp,
  linuxNativeApp,
  browserFallback,
}

/// Result of launching a prepared Certifications study.
final class CertificationsDispatchResult {
  final CertificationsDispatchOutcome outcome;
  final Uri? launchUri;

  const CertificationsDispatchResult({required this.outcome, this.launchUri});

  /// True when Annotations launched the installed native Certifications app
  /// directly (without browser continuation), so return checks should still arm.
  bool get launchedNativeApp =>
      outcome == CertificationsDispatchOutcome.androidNativeApp ||
      outcome == CertificationsDispatchOutcome.linuxNativeApp;
}

typedef StudyUrlLauncher = Future<bool> Function(Uri uri, LaunchMode mode);
typedef LinuxSchemeHandlerProbe = Future<bool> Function();

/// Dispatches prepared Certifications studies across Web, Android, and Linux.
///
/// Only the canonical study destination is sent (never session credentials or
/// note payloads). Native Linux and Android fall back to the existing browser
/// continuation flow when no installed Certifications receiver is available.
class CertificationsHandoffLauncher {
  static const linuxScheme = 'asodya-certifications';

  final bool _isWeb;
  final TargetPlatform? _platformOverride;
  final StudyUrlLauncher _urlLauncher;
  final LinuxSchemeHandlerProbe _hasLinuxHandler;

  CertificationsHandoffLauncher({
    bool? isWeb,
    TargetPlatform? platform,
    StudyUrlLauncher? urlLauncher,
    LinuxSchemeHandlerProbe? hasLinuxHandler,
  }) : _isWeb = isWeb ?? kIsWeb,
       _platformOverride = platform,
       _urlLauncher =
           urlLauncher ?? ((uri, mode) => launchUrl(uri, mode: mode)),
       _hasLinuxHandler =
           hasLinuxHandler ?? (() => hasLinuxDesktopSchemeHandler(linuxScheme));

  TargetPlatform get _platform => _platformOverride ?? defaultTargetPlatform;

  /// Resolves the Certifications web host from [authBase] (or active settings).
  static String resolveCertificationsHost({String? authBase}) {
    final authHost =
        Uri.tryParse(authBase ?? Settings.current.authBase)?.host ?? '';
    if (authHost.startsWith('auth.')) {
      return 'certifications.${authHost.substring(5)}';
    }
    return 'certifications.asodya.com';
  }

  /// Canonical HTTPS study destination (`https://<host>/v1/studies/<uuid>`).
  static Uri webStudyUri(String studyId, {String? authBase}) {
    final trimmed = studyId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(studyId, 'studyId', 'Study id is required');
    }
    return Uri.https(
      resolveCertificationsHost(authBase: authBase),
      '/v1/studies/$trimmed',
    );
  }

  /// Canonical Linux desktop destination (`asodya-certifications://open/v1/studies/<uuid>`).
  static Uri linuxStudyUri(String studyId) {
    final trimmed = studyId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(studyId, 'studyId', 'Study id is required');
    }
    return Uri(scheme: linuxScheme, host: 'open', path: '/v1/studies/$trimmed');
  }

  Future<bool> _tryLaunch(Uri uri, LaunchMode mode) async {
    try {
      return await _urlLauncher(uri, mode);
    } on Object {
      return false;
    }
  }

  /// Launches a browser continuation URI returned by the gateway exchange.
  Future<bool> openBrowserContinuation(Uri launchUri) =>
      _urlLauncher(launchUri, LaunchMode.externalApplication);

  /// Opens [studyId] on the most capable supported Certifications target.
  Future<CertificationsDispatchResult> openStudy({
    required String studyId,
    NativeSession? session,
    InstalledAccount? installed,
    Future<void> Function()? launchBrowserFallback,
    String? authBase,
  }) async {
    final id = studyId.trim();
    if (id.isEmpty) {
      throw ArgumentError.value(studyId, 'studyId', 'Study id is required');
    }
    final webUri = webStudyUri(id, authBase: authBase);
    final hasNativeSession =
        session != null && installed != null && launchBrowserFallback != null;

    if (_isWeb) {
      final opened = await _urlLauncher(webUri, LaunchMode.externalApplication);
      if (!opened) {
        throw StateError('Certifications study launch was not accepted');
      }
      return CertificationsDispatchResult(
        outcome: CertificationsDispatchOutcome.web,
        launchUri: webUri,
      );
    }

    if (_platform == TargetPlatform.android) {
      if (hasNativeSession) {
        final nativeOpened = await _tryLaunch(
          webUri,
          LaunchMode.externalNonBrowserApplication,
        );
        if (nativeOpened) {
          return CertificationsDispatchResult(
            outcome: CertificationsDispatchOutcome.androidNativeApp,
            launchUri: webUri,
          );
        }
        await launchBrowserFallback();
        return const CertificationsDispatchResult(
          outcome: CertificationsDispatchOutcome.browserFallback,
        );
      }
      final opened = await _urlLauncher(webUri, LaunchMode.externalApplication);
      if (!opened) {
        throw StateError('Certifications study launch was not accepted');
      }
      return CertificationsDispatchResult(
        outcome: CertificationsDispatchOutcome.web,
        launchUri: webUri,
      );
    }

    if (_platform == TargetPlatform.linux) {
      final hasHandler = await _hasLinuxHandler();
      if (hasHandler) {
        final linuxUri = linuxStudyUri(id);
        final nativeOpened = await _tryLaunch(
          linuxUri,
          LaunchMode.externalApplication,
        );
        if (nativeOpened) {
          return CertificationsDispatchResult(
            outcome: CertificationsDispatchOutcome.linuxNativeApp,
            launchUri: linuxUri,
          );
        }
      }
      if (hasNativeSession) {
        await launchBrowserFallback();
        return const CertificationsDispatchResult(
          outcome: CertificationsDispatchOutcome.browserFallback,
        );
      }
      final opened = await _urlLauncher(webUri, LaunchMode.externalApplication);
      if (!opened) {
        throw StateError('Certifications study launch was not accepted');
      }
      return CertificationsDispatchResult(
        outcome: CertificationsDispatchOutcome.web,
        launchUri: webUri,
      );
    }

    if (hasNativeSession) {
      await launchBrowserFallback();
      return const CertificationsDispatchResult(
        outcome: CertificationsDispatchOutcome.browserFallback,
      );
    }
    final opened = await _urlLauncher(webUri, LaunchMode.externalApplication);
    if (!opened) {
      throw StateError('Certifications study launch was not accepted');
    }
    return CertificationsDispatchResult(
      outcome: CertificationsDispatchOutcome.web,
      launchUri: webUri,
    );
  }
}
