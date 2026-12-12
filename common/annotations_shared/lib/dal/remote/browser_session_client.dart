import 'package:http/http.dart' as http;

import '../../domain/services/account_service.dart';

/// Wraps a cookie-backed browser `http.Client` and attaches `x-csrf-token`
/// on mutations when the signed-in browser session exposes one.
final class BrowserSessionClient extends http.BaseClient {
  BrowserSessionClient(this.account, this._inner);

  final AccountService account;
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final method = request.method.toUpperCase();
    if (method != 'GET' && method != 'HEAD' && method != 'OPTIONS') {
      final csrf = account.currentCsrf;
      if (csrf != null &&
          csrf.isNotEmpty &&
          !request.headers.containsKey('x-csrf-token')) {
        request.headers['x-csrf-token'] = csrf;
      }
    }
    return _inner.send(request);
  }

  @override
  void close() {
    // The caller manages the shared browser http.Client lifetime.
  }
}
