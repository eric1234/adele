import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';

/// No desktop process or private launcher privileges. Deliver the real OAuth
/// request to the synthetic peer, then visit only the real loopback callback.
final class ManagedSiwcBrowser implements OpenAiBrowserLauncher {
  ManagedSiwcBrowser(this.port, {this.createClient});
  final int port;
  final HttpClient Function()? createClient;

  @override
  Future<void> open(Uri url) async {
    final q = url.queryParameters;
    final callback = Uri.parse(q['redirect_uri']!);
    if (url.origin != siwcIssuer ||
        url.path != '/api/accounts/authorize' ||
        callback.scheme != 'http' ||
        callback.host != '127.0.0.1' ||
        callback.userInfo.isNotEmpty ||
        callback.path != '/auth/callback' ||
        callback.hasQuery ||
        callback.hasFragment) {
      throw StateError('Invalid authorization destination.');
    }
    final client = (createClient?.call() ?? HttpClient())
      ..findProxy = (_) => 'DIRECT';
    try {
      final peer = await client.postUrl(
        Uri.http('127.0.0.1:$port', '/browser'),
      );
      peer.followRedirects = false;
      peer.write(jsonEncode(q));
      final result = await peer.close();
      if (result.statusCode != 200) {
        throw StateError('Synthetic authorization refused.');
      }
      final grant = jsonDecode(await utf8.decoder.bind(result).join()) as Map;
      final request = await client.getUrl(
        callback.replace(
          queryParameters: {
            'state': q['state']!,
            'client_id': grant['client_id'] as String,
            'code': grant['code'] as String,
          },
        ),
      );
      request.followRedirects = false;
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode != 200) throw StateError('Callback refused.');
    } finally {
      client.close(force: true);
    }
  }
}
