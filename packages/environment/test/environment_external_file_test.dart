import 'dart:convert';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

void main() {
  test('file addresses round trip without reinterpreting normalized names', () {
    const workspace = EnvironmentFileOrigin.workspace;
    const root = EnvironmentFileOrigin.filesystemRoot;
    const home = EnvironmentFileOrigin.home;
    const literal = ' \u{1d11e} %2e%2e *?[a] ';
    for (final (input, origin, path, rendered) in [
      ('lib/main.dart', workspace, 'lib/main.dart', 'lib/main.dart'),
      ('./lib//./main.dart/', workspace, 'lib/main.dart', 'lib/main.dart'),
      ('//opt/./flutter//x', root, 'opt/flutter/x', '/opt/flutter/x'),
      ('~//./.pub-cache/x', home, '.pub-cache/x', '~/.pub-cache/x'),
      ('.//./~//notes', workspace, '~/notes', './~/notes'),
      ('/~/notes', root, '~/notes', '/~/notes'),
      ('~/~/notes', home, '~/notes', '~/~/notes'),
      ('~', workspace, '~', '~'),
      ('~user/$literal', workspace, '~user/$literal', '~user/$literal'),
      (r'$HOME/$(pwd)', workspace, r'$HOME/$(pwd)', r'$HOME/$(pwd)'),
      ('~/$literal', home, literal, '~/$literal'),
    ]) {
      final address = EnvironmentFileAddress.parse(input);
      expect(address.origin, origin, reason: input);
      expect(address.path, path);
      expect(address.render(), rendered);
      final again = EnvironmentFileAddress.parse(address.render());
      expect(again.origin, origin);
      expect(again.path, path);
      if (origin == workspace) {
        expect(
          () => EnvironmentExternalFileReadRequest(address: address),
          throwsFormatException,
        );
      }
    }
  });

  test('each origin rejects missing filenames, parents and invalid text', () {
    for (final prefix in ['', '/', '~/']) {
      for (final bad in [
        '',
        '.',
        './/.',
        '../a',
        'a/../b',
        'a/..',
        'a\x00',
        '\ud800',
        'a/\udc00',
      ]) {
        expect(
          () => EnvironmentFileAddress.parse('$prefix$bad'),
          throwsFormatException,
        );
      }
    }
  });

  test('search scopes retain the origin even at roots and literal tildes', () {
    const workspace = EnvironmentFileOrigin.workspace;
    const root = EnvironmentFileOrigin.filesystemRoot;
    const home = EnvironmentFileOrigin.home;
    const literal = ' \u{1d11e} %2e%2e *?[a] \\name ';
    expect(EnvironmentSearchScope.parse().render(), '');
    for (final (input, origin, path, rendered) in [
      ('', workspace, '', ''),
      ('.', workspace, '', ''),
      ('./lib//./src', workspace, 'lib/src', 'lib/src'),
      ('~', workspace, '~', '~'),
      ('.//./~//sdk', workspace, '~/sdk', './~/sdk'),
      ('~/', home, '', '~/'),
      ('~//./~/sdk', home, '~/sdk', '~/~/sdk'),
      ('/', root, '', '/'),
      ('/opt//flutter', root, 'opt/flutter', '/opt/flutter'),
      ('/~/sdk', root, '~/sdk', '/~/sdk'),
      ('~/$literal', home, literal, '~/$literal'),
      (r'$HOME/..\x', workspace, r'$HOME/..\x', r'$HOME/..\x'),
    ]) {
      final scope = EnvironmentSearchScope.parse(input);
      expect(
        (scope.origin, scope.path, scope.render()),
        (origin, path, rendered),
      );
      final again = EnvironmentSearchScope.parse(scope.render());
      expect((again.origin, again.path), (origin, path));
      if (path.isEmpty) {
        expect(
          () => EnvironmentFileAddress.parse(rendered),
          throwsFormatException,
        );
      }
    }
  });

  test(
    'search bounds canonical bytes, not origin or disambiguation prefixes',
    () {
      for (final origin in EnvironmentFileOrigin.values) {
        final path = '~/${'\u00e9' * 2047}';
        final scope = EnvironmentSearchScope(origin: origin, path: path);
        expect(utf8.encode(path), hasLength(environmentDiscoveryPathByteLimit));
        final parsed = EnvironmentSearchScope.parse(scope.render());
        expect((parsed.origin, parsed.path), (origin, path));
        final address = EnvironmentFileAddress.parse(
          scope.fileAddress(path).render(),
        );
        expect((address.origin, address.path), (origin, path));
        expect(
          () => EnvironmentSearchScope.parse('${scope.render()}x'),
          throwsFormatException,
        );
      }
      for (final prefix in ['', '~/', '/']) {
        for (final bad in [
          '..',
          'a/../b',
          '\x00',
          '\ud800',
          'a/\udc00',
          'x' * 4097,
        ]) {
          expect(
            () => EnvironmentSearchScope.parse('$prefix$bad'),
            throwsFormatException,
          );
        }
      }
    },
  );

  final id = EnvironmentId('environment-one');
  final request = EnvironmentExternalFileReadRequest(
    address: EnvironmentFileAddress.parse('~//./pkg/file'),
  );
  const address = {'origin': 'home', 'path': 'pkg/file'};
  const payload = {
    'environmentId': 'environment-one',
    'request': {'address': address},
  };
  late _Reader provider;
  late EnvironmentProviderServiceDispatcher dispatcher;
  late GeneratedEnvironmentProvider host;

  GeneratedEnvironmentProvider bind(_Provider backend) {
    dispatcher = EnvironmentProviderServiceDispatcher(
      EnvironmentProviderServiceAdapter(backend),
    );
    addTearDown(dispatcher.close);
    return GeneratedEnvironmentProvider(
      providerId: backend.providerId,
      service: EnvironmentProviderServiceClient(
        _Channel((method, data) async {
          expect(method, 'environment.readExternalFile');
          expect(data, payload);
          final response = await dispatcher.dispatch(_envelope(data));
          if (response['ok'] != true) {
            throw _Failure(response['error']! as Map<Object?, Object?>);
          }
          return response['payload'];
        }),
      ),
    );
  }

  test(
    'unsupported provider reports declared unavailability without fallback',
    () async {
      final backend = _Provider();
      await expectLater(
        bind(backend).readExternalFile(id, request),
        throwsA(
          isA<EnvironmentFailure>().having(
            (e) => e.code,
            'code',
            environmentExternalFileReadUnavailableCode,
          ),
        ),
      );
      expect(backend.unexpectedCalls, 0);
    },
  );

  group('generated provider transport', () {
    setUp(() {
      provider = _Reader();
      host = bind(provider);
    });

    test(
      'reconstructs the request, exact text, byte count and opaque revision',
      () async {
        final result = await host.readExternalFile(id, request);
        expect(provider.calls, 1);
        expect(provider.id, id);
        expect(provider.request, isNot(same(request)));
        expect(provider.request.address.render(), '~/pkg/file');
        expect(result.address, isNot(same(provider.request.address)));
        expect(result.address.render(), '~/pkg/file');
        expect(result.text, _text);
        expect(result.sizeBytes, utf8.encode(_text).length);
        expect(result.revision, 'opaque:1');
      },
    );

    test('reconstructs declared failures without retrying', () async {
      provider.failure = const EnvironmentFailure(
        code: 'not_found',
        message: 'Missing file.',
        details: {'reason': 'absent'},
      );
      await expectLater(
        host.readExternalFile(id, request),
        throwsA(
          isA<EnvironmentFailure>()
              .having((e) => e.code, 'code', 'not_found')
              .having((e) => e.details, 'details', {'reason': 'absent'})
              .having((e) => e, 'reconstructed', isNot(same(provider.failure))),
        ),
      );
      expect(provider.calls, 1);
      expect(provider.unexpectedCalls, 0);
    });

    test(
      'dispatcher rejects workspace, noncanonical addresses and overrides before I/O',
      () async {
        for (final data in [
          {...payload, 'providerId': 'other'},
          {...payload, 'allowed': true},
          {
            ...payload,
            'request': {'address': address, 'home': '/tmp'},
          },
          for (final bad in <Object?>[
            null,
            {},
            {'path': 'x'},
            {...address, 'root': '/'},
            {...address, 'origin': 'unknown'},
            {...address, 'origin': 'workspace', 'path': '~/pkg/file'},
            for (final path in [
              1,
              '',
              '/x',
              '.',
              'x/.',
              'x//y',
              '../y',
              'x/',
              '\x00',
              '\ud800',
            ])
              {...address, 'path': path},
          ])
            {
              ...payload,
              'request': {'address': bad},
            },
        ]) {
          final response = await dispatcher.dispatch(_envelope(data));
          expect((response['error']! as Map)['code'], 'invalid_request');
        }
        expect(provider.calls, 0);
        expect(provider.unexpectedCalls, 0);
      },
    );

    test(
      'client and host reject invalid results and address substitution',
      () async {
        const valid = {
          'address': address,
          'text': 'a',
          'sizeBytes': 1,
          'revision': 'r',
        };
        for (final bad in [
          {
            ...valid,
            'address': {...address, 'origin': 'workspace'},
          },
          {
            ...valid,
            'address': {...address, 'origin': 'filesystemRoot'},
          },
          {
            ...valid,
            'address': {...address, 'path': 'pkg/other'},
          },
          {
            ...valid,
            'address': {...address, 'path': './pkg/file'},
          },
          {...valid, 'relativePath': '/tmp'},
          {...valid, 'text': '\ud800', 'sizeBytes': 3},
          {...valid, 'text': '\u00e9'},
          {...valid, 'sizeBytes': -1},
          {...valid, 'revision': ''},
          {...valid, 'revision': '\udc00'},
          {...valid, 'text': 'x' * 1048577, 'sizeBytes': 1048577},
        ]) {
          final forged = GeneratedEnvironmentProvider(
            providerId: provider.providerId,
            service: EnvironmentProviderServiceClient(
              _Channel((_, _) async => bad),
            ),
          );
          await expectLater(
            forged.readExternalFile(id, request),
            throwsA(isA<AdeleProtocolException>()),
          );
        }
      },
    );
  });
}

const _text = '\ufeff  \u00e9\x00\r\n';

class _Provider implements EnvironmentProvider {
  int unexpectedCalls = 0;
  @override
  final providerId = ProviderId('dev.adele.environment.fixture');

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls++;
    throw UnsupportedError('No other provider operations may be called.');
  }
}

final class _Reader extends _Provider
    implements EnvironmentExternalFileReadProvider {
  int calls = 0;
  late EnvironmentId id;
  late EnvironmentExternalFileReadRequest request;
  EnvironmentFailure? failure;

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async {
    calls++;
    id = environmentId;
    this.request = request;
    if (failure case final error?) throw error;
    return EnvironmentExternalTextFile(
      address: request.address,
      text: _text,
      sizeBytes: utf8.encode(_text).length,
      revision: 'opaque:1',
    );
  }
}

Map<String, Object?> _envelope(Map<String, Object?> payload) => {
  'kind': 'request',
  'requestId': 1,
  'method': environmentProviderServiceReadExternalFileId,
  'payload': payload,
};

final class _Channel implements AdeleRequestChannel {
  _Channel(this._send);
  final Future<Object?> Function(String, Map<String, Object?>) _send;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) =>
      _send(method, payload);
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
