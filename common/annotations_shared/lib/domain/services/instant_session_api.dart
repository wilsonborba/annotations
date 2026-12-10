import 'package:flutter/foundation.dart';

import '../../dal/remote/api_adapter.dart';
import '../../dal/remote/reports_http_client.dart';
import 'installed_account.dart';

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
    Map<String, String>? query,
    Map<String, String>? headers,
    bool compress = false,
  }) {
    final mutation = !const ['GET', 'HEAD', 'OPTIONS'].contains(method);
    final auth = kIsWeb
        ? browserReportsHeaders(mutation: mutation)
        : installed?.activeSession?.authHeaders(isMutation: mutation) ??
              <String, String>{};
    if (!kIsWeb) {
      return _source.request(
        path,
        method: method,
        body: body,
        query: query,
        headers: {...auth, ...?headers},
        compress: compress,
      );
    }
    return super.request(
      path,
      method: method,
      body: body,
      query: query,
      headers: {...auth, ...?headers},
      compress: compress,
    );
  }

  void dispose() {
    if (kIsWeb) client.close();
  }
}
