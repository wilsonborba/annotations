import 'package:flutter/foundation.dart';

import '../../dal/remote/api_adapter.dart';
import '../../dal/remote/reports_http_client.dart';
import 'installed_account.dart';
import 'instant_visit_context.dart';

/// Instant stays public; a valid existing session may identify its creator.
/// Browser cookies and CSRF use the established Reports transport; installed
/// accounts use their existing secure session without storing another token.
class InstantSessionApi extends ApiAdapter {
  InstantSessionApi(ApiAdapter source, this.installed)
    : _source = source,
      super(
        base: source.base,
        client: kIsWeb ? createReportsHttpClient() : source.client,
      );
  final ApiAdapter _source;
  final InstalledAccount? installed;
  @override
  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    List<int>? bodyBytes,
    Map<String, String>? query,
    Map<String, String>? headers,
    bool compress = false,
  }) async {
    final mutation = !const ['GET', 'HEAD', 'OPTIONS'].contains(method);
    final auth = kIsWeb
        ? browserReportsHeaders(mutation: mutation)
        : installed?.activeSession?.authHeaders(isMutation: mutation) ??
              <String, String>{};
    if (!kIsWeb) {
      final result = await _source.request(
        path,
        method: method,
        body: body,
        bodyBytes: bodyBytes,
        query: query,
        headers: {...auth, ...?headers},
        compress: compress,
      );
      _loaded(path, method, result);
      return result;
    }
    final result = await super.request(
      path,
      method: method,
      body: body,
      bodyBytes: bodyBytes,
      query: query,
      headers: {...auth, ...?headers},
      compress: compress,
    );
    _loaded(path, method, result);
    return result;
  }

  void _loaded(String path, String method, Map<String, dynamic> data) {
    final parts = path.split('/').where((p) => p.isNotEmpty).toList();
    if (method == 'GET' && parts.length == 2 && parts[0] == 'instant') {
      instantVisitContext.loaded(
        parts[1],
        data['visitor_reference'] is String
            ? data['visitor_reference'] as String
            : null,
      );
    }
  }

  void dispose() {
    if (kIsWeb) client.close();
  }
}
