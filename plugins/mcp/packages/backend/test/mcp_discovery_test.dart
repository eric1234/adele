import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mcp_backend/src/mcp_discovery.dart';
import 'package:test/test.dart';

typedef _Json = Map<String, Object?>;
typedef _Reply = Future<void> Function(HttpResponse response, _Json request);

const _version = '2025-11-25';
const _session = 'private-session:123!';
const _cursor = ' \u03bb +/%?=& private-cursor ';
const _secret = 'private-remote-text';
const _hello = {
  'protocolVersion': _version,
  'serverInfo': {'name': 'fixture', 'version': '1'},
  'capabilities': {
    'tools': {'listChanged': true},
    'future': {'supported': true},
  },
  'instructions': _secret,
};
const _tool = {
  'name': 'z.tool',
  'inputSchema': {'type': 'object'},
};

void main() {
  test('rejects invalid destinations before any request', () async {
    final url = await _serve([]);
    for (final endpoint in [
      '',
      '/relative',
      '//127.0.0.1/mcp',
      'https:///mcp',
      'https://bad..example/mcp',
      'https://-example/mcp',
      'https://127.0.0.1:0',
      'https://127.0.0.1:65536',
      'https://127.0.0.1:999999999999999999999999/mcp',
      'http://localhost/mcp',
      'http://192.0.2.1/mcp',
      'http://[::2]/mcp',
      url.replaceFirst('http:', 'file:'),
      url.replaceFirst('//', '//user:password@'),
      url.replaceFirst('//', '//@'),
      '$url#',
      '$url#fragment',
      '$url bad',
      '$url%zz',
    ]) {
      await expectLater(
        discoverMcpTools(endpoint),
        throwsA(McpDiscoveryFailure.invalidEndpoint),
        reason: endpoint,
      );
    }
  });

  test(
    'allows HTTPS and literal IPv6 loopback without bypassing timeout',
    () async {
      for (final endpoint in ['https://example.test/mcp', 'http://[::1]/mcp']) {
        await expectLater(
          discoverMcpTools(endpoint, timeout: Duration.zero),
          throwsA(McpDiscoveryFailure.deadline),
        );
      }
    },
  );

  test('sessionless empty catalog is a successful immutable list', () async {
    final url = await _serve([_init(), _ack(), _page(_tools([]))]);
    final tools = await discoverMcpTools(url);
    expect(tools, isEmpty);
    expect(tools.clear, throwsUnsupportedError);
  });

  test('preserves opaque cursors, order, case and frozen wire data', () async {
    const schema = {
      'type': 'object',
      r'$schema': 'https://example.invalid/unknown',
      'properties': {
        'arg': {r'$ref': 'https://example.invalid/not-fetched'},
      },
      'required': ['arg'],
      'x-keyword': [
        {'value': null},
        2.5,
        false,
      ],
    };
    const annotations = {
      'title': 'Hint',
      'readOnlyHint': true,
      'destructiveHint': true,
      'idempotentHint': false,
      'openWorldHint': true,
      'unknown': [1],
    };
    const execution = {'taskSupport': 'required'};
    final title = ' \u03bb "\\${'[:{' * 64} ';
    final url = await _serve([
      _init(session: _session),
      _ack(_session),
      _page(_tools([_tool], next: _cursor), session: _session),
      _page(
        _tools([], next: ''),
        cursor: _cursor,
        session: _session,
      ),
      _page(
        _tools([
          {
            'name': 'A',
            'title': title,
            'description': ' exact description ',
            'inputSchema': schema,
            'outputSchema': schema,
            'annotations': annotations,
            'execution': execution,
          },
          {..._tool, 'name': 'a'},
          {..._tool, 'name': ' remote/name '},
        ]),
        cursor: '',
        session: _session,
      ),
      _delete(_session),
    ]);
    final tools = await discoverMcpTools(url);
    expect(tools.map((t) => t.name), ['z.tool', 'A', 'a', ' remote/name ']);
    expect(tools.first.title, isNull);
    expect(tools.first.outputSchema, isNull);
    final tool = tools[1];
    expect(tool.title, title);
    expect(tool.description, ' exact description ');
    expect(tool.inputSchema, schema);
    expect(tool.outputSchema, schema);
    expect(tool.annotations, annotations);
    expect(tool.execution, execution);
    expect(tools.clear, throwsUnsupportedError);
    for (final map in [tool.inputSchema, tool.outputSchema!]) {
      expect(map.clear, throwsUnsupportedError);
      final nested = map['x-keyword']! as List<Object?>;
      expect(nested.clear, throwsUnsupportedError);
      expect((nested.first! as _Json).clear, throwsUnsupportedError);
    }
    expect(
      (tool.annotations!['unknown']! as List<Object?>).clear,
      throwsUnsupportedError,
    );
    expect(tool.execution!.clear, throwsUnsupportedError);
  });

  group('negotiation', () {
    test('wrong protocol is not an empty catalog', () async {
      await _fails([
        _init(
          reply: _result({
            ..._hello,
            'protocolVersion': '2026-01-01',
          }, session: _session),
        ),
      ], McpDiscoveryFailure.incompatibleVersion);
    });

    test('no tool support is distinct from no tools', () async {
      await _fails([
        _init(
          reply: _result({
            ..._hello,
            'capabilities': <String, Object?>{},
          }, session: _session),
        ),
        _delete(_session),
      ], McpDiscoveryFailure.toolsUnavailable);
    });

    for (final (name, fields) in <(String, _Json)>[
      ('version', {'protocolVersion': 1}),
      ('server', {'serverInfo': null}),
      (
        'server version',
        {
          'serverInfo': {'name': 'fixture'},
        },
      ),
      (
        'server name',
        {
          'serverInfo': {'name': ' ', 'version': '1'},
        },
      ),
      ('capabilities', {'capabilities': []}),
      (
        'tools',
        {
          'capabilities': {'tools': true},
        },
      ),
      (
        'list change',
        {
          'capabilities': {
            'tools': {'listChanged': null},
          },
        },
      ),
      ('instructions', {'instructions': 1}),
    ]) {
      test('rejects malformed $name', () async {
        await _fails([
          _init(reply: _result({..._hello, ...fields})),
        ]);
      });
    }

    test('requires empty 202 before listing', () async {
      await _fails([
        _init(),
        _ack(null, _status(200)),
      ], McpDiscoveryFailure.http);
      await _fails([_init(), _ack(null, _status(202, body: ' '))]);
    });
  });

  group('session', () {
    test(
      'discards every page and cursor, restarts once with fresh IDs',
      () async {
        final url = await _serve([
          _init(session: _session),
          _ack(_session),
          _page(_tools([_tool], next: _cursor), session: _session),
          _page(_status(404), session: _session, cursor: _cursor),
          _init(session: 'new'),
          _ack('new'),
          _page(_tools([], next: _cursor), session: 'new'),
          _page(
            _tools([
              {..._tool, 'name': 'fresh'},
            ]),
            session: 'new',
            cursor: _cursor,
          ),
          _delete('new'),
        ]);
        expect((await discoverMcpTools(url)).single.name, 'fresh');
      },
    );

    test('expiry on initialized counts; second expiry is terminal', () async {
      await _fails([
        _init(session: _session),
        _ack(_session, _status(404)),
        _init(session: 'new'),
        _ack('new'),
        _page(_status(404), session: 'new'),
      ], McpDiscoveryFailure.sessionExpired);
    });

    test('no recovery or DELETE without an assigned session', () async {
      await _fails([
        _init(),
        _ack(),
        _page(_status(404)),
      ], McpDiscoveryFailure.http);
    });

    test('never adopts a mid-session replacement', () async {
      await _fails([
        _init(session: _session),
        _ack(_session),
        _page(
          _result({'tools': []}, session: 'replacement'),
          session: _session,
        ),
        _delete(_session),
      ]);
    });

    test(
      'requires correlation before using an assigned ID even for DELETE',
      () async {
        await _fails([
          _init(
            reply: (response, request) {
              response.headers.set('mcp-session-id', _session);
              return _envelope({'id': 'wrong', 'result': _hello})(
                response,
                request,
              );
            },
          ),
        ]);
      },
    );

    test('requires a single nonempty visible ASCII session value', () async {
      for (final value in ['', 'has space']) {
        await _fails([_init(session: value)]);
      }
      await _fails([
        _init(
          reply: (response, request) async {
            final socket = await response.detachSocket(writeHeaders: false);
            socket.add(
              latin1.encode(
                'HTTP/1.1 200 OK\r\nMcp-Session-Id: non-ascii-\xe9\r\n'
                'Content-Type: application/json\r\nConnection: close\r\n\r\n'
                '${jsonEncode(_success(request, _hello))}',
              ),
            );
            await socket.close();
          },
        ),
      ]);
      await _fails([
        _init(
          reply: (response, request) {
            response.headers.noFolding('mcp-session-id');
            response.headers.add('mcp-session-id', ['one', 'two']);
            return _result(_hello)(response, request);
          },
        ),
      ]);
    });

    test(
      'late RPC failure rejects all pages, cleans up and discloses nothing',
      () async {
        final url = await _serve([
          _init(session: _session),
          _ack(_session),
          _page(_tools([_tool], next: _cursor), session: _session),
          _page(
            _envelope({
              'error': {
                'code': -32603,
                'message': _secret,
                'data': '$_session $_cursor',
              },
            }),
            session: _session,
            cursor: _cursor,
          ),
          _delete(_session, _status(500, body: _secret)),
        ]);
        try {
          await discoverMcpTools(url);
          fail('published a partial catalog');
        } on McpDiscoveryFailure catch (failure) {
          expect(failure, McpDiscoveryFailure.rpc);
          expect(failure.toString(), 'McpDiscoveryFailure.rpc');
        }
      },
    );
  });

  group('response', () {
    for (final (name, fields) in <(String, _Json)>[
      ('wrong id', {'id': 'wrong', 'result': _hello}),
      ('null id', {'id': null, 'result': _hello}),
      ('wrong protocol', {'jsonrpc': '1.0', 'result': _hello}),
      ('request fields', {'method': 'tools/call', 'result': _hello}),
      ('neither', {}),
      ('both', {'result': _hello, 'error': null}),
      ('bad result', {'result': null}),
      (
        'bad error',
        {
          'error': {'code': '1', 'message': _secret},
        },
      ),
      (
        'missing message',
        {
          'error': {'code': -1},
        },
      ),
    ]) {
      test('rejects $name', () => _fails([_init(reply: _envelope(fields))]));
    }

    test(
      'rejects batches, duplicate keys, invalid JSON, UTF-8 and media type',
      () async {
        for (final reply in <_Reply>[
          (r, m) =>
              _raw(r, utf8.encode('[${jsonEncode(_success(m, _hello))}]')),
          (r, m) => _raw(
            r,
            utf8.encode(
              '{"id":0,${jsonEncode(_success(m, _hello)).substring(1)}',
            ),
          ),
          (r, m) => _raw(r, utf8.encode('$_secret{')),
          (r, m) => _raw(r, [
            ...utf8.encode('{"bad":"'),
            0xff,
            ...utf8.encode('",${jsonEncode(_success(m, _hello)).substring(1)}'),
          ]),
          (r, m) => _raw(
            r,
            utf8.encode(jsonEncode(_success(m, _hello))),
            type: 'text/plain',
          ),
        ]) {
          await _fails([_init(reply: reply)]);
        }
      },
    );

    for (final (status, failure) in [
      (401, McpDiscoveryFailure.authentication),
      (403, McpDiscoveryFailure.authentication),
      (429, McpDiscoveryFailure.rateLimited),
      (500, McpDiscoveryFailure.http),
      (202, McpDiscoveryFailure.http),
    ]) {
      test(
        'HTTP $status is terminal',
        () => _fails([_init(reply: _status(status, body: _secret))], failure),
      );
    }

    test('never follows POST redirects to a second destination', () async {
      final other = await _serve([]);
      await _fails([
        _init(
          reply: (response, _) {
            response.statusCode = 303;
            response.headers.set('location', other);
            return response.close();
          },
        ),
      ], McpDiscoveryFailure.redirect);
    });

    test(
      'an incomplete body fails even after a complete JSON object',
      () async {
        await _fails([
          _init(),
          _ack(),
          _page((response, request) async {
            final socket = await response.detachSocket(writeHeaders: false);
            final body = jsonEncode(
              _success(request, {
                'tools': [_tool],
              }),
            );
            socket.add(
              utf8.encode(
                'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n'
                'Content-Length: ${body.length + 1}\r\n\r\n$body',
              ),
            );
            await socket.close();
          }),
        ], McpDiscoveryFailure.transport);
      },
    );
  });

  group('pagination', () {
    test(
      'rejects cursor cycles',
      () => _fails([
        _init(),
        _ack(),
        _page(_tools([], next: 'a')),
        _page(_tools([], next: 'b'), cursor: 'a'),
        _page(_tools([], next: 'a'), cursor: 'b'),
      ]),
    );

    test('rejects duplicate names within or across pages', () async {
      await _fails([
        _init(),
        _ack(),
        _page(_tools([_tool, _tool])),
      ]);
      await _fails([
        _init(),
        _ack(),
        _page(_tools([_tool], next: _cursor)),
        _page(_tools([_tool]), cursor: _cursor),
      ]);
    });

    test('rejects malformed pages', () async {
      for (final result in <_Json>[
        {},
        {'tools': null},
        {'tools': {}},
        {
          'tools': [null],
        },
        {'tools': [], 'nextCursor': null},
        {'tools': [], 'nextCursor': 1},
      ]) {
        await _fails([_init(), _ack(), _page(_result(result))]);
      }
    });

    for (final (name, fields) in <(String, _Json)>[
      ('name', {'name': ''}),
      ('title', {'title': null}),
      ('description', {'description': 7}),
      ('input schema', {'inputSchema': null}),
      ('output schema', {'outputSchema': null}),
      (
        'output root',
        {
          'outputSchema': {'type': 'array'},
        },
      ),
      ('missing schema type', {'inputSchema': {}}),
      (
        'schema dialect',
        {
          'inputSchema': {'type': 'object', r'$schema': 42},
        },
      ),
      (
        'property',
        {
          'inputSchema': {
            'type': 'object',
            'properties': {'key': 1},
          },
        },
      ),
      (
        'required',
        {
          'outputSchema': {
            'type': 'object',
            'required': [1],
          },
        },
      ),
      ('annotations', {'annotations': []}),
      (
        'hint',
        {
          'annotations': {'readOnlyHint': 1},
        },
      ),
      (
        'hint title',
        {
          'annotations': {'title': false},
        },
      ),
      ('execution', {'execution': null}),
      (
        'task support',
        {
          'execution': {'taskSupport': 'sometimes'},
        },
      ),
    ]) {
      test(
        'rejects malformed $name',
        () => _fails([
          _init(),
          _ack(),
          _page(
            _tools([
              {..._tool, ...fields},
            ]),
          ),
        ]),
      );
    }
  });

  group('limits', () {
    test('bounds page attempts across recovery', () async {
      await _fails([
        _init(session: _session),
        _ack(_session),
        for (var i = 0; i < 30; i++)
          _page(
            _tools([], next: '$i'),
            session: _session,
            cursor: i == 0 ? null : '${i - 1}',
          ),
        _page(_status(404), session: _session, cursor: '29'),
        _init(),
        _ack(),
        _page(_tools([], next: 'more')),
      ], McpDiscoveryFailure.limit);
    });

    test('bounds tool count over the whole catalog', () async {
      await _fails([
        _init(),
        _ack(),
        _page(
          _tools([
            for (var i = 0; i < 1024; i++) {..._tool, 'name': '$i'},
          ], next: 'more'),
        ),
        _page(_tools([_tool]), cursor: 'more'),
      ], McpDiscoveryFailure.limit);
    });

    test(
      'bounds aggregate response bytes, including discarded pages',
      () async {
        final padding = 'x' * (900 * 1024);
        await _fails([
          _init(session: _session),
          _ack(_session),
          _page(
            _result({'tools': [], 'padding': padding, 'nextCursor': 'more'}),
            session: _session,
          ),
          _page(_status(404), session: _session, cursor: 'more'),
          _init(),
          _ack(),
          for (var i = 0; i < 4; i++)
            _page(
              _result({'tools': [], 'padding': padding, 'nextCursor': '$i'}),
              cursor: i == 0 ? null : '${i - 1}',
            ),
        ], McpDiscoveryFailure.limit);
      },
    );

    test('bounds nesting even inside unrecognized data', () async {
      Object? nested;
      for (var i = 0; i < 64; i++) {
        nested = [nested];
      }
      await _fails([
        _init(),
        _ack(),
        _page(_result({'tools': [], 'unknown': nested})),
      ], McpDiscoveryFailure.limit);
    });

    for (final (label, prefix, failure) in [
      ('headers', '', McpDiscoveryFailure.deadline),
      ('body', '${_chunked}3\r\n{  \r\n', McpDiscoveryFailure.deadline),
      (
        'oversized declared body',
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1048577\r\n\r\n',
        McpDiscoveryFailure.limit,
      ),
      (
        'oversized chunked body',
        '${_chunked}100001\r\n${' ' * 1048577}\r\n',
        McpDiscoveryFailure.limit,
      ),
      (
        'SSE',
        'HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n\r\n',
        McpDiscoveryFailure.unsupportedStream,
      ),
    ]) {
      test('closes open $label without waiting for EOF', () async {
        final closed = Completer<void>();
        final url = await _serve([
          _init(),
          _ack(),
          _page(_stall(prefix, closed)),
        ]);
        final timeout = failure == McpDiscoveryFailure.deadline
            ? const Duration(milliseconds: 500)
            : const Duration(seconds: 15);
        await expectLater(
          discoverMcpTools(
            url,
            timeout: timeout,
          ).timeout(const Duration(seconds: 3)),
          throwsA(failure),
        );
        await closed.future.timeout(const Duration(seconds: 2));
      });
    }

    test('stalled cleanup cannot consume the discovery deadline', () async {
      final closed = Completer<void>();
      final url = await _serve([
        _init(session: _session),
        _ack(_session),
        _page(_tools([_tool]), session: _session),
        _delete(_session, _stall('', closed)),
      ]);
      final tools = await discoverMcpTools(
        url,
      ).timeout(const Duration(seconds: 3));
      expect(tools.single.name, 'z.tool');
      await closed.future.timeout(const Duration(seconds: 2));
    });
  });
}

const _chunked =
    'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n';

_Reply _stall(String prefix, Completer<void> closed) => (response, _) async {
  final socket = await response.detachSocket(writeHeaders: false);
  try {
    if (prefix.isNotEmpty) socket.add(utf8.encode(prefix));
    await socket.drain<void>();
  } on SocketException {
    // A forced client close can also appear as a reset.
  } finally {
    socket.destroy();
    closed.complete();
  }
};

// The script is exhaustive: any GET, extra retry, invocation or missing
// cleanup fails the test, even when the caller expects discovery to fail.
final class _Step {
  _Step(this.method, this.reply, {this.session, this.cursor});

  final String method;
  final _Reply reply;
  final String? session;
  final String? cursor;
}

_Step _init({String? session, _Reply? reply}) =>
    _Step('initialize', reply ?? _result(_hello, session: session));

_Step _ack([String? session, _Reply? reply]) =>
    _Step('notifications/initialized', reply ?? _status(202), session: session);

_Step _page(_Reply reply, {String? session, String? cursor}) =>
    _Step('tools/list', reply, session: session, cursor: cursor);

_Step _delete(String session, [_Reply? reply]) =>
    _Step('DELETE', reply ?? _status(405), session: session);

_Reply _status(int status, {String body = ''}) => (response, _) async {
  response.statusCode = status;
  if (body.isNotEmpty) response.add(utf8.encode(body));
  await response.close();
};

_Reply _tools(List<Object?> tools, {String? next}) =>
    _result({'tools': tools, 'nextCursor': ?next});

_Json _success(_Json request, _Json result) => {
  'jsonrpc': '2.0',
  'id': request['id'],
  'result': result,
};

_Reply _result(_Json result, {String? session}) => (response, request) {
  if (session != null) response.headers.set('mcp-session-id', session);
  return _raw(response, utf8.encode(jsonEncode(_success(request, result))));
};

_Reply _envelope(_Json fields) => (response, request) {
  final message = {'jsonrpc': '2.0', 'id': request['id'], ...fields};
  return _raw(response, utf8.encode(jsonEncode(message)));
};

Future<void> _raw(
  HttpResponse response,
  List<int> bytes, {
  String type = 'Application/JSON; charset="utf-8"; profile=fixture',
}) async {
  response.headers.set('content-type', type);
  response.add(bytes);
  await response.close();
}

Future<void> _fails(
  List<_Step> script, [
  McpDiscoveryFailure failure = McpDiscoveryFailure.malformed,
]) async {
  final url = await _serve(script);
  await expectLater(discoverMcpTools(url), throwsA(failure));
}

Future<String> _serve(List<_Step> script) async {
  const path = '/nested/mcp?route=a%2Fb&tenant=two';
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final ids = <Object>{};
  final seen = <String>[];
  addTearDown(() async {
    await server.close(force: true);
    expect(seen, script.map((step) => step.method));
  });
  server.listen((request) async {
    final body = await utf8.decoder.bind(request).join();
    final message = body.isEmpty
        ? <String, Object?>{}
        : jsonDecode(body) as _Json;
    final index = seen.length;
    seen.add((message['method'] ?? request.method) as String);
    if (index >= script.length) {
      request.response.statusCode = 500;
      await request.response.close();
      return;
    }
    final step = script[index];
    final headers = request.headers;
    expect(request.uri.toString(), path);
    expect(headers.value('authorization'), isNull);
    expect(headers.value('cookie'), isNull);
    expect(headers.value('mcp-session-id'), step.session);
    expect(
      headers.value('mcp-protocol-version'),
      step.method == 'initialize' ? null : _version,
    );
    request.response.headers.add('set-cookie', 'ignored=private');
    if (step.method == 'DELETE') {
      expect(request.method, 'DELETE');
      expect(body, isEmpty);
    } else {
      expect(request.method, 'POST');
      expect(headers.contentType?.mimeType, 'application/json');
      expect(
        headers.value('accept')!.split(',').map((s) => s.trim()),
        unorderedEquals(['application/json', 'text/event-stream']),
      );
      final id = message['id'];
      if (step.method != 'notifications/initialized') {
        expect(id, anyOf(isA<int>(), isA<String>()));
        expect(ids.add(id!), isTrue);
      }
      expect(message, {
        'jsonrpc': '2.0',
        'method': step.method,
        if (step.method != 'notifications/initialized') 'id': id,
        if (step.method == 'initialize')
          'params': {
            'protocolVersion': _version,
            'capabilities': <String, Object?>{},
            'clientInfo': {'name': 'adele', 'version': '0.1.0'},
          },
        if (step.method == 'tools/list') 'params': {'cursor': ?step.cursor},
      });
    }
    await step.reply(request.response, message);
  });
  return 'http://127.0.0.1:${server.port}$path';
}
