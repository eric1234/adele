import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_http.dart';

/// OAuth-side peer for provider tests. Never opens a socket; an unscripted
/// renewal is observable independently of the inference HTTP attempt count.
final class SiwcProviderAuthHttp implements SiwcHttp {
  SiwcProviderAuthHttp([this.reply]);

  final FutureOr<Map<String, dynamic>> Function()? reply;
  final refreshing = Completer<void>();
  int refreshes = 0;
  int revocations = 0;

  @override
  Future<Map<String, dynamic>> refresh(
    String refreshToken,
    String clientId,
  ) async {
    refreshes++;
    if (!refreshing.isCompleted) refreshing.complete();
    if (reply == null) throw StateError('Unscripted renewal');
    return reply!();
  }

  @override
  Future<void> revoke(String refreshToken, String clientId) async {
    revocations++;
  }

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Records the original destination, never opens a socket, and never provides an
/// implicit second response. This also detects unwanted auth or transport retries.
final class SiwcProviderHttp implements HttpClient {
  SiwcProviderHttp(this.responses, {this.acquisition});

  final List<SiwcProviderResponse> responses;
  final Future<void>? acquisition;
  final urls = <Uri>[];
  final requests = <SiwcProviderRequest>[];
  final acquiring = Completer<void>();
  int closes = 0;

  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    urls.add(url);
    if (urls.length > responses.length) throw StateError('Unscripted POST');
    final request = SiwcProviderRequest(responses[urls.length - 1]);
    requests.add(request);
    if (!acquiring.isCompleted) acquiring.complete();
    await acquisition;
    return request;
  }

  @override
  void close({bool force = false}) => closes++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class SiwcProviderRequest implements HttpClientRequest {
  SiwcProviderRequest(this.response);

  final SiwcProviderResponse response;
  final body = StringBuffer();
  final aborted = Completer<void>();
  bool submitted = false;

  @override
  final SiwcProviderHeaders headers = SiwcProviderHeaders();
  @override
  bool followRedirects = true;
  @override
  void write(Object? object) => body.write(object);
  @override
  Future<HttpClientResponse> close() async {
    submitted = true;
    return response;
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    if (!aborted.isCompleted) aborted.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class SiwcProviderHeaders implements HttpHeaders {
  final fields = <String, List<String>>{};

  @override
  ContentType? get contentType {
    final raw = value(HttpHeaders.contentTypeHeader);
    return raw == null ? null : ContentType.parse(raw);
  }

  @override
  set contentType(ContentType? type) {
    if (type == null) {
      fields.remove(HttpHeaders.contentTypeHeader);
    } else {
      set(HttpHeaders.contentTypeHeader, type.toString());
    }
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    fields[name.toLowerCase()] = value is Iterable<Object?>
        ? value.map((v) => '$v').toList()
        : ['$value'];
  }

  @override
  List<String>? operator [](String name) => fields[name.toLowerCase()];
  @override
  String? value(String name) {
    final values = this[name];
    if (values == null) return null;
    if (values.length != 1) throw const HttpException('Ambiguous header');
    return values.single;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class SiwcProviderResponse extends Stream<List<int>>
    implements HttpClientResponse {
  SiwcProviderResponse({
    this.statusCode = HttpStatus.ok,
    String? contentType = 'text/event-stream',
    Future<void>? cleanup,
  }) {
    if (contentType != null) headers.set('content-type', contentType);
    bytes = StreamController<List<int>>(
      sync: true,
      onListen: listening.complete,
      onCancel: () {
        disposed.complete();
        return cleanup;
      },
    );
  }

  @override
  final int statusCode;
  @override
  final SiwcProviderHeaders headers = SiwcProviderHeaders();
  final listening = Completer<void>(), disposed = Completer<void>();
  late final StreamController<List<int>> bytes;

  void send(Map<String, Object?> event) =>
      bytes.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));

  /// Semantic terminal, not transport EOF. Any authoritative output item(s)
  /// should already have been sent.
  void complete([String id = 'test-response']) => send({
    'type': 'response.completed',
    'response': {'id': id, 'status': 'completed'},
  });

  void end() => unawaited(bytes.close());

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => bytes.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
