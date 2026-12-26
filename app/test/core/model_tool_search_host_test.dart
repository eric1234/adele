import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../support/model_tool_host_fixture.dart';

const _absent = EnvironmentFailure(
  code: environmentSearchUnavailableCode,
  message: 'No compatible search.',
  details: {'reason': 'missing'},
);
const _changed = ModelToolSearchProvider.changed;
const _transport = PluginConnectionClosed('Lost provider connection.');
const _bound = Duration(seconds: 2);

SessionModelToolHostContext _context(ModelToolHostFixture fixture) =>
    SessionModelToolHostContext(
      sessionId: fixture.sessionId,
      environmentRuntime: fixture.runtime,
    );

void main() {
  final files = EnvironmentFileDiscoveryRequest(
    expectedProfileId: 'first',
    pattern: '**/[ab]*.dart',
    includeIgnored: true,
  );
  final content = EnvironmentContentSearchRequest(
    expectedProfileId: 'first',
    pattern: r'\b(alpha|beta)\b',
    relativePath: 'lib/[literal] *',
    includeIgnored: true,
    limit: 1,
  );
  final paths = EnvironmentFileDiscoveryResult(
    limit: files.limit,
    paths: List.generate(
      environmentFileDiscoveryLimit,
      (i) => 'a${i.toString().padLeft(3, '0')}.dart',
    ),
    coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
  );
  final lines = EnvironmentContentSearchResult(
    limit: content.limit,
    context: 0,
    contextIncomplete: false,
    contextLines: const [],
    matches: [
      EnvironmentContentMatch(
        path: '${content.relativePath}/a.dart',
        lineNumber: 7,
        snippet: 'beta',
      ),
    ],
    coverage: EnvironmentContentSearchCoverage.complete,
  );

  test('absence is explicit, without traversal or command fallback', () async {
    final fixture = await createModelToolHostFixture();
    final context = _context(fixture);
    final description = await context
        .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>();
    final search = await context
        .requireHostService<AuthorizedEnvironmentSearchFacet>();
    final unavailable = throwsA(
      isA<EnvironmentFailure>().having(
        (e) => e.code,
        'code',
        environmentSearchUnavailableCode,
      ),
    );
    await expectLater(description.describeSearch(), unavailable);
    await expectLater(search.discoverFiles(files).single, unavailable);
    await expectLater(search.searchContent(content).single, unavailable);
    expect(fixture.provider.fileEnvironmentIds, isEmpty);
    expect(fixture.provider.directoryEnvironmentIds, isEmpty);
    expect(fixture.provider.processEnvironmentIds, isEmpty);
    final read = await context
        .requireHostService<AuthorizedEnvironmentFileReadFacet>();
    expect((await read.readFile('source')).text, fixture.provider.sourceText);
  });

  group('captured search', () {
    late ModelToolSearchProvider provider;
    late ModelToolHostFixture fixture;
    late SessionModelToolHostContext context;
    late AuthorizedEnvironmentSearchDescriptionFacet description;
    late AuthorizedEnvironmentSearchFacet search;
    setUp(() async {
      provider = ModelToolSearchProvider();
      fixture = await createModelToolHostFixture(selectedProvider: provider);
      context = _context(fixture);
      final pending = context
          .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>();
      final first = context
          .requireHostService<AuthorizedEnvironmentSearchFacet>();
      search = await context
          .requireHostService<AuthorizedEnvironmentSearchFacet>();
      expect(await first, same(search));
      description = await pending;
    });

    test('coherent, inert capture gives separate narrow views', () async {
      expect(
        await context
            .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>(),
        same(description),
      );
      expect(description, isNot(isA<AuthorizedEnvironmentSearchFacet>()));
      expect(search, isNot(isA<AuthorizedEnvironmentSearchDescriptionFacet>()));
      for (final facet in <AuthorizedEnvironmentAuthority>[
        description,
        search,
      ]) {
        expect(facet, isNot(isA<AuthorizedEnvironmentFileSystem>()));
        expect(facet, isNot(isA<AuthorizedEnvironmentProcessFacet>()));
        expect(facet, isNot(isA<AuthorizedEnvironmentShellDescriptionFacet>()));
        expect(facet, isNot(isA<AuthorizedEnvironmentShellFacet>()));
        expect(
          facet,
          isNot(isA<AuthorizedEnvironmentBufferedProcessService>()),
        );
        expect(facet, isNot(isA<EnvironmentBufferedProcessProvider>()));
        expect(facet, isNot(isA<EnvironmentTerminalProvider>()));
        expect(facet, isNot(isA<EnvironmentProvider>()));
        expect(facet, isNot(isA<EnvironmentSearchProvider>()));
      }
      await expectLater(
        context.requireHostService<EnvironmentProvider>(),
        throwsStateError,
      );
      final facets = <AuthorizedEnvironmentAuthority>[
        description,
        search,
        await context.requireHostService<AuthorizedEnvironmentAuthority>(),
        await context.requireHostService<AuthorizedEnvironmentFileReadFacet>(),
        await context
            .requireHostService<AuthorizedEnvironmentFileMutationFacet>(),
        await context.requireHostService<AuthorizedEnvironmentProcessFacet>(),
        await context.requireHostService<AuthorizedEnvironmentShellFacet>(),
      ];
      for (final facet in facets) {
        expect(facet.sessionId, fixture.sessionId);
        expect(facet.environmentId, fixture.environmentId);
        expect(facet.validateBinding, returnsNormally);
      }
      expect(provider.descriptions, isEmpty);
      expect(provider.requests, isEmpty);
      expect(provider.restoreCount, 0);
      await fixture.registration.close();
      for (final facet in facets) {
        expect(
          facet.validateBinding,
          throwsA(isA<AuthorizedEnvironmentBindingStale>()),
        );
      }
    });

    test(
      'parameterized search refuses context before provider access',
      () async {
        final request = EnvironmentContentSearchRequest(
          expectedProfileId: content.expectedProfileId,
          pattern: content.pattern,
          relativePath: content.relativePath,
          context: 1,
        );
        final stream = search.searchContent(request);
        expect(provider.requests, isEmpty);
        await expectLater(stream.single, throwsStateError);
        expect(provider.requests, isEmpty);
        expect(provider.descriptions, isEmpty);
        expect(provider.fileEnvironmentIds, isEmpty);
      },
    );

    test('parameterized search cannot publish unsolicited context', () async {
      provider.content = Stream.value(
        EnvironmentContentSearchResult(
          matches: lines.matches,
          coverage: lines.coverage,
          limit: content.limit,
          context: 1,
          contextIncomplete: false,
          contextLines: [
            EnvironmentContentContextLine(
              matchIndex: 0,
              lineNumber: 6,
              snippet: 'before',
            ),
          ],
        ),
      );
      await expectLater(
        search.searchContent(content),
        emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
      );
      expect(provider.requests, [content]);
    });

    test('a result for another limit fails before publication', () async {
      provider.files = Stream.value(
        EnvironmentFileDiscoveryResult(
          paths: ['a.dart'],
          coverage: EnvironmentFileDiscoveryCoverage.complete,
          limit: 2,
        ),
      );
      provider.content = Stream.value(
        EnvironmentContentSearchResult(
          matches: lines.matches,
          coverage: EnvironmentContentSearchCoverage.complete,
          limit: 2,
          context: 0,
          contextIncomplete: false,
          contextLines: const [],
        ),
      );
      for (final stream in [
        search.discoverFiles(files),
        search.searchContent(content),
      ]) {
        await expectLater(
          stream,
          emitsInOrder([emitsError(isA<AdeleProtocolException>()), emitsDone]),
        );
      }
    });

    test('fresh observations never rewrite requests or retry drift', () async {
      final first = await description.describeSearch();
      expect(first, same(provider.profile));
      provider.profile = _profile('next');
      expect(await description.describeSearch(), same(provider.profile));
      expect(first.profileId, files.expectedProfileId);
      await expectLater(
        search.discoverFiles(files).single,
        throwsA(same(_changed)),
      );
      await expectLater(
        search.searchContent(content).single,
        throwsA(same(_changed)),
      );
      expect(provider.descriptions, [
        fixture.environmentId,
        fixture.environmentId,
      ]);
      expect(provider.requests, [files, content]);
      expect(provider.processEnvironmentIds, isEmpty);
      expect(provider.directoryEnvironmentIds, isEmpty);
      expect(provider.fileEnvironmentIds, isEmpty);
    });

    test(
      'live discovery preserves declared, protocol and transport failures',
      () async {
        for (final error in <Object>[
          _absent,
          const AdeleProtocolException('Malformed profile'),
          _transport,
          StateError('Unexpected'),
        ]) {
          provider.description = Future.error(error);
          await expectLater(description.describeSearch(), throwsA(same(error)));
        }
        provider.description = Future.error(
          ProviderEndpointUnavailable(fixture.providerId),
        );
        await expectLater(
          description.describeSearch(),
          throwsA(isA<AuthorizedEnvironmentBindingUnavailable>()),
        );
      },
    );

    for (final retired in [true, false]) {
      final invalidation = retired ? 'retirement' : 'endpoint loss';
      final invalid = retired
          ? isA<AuthorizedEnvironmentBindingStale>()
          : isA<AuthorizedEnvironmentBindingUnavailable>();
      for (final outcome in <Object?>[null, _absent, _transport]) {
        test(
          'discovery fences ${outcome?.runtimeType ?? 'success'} after $invalidation',
          () async {
            final held = Completer<EnvironmentSearchProfile>();
            provider.description = held.future;
            final pending = expectLater(
              description.describeSearch(),
              throwsA(invalid),
            );
            expect(provider.descriptions, [fixture.environmentId]);
            if (retired) {
              await fixture.registration.close();
            } else {
              fixture.endpoint.available = false;
            }
            if (outcome == null) {
              held.complete(provider.profile);
            } else {
              held.completeError(outcome);
            }
            await pending;
            await expectLater(description.describeSearch(), throwsA(invalid));
            await expectLater(
              search.discoverFiles(files).single,
              throwsA(invalid),
            );
            expect(provider.descriptions, hasLength(1));
            expect(provider.requests, isEmpty);
          },
        );
      }
    }

    test(
      'observers, deferred operations and retained facets never migrate',
      () async {
        final deferred = search.searchContent(content);
        var notified = 0;
        final detach = search.onRetire(() => notified++);
        final removed = search.onRetire(() => fail('Detached observer'));
        removed();
        removed();
        await fixture.registration.close();
        expect(notified, 1);
        detach();
        detach();
        final replacement = ModelToolSearchProvider()
          ..files = Stream.value(paths);
        final registration = fixture.registry.register(
          provider: ProviderDescriptor(
            id: fixture.providerId,
            capability: environmentProviderCapability,
            pluginId: 'dev.adele.plugin.host-test',
            displayName: 'Replacement',
            serviceId: environmentProviderServiceId,
          ),
          endpoint: ModelToolHostEndpoint(replacement),
        );
        addTearDown(registration.close);
        final fresh = _context(fixture);
        final read = fresh
            .requireHostService<AuthorizedEnvironmentFileReadFacet>();
        final next = await fresh
            .requireHostService<AuthorizedEnvironmentSearchFacet>();
        final observed = await fresh
            .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>();
        expect(await observed.describeSearch(), same(replacement.profile));
        expect(await next.discoverFiles(files).single, same(paths));
        await (await read).readFile('source');
        expect(replacement.restoreCount, 1);
        expect(replacement.fileEnvironmentIds, [fixture.environmentId]);
        expect(
          await context.requireHostService<AuthorizedEnvironmentSearchFacet>(),
          same(search),
        );
        final stale = throwsA(isA<AuthorizedEnvironmentBindingStale>());
        expect(() => search.onRetire(() {}), stale);
        await expectLater(deferred.single, stale);
        await expectLater(description.describeSearch(), stale);
        expect(provider.requests, isEmpty);
        expect(provider.descriptions, isEmpty);
        expect(replacement.requests, [files]);
        expect(replacement.descriptions, [fixture.environmentId]);
        await registration.close();
        expect(notified, 1);
      },
    );

    void exercise<T extends Object>(
      String name,
      Object request,
      T result,
      Stream<T> Function() open,
      void Function(Stream<T>) respond,
    ) {
      group(name, () {
        StreamController<T> hold({FutureOr<void> Function()? onCancel}) {
          final producer = StreamController<T>(sync: true, onCancel: onCancel);
          respond(producer.stream);
          addTearDown(producer.close);
          return producer;
        }

        test(
          'one listen forwards exact request; clean EOF releases the result',
          () async {
            final producer = hold();
            final stream = open();
            expect(provider.requests, isEmpty);
            final results = <T>[];
            final subscription = stream.listen(results.add);
            final done = subscription.asFuture<void>();
            expect(() => stream.listen((_) {}), throwsStateError);
            expect(provider.requests.single, same(request));
            expect(provider.environments, [fixture.environmentId]);
            expect(provider.descriptions, isEmpty);
            subscription.pause();
            expect(producer.isPaused, isTrue);
            subscription.resume();
            expect(producer.isPaused, isFalse);
            producer.add(result);
            expect(results, isEmpty);
            await producer.close();
            await done;
            expect(results.single, same(result));
          },
        );

        test('retirement during stream creation prevents the listen', () async {
          provider.beforeReturn = () => unawaited(fixture.registration.close());
          final producer = StreamController<T>(
            onListen: () => fail('Started after retirement'),
          );
          respond(producer.stream);
          await expectLater(
            open().single,
            throwsA(isA<AuthorizedEnvironmentBindingStale>()),
          );
          unawaited(producer.close());
        });

        for (final count in [0, 2]) {
          test('rejects $count results without leaking data', () async {
            respond(Stream.fromIterable(List.filled(count, result)));
            await expectLater(
              open(),
              emitsInOrder([
                emitsError(isA<AdeleProtocolException>()),
                emitsDone,
              ]),
            );
          });
        }

        for (final failure in [_absent, _transport]) {
          test(
            'late ${failure.runtimeType} invalidates a provisional result',
            () async {
              final producer = hold();
              final pending = expectLater(
                open(),
                emitsInOrder([emitsError(same(failure)), emitsDone]),
              );
              producer.add(result);
              producer.addError(failure);
              await pending;
              expect(producer.hasListener, isFalse);
            },
          );
        }

        for (final failure in [false, true]) {
          test(
            'endpoint loss fences ${failure ? 'domain error' : 'clean EOF'}',
            () async {
              final producer = hold();
              final pending = expectLater(
                open(),
                emitsInOrder([
                  emitsError(isA<AuthorizedEnvironmentBindingUnavailable>()),
                  emitsDone,
                ]),
              );
              producer.add(result);
              fixture.endpoint.available = false;
              if (failure) producer.addError(_changed);
              await producer.close();
              await pending;
            },
          );
        }

        for (final retired in [true, false]) {
          for (final stage in ['while idle', 'while paused', 'before EOF']) {
            test(
              '${retired ? 'retirement' : 'cancellation'} $stage cancels the subscription',
              () async {
                final cleanup = Completer<void>();
                var cancellations = 0;
                final producer = hold(
                  onCancel: () {
                    cancellations++;
                    return cleanup.future;
                  },
                );
                addTearDown(() {
                  if (!cleanup.isCompleted) cleanup.complete();
                });
                final errors = <Object>[];
                final done = Completer<void>();
                final sub = open().listen(
                  (_) => fail('Late result'),
                  onError: errors.add,
                  onDone: done.complete,
                );
                if (stage == 'while paused') {
                  sub.pause();
                  expect(producer.isPaused, isTrue);
                }
                if (stage == 'before EOF') producer.add(result);
                Future<void>? pending;
                if (retired) {
                  await fixture.registration.close();
                } else {
                  pending = sub.cancel();
                }
                expect(cancellations, 1);
                producer.add(result);
                if (retired) {
                  if (stage == 'while paused') sub.resume();
                  await done.future.timeout(_bound);
                  expect(errors, [isA<AuthorizedEnvironmentBindingStale>()]);
                }
                cleanup.complete();
                await pending;
                if (!retired) expect(errors, isEmpty);
                expect(cancellations, 1);
              },
            );
          }
        }

        for (final mode in ['delayed', 'throws', 'fails asynchronously']) {
          test('primary failure wins when producer cleanup $mode', () async {
            final cleanup = Completer<void>();
            var cancellations = 0;
            final producer = hold(
              onCancel: () {
                cancellations++;
                if (mode == 'throws') throw StateError('Cleanup');
                if (mode == 'fails asynchronously') {
                  return Future<void>.error(StateError('Cleanup'));
                }
                return cleanup.future;
              },
            );
            addTearDown(cleanup.complete);
            final pending = expectLater(
              open().single.timeout(_bound),
              throwsA(same(_changed)),
            );
            producer.addError(_changed);
            await pending;
            expect(cancellations, 1);
          });
        }
      });
    }

    exercise(
      'discoverFiles',
      files,
      paths,
      () => search.discoverFiles(files),
      (s) => provider.files = s,
    );
    exercise(
      'searchContent',
      content,
      lines,
      () => search.searchContent(content),
      (s) => provider.content = s,
    );
  });
}

EnvironmentSearchProfile _profile(String id) =>
    EnvironmentSearchProfile(profileId: id, engine: 'fixture', version: '1');
