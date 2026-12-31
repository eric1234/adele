import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:test/test.dart';

void main() {
  late _ReadService service;
  late AuthorizedEnvironmentReadServiceDispatcher dispatcher;
  late _Channel channel;
  late AuthorizedEnvironmentReadServiceClient client;

  setUp(() {
    service = _ReadService();
    dispatcher = AuthorizedEnvironmentReadServiceDispatcher(service);
    channel = _Channel(dispatcher);
    client = AuthorizedEnvironmentReadServiceClient(channel);
  });
  tearDown(() => dispatcher.close());

  test('neither read grant admits directory name streams', () async {
    final external = AuthorizedEnvironmentExternalFileReadServiceDispatcher(
      _ExternalRead(),
    );
    addTearDown(external.close);
    for (final grant in <AdeleBackendDispatcher>[dispatcher, external]) {
      final frames = <Map<String, Object?>>[];
      await grant.handle({
        ..._request(environmentProviderServiceStreamDirectoryNamesId, {}),
        'kind': 'streamOpen',
      }, frames.add);
      expect((frames.single['error']! as Map)['code'], 'invalid_request');
    }
  });

  group('external file read', () {
    late _ExternalRead service;
    late AuthorizedEnvironmentExternalFileReadServiceDispatcher dispatcher;
    late AuthorizedEnvironmentExternalFileReadServiceClient client;
    const method =
        authorizedEnvironmentExternalFileReadServiceReadExternalFileId;

    setUp(() {
      service = _ExternalRead();
      dispatcher = AuthorizedEnvironmentExternalFileReadServiceDispatcher(
        service,
      );
      addTearDown(dispatcher.close);
      channel = _Channel(dispatcher);
      client = AuthorizedEnvironmentExternalFileReadServiceClient(channel);
    });

    test('sends no selectors and preserves the exact external value', () async {
      final file = await client.readExternalFile();
      expect(
        channel.method,
        'authorizedEnvironmentExternalFileRead.readExternalFile',
      );
      expect(channel.payload, isEmpty);
      expect(file, isNot(same(service.file)));
      expect(file.address.render(), '~/literal%2F/\u96ea');
      expect(file.text, '\ufeff\u96ea\r\n');
      expect(file.sizeBytes, 8);
      expect(file.revision, 'opaque:42');
      expect(service.calls, 1);
      await expectLater(
        AuthorizedEnvironmentExternalFileReadServiceClient(
          _ResponseChannel({
            ...channel.response!['payload']! as Map,
            'sizeBytes': 1,
          }),
        ).readExternalFile(),
        throwsA(isA<AdeleProtocolException>()),
      );
    });

    test('rejects other methods and nonempty payloads before use', () async {
      for (final field in [
        'path',
        'address',
        'origin',
        'sessionId',
        'environmentId',
        'providerId',
        'hostInvocationContext',
      ]) {
        final response = await dispatcher.dispatch(
          _request(method, {field: 'forged'}),
        );
        expect((response['error']! as Map)['code'], 'invalid_request');
      }
      for (final other in [
        authorizedEnvironmentReadServiceAuthorityId,
        authorizedEnvironmentReadServiceReadFileId,
        authorizedEnvironmentReadServiceReadDirectoryId,
        environmentProviderServiceReadExternalFileId,
        environmentProviderServiceInspectPathsId,
        environmentProviderServiceStreamDirectoryNamesId,
        'authorizedEnvironmentExternalFileRead.streamDirectoryNames',
        'authorizedEnvironmentExternalFileRead.inspectPaths',
      ]) {
        final response = await dispatcher.dispatch(_request(other, {}));
        expect((response['error']! as Map)['code'], 'unknown_method');
      }
      expect(service.calls, 0);
    });

    test('preserves declared failures and contains private errors', () async {
      service.failure = const EnvironmentFailure(
        code: environmentExternalFileReadUnavailableCode,
        message: 'Unavailable.',
        details: {'reason': 'unsupported'},
      );
      await expectLater(
        client.readExternalFile(),
        throwsA(
          isA<EnvironmentFailure>()
              .having(
                (e) => e.code,
                'code',
                environmentExternalFileReadUnavailableCode,
              )
              .having((e) => e.message, 'message', 'Unavailable.')
              .having((e) => e.details, 'details', {'reason': 'unsupported'}),
        ),
      );
      service.failure = StateError('private detail');
      await expectLater(
        client.readExternalFile(),
        throwsA(
          isA<AdeleRemoteFailure>()
              .having((e) => e.code, 'code', 'internal_error')
              .having((e) => e.message, 'message', isNot(contains('private'))),
        ),
      );
    });
  });

  test(
    'authority returns validated captured product IDs without arguments',
    () async {
      final identity = await client.authority();
      expect(channel.method, 'authorizedEnvironmentRead.authority');
      expect(channel.payload, isEmpty);
      expect(identity.sessionId, 'session-1');
      expect(identity.environmentId, 'environment-1');
      expect(identity, isNot(same(service.identity)));
    },
  );

  test('authority identity requires valid Session and Environment IDs', () {
    for (final invalid in ['', ' ', ' leading', 'trailing ']) {
      expect(
        () => AuthorizedEnvironmentIdentity(
          sessionId: invalid,
          environmentId: 'environment-1',
        ),
        throwsFormatException,
      );
      expect(
        () => AuthorizedEnvironmentIdentity(
          sessionId: 'session-1',
          environmentId: invalid,
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'directory reads reuse immutable existing listing and entry DTOs',
    () async {
      final listing = await client.readDirectory('lib');
      expect(channel.method, 'authorizedEnvironmentRead.readDirectory');
      expect(channel.payload, {'relativePath': 'lib'});
      expect(service.path, 'lib');
      expect(listing.relativePath, 'lib');
      expect(listing.entries.single.name, 'main.dart');
      expect(listing.entries.single.relativePath, 'lib/main.dart');
      expect(listing.entries.single.kind, EnvironmentDirectoryEntryKind.file);
      expect(() => listing.entries.clear(), throwsUnsupportedError);
    },
  );

  test(
    'authorized read roundtrips the existing text-file DTO with only a path',
    () async {
      final EnvironmentTextFile file = await client.readFile('AGENTS.md');

      expect(authorizedEnvironmentReadServiceId, 'authorizedEnvironmentRead');
      expect(channel.method, 'authorizedEnvironmentRead.readFile');
      expect(channel.payload, <String, Object?>{'relativePath': 'AGENTS.md'});
      expect(service.path, 'AGENTS.md');
      expect(file.relativePath, 'AGENTS.md');
      expect(file.text, '  instruction\n');
      expect(file.sizeBytes, 14);
      expect(file.revision, 'opaque-revision');
      expect(file, isNot(same(service.file)));
    },
  );

  test(
    'authorized read reconstructs the existing declared EnvironmentFailure',
    () async {
      for (final String code in <String>['not_found', 'permission_denied']) {
        service.failure = EnvironmentFailure(
          code: code,
          message: 'Read rejected.',
          details: const <String, Object?>{'relativePath': 'AGENTS.md'},
        );
        await expectLater(
          client.readFile('AGENTS.md'),
          throwsA(
            isA<EnvironmentFailure>()
                .having((EnvironmentFailure error) => error.code, 'code', code)
                .having(
                  (EnvironmentFailure error) => error.message,
                  'message',
                  'Read rejected.',
                )
                .having(
                  (EnvironmentFailure error) => error.details,
                  'details',
                  <String, Object?>{'relativePath': 'AGENTS.md'},
                ),
          ),
        );
        expect(
          (channel.response!['error']!
              as Map<Object?, Object?>)['declaredFailureType'],
          environmentFailureTypeId,
        );
      }
      service.failure = null;
      expect((await client.readFile('AGENTS.md')).revision, 'opaque-revision');
    },
  );

  test(
    'authorized read contains unexpected failures without exposing details',
    () async {
      service.failure = StateError('private authority detail');
      await expectLater(
        client.readFile('AGENTS.md'),
        throwsA(
          isA<AdeleRemoteFailure>()
              .having(
                (AdeleRemoteFailure error) => error.code,
                'code',
                'internal_error',
              )
              .having(
                (AdeleRemoteFailure error) => error.declaredFailureType,
                'type',
                isNull,
              )
              .having(
                (AdeleRemoteFailure error) => error.message,
                'message',
                isNot(contains('private')),
              ),
        ),
      );
    },
  );

  test(
    'authorized read rejects authority IDs and provider operations',
    () async {
      for (final Map<String, Object?> payload in <Map<String, Object?>>[
        <String, Object?>{},
        <String, Object?>{'relativePath': 1},
        for (final String field in <String>[
          'sessionId',
          'environmentId',
          'hostInvocationContext',
        ])
          <String, Object?>{
            'relativePath': 'AGENTS.md',
            field: 'not-transported',
          },
      ]) {
        final Map<String, Object?> response = await dispatcher.dispatch(
          _request(authorizedEnvironmentReadServiceReadFileId, payload),
        );
        expect(
          (response['error']! as Map<Object?, Object?>)['code'],
          'invalid_request',
        );
      }
      for (final String method in <String>[
        authorizedEnvironmentExternalFileReadServiceReadExternalFileId,
        environmentProviderServiceReadFileId,
        environmentProviderServiceReadExternalFileId,
        environmentProviderServiceInspectPathsId,
        environmentProviderServiceStreamDirectoryNamesId,
        'authorizedEnvironmentRead.streamDirectoryNames',
        environmentProviderServiceRunBufferedProcessId,
        'authorizedEnvironmentRead.inspectPaths',
        'authorizedEnvironmentRead.readExternalFile',
        'authorizedEnvironmentRead.replaceExistingTextFile',
        'authorizedEnvironmentRead.runForegroundProcess',
        'authorizedEnvironmentRead.runBufferedProcess',
      ]) {
        final Map<String, Object?> response = await dispatcher.dispatch(
          _request(method, <String, Object?>{'relativePath': 'AGENTS.md'}),
        );
        expect(
          (response['error']! as Map<Object?, Object?>)['code'],
          'unknown_method',
        );
      }
      expect(service.path, isNull);
    },
  );

  test(
    'authority and directory reads reject supplied authority selectors',
    () async {
      for (final method in [
        authorizedEnvironmentReadServiceAuthorityId,
        authorizedEnvironmentReadServiceReadDirectoryId,
      ]) {
        for (final field in [
          'sessionId',
          'environmentId',
          'hostInvocationContext',
        ]) {
          final response = await dispatcher.dispatch(
            _request(method, {
              if (method == authorizedEnvironmentReadServiceReadDirectoryId)
                'relativePath': 'lib',
              field: 'forged',
            }),
          );
          expect((response['error']! as Map)['code'], 'invalid_request');
        }
      }
      expect(service.path, isNull);
    },
  );

  test(
    'new read operations preserve declared and opaque failure boundaries',
    () async {
      for (final invoke in <Future<Object> Function()>[
        client.authority,
        () => client.readDirectory('lib'),
      ]) {
        service.failure = const EnvironmentFailure(
          code: 'permission_denied',
          message: 'Read rejected.',
          details: {},
        );
        await expectLater(invoke(), throwsA(isA<EnvironmentFailure>()));
        service.failure = StateError('private authority detail');
        await expectLater(
          invoke(),
          throwsA(
            isA<AdeleRemoteFailure>().having(
              (failure) => failure.code,
              'code',
              'internal_error',
            ),
          ),
        );
      }
    },
  );

  test('authority client rejects invalid IDs and malformed fields', () async {
    for (final payload in <Map<String, Object?>>[
      {'sessionId': '', 'environmentId': 'environment'},
      {'sessionId': 'session', 'environmentId': ' environment'},
      {'sessionId': 'session'},
      {'sessionId': 'session', 'environmentId': 1},
      {'sessionId': 'session', 'environmentId': 'environment', 'extra': true},
    ]) {
      await expectLater(
        AuthorizedEnvironmentReadServiceClient(
          _ResponseChannel(payload),
        ).authority(),
        throwsA(isA<AdeleProtocolException>()),
      );
    }
  });
}

Map<Object?, Object?> _request(String method, Map<String, Object?> payload) =>
    <Object?, Object?>{
      'kind': 'request',
      'requestId': 1,
      'method': method,
      'payload': payload,
    };

final class _ExternalRead
    implements AuthorizedEnvironmentExternalFileReadService {
  final file = EnvironmentExternalTextFile(
    address: EnvironmentFileAddress.parse('~/literal%2F/\u96ea'),
    text: '\ufeff\u96ea\r\n',
    sizeBytes: 8,
    revision: 'opaque:42',
  );
  int calls = 0;
  Object? failure;

  @override
  Future<EnvironmentExternalTextFile> readExternalFile() async {
    calls++;
    if (failure case final Object error) throw error;
    return file;
  }
}

final class _ReadService implements AuthorizedEnvironmentReadService {
  final identity = AuthorizedEnvironmentIdentity(
    sessionId: 'session-1',
    environmentId: 'environment-1',
  );
  final EnvironmentTextFile file = const EnvironmentTextFile(
    relativePath: 'AGENTS.md',
    text: '  instruction\n',
    sizeBytes: 14,
    revision: 'opaque-revision',
  );
  String? path;
  Object? failure;

  @override
  Future<AuthorizedEnvironmentIdentity> authority() async {
    if (failure case final Object error) throw error;
    return identity;
  }

  @override
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) async {
    path = relativePath;
    if (failure case final Object error) throw error;
    return EnvironmentDirectoryListing(
      relativePath: relativePath,
      entries: [
        EnvironmentDirectoryEntry(
          name: 'main.dart',
          relativePath: '$relativePath/main.dart',
          kind: EnvironmentDirectoryEntryKind.file,
        ),
      ],
    );
  }

  @override
  Future<EnvironmentTextFile> readFile(String relativePath) async {
    path = relativePath;
    if (failure case final Object error) throw error;
    return file;
  }
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  String? method;
  Map<String, Object?>? payload;
  Map<String, Object?>? response;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    this.method = method;
    this.payload = payload;
    final Map<String, Object?> response = await dispatcher.dispatch(
      _request(method, payload),
    );
    this.response = response;
    if (response['ok'] != true) {
      throw _RemoteFailure(response['error']! as Map<Object?, Object?>);
    }
    return response['payload'];
  }
}

final class _ResponseChannel implements AdeleRequestChannel {
  const _ResponseChannel(this.response);
  final Object? response;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async =>
      response;
}

final class _RemoteFailure implements AdeleRemoteFailure {
  const _RemoteFailure(this.error);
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
