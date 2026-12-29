import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../core/log_redactor.dart' as redactor;
import '../../dal/local/reports_private_cache.dart';

class SecureStorageUnavailableException implements Exception {
  final String message;
  const SecureStorageUnavailableException([
    this.message = 'OS secure storage is unavailable; sign in again.',
  ]);
  @override
  String toString() => message;
}

final class NativeSession {
  final String sessionId;
  final String csrfToken;
  final String? locationMessage;

  /// Last gateway-verified owner id, stored only alongside this exact secure
  /// session for local ownership scoping while offline.
  final String? verifiedUserUuidId;

  const NativeSession({
    required this.sessionId,
    required this.csrfToken,
    this.locationMessage,
    this.verifiedUserUuidId,
  });

  NativeSession withVerifiedUserUuidId(String? userUuidId) => NativeSession(
    sessionId: sessionId,
    csrfToken: csrfToken,
    locationMessage: locationMessage,
    verifiedUserUuidId: userUuidId,
  );

  Map<String, String> authHeaders({bool isMutation = false}) => {
    'cookie': 'sid=$sessionId; csrf=$csrfToken',
    if (isMutation) 'x-csrf-token': csrfToken,
  };
}

/// OS secure storage abstraction (Keychain, Android Keystore, libsecret).
/// Never falls back to plain preferences.
abstract interface class SecureSessionStorage {
  Future<void> writeSession(NativeSession session);
  Future<NativeSession?> readSession();
  Future<void> deleteSession();
}

/// Optional secure storage extension for in-progress native login handoffs so
/// browser handoffs survive OS background eviction and process restarts.
abstract interface class PendingHandoffStorage {
  Future<void> writePendingHandoff(String payload);
  Future<String?> readPendingHandoff();
  Future<void> deletePendingHandoff();
}

