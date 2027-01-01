import 'dart:convert';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

const _workspace = EnvironmentFileOrigin.workspace;
const _literal = '~/ \n*?[x]\\ ';
final _id = EnvironmentId('fixture');

EnvironmentPathInspectionRequest _request(
  List<String> paths, {
  EnvironmentFileOrigin origin = _workspace,
  String? excluded,
}) => EnvironmentPathInspectionRequest(
  origin: origin,
  paths: paths,
  excludedComponent: excluded,
);

void main() {
  late _Inspector backend;
  late EnvironmentProviderServiceDispatcher dispatcher;
  late GeneratedEnvironmentProvider host;
  late Map<String, Object?> sent;
  late Map<String, Object?> received;

  GeneratedEnvironmentProvider bind(_Provider provider, {Object? forged}) {
    final bound = EnvironmentProviderServiceDispatcher(
      EnvironmentProviderServiceAdapter(provider),
    );
    dispatcher = bound;
    addTearDown(bound.close);
    return GeneratedEnvironmentProvider(
      providerId: provider.providerId,
      service: EnvironmentProviderServiceClient(
        _Channel((payload) async {
          if (forged != null) return forged;
          sent = _envelope(payload);
          received = await bound.dispatch(sent);
          if (received['ok'] != true) {
            throw _Failure(received['error']! as Map<Object?, Object?>);
          }
          return received['payload'];
        }),
      ),
    );
  }

  setUp(() {
    backend = _Inspector();
    host = bind(backend);
  });

  test(
    'reverse inspection carries only the batch and preserves failures',
    () async {
      final reverse = AuthorizedEnvironmentPathInspectionServiceDispatcher(
        _Grant(host),
      );
      addTearDown(reverse.close);
      const method = 'authorizedEnvironmentPathInspection.inspectPaths';
      final client = AuthorizedEnvironmentPathInspectionServiceClient(
        _Channel((payload) async {
          expect(payload.keys, ['request']);
          final response = await reverse.dispatch({
            ..._envelope(payload),
            'method': method,
          });
          if (response['ok'] != true) {
            throw _Failure(response['error']! as Map<Object?, Object?>);
          }
          return response['payload'];
        }, method: method),
      );
      final result = await client.inspectPaths(
        _request([_literal, ''], excluded: '.git'),
      );
      expect(result.entries.map((entry) => entry.path), [_literal, '']);
      expect(backend.request.excludedComponent, '.git');
      await expectLater(
        client.inspectPaths(_request([_literal, 'missing'])),
        throwsA(
          isA<EnvironmentFailure>()
              .having((e) => e.code, 'code', 'not_found')
              .having((e) => e.details, 'details', {'index': 1}),
        ),
      );
    },
  );

  test('one call reconstructs immutable ordered literal snapshots', () async {
    final paths = ['', _literal, 'pipe'];
    final request = _request(paths, excluded: ' ?\\ ');
    paths.clear();
    expect(() => request.paths.clear(), throwsUnsupportedError);
    final result = await host.inspectPaths(_id, request);
    expect(backend.calls, 1);
    expect(backend.request, isNot(same(request)));
    expect(backend.request.excludedComponent, ' ?\\ ');
    expect(result.origin, _workspace);
    expect(result.entries.map((e) => e.path), ['', _literal, 'pipe']);
    expect(result.entries.map((e) => e.kind), [
      EnvironmentDirectoryEntryKind.directory,
      EnvironmentDirectoryEntryKind.file,
      EnvironmentDirectoryEntryKind.other,
    ]);
    expect(result.entries.first.observationId, 'opaque:1');
    expect(() => result.entries.clear(), throwsUnsupportedError);
    final entries = result.entries.toList();
    final copy = EnvironmentPathInspectionResult(
      origin: _workspace,
      entries: entries,
    );
    entries.clear();
    expect(copy.entries, hasLength(3));
    expect(() => copy.entries.removeLast(), throwsUnsupportedError);
  });

  test('maximum escaped paths and IDs fit each 8 MiB JSON frame', () async {
    // Seven binary digits distinguish 128 paths, all six JSON bytes per byte.
    final paths = List.generate(
      128,
      (i) => String.fromCharCodes([
        for (var bit = 0; bit < 7; bit++) 1 + ((i >> bit) & 1),
        ...List.filled(8192 - 7, 1),
      ]),
    );
    backend.observationId = 'o' * 256;
    final result = await host.inspectPaths(
      _id,
      _request(paths, excluded: '\x03' * 255),
    );
    expect(result.entries, hasLength(128));
    for (final frame in [sent, received]) {
      // Leave at least 1 MiB for routing and envelope metadata.
      expect(utf8.encode(jsonEncode(frame)).length, lessThan(7 * 1024 * 1024));
    }
  });

  test(
    'rejects bad batches and predicates locally and before dispatch',
    () async {
      final exact = '\u00e9' * 4096;
      await host.inspectPaths(
        _id,
        _request([exact], excluded: '${'\u00e9' * 127}x'),
      );
      final badPaths = [
        <String>[],
        ['', ''],
        List.generate(129, (i) => '$i'),
        for (final bad in [
          '/x',
          'x/',
          'x//y',
          '.',
          'x/./y',
          '..',
          'x/..',
          '\x00',
          '\ud800',
          '\udc00',
          '${exact}a',
        ])
          ['valid', bad],
      ];
      final badComponents = [
        '',
        '.',
        '..',
        'x/y',
        'x/',
        '\x00',
        '\ud800',
        '\u00e9' * 128,
      ];
      for (final paths in badPaths) {
        expect(() => _request(paths), throwsFormatException);
      }
      for (final excluded in badComponents) {
        expect(() => _request([''], excluded: excluded), throwsFormatException);
      }
      const valid = {
        'origin': 'workspace',
        'paths': [''],
        'excludedComponent': null,
      };
      for (final bad in [
        {
          'paths': [''],
          'excludedComponent': null,
        },
        {...valid, 'origin': 'native'},
        {...valid, 'home': '/private'},
        {
          ...valid,
          'paths': ['valid', 1],
        },
        {
          ...valid,
          'excludedComponent': ['x'],
        },
        for (final paths in badPaths) {...valid, 'paths': paths},
        for (final component in badComponents)
          {...valid, 'excludedComponent': component},
      ]) {
        final response = await dispatcher.dispatch(
          _envelope({'environmentId': _id.value, 'request': bad}),
        );
        expect((response['error']! as Map)['code'], 'invalid_request');
      }
      expect(backend.calls, 1);
    },
  );

  test(
    'both adapters reject substitutions; client rejects malformed evidence',
    () async {
      final request = _request(['', 'file']);
      final adapter = EnvironmentProviderServiceAdapter(backend);
      for (final replacement in [
        _request(request.paths, origin: EnvironmentFileOrigin.home),
        _request(['']),
        _request(['', 'other']),
        _request(['file', '']),
      ]) {
        backend.substitution = replacement;
        await expectLater(
          adapter.inspectPaths(_id.value, request),
          throwsA(isA<AdeleProtocolException>()),
        );
      }
      const root = {'path': '', 'kind': 'directory', 'observationId': 'o'};
      const file = {'path': 'file', 'kind': 'file', 'observationId': 'f'};
      const valid = {
        'origin': 'workspace',
        'entries': [root, file],
      };
      for (final bad in [
        {...valid, 'origin': 'home'},
        {...valid, 'nativePath': 'private'},
        for (final entries in [
          <Object?>[],
          [root],
          [root, root],
          [file, root],
          List.filled(129, file),
          for (final entry in [
            {...file, 'path': 'other'},
            {...file, 'path': '/file'},
            {...file, 'kind': 'link'},
            {...file, 'changed': 42},
            {'path': 'file', 'kind': 'file'},
            for (final id in ['', 'o' * 257, 'a/b', '\ud800', null])
              {...file, 'observationId': id},
          ])
            [root, entry],
        ])
          {...valid, 'entries': entries},
      ]) {
        await expectLater(
          bind(backend, forged: bad).inspectPaths(_id, request),
          throwsA(isA<AdeleProtocolException>()),
        );
      }
    },
  );

  test(
    'unsupported operation and origin differ from indexed failures; no retries',
    () async {
      Matcher fails(String code, Map<String, Object?> details) => throwsA(
        isA<EnvironmentFailure>()
            .having((e) => e.code, 'code', code)
            .having((e) => e.details, 'details', details),
      );
      await expectLater(
        bind(_Provider()).inspectPaths(_id, _request([''])),
        fails('path_inspection_unavailable', {}),
      );
      await expectLater(
        host.inspectPaths(
          _id,
          _request([''], origin: EnvironmentFileOrigin.home),
        ),
        fails('path_inspection_unavailable', {}),
      );
      await expectLater(
        host.inspectPaths(_id, _request(['', 'private', 'missing'])),
        fails('not_found', {'index': 1}),
      );
      await expectLater(
        host.inspectPaths(_id, _request(['', 'MiXeD/x'], excluded: 'mixed')),
        fails('path_component_excluded', {'index': 1}),
      );
      expect(backend.calls, 3);
    },
  );
}

