import 'dart:async';
import 'dart:convert';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

const _noContext = {
  'context': 0,
  'contextLines': <Object?>[],
  'contextIncomplete': false,
};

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
  EnvironmentContentContextLine neighbor(
    int index,
    int number, [
    String snippet = 'near',
  ]) => EnvironmentContentContextLine(
    matchIndex: index,
    lineNumber: number,
    snippet: snippet,
  );
  EnvironmentContentSearchResult hits(
    List<EnvironmentContentMatch> matches, {
    bool capped = false,
    int limit = environmentContentSearchLimit,
    int context = 0,
    List<EnvironmentContentContextLine> contextLines = const [],
    bool contextIncomplete = false,
  }) => EnvironmentContentSearchResult(
    matches: matches,
    limit: limit,
    context: context,
    contextLines: contextLines,
    contextIncomplete: contextIncomplete,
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
      int context = 0,
    }) => EnvironmentContentSearchRequest(
      expectedProfileId: profile,
      pattern: pattern,
      relativePath: relativePath,
      context: context,
    );

    test('canonical literal scopes and explicit root on the wire', () async {
      final root = EnvironmentContentSearchRequest(
        expectedProfileId: 'p',
        pattern: 'x',
      );
      final provider = _Search()..content = Stream.value(hits([]));
      expect(root.relativePath, isEmpty);
      expect(root.limit, 100);
      expect(root.context, 0);
      expect(
        (await _host(provider).searchContent(id, root).single).complete,
        isTrue,
      );
      expect(provider.query!.relativePath, isEmpty);
      expect(provider.query!.limit, 100);
      expect(provider.query!.context, 0);
      String scope(String path) => query('x', relativePath: path).relativePath;
      expect(scope('././/'), '');
      expect(scope('./src//./ui/'), 'src/ui');
      expect(scope('~/sdk'), '~/sdk');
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
      'context rows have immutable, unique locations near their referenced hit',
      () {
        final matches = [line(2), line(4), line(2, path: 'b')];
        final rows = [
          neighbor(0, 1),
          neighbor(1, 3),
          neighbor(1, 5),
          neighbor(2, 1),
        ];
        final found = hits(matches, context: 1, contextLines: rows);
        rows.clear();
        expect(found.contextLines, hasLength(4));
        expect(() => found.contextLines.clear(), throwsUnsupportedError);
        for (final bad in [-1, 6]) {
          expect(() => query('x', context: bad), throwsFormatException);
          expect(() => hits([], context: bad), throwsFormatException);
        }
        for (final bad in ['a\nb', 'a\rb', '\x00', '\ud800', 'a' * 501]) {
          expect(() => neighbor(0, 1, bad), throwsFormatException);
        }
        expect(() => neighbor(-1, 1), throwsFormatException);
        expect(() => neighbor(0, 0), throwsFormatException);
        for (final invalid in [
          [neighbor(3, 1)], // No corresponding match.
          [neighbor(0, 5)], // Near another hit, not the referenced hit.
          [neighbor(0, 4)], // Collision with a different hit.
          [neighbor(0, 3), neighbor(1, 3)],
          [neighbor(1, 5), neighbor(0, 3)],
          [neighbor(2, 1), neighbor(0, 1)],
        ]) {
          expect(
            () => hits(matches, context: 2, contextLines: invalid),
            throwsFormatException,
          );
        }
        expect(
          () => hits(matches, contextLines: [neighbor(0, 1)]),
          throwsFormatException,
        );
        expect(
          () => hits(matches, contextIncomplete: true),
          throwsFormatException,
        );
        expect(
          () => hits([], context: 1, contextIncomplete: true),
          throwsFormatException,
        );
        expect(
          () => hits(matches, context: 2, contextIncomplete: true),
          throwsFormatException,
        );
        expect(
          () => hits(
            [line(1)],
            limit: 1,
            capped: true,
            context: 1,
            contextLines: [neighbor(0, 2)],
            contextIncomplete: true,
          ),
          throwsFormatException,
        );
      },
    );

    test('complete context covers known rows within each file', () {
      for (final retained in [8, 9]) {
        expect(
          () => hits(
            [line(10)],
            context: 2,
            contextLines: [neighbor(0, retained)],
          ),
          throwsFormatException,
        );
      }
      expect(
        () => hits(
          [line(10), line(12)],
          context: 1,
          contextLines: [neighbor(0, 9)],
        ),
        throwsFormatException,
      );
      // A later neighbor alone proves line 2 exists.
      expect(
        () => hits([line(1)], context: 2, contextLines: [neighbor(0, 3)]),
        throwsFormatException,
      );
      // A distant hit proves line 2 exists, but only on its own path.
      for (final path in ['a', 'b']) {
        final matches = [line(1, path: 'a'), line(10, path: path)];
        final rows = [neighbor(1, 8), neighbor(1, 9)];
        expect(
          () => hits(matches, context: 2, contextLines: rows),
          path == 'a' ? throwsFormatException : returnsNormally,
        );
      }
      final adjacent = hits(
        [line(1), line(2)],
        context: 5,
        limit: 2,
        capped: true,
      );
      expect(adjacent.contextIncomplete, isFalse);
    });

    test('complete windows stay bounded at the maximum line number', () {
      const last = 0x7fffffffffffffff;
      final matches = [line(1), line(last)];
      final rows = [
        for (var n = 2; n <= 6; n++) neighbor(0, n),
        for (var d = 5; d > 0; d--) neighbor(1, last - d),
      ];
      expect(
        hits(matches, context: 5, contextLines: rows).contextLines,
        hasLength(10),
      );
      rows.removeLast();
      expect(
        () => hits(matches, context: 5, contextLines: rows),
        throwsFormatException,
      );
    });

    test(
      'aggregate hit and neighbor budget counts UTF-16 units, not scalars',
      () {
        final matches = List.generate(
          99,
          (i) => line(i + 2, snippet: 'x' * 500),
        );
        final full = neighbor(0, 1, '\u{10400}' * 250);
        final exact = hits(
          matches,
          context: 1,
          contextLines: [full],
          contextIncomplete: true,
        );
        expect(exact.complete, isTrue);
        expect(
          () => hits(
            matches,
            context: 1,
            contextLines: [full, neighbor(98, 101, 'x')],
          ),
          throwsFormatException,
        );
      },
    );

    test(
      'workspace provider cannot change radius or mix file and directory results',
      () async {
        for (final result in [
          hits([]),
          hits([], context: 2),
          hits([line(1, path: 'src2/x')], context: 1),
          hits([line(1, path: 'src'), line(1, path: 'src/x')], context: 1),
        ]) {
          final host = _host(_Search()..content = Stream.value(result));
          await expectLater(
            host.searchContent(id, query('x', relativePath: 'src', context: 1)),
            emitsInOrder([
              emitsError(isA<AdeleProtocolException>()),
              emitsDone,
            ]),
          );
        }
        final host = _host(
          _Search()..content = Stream.value(hits([], context: 1)),
        );
        await expectLater(
          host.searchContent(id, query('x')).single,
          throwsA(isA<AdeleProtocolException>()),
        );
      },
    );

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
          context: 2,
        );
        final result = hits(
          List.generate(3, (i) => line(i + 1)),
          limit: 3,
          capped: true,
          context: 2,
          contextLines: [neighbor(2, 4)],
          contextIncomplete: true,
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
        expect(provider.query!.context, 2);
        expect(received.context, 2);
        expect(received.contextLines.single.matchIndex, 2);
        expect(received.contextIncomplete, isTrue);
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

    test(
      'workspace provider requires an explicit bounded integer on the wire',
      () async {
        final provider = _Search();
        final dispatcher = EnvironmentProviderServiceDispatcher(
          EnvironmentProviderServiceAdapter(provider),
        );
        addTearDown(dispatcher.close);
        final channel = _Channel(dispatcher);
        final fields = <String, Object?>{
          'environmentId': id.value,
          'expectedProfileId': 'p',
          'pattern': 'x',
          'relativePath': '',
          'includeIgnored': false,
          'limit': 100,
        };
        for (final invalid in [
          fields,
          for (final radius in [null, true, 1.0, '1', -1, 6])
            {...fields, 'context': radius},
        ]) {
          await expectLater(
            channel
                .stream(environmentProviderServiceSearchContentId, invalid)
                .toList(),
            throwsA(isA<AdeleRemoteFailure>()),
          );
          expect(provider.observed, isNull);
        }
      },
    );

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

    test(
      'provider and reverse decoders validate context before publication',
      () async {
        const row = {'matchIndex': 0, 'lineNumber': 1, 'snippet': 'near'};
        const wire = <String, Object?>{
          'matches': [
            {'path': 'a', 'lineNumber': 2, 'snippet': 'x'},
          ],
          'coverage': 'complete',
          'limit': 100,
          'context': 1,
          'contextLines': [row],
          'contextIncomplete': false,
        };
        List<Stream<EnvironmentContentSearchResult>> decode(
          Map<String, Object?> payload,
        ) {
          final channel = _MalformedChannel(payload);
          return [
            EnvironmentProviderServiceClient(
              channel,
            ).searchContent(id.value, 'p', 'x', '', false, 100, 1),
            AuthorizedEnvironmentSingleContentSearchServiceClient(
              channel,
            ).searchAuthorizedContent(),
          ];
        }

        final separated = {
          ...wire,
          'matches': [
            {'path': 'a', 'lineNumber': 2, 'snippet': 'x'},
            {'path': 'a', 'lineNumber': 4, 'snippet': 'x'},
          ],
        };
        const middle = {'matchIndex': 1, 'lineNumber': 3, 'snippet': ''};
        for (final stream in decode({
          ...separated,
          'contextLines': [row, middle],
        })) {
          expect((await stream.single).contextLines.map((r) => r.lineNumber), [
            1,
            3,
          ]);
        }
        for (final malformed in [
          separated, // Missing shared line 3.
          {...wire, 'contextLines': <Object?>[]}, // Missing leading line 1.
          for (final key in _noContext.keys) {...wire}..remove(key),
          for (final bad in [null, true, 1.0, '1', -1, 6, 0])
            {...wire, 'context': bad},
          {...wire, 'contextIncomplete': true},
          {
            ...wire,
            'contextLines': [row, row],
          },
          for (final bad in [
            {...row, 'path': 'forged'},
            {...row, 'lineNumber': 2},
            {...row, 'lineNumber': 4},
            {...row, 'matchIndex': 1},
            {...row, 'matchIndex': 0.0},
            {...row, 'snippet': '\n'},
          ])
            {
              ...wire,
              'contextLines': [bad],
            },
        ]) {
          for (final stream in decode(malformed)) {
            await expectLater(
              stream,
              emitsInOrder([
                emitsError(isA<AdeleProtocolException>()),
                emitsDone,
              ]),
              reason: '$malformed',
            );
          }
        }
      },
    );

    test('cancels the exact open provider stream', () async {
      final opened = Completer<void>();
      final cancelled = Completer<void>();
      final held = StreamController<EnvironmentContentSearchResult>(
        onListen: opened.complete,
        onCancel: cancelled.complete,
      );
      final provider = _Search()..content = held.stream;
      final subscription = _host(provider)
          .searchContent(id, query('x', relativePath: 'src/', context: 5))
          .listen((_) => fail('Late result'));
      await opened.future;
      expect(provider.query!.relativePath, 'src');
      expect(provider.query!.context, 5);
      await subscription.cancel();
      expect(cancelled.isCompleted, isTrue);
      await held.close();
    });
  });

  group('selected provider scoped search', () {
    final scope = EnvironmentSearchScope.parse('~/pkg/lib');
    final profile = _profile().profileId;
    EnvironmentScopedFileDiscoveryRequest discovery([
      EnvironmentSearchScope? target,
      String pattern = '*.dart',
    ]) => EnvironmentScopedFileDiscoveryRequest(
      expectedProfileId: profile,
      scope: target ?? scope,
      pattern: pattern,
      includeIgnored: true,
      limit: 2,
    );
    EnvironmentExternalContentSearchRequest search([
      EnvironmentSearchScope? target,
      int context = 0,
    ]) => EnvironmentExternalContentSearchRequest(
      expectedProfileId: profile,
      scope: target ?? scope,
      pattern: r'\bSelectableRegion\b',
      includeIgnored: false,
      limit: 2,
      context: context,
    );
    final emptyFiles = EnvironmentScopedFileDiscoveryResult(
      scope: scope,
      files: result([], limit: 2),
    );
    final emptyContent = EnvironmentExternalContentSearchResult(
      scope: scope,
      content: hits([], limit: 2),
    );
    Matcher failure(String code) =>
        isA<EnvironmentFailure>().having((e) => e.code, 'code', code);
    final protocolError = emitsInOrder([
      emitsError(isA<AdeleProtocolException>()),
      emitsDone,
    ]);

    void checkAddress(
      EnvironmentSearchScope target,
      String path,
      String rendered,
    ) {
      final address = target.fileAddress(path);
      expect(address.render(), rendered);
      final parsed = EnvironmentFileAddress.parse(address.render());
      expect((parsed.origin, parsed.path), (target.origin, path));
    }

    test(
      'directory and glob travel separately; results retain origin-relative names',
      () async {
        for (final (input, path, rendered) in [
          ('./~/sdk', '~/sdk/a.dart', './~/sdk/a.dart'),
          ('~//pkg/./lib', 'pkg/lib/a.dart', '~/pkg/lib/a.dart'),
          ('/opt/flutter', 'opt/flutter/a.dart', '/opt/flutter/a.dart'),
          ('~/~/sdk', r'~/sdk/ %20*[x]\é.dart', r'~/~/sdk/ %20*[x]\é.dart'),
          ('', 'a.dart', 'a.dart'),
          ('~/', 'a.dart', '~/a.dart'),
          ('/', 'a.dart', '/a.dart'),
        ]) {
          final target = EnvironmentSearchScope.parse(input);
          final sent = discovery(target);
          final found = EnvironmentScopedFileDiscoveryResult(
            scope: target,
            files: result([path], limit: 2),
          );
          final provider = _ScopedDiscovery(id)..files = Stream.value(found);
          final stream = _host(provider).discoverScopedFiles(id, sent);
          expect(provider.discoveries, isEmpty);
          final received = await stream.single;
          final (observed, request) = provider.discoveries.single;
          expect(observed, id);
          expect(request, isNot(same(sent)));
          expect(request.expectedProfileId, profile);
          expect(request.pattern, '*.dart');
          expect(request.includeIgnored, isTrue);
          expect(request.limit, 2);
          expect(request.scope.render(), target.render());
          expect(received.scope, isNot(same(target)));
          expect(received.files, isNot(same(found.files)));
          expect(received.files.complete, isTrue);
          expect(received.files.paths.single, path);
          checkAddress(received.scope, received.files.paths.single, rendered);
          expect(() => received.files.paths.clear(), throwsUnsupportedError);
          expect(() => stream.listen(null), throwsStateError);
        }
      },
    );

    test(
      'external matches name the exact file or descendants, including at roots',
      () async {
        const sdk = 'opt/flutter/packages/flutter/lib/src';
        for (final (input, path, rendered) in [
          ('/$sdk', '$sdk/widgets/a.dart', '/$sdk/widgets/a.dart'),
          ('~/~/a.dart', '~/a.dart', '~/~/a.dart'),
          ('~/', 'a.dart', '~/a.dart'),
          ('/', 'a.dart', '/a.dart'),
        ]) {
          final target = EnvironmentSearchScope.parse(input);
          final sent = search(target, 1);
          final lines = hits(
            [
              line(1, path: path, snippet: 'SelectableRegion('),
              line(7, path: path, snippet: 'SelectableRegion('),
            ],
            limit: 2,
            context: 1,
            contextLines: [neighbor(0, 2), neighbor(1, 6)],
          );
          final provider = _Both(id)
            ..lines = Stream.value(
              EnvironmentExternalContentSearchResult(
                scope: target,
                content: lines,
              ),
            );
          final stream = _host(provider).searchExternalContent(id, sent);
          expect(provider.searches, isEmpty);
          final received = await stream.single;
          final (observed, request) = provider.searches.single;
          expect(observed, id);
          expect(request, isNot(same(sent)));
          expect(request.expectedProfileId, profile);
          expect(request.scope.render(), target.render());
          expect(request.pattern, r'\bSelectableRegion\b');
          expect(request.includeIgnored, isFalse);
          expect(request.limit, 2);
          expect(request.context, 1);
          expect(received.content.context, 1);
          expect(received.content.contextLines.last.lineNumber, 6);
          expect(received.content.complete, isTrue);
          final last = received.content.matches.last;
          expect(last, isNot(same(lines.matches.last)));
          expect((last.lineNumber, last.snippet), (7, 'SelectableRegion('));
          checkAddress(received.scope, last.path, rendered);
          expect(
            () => received.content.matches.clear(),
            throwsUnsupportedError,
          );
          expect(() => stream.listen(null), throwsStateError);
        }
      },
    );

    test('coverage and ordering are measured before rendering paths', () async {
      final root = EnvironmentSearchScope.parse();
      final provider = _Both(id)
        ..files = Stream.value(
          EnvironmentScopedFileDiscoveryResult(
            scope: root,
            files: result(['a.dart', '~/b.dart'], limit: 2, capped: true),
          ),
        )
        ..lines = Stream.value(
          EnvironmentExternalContentSearchResult(
            scope: scope,
            content: hits(
              [line(3, path: 'pkg/lib/a'), line(1, path: 'pkg/lib/b')],
              limit: 2,
              capped: true,
            ),
          ),
        );
      final host = _host(provider);
      final found = await host
          .discoverScopedFiles(id, discovery(root, '**'))
          .single;
      expect(found.files.truncated, isTrue);
      expect(found.files.paths, ['a.dart', '~/b.dart']);
      final received = await host.searchExternalContent(id, search()).single;
      expect(received.content.truncated, isTrue);
      expect(received.content.matches.map((m) => m.lineNumber), [3, 1]);
    });

    test(
      'optional support is independent; no broader or substitute operation',
      () async {
        const unavailable = environmentSearchUnavailableCode;
        const noFiles = environmentScopedFileDiscoveryUnavailableCode;
        const noContent = environmentExternalContentSearchUnavailableCode;
        for (final (provider, fileError, contentError) in [
          (_Provider(), unavailable, unavailable),
          (_Search(), noFiles, noContent),
          (_ScopedDiscovery(id), null, noContent),
          (_Both(id), null, null),
        ]) {
          final host = _host(provider);
          if (provider is _ScopedDiscovery) {
            provider.files = Stream.value(emptyFiles);
          }
          if (provider is _Both) provider.lines = Stream.value(emptyContent);
          final files = host.discoverScopedFiles(id, discovery()).single;
          if (fileError == null) {
            final found = await files;
            expect(found.files.paths, isEmpty);
            expect(found.files.complete, isTrue);
          } else {
            await expectLater(files, throwsA(failure(fileError)));
          }
          final lines = host.searchExternalContent(id, search()).single;
          if (contentError == null) {
            final found = await lines;
            expect(found.content.matches, isEmpty);
            expect(found.content.complete, isTrue);
          } else {
            await expectLater(lines, throwsA(failure(contentError)));
          }
          if (provider is _Both) expect(provider.searches, hasLength(1));
          if (provider is _ScopedDiscovery) {
            expect(provider.discoveries, hasLength(1));
          }
          if (provider is _Search) expect(provider.observed, isNull);
          expect(provider.unexpectedCalls, 0);
        }
      },
    );

    test(
      'providers check live binding and profile on listen, with no retry',
      () async {
        for (final code in [
          'environment_not_live',
          environmentSearchProfileChangedCode,
        ]) {
          final provider = _Both(id);
          final host = _host(provider);
          expect((await host.describeSearch(id)).profileId, profile);
          provider.observed = null;
          final files = host.discoverScopedFiles(id, discovery());
          final lines = host.searchExternalContent(id, search());
          if (code == 'environment_not_live') {
            provider.live = EnvironmentId('other');
          } else {
            provider.profile = _profile(id: 'new:2');
          }
          for (final stream in [files, lines]) {
            await expectLater(stream.single, throwsA(failure(code)));
          }
          expect(provider.discoveries, hasLength(1));
          expect(provider.searches, hasLength(1));
          expect(provider.observed, isNull);
          expect(provider.unexpectedCalls, 0);
        }
      },
    );

    const wireScope = {'origin': 'home', 'path': 'pkg/lib'};
    test(
      'dispatcher rejects malformed scopes, selectors and invalid requests before execution',
      () async {
        final provider = _Both(id);
        final dispatcher = EnvironmentProviderServiceDispatcher(
          EnvironmentProviderServiceAdapter(provider),
        );
        addTearDown(dispatcher.close);
        final channel = _Channel(dispatcher);
        for (final method in [
          environmentProviderServiceDiscoverScopedFilesId,
          environmentProviderServiceSearchExternalContentId,
        ]) {
          final external =
              method == environmentProviderServiceSearchExternalContentId;
          final valid = <String, Object?>{
            'scope': wireScope,
            'pattern': external ? 'x' : '*.dart',
            'expectedProfileId': profile,
            'includeIgnored': false,
            'limit': 2,
            if (external) 'context': 1,
          };
          for (final invalid in [
            for (final key in valid.keys) {...valid}..remove(key),
            {...valid, 'allowed': true},
            {...valid, 'environmentId': 'other'},
            {...valid, 'expectedProfileId': 'bad token'},
            {...valid, 'includeIgnored': 'true'},
            {...valid, 'limit': 0},
            {...valid, 'limit': 101},
            for (final radius in [
              null,
              true,
              1.0,
              '1',
              -1,
              6,
              if (!external) 0,
            ])
              {...valid, 'context': radius},
            for (final pattern in [
              '',
              'a' * 513,
              '\x00',
              '\ud800',
              if (external) 'a\nb' else ...['/a', '../*', r'C:\*'],
            ])
              {...valid, 'pattern': pattern},
            for (final bad in <Object?>[
              null,
              {},
              {'path': ''},
              {'origin': 'home'},
              {...wireScope, 'origin': 'unknown'},
              {...wireScope, 'home': '/home/other'},
              if (external) {'origin': 'workspace', 'path': '~/sdk'},
              for (final path in [
                null,
                '/',
                '.',
                'x//y',
                'x/.',
                'x/..',
                'x/',
                '\x00',
                '\ud800',
                'é' * 2049,
              ])
                {...wireScope, 'path': path},
            ])
              {...valid, 'scope': bad},
          ]) {
            await expectLater(
              channel.stream(method, {
                'environmentId': id.value,
                'request': invalid,
              }).toList(),
              throwsA(
                isA<AdeleRemoteFailure>().having(
                  (e) => e.code,
                  'code',
                  'invalid_request',
                ),
              ),
            );
          }
        }
        expect(provider.discoveries, isEmpty);
        expect(provider.searches, isEmpty);
        expect(provider.observed, isNull);
        expect(provider.unexpectedCalls, 0);
      },
    );

    GeneratedEnvironmentProvider forged(Map<String, Object?> item) =>
        GeneratedEnvironmentProvider(
          providerId: _Provider().providerId,
          service: EnvironmentProviderServiceClient(_MalformedChannel(item)),
        );

    test(
      'even empty wire results require the exact scope, limit and coverage',
      () async {
        for (final field in ['files', 'content']) {
          final empty = <String, Object?>{
            if (field == 'content') ..._noContext,
            'limit': 2,
            'coverage': 'complete',
            (field == 'files' ? 'paths' : 'matches'): [],
          };
          for (final item in [
            {field: empty},
            for (final bad in [
              {'path': 'pkg/lib'},
              {...wireScope, 'origin': 'unknown'},
              {...wireScope, 'origin': 'filesystemRoot'},
              {...wireScope, 'origin': 'workspace'},
              {...wireScope, 'path': 'pkg//lib'},
              {...wireScope, 'path': 'pkg'},
            ])
              {'scope': bad, field: empty},
            for (final bad in [
              {...empty, 'limit': 1},
              {...empty, 'coverage': 'matchLimit'},
              if (field == 'content') ...[
                {...empty, 'context': 1},
                for (final key in _noContext.keys) {...empty}..remove(key),
              ],
            ])
              {'scope': wireScope, field: bad},
          ]) {
            final host = forged(item);
            await expectLater(
              field == 'files'
                  ? host.discoverScopedFiles(id, discovery())
                  : host.searchExternalContent(id, search()),
              protocolError,
            );
          }
        }
      },
    );

    test(
      'wire paths stay inside complete components and one scope kind',
      () async {
        const fields = {'coverage': 'complete', 'limit': 2};
        for (final paths in [
          ['pkg/lib'],
          ['pkg/lib2/a'],
          ['a'],
          ['pkg/lib/../x'],
          ['pkg/lib/a', 'pkg/lib/a'],
          ['pkg/lib/b', 'pkg/lib/a'],
        ]) {
          final host = forged({
            'scope': wireScope,
            'files': {...fields, 'paths': paths},
          });
          await expectLater(
            host.discoverScopedFiles(id, discovery()),
            protocolError,
          );
        }
        Map<String, Object> match(String path, int n) => {
          'path': path,
          'lineNumber': n,
          'snippet': 'x',
        };
        for (final matches in [
          [match('pkg/lib2/a', 1)],
          [match('a', 1)],
          [match('pkg/lib', 1), match('pkg/lib/a', 2)],
          [match('pkg/lib/a', 0)],
          [match('pkg/lib/a', 2), match('pkg/lib/a', 1)],
          [match('pkg/lib/a', 1), match('pkg/lib/a', 1)],
          [
            {...match('pkg/lib', 1), 'snippet': 'x' * 501},
          ],
        ]) {
          final host = forged({
            'scope': wireScope,
            'content': {...fields, ..._noContext, 'matches': matches},
          });
          await expectLater(
            host.searchExternalContent(id, search()),
            protocolError,
          );
        }
        expect(() => scope.fileAddress('pkg/lib2/a'), throwsFormatException);
        expect(
          () => search(EnvironmentSearchScope.parse('./~/sdk')),
          throwsFormatException,
        );
      },
    );

    test(
      'no result on missing or duplicate data or a late provider failure',
      () async {
        final provider = _Both(id);
        final host = _host(provider);
        for (final count in [0, 2]) {
          provider.files = Stream.fromIterable(List.filled(count, emptyFiles));
          provider.lines = Stream.fromIterable(
            List.filled(count, emptyContent),
          );
          await expectLater(
            host.discoverScopedFiles(id, discovery()),
            protocolError,
          );
          await expectLater(
            host.searchExternalContent(id, search()),
            protocolError,
          );
        }
        for (final code in [
          'scope_not_found',
          'unsafe_scope',
          environmentSearchUnavailableCode,
        ]) {
          final error = EnvironmentFailure(
            code: code,
            message: 'Rejected.',
            details: {'reason': code},
          );
          Stream<T> failed<T>(T item) async* {
            if (code == environmentSearchUnavailableCode) yield item;
            throw error;
          }

          provider.files = failed(emptyFiles);
          provider.lines = failed(emptyContent);
          for (final stream in [
            host.discoverScopedFiles(id, discovery()),
            host.searchExternalContent(id, search()),
          ]) {
            await expectLater(
              stream,
              emitsInOrder([
                emitsError(
                  isA<EnvironmentFailure>()
                      .having((e) => e.code, 'code', code)
                      .having((e) => e.details, 'details', error.details),
                ),
                emitsDone,
              ]),
            );
          }
        }
        expect(provider.discoveries, hasLength(5));
        expect(provider.searches, hasLength(5));
        expect(provider.observed, isNull);
        expect(provider.unexpectedCalls, 0);
      },
    );

    test(
      'cancels only the selected subscription before its first item',
      () async {
        final filesOpen = Completer<void>();
        final linesOpen = Completer<void>();
        final files = StreamController<EnvironmentScopedFileDiscoveryResult>(
          onListen: filesOpen.complete,
        );
        final lines = StreamController<EnvironmentExternalContentSearchResult>(
          onListen: linesOpen.complete,
        );
        final host = _host(
          _Both(id)
            ..files = files.stream
            ..lines = lines.stream,
        );
        final first = host
            .discoverScopedFiles(id, discovery())
            .listen((_) => fail('Late file'));
        final second = host
            .searchExternalContent(id, search())
            .listen((_) => fail('Late line'));
        await Future.wait([filesOpen.future, linesOpen.future]);
        await first.cancel();
        expect(files.hasListener, isFalse);
        expect(lines.hasListener, isTrue);
        await second.cancel();
        expect(lines.hasListener, isFalse);
        await files.close();
        await lines.close();
      },
    );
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
        _MalformedChannel({
          'coverage': 'complete',
          'limit': 100,
          if (field == 'matches') ..._noContext,
          field: items,
        }),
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
            ..._noContext,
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
            ).searchContent(id.value, 'p', 'x', '', false, 2, 0),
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
            {...valid, 'context': 0},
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
              'scope',
              'origin',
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
          environmentProviderServiceDiscoverScopedFilesId,
          environmentProviderServiceSearchExternalContentId,
          'authorizedEnvironmentSearch.discoverScopedFiles',
          'authorizedEnvironmentSearch.searchExternalContent',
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

  group('generated authorized single searches', () {
    late _SingleSearch service;
    late _Channel discovery;
    late _Channel content;
    late AuthorizedEnvironmentSingleFileDiscoveryServiceClient files;
    late AuthorizedEnvironmentSingleContentSearchServiceClient lines;

    setUp(() {
      service = _SingleSearch();
      discovery = _Channel(
        AuthorizedEnvironmentSingleFileDiscoveryServiceDispatcher(service),
      );
      content = _Channel(
        AuthorizedEnvironmentSingleContentSearchServiceDispatcher(service),
      );
      addTearDown(discovery.dispatcher.close);
      addTearDown(content.dispatcher.close);
      files = AuthorizedEnvironmentSingleFileDiscoveryServiceClient(discovery);
      lines = AuthorizedEnvironmentSingleContentSearchServiceClient(content);
    });

    test(
      'empty discovery open preserves origin-relative paths and cap',
      () async {
        final found = result(
          ['pkg/a b.dart', 'pkg/é.dart'],
          limit: 2,
          capped: true,
        );
        service.files = Stream.value(found);
        final stream = files.discoverAuthorizedFiles();
        expect(discovery.payload, isNull);
        final received = await stream.single;
        expect(
          discovery.method,
          'authorizedEnvironmentSingleFileDiscovery.discoverAuthorizedFiles',
        );
        expect(discovery.payload, isEmpty);
        expect(service.calls, 1);
        expect(received, isNot(same(found)));
        expect(received.paths, found.paths);
        expect(received.limit, 2);
        expect(received.coverage, EnvironmentFileDiscoveryCoverage.matchLimit);
        expect(() => received.paths.clear(), throwsUnsupportedError);
      },
    );

    test('empty content open preserves matching lines and coverage', () async {
      final found = hits(
        [line(7, snippet: '  café\t')],
        limit: 1,
        context: 1,
        contextLines: [neighbor(0, 6)],
      );
      service.content = Stream.value(found);
      final stream = lines.searchAuthorizedContent();
      expect(content.payload, isNull);
      final received = await stream.single;
      expect(
        content.method,
        'authorizedEnvironmentSingleContentSearch.searchAuthorizedContent',
      );
      expect(content.payload, isEmpty);
      expect(received.context, 1);
      expect(received.contextLines.single.snippet, 'near');
      expect(service.calls, 1);
      expect(received, isNot(same(found)));
      expect(received.limit, 1);
      expect(received.coverage, EnvironmentContentSearchCoverage.complete);
      final match = received.matches.single;
      expect(match, isNot(same(found.matches.single)));
      expect(
        (match.path, match.lineNumber, match.snippet),
        ('a b/\né', 7, '  café\t'),
      );
      expect(() => received.matches.clear(), throwsUnsupportedError);
    });

    test(
      'maximal escaped paths, rows and text fit provider and reverse frames',
      () async {
        // Each one-byte control expands to six JSON bytes. Use distinct paths
        // with a shared long scope so the external provider echoes that too.
        final directory = '\x01' * 4093;
        final scope = EnvironmentSearchScope.parse('~/$directory');
        const number = 1000000000000000000;
        final found = hits(
          [
            for (var i = 0; i < 100; i++)
              line(
                number,
                path:
                    '$directory/${String.fromCharCodes([14 + i ~/ 10, 14 + i % 10])}',
                snippet: '\x01' * 50,
              ),
          ],
          context: 5,
          contextLines: [
            for (var i = 0; i < 100; i++)
              for (var n = -5; n <= 5; n++)
                if (n != 0) neighbor(i, number + n, '\x01' * 45),
          ],
        );
        final provider = _Both(id)
          ..content = Stream.value(found)
          ..lines = Stream.value(
            EnvironmentExternalContentSearchResult(
              scope: scope,
              content: found,
            ),
          );
        final channel = _Channel(
          EnvironmentProviderServiceDispatcher(
            EnvironmentProviderServiceAdapter(provider),
          ),
        );
        addTearDown(channel.dispatcher.close);
        final client = EnvironmentProviderServiceClient(channel);
        void checkFrame(String name, _Channel channel, {bool reverse = false}) {
          final frame = adeleSnapshotJsonMap({
            'protocolVersion': 1,
            'kind': reverse ? 'hostStreamItem' : 'streamItem',
            'requestId': 1,
            'pluginId': reverse
                ? 'dev.adele.plugin.search-tools'
                : 'dev.adele.plugin.git',
            if (reverse) 'generation': 1,
            'payload': channel.item,
          }, maxNodes: adelePluginBackendJsonMaxNodes);
          final bytes = utf8.encode(jsonEncode(frame));
          expect(bytes.length, lessThan(8 * 1024 * 1024), reason: name);
        }

        final received = await client
            .searchContent(
              id.value,
              _profile().profileId,
              'x',
              directory,
              false,
              100,
              5,
            )
            .single;
        expect(received.contextLines, hasLength(1000));
        expect(channel.payload!['context'], 5);
        checkFrame('workspace', channel);
        final external = await client
            .searchExternalContent(
              id.value,
              EnvironmentExternalContentSearchRequest(
                expectedProfileId: _profile().profileId,
                scope: scope,
                pattern: 'x',
                includeIgnored: false,
                limit: 100,
                context: 5,
              ),
            )
            .single;
        expect(external.content.contextLines, hasLength(1000));
        checkFrame('external', channel);
        service.content = Stream.value(external.content);
        expect(
          (await lines.searchAuthorizedContent().single).contextLines,
          hasLength(1000),
        );
        checkFrame('reverse', content, reverse: true);
      },
    );

    test('rejects extra fields and other methods before use', () async {
      const discover =
          authorizedEnvironmentSingleFileDiscoveryServiceDiscoverAuthorizedFilesId;
      const search =
          authorizedEnvironmentSingleContentSearchServiceSearchAuthorizedContentId;
      for (final (channel, method, other) in [
        (discovery, discover, search),
        (content, search, discover),
      ]) {
        Future<void> reject(
          String name,
          Map<String, Object?> payload,
          String code,
        ) => expectLater(
          channel.stream(name, payload).toList(),
          throwsA(
            isA<AdeleRemoteFailure>().having((e) => e.code, 'code', code),
          ),
          reason: '$name $payload',
        );

        for (final payload in [
          {'request': <String, Object?>{}},
          {
            'scope': {'origin': 'home', 'path': 'pkg'},
          },
          {'origin': 'home'},
          {'path': 'pkg'},
          {'relativePath': 'pkg'},
          {'pattern': '*'},
          {'expectedProfileId': 'other'},
          {'includeIgnored': true},
          {'limit': 1},
          {'context': 0},
          {'sessionId': 'other'},
          {'environmentId': 'other'},
          {'providerId': 'other'},
          {'hostInvocationContext': 'other'},
          {'extra': null},
        ]) {
          await reject(method, payload, 'invalid_request');
        }
        for (final wrong in [
          other,
          authorizedEnvironmentSearchServiceDiscoverFilesId,
          authorizedEnvironmentSearchServiceSearchContentId,
          environmentProviderServiceDiscoverScopedFilesId,
          environmentProviderServiceSearchExternalContentId,
          authorizedEnvironmentExternalFileReadServiceReadExternalFileId,
        ]) {
          await reject(wrong, {}, 'unknown_method');
        }
      }
      expect(service.calls, 0);
    });

    test('both streams reconstruct declared EnvironmentFailure', () async {
      const failure = EnvironmentFailure(
        code: environmentSearchProfileChangedCode,
        message: 'Profile changed.',
        details: {'expectedProfileId': 'captured:1'},
      );
      final declared = emitsInOrder([
        emitsError(
          allOf(
            isNot(same(failure)),
            isA<EnvironmentFailure>()
                .having((e) => e.code, 'code', failure.code)
                .having((e) => e.message, 'message', failure.message)
                .having((e) => e.details, 'details', failure.details),
          ),
        ),
        emitsDone,
      ]);
      service.files = Stream.error(failure);
      await expectLater(files.discoverAuthorizedFiles(), declared);
      service.content = Stream.error(failure);
      await expectLater(lines.searchAuthorizedContent(), declared);
      expect(service.calls, 2);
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
  int unexpectedCalls = 0;

  @override
  ProviderId get providerId => ProviderId('dev.adele.environment.fixture');

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls++;
    throw UnsupportedError('Unexpected provider operation.');
  }
}

final class _Search extends _Provider implements EnvironmentSearchProvider {
  EnvironmentSearchProfile profile = _profile();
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

final class _ScopedDiscovery extends _Search
    implements EnvironmentScopedFileDiscoveryProvider {
  _ScopedDiscovery(this.live);

  EnvironmentId live;
  final discoveries =
      <(EnvironmentId, EnvironmentScopedFileDiscoveryRequest)>[];
  late Stream<EnvironmentScopedFileDiscoveryResult> files;

  void checkBinding(EnvironmentId id, String expected) {
    if (id != live || expected != profile.profileId) {
      throw EnvironmentFailure(
        code: id != live
            ? 'environment_not_live'
            : environmentSearchProfileChangedCode,
        message: 'Changed binding.',
        details: {},
      );
    }
  }

  @override
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    EnvironmentId environmentId,
    EnvironmentScopedFileDiscoveryRequest request,
  ) {
    discoveries.add((environmentId, request));
    checkBinding(environmentId, request.expectedProfileId);
    return files;
  }
}

final class _Both extends _ScopedDiscovery
    implements EnvironmentExternalContentSearchProvider {
  _Both(super.live);

  final searches = <(EnvironmentId, EnvironmentExternalContentSearchRequest)>[];
  late Stream<EnvironmentExternalContentSearchResult> lines;

  @override
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    EnvironmentId environmentId,
    EnvironmentExternalContentSearchRequest request,
  ) {
    searches.add((environmentId, request));
    checkBinding(environmentId, request.expectedProfileId);
    return lines;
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

final class _SingleSearch
    implements
        AuthorizedEnvironmentSingleFileDiscoveryService,
        AuthorizedEnvironmentSingleContentSearchService {
  int calls = 0;
  late Stream<EnvironmentFileDiscoveryResult> files;
  late Stream<EnvironmentContentSearchResult> content;

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverAuthorizedFiles() {
    calls++;
    return files;
  }

  @override
  Stream<EnvironmentContentSearchResult> searchAuthorizedContent() {
    calls++;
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
  Object? item;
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
              item = frame['payload'];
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
      ..._noContext,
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
