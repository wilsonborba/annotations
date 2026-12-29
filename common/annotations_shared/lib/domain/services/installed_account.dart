import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../../core/settings.dart';
import '../../dal/remote/fernet_token.dart';
import 'account_service.dart' show AccountStatus;
import 'legal_consent_service.dart';
import 'native_auth_service.dart';

/// The account of an installed app (annotations#38 scope 2, with #36): the
/// FINAL native handoff. Sign in opens auth_apps in the system browser with
/// the handoff inside the encrypted app context; the app shows the match
/// code; the user presses Finish after the browser login. The state comes
/// from the stored session plus one live gateway check, never a flag; a
/// refused check signs out once.
class InstalledAccount extends ChangeNotifier {
  InstalledAccount({
    required this.auth,
    required this.client,
    required this.platform,
    required this.open,
    required this.aes,
    this.appContextKey = '',
    this.authBase = 'https://auth.asodya.com',
  });

  final NativeAuthService auth;
  final http.Client client;

  /// auth_apps platform name: linux, macos, android, ios or ipados.
  final String platform;

  /// Opens a URL in the system browser.
  final Future<void> Function(Uri uri) open;
  final AesCbcEncrypt aes;
  final String appContextKey;
  final String authBase;

  AccountStatus _status = AccountStatus.checking;
  AccountStatus get status => _status;
  bool get signedIn => _status == AccountStatus.signedIn;
  String _email = '', _userUuidId = '';
  String get email => _email;

  /// The account the notes are bound to: the user UUID that the gateway
  /// sends to every app as `x-uuid` (`uuid_id` in the user info).
  String get userUuidId => _userUuidId;

  /// Canonical shared avatar URL (`/user/avatar/v1/{user_uuid_id}`), or null
  /// when signed out or without a verified account UUID.
  Uri? get avatarUri =>
      Settings.userAvatarUriForGateway(auth.gatewayBaseUrl, _userUuidId);

  /// Moves local data bound to an earlier account id to the user UUID.
  /// Earlier builds bound notes to the integer gateway `id`. Each
  /// callback must be safe to run again: a check calls every callback while
  /// the user info gives both ids.
  final List<Future<void> Function(String from, String to)> ownerRebinds = [];

  /// Verified owner for local reads/edits when the gateway is offline. This
  /// never makes the account signed in or authorizes cloud operations.
  String? get localOwnerId => _session?.verifiedUserUuidId;
  NativeSession? get activeSession => _session;
  bool hasSession(NativeSession session) => _sameSession(_session, session);

  /// The match code while a login waits for Finish, else null.
  String? get matchCode => auth.pendingHandoff?.matchCode;
  bool get hasPendingHandoff => auth.pendingHandoff != null;

  /// Restores any unexpired in-progress native handoff from OS secure storage.
  Future<bool> restorePendingLogin() async {
    final restored = await auth.restorePendingHandoff();
    if (restored != null) {
      notifyListeners();
      return true;
    }
    return false;
  }

  /// What the last login step said, as a stable kind the UI translates
  /// (never the English text of the service), or null.
  LoginNotice? notice;

  /// True while Finish waits for the gateway.
  bool finishing = false;

  NativeSession? _session;
  int _operationGeneration = 0;

  static bool _sameSession(NativeSession? a, NativeSession b) =>
      a != null && a.sessionId == b.sessionId && a.csrfToken == b.csrfToken;

  bool _isCurrent(int generation, NativeSession session, int revision) =>
      generation == _operationGeneration &&
      auth.sessionRevision == revision &&
      _sameSession(_session, session);

  /// The session headers for the user's API calls, or null signed out.
  Map<String, String>? headers({bool mutation = false}) =>
      _session?.authHeaders(isMutation: mutation);

