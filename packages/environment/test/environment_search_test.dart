import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

void main() {
  final id = EnvironmentId('environment-two');

  EnvironmentFileDiscoveryRequest request(String pattern) =>
      EnvironmentFileDiscoveryRequest(
        expectedProfileId: 'profile',
        pattern: pattern,
      );

  EnvironmentFileDiscoveryResult result(
    List<String> paths, {
    bool capped = false,
    int limit = environmentFileDiscoveryLimit,
  }) => EnvironmentFileDiscoveryResult(
    paths: paths,
    limit: limit,
    coverage: capped
        ? EnvironmentFileDiscoveryCoverage.matchLimit
        : EnvironmentFileDiscoveryCoverage.complete,
  );

  test('bounded relative patterns and immutable, ordered paths', () {
    expect(request('a' * 512).includeIgnored, isFalse);
    expect(request('*').limit, 100);
    for (final bad in [
      '',
      '/etc',
      'a/../b',
      'a\x00',
      '\ud800',
      r'C:\file',
      r'\\share',
      'x' * 513,
    ]) {
      expect(() => request(bad), throwsFormatException);
    }
    expect(
      () => EnvironmentFileDiscoveryRequest(
        expectedProfileId: 'bad token',
        pattern: '*',
      ),
      throwsFormatException,
    );
    final paths = List.generate(100, (i) => 'file${100 + i}');
    final exact = result(paths);
    final capped = result(paths, capped: true);
    paths.add('next');
    expect(() => result(paths), throwsFormatException);
    expect(() => result([], capped: true), throwsFormatException);
    expect(exact.paths, hasLength(100));
    expect(exact.complete, isTrue);
    expect(capped.truncated, isTrue);
    expect(capped.complete, isFalse);
    expect(() => exact.paths.clear(), throwsUnsupportedError);
    for (final path in [
      '',
      '../a',
      'a/.',
      'a//b',
      'a/',
      '/a',
      '\x00',
      '\ud800',
      'x' * 4097,
      '\u00e9' * 2049,
    ]) {
      expect(() => result([path]), throwsFormatException);
    }
    expect(() => result(['a', 'a']), throwsFormatException);
    expect(() => result(['z', 'a']), throwsFormatException);
  });

  test('generated stream reconstructs request and terminal result', () async {
    final provider = _Search();
    final sent = EnvironmentFileDiscoveryRequest(
      expectedProfileId: 'expected',
      pattern: '**',
      includeIgnored: true,
      limit: 1,
    );
    final found = result(['a b/line\nbreak'], limit: 1);
    provider.results = Stream.value(found);
    final stream = _host(provider).discoverFiles(id, sent);
    expect(provider.observed, isNull);
    final received = await stream.single;
    expect(provider.observed, id);
    expect(provider.request, isNot(same(sent)));
    expect(provider.request!.expectedProfileId, 'expected');
    expect(provider.request!.pattern, '**');
    expect(provider.request!.includeIgnored, isTrue);
    expect(provider.request!.limit, 1);
    expect(received, isNot(same(found)));
    expect(received.limit, 1);
    expect(received.paths, found.paths);
    expect(received.complete, isTrue);
  });

  test(
    'generated file discovery preserves unavailable and declared failures',
    () async {
      final provider = _Search();
      provider.results = Stream.error(
        const EnvironmentFailure(
          code: 'stale',
          message: 'Changed',
          details: {'test': 1},
        ),
      );
      await expectLater(
        _host(provider).discoverFiles(id, request('*')).single,
        throwsA(
          isA<EnvironmentFailure>()
              .having((e) => e.code, 'code', 'stale')
              .having((e) => e.details, 'details', {'test': 1}),
        ),
      );
      await expectLater(
        _host(_Provider()).discoverFiles(id, request('*')).single,
        throwsA(
          isA<EnvironmentFailure>().having(
            (e) => e.code,
            'code',
            environmentSearchUnavailableCode,
          ),
        ),
      );
    },
  );

  test('empty and duplicate terminal streams fail before publishing', () async {
    final provider = _Search();
    final host = _host(provider);
    for (final count in [0, 2]) {
      provider.results = Stream.fromIterable(List.filled(count, result([])));
      await expectLater(
        host.discoverFiles(id, request('*')),
        emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
      );
    }
  });

  test(
    'generated cancellation settles a provider held before its result',
    () async {
      final opened = Completer<void>();
      final cancelled = Completer<void>();
      final held = StreamController<EnvironmentFileDiscoveryResult>(
        onListen: opened.complete,
        onCancel: cancelled.complete,
      );
      final provider = _Search()..results = held.stream;
      final subscription = _host(
        provider,
      ).discoverFiles(id, request('*')).listen((_) => fail('Late result'));
      await opened.future;
      await subscription.cancel();
      expect(cancelled.isCompleted, isTrue);
      await held.close();
    },
  );

  EnvironmentContentMatch line(
    int number, {
    String path = 'a b/\né',
    String snippet = 'found',
  }) =>
      EnvironmentContentMatch(path: path, lineNumber: number, snippet: snippet);
  EnvironmentContentSearchResult hits(
    List<EnvironmentContentMatch> matches, {
    bool capped = false,
    int limit = environmentContentSearchLimit,
  }) => EnvironmentContentSearchResult(
    matches: matches,
    limit: limit,
    coverage: capped
        ? EnvironmentContentSearchCoverage.matchLimit
        : EnvironmentContentSearchCoverage.complete,
  );

  test('requests and results enforce the applied limit independently', () {
    for (final limit in [-1, 0, 101]) {
      expect(
        () => EnvironmentFileDiscoveryRequest(
          expectedProfileId: 'p',
          pattern: '*',
          limit: limit,
        ),
        throwsFormatException,
      );
      expect(
        () => EnvironmentContentSearchRequest(
          expectedProfileId: 'p',
          pattern: 'x',
          limit: limit,
        ),
        throwsFormatException,
      );
      expect(() => result([], limit: limit), throwsFormatException);
      expect(() => hits([], limit: limit), throwsFormatException);
    }
    expect(() => result(['a', 'b'], limit: 1), throwsFormatException);
    expect(() => hits([line(1), line(2)], limit: 1), throwsFormatException);
    expect(() => result(['a'], limit: 2, capped: true), throwsFormatException);
    expect(
      () => hits([line(1)], limit: 2, capped: true),
      throwsFormatException,
    );
  });

  test(
    'generated provider rejects even empty results for a different limit',
    () async {
      final host = _host(
        _Search()
          ..results = Stream.value(result([], limit: 1))
          ..content = Stream.value(hits([], limit: 1)),
      );
      for (final stream in [
        host.discoverFiles(id, request('*')),
        host.searchContent(
          id,
          EnvironmentContentSearchRequest(expectedProfileId: 'p', pattern: 'x'),
        ),
      ]) {
        await expectLater(
          stream,
          emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
        );
      }
    },
  );

  group('content search', () {
    EnvironmentContentSearchRequest query(
      String pattern, {
      String profile = 'expected',
      String relativePath = '',
    }) => EnvironmentContentSearchRequest(
      expectedProfileId: profile,
      pattern: pattern,
      relativePath: relativePath,
    );

    test('canonical literal scopes and explicit root on the wire', () async {
      final root = EnvironmentContentSearchRequest(
        expectedProfileId: 'p',
        pattern: 'x',
      );
      final provider = _Search()..content = Stream.value(hits([]));
      expect(root.relativePath, isEmpty);
      expect(root.limit, 100);
      expect(
        (await _host(provider).searchContent(id, root).single).complete,
        isTrue,
      );
      expect(provider.query!.relativePath, isEmpty);
      expect(provider.query!.limit, 100);
      String scope(String path) => query('x', relativePath: path).relativePath;
      expect(scope('././/'), '');
      expect(scope('./src//./ui/'), 'src/ui');
      for (final path in [' ', 'a b/\n\u00e9', r'--[a]*\?', 'é' * 2048]) {
        expect(scope(path), path);
      }
      for (final path in [
        '/',
        '//a',
        '/absolute',
        '..',
        './a//../b',
        '\x00',
        'a/\ud800',
        '\udc00',
        'x' * 4097,
        'é' * 2049,
        './' * 2049,
      ]) {
        expect(() => scope(path), throwsFormatException);
      }
    });

    test('bounded line-oriented patterns, locations and display text', () {
      expect(query(' ' * 512).includeIgnored, isFalse);
      expect(() => query('x', profile: 'bad id'), throwsFormatException);
      for (final bad in ['', 'x' * 513, 'a\nb', 'a\rb', '\x00', '\ud800']) {
        expect(() => query(bad), throwsFormatException);
      }
      expect(() => line(0), throwsFormatException);
      for (final bad in ['../x', '/x', 'a//b', 'é' * 2049, '\ud800']) {
        expect(() => line(1, path: bad), throwsFormatException);
      }
      for (final bad in ['x' * 501, 'a\nb', 'a\rb', '\x00', '\ud800']) {
        expect(() => line(1, snippet: bad), throwsFormatException);
      }
      final values = List.generate(100, (i) => line(i + 1, snippet: 'x' * 500));
      final exact = hits(values);
      expect(exact.complete, isTrue);
      values.add(line(101));
      expect(exact.matches, hasLength(100));
      expect(() => exact.matches.clear(), throwsUnsupportedError);
      expect(() => hits(values), throwsFormatException);
      expect(() => hits([], capped: true), throwsFormatException);
      expect(() => hits([line(1), line(1)]), throwsFormatException);
      expect(() => hits([line(2), line(1)]), throwsFormatException);
      expect(() => hits([line(1, path: 'b'), line(2)]), throwsFormatException);
    });

    test(
      'generated transport reconstructs lines and observed coverage',
      () async {
        final provider = _Search();
        final sent = EnvironmentContentSearchRequest(
          expectedProfileId: 'expected',
          pattern: '-a|b',
          relativePath: './a b//\né',
          includeIgnored: true,
          limit: 3,
        );
        final result = hits(
          List.generate(3, (i) => line(i + 1)),
          limit: 3,
          capped: true,
        );
        provider.content = Stream.value(result);
        final stream = _host(provider).searchContent(id, sent);
        expect(provider.observed, isNull);
        final received = await stream.single;
        expect(provider.observed, id);
        expect(provider.query, isNot(same(sent)));
        expect(provider.query!.expectedProfileId, 'expected');
        expect(provider.query!.pattern, '-a|b');
        expect(provider.query!.relativePath, 'a b/\né');
        expect(provider.query!.includeIgnored, isTrue);
        expect(provider.query!.limit, 3);
        expect(received.limit, 3);
        expect(received.truncated, isTrue);
        final last = received.matches.last;
        expect(last, isNot(same(result.matches.last)));
        expect(
          (last.path, last.lineNumber, last.snippet),
          ('a b/\né', 3, 'found'),
        );
      },
    );

    test('requires one valid result and clean termination', () async {
      final provider = _Search();
      final host = _host(provider);
      for (final count in [0, 2]) {
        provider.content = Stream.fromIterable(List.filled(count, hits([])));
        await expectLater(
          host.searchContent(id, query('x')),
          emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
        );
      }
      provider.content = (() async* {
        yield hits([]);
        throw const EnvironmentFailure(
          code: 'stale',
          message: 'Changed',
          details: {'test': 1},
        );
      })();
      await expectLater(
        host.searchContent(id, query('x')),
        emitsInOrder([
          emitsError(
            isA<EnvironmentFailure>()
                .having((e) => e.code, 'code', 'stale')
                .having((e) => e.details, 'details', {'test': 1}),
          ),
          emitsDone,
        ]),
      );
      await expectLater(
        _host(_Provider()).searchContent(id, query('x')).single,
        throwsA(
          isA<EnvironmentFailure>().having(
            (e) => e.code,
            'code',
            environmentSearchUnavailableCode,
          ),
        ),
      );
    });

    test('invalid wire lines fail reconstruction', () async {
      final host = GeneratedEnvironmentProvider(
        providerId: _Provider().providerId,
        service: EnvironmentProviderServiceClient(_MalformedChannel()),
      );
      await expectLater(
        host.searchContent(id, query('x')),
        emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
      );
    });

    test('cancels the exact open provider stream', () async {
      final opened = Completer<void>();
      final cancelled = Completer<void>();
      final held = StreamController<EnvironmentContentSearchResult>(
        onListen: opened.complete,
        onCancel: cancelled.complete,
      );
      final provider = _Search()..content = held.stream;
      final subscription = _host(provider)
          .searchContent(id, query('x', relativePath: 'src/'))
          .listen((_) => fail('Late result'));
      await opened.future;
      expect(provider.query!.relativePath, 'src');
      await subscription.cancel();
      expect(cancelled.isCompleted, isTrue);
      await held.close();
    });
  });

  group('generated authorized search', () {
    late _AuthorizedSearch service;
    late _Channel channel;
    late AuthorizedEnvironmentSearchServiceClient client;

    setUp(() {
      service = _AuthorizedSearch();
      final dispatcher = AuthorizedEnvironmentSearchServiceDispatcher(service);
      addTearDown(dispatcher.close);
      channel = _Channel(dispatcher);
      client = AuthorizedEnvironmentSearchServiceClient(channel);
    });

    const discoveryPayload = {
      'expectedProfileId': 'captured:1',
      'pattern': '**/*.dart',
      'includeIgnored': true,
      'limit': 100,
    };
    const contentPayload = {
      'expectedProfileId': 'captured:2',
      'pattern': '-a|b',
      'relativePath': 'a b',
      'includeIgnored': false,
      'limit': 100,
    };
    Stream<EnvironmentFileDiscoveryResult> discover() =>
        client.discoverFiles('captured:1', '**/*.dart', true, 100);
    Stream<EnvironmentContentSearchResult> search() =>
        client.searchContent('captured:2', '-a|b', 'a b', false, 100);
    List<String> paths(int count) =>
        List.generate(count, (i) => '${100 + i}.dart');

    test('discovery reconstructs immutable paths at the match limit', () async {
      final found = result(paths(environmentFileDiscoveryLimit), capped: true);
      service.files = Stream.value(found);
      final stream = discover();
      expect(channel.payload, isNull);
      final received = await stream.single;
      expect(channel.method, 'authorizedEnvironmentSearch.discoverFiles');
      expect(channel.payload, discoveryPayload);
      expect(service.discovery, ('captured:1', '**/*.dart', true, 100));
      expect(received.limit, 100);
      expect(received, isNot(same(found)));
      expect(received.truncated, isTrue);
      expect(received.paths, found.paths);
      expect(() => received.paths[0] = 'other', throwsUnsupportedError);
    });

    test('content reconstructs immutable matches and exact coverage', () async {
      final snippet = 'a' * environmentSearchSnippetLimit;
      final found = hits(
        List.generate(
          environmentContentSearchLimit,
          (i) => line(i + 1, snippet: snippet),
        ),
      );
      service.content = Stream.value(found);
      final stream = search();
      expect(channel.payload, isNull);
      final received = await stream.single;
      expect(channel.method, 'authorizedEnvironmentSearch.searchContent');
      expect(channel.payload, contentPayload);
      expect(service.query, ('captured:2', '-a|b', 'a b', false, 100));
      expect(received.limit, 100);
      expect(received, isNot(same(found)));
      expect(received.complete, isTrue);
      expect(received.matches, hasLength(environmentContentSearchLimit));
      final last = received.matches.last;
      expect(last, isNot(same(found.matches.last)));
      expect(
        (last.path, last.lineNumber, last.snippet),
        ('a b/\né', environmentContentSearchLimit, snippet),
      );
      expect(() => received.matches[0] = last, throwsUnsupportedError);
    });

    test('rejects out-of-bounds wire results before publishing', () async {
      AuthorizedEnvironmentSearchService malformed(
        String field,
        List<Object> items,
      ) => AuthorizedEnvironmentSearchServiceClient(
        _MalformedChannel({'coverage': 'complete', 'limit': 100, field: items}),
      );
      final files = malformed(
        'paths',
        paths(environmentFileDiscoveryLimit + 1),
      );
      final lines = malformed('matches', [
        {
          'path': 'a',
          'lineNumber': 1,
          'snippet': 'x' * (environmentSearchSnippetLimit + 1),
        },
      ]);
      for (final stream in [
        files.discoverFiles('p', '*', false, 100),
        lines.searchContent('p', 'x', '', true, 100),
      ]) {
        await expectLater(
          stream,
          emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
        );
      }
    });

    test(
      'wire results require a valid, consistent limit on both routes',
      () async {
        for (final fields in [
          {'coverage': 'complete'},
          for (final bad in [null, true, 1.0, '1', 0, -1, 101])
            {'coverage': 'complete', 'limit': bad},
          {'coverage': 'matchLimit', 'limit': 2},
        ]) {
          final files = _MalformedChannel({
            ...fields,
            'paths': ['a'],
          });
          final lines = _MalformedChannel({
            ...fields,
            'matches': [
              {'path': 'a', 'lineNumber': 1, 'snippet': 'x'},
            ],
          });
          for (final stream in [
            AuthorizedEnvironmentSearchServiceClient(
              files,
            ).discoverFiles('p', '*', false, 2),
            AuthorizedEnvironmentSearchServiceClient(
              lines,
            ).searchContent('p', 'x', '', false, 2),
            EnvironmentProviderServiceClient(
              files,
            ).discoverFiles(id.value, 'p', '*', false, 2),
            EnvironmentProviderServiceClient(
              lines,
            ).searchContent(id.value, 'p', 'x', '', false, 2),
          ]) {
            await expectLater(
              stream,
              emitsInOrder([
                emitsError(isA<AdeleProtocolException>()),
                emitsDone,
              ]),
              reason: '$fields',
            );
          }
        }
      },
    );

    test(
      'rejects malformed opens, selectors and unrelated operations',
      () async {
        Future<void> reject(
          String method,
          Map<String, Object?> payload,
          String code,
        ) => expectLater(
          channel.stream(method, payload).toList(),
          throwsA(
            isA<AdeleRemoteFailure>().having((e) => e.code, 'code', code),
          ),
          reason: '$method $payload',
        );

        for (final (method, valid) in [
          (authorizedEnvironmentSearchServiceDiscoverFilesId, discoveryPayload),
          (authorizedEnvironmentSearchServiceSearchContentId, contentPayload),
        ]) {
          for (final payload in [
            for (final key in valid.keys) ...[
              {...valid}..remove(key),
              {...valid, key: key == 'limit' ? '1' : 1},
            ],
            for (final field in [
              'sessionId',
              'taskId',
              'runId',
              'environmentId',
              'providerId',
              'profileId',
              'configurationContext',
              'hostInvocationContext',
              'engine',
              'executable',
              if (!valid.containsKey('relativePath')) 'relativePath',
            ])
              {...valid, field: 'forged'},
          ]) {
            await reject(method, payload, 'invalid_request');
          }
        }
        for (final method in [
          environmentProviderServiceDiscoverFilesId,
          environmentProviderServiceSearchContentId,
          'authorizedEnvironmentSearch.describeSearch',
          'authorizedEnvironmentSearch.authority',
          'authorizedEnvironmentSearch.readFile',
          'authorizedEnvironmentSearch.runShellCommand',
        ]) {
          await reject(method, {}, 'unknown_method');
        }
        expect(service.discovery, isNull);
        expect(service.query, isNull);
      },
    );

    test('cancelling either held search settles only its producer', () async {
      final filesOpen = Completer<void>();
      final linesOpen = Completer<void>();
      final files = StreamController<EnvironmentFileDiscoveryResult>(
        onListen: filesOpen.complete,
      );
      final lines = StreamController<EnvironmentContentSearchResult>(
        onListen: linesOpen.complete,
      );
      service.files = files.stream;
      service.content = lines.stream;
      final discovery = discover().listen((_) => fail('Late path'));
      final content = search().listen((_) => fail('Late match'));
      await Future.wait([filesOpen.future, linesOpen.future]);
      await discovery.cancel();
      expect(files.hasListener, isFalse);
      expect(lines.hasListener, isTrue);
      await content.cancel();
      expect(lines.hasListener, isFalse);
      await files.close();
      await lines.close();
    });

    test('both operations reconstruct declared search failures', () async {
      for (final code in [
        environmentSearchProfileChangedCode,
        environmentSearchUnavailableCode,
      ]) {
        final failure = EnvironmentFailure(
          code: code,
          message: 'Rejected.',
          details: {'test': 1},
        );
        service.files = Stream.error(failure);
        service.content = Stream.error(failure);
        final declared = isA<EnvironmentFailure>()
            .having((e) => e.code, 'code', code)
            .having((e) => e.message, 'message', failure.message)
            .having((e) => e.details, 'details', failure.details);
        for (final stream in [discover(), search()]) {
          await expectLater(
            stream,
            emitsInOrder([
              emitsError(allOf(isNot(same(failure)), declared)),
              emitsDone,
            ]),
          );
        }
      }
    });
  });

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
  EnvironmentFileDiscoveryRequest? request;
  late Stream<EnvironmentFileDiscoveryResult> results;
  EnvironmentContentSearchRequest? query;
  late Stream<EnvironmentContentSearchResult> content;

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentId environmentId,
    EnvironmentContentSearchRequest request,
  ) {
    observed = environmentId;
    query = request;
    return content;
  }

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentId environmentId,
    EnvironmentFileDiscoveryRequest request,
  ) {
    observed = environmentId;
    this.request = request;
    return results;
  }

  @override
  Future<EnvironmentSearchProfile> describeSearch(
    EnvironmentId environmentId,
  ) async {
    observed = environmentId;
    if (failure case final error?) throw error;
    return profile;
  }
}

