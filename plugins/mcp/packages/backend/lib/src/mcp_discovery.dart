import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

part 'mcp_wire.dart';

const _version = '2025-11-25';
const _sessionHeader = 'Mcp-Session-Id';
const _maxPages = 32;
const _maxTools = 1024;
const _maxBodyBytes = 1024 * 1024;
const _maxTotalBytes = 4 * _maxBodyBytes;
const _maxDepth = 64;
const _cleanupTimeout = Duration(milliseconds: 500);

/// Failures carry no endpoint, session, remote text or native exception.
enum McpDiscoveryFailure implements Exception {
  invalidEndpoint,
  authentication,
  rateLimited,
  redirect,
  http,
  sessionExpired,
  rpc,
  incompatibleVersion,
  toolsUnavailable,
  unsupportedStream,
  malformed,
  transport,
  deadline,
  limit,
}

/// One complete, ordered observation. No session or client survives the call.
Future<List<McpTool>> discoverMcpTools(
  String endpoint, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final Uri uri;
  try {
    uri = _endpoint(endpoint);
  } on FormatException {
    // Uri may defer parsing the port until its first access.
    throw McpDiscoveryFailure.invalidEndpoint;
  }
  return _Discovery(uri, timeout).run();
}

Uri _endpoint(String value) {
  // Check the supplied authority too: Uri normalizes e.g. empty user info.
  final authority = RegExp(
    r'^https?://([^/?#]+)',
    caseSensitive: false,
  ).firstMatch(value)?.group(1);
  final uri = Uri.parse(value);
  if (authority == null ||
      authority.contains(RegExp(r'[@%]')) ||
      authority.endsWith(':') ||
      value.contains(RegExp(r'[\s\x00-\x1f\x7f\\]|%(?![a-fA-F0-9]{2})')) ||
      !uri.isAbsolute ||
      uri.hasFragment ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.port < 1 ||
      uri.port > 65535) {
    throw McpDiscoveryFailure.invalidEndpoint;
  }
  final address = InternetAddress.tryParse(uri.host);
  if (uri.scheme == 'http' && !(address?.isLoopback ?? false)) {
    throw McpDiscoveryFailure.invalidEndpoint;
  }
  if (address == null) {
    final host = uri.host.endsWith('.')
        ? uri.host.substring(0, uri.host.length - 1)
        : uri.host;
    final label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
    if (host.length > 253 ||
        RegExp(r'^[0-9.]+$').hasMatch(host) ||
        !host.split('.').every(label.hasMatch)) {
      throw McpDiscoveryFailure.invalidEndpoint;
    }
  }
  return uri;
}

final class _Discovery {
  _Discovery(this.endpoint, this.timeout);

  final Uri endpoint;
  final Duration timeout;
  final _clock = Stopwatch()..start();
  final _client = HttpClient()
    ..findProxy = null
    ..autoUncompress = false;
  String? _session;
  var _closed = false;
  var _requestId = 0;
  var _pages = 0;
  var _tools = 0;
  var _bytes = 0;

  Duration get _remaining => timeout - _clock.elapsed;

  void _checkDeadline() {
    if (_closed || _remaining <= Duration.zero) {
      throw McpDiscoveryFailure.deadline;
    }
  }

  Future<List<McpTool>> run() async {
    try {
      try {
        return await _catalog();
      } on McpDiscoveryFailure catch (failure) {
        if (failure != McpDiscoveryFailure.sessionExpired) rethrow;
        // Only the page set is new. IDs, counters and deadline never reset.
        return await _catalog();
      }
    } on McpDiscoveryFailure {
      rethrow;
    } on FormatException {
      throw McpDiscoveryFailure.malformed;
    } on TimeoutException {
      throw McpDiscoveryFailure.deadline;
    } on Object {
      throw McpDiscoveryFailure.transport;
    } finally {
      try {
        final left = _remaining;
        if (_session != null && left.inMilliseconds > 0) {
          final budget = left < _cleanupTimeout ? left : _cleanupTimeout;
          final response = await _send('DELETE').timeout(budget);
          _discard(response);
        }
      } on Object {
        // Termination is best effort, including servers that disallow DELETE.
      } finally {
        _closed = true;
        _client.close(force: true);
      }
    }
  }

