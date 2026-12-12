import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

void main() {
  final id = EnvironmentId('environment-two');

  test('profile contains only bounded immutable tokens', () {
    final profile = _profile(
      id: 'a' * 256,
      engine: 'e' * 64,
      version: '1' * 64,
    );
    expect(profile.profileId, 'a' * 256);
    expect(profile.engine, 'e' * 64);
    expect(profile.version, '1' * 64);
    for (final bad in ['', 'a b', '/rg', 'a\n', '\x00', '\ud800', 'a' * 257]) {
      expect(() => _profile(id: bad), throwsFormatException);
      expect(() => _profile(engine: bad), throwsFormatException);
      expect(() => _profile(version: bad), throwsFormatException);
    }
    for (final bad in ['RG', '1engine', 'a' * 65]) {
      expect(() => _profile(engine: bad), throwsFormatException);
    }
    expect(() => _profile(version: '1' * 65), throwsFormatException);
  });

  test(
    'generated discovery reconstructs the profile for the exact ID',
    () async {
      final provider = _Search();
      final host = _host(provider);
      final profile = await host.describeSearch(id);
      expect(provider.observed, id);
      expect(profile, isNot(same(provider.profile)));
      expect(profile.profileId, provider.profile.profileId);
      expect(profile.engine, provider.profile.engine);
      expect(profile.version, provider.profile.version);
    },
  );

  test('adapter interface is not evidence of native search support', () async {
    final provider = _Provider();
    expect(provider, isNot(isA<EnvironmentSearchProvider>()));
    final host = _host(provider);
    expect(host, isA<EnvironmentSearchProvider>());
    await expectLater(
      host.describeSearch(id),
      throwsA(
        isA<EnvironmentFailure>().having(
          (e) => e.code,
          'code',
          environmentSearchUnavailableCode,
        ),
      ),
    );
  });

  test(
    'declared provider errors survive discovery without substitution',
    () async {
      final provider = _Search();
      final host = _host(provider);
      for (final code in [
        environmentSearchUnavailableCode,
        'environment_not_live',
      ]) {
        provider.failure = EnvironmentFailure(
          code: code,
          message: 'Not available here.',
          details: {'id': id.value},
        );
        await expectLater(
          host.describeSearch(id),
          throwsA(
            isA<EnvironmentFailure>()
                .having((e) => e.code, 'code', code)
                .having((e) => e.message, 'message', 'Not available here.')
                .having((e) => e.details, 'details', {'id': id.value}),
          ),
        );
      }
    },
  );

  test('malformed transport metadata is not search unavailability', () async {
    final client = EnvironmentProviderServiceClient(_MalformedChannel());
    await expectLater(
      client.describeSearch(id.value),
      throwsA(isA<AdeleProtocolException>()),
    );
  });
}

EnvironmentSearchProfile _profile({
  String id = 'provider:observation-1',
  String engine = 'custom.engine',
  String version = '1.0.0-rc1+build',
}) => EnvironmentSearchProfile(profileId: id, engine: engine, version: version);

class _Provider implements EnvironmentProvider {
  @override
  ProviderId get providerId => ProviderId('dev.adele.environment.fixture');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected provider operation.');
}

final class _Search extends _Provider implements EnvironmentSearchProvider {
  final profile = _profile();
  EnvironmentId? observed;
  EnvironmentFailure? failure;

  @override
  Future<EnvironmentSearchProfile> describeSearch(
    EnvironmentId environmentId,
  ) async {
    observed = environmentId;
    if (failure case final error?) throw error;
    return profile;
  }
}

GeneratedEnvironmentProvider _host(EnvironmentProvider provider) {
  final dispatcher = EnvironmentProviderServiceDispatcher(
    EnvironmentProviderServiceAdapter(provider),
  );
  addTearDown(dispatcher.close);
  return GeneratedEnvironmentProvider(
    providerId: provider.providerId,
    service: EnvironmentProviderServiceClient(_Channel(dispatcher)),
  );
}

final class _Channel implements AdeleRequestChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  int nextId = 0;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    expect(method, 'environment.describeSearch');
    expect(payload, {'environmentId': 'environment-two'});
    final response = await dispatcher.dispatch({
      'kind': 'request',
      'requestId': nextId++,
      'method': method,
      'payload': payload,
    });
    if (response['error'] case final Map<Object?, Object?> error) {
      throw _RemoteFailure(error);
    }
    return response['payload'];
  }
}

final class _RemoteFailure implements AdeleRemoteFailure {
  _RemoteFailure(this.error);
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

final class _MalformedChannel implements AdeleRequestChannel {
  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async =>
      {'profileId': 'profile', 'engine': 'invalid/path', 'version': '1'};
}
