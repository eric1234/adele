import 'dart:io';

import '../../../../plugins/openai/packages/backend/bin/openai_model_provider_backend.dart'
    as stock;
import '../../../../plugins/openai/packages/backend/test/support/managed_siwc_browser.dart';

// No substitute manager, ambient credentials, experimental route, or production
// endpoint switch. Exercise the normal stock entrypoint and its actual clients.
Future<void> main(List<String> arguments, Object? bootstrap) {
  final port = int.parse(arguments.first);
  final network = _Loopback(
    port,
    arguments.length == 2 ? int.parse(arguments[1]) : null,
  );
  return HttpOverrides.runWithHttpOverrides(
    () => stock.runOpenAiBackend(
      [],
      bootstrap,
      browser: ManagedSiwcBrowser(port, createClient: network.browserClient),
    ),
    network,
  );
}

final class _Loopback extends HttpOverrides {
  _Loopback(this.port, this.apiKeyPort);
  final int port;
  final int? apiKeyPort;

  HttpClient browserClient() => super.createHttpClient(null);

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(
    super.createHttpClient(context)..findProxy = (_) => 'DIRECT',
    port,
    apiKeyPort,
  );
}

final class _Client implements HttpClient {
  _Client(this.delegate, this.port, this.apiKeyPort);
  final HttpClient delegate;
  final int port;
  final int? apiKeyPort;

  @override
  set connectionTimeout(Duration? value) => delegate.connectionTimeout = value;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if (const {
      ('GET', 'https://api.openai.com/v1/models'),
      ('POST', 'https://api.openai.com/v1/responses'),
      ('GET', 'https://auth.openai.com/.well-known/openid-configuration'),
      ('GET', 'https://auth.openai.com/keys'),
      ('POST', 'https://auth.openai.com/api/accounts/oauth/token'),
      ('POST', 'https://auth.openai.com/revoke'),
    }.contains((method, url.toString()))) {
      return delegate.openUrl(method, Uri.http('127.0.0.1:$port', url.path));
    }
    if (apiKeyPort != null &&
        url == Uri.http('127.0.0.1:$apiKeyPort', url.path) &&
        const {
          ('GET', '/work/models'),
          ('POST', '/work/responses'),
        }.contains((method, url.path))) {
      return delegate.openUrl(method, url);
    }
    throw StateError('Unexpected SIWC fixture destination.');
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);

  @override
  void close({bool force = false}) => delegate.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
