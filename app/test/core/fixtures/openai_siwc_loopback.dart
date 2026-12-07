import 'dart:io';

import '../../../../plugins/openai/packages/backend/bin/openai_model_provider_backend.dart'
    as stock;

// No substitute manager, ambient credentials, experimental route, or production
// endpoint switch. Exercise the normal stock entrypoint and its actual clients.
Future<void> main(List<String> arguments, Object? bootstrap) =>
    HttpOverrides.runWithHttpOverrides(
      () => stock.main([], bootstrap),
      _Loopback(int.parse(arguments.single)),
    );

final class _Loopback extends HttpOverrides {
  _Loopback(this.port);
  final int port;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(
    super.createHttpClient(context)..findProxy = (_) => 'DIRECT',
    port,
  );
}

final class _Client implements HttpClient {
  _Client(this.delegate, this.port);
  final HttpClient delegate;
  final int port;

  @override
  set connectionTimeout(Duration? value) => delegate.connectionTimeout = value;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    if ((method == 'GET' &&
            url == Uri.parse('https://api.openai.com/v1/models')) ||
        (method == 'POST' &&
            url == Uri.parse('https://api.openai.com/v1/responses'))) {
      return delegate.openUrl(method, Uri.http('127.0.0.1:$port', url.path));
    }
    throw StateError('Unexpected SIWC fixture destination.');
  }

  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);

  @override
  void close({bool force = false}) => delegate.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
