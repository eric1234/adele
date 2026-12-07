import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

final _point = ExtensionPoint<_Contribution>('dev.adele.test.extensions');
final _capability = CapabilityKey(
  id: CapabilityId('dev.adele.test.capability'),
  majorVersion: 1,
);

void main() {
  late Directory directory;
  late PluginBackendHost host;
  late ExtensionRegistry extensions;
  late CapabilityRegistry capabilities;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp(
      'adele-extension-runtime-',
    );
    final script = File('${directory.path}/host.dart');
    await script.writeAsString(_hostScript);
    host = await PluginBackendHost.start(
      dartaotruntimeExecutable: Platform.resolvedExecutable,
      hostArtifactPath: script.path,
    );
    extensions = ExtensionRegistry();
    capabilities = CapabilityRegistry();
  });
  tearDown(() async {
    await host.close();
    await directory.delete(recursive: true);
  });

  Future<PluginBackendConnection> connect(
    Map<String, Object?> ready, {
    String pluginId = 'dev.adele.test.plugin',
    Map<String, AdeleBackendDispatcher> Function(PluginBackendConnection)?
    createInfrastructureServices,
  }) => host.startPlugin(
    pluginId: pluginId,
    artifactUri: Uri.file('/unused.aot'),
    arguments: [jsonEncode(ready)],
    createInfrastructureServices: createInfrastructureServices,
  );

  Future<PluginBackendActivation> activate(
    PluginBackendConnection connection,
  ) => PluginBackendActivation.registerAdvertised(
    connection: connection,
    capabilities: capabilities,
    extensions: extensions,
    adapters: RemoteExtensionAdapterRegistry([_Adapter()]),
  );

  test(
    'composite groups preserve exact backend ownership, declarations and siblings',
    () async {
      final connection = await connect({
        'capabilityExposures': [_capabilityExposure],
        'extensionExposures': [_exposure('sibling', 'default')],
      });
      final activation = await activate(connection);
      final extension = extensions.discover(_point).single;
      final original = capabilities.resolve(_capability);
      final initial = activation.adoptAdvertisedCapabilityGroup(
        expected: connection.capabilityExposures,
      );
      expect(
        capabilities.resolve(_capability).isSameRegistration(original),
        isTrue,
      );
      final changed = AdeleCapabilityExposure.fromReady({
        'capabilityExposures': [
          {
            ..._capabilityExposure,
            'configurationContext': 'fresh',
            'environmentBound': true,
            'environmentHostServices': ['read', 'bufferedProcess'],
          },
        ],
      });
      final input = changed.toList();
      final replacing = activation.replaceCapabilityGroup(
        expected: initial,
        exposures: input,
      );
      input.clear();
      final replacement = await replacing;
      final fresh = capabilities.resolve(_capability);
      expect(initial.isRetired, isTrue);
      expect(replacement.isRetired, isFalse);
      expect(fresh.isSameRegistration(original), isFalse);
      expect(activation.ownsProvider(fresh), isTrue);
      expect(activation.isEnvironmentBound(fresh), isTrue);
      for (final service in AdeleEnvironmentHostService.values) {
        expect(activation.allowsEnvironmentHostService(fresh, service), isTrue);
      }
      expect(extension.validate, returnsNormally);
      expect(connection.validateInfrastructureContext, returnsNormally);

      final peerConnection = await connect({}, pluginId: 'dev.adele.test.peer');
      final peer = await activate(peerConnection);
      final peerGroup = await peer.publishCapabilityGroup(
        exposures: AdeleCapabilityExposure.fromReady({
          'capabilityExposures': [
            {
              ..._capabilityExposure,
              'providerId': 'dev.adele.test.peer-provider',
            },
          ],
        }),
      );
      expect(
        () => peer.retireCapabilityGroup(replacement),
        throwsA(isA<InvalidProviderRegistration>()),
      );
      expect(
        () => activation.replaceCapabilityGroup(
          expected: peerGroup,
          exposures: changed,
        ),
        throwsA(isA<InvalidProviderRegistration>()),
      );
      await activation.retireCapabilityGroup(initial);
      expect(activation.ownsProvider(fresh), isTrue);
      Future<void>? reentrant;
      activation.onRetire(() {
        reentrant = activation.retire();
        expect(activation.retire(), same(reentrant));
        expect(replacement.isRetired, isTrue);
        expect(() => fresh.requestChannel, throwsA(isA<ProviderUnavailable>()));
        expect(
          () => activation.publishCapabilityGroup(exposures: changed),
          throwsA(isA<PluginConnectionClosed>()),
        );
      });
      final retiring = activation.retire();
      expect(retiring, same(reentrant));
      await retiring;
      await activation.retireCapabilityGroup(replacement);
      expect(peerGroup.isRetired, isFalse);
      expect(peer.ownsProvider(capabilities.resolve(_capability)), isTrue);
      await activation.close();
      await peer.close();
    },
  );

  test('omitted advertisements activate no extensions', () async {
    final connection = await connect({});
    final activation = await activate(connection);
    expect(connection.extensionExposures, isEmpty);
    expect(extensions.discover(_point), isEmpty);
    await activation.close();
  });

  test(
    'composite Environment opt-in validates exact owner and grants no services',
    () async {
      final ready = {
        'capabilityExposures': [
          {
            ..._capabilityExposure,
            'environmentBound': true,
            'environmentHostServices': ['bufferedProcess'],
          },
          {..._capabilityExposure, 'providerId': 'dev.adele.test.ordinary'},
        ],
        'extensionExposures': [_exposure('sibling', 'default')],
      };
      final connection = await connect(ready);
      final activation = await activate(connection);
      final bound = capabilities.resolve(
        _capability,
        providerId: ProviderId(_capabilityExposure['providerId']! as String),
      );
      final ordinary = capabilities.resolve(
        _capability,
        providerId: ProviderId('dev.adele.test.ordinary'),
      );
      final extension = extensions.discover(_point).single;
      expect(activation.isEnvironmentBound(bound), isTrue);
      expect(
        activation.allowsEnvironmentHostService(
          bound,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        isTrue,
      );
      expect(
        activation.allowsEnvironmentHostService(
          bound,
          AdeleEnvironmentHostService.read,
        ),
        isFalse,
      );
      expect(
        activation.allowsEnvironmentHostService(
          ordinary,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        isFalse,
      );
      expect(activation.isEnvironmentBound(ordinary), isFalse);
      expect(activation.associationFor(bound), isNull);
      final foreign = CapabilityRegistry();
      final registration = foreign.register(
        provider: bound.provider,
        endpoint: bound.endpointAs<AdeleRequestChannelEndpoint>(),
      );
      addTearDown(registration.close);
      expect(
        activation.isEnvironmentBound(foreign.resolve(_capability)),
        isFalse,
      );
      expect(
        activation.allowsEnvironmentHostService(
          foreign.resolve(_capability),
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        isFalse,
      );

      final token = await connection.request('infrastructureContext', {});
      for (final service in [
        'authorizedEnvironmentRead',
        'authorizedEnvironmentBufferedProcess',
      ]) {
        final denied =
            await bound.requestChannel.request('reverse', {
                  'contextKind': 'infrastructure',
                  'context': token,
                  'service': service,
                })
                as Map;
        expect(denied['ok'], isFalse);
        expect((denied['error'] as Map)['code'], 'service_unavailable');
      }

      await activation.retireProvider(bound);
      expect(
        () => activation.isEnvironmentBound(bound),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(
        () => activation.allowsEnvironmentHostService(
          bound,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(activation.ownsProvider(ordinary), isTrue);
      expect(extension.validate, returnsNormally);
      activation.onRetire(() {
        expect(
          () => activation.isEnvironmentBound(ordinary),
          throwsA(isA<PluginConnectionClosed>()),
        );
        expect(
          () => activation.allowsEnvironmentHostService(
            ordinary,
            AdeleEnvironmentHostService.bufferedProcess,
          ),
          throwsA(isA<PluginConnectionClosed>()),
        );
      });
      await activation.close();
      final replacement = await connect(ready);
      final next = await activate(replacement);
      final fresh = capabilities.resolve(
        _capability,
        providerId: bound.provider.id,
      );
      expect(next.isEnvironmentBound(fresh), isTrue);
      expect(
        next.allowsEnvironmentHostService(
          fresh,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        isTrue,
      );
      expect(
        () => activation.allowsEnvironmentHostService(
          fresh,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        throwsA(isA<PluginConnectionClosed>()),
      );
      expect(
        () => next.allowsEnvironmentHostService(
          bound,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        throwsA(isA<ProviderUnavailable>()),
      );
      expect(
        () => activation.isEnvironmentBound(fresh),
        throwsA(isA<PluginConnectionClosed>()),
      );
      expect(
        () => next.isEnvironmentBound(bound),
        throwsA(isA<ProviderUnavailable>()),
      );
      await activation.close();
      expect(next.isEnvironmentBound(fresh), isTrue);
      await next.close();
    },
  );

  group('generation infrastructure', () {
    Future<Map<String, Object?>> reverse(
      PluginBackendConnection connection, {
      String? token,
      String kind = 'infrastructure',
      String service = 'fixture',
      String? generation,
    }) async =>
        await connection.request('reverse', {
              'contextKind': kind,
              'context':
                  token ??
                  await connection.request('infrastructureContext', {}),
              'service': service,
              'generation': ?generation,
            })
            as Map<String, Object?>;

    void expectFailure(Map<String, Object?> response, String code) {
      expect(response['ok'], isFalse);
      expect((response['error'] as Map)['code'], code);
    }

    test(
      'revocation observers detach and run once on their exact grant',
      () async {
        var revocations = 0;
        var detachedCalls = 0;
        late void Function() detach;
        final connection = await connect(
          {},
          createInfrastructureServices: (owner) {
            detach = owner.onInfrastructureRevoked(() {
              revocations++;
              expect(
                owner.validateInfrastructureContext,
                throwsA(isA<PluginConnectionClosed>()),
              );
              expect(
                () => owner.onInfrastructureRevoked(() => revocations++),
                throwsA(isA<PluginConnectionClosed>()),
              );
              owner.revokeInfrastructureContext();
              detach();
              detach();
            });
            return {};
          },
        );
        final detachUnused = connection.onInfrastructureRevoked(
          () => detachedCalls++,
        );
        detachUnused();
        detachUnused();
        expect(revocations, 0);
        connection.revokeInfrastructureContext();
        expect(revocations, 1);
        expect(detachedCalls, 0);
        connection.revokeInfrastructureContext();
        await connection.close();
        expect(revocations, 1);
        final replacement = await connect({});
        var replacementRevocations = 0;
        replacement.onInfrastructureRevoked(() => replacementRevocations++);
        detach();
        detachUnused();
        connection.revokeInfrastructureContext();
        expect(replacementRevocations, 0);
        await replacement.close();
        expect(replacementRevocations, 1);
        expect(revocations, 1);
        expect(detachedCalls, 0);
      },
    );

    test(
      'factory captures exact connection with zero exposures and strict separate allowlists',
      () async {
        late PluginBackendConnection captured;
        final dispatcher = _HostDispatcher(() async => 'infrastructure');
        final services = <String, AdeleBackendDispatcher>{
          'fixture': dispatcher,
        };
        final connection = await connect(
          {},
          createInfrastructureServices: (owner) {
            captured = owner;
            return services;
          },
        );
        services.clear();
        expect(captured, same(connection));
        final activation = await activate(connection);
        expect(connection.capabilityExposures, isEmpty);
        expect(connection.extensionExposures, isEmpty);
        final token =
            await connection.request('infrastructureContext', {}) as String;
        expect(token, isNotEmpty);
        expect(connection.validateInfrastructureContext, returnsNormally);
        expect((await reverse(connection))['payload'], 'infrastructure');
        final invocation = connection.openHostInvocation({
          'operationOnly': _HostDispatcher(() async => 'operation'),
        });
        expectFailure(
          await reverse(connection, token: invocation.id),
          'host_infrastructure_unavailable',
        );
        expectFailure(
          await reverse(connection, token: token, kind: 'invocation'),
          'host_invocation_unavailable',
        );
        for (final service in [
          'operationOnly',
          'model',
          'tool',
          'environment',
          'execution',
        ]) {
          expectFailure(
            await reverse(connection, service: service),
            'service_unavailable',
          );
        }
        expectFailure(
          await reverse(connection, generation: 'foreign'),
          'host_infrastructure_unavailable',
        );
        final peer = await connect({}, pluginId: 'peer');
        final peerToken =
            await peer.request('infrastructureContext', {}) as String;
        expect(peerToken, isNotEmpty);
        expect(peerToken, isNot(token));
        expectFailure(
          await reverse(peer, token: token),
          'host_infrastructure_unavailable',
        );
        expectFailure(
          await reverse(connection, token: peerToken),
          'host_infrastructure_unavailable',
        );
        expectFailure(await reverse(peer), 'service_unavailable');
        invocation.close();
        expect((await reverse(connection))['payload'], 'infrastructure');
        await activation.retire();
        expect(connection.isClosed, isFalse);
        expectFailure(
          await reverse(connection, token: token),
          'host_infrastructure_unavailable',
        );
        await connection.close();
        final replacement = await connect(
          {},
          createInfrastructureServices: (_) => {'fixture': dispatcher},
        );
        expectFailure(
          await reverse(replacement, token: token),
          'host_infrastructure_unavailable',
        );
        expect((await reverse(replacement))['payload'], 'infrastructure');
        expect(
          connection.validateInfrastructureContext,
          throwsA(isA<PluginConnectionClosed>()),
        );
      },
    );

    test(
      'operation completion, duplicate registration failure and extension retirement retain infrastructure',
      () async {
        final connection = await connect(
          {
            'extensionExposures': [_exposure('first', 'default')],
          },
          createInfrastructureServices: (_) => {
            'fixture': _HostDispatcher(() async => 'live'),
          },
        );
        final activation = await PluginExtensionActivation.registerAdvertised(
          connection: connection,
          registry: extensions,
          adapters: RemoteExtensionAdapterRegistry([_Adapter()]),
        );
        final context = extensions.discover(_point).single.value.context;
        var revocations = 0;
        connection.onInfrastructureRevoked(() => revocations++);
        await context.invoke({}, (_) async {});
        expect((await reverse(connection))['payload'], 'live');
        await expectLater(
          PluginExtensionActivation.registerAdvertised(
            connection: connection,
            registry: extensions,
            adapters: RemoteExtensionAdapterRegistry([_Adapter()]),
          ),
          throwsA(isA<ExtensionRegistrationException>()),
        );
        expect(context.validate, returnsNormally);
        expect(connection.validateInfrastructureContext, returnsNormally);
        expect((await reverse(connection))['payload'], 'live');
        await activation.retire();
        expect(connection.validateInfrastructureContext, returnsNormally);
        expect((await reverse(connection))['payload'], 'live');
        expect(revocations, 0);
      },
    );

    test(
      'standalone extension close revokes before unresolved adapter cleanup',
      () async {
        final connection = await connect(
          {
            'extensionExposures': [_exposure('first', 'default')],
          },
          createInfrastructureServices: (_) => {
            'fixture': _HostDispatcher(() async => 'live'),
          },
        );
        final activation = await PluginExtensionActivation.registerAdvertised(
          connection: connection,
          registry: extensions,
          adapters: RemoteExtensionAdapterRegistry([_Adapter()]),
        );
        final cleanup = Completer<void>();
        addTearDown(() {
          if (!cleanup.isCompleted) cleanup.complete();
        });
        var cleanupStarted = false;
        var revocations = 0;
        connection.onInfrastructureRevoked(() {
          revocations++;
          expect(cleanupStarted, isFalse);
          expect(
            connection.validateInfrastructureContext,
            throwsA(isA<PluginConnectionClosed>()),
          );
        });
        extensions.discover(_point).single.value.context.onRetire(() {
          expect(revocations, 1);
          cleanupStarted = true;
          return cleanup.future;
        });
        expect((await reverse(connection))['payload'], 'live');
        final closing = activation.close();
        expect(revocations, 1);
        expect(cleanupStarted, isTrue);
        expect(connection.isClosed, isFalse);
        expect(
          connection.validateInfrastructureContext,
          throwsA(isA<PluginConnectionClosed>()),
        );
        expectFailure(
          await reverse(connection),
          'host_infrastructure_unavailable',
        );
        expect(cleanup.isCompleted, isFalse);
        expect(connection.isClosed, isFalse);
        cleanup.complete();
        await closing;
        expect(connection.isClosed, isTrue);
        expect(revocations, 1);
      },
    );

    test(
      'standalone partial extension rollback preserves the existing connection owner and infrastructure',
      () async {
        final connection = await connect(
          {
            'capabilityExposures': [_capabilityExposure],
            'extensionExposures': [
              _exposure('first', 'default'),
              {..._exposure('bad', 'default'), 'metadata': <String, Object?>{}},
            ],
          },
          createInfrastructureServices: (_) => {
            'fixture': _HostDispatcher(() async => 'live'),
          },
        );
        final existing = await PluginCapabilityActivation.registerAdvertised(
          connection: connection,
          registry: capabilities,
        );
        final retained = capabilities.resolve(_capability);
        final entered = Completer<void>();
        final cleanup = Completer<void>();
        addTearDown(() {
          if (!cleanup.isCompleted) cleanup.complete();
        });
        final failed = PluginExtensionActivation.registerAdvertised(
          connection: connection,
          registry: extensions,
          adapters: RemoteExtensionAdapterRegistry([
            _Adapter(
              onCreate: (context) {
                context.onRetire(() {
                  entered.complete();
                  return cleanup.future;
                });
              },
            ),
          ]),
        );
        final check = expectLater(
          failed,
          throwsA(isA<ExtensionContractException>()),
        );
        await entered.future;
        expect(connection.validateInfrastructureContext, returnsNormally);
        expect((await reverse(connection))['payload'], 'live');
        expect(existing.owns(retained), isTrue);
        expect(extensions.discover(_point), isEmpty);
        cleanup.complete();
        await check;
        expect(connection.isClosed, isFalse);
        expect(existing.owns(retained), isTrue);
        expect(await retained.requestChannel.request('echo', {}), {
          'configurationContext': 'default',
          'serviceId': 'testService',
        });
        expect((await reverse(connection))['payload'], 'live');
        await existing.retire();
        expect(connection.validateInfrastructureContext, returnsNormally);
      },
    );

    test(
      'composite capability rollback revokes before registration cleanup yields',
      () async {
        final connection = await connect({
          'capabilityExposures': [_capabilityExposure],
        });
        await PluginCapabilityActivation.registerAdvertised(
          connection: connection,
          registry: capabilities,
        );
        final failed = activate(connection);
        final check = expectLater(
          failed,
          throwsA(isA<DuplicateProviderRegistration>()),
        );
        expect(connection.isClosed, isFalse);
        expect(
          connection.validateInfrastructureContext,
          throwsA(isA<PluginConnectionClosed>()),
        );
        await check;
        expect(connection.isClosed, isTrue);
      },
    );

    for (final action in [
      'revoke',
      'retire',
      'close',
      'stop',
      'failure',
      'host-close',
      'host-force-close',
      'host-exit',
    ]) {
      test(
        '$action settles pending infrastructure independently of service cleanup',
        () async {
          final release = Completer<Object?>();
          final dispatcher = _HostDispatcher(() => release.future);
          final connection = await connect(
            {},
            createInfrastructureServices: (_) => {'fixture': dispatcher},
          );
          final activation = await activate(connection);
          final observerFailure = StateError('Observer failed');
          final observerErrors = <Object>[];
          late Zone registrationZone;
          Zone? callbackZone;
          runZonedGuarded(() {
            registrationZone = Zone.current;
            connection.onInfrastructureRevoked(() {
              callbackZone = Zone.current;
              throw observerFailure;
            });
          }, (error, _) => observerErrors.add(error));
          var revocations = 0;
          var terminationObserved = false;
          unawaited(
            connection.terminated.then((_) => terminationObserved = true),
          );
          connection.onInfrastructureRevoked(() {
            revocations++;
            expect(terminationObserved, isFalse);
            expect(release.isCompleted, isFalse);
            expect(dispatcher.closed, isFalse);
            expect(
              connection.validateInfrastructureContext,
              throwsA(isA<PluginConnectionClosed>()),
            );
          });
          final pending = reverse(connection);
          final settled = pending.then<Object>(
            (value) => value,
            onError: (Object error) => error,
          );
          await dispatcher.entered.future;
          switch (action) {
            case 'revoke':
              connection.revokeInfrastructureContext();
              expect(revocations, 1);
            case 'retire':
              final retiring = activation.retire();
              expect(revocations, 1);
              expect(
                connection.validateInfrastructureContext,
                throwsA(isA<PluginConnectionClosed>()),
              );
              await retiring;
            case 'close':
              final closing = connection.close();
              expect(revocations, 1);
              expect(
                connection.validateInfrastructureContext,
                throwsA(isA<PluginConnectionClosed>()),
              );
              await closing;
            case 'stop':
              final stopping = host.stopPlugin(connection.pluginId);
              expect(revocations, 1);
              await stopping;
            case 'failure':
              await expectLater(
                connection.request('terminate', {}),
                throwsA(isA<PluginRemoteFailure>()),
              );
            case 'host-close':
            case 'host-force-close':
              final closing = host.close(graceful: action == 'host-close');
              expect(revocations, 1);
              expect(
                connection.validateInfrastructureContext,
                throwsA(isA<PluginConnectionClosed>()),
              );
              await closing;
            case 'host-exit':
              expect(Process.killPid(host.processId), isTrue);
              await host.terminated;
          }
          expect(revocations, 1);
          expect(callbackZone, same(registrationZone));
          expect(observerErrors, [same(observerFailure)]);
          expect(
            () => connection.onInfrastructureRevoked(() => revocations++),
            throwsA(isA<PluginConnectionClosed>()),
          );
          final result = await settled.timeout(const Duration(seconds: 1));
          if (action == 'revoke' || action == 'retire') {
            expectFailure(
              result as Map<String, Object?>,
              'host_infrastructure_unavailable',
            );
          }
          expect(
            connection.validateInfrastructureContext,
            throwsA(isA<PluginConnectionClosed>()),
          );
          expect(dispatcher.closed, isFalse);
          release.complete('late');
          await dispatcher.settled.future;
          if (!connection.isClosed) {
            expect(await connection.request('hostResponseCount', {}), 1);
          }
          connection.revokeInfrastructureContext();
          await connection.close();
          expect(revocations, 1);
          expect(observerErrors, [same(observerFailure)]);
          expect(dispatcher.closed, isFalse);
        },
      );
    }

    test(
      'retirement revokes before cleanup and rejects previously queued service entry',
      () async {
        final release = Completer<void>();
        final queued = Completer<void>();
        var admitted = 0;
        var effects = 0;
        Future<void> serial = Future.value();
        final connection = await connect(
          {
            'extensionExposures': [_exposure('first', 'default')],
          },
          createInfrastructureServices: (owner) => {
            'fixture': _HostDispatcher(() {
              if (++admitted == 2) queued.complete();
              // Generated dispatchers likewise serialize calls admitted before revoke.
              return serial = serial.then((_) async {
                owner.validateInfrastructureContext();
                effects++;
                await release.future;
              });
            }),
          },
        );
        final activation = await activate(connection);
        final cleanup = Completer<void>();
        var revocations = 0;
        connection.onInfrastructureRevoked(() => revocations++);
        extensions.discover(_point).single.value.context.onRetire(() {
          expect(revocations, 1);
          expect(
            connection.validateInfrastructureContext,
            throwsA(isA<PluginConnectionClosed>()),
          );
          return cleanup.future;
        });
        final first = reverse(connection);
        final second = reverse(connection);
        await queued.future;
        final retiring = activation.retire();
        expect(revocations, 1);
        expect(connection.isClosed, isFalse);
        expect(
          connection.validateInfrastructureContext,
          throwsA(isA<PluginConnectionClosed>()),
        );
        expectFailure(await first, 'host_infrastructure_unavailable');
        expectFailure(await second, 'host_infrastructure_unavailable');
        release.complete();
        await expectLater(serial, throwsA(isA<PluginConnectionClosed>()));
        expect(effects, 1);
        cleanup.complete();
        await retiring;
        expect(revocations, 1);
      },
    );

    test(
      'activation rollback revokes before partial extension cleanup waits',
      () async {
        final connection = await connect({
          'extensionExposures': [
            _exposure('first', 'default'),
            {..._exposure('bad', 'default'), 'metadata': <String, Object?>{}},
          ],
        });
        final entered = Completer<void>();
        final cleanup = Completer<void>();
        var revocations = 0;
        connection.onInfrastructureRevoked(() => revocations++);
        final failed = PluginBackendActivation.registerAdvertised(
          connection: connection,
          capabilities: capabilities,
          extensions: extensions,
          adapters: RemoteExtensionAdapterRegistry([
            _Adapter(
              onCreate: (context) {
                context.onRetire(() {
                  expect(revocations, 1);
                  expect(
                    connection.validateInfrastructureContext,
                    throwsA(isA<PluginConnectionClosed>()),
                  );
                  entered.complete();
                  return cleanup.future;
                });
              },
            ),
          ]),
        );
        final check = expectLater(
          failed,
          throwsA(isA<ExtensionContractException>()),
        );
        await entered.future;
        expect(connection.isClosed, isFalse);
        expectFailure(
          await reverse(connection),
          'host_infrastructure_unavailable',
        );
        cleanup.complete();
        await check;
        expect(connection.isClosed, isTrue);
        expect(revocations, 1);
      },
    );

    test(
      'factory, invalid allowlist, early revocation, and readiness failure revoke captured connection',
      () async {
        for (final failure in [
          'factory',
          'allowlist',
          'revocation',
          'readiness',
        ]) {
          late PluginBackendConnection captured;
          var revocations = 0;
          await expectLater(
            connect(
              failure == 'readiness' ? {'extensionExposures': null} : {},
              createInfrastructureServices: (owner) {
                captured = owner;
                owner.onInfrastructureRevoked(() {
                  revocations++;
                  expect(
                    owner.validateInfrastructureContext,
                    throwsA(isA<PluginConnectionClosed>()),
                  );
                });
                if (failure == 'factory') throw StateError('Factory failed');
                if (failure == 'revocation') {
                  owner.revokeInfrastructureContext();
                }
                return failure == 'allowlist'
                    ? {'bad/service': _HostDispatcher(() async => null)}
                    : {};
              },
            ),
            throwsA(isA<Object>()),
          );
          expect(revocations, 1);
          expect(captured.isClosed, isTrue);
          expect(
            captured.validateInfrastructureContext,
            throwsA(isA<PluginConnectionClosed>()),
          );
          expect(
            () => captured.onInfrastructureRevoked(() => revocations++),
            throwsA(isA<PluginConnectionClosed>()),
          );
          captured.revokeInfrastructureContext();
          await captured.close();
          expect(revocations, 1);
        }
        final replacement = await connect({});
        expect(replacement.validateInfrastructureContext, returnsNormally);
      },
    );
  });

  test(
    'one generation can own capabilities and several remote extensions',
    () async {
      final connection = await connect({
        'capabilityExposures': [_capabilityExposure],
        'extensionExposures': [
          _exposure('first', 'one'),
          _exposure('second', 'two'),
        ],
      });
      final activation = await activate(connection);
      final provider = capabilities.resolve(_capability);
      final bindings = extensions.discover(_point);
      expect(provider.provider.pluginId, connection.pluginId);
      expect(bindings, hasLength(2));
      expect(await provider.requestChannel.request('echo', {}), {
        'configurationContext': 'default',
        'serviceId': 'testService',
      });
      expect(await bindings.last.value.call(), {
        'configurationContext': 'two',
        'serviceId': 'testService',
      });
      final retiring = activation.retire();
      expect(activation.retire(), same(retiring));
      await retiring;
      expect(capabilities.providersFor(_capability), isEmpty);
      expect(extensions.discover(_point), isEmpty);
      expect(
        () => provider.requestChannel,
        throwsA(isA<ProviderUnavailable>()),
      );
      for (final binding in bindings) {
        expect(binding.validate, throwsA(isA<StaleExtensionBinding>()));
      }
      expect(connection.isClosed, isFalse);
      await activation.close();
    },
  );

  test(
    'several exposures preserve order, data, and exact configured routes',
    () async {
      final first = _exposure('first', 'one');
      final second = _exposure('second', 'two');
      final connection = await connect({
        'extensionExposures': [first, second],
      });
      final activation = await activate(connection);
      expect(connection.extensionExposures.map((e) => e.toMap()), [
        first,
        second,
      ]);
      final bindings = extensions.discover(_point);
      expect(bindings.map((b) => b.id.value), [
        first['extensionId'],
        second['extensionId'],
      ]);
      expect(await bindings.last.value.call(), {
        'configurationContext': 'two',
        'serviceId': 'testService',
      });
      expect(
        () => connection.extensionExposures.first.metadata['label'] = 'changed',
        throwsUnsupportedError,
      );
      await activation.close();
    },
  );

  test(
    'composite observers cannot dispatch through either retained admission domain',
    () async {
      final connection = await connect({
        'capabilityExposures': [
          _capabilityExposure,
          {..._capabilityExposure, 'providerId': 'dev.adele.test.independent'},
        ],
        'extensionExposures': [
          _exposure('first', 'one'),
          _exposure('second', 'two'),
        ],
      });
      final activation = await activate(connection);
      final bindings = extensions.discover(_point);
      final contributions = bindings.map((binding) => binding.value).toList();
      final group = activation.adoptAdvertisedCapabilityGroup(
        expected: [connection.capabilityExposures.first],
      );
      final grouped = capabilities.resolve(
        _capability,
        providerId: ProviderId(_capabilityExposure['providerId']! as String),
      );
      final provider = capabilities.resolve(
        _capability,
        providerId: ProviderId('dev.adele.test.independent'),
      );
      Future<Object?>? permitted;
      grouped.onRetire(() {
        expect(bindings.first.validate, returnsNormally);
        expect(contributions.first.context.validate, returnsNormally);
        expect(() => provider.requestChannel, returnsNormally);
        permitted = contributions.first.call();
      });
      await activation.retireCapabilityGroup(group);
      await permitted;
      expect(await connection.request('echoRequestCount', {}), 1);

      final attempts = <Future<void>>[];
      final events = <String>[];
      final cleanup = Completer<void>();
      addTearDown(() {
        if (!cleanup.isCompleted) cleanup.complete();
      });
      final reentrant = <Future<void>>[];
      var providerRetired = false;
      void expectProviderAdmissionFenced() {
        attempts.add(
          expectLater(
            Future<Object?>.sync(
              () => provider.requestChannel.request('echo', {}),
            ),
            throwsA(isA<ProviderEndpointUnavailable>()),
          ),
        );
        // Admission stops before provider registration removal and notifications.
        expect(providerRetired, isFalse);
        expect(
          () => provider.requestChannel,
          throwsA(isA<ProviderEndpointUnavailable>()),
        );
        for (final contribution in contributions) {
          expect(
            contribution.context.validate,
            throwsA(isA<StaleExtensionBinding>()),
          );
        }
        reentrant.add(activation.retire());
      }

      connection.onInfrastructureRevoked(() {
        events.add('infrastructure');
        expectProviderAdmissionFenced();
      });
      for (var index = 0; index < bindings.length; index++) {
        bindings[index].onRetire(() {
          events.add('extension-$index');
          expectProviderAdmissionFenced();
        });
      }
      void expectExtensionsStale() {
        expect(extensions.discover(_point), isEmpty);
        for (var index = 0; index < bindings.length; index++) {
          expect(
            bindings[index].validate,
            throwsA(isA<StaleExtensionBinding>()),
          );
          expect(
            contributions[index].context.validate,
            throwsA(isA<StaleExtensionBinding>()),
          );
          expect(
            () => contributions[index].context.channel,
            throwsA(isA<StaleExtensionBinding>()),
          );
        }
      }

      provider.onRetire(() {
        providerRetired = true;
        events.add('provider');
        expectExtensionsStale();
        for (final contribution in contributions) {
          attempts.add(
            expectLater(
              contribution.call(),
              throwsA(isA<StaleExtensionBinding>()),
            ),
          );
        }
        reentrant.add(activation.retire());
      });
      activation.onRetire(() {
        events.add('generation');
        expectExtensionsStale();
        reentrant.add(activation.retire());
      });
      for (var index = 0; index < contributions.length; index++) {
        contributions[index].context.onRetire(() {
          events.add('cleanup-$index');
          expectExtensionsStale();
          expect(
            () => provider.requestChannel,
            throwsA(isA<ProviderUnavailable>()),
          );
          reentrant.add(activation.retire());
          return cleanup.future;
        });
      }
      final retiring = activation.retire();
      expect(events, [
        'infrastructure',
        'extension-1',
        'extension-0',
        'provider',
        'generation',
        'cleanup-0',
        'cleanup-1',
      ]);
      for (final pending in reentrant) {
        expect(pending, same(retiring));
      }
      await Future.wait(attempts);
      expect(await connection.request('echoRequestCount', {}), 1);
      expect(connection.isClosed, isFalse);
      expect(cleanup.isCompleted, isFalse);
      cleanup.complete();
      await retiring;
      await activation.close();
    },
  );

  test(
    'unknown adapters and invalid point metadata roll back capabilities and extensions',
    () async {
      for (final invalid in [
        {
          ..._exposure('bad', 'default'),
          'extensionPointId': 'dev.adele.unknown.point',
        },
        {
          ..._exposure('bad', 'default'),
          'metadata': {'failureMode': 'invented'},
        },
        _exposure('first', 'default'),
      ]) {
        final connection = await connect({
          'capabilityExposures': [_capabilityExposure],
          'extensionExposures': [_exposure('first', 'default'), invalid],
        });
        await expectLater(
          activate(connection),
          throwsA(
            anyOf(
              isA<ExtensionContractException>(),
              isA<ExtensionRegistrationException>(),
            ),
          ),
        );
        expect(connection.isClosed, isTrue);
        expect(extensions.discover(_point), isEmpty);
        expect(capabilities.providersFor(_capability), isEmpty);
        expect(host.isClosed, isFalse);
      }
      final healthy = await connect({
        'extensionExposures': [_exposure('healthy', 'default')],
      });
      await (await activate(healthy)).close();
    },
  );

  for (final failStop in [false, true]) {
    test(
      'activation failure survives capability rollback failure (stop failure=$failStop)',
      () async {
        final connection = await connect({
          'failStop': failStop,
          'capabilityExposures': [_capabilityExposure],
          'extensionExposures': [
            _exposure('first', 'default'),
            _exposure('bad', 'default'),
          ],
        });
        final primary = const ExtensionContractException('Adapter failed.');
        final primaryStack = StackTrace.current;
        final rollbackFailure = StateError('Capability observer failed.');
        final cleaned = <String>[];
        var observed = false;
        late ProviderBinding provider;
        late ExtensionBinding<_Contribution> extension;
        late RemoteExtensionContext retainedContext;
        connection.onInfrastructureRevoked(() {
          expect(
            () => provider.requestChannel,
            throwsA(isA<ProviderEndpointUnavailable>()),
          );
          expect(
            retainedContext.validate,
            throwsA(isA<StaleExtensionBinding>()),
          );
        });
        await PluginBackendActivation.registerAdvertised(
          connection: connection,
          capabilities: capabilities,
          extensions: extensions,
          adapters: RemoteExtensionAdapterRegistry([
            _Adapter(
              onCreate: (context) {
                final id = context.exposure.extensionId;
                context.onRetire(() async => cleaned.add(id));
                if (id == 'dev.adele.test.bad') {
                  extension = extensions.discover(_point).single;
                  Error.throwWithStackTrace(primary, primaryStack);
                }
                retainedContext = context;
                provider = capabilities.resolve(_capability);
                provider.onRetire(() {
                  observed = true;
                  throw rollbackFailure;
                });
              },
            ),
          ]),
        ).then<void>(
          (_) => fail('Activation unexpectedly succeeded.'),
          onError: (Object error, StackTrace stack) {
            expect(error, same(primary));
            expect(stack, same(primaryStack));
          },
        );
        expect(observed, isTrue);
        expect(cleaned, ['dev.adele.test.first', 'dev.adele.test.bad']);
        expect(extensions.discover(_point), isEmpty);
        expect(extension.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(capabilities.providersFor(_capability), isEmpty);
        expect(
          () => provider.requestChannel,
          throwsA(isA<ProviderUnavailable>()),
        );
        expect(connection.isClosed, isTrue);
        expect(host.isClosed, isFalse);
      },
    );

    test(
      'composite close preserves first observer failure after all cleanup (stop failure=$failStop)',
      () async {
        final connection = await connect({
          'failStop': failStop,
          'capabilityExposures': [
            for (final name in ['first', 'second', 'third'])
              {..._capabilityExposure, 'providerId': 'dev.adele.test.$name'},
          ],
          'extensionExposures': [
            _exposure('first', 'default'),
            _exposure('second', 'default'),
          ],
        });
        final activation = await activate(connection);
        final primary = StateError('First retirement observer failed.');
        final primaryStack = StackTrace.current;
        final retired = <ProviderId>[];
        final providers = [
          for (final descriptor in capabilities.providersFor(_capability))
            capabilities.resolve(_capability, providerId: descriptor.id),
        ];
        for (final provider in providers) {
          provider.onRetire(() {
            retired.add(provider.provider.id);
            if (provider == providers.last) {
              Error.throwWithStackTrace(primary, primaryStack);
            }
            throw StateError('Later retirement observer failed.');
          });
        }
        final bindings = extensions.discover(_point);
        final cleanup = Completer<void>();
        addTearDown(() {
          if (!cleanup.isCompleted) cleanup.complete();
        });
        final cleaned = <ExtensionId>[];
        for (final binding in bindings) {
          binding.value.context.onRetire(() async {
            await cleanup.future;
            cleaned.add(binding.id);
          });
        }
        final closing = activation.close().then<void>(
          (_) => fail('Close unexpectedly succeeded.'),
          onError: (Object error, StackTrace stack) {
            expect(error, same(primary));
            expect(stack, same(primaryStack));
          },
        );
        expect(connection.isClosed, isFalse);
        expect(
          connection.validateInfrastructureContext,
          throwsA(isA<PluginConnectionClosed>()),
        );
        cleanup.complete();
        await closing;
        expect(retired, providers.reversed.map((p) => p.provider.id));
        expect(cleaned, bindings.map((binding) => binding.id));
        expect(extensions.discover(_point), isEmpty);
        expect(capabilities.providersFor(_capability), isEmpty);
        for (final binding in bindings) {
          expect(binding.validate, throwsA(isA<StaleExtensionBinding>()));
        }
        for (final provider in providers) {
          expect(
            () => provider.requestChannel,
            throwsA(isA<ProviderUnavailable>()),
          );
        }
        expect(connection.isClosed, isTrue);
        expect(host.isClosed, isFalse);
        await expectLater(activation.retire(), throwsA(same(primary)));
      },
    );
  }

  test('composite close reports a sole connection failure', () async {
    final connection = await connect({'failStop': true});
    final activation = await activate(connection);
    await expectLater(
      activation.close(),
      throwsA(
        isA<PluginRemoteFailure>().having(
          (error) => error.code,
          'code',
          'fixture_stop_failed',
        ),
      ),
    );
    expect(connection.isClosed, isTrue);
    expect(host.isClosed, isFalse);
  });

  test('duplicate registration never retires an existing generation', () async {
    final first = await connect({
      'extensionExposures': [_exposure('first', 'default')],
    });
    final firstActivation = await activate(first);
    final retained = extensions.discover(_point).single;
    final second = await connect({
      'capabilityExposures': [_capabilityExposure],
      'extensionExposures': [
        _exposure('new', 'default'),
        _exposure('first', 'default'),
      ],
    }, pluginId: 'dev.adele.test.other');
    await expectLater(
      activate(second),
      throwsA(isA<ExtensionRegistrationException>()),
    );
    expect(extensions.discover(_point).single.id, retained.id);
    expect(retained.validate, returnsNormally);
    expect(await retained.value.call(), isA<Map<String, Object?>>());
    expect(capabilities.providersFor(_capability), isEmpty);
    await firstActivation.close();
  });

  test(
    'retirement stales exact binding and captured proxy without replacement retargeting',
    () async {
      final ready = {
        'extensionExposures': [_exposure('first', 'default')],
      };
      final first = await connect(ready);
      final activation = await activate(first);
      final old = extensions.discover(_point).single;
      final proxy = old.value;
      final settled = Completer<void>();
      final pending = proxy.hold(settled.future);
      final failed = expectLater(
        pending,
        throwsA(isA<StaleExtensionBinding>()),
      );
      await activation.retire();
      settled.complete();
      await failed;
      expect(old.validate, throwsA(isA<StaleExtensionBinding>()));
      await expectLater(proxy.call(), throwsA(isA<StaleExtensionBinding>()));
      await first.close();
      final replacement = await connect(ready);
      final next = await activate(replacement);
      await activation.close();
      expect(replacement.isClosed, isFalse);
      expect(old.validate, throwsA(isA<StaleExtensionBinding>()));
      expect(extensions.discover(_point).single.validate, returnsNormally);
      await next.close();
    },
  );

  test('connection termination retires registered extensions', () async {
    final connection = await connect({
      'extensionExposures': [_exposure('first', 'default')],
    });
    final activation = await activate(connection);
    final binding = extensions.discover(_point).single;
    await connection.close();
    await activation.retire();
    expect(binding.validate, throwsA(isA<StaleExtensionBinding>()));
    expect(extensions.discover(_point), isEmpty);
  });

  test(
    'origin lookup uses exact registrations across discovery and replacement',
    () async {
      final ready = {
        'extensionExposures': [_exposure('first', 'configured')],
      };
      final connection = await connect(ready);
      final first = await activate(connection);
      final retained = extensions.discover(_point).single;
      final rediscovered = extensions.discover(_point).single;
      final origin = first.extensionOrigin(retained)!;
      expect(first.extensionOrigin(rediscovered), same(origin));
      expect(origin.connection, same(connection));
      final foreign = ExtensionRegistry();
      foreign.register(point: _point, id: retained.id, value: retained.value);
      expect(first.extensionOrigin(foreign.discover(_point).single), isNull);
      await first.retire();
      // Re-registration on the very same connection is still another registration.
      final second = await activate(connection);
      final replacement = extensions.discover(_point).single;
      expect(first.extensionOrigin(replacement), isNull);
      expect(second.extensionOrigin(replacement), isNot(same(origin)));
      expect(
        () => second.extensionOrigin(retained),
        throwsA(isA<StaleExtensionBinding>()),
      );
      expect(origin.validate, throwsA(isA<StaleExtensionBinding>()));
      await first.retire();
      expect(second.extensionOrigin(replacement)!.validate, returnsNormally);
      await second.close();
    },
  );

  group('owning backend channel', () {
    late PluginBackendConnection connection;
    late PluginBackendActivation activation;
    late RemoteExtensionContext origin;
    late OwningBackendChannel channel;
    var presentationLive = true;

    const service = 'saved.slot';
    final descriptor = PreparedSettingsCredentialPresentation(
      extensionId: ExtensionId('dev.adele.test.slot'),
      library: 'package:fixture/view.dart',
      entrypoint: 'buildView',
      service: service,
      unary: ['inspect'],
      stream: ['watch'],
    );
    OwningBackendChannel saved(String recordId) =>
        OwningBackendChannel.credentialPresentation(
          connection: connection,
          descriptor: descriptor,
          recordId: ConfigurationRecordId(recordId),
          validateOwner: activation.validate,
          observeOwnerRetirement: activation.onRetire,
          validatePresentation: () {},
          validateSavedRecord: () {
            if (recordId == 'work' && !presentationLive) {
              throw StateError('Saved record retired.');
            }
          },
        );

    setUp(() async {
      connection = await connect({
        'extensionExposures': [_exposure('first', 'configured')],
      });
      activation = await activate(connection);
      origin = activation.extensionOrigin(extensions.discover(_point).single)!;
      presentationLive = true;
      channel = OwningBackendChannel(
        connection: connection,
        configurationContext: origin.configurationContext,
        backendServices: ['testService'],
        validateOwner: origin.validate,
        observeOwnerRetirement: activation.onRetire,
        validatePresentation: () {
          if (!presentationLive) throw StateError('Presentation retired.');
        },
      );
    });

    test(
      'credential presentation admits only the captured selector and wire method',
      () async {
        final work = saved('work');
        final personal = saved('personal');
        final selector = {'recordId': 'work'};
        final details = ['before'];
        final pending = work.request(service, '$service.inspect', {
          'record': selector,
          'detail': details,
        });
        selector['recordId'] = 'personal';
        details.clear();
        final response = await pending as Map;
        expect(response, {
          'configurationContext': 'default',
          'serviceId': service,
          'payload': {
            'record': {'recordId': 'work'},
            'detail': ['before'],
          },
        });
        expect(
          () => (response['payload'] as Map).clear(),
          throwsUnsupportedError,
        );
        final payload = {'record': selector};
        expect(
          (await personal.request(service, '$service.inspect', payload)
              as Map)['payload'],
          payload,
        );
        for (final invalid in <Map<String, Object?>>[
          payload,
          {},
          {'recordId': 'work'},
          for (final value in <Object?>[
            null,
            'work',
            [],
            <String, Object?>{},
            {'id': 'work'},
            {'recordId': true},
            for (final extra in [
              'collection',
              'type',
              'slot',
              'credentialRef',
              'revision',
              'recordType',
              'configurationContext',
            ])
              {'recordId': 'work', extra: 'private-selector'},
          ])
            {'record': value},
        ]) {
          await expectLater(
            work.request(service, '$service.inspect', invalid),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'fixed reason',
                'Invalid saved record selector.',
              ),
            ),
          );
        }
        final valid = {
          'record': {'recordId': 'work'},
        };
        for (final (route, method) in [
          ('unlisted', '$service.inspect'),
          (service, 'inspect'),
          (service, 'other.inspect'),
          (service, '$service.watch'),
          (service, '$service.change'),
          (service, 'shutdown'),
        ]) {
          await expectLater(
            work.request(route, method, valid),
            throwsStateError,
          );
        }
        for (final invalid in [
          double.infinity,
          List.filled(adelePluginBackendJsonMaxNodes, false),
        ]) {
          await expectLater(
            work.request(service, '$service.inspect', {
              ...valid,
              'detail': invalid,
            }),
            throwsFormatException,
          );
        }
        expect(await connection.request('requestCount', {}), 2);
        presentationLive = false;
        await expectLater(
          work.request(service, '$service.inspect', valid),
          throwsStateError,
        );
        await personal.request(service, '$service.inspect', payload);
        expect(await connection.request('requestCount', {}), 3);
        await expectLater(
          personal.request(service, '$service.inspect', {
            ...payload,
            'oversizedResponse': true,
          }),
          throwsFormatException,
        );
      },
    );

    test(
      'credential stream validates on listen and withdraws the exact subscription',
      () async {
        final work = saved('work');
        final record = {'recordId': 'work'};
        final payload = {'record': record, 'count': 3, 'value': 'first'};
        final lazy = work.stream(service, '$service.watch', payload);
        record['recordId'] = 'other';
        await expectLater(lazy, emitsError(isA<FormatException>()));
        record['recordId'] = 'work';
        for (final (route, method) in [
          (service, '$service.inspect'),
          (service, 'watch'),
          ('other', '$service.watch'),
        ]) {
          await expectLater(
            work.stream(route, method, payload),
            emitsError(isA<StateError>()),
          );
        }
        final stale = work.stream(service, '$service.watch', payload);
        presentationLive = false;
        await expectLater(stale, emitsError(isA<StateError>()));
        expect(
          (await connection.request('streamStats', {}) as Map)['opens'],
          0,
        );

        final personal = saved('personal');
        final first = Completer<Object?>();
        final done = Completer<void>();
        final errors = <Object>[];
        late StreamSubscription<Object?> sub;
        sub = personal
            .stream(service, '$service.watch', {
              ...payload,
              'record': {'recordId': 'personal'},
            })
            .listen(
              (event) {
                sub.pause();
                first.complete(event);
              },
              onError: errors.add,
              onDone: done.complete,
            );
        expect(await first.future, {
          'configurationContext': 'default',
          'serviceId': service,
          'value': 'first',
        });
        await activation.retire();
        await activate(connection);
        expect(await connection.request('streamStats', {}), {
          'opens': 1,
          'credits': 1,
          'cancels': 1,
        });
        sub.resume();
        await done.future;
        expect(errors, [isA<PluginConnectionClosed>()]);
        await expectLater(
          personal.request(service, '$service.inspect', {
            'record': {'recordId': 'personal'},
          }),
          throwsA(isA<PluginConnectionClosed>()),
        );
      },
    );

    test(
      'captures exact context, allowlist and immutable structured snapshots',
      () async {
        expect(await channel.request('testService', 'echo', {}), {
          'configurationContext': 'configured',
          'serviceId': 'testService',
        });
        final nested = <Object?>[
          {'text': 'before'},
          null,
          true,
          1,
          1.5,
        ];
        final pending = channel.request('testService', 'echoPayload', {
          'nested': nested,
        });
        nested.clear();
        final response = await pending as Map<String, Object?>;
        expect(response['nested'], [
          {'text': 'before'},
          null,
          true,
          1,
          1.5,
        ]);
        expect(() => response.clear(), throwsUnsupportedError);
        expect(
          () => (response['nested'] as List).clear(),
          throwsUnsupportedError,
        );
        expect(
          () => ((response['nested'] as List).first as Map).clear(),
          throwsUnsupportedError,
        );
        await expectLater(
          channel.request('unlisted', 'echo', {}),
          throwsStateError,
        );
        final empty = OwningBackendChannel(
          connection: connection,
          configurationContext: origin.configurationContext,
          backendServices: [],
          validateOwner: origin.validate,
          validatePresentation: () {},
        );
        await expectLater(
          empty.request('testService', 'echo', {}),
          throwsStateError,
        );
      },
    );

    test(
      'rejects non-data, cycles and nonfinite numbers before dispatch',
      () async {
        final cyclicList = <Object?>[];
        cyclicList.add(cyclicList);
        final cyclicMap = <String, Object?>{};
        cyclicMap['self'] = cyclicMap;
        final custom = _JsonPretender();
        for (final value in <Object?>[
          Object(),
          custom,
          () {},
          {1: 'not a string key'},
          <int>{1},
          double.nan,
          double.infinity,
          cyclicList,
          cyclicMap,
        ]) {
          await expectLater(
            channel.request('testService', 'echoPayload', {'value': value}),
            throwsFormatException,
          );
        }
        expect(custom.called, isFalse);
        await expectLater(
          channel.request('testService', 'nonfiniteResponse', {}),
          throwsFormatException,
        );
      },
    );

    for (final retireOwner in [false, true]) {
      test(
        'rejects late response after ${retireOwner ? 'owner' : 'presentation'} retirement',
        () async {
          final result = Completer<Object?>();
          final dispatcher = _HostDispatcher(() => result.future);
          final invocation = connection.openHostInvocation({
            'fixture': dispatcher,
          });
          final pending = channel.request('testService', 'reverse', {
            'context': invocation.id,
          });
          final check = expectLater(
            pending,
            throwsA(
              retireOwner ? isA<StaleExtensionBinding>() : isA<StateError>(),
            ),
          );
          await dispatcher.entered.future;
          if (retireOwner) {
            await activation.retire();
            await activate(connection);
          } else {
            presentationLive = false;
          }
          result.complete('late');
          await check;
          invocation.close();
          await expectLater(
            channel.request('testService', 'echo', {}),
            throwsA(
              retireOwner ? isA<StaleExtensionBinding>() : isA<StateError>(),
            ),
          );
        },
      );
    }

    test(
      'cannot use a foreign context or retarget the same plugin ID',
      () async {
        final other = await connect({}, pluginId: 'dev.adele.test.other');
        expect(
          () => OwningBackendChannel(
            connection: other,
            configurationContext: origin.configurationContext,
            backendServices: [],
            validateOwner: () {},
            validatePresentation: () {},
          ),
          throwsArgumentError,
        );
        await activation.close();
        final replacement = await connect({
          'extensionExposures': [_exposure('first', 'configured')],
        });
        await activate(replacement);
        await expectLater(
          channel.request('testService', 'echo', {}),
          throwsA(isA<StaleExtensionBinding>()),
        );
        expect(replacement.isClosed, isFalse);
      },
    );

    test(
      'stream listen is lazy and preserves exact route and snapshot',
      () async {
        final payload = <String, Object?>{'count': 2, 'value': 'before'};
        final stream = channel.stream('testService', 'owningEcho', payload);
        expect(await connection.request('streamStats', {}), {
          'opens': 0,
          'credits': 0,
          'cancels': 0,
        });
        payload['value'] = 'at-listen';
        final items = await stream.toList();
        expect(items, [
          {
            'value': 'at-listen',
            'configurationContext': 'configured',
            'serviceId': 'testService',
          },
          {
            'value': 'at-listen',
            'configurationContext': 'configured',
            'serviceId': 'testService',
          },
        ]);
        expect(() => (items.first as Map).clear(), throwsUnsupportedError);
        await expectLater(
          channel.stream('unlisted', 'owningEcho', {'count': 1}),
          emitsError(isA<StateError>()),
        );
        await expectLater(
          channel.stream('testService', 'owningEcho', {
            'count': 1,
            'value': Object(),
          }),
          emitsError(isA<FormatException>()),
        );
      },
    );

    test(
      'stream pause and cancel propagate existing transport credit',
      () async {
        final first = Completer<void>();
        late StreamSubscription<Object?> subscription;
        var count = 0;
        subscription = channel
            .stream('testService', 'owningEcho', {
              'count': 100,
              'value': 'item',
            })
            .listen((_) {
              count++;
              subscription.pause();
              if (!first.isCompleted) first.complete();
            });
        await first.future;
        final paused = await connection.request('streamStats', {}) as Map;
        expect(paused['credits'], 1);
        expect(count, 1);
        final resumed = Completer<void>();
        subscription.onData((_) {
          count++;
          subscription.pause();
          resumed.complete();
        });
        subscription.resume();
        await resumed.future;
        expect(count, 2);
        await subscription.cancel();
        final cancelled = await connection.request('streamStats', {}) as Map;
        expect(cancelled['cancels'], 1);
      },
    );

    for (final paused in [false, true]) {
      test(
        'owner retirement cancels ${paused ? 'paused' : 'idle'} stream without retargeting',
        () async {
          final errors = <Object>[];
          final done = Completer<void>();
          final subscription = channel
              .stream('testService', 'owningIdle', {'count': 10})
              .listen(
                (_) => fail('Late item'),
                onError: errors.add,
                onDone: done.complete,
              );
          if (paused) subscription.pause();
          await connection.request('streamStats', {});
          await activation.retire();
          await activate(connection);
          final stats = await connection.request('streamStats', {}) as Map;
          expect(stats['cancels'], 1);
          if (paused) subscription.resume();
          await done.future;
          expect(errors, hasLength(1));
          expect(errors.single, isA<PluginConnectionClosed>());
          await expectLater(
            channel.stream('testService', 'owningEcho', {'count': 1}),
            emitsError(isA<StaleExtensionBinding>()),
          );
        },
      );
    }

    test(
      'presentation liveness is validated on each stream delivery',
      () async {
        final first = Completer<void>();
        final errors = <Object>[];
        final done = Completer<void>();
        late StreamSubscription<Object?> subscription;
        subscription = channel
            .stream('testService', 'owningEcho', {'count': 3})
            .listen(
              (_) {
                subscription.pause();
                first.complete();
              },
              onError: errors.add,
              onDone: done.complete,
            );
        await first.future;
        presentationLive = false;
        subscription.resume();
        await done.future;
        expect(errors, hasLength(1));
        expect(errors.single, isA<StateError>());
        expect(
          (await connection.request('streamStats', {}) as Map)['cancels'],
          1,
        );
      },
    );
  });

  test(
    'owning stream retirement inside onData defers terminal delivery',
    () async {
      final connection = await connect({});
      final activation = await activate(connection);
      final channel = OwningBackendChannel(
        connection: connection,
        configurationContext: connection.defaultConfigurationContext,
        backendServices: ['testService'],
        validateOwner: activation.validate,
        validatePresentation: () {},
        observeOwnerRetirement: activation.onRetire,
      );
      final errors = <Object>[];
      var items = 0;
      final done = Completer<void>();
      channel
          .stream('testService', 'owningEcho', {'count': 3})
          .listen(
            (_) {
              items++;
              unawaited(activation.retire());
            },
            onError: errors.add,
            onDone: done.complete,
          );
      await done.future;
      expect(items, 1);
      expect(errors, [isA<PluginConnectionClosed>()]);
    },
  );

  test(
    'retirement revokes authority before draining adapter cleanup',
    () async {
      final connection = await connect({
        'extensionExposures': [_exposure('first', 'default')],
      });
      final activation = await activate(connection);
      final binding = extensions.discover(_point).single;
      final context = binding.value.context;
      final operationDone = Completer<void>();
      late PluginHostInvocation invocation;
      final operation = context.invoke({}, (opened) {
        invocation = opened;
        return operationDone.future;
      });
      final operationFailed = expectLater(
        operation,
        throwsA(isA<StaleExtensionBinding>()),
      );
      final cleanupDone = Completer<void>();
      var cleanups = 0;
      context.onRetire(() async {
        cleanups++;
        expect(invocation.isClosed, isTrue);
        expect(context.validate, throwsA(isA<StaleExtensionBinding>()));
        await cleanupDone.future;
      });
      final detach = context.onRetire(
        () async => fail('Detached cleanup ran.'),
      );
      detach();
      var retired = false;
      final retiring = activation.retire().then((_) => retired = true);
      expect(invocation.isClosed, isTrue);
      expect(binding.validate, throwsA(isA<StaleExtensionBinding>()));
      expect(cleanups, 1);
      expect(retired, isFalse);
      expect(() => context.onRetire(() async {}), throwsStateError);
      operationDone.complete();
      cleanupDone.complete();
      await operationFailed;
      await retiring;
      await activation.retire();
      expect(cleanups, 1);
      await activation.close();
    },
  );

  test(
    'adapter cleanup failure does not retain registrations or skip cleanup',
    () async {
      final connection = await connect({
        'extensionExposures': [_exposure('first', 'default')],
      });
      final activation = await activate(connection);
      final context = extensions.discover(_point).single.value.context;
      var cleaned = false;
      context.onRetire(() async => throw StateError('cleanup failed'));
      context.onRetire(() async => cleaned = true);
      await expectLater(activation.retire(), throwsStateError);
      expect(cleaned, isTrue);
      expect(extensions.discover(_point), isEmpty);
      await expectLater(activation.close(), throwsStateError);
      expect(connection.isClosed, isTrue);
    },
  );

  group('stream-scoped host invocations', () {
    late PluginBackendConnection connection;
    late PluginBackendActivation activation;
    late RemoteExtensionContext context;

    setUp(() async {
      connection = await connect({
        'extensionExposures': [_exposure('first', 'configured')],
      });
      activation = await activate(connection);
      context = extensions.discover(_point).single.value.context;
    });

    Future<Map<Object?, Object?>> reverse(
      PluginHostInvocation invocation, {
      PluginBackendConnection? caller,
      String service = 'fixture',
    }) async =>
        await (caller ?? connection).request('reverse', {
              'context': invocation.id,
              'service': service,
            })
            as Map<Object?, Object?>;

    void expectRevoked(Map<Object?, Object?> response) {
      expect(response['ok'], isFalse);
      expect((response['error'] as Map)['code'], 'host_invocation_unavailable');
    }

    test(
      'listen opens fresh authority for nested unary calls and exact route',
      () async {
        final dispatcher = _HostDispatcher(() async => 'host value');
        final invocations = <PluginHostInvocation>[];
        Stream<Object?> stream() =>
            context.invokeStream({'fixture': dispatcher}, (invocation) {
              invocations.add(invocation);
              return (context.channel as AdeleStreamChannel).stream('events', {
                'context': invocation.id,
                'count': 2,
              });
            });
        final retained = stream();
        expect(invocations, isEmpty);
        expect(dispatcher.calls, 0);
        final items = await retained.toList();
        expect(items, [
          for (var index = 0; index < 2; index++)
            {
              'value': 'host value',
              'configurationContext': 'configured',
              'serviceId': 'testService',
            },
        ]);
        expect(dispatcher.calls, 2);
        expect(invocations.single.isClosed, isTrue);
        expectRevoked(await reverse(invocations.single));
        expect(() => retained.listen((_) {}), throwsStateError);
        await stream().drain<void>();
        expect(invocations.last.id, isNot(invocations.first.id));
        expect(invocations.every((invocation) => invocation.isClosed), isTrue);
        expect(dispatcher.closed, isFalse);
      },
    );

    for (final paused in [false, true]) {
      test(
        'captured dependency invalidation cancels ${paused ? 'paused' : 'idle'} execution and revokes authority',
        () async {
          late void Function(Object) invalidate;
          late PluginHostInvocation invocation;
          var observations = 0;
          var detached = 0;
          var cancellations = 0;
          final failure = StateError('Captured binding retired');
          final source = StreamController<int>(
            sync: true,
            onCancel: () {
              expect(invocation.isClosed, isTrue);
              cancellations++;
            },
          );
          final stream = context.invokeStream<int>(
            {},
            (opened) {
              invocation = opened;
              return source.stream;
            },
            observeBindingInvalidation: (onInvalidate) {
              observations++;
              invalidate = onInvalidate;
              return () => detached++;
            },
          );
          expect(observations, 0);
          final errors = <Object>[];
          final done = Completer<void>();
          final subscription = stream.listen(
            (_) => fail('Unexpected item'),
            onError: errors.add,
            onDone: done.complete,
          );
          if (paused) subscription.pause();
          invalidate(failure);
          expect(invocation.isClosed, isTrue);
          expect(detached, 1);
          expect(cancellations, 1);
          if (paused) subscription.resume();
          await done.future.timeout(const Duration(seconds: 1));
          expect(errors, [same(failure)]);
          invalidate(StateError('Late invalidation'));
          await subscription.cancel();
          expect(detached, 1);
          expectRevoked(await reverse(invocation));
          await source.close();
          expect(
            await context.invokeStream({}, (_) => Stream.value(2)).single,
            2,
          );
        },
      );
    }

    test(
      'synchronous dependency invalidation admits no operation and detaches',
      () async {
        final failure = StateError('Already retired');
        var starts = 0;
        var detached = 0;
        final stream = context.invokeStream<int>(
          {},
          (_) {
            starts++;
            return Stream.value(1);
          },
          observeBindingInvalidation: (invalidate) {
            invalidate(failure);
            return () => detached++;
          },
        );
        await expectLater(
          stream,
          emitsInOrder([emitsError(same(failure)), emitsDone]),
        );
        expect(starts, 0);
        expect(detached, 1);
      },
    );

    for (final settlement in ['done', 'error', 'cancel', 'setup failure']) {
      test('dependency observer detaches on $settlement', () async {
        var detached = 0;
        final source = StreamController<int>();
        final errors = <Object>[];
        final done = Completer<void>();
        final subscription = context
            .invokeStream<int>(
              {},
              (_) {
                if (settlement == 'setup failure') throw StateError('setup');
                return source.stream;
              },
              observeBindingInvalidation: (_) =>
                  () => detached++,
            )
            .listen((_) {}, onError: errors.add, onDone: done.complete);
        switch (settlement) {
          case 'done':
            await source.close();
          case 'error':
            source.addError(StateError('source'));
          case 'cancel':
            await subscription.cancel();
        }
        if (settlement != 'cancel') await done.future;
        expect(detached, 1);
        await subscription.cancel();
        if (settlement == 'setup failure') {
          unawaited(source.close());
        } else {
          await source.close();
        }
      });
    }

    test(
      'retained subscription forwards pause and resume without losing authority',
      () async {
        final dispatcher = _HostDispatcher(() async => 'value');
        late PluginHostInvocation invocation;
        final source = StreamController<int>(sync: true);
        final events = <int>[];
        final done = Completer<void>();
        final subscription = context
            .invokeStream({'fixture': dispatcher}, (opened) {
              invocation = opened;
              return source.stream;
            })
            .listen(events.add, onDone: done.complete);
        source.add(1);
        subscription.pause();
        expect(source.isPaused, isTrue);
        source.add(2);
        expect(events, [1]);
        expect(invocation.isClosed, isFalse);
        expect((await reverse(invocation))['payload'], 'value');
        final denied = await reverse(invocation, service: 'unapproved');
        expect((denied['error'] as Map)['code'], 'service_unavailable');
        subscription.resume();
        await source.close();
        await done.future;
        expect(events, [1, 2]);
        expect(invocation.isClosed, isTrue);
        expectRevoked(await reverse(invocation));
      },
    );

    test(
      'pausing the consumer preserves transport credit backpressure',
      () async {
        final dispatcher = _HostDispatcher(() async => 'item');
        final first = Completer<void>();
        final done = Completer<void>();
        final events = <Object?>[];
        late PluginHostInvocation invocation;
        late StreamSubscription<Object?> subscription;
        subscription = context
            .invokeStream({'fixture': dispatcher}, (opened) {
              invocation = opened;
              return (context.channel as AdeleStreamChannel).stream('events', {
                'context': opened.id,
                'count': 3,
              });
            })
            .listen((item) {
              events.add(item);
              if (events.length == 1) {
                subscription.pause();
                first.complete();
              }
            }, onDone: done.complete);
        await first.future;
        // A round trip drains any already-sent credit without a timing assumption.
        await connection.request('echo', {});
        expect(dispatcher.calls, 1);
        expect(events, hasLength(1));
        expect(invocation.isClosed, isFalse);
        subscription.resume();
        await done.future;
        expect(events, hasLength(3));
        expect(dispatcher.calls, 3);
        expect(invocation.isClosed, isTrue);
      },
    );

    for (final cancelOnError in [false, true]) {
      test(
        'first error revokes and cancels with cancelOnError=$cancelOnError',
        () async {
          late PluginHostInvocation invocation;
          final primary = StateError('stream failed');
          final trace = StackTrace.current;
          var cancellations = 0;
          final source = StreamController<int>(
            sync: true,
            onCancel: () {
              expect(invocation.isClosed, isTrue);
              cancellations++;
            },
          );
          final errors = <Object>[];
          final traces = <StackTrace>[];
          final events = <int>[];
          final failed = Completer<void>();
          final subscription = context
              .invokeStream<int>({}, (opened) {
                invocation = opened;
                return source.stream;
              })
              .listen(
                events.add,
                onError: (Object error, StackTrace stack) {
                  errors.add(error);
                  traces.add(stack);
                  expect(invocation.isClosed, isTrue);
                  failed.complete();
                },
                cancelOnError: cancelOnError,
              );
          source.addError(primary, trace);
          source.add(99);
          await failed.future;
          await subscription.cancel();
          await source.close();
          expect(errors, [same(primary)]);
          expect(traces.single, same(trace));
          expect(events, isEmpty);
          expect(cancellations, 1);
          expectRevoked(await reverse(invocation));
        },
      );
    }

    test(
      'operation and listen setup failures revoke minted authority',
      () async {
        for (final listenFails in [false, true]) {
          late PluginHostInvocation invocation;
          final failure = StateError('setup failed');
          final stream = context.invokeStream<int>({}, (opened) {
            invocation = opened;
            if (!listenFails) throw failure;
            return AdeleLazyStream<int>((_, _, _, _) => throw failure);
          });
          await expectLater(
            stream,
            emitsInOrder([emitsError(same(failure)), emitsDone]),
          );
          expect(invocation.isClosed, isTrue);
          expectRevoked(await reverse(invocation));
        }
      },
    );

    test(
      'cleanup failure does not replace the terminal stream error',
      () async {
        late PluginHostInvocation invocation;
        final failure = StateError('primary failure');
        final source = StreamController<int>(
          onCancel: () => Future<void>.error(StateError('cleanup failed')),
        );
        final check = expectLater(
          context.invokeStream<int>({}, (opened) {
            invocation = opened;
            return source.stream;
          }),
          emitsInOrder([emitsError(same(failure)), emitsDone]),
        );
        source.addError(failure);
        await check;
        expect(invocation.isClosed, isTrue);
        await source.close();
      },
    );

    test(
      'explicit cancellation reports cleanup failure after revocation',
      () async {
        late PluginHostInvocation invocation;
        final failure = StateError('cleanup failed');
        final source = StreamController<int>(
          onCancel: () => Future<void>.error(failure),
        );
        final subscription = context
            .invokeStream<int>({}, (opened) {
              invocation = opened;
              return source.stream;
            })
            .listen((_) {});
        final cancelling = subscription.cancel();
        expect(invocation.isClosed, isTrue);
        await expectLater(cancelling, throwsA(same(failure)));
        expectRevoked(await reverse(invocation));
        await source.close();
      },
    );

    test(
      'hanging nested cleanup is bounded and preserves the primary failure',
      () async {
        for (final fails in [false, true]) {
          late PluginHostInvocation invocation;
          final cleanup = Completer<void>();
          final source = StreamController<int>(
            sync: true,
            onCancel: () => cleanup.future,
          );
          final primary = StateError('primary');
          final errors = <Object>[];
          final subscription = context
              .invokeStream<int>({}, (opened) {
                invocation = opened;
                return source.stream;
              })
              .listen((_) {}, onError: (Object error) => errors.add(error));
          if (fails) source.addError(primary);
          final cancelling = subscription.cancel();
          expect(invocation.isClosed, isTrue);
          if (fails) {
            await cancelling.timeout(const Duration(seconds: 3));
            expect(errors, [same(primary)]);
          } else {
            await expectLater(
              cancelling.timeout(const Duration(seconds: 3)),
              throwsA(isA<TimeoutException>()),
            );
          }
          cleanup.completeError(StateError('late cleanup error'));
          await source.close();
        }
      },
    );

    for (final lateFailure in [false, true]) {
      test(
        'cancellation settles pending unary before producer cleanup (late error=$lateFailure)',
        () async {
          final result = Completer<Object?>();
          final dispatcher = _HostDispatcher(() => result.future);
          late PluginHostInvocation invocation;
          final events = <Object?>[];
          final subscription = context
              .invokeStream({'fixture': dispatcher}, (opened) {
                invocation = opened;
                return (context.channel as AdeleStreamChannel).stream(
                  'events',
                  {'context': opened.id, 'count': 2},
                );
              })
              .listen(events.add);
          await dispatcher.entered.future;
          final cancelling = subscription.cancel();
          expect(invocation.isClosed, isTrue);
          await cancelling.timeout(const Duration(seconds: 1));
          expect(result.isCompleted, isFalse);
          expectRevoked(await reverse(invocation));
          final responses = await connection.request('hostResponseCount', {});
          if (lateFailure) {
            result.completeError(StateError('late host failure'));
          } else {
            result.complete('late host value');
          }
          await dispatcher.settled.future;
          expect(await connection.request('hostResponseCount', {}), responses);
          expect(events, isEmpty);
          expect(dispatcher.calls, 1);
          expect(dispatcher.closed, isFalse);
          expect(connection.isClosed, isFalse);
          expect(host.isClosed, isFalse);
        },
      );
    }

    for (final failStream in [false, true]) {
      test(
        'terminal settlement releases pending unary calls (error=$failStream)',
        () async {
          final result = Completer<Object?>();
          final dispatcher = _HostDispatcher(() => result.future);
          late PluginHostInvocation invocation;
          final source = StreamController<int>();
          final failure = StateError('stream failed');
          final check = expectLater(
            context.invokeStream({'fixture': dispatcher}, (opened) {
              invocation = opened;
              return source.stream;
            }),
            emitsInOrder([
              if (failStream) emitsError(same(failure)),
              emitsDone,
            ]),
          );
          final pending = reverse(invocation);
          await dispatcher.entered.future;
          if (failStream) source.addError(failure);
          await source.close();
          await check;
          expect(invocation.isClosed, isTrue);
          expectRevoked(await pending.timeout(const Duration(seconds: 1)));
          expect(result.isCompleted, isFalse);
          result.completeError(StateError('late host failure'));
          await dispatcher.settled.future;
          expect(connection.isClosed, isFalse);
        },
      );
    }

    test(
      'cancelling one scope preserves another scope and unrelated connection',
      () async {
        final other = await connect({
          'extensionExposures': [_exposure('other', 'other-route')],
        }, pluginId: 'dev.adele.test.other');
        await activate(other);
        final otherContext = extensions.discover(_point).last.value.context;
        final dispatcher = _HostDispatcher(() async => 'live');
        final invocations = <PluginHostInvocation>[];
        final sources = <StreamController<int>>[];
        final subscriptions = <StreamSubscription<int>>[];
        for (final owner in [context, context, otherContext]) {
          final source = StreamController<int>();
          sources.add(source);
          subscriptions.add(
            owner
                .invokeStream({'fixture': dispatcher}, (opened) {
                  invocations.add(opened);
                  return source.stream;
                })
                .listen((_) {}),
          );
        }
        expectRevoked(await reverse(invocations.first, caller: other));
        await subscriptions.first.cancel();
        expectRevoked(await reverse(invocations.first));
        expect((await reverse(invocations[1]))['payload'], 'live');
        expect(
          (await reverse(invocations[2], caller: other))['payload'],
          'live',
        );
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        for (final source in sources) {
          await source.close();
        }
        expect(connection.isClosed, isFalse);
        expect(other.isClosed, isFalse);
      },
    );

    test(
      'retirement fails a paused retained subscription and cannot retarget replacement',
      () async {
        final pendingResult = Completer<Object?>();
        final dispatcher = _HostDispatcher(() => pendingResult.future);
        late PluginHostInvocation invocation;
        var cancellations = 0;
        final source = StreamController<int>(
          sync: true,
          onCancel: () {
            expect(invocation.isClosed, isTrue);
            cancellations++;
          },
        );
        final errors = <Object>[];
        final events = <int>[];
        final done = Completer<void>();
        final subscription = context
            .invokeStream({'fixture': dispatcher}, (opened) {
              invocation = opened;
              return source.stream;
            })
            .listen(events.add, onError: errors.add, onDone: done.complete);
        subscription.pause();
        final pending = reverse(invocation);
        await dispatcher.entered.future;
        final retiring = activation.retire();
        expect(invocation.isClosed, isTrue);
        expectRevoked(await pending.timeout(const Duration(seconds: 1)));
        await retiring;
        expect(cancellations, 1);
        expect(errors, isEmpty);
        final replacement = await activate(connection);
        final next = extensions.discover(_point).single.value.context;
        expect(next, isNot(same(context)));
        source.add(99);
        subscription.resume();
        await done.future;
        expect(events, isEmpty);
        expect(errors, [isA<StaleExtensionBinding>()]);
        expectRevoked(await reverse(invocation));
        await expectLater(
          context.invokeStream({}, (_) => Stream.value(1)),
          emitsError(isA<StaleExtensionBinding>()),
        );
        expect(await next.invokeStream({}, (_) => Stream.value(2)).single, 2);
        pendingResult.complete('too late');
        await dispatcher.settled.future;
        await subscription.cancel();
        await source.close();
        await replacement.retire();
      },
    );

    test(
      'unlistened stale streams mint nothing with or without a replacement',
      () async {
        var operations = 0;
        Stream<int> retained() => context.invokeStream({}, (_) {
          operations++;
          return Stream.value(1);
        });
        final first = retained();
        final second = retained();
        await activation.close();
        await expectLater(first, emitsError(isA<StaleExtensionBinding>()));
        final replacement = await connect({
          'extensionExposures': [_exposure('first', 'configured')],
        });
        await activate(replacement);
        await expectLater(second, emitsError(isA<StaleExtensionBinding>()));
        expect(operations, 0);
        final next = extensions.discover(_point).single.value.context;
        expect(await next.invokeStream({}, (_) => Stream.value(2)).single, 2);
        await activation.close();
        expect(replacement.isClosed, isFalse);
      },
    );

    test(
      'retirement from onData revokes before deferred terminal delivery',
      () async {
        late PluginHostInvocation invocation;
        late Future<void> retiring;
        final source = StreamController<int>(sync: true);
        final errors = <Object>[];
        final done = Completer<void>();
        context
            .invokeStream<int>({}, (opened) {
              invocation = opened;
              return source.stream;
            })
            .listen(
              (_) {
                retiring = activation.retire();
                expect(invocation.isClosed, isTrue);
                expect(errors, isEmpty);
              },
              onError: errors.add,
              onDone: done.complete,
            );
        source.add(1);
        await retiring;
        await done.future;
        expect(errors, [isA<StaleExtensionBinding>()]);
        expect(extensions.discover(_point), isEmpty);
        expect(source.hasListener, isFalse);
        await source.close();
      },
    );

    for (final termination in [
      'connection close',
      'plugin failure',
      'host exit',
    ]) {
      test(
        '$termination revokes idle stream without waiting for source events',
        () async {
          late PluginHostInvocation invocation;
          final source = StreamController<int>();
          final stream = context.invokeStream<int>({}, (opened) {
            invocation = opened;
            return source.stream;
          });
          final check = expectLater(
            stream,
            emitsInOrder([emitsError(isA<StaleExtensionBinding>()), emitsDone]),
          );
          switch (termination) {
            case 'connection close':
              await connection.close();
            case 'plugin failure':
              await expectLater(
                connection.request('terminate', {}),
                throwsA(isA<PluginRemoteFailure>()),
              );
            case 'host exit':
              await host.close(graceful: false);
          }
          await check;
          expect(invocation.isClosed, isTrue);
          expect(source.hasListener, isFalse);
          await source.close();
        },
      );
    }
  });
}

Map<String, Object?> _exposure(String id, String context) => {
  'extensionPointId': _point.value,
  'extensionId': 'dev.adele.test.$id',
  'serviceId': 'testService',
  'configurationContext': context,
  'metadata': {'label': id},
};

const _capabilityExposure = {
  'providerId': 'dev.adele.test.provider',
  'capabilityId': 'dev.adele.test.capability',
  'capabilityMajorVersion': 1,
  'serviceId': 'testService',
  'displayName': 'Test',
  'configurationContext': 'default',
};

final class _Adapter implements RemoteExtensionAdapter<_Contribution> {
  _Adapter({this.onCreate});
  final void Function(RemoteExtensionContext)? onCreate;
  @override
  ExtensionPoint<_Contribution> get point => _point;

  @override
  _Contribution createContribution(RemoteExtensionContext context) {
    if (context.exposure.metadata['label'] is! String ||
        context.exposure.metadata.length != 1) {
      throw const ExtensionContractException('Invalid test metadata.');
    }
    onCreate?.call(context);
    return _Contribution(context);
  }
}

final class _Contribution {
  _Contribution(this.context);
  final RemoteExtensionContext context;
  Future<Object?> call() async => context.channel.request('echo', {});
  Future<void> hold(Future<void> pending) => context.invoke({}, (_) => pending);
}

final class _HostDispatcher implements AdeleBackendDispatcher {
  _HostDispatcher(this.operation);

  final Future<Object?> Function() operation;
  final entered = Completer<void>();
  final settled = Completer<void>();
  var calls = 0;
  var closed = false;

  @override
  Future<Map<String, Object?>> dispatch(Map<Object?, Object?> request) async {
    calls++;
    if (!entered.isCompleted) entered.complete();
    try {
      return {
        'kind': 'response',
        'requestId': request['requestId'],
        'ok': true,
        'payload': await operation(),
      };
    } finally {
      if (!settled.isCompleted) settled.complete();
    }
  }

  @override
  Future<void> handle(
    Map<Object?, Object?> command,
    void Function(Map<String, Object?>) send,
  ) async => send(await dispatch(command));

  @override
  Future<void> close() async => closed = true;
}

final class _JsonPretender {
  bool called = false;
  Object toJson() {
    called = true;
    return {};
  }
}

// Self-contained framed host: generic activation tests do not need AOT compilation.
final _hostScript =
    '''
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
void send(Map<String, Object?> message) {
  final bytes = utf8.encode(jsonEncode({'protocolVersion': $backendHostProtocolVersion, ...message}).replaceAll('"NONFINITE_TEST_VALUE"', '1e309'));
  final length = ByteData(4)..setUint32(0, bytes.length);
  stdout.add([...length.buffer.asUint8List(), ...bytes]);
}
void main() {
  send({'kind': 'hostHello'});
  var buffer = <int>[];
  final generations = <String, String>{};
  final infrastructure = <String, String>{};
  final stopFailures = <String>{};
  final pending = <int, Map<String, dynamic>>{};
  final streams = <int, Map<String, dynamic>>{};
  var nextHostRequest = 0;
  var hostResponses = 0;
  var streamOpens = 0;
  var streamCredits = 0;
  var streamCancels = 0;
  var echoRequests = 0;
  var requestCount = 0;
  void reverse(Map<String, dynamic> message) {
    final id = nextHostRequest++;
    pending[id] = message;
    send({'kind': 'hostRequest', 'requestId': id, 'pluginId': message['pluginId'],
      'generation': message['payload']['generation'] ?? generations[message['pluginId']],
      'hostContextKind': message['payload']['contextKind'] ?? 'invocation',
      'hostContext': message['payload']['context'],
      'serviceId': message['payload']['service'] ?? 'fixture', 'method': 'fixture.read', 'payload': {}});
  }
  void cancel(Map<String, dynamic> stream) {
    if (stream['pending'] == true) return;
    streams.remove(stream['requestId']);
    send({'kind': 'streamCancelled', 'requestId': stream['requestId'], 'pluginId': stream['pluginId']});
  }
  stdin.listen((bytes) {
    buffer.addAll(bytes);
    while (buffer.length >= 4) {
      final length = ByteData.sublistView(Uint8List.fromList(buffer), 0, 4).getUint32(0);
      if (buffer.length < length + 4) break;
      final message = jsonDecode(utf8.decode(buffer.sublist(4, 4 + length))) as Map<String, dynamic>;
      buffer = buffer.sublist(4 + length);
      final route = {'requestId': message['requestId'], 'pluginId': message['pluginId'], 'generation': message['generation']};
      switch (message['kind']) {
        case 'startPlugin':
          generations[message['pluginId']] = message['generation'];
          infrastructure[message['pluginId']] = message['hostInfrastructureContext'];
          final ready = jsonDecode(message['arguments'][0]) as Map<String,dynamic>;
          if (ready['failStop'] == true) stopFailures.add(message['pluginId'] as String);
          send({'kind': 'pluginReady', ...route, ...ready});
        case 'stopPlugin':
          if (stopFailures.remove(message['pluginId'])) {
            send({'kind': 'stopFailed', ...route, 'error': {'code': 'fixture_stop_failed', 'message': 'Fixture stop failed'}});
          } else {
            send({'kind': 'pluginStopped', ...route});
          }
        case 'request':
          if (message['method'] == 'requestCount') {
            send({'kind': 'response', ...route, 'ok': true, 'payload': requestCount});
            continue;
          }
          requestCount++;
          if (message['method'] == 'echo') echoRequests++;
          if (message['method'] == 'echoRequestCount') {
            send({'kind': 'response', ...route, 'ok': true, 'payload': echoRequests});
          } else if (message['method'] == 'streamStats') {
            send({'kind': 'response', ...route, 'ok': true, 'payload': {'opens': streamOpens, 'credits': streamCredits, 'cancels': streamCancels}});
          } else if (message['method'] == 'reverse') {
            reverse(message);
          } else if (message['method'] == 'infrastructureContext') {
            send({'kind': 'response', ...route, 'ok': true, 'payload': infrastructure[message['pluginId']]});
          } else if (message['method'] == 'echoPayload' || message['method'] == 'nonfiniteResponse') {
            send({'kind': 'response', ...route, 'ok': true, 'payload': message['method'] == 'echoPayload' ? message['payload'] : 'NONFINITE_TEST_VALUE'});
          } else if (message['method'] == 'saved.slot.inspect') {
            final payload = message['payload']['oversizedResponse'] == true ? List.filled($adelePluginBackendJsonMaxNodes, false) : {'configurationContext': message['configurationContext'], 'serviceId': message['serviceId'], 'payload': message['payload']};
            send({'kind': 'response', ...route, 'ok': true, 'payload': payload});
          } else if (message['method'] == 'terminate') {
            send({'kind': 'pluginFailed', 'pluginId': message['pluginId'], 'error': {'code': 'plugin_exited', 'message': 'Fixture terminated'}});
          } else {
            send({'kind': 'response', ...route, 'ok': true, 'payload': message['method'] == 'hostResponseCount' ? hostResponses : {'configurationContext': message['configurationContext'], 'serviceId': message['serviceId']}});
          }
        case 'streamOpen':
          streamOpens++;
          streams[message['requestId']] = message..['remaining'] = message['payload']['count'];
        case 'streamCredit':
          streamCredits++;
          final stream = streams[message['requestId']];
          if (stream == null || stream['cancelled'] == true) continue;
          if (stream['method'] == 'owningIdle') continue;
          if (stream['remaining'] == 0) {
            streams.remove(message['requestId']);
            send({'kind': 'streamDone', 'requestId': message['requestId'], 'pluginId': message['pluginId']});
          } else if (stream['method'] == 'owningEcho' || stream['method'] == 'saved.slot.watch') {
            stream['remaining']--;
            send({'kind': 'streamItem', 'requestId': stream['requestId'], 'pluginId': stream['pluginId'], 'payload': {'value': stream['payload']['value'], 'configurationContext': stream['configurationContext'], 'serviceId': stream['serviceId']}});
          } else {
            stream['remaining']--;
            stream['pending'] = true;
            reverse(stream);
          }
        case 'streamCancel':
          streamCancels++;
          send({'kind': 'streamCancelForwarded', 'requestId': message['requestId'], 'pluginId': message['pluginId']});
          final stream = streams[message['requestId']];
          if (stream != null) {
            stream['cancelled'] = true;
            cancel(stream);
          }
        case 'hostResponse':
          hostResponses++;
          final original = pending.remove(message['requestId']);
          if (original == null) continue;
          if (original['kind'] == 'request') {
            send({'kind': 'response', 'requestId': original['requestId'], 'pluginId': original['pluginId'], 'ok': true, 'payload': message});
          } else {
            original['pending'] = false;
            if (original['cancelled'] == true) {
              cancel(original);
            } else if (message['ok'] == true) {
              send({'kind': 'streamItem', 'requestId': original['requestId'], 'pluginId': original['pluginId'], 'payload': {
                'value': message['payload'], 'configurationContext': original['configurationContext'], 'serviceId': original['serviceId']}});
            }
          }
        case 'shutdownHost':
          send({'kind': 'hostStopped', 'requestId': message['requestId']});
          exit(0);
      }
    }
  });
}
''';