final class _AuthorizedSearch implements AuthorizedEnvironmentSearchService {
  (String, String, bool, int)? discovery;
  (String, String, String, bool, int)? query;
  late Stream<EnvironmentFileDiscoveryResult> files;
  late Stream<EnvironmentContentSearchResult> content;

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    String expectedProfileId,
    String pattern,
    bool includeIgnored,
    int limit,
  ) {
    discovery = (expectedProfileId, pattern, includeIgnored, limit);
    return files;
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    String expectedProfileId,
    String pattern,
    String relativePath,
    bool includeIgnored,
    int limit,
  ) {
    query = (expectedProfileId, pattern, relativePath, includeIgnored, limit);
    return content;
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

final class _Channel implements AdeleStreamChannel {
  _Channel(this.dispatcher);
  final AdeleBackendDispatcher dispatcher;
  String? method;
  Map<String, Object?>? payload;
  int nextId = 0;

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) {
    this.method = method;
    this.payload = payload;
    final id = nextId++;
    late final StreamController<Object?> controller;
    Future<void> send(String kind, [Map<String, Object?> fields = const {}]) =>
        dispatcher.handle({'kind': kind, 'requestId': id, ...fields}, (frame) {
          switch (frame['kind']) {
            case 'streamFailure':
              controller.addError(
                _RemoteFailure(frame['error']! as Map<Object?, Object?>),
              );
              unawaited(controller.close());
            case 'streamDone':
              unawaited(controller.close());
            case 'streamItem':
              controller.add(frame['payload']);
          }
        });
    controller = StreamController<Object?>(
      onListen: () async {
        await send('streamOpen', {'method': method, 'payload': payload});
        await send('streamCredit', {'credit': 3});
      },
      onCancel: () => send('streamCancel'),
    );
    return controller.stream;
  }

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

final class _MalformedChannel implements AdeleStreamChannel {
  _MalformedChannel([
    this.item = const {
      'coverage': 'complete',
      'limit': 100,
      'matches': [
        {'path': 'file', 'lineNumber': 0, 'snippet': 'x'},
      ],
    },
  ]);
  final Map<String, Object?> item;

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) =>
      Stream.value(item);

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async =>
      {'profileId': 'profile', 'engine': 'invalid/path', 'version': '1'};
}