final class OsSecureSessionStorage
    implements SecureSessionStorage, PendingHandoffStorage {
  static const _channel = MethodChannel(
    'com.asodya.annotations/secure_storage',
  );

  @override
  Future<void> writeSession(NativeSession session) async {
    try {
      await _channel.invokeMethod('write', {
        'session_id': session.sessionId,
        'csrf_token': session.csrfToken,
        if (session.verifiedUserUuidId != null)
          'verified_user_uuid_id': session.verifiedUserUuidId,
      });
    } on MissingPluginException {
      throw const SecureStorageUnavailableException();
    } on PlatformException {
      throw const SecureStorageUnavailableException();
    }
  }

  @override
  Future<NativeSession?> readSession() async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('read');
      if (raw == null) return null;
      final sid = raw['session_id'] as String?;
      final csrf = raw['csrf_token'] as String?;
      if (sid == null || sid.isEmpty || csrf == null || csrf.isEmpty) {
        return null;
      }
      return NativeSession(
        sessionId: sid,
        csrfToken: csrf,
        verifiedUserUuidId:
            (raw['verified_user_uuid_id'] as String?)?.trim().isNotEmpty == true
            ? (raw['verified_user_uuid_id'] as String).trim()
            : null,
      );
    } on MissingPluginException {
      throw const SecureStorageUnavailableException();
    } on PlatformException {
      throw const SecureStorageUnavailableException();
    }
  }

  @override
  Future<void> deleteSession() async {
    try {
      await _channel.invokeMethod('delete');
    } on MissingPluginException {
      throw const SecureStorageUnavailableException();
    } on PlatformException {
      throw const SecureStorageUnavailableException();
    }
  }

  @override
  Future<void> writePendingHandoff(String payload) async {
    try {
      await _channel.invokeMethod('writePending', {'payload': payload});
    } on MissingPluginException {
      // Best effort on older embedders.
    } on PlatformException {
      // Best effort when OS keystore is temporarily unavailable.
    }
  }

  @override
  Future<String?> readPendingHandoff() async {
    try {
      final raw = await _channel.invokeMethod<String>('readPending');
      return (raw != null && raw.isNotEmpty) ? raw : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> deletePendingHandoff() async {
    try {
      await _channel.invokeMethod('deletePending');
    } on MissingPluginException {
      // Best effort.
    } on PlatformException {
      // Best effort.
    }
  }
}

final class InMemorySecureSessionStorage
    implements SecureSessionStorage, PendingHandoffStorage {
  NativeSession? _session;
  String? _pending;

  @override
  Future<void> writeSession(NativeSession session) async {
    _session = session;
  }

  @override
  Future<NativeSession?> readSession() async => _session;

  @override
  Future<void> deleteSession() async {
    _session = null;
  }

  @override
  Future<void> writePendingHandoff(String payload) async {
    _pending = payload;
  }

  @override
  Future<String?> readPendingHandoff() async => _pending;

  @override
  Future<void> deletePendingHandoff() async {
    _pending = null;
  }
}

final class PendingHandoff {
  final String handoffId;
  final Uint8List secretBytes;
  final String secretBase64Url;
  final String challengeBase64Url;
  final String matchCode;
  final DateTime startedAt;

  const PendingHandoff({
    required this.handoffId,
    required this.secretBytes,
    required this.secretBase64Url,
    required this.challengeBase64Url,
    required this.matchCode,
    required this.startedAt,
  });
}

enum FinishLoginStatus {
  success,
  notFinished,
  expired,
  used,
  cancelled,
  refused,
  invalid,
  disabled,
}

final class FinishLoginResult {
  final FinishLoginStatus status;
  final String message;
  final NativeSession? session;

  /// The login place of a success, for a localized message (annotations#38).
  final String? city, country;

  const FinishLoginResult({
    required this.status,
    required this.message,
    this.session,
    this.city,
    this.country,
  });
}

/// Installed-app FINAL v2 native handoff login and secure session manager (annotations#36).
class NativeAuthService {
  final http.Client client;
  final SecureSessionStorage storage;
  final String gatewayBaseUrl;

  PendingHandoff? pendingHandoff;
  bool sessionPaused = false;
  bool pendingServerRevocation = false;

  // Serializes secure-store operations and distinguishes session replacement
  // from metadata updates. A late owner verification may only update the
  // exact session generation it read.
  int _sessionRevision = 0;
  int _loginGeneration = 0;
  Future<void> _storageTail = Future<void>.value();

  int get sessionRevision => _sessionRevision;

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _storageTail = _storageTail.then((_) async {
      try {
        result.complete(await operation());
      } catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  Future<NativeSession?> readSession() => _serialized(storage.readSession);

  Future<void> writeSession(NativeSession session) {
    _sessionRevision++;
    return _serialized(() => storage.writeSession(session));
  }

  Future<bool> writeVerifiedSessionIfCurrent({
    required NativeSession expected,
    required int revision,
    required NativeSession verified,
  }) => _serialized(() async {
    if (_sessionRevision != revision) return false;
    final stored = await storage.readSession();
    if (_sessionRevision != revision || !_sameSession(stored, expected)) {
      return false;
    }
    await storage.writeSession(verified);
    return _sessionRevision == revision;
  });

  Future<bool> deleteSessionIfCurrent(NativeSession expected) {
    _sessionRevision++;
    final revision = _sessionRevision;
    return _serialized(() async {
      final stored = await storage.readSession();
      if (_sessionRevision != revision || !_sameSession(stored, expected)) {
        return false;
      }
      await storage.deleteSession();
      return _sessionRevision == revision;
    });
  }

  static bool _sameSession(NativeSession? a, NativeSession b) =>
      a != null && a.sessionId == b.sessionId && a.csrfToken == b.csrfToken;

  bool get canWriteLocal => true;

  NativeAuthService({
    http.Client? client,
    required this.storage,
    this.gatewayBaseUrl = 'https://api.asodya.com',
  }) : client = client ?? http.Client();

  static String _base64UrlNoPad(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static Uint8List _decodeBase64Url(String input) {
    final padLen = (4 - input.length % 4) % 4;
    return base64Url.decode(input + ('=' * padLen));
  }

  /// First 4 uppercase RFC 4648 base32 characters of the 32 decoded challenge bytes.
  static String matchCodeFromChallenge(String challengeBase64Url) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    final bytes = _decodeBase64Url(challengeBase64Url);
    if (bytes.length < 3) return '';
    // 4 base32 chars consume 20 bits (2.5 bytes).
    final bits = (bytes[0] << 16) | (bytes[1] << 8) | bytes[2];
    return String.fromCharCodes([
      alphabet.codeUnitAt((bits >> 19) & 0x1F),
      alphabet.codeUnitAt((bits >> 14) & 0x1F),
      alphabet.codeUnitAt((bits >> 9) & 0x1F),
      alphabet.codeUnitAt((bits >> 4) & 0x1F),
    ]);
  }

  /// Prepares handoff id (32B), secret (32B), raw SHA-256 challenge, and match code.
  PendingHandoff prepareHandoff({
    Uint8List? secretOverride,
    Uint8List? handoffIdOverride,
    DateTime? now,
  }) {
    final rng = Random.secure();
    final idBytes =
        handoffIdOverride ??
        Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));
    final secBytes =
        secretOverride ??
        Uint8List.fromList(List<int>.generate(32, (_) => rng.nextInt(256)));

    final challengeBytes = sha256.convert(secBytes).bytes;
    final challenge = _base64UrlNoPad(challengeBytes);
    final handoff = PendingHandoff(
      handoffId: _base64UrlNoPad(idBytes),
      secretBytes: secBytes,
      secretBase64Url: _base64UrlNoPad(secBytes),
      challengeBase64Url: challenge,
      matchCode: matchCodeFromChallenge(challenge),
      startedAt: now ?? DateTime.now().toUtc(),
    );
    _loginGeneration++;
    pendingHandoff = handoff;
    unawaited(_persistPendingHandoff(handoff));
    return handoff;
  }

  Future<void> persistCurrentHandoff() async {
    final current = pendingHandoff;
    if (current != null) {
      await _persistPendingHandoff(current);
    }
  }

  Future<void> _persistPendingHandoff(PendingHandoff handoff) async {
    final store = storage;
    if (store is! PendingHandoffStorage) return;
    final pendingStore = store as PendingHandoffStorage;
    final payload = jsonEncode({
      'handoff_id': handoff.handoffId,
      'secret': handoff.secretBase64Url,
      'challenge': handoff.challengeBase64Url,
      'match_code': handoff.matchCode,
      'started_at': handoff.startedAt.toUtc().toIso8601String(),
    });
    await _serialized(() => pendingStore.writePendingHandoff(payload));
  }

  Future<void> _clearPersistedPendingHandoff() async {
    final store = storage;
    if (store is! PendingHandoffStorage) return;
    final pendingStore = store as PendingHandoffStorage;
    await _serialized(() => pendingStore.deletePendingHandoff());
  }

  /// Restores an in-progress native handoff from OS secure storage if it is
  /// still within the 30-minute validity window.
  Future<PendingHandoff?> restorePendingHandoff({DateTime? now}) async {
    final current = pendingHandoff;
    final nowUtc = (now ?? DateTime.now()).toUtc();
    if (current != null) {
      if (nowUtc.difference(current.startedAt) < const Duration(minutes: 30)) {
        return current;
      }
      cancelPendingLogin();
      return null;
    }
    final store = storage;
    if (store is! PendingHandoffStorage) return null;
    final pendingStore = store as PendingHandoffStorage;
    try {
      final raw = await _serialized(pendingStore.readPendingHandoff);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final id = map['handoff_id'] as String?;
      final secret = map['secret'] as String?;
      final challenge = map['challenge'] as String?;
      final matchCode = map['match_code'] as String?;
      final started = DateTime.tryParse('${map['started_at'] ?? ''}')?.toUtc();
      if (id == null ||
          id.isEmpty ||
          secret == null ||
          secret.isEmpty ||
          challenge == null ||
          challenge.isEmpty ||
          matchCode == null ||
          matchCode.isEmpty ||
          started == null) {
        await _clearPersistedPendingHandoff();
        return null;
      }
      if (nowUtc.difference(started) >= const Duration(minutes: 30)) {
        await _clearPersistedPendingHandoff();
        return null;
      }
      final restored = PendingHandoff(
        handoffId: id,
        secretBytes: _decodeBase64Url(secret),
        secretBase64Url: secret,
        challengeBase64Url: challenge,
        matchCode: matchCode,
        startedAt: started,
      );
      pendingHandoff = restored;
      return restored;
    } catch (_) {
      return null;
    }
  }

  void cancelPendingLogin() {
    _loginGeneration++;
    pendingHandoff = null;
    unawaited(_clearPersistedPendingHandoff());
  }

  static String formatLoggedInMessage({String? city, String? country}) {
    final c = city?.trim() ?? '';
    final co = country?.trim() ?? '';
    if (c.isNotEmpty && co.isNotEmpty) return 'Logged in from $c, $co';
    if (co.isNotEmpty) return 'Logged in from $co';
    return 'Logged in';
  }

  /// One-shot Finish check (called on user Finish click or app resume; never polled).
  Future<FinishLoginResult> finishLogin({DateTime? now}) async {
    final handoff = pendingHandoff ?? await restorePendingHandoff(now: now);
    final generation = _loginGeneration;
    if (handoff == null) {
      return const FinishLoginResult(
        status: FinishLoginStatus.used,
        message: 'Start again.',
      );
    }
    final current = now ?? DateTime.now().toUtc();
    if (current.difference(handoff.startedAt) >= const Duration(minutes: 30)) {
      pendingHandoff = null;
      await _clearPersistedPendingHandoff();
      return const FinishLoginResult(
        status: FinishLoginStatus.expired,
        message: 'This login expired. Start again.',
      );
    }

    final resp = await client.post(
      Uri.parse('$gatewayBaseUrl/apps/api/v1/exchange'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({
        'app_id': 'annotations',
        'handoff_id': handoff.handoffId,
        'secret': handoff.secretBase64Url,
      }),
    );

    Map<String, dynamic> json;
    try {
      json = jsonDecode(resp.body) as Map<String, dynamic>;
    } catch (_) {
      return const FinishLoginResult(
        status: FinishLoginStatus.notFinished,
        message:
            'The login is not finished. Finish it in the browser, then click Finish.',
      );
    }

    final dataMap = json['data'] is Map
        ? Map<String, dynamic>.from(json['data'] as Map)
        : const <String, dynamic>{};
    final gatewayCode = '${dataMap['code'] ?? ''}'.toUpperCase();

    if (resp.statusCode >= 400 ||
        gatewayCode.isNotEmpty && !dataMap.containsKey('session_id')) {
      switch (gatewayCode) {
        case 'HANDOFF_NOT_FINISHED':
          // Keep pendingHandoff so the user can finish in the browser and click Finish again.
          return const FinishLoginResult(
            status: FinishLoginStatus.notFinished,
            message:
                'The login is not finished. Finish it in the browser, then click Finish.',
          );
        case 'HANDOFF_EXPIRED':
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.expired,
            message: 'This login expired. Start again.',
          );
        case 'HANDOFF_USED':
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.used,
            message: 'Start again.',
          );
        case 'HANDOFF_CANCELLED':
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.cancelled,
            message: 'Login cancelled. Start again.',
          );
        case 'LOGIN_REFUSED_NETWORK':
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.refused,
            message: 'Login refused. The login came from a different location.',
          );
        case 'INVALID_HANDOFF':
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.invalid,
            message: 'Invalid installed-app login fields.',
          );
        case 'NATIVE_HANDOFF_DISABLED':
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.disabled,
            message: 'Installed-app login is disabled.',
          );
        default:
          if (resp.statusCode >= 500) {
            return const FinishLoginResult(
              status: FinishLoginStatus.notFinished,
              message: 'Unable to finish login.',
            );
          }
          pendingHandoff = null;
          await _clearPersistedPendingHandoff();
          return const FinishLoginResult(
            status: FinishLoginStatus.used,
            message: 'Start again.',
          );
      }
    }

    final location = dataMap['location'] is Map
        ? Map<String, dynamic>.from(dataMap['location'] as Map)
        : dataMap;
    final locMsg = formatLoggedInMessage(
      city: location['city'] as String?,
      country: location['country'] as String?,
    );
    final session = NativeSession(
      sessionId: '${dataMap['session_id'] ?? json['session_id'] ?? ''}',
      csrfToken: '${dataMap['csrf_token'] ?? json['csrf_token'] ?? ''}',
      locationMessage: locMsg,
    );
    if (_loginGeneration != generation || !identical(pendingHandoff, handoff)) {
      return const FinishLoginResult(
        status: FinishLoginStatus.cancelled,
        message: 'Login was cancelled.',
      );
    }
    _loginGeneration++;
    await writeSession(session);
    await _clearPersistedPendingHandoff();
    sessionPaused = false;
    pendingServerRevocation = false;
    pendingHandoff = null;
    return FinishLoginResult(
      status: FinishLoginStatus.success,
      message: locMsg,
      session: session,
      city: location['city'] as String?,
      country: location['country'] as String?,
    );
  }

  /// Signs out only this device session, keeping local notes untouched.
  /// Works immediately when offline with `pendingServerRevocation = true`.
  Future<void> signOut() async {
    _loginGeneration++;
    _sessionRevision++;
    pendingHandoff = null;
    await _clearPersistedPendingHandoff();
    final revision = _sessionRevision;
    final existing = await _serialized(storage.readSession);
    await _serialized(() async {
      if (_sessionRevision == revision) await storage.deleteSession();
    });
    await PreferencesReportsPrivateCache().clear();
    sessionPaused = false;
    if (existing == null) return;
    try {
      await client.post(
        Uri.parse('$gatewayBaseUrl/user/sync/v1/log-out'),
        headers: existing.authHeaders(isMutation: true),
      );
      if (_sessionRevision == revision) pendingServerRevocation = false;
    } catch (_) {
      if (_sessionRevision == revision) pendingServerRevocation = true;
    }
  }

  void markSessionExpired() {
    sessionPaused = true;
  }

  /// Strips secrets, session IDs, CSRF tokens, cookies, and full handoff IDs from logs.
  static String sanitizeForLog(String raw) => redactor.sanitizeForLog(raw);
}