  Future<List<McpTool>> _catalog() async {
    final (initialized, session) = await _request('initialize', {
      'protocolVersion': _version,
      'capabilities': <String, Object?>{},
      'clientInfo': {'name': 'adele', 'version': '0.1.0'},
    });
    final supportsTools = _validateInitialization(initialized);
    // A header alone (e.g. on an RPC error) does not establish a session.
    _session = session;
    if (!supportsTools) throw McpDiscoveryFailure.toolsUnavailable;
    await _post({
      'jsonrpc': '2.0',
      'method': 'notifications/initialized',
    }).timeout(_remaining);

    final tools = <McpTool>[];
    final names = <String>{};
    final cursors = <String>{};
    String? cursor;
    do {
      if (++_pages > _maxPages) throw McpDiscoveryFailure.limit;
      final (page, _) = await _request('tools/list', {'cursor': ?cursor});
      final entries = page['tools'];
      if (entries is! List<Object?>) throw McpDiscoveryFailure.malformed;
      _tools += entries.length;
      if (_tools > _maxTools) throw McpDiscoveryFailure.limit;
      for (final entry in entries) {
        final tool = McpTool._(_object(entry));
        if (!names.add(tool.name)) throw McpDiscoveryFailure.malformed;
        tools.add(tool);
      }
      cursor = _optional<String>(page, 'nextCursor');
      if (cursor != null && !cursors.add(cursor)) {
        throw McpDiscoveryFailure.malformed;
      }
    } while (cursor != null);
    _checkDeadline();
    return List.unmodifiable(tools);
  }

  Future<(_Json, String?)> _request(String method, _Json params) async {
    final id = 'discovery-${++_requestId}';
    final (bytes, session) = await _post({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    }).timeout(_remaining);
    return (_result(bytes, id), session);
  }

  Future<HttpClientResponse> _send(String method, {_Json? message}) async {
    _checkDeadline();
    final request = await _client.openUrl(method, endpoint);
    // Acquisition may finish after timeout, before there was a handle to abort.
    if (_closed || _remaining <= Duration.zero) {
      request.done.ignore();
      request.abort();
      throw McpDiscoveryFailure.deadline;
    }
    request.followRedirects = false;
    final headers = request.headers;
    headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (message?['method'] != 'initialize') {
      headers.set('MCP-Protocol-Version', _version);
      if (_session != null) headers.set(_sessionHeader, _session!);
    }
    if (message != null) {
      headers.contentType = ContentType.json;
      headers.set(
        HttpHeaders.acceptHeader,
        'application/json, text/event-stream',
      );
      final bytes = utf8.encode(jsonEncode(message));
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    return request.close();
  }

  Future<(Uint8List, String?)> _post(_Json message) async {
    final response = await _send('POST', message: message);
    final notification = !message.containsKey('id');
    final String? session;
    try {
      _checkDeadline();
      final status = response.statusCode;
      if (status == HttpStatus.notFound && _session != null) {
        _session = null;
        throw McpDiscoveryFailure.sessionExpired;
      }
      if (status != (notification ? HttpStatus.accepted : HttpStatus.ok)) {
        throw switch (status) {
          401 || 403 => McpDiscoveryFailure.authentication,
          429 => McpDiscoveryFailure.rateLimited,
          >= 300 && < 400 => McpDiscoveryFailure.redirect,
          _ => McpDiscoveryFailure.http,
        };
      }
      final headers = response.headers;
      session = _sessionId(headers);
      if (session != null &&
          message['method'] != 'initialize' &&
          session != _session) {
        throw McpDiscoveryFailure.malformed;
      }
      final type = headers.contentType?.mimeType;
      if (type == 'text/event-stream') {
        throw McpDiscoveryFailure.unsupportedStream;
      }
      if (notification
          ? response.contentLength > 0
          : type != 'application/json') {
        throw McpDiscoveryFailure.malformed;
      }
      if (response.contentLength > _maxBodyBytes ||
          response.contentLength > _maxTotalBytes - _bytes) {
        throw McpDiscoveryFailure.limit;
      }
      final encoding = headers.value(HttpHeaders.contentEncodingHeader);
      if (encoding != null && encoding.toLowerCase() != 'identity') {
        throw McpDiscoveryFailure.malformed;
      }
    } on Object {
      _discard(response);
      rethrow;
    }

    final body = BytesBuilder(copy: false);
    await for (final chunk in response) {
      _checkDeadline();
      if (notification && chunk.isNotEmpty) throw McpDiscoveryFailure.malformed;
      _bytes += chunk.length;
      if (_bytes > _maxTotalBytes ||
          body.length + chunk.length > _maxBodyBytes) {
        throw McpDiscoveryFailure.limit;
      }
      body.add(chunk);
    }
    if (response.contentLength >= 0 && response.contentLength != body.length) {
      throw McpDiscoveryFailure.transport;
    }
    return (body.takeBytes(), session);
  }
}

String? _sessionId(HttpHeaders headers) {
  final values = headers[_sessionHeader];
  if (values == null) return null;
  if (values.length != 1 ||
      values.single.isEmpty ||
      values.single.codeUnits.any((c) => c < 0x21 || c > 0x7e)) {
    throw McpDiscoveryFailure.malformed;
  }
  return values.single;
}

void _discard(HttpClientResponse response) {
  response.listen(null, onError: (Object _) {}).cancel().ignore();
}
