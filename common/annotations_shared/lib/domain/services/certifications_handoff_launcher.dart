import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
  macosNativeApp,
  iosNativeApp,
  browserFallback,
  cancelled,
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
      outcome == CertificationsDispatchOutcome.linuxNativeApp ||
      outcome == CertificationsDispatchOutcome.macosNativeApp ||
      outcome == CertificationsDispatchOutcome.iosNativeApp;
}

typedef StudyUrlLauncher = Future<bool> Function(Uri uri, LaunchMode mode);
typedef LinuxSchemeHandlerProbe = Future<bool> Function();
typedef AndroidNativeStudyLauncher = Future<bool> Function(Uri webUri);
typedef AppleNativeStudyLauncher = Future<bool> Function(Uri webUri);

/// Dispatches prepared Certifications studies across Web, Android, and Linux.
///
/// Only the canonical study destination is sent (never session credentials or
/// note payloads). Native Linux and Android fall back to the existing browser
/// continuation flow when the expected Certifications receiver is unavailable
/// or cannot be verified on the host platform.
class CertificationsHandoffLauncher {
  static const linuxScheme = 'asodya-certifications';
  static const androidPackage = 'com.asodya.certifications';
  static const _androidChannel = MethodChannel(
    'com.asodya.annotations/certifications_handoff',
  );
  static final RegExp _canonicalUuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  final bool _isWeb;
  final TargetPlatform? _platformOverride;
  final StudyUrlLauncher _urlLauncher;
  final LinuxSchemeHandlerProbe _hasLinuxHandler;
  final AndroidNativeStudyLauncher _androidNativeLauncher;
  final AppleNativeStudyLauncher _appleNativeLauncher;

  CertificationsHandoffLauncher({
    bool? isWeb,
    TargetPlatform? platform,
    StudyUrlLauncher? urlLauncher,
    LinuxSchemeHandlerProbe? hasLinuxHandler,
    AndroidNativeStudyLauncher? androidNativeLauncher,
    AppleNativeStudyLauncher? appleNativeLauncher,
  }) : _isWeb = isWeb ?? kIsWeb,
       _platformOverride = platform,
       _urlLauncher =
           urlLauncher ?? ((uri, mode) => launchUrl(uri, mode: mode)),
       _hasLinuxHandler =
           hasLinuxHandler ?? (() => hasLinuxDesktopSchemeHandler(linuxScheme)),
       _androidNativeLauncher =
           androidNativeLauncher ?? _defaultAndroidNativeLaunch,
       _appleNativeLauncher = appleNativeLauncher ?? _defaultAppleNativeLaunch;

  TargetPlatform get _platform => _platformOverride ?? defaultTargetPlatform;

  /// True when [studyId] is an exact canonical UUID without whitespace,
  /// extra path segments, query parameters, or fragments.
  static bool isCanonicalStudyId(String studyId) =>
      _canonicalUuid.hasMatch(studyId);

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
    if (!isCanonicalStudyId(studyId)) {
      throw ArgumentError.value(
        studyId,
        'studyId',
        'A canonical UUID study id is required',
      );
    }
    return Uri.https(
      resolveCertificationsHost(authBase: authBase),
      '/v1/studies/$studyId',
    );
  }

  /// Canonical Linux desktop destination (`asodya-certifications://open/v1/studies/<uuid>`).
  static Uri linuxStudyUri(String studyId) {
    if (!isCanonicalStudyId(studyId)) {
      throw ArgumentError.value(
        studyId,
        'studyId',
        'A canonical UUID study id is required',
      );
    }
    return Uri(scheme: linuxScheme, host: 'open', path: '/v1/studies/$studyId');
  }

  static Future<bool> _defaultAndroidNativeLaunch(Uri webUri) async {
    try {
      final launched = await _androidChannel.invokeMethod<bool>(
        'launchCertificationsStudy',
        {'url': webUri.toString(), 'package': androidPackage},
      );
      return launched == true;
    } on MissingPluginException {
      // Without the Android package-targeted native resolver, target identity
      // cannot be distinguished from a browser on API 24-29.
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> _defaultAppleNativeLaunch(Uri webUri) async {
    try {
      return await _androidChannel.invokeMethod<bool>(
            'launchCertificationsStudy',
            {'url': webUri.toString()},
          ) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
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
    bool Function()? isCurrent,
    String? authBase,
  }) async {
    if (!isCanonicalStudyId(studyId)) {
      throw ArgumentError.value(
        studyId,
        'studyId',
        'A canonical UUID study id is required',
      );
    }
    bool stillCurrent() => isCurrent == null || isCurrent();

    final webUri = webStudyUri(studyId, authBase: authBase);
    final hasNativeSession =
        session != null && installed != null && launchBrowserFallback != null;

    if (!stillCurrent()) {
      return const CertificationsDispatchResult(
        outcome: CertificationsDispatchOutcome.cancelled,
      );
    }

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
        bool nativeOpened;
        try {
          nativeOpened = await _androidNativeLauncher(webUri);
        } on Object {
          nativeOpened = false;
        }
        if (!stillCurrent()) {
          return const CertificationsDispatchResult(
            outcome: CertificationsDispatchOutcome.cancelled,
          );
        }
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

    if ((_platform == TargetPlatform.macOS ||
            _platform == TargetPlatform.iOS) &&
        hasNativeSession) {
      bool opened;
      try {
        opened = await _appleNativeLauncher(webUri);
      } on Object {
        opened = false;
      }
      if (!stillCurrent()) {
        return const CertificationsDispatchResult(
          outcome: CertificationsDispatchOutcome.cancelled,
        );
      }
      if (opened) {
        return CertificationsDispatchResult(
          outcome: _platform == TargetPlatform.macOS
              ? CertificationsDispatchOutcome.macosNativeApp
              : CertificationsDispatchOutcome.iosNativeApp,
          launchUri: webUri,
        );
      }
      await launchBrowserFallback();
      return const CertificationsDispatchResult(
        outcome: CertificationsDispatchOutcome.browserFallback,
      );
    }

    if (_platform == TargetPlatform.linux) {
      final hasHandler = await _hasLinuxHandler();
      if (!stillCurrent()) {
        return const CertificationsDispatchResult(
          outcome: CertificationsDispatchOutcome.cancelled,
        );
      }
      if (hasHandler) {
        final linuxUri = linuxStudyUri(studyId);
        final nativeOpened = await _tryLaunch(
          linuxUri,
          LaunchMode.externalApplication,
        );
        if (!stillCurrent()) {
          return const CertificationsDispatchResult(
            outcome: CertificationsDispatchOutcome.cancelled,
          );
        }
        if (nativeOpened) {
          return CertificationsDispatchResult(
            outcome: CertificationsDispatchOutcome.linuxNativeApp,
            launchUri: linuxUri,
          );
        }
      }
      if (hasNativeSession) {
        if (!stillCurrent()) {
          return const CertificationsDispatchResult(
            outcome: CertificationsDispatchOutcome.cancelled,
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

    if (hasNativeSession) {
      if (!stillCurrent()) {
        return const CertificationsDispatchResult(
          outcome: CertificationsDispatchOutcome.cancelled,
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
}