  Future<void> check() async {
    final generation = ++_operationGeneration;
    final revision = auth.sessionRevision;
    NativeSession? session;
    try {
      session = await auth.readSession();
    } on SecureStorageUnavailableException {
      if (generation != _operationGeneration ||
          revision != auth.sessionRevision) {
        return;
      }
      // An unavailable OS keyring cannot establish a session. Resolve to
      // signed out without deleting storage or blocking local writing.
      _session = null;
      return _set(AccountStatus.signedOut);
    }
    if (generation != _operationGeneration ||
        revision != auth.sessionRevision) {
      return;
    }
    _session = session;
    if (session == null) return _set(AccountStatus.signedOut);
    try {
      final res = await client
          .get(
            Uri.parse('${auth.gatewayBaseUrl}/user/info/v1/'),
            headers: session.authHeaders(),
          )
          .timeout(const Duration(seconds: 15));
      if (!_isCurrent(generation, session, revision)) return;
      if (res.statusCode == 200) {
        final data = (jsonDecode(utf8.decode(res.bodyBytes)) as Map)['data'];
        _email = data is Map ? '${data['email'] ?? ''}' : '';
        final userUuidId = data is Map ? '${data['uuid_id'] ?? ''}'.trim() : '';
        final legacyId = data is Map ? '${data['id'] ?? ''}'.trim() : '';
        if (userUuidId.isEmpty ||
            userUuidId.contains('\n') ||
            userUuidId.contains('\r')) {
          final unverified = session.withVerifiedUserUuidId(null);
          final saved = await auth.writeVerifiedSessionIfCurrent(
            expected: session,
            revision: revision,
            verified: unverified,
          );
          if (!_isCurrent(generation, session, revision) || !saved) return;
          _session = unverified;
          return _set(AccountStatus.signedOut);
        }
        if (legacyId.isNotEmpty && legacyId != userUuidId) {
          for (final rebind in ownerRebinds) {
            try {
              await rebind(legacyId, userUuidId);
            } catch (_) {
              // The data stays bound to the earlier id; the next check
              // tries again. Signing in must not fail because of it.
            }
          }
          if (!_isCurrent(generation, session, revision)) return;
        }
        final verified = session.withVerifiedUserUuidId(userUuidId);
        final saved = await auth.writeVerifiedSessionIfCurrent(
          expected: session,
          revision: revision,
          verified: verified,
        );
        if (!_isCurrent(generation, session, revision) || !saved) return;
        _session = verified;
        _userUuidId = userUuidId;
        _set(AccountStatus.signedIn);
        unawaited(
          const AnnotationsLegalConsentService().syncPendingWithGateway(
            client: client,
            gatewayOrigin: auth.gatewayBaseUrl,
            headersFor: ({bool mutation = false}) =>
                verified.authHeaders(isMutation: mutation),
          ),
        );
        return;
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        return expire(expected: session);
      }
      // Another answer: keep the session, show it signed in only after a
      // real check; local writing keeps working.
      if (_isCurrent(generation, session, revision)) {
        _set(AccountStatus.signedOut);
      }
    } catch (_) {
      // Offline: local writing keeps working; sync waits for a check.
      if (_isCurrent(generation, session, revision)) {
        _set(AccountStatus.signedOut);
      }
    }
  }

  /// A refused call: the session is dead. Signed out once, no retry.
  Future<void> expire({required NativeSession expected}) async {
    final current = _session;
    if (!_sameSession(current, expected)) return;
    final generation = ++_operationGeneration;
    final deleted = await auth.deleteSessionIfCurrent(expected);
    if (!deleted || generation != _operationGeneration) return;
    auth.markSessionExpired();
    _session = null;
    _set(AccountStatus.signedOut);
  }

  void _set(AccountStatus status) {
    if (status != AccountStatus.signedIn) _email = _userUuidId = '';
    _status = status;
    notifyListeners();
  }

  /// The auth_apps login address with the handoff in the app context.
  Future<Uri> loginUri(PendingHandoff handoff) async {
    final context = jsonEncode({
      'name': 'Annotations',
      'description': 'Notes, drawing and Instant share by Asodya.',
      'logo_image_url': '',
      'url_app': '',
      'two_fa_auth': false,
      'primary_color': '#0B0C10',
      'secondary_color': '#14161D',
      'tertiary_color': '#8C52FF',
      'quartary_color': null,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'handoff_id': handoff.handoffId,
      'challenge': handoff.challengeBase64Url,
      'platform': platform,
    });
    final token = await fernetEncrypt(appContextKey, context, aes: aes);
    return Uri.parse(
      authBase,
    ).replace(path: '/login', queryParameters: {'app_context': token});
  }

  /// Starts a login: reuses an active pending handoff or starts a new one,
  /// persisting it to OS secure storage before opening the browser.
  Future<void> startLogin({bool forceNew = false}) async {
    if (signedIn) return;
    notice = null;
    final existing = forceNew ? null : await auth.restorePendingHandoff();
    final handoff = existing ?? auth.prepareHandoff();
    await auth.persistCurrentHandoff();
    try {
      final uri = await loginUri(handoff);
      notifyListeners();
      await open(uri);
    } catch (_) {
      // No key in this build or no browser: say so, keep no handoff.
      auth.cancelPendingLogin();
      notice = const LoginNotice(LoginNoticeKind.unavailable);
      notifyListeners();
    }
  }