final class _Grant implements AuthorizedEnvironmentPathInspectionService {
  _Grant(this.provider);
  final EnvironmentPathInspectionProvider provider;

  @override
  Future<EnvironmentPathInspectionResult> inspectPaths(
    EnvironmentPathInspectionRequest request,
  ) => provider.inspectPaths(_id, request);
}

class _Provider implements EnvironmentProvider {
  @override
  final providerId = ProviderId('dev.adele.fixture');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected provider call');
}

final class _Inspector extends _Provider
    implements EnvironmentPathInspectionProvider {
  int calls = 0;
  late EnvironmentPathInspectionRequest request;
  EnvironmentPathInspectionRequest? substitution;
  String observationId = 'opaque:1';

  @override
  Future<EnvironmentPathInspectionResult> inspectPaths(
    EnvironmentId id,
    EnvironmentPathInspectionRequest request,
  ) async {
    calls++;
    expect(id, _id);
    this.request = request;
    if (request.origin != _workspace) {
      throw const EnvironmentFailure(
        code: environmentPathInspectionUnavailableCode,
        message: 'Workspace only.',
        details: {},
      );
    }
    final reply = substitution ?? request;
    final entries = <EnvironmentPathInspectionEntry>[];
    for (final (index, path) in reply.paths.indexed) {
      final excluded = path
          .split('/')
          .any(
            (part) =>
                part.toLowerCase() == request.excludedComponent?.toLowerCase(),
          );
      if (excluded || path == 'private' || path == 'missing') {
        throw EnvironmentFailure(
          code: excluded ? environmentPathComponentExcludedCode : 'not_found',
          message: 'Inspection failed.',
          details: {'index': index},
        );
      }
      entries.add(
        EnvironmentPathInspectionEntry(
          path: path,
          kind: switch (path) {
            _literal || 'file' => EnvironmentDirectoryEntryKind.file,
            'pipe' => EnvironmentDirectoryEntryKind.other,
            _ => EnvironmentDirectoryEntryKind.directory,
          },
          observationId: observationId,
        ),
      );
    }
    return EnvironmentPathInspectionResult(
      origin: reply.origin,
      entries: entries,
    );
  }
}

Map<String, Object?> _envelope(Map<String, Object?> payload) => {
  'kind': 'request',
  'requestId': 1,
  'method': environmentProviderServiceInspectPathsId,
  'payload': payload,
};

final class _Channel implements AdeleRequestChannel {
  _Channel(this.send, {this.method = 'environment.inspectPaths'});
  final Future<Object?> Function(Map<String, Object?>) send;
  final String method;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) {
    expect(method, this.method);
    return send(payload);
  }
}

final class _Failure implements AdeleRemoteFailure {
  _Failure(this.error);
  final Map<Object?, Object?> error;
  @override
  String? get declaredFailureType => error['declaredFailureType'] as String?;
  @override
  String get code => error['code']! as String;
  @override
  String get message => error['message']! as String;
  @override
  Map<String, Object?> get details =>
      Map<String, Object?>.from(error['details']! as Map);
}
