import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Canonical legal document identifiers shared with `domain_api`
/// (`/apps/domain/v1/legal/status` and `/apps/domain/v1/legal/accept`).
abstract final class LegalDocumentType {
  static const termsOfService = 'terms_of_service';
  static const privacyPolicy = 'privacy_policy';
  static const requiredDocuments = <String>[termsOfService, privacyPolicy];
}

/// On-device legal consent record persisted during native onboarding.
final class LocalLegalConsent {
  const LocalLegalConsent({
    required this.anonAcknowledged,
    required this.termsOfService,
    required this.privacyPolicy,
    required this.synced,
    this.acceptedAt,
  });

  final bool anonAcknowledged;
  final bool termsOfService;
  final bool privacyPolicy;
  final bool synced;
  final DateTime? acceptedAt;

  bool get isComplete => termsOfService && privacyPolicy;
  bool get needsRemoteSync => isComplete && !synced;

  LocalLegalConsent copyWith({
    bool? anonAcknowledged,
    bool? termsOfService,
    bool? privacyPolicy,
    bool? synced,
    DateTime? acceptedAt,
  }) => LocalLegalConsent(
    anonAcknowledged: anonAcknowledged ?? this.anonAcknowledged,
    termsOfService: termsOfService ?? this.termsOfService,
    privacyPolicy: privacyPolicy ?? this.privacyPolicy,
    synced: synced ?? this.synced,
    acceptedAt: acceptedAt ?? this.acceptedAt,
  );

  factory LocalLegalConsent.fromJson(Map<String, dynamic> json) {
    final terms = json['terms_of_service'] == true;
    final privacy = json['privacy_policy'] == true;
    final rawAt = json['accepted_at'];
    return LocalLegalConsent(
      anonAcknowledged: json['anon_acknowledged'] == true || (terms && privacy),
      termsOfService: terms,
      privacyPolicy: privacy,
      synced: json['synced'] == true,
      acceptedAt: rawAt is String ? DateTime.tryParse(rawAt.trim()) : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'anon_acknowledged': anonAcknowledged,
    'terms_of_service': termsOfService,
    'privacy_policy': privacyPolicy,
    'synced': synced,
    if (acceptedAt != null) 'accepted_at': acceptedAt!.toUtc().toIso8601String(),
  };
}

/// Manages local native onboarding legal consent persistence and post-sign-in
/// synchronization with `domain_api` (`ASB.2`).
class AnnotationsLegalConsentService {
  const AnnotationsLegalConsentService();

  static const storageNamespace = 'domain.legal';
  static const anonAcknowledgedKey = '$storageNamespace::anon_acknowledged';
  static const consentRecordKey = '$storageNamespace::consent_record';

  /// Reads the stored local legal consent record, or `null` when absent.
  Future<LocalLegalConsent?> readLocal() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawRecord = prefs.getString(consentRecordKey);
      final anonFlag = prefs.getString(anonAcknowledgedKey) == 'true';
      if (rawRecord != null && rawRecord.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawRecord);
          if (decoded is Map) {
            final parsed = LocalLegalConsent.fromJson(
              Map<String, dynamic>.from(decoded),
            );
            return parsed.copyWith(
              anonAcknowledged: parsed.anonAcknowledged || anonFlag,
            );
          }
        } on FormatException {
          // Fall through to legacy flag if local JSON was corrupted.
        }
      }
      if (anonFlag) {
        return const LocalLegalConsent(
          anonAcknowledged: true,
          termsOfService: false,
          privacyPolicy: false,
          synced: false,
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// True when both Terms of Service and Privacy Policy were accepted locally.
  Future<bool> hasAcceptedLocally() async {
    final record = await readLocal();
    return record?.isComplete ?? false;
  }

  /// Persists explicit native onboarding acceptance of Terms and Privacy.
  Future<LocalLegalConsent> recordLocalAcceptance({DateTime? now}) async {
    final record = LocalLegalConsent(
      anonAcknowledged: true,
      termsOfService: true,
      privacyPolicy: true,
      synced: false,
      acceptedAt: (now ?? DateTime.now()).toUtc(),
    );
    await _writeLocal(record);
    return record;
  }

  Future<void> _writeLocal(LocalLegalConsent record) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        anonAcknowledgedKey,
        record.anonAcknowledged ? 'true' : 'false',
      );
      await prefs.setString(consentRecordKey, jsonEncode(record.toJson()));
    } catch (_) {}
  }

  /// Synchronizes unsynced local pre-login consent with `domain_api` once the
  /// user signs in. Returns `true` when both documents are accepted remotely.
  /// Makes zero network requests when no unsynced local acceptance exists.
  Future<bool> syncPendingWithGateway({
    required http.Client client,
    required String gatewayOrigin,
    required Map<String, String>? Function({bool mutation}) headersFor,
  }) async {
    final local = await readLocal();
    if (local == null || !local.needsRemoteSync) {
      return local?.synced ?? false;
    }
    final readHeaders = headersFor(mutation: false);
    final writeHeaders = headersFor(mutation: true);
    if (readHeaders == null || writeHeaders == null) return false;

    final origin = gatewayOrigin.trim().replaceFirst(RegExp(r'/+$'), '');
    if (origin.isEmpty) return false;

    try {
      final statusRes = await client
          .get(
            Uri.parse('$origin/apps/domain/v1/legal/status'),
            headers: {'Accept': 'application/json', ...readHeaders},
          )
          .timeout(const Duration(seconds: 15));
      if (statusRes.statusCode < 200 || statusRes.statusCode >= 300) {
        return false;
      }
      final statusBody = _decodeMap(statusRes.body);
      final data = statusBody['data'] is Map
          ? Map<String, dynamic>.from(statusBody['data'] as Map)
          : statusBody;

      var allAccepted = true;
      for (final docType in LegalDocumentType.requiredDocuments) {
        final entry = data[docType];
        final alreadyAccepted = entry is Map && entry['accepted'] == true;
        if (alreadyAccepted) continue;
        final acceptRes = await client
            .post(
              Uri.parse('$origin/apps/domain/v1/legal/accept'),
              headers: {
                'Accept': 'application/json',
                'Content-Type': 'application/json',
                ...writeHeaders,
              },
              body: jsonEncode({'document_type': docType}),
            )
            .timeout(const Duration(seconds: 15));
        if (acceptRes.statusCode < 200 || acceptRes.statusCode >= 300) {
          allAccepted = false;
        }
      }
      if (allAccepted) {
        await _writeLocal(local.copyWith(synced: true));
      }
      return allAccepted;
    } catch (_) {
      return false;
    }
  }

  static Map<String, dynamic> _decodeMap(String raw) {
    if (raw.trim().isEmpty) return const <String, dynamic>{};
    try {
      final parsed = jsonDecode(raw);
      return parsed is Map
          ? Map<String, dynamic>.from(parsed)
          : const <String, dynamic>{};
    } catch (_) {
      return const <String, dynamic>{};
    }
  }
}