  /// One Finish check, on the user's click (never polled).
  Future<void> finish() async {
    if (finishing) return;
    finishing = true;
    notifyListeners();
    try {
      final result = await auth.finishLogin();
      notice = LoginNotice.fromResult(result);
      if (result.status == FinishLoginStatus.success) {
        // The new secure session has no verified owner yet. Drop the previous
        // account's local scope before checking the replacement session.
        ++_operationGeneration;
        _session = result.session;
        _userUuidId = _email = '';
        _set(AccountStatus.signedOut);
        await check();
      }
    } catch (_) {
      notice = const LoginNotice(LoginNoticeKind.failed);
    } finally {
      finishing = false;
      notifyListeners();
    }
  }

  void cancel() {
    auth.cancelPendingLogin();
    notice = null;
    notifyListeners();
  }

  /// Ends this device session; local notes stay (F2 point 6).
  Future<void> logOut() async {
    final generation = ++_operationGeneration;
    _session = null;
    _set(AccountStatus.signedOut);
    await auth.signOut();
    if (generation != _operationGeneration) return;
    _session = null;
    _set(AccountStatus.signedOut);
  }
}

/// The auth_apps platform name of this installed app.
String handoffPlatform(TargetPlatform platform, {required bool fullWriter}) =>
    switch (platform) {
      TargetPlatform.macOS => 'macos',
      TargetPlatform.linux => 'linux',
      TargetPlatform.android => 'android',
      TargetPlatform.iOS => fullWriter ? 'ipados' : 'ios',
      _ => 'linux',
    };

/// An HTTP client that sends the installed session with each user call:
/// the session cookie always, the CSRF header on writes. A refused answer
/// (401 or 403) ends the session once.
class SessionClient extends http.BaseClient {
  SessionClient(this.account, this.inner)
    : _pinnedSession = null,
      _isPinned = false;

  SessionClient._pinned(this.account, this.inner, this._pinnedSession)
    : _isPinned = true;

  final InstalledAccount account;
  final http.Client inner;
  final NativeSession? _pinnedSession;
  final bool _isPinned;

  SessionRequestSnapshot captureSnapshot() {
    final session = account.activeSession;
    return SessionRequestSnapshot(
      account: account,
      session: session,
      client: SessionClient._pinned(account, inner, session),
    );
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final write = request.method != 'GET' && request.method != 'HEAD';
    final session = _pinnedSession ?? account.activeSession;
    if (_isPinned &&
        (_pinnedSession == null ||
            !account.hasSession(_pinnedSession) ||
            account.activeSession?.verifiedUserUuidId !=
                _pinnedSession.verifiedUserUuidId)) {
      throw const SessionChangedException();
    }
    request.headers.addAll(session?.authHeaders(isMutation: write) ?? const {});
    final response = await inner.send(request);
    if (response.statusCode == 401 || response.statusCode == 403) {
      if (session != null) await account.expire(expected: session);
    }
    return response;
  }
}

/// A request client and identity fence captured before a multi-request
/// operation. It prevents a retry from silently using a replacement account.
final class SessionRequestSnapshot {
  const SessionRequestSnapshot({
    required this.account,
    required this.session,
    required this.client,
  });

  final InstalledAccount account;
  final NativeSession? session;
  final SessionClient client;

  bool get isCurrent =>
      session != null &&
      account.hasSession(session!) &&
      account.activeSession?.verifiedUserUuidId == session!.verifiedUserUuidId;
}

class SessionChangedException implements Exception {
  const SessionChangedException();
  @override
  String toString() => 'The installed account changed during the request.';
}

/// The kinds of login messages the installed sign-in shows (FINAL record
/// statuses plus "cannot start" and an unknown failure).
enum LoginNoticeKind {
  unavailable,
  success,
  notFinished,
  expired,
  used,
  cancelled,
  refused,
  invalid,
  disabled,
  failed,
}

/// One login message: its kind and, for a success, the login place.
final class LoginNotice {
  const LoginNotice(this.kind, {this.city, this.country});

  factory LoginNotice.fromResult(FinishLoginResult result) => LoginNotice(
    switch (result.status) {
      FinishLoginStatus.success => LoginNoticeKind.success,
      FinishLoginStatus.notFinished => LoginNoticeKind.notFinished,
      FinishLoginStatus.expired => LoginNoticeKind.expired,
      FinishLoginStatus.used => LoginNoticeKind.used,
      FinishLoginStatus.cancelled => LoginNoticeKind.cancelled,
      FinishLoginStatus.refused => LoginNoticeKind.refused,
      FinishLoginStatus.invalid => LoginNoticeKind.invalid,
      FinishLoginStatus.disabled => LoginNoticeKind.disabled,
    },
    city: result.city?.trim().isEmpty ?? true ? null : result.city!.trim(),
    country: result.country?.trim().isEmpty ?? true
        ? null
        : result.country!.trim(),
  );

  final LoginNoticeKind kind;
  final String? city, country;
}
