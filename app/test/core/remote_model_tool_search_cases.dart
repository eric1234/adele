part of 'remote_model_tool_host_test.dart';

const _searchService = authorizedEnvironmentSearchServiceId;
const _singleSearchServices = {
  authorizedEnvironmentSingleFileDiscoveryServiceId:
      ToolSearchOperation.discovery,
  authorizedEnvironmentSingleContentSearchServiceId:
      ToolSearchOperation.content,
};
const _absent = EnvironmentFailure(
  code: environmentSearchUnavailableCode,
  message: 'No compatible search.',
  details: {},
);

void _searchCases(
  Future<PluginBackendActivation> Function({
    String pluginId,
    String extensionId,
    Map<String, Object?> options,
  })
  start,
  ExtensionRegistry Function() extensions,
) {
  late ModelToolSearchProvider provider;
  late ModelToolHostFixture fixture;
  late _SearchContext context;
  late PluginBackendActivation probe;
  final paths = EnvironmentFileDiscoveryResult(
    limit: environmentFileDiscoveryLimit,
    paths: List.generate(
      environmentFileDiscoveryLimit,
      (i) => 'lib/${i.toString().padLeft(3, '0')}.dart',
    ),
    coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
  );
  const scope = 'src/[literal] * ';
  final lines = EnvironmentContentSearchResult(
    limit: 1,
    context: 0,
    contextIncomplete: false,
    contextLines: const [],
    matches: [
      EnvironmentContentMatch(
        path: '$scope/file',
        lineNumber: 7,
        snippet: 'alpha',
      ),
    ],
    coverage: EnvironmentContentSearchCoverage.complete,
  );
  setUp(() async {
    provider = ModelToolSearchProvider()
      ..files = Stream.value(paths)
      ..content = Stream.value(lines);
    fixture = await createModelToolHostFixture(selectedProvider: provider);
    context = _SearchContext(fixture);
  });

  Future<void> launch([Map<String, Object?> options = const {}]) async {
    probe = await start(options: {'read': false, 'search': true, ...options});
  }

  // Inspect the adapter's registrations before the composer binds dispatch.
  Future<Iterable<ToolRegistration>> raw([_SearchContext? capture]) =>
      extensions()
          .discover(modelToolContributions)
          .single
          .value
          .materialize(capture ?? context);

  Future<MaterializedToolSet> compose([_SearchContext? capture]) async =>
      (await ModelToolComposer(
        extensions(),
      ).materialize(capture ?? context)).materialize();

  Future<ToolExecutable> tool() async =>
      (await compose()).tools.first.executable;

  Future<Object?> control(String method, String operation) =>
      _control(probe.connection, method, {'operation': operation});

  Future<Object?> token() async =>
      (await _records(probe.connection)).last['token']!;

  Future<void> revoked(Object? value) async => _expectDenied(
    await _control(probe.connection, 'searchReplay', {'token': value}),
  );

  ToolExecutionContext execution([SessionId? session]) => ToolExecutionContext(
    sessionId: session ?? fixture.sessionId,
    runId: RunId('run'),
    toolInvocationId: 'invocation',
  );

  Stream<ToolExecutionEvent> execute(
    ToolExecutable tool, [
    SessionId? session,
  ]) => tool.execute(
    CanonicalToolArguments({'value': 'alpha'}),
    execution(session),
  );

  Future<ToolOutcome> outcome(
    ToolExecutable tool, [
    SessionId? session,
  ]) async => (await collectToolExecution(
    execute(tool, session),
  ).timeout(_bound)).outcome;

  test('no dependency means no capture, observation or execution', () async {
    await launch({'search': false});
    await compose();
    expect(context.requested, isEmpty);
    expect(provider.descriptions, isEmpty);
    expect((await _records(probe.connection)).single['searchProfile'], isNull);
  });

  test(
    'only declared absence omits the dependent descriptor; fresh observations stay independent',
    () async {
      await launch({'count': 2});
      final old = await compose();
      expect(context.requested, [
        AuthorizedEnvironmentSearchDescriptionFacet,
        AuthorizedEnvironmentSearchFacet,
      ]);
      expect(old.tools.map((t) => t.modelDefinition.alias), [
        'probe_0',
        'probe_1',
      ]);
      provider.description = Future.error(_absent)..ignore();
      final absent = await compose();
      expect(absent.tools.single.modelDefinition.alias, 'probe_1');
      provider.description = null;
      provider.profile = EnvironmentSearchProfile(
        profileId: 'new:install',
        engine: 'next',
        version: '2',
      );
      final fresh = await compose();
      final records = await _records(probe.connection);
      expect(records.map((r) => r['searchProfile']), [
        {'profileId': 'first', 'engine': 'fixture', 'version': '1'},
        null,
        {'profileId': 'new:install', 'engine': 'next', 'version': '2'},
      ]);
      for (final record in records) {
        expect(record['sessionId'], fixture.sessionId.value);
        expect(record['environmentId'], fixture.environmentId.value);
        _expectDenied((record['attempts']! as Map)['search']);
      }
      expect(provider.requests, isEmpty);
      expect(context.observers, 0);
      final drift = await outcome(old.tools.first.executable);
      expect(drift.hostData, {
        'code': environmentSearchProfileChangedCode,
        'details': <String, Object?>{},
      });
      expect(
        (await outcome(fresh.tools.first.executable)).disposition,
        ToolOutcomeDisposition.success,
      );
      expect(
        provider.requests.cast<EnvironmentFileDiscoveryRequest>().map(
          (r) => r.expectedProfileId,
        ),
        ['first', 'new:install'],
      );
      expect(provider.descriptions, List.filled(3, fixture.environmentId));
      expect(provider.fileEnvironmentIds, isEmpty);
      expect(provider.processEnvironmentIds, isEmpty);
    },
  );

  test(
    'interleaved Sessions on one backend retain their exact observations',
    () async {
      await launch();
      final other = ModelToolSearchProvider()
        ..profile = EnvironmentSearchProfile(
          profileId: 'other',
          engine: 'other',
          version: '2',
        )
        ..files = Stream.value(paths);
      final second = await createModelToolHostFixture(
        selectedProvider: other,
        identity: 2,
      );
      final firstTool = await tool();
      final secondTool = (await compose(
        _SearchContext(second),
      )).tools.single.executable;
      await expectLater(outcome(firstTool, second.sessionId), throwsStateError);
      expect(
        (await outcome(secondTool, second.sessionId)).disposition,
        ToolOutcomeDisposition.success,
      );
      expect(
        (await outcome(firstTool)).disposition,
        ToolOutcomeDisposition.success,
      );
      expect(provider.environments, [fixture.environmentId]);
      expect(other.environments, [second.environmentId]);
      expect(
        (other.requests.single as EnvironmentFileDiscoveryRequest)
            .expectedProfileId,
        'other',
      );
      expect(
        (provider.requests.single as EnvironmentFileDiscoveryRequest)
            .expectedProfileId,
        'first',
      );
      expect(context.observers, 0);
    },
  );

  test(
    'rejects foreign, incoherent and stale execution facets before discovery',
    () async {
      await launch();
      context.foreignSession = true;
      await expectLater(compose(), throwsStateError);
      context.foreignSession = false;
      context.foreignEnvironment = true;
      await expectLater(compose(), throwsStateError);
      context.foreignEnvironment = false;
      context.invalid = true;
      await expectLater(
        compose(),
        throwsA(isA<AuthorizedEnvironmentBindingStale>()),
      );
      expect(provider.descriptions, isEmpty);
      expect(await _records(probe.connection), isEmpty);
    },
  );

  test(
    'unexpected discovery failures never materialize a partial catalog',
    () async {
      await launch({'count': 2});
      for (final failure in <Object>[
        ModelToolSearchProvider.changed,
        const AdeleProtocolException('malformed'),
        const PluginConnectionClosed('lost'),
        StateError('unexpected'),
      ]) {
        provider.description = Future<EnvironmentSearchProfile>.error(failure)
          ..ignore();
        await expectLater(compose(), throwsA(same(failure)));
      }
      expect(await _records(probe.connection), isEmpty);
    },
  );

  final singles = _singleSearchServices.keys.toList();
  final singleRoutes = [
    for (final id in singles) [id],
  ];
  for (final (loss, single) in [
    for (final loss in ['provider', 'endpoint', 'contributor', 'facet'])
      (loss, false),
    ('contributor', true),
    ('facet', true),
  ]) {
    final lookup = single ? 'single search profile' : 'discovery';
    for (final absent in [false, true]) {
      test(
        '$loss loss fences $lookup ${absent ? 'absence' : 'success'}',
        () async {
          await launch({
            if (single) 'metadata': {'hostServices': singles},
          });
          final held = Completer<EnvironmentSearchProfile>();
          provider.description = held.future;
          final failed = expectLater(
            single ? raw() : compose(),
            throwsA(switch (loss) {
              'contributor' => isA<StaleExtensionBinding>(),
              'endpoint' => isA<AuthorizedEnvironmentBindingUnavailable>(),
              _ => isA<AuthorizedEnvironmentBindingStale>(),
            }),
          );
          await provider.describing.future.timeout(_bound);
          switch (loss) {
            case 'provider':
              await fixture.registration.close();
            case 'endpoint':
              fixture.endpoint.available = false;
            case 'contributor':
              await probe.retire();
            case 'facet':
              context.invalid = true;
          }
          if (absent) {
            held.completeError(_absent);
          } else {
            held.complete(provider.profile);
          }
          await failed;
          expect(await _records(probe.connection), isEmpty);
        },
      );
    }
  }

  test('provider retirement fences descriptors held after discovery', () async {
    await launch({'hold': 'materialize'});
    final failed = expectLater(
      compose(),
      throwsA(isA<StaleToolBindingException>()),
    );
    await control('ready', 'materialize');
    await fixture.registration.close();
    await control('release', 'materialize');
    await failed;
    expect(provider.requests, isEmpty);
  });

  for (final extra in [
    null,
    _searchService,
    authorizedEnvironmentMutationServiceId,
    authorizedEnvironmentShellServiceId,
    authorizedEnvironmentProcessServiceId,
  ]) {
    test('rejects ${extra ?? 'profile-less'} search descriptor', () async {
      await launch({
        'metadata': {
          'hostServices': [
            _searchService,
            if (extra != null && extra != _searchService) extra,
          ],
        },
        'executionServices': [
          [_searchService, ?extra],
        ],
      });
      if (extra == null) {
        provider.description = Future<EnvironmentSearchProfile>.error(_absent)
          ..ignore();
      }
      await expectLater(compose(), throwsA(isA<ExtensionContractException>()));
      expect(provider.requests, isEmpty);
    });
  }

  group('single search admission', () {
    const read = authorizedEnvironmentReadServiceId;
    final siblings = [
      ...singles,
      _searchService,
      read,
      _externalService,
      authorizedEnvironmentMutationServiceId,
      authorizedEnvironmentProcessServiceId,
      authorizedEnvironmentShellServiceId,
    ];

    Future<void> expose(
      List<String> services, {
      List<List<String>>? routes,
      bool hold = false,
    }) => launch({
      'metadata': {'hostServices': services},
      'count': routes?.length ?? 2,
      'executionServices': ?routes,
      if (hold) 'hold': 'materialize',
    });

    test(
      'sibling descriptors keep distinct operations and share one profile',
      () async {
        await expose(
          [...singles, _searchService, read, _externalService],
          routes: [
            [read, _externalService],
            [_searchService, read],
            [],
            ...singleRoutes,
          ],
        );
        final tools = (await raw()).map((r) => r.executable);
        expect(tools.first, isA<SingleFileReadTool>());
        expect(tools.take(3), everyElement(isNot(isA<SingleSearchTool>())));
        expect(
          tools.skip(3).cast<SingleSearchTool>().map((t) => t.searchOperation),
          _singleSearchServices.values,
        );
        expect(context.requested, [
          AuthorizedEnvironmentFileReadFacet,
          AuthorizedEnvironmentSearchFacet,
          EnvironmentSearchProfile,
        ]);
        expect(provider.descriptions, [fixture.environmentId]);
      },
    );

    for (final service in singles) {
      final only = [service];
      for (final (name, declared, route) in [
        ('undeclared', [...siblings]..remove(service), only),
        for (final extra in siblings)
          (
            'with $extra',
            siblings,
            [service, extra, if (extra == _externalService) read],
          ),
      ]) {
        test('rejects $service $name on a descriptor', () async {
          await expose(declared, routes: [[], route]);
          await expectLater(raw(), throwsA(isA<ExtensionContractException>()));
          _expectPrePolicyDenied((await _records(probe.connection)).single);
          expect(provider.requests, isEmpty);
        });
      }

      test('rejects $service without a profile', () async {
        await expose(only, routes: [only]);
        provider.description = Future.error(_absent)..ignore();
        await expectLater(raw(), throwsA(isA<ExtensionContractException>()));
        final record = (await _records(probe.connection)).single;
        expect(record['searchProfile'], isNull);
        expect(record['environmentId'], fixture.environmentId.value);
      });

      test(
        '$service rejects missing, wrong or simultaneous callbacks before invocation',
        () async {
          await expose(only, routes: [only]);
          final tool = (await raw()).single.executable as SingleSearchTool;
          final operation = _singleSearchServices[service]!;
          expect(tool.searchOperation, operation);
          expect(context.requested, [
            AuthorizedEnvironmentSearchFacet,
            EnvironmentSearchProfile,
          ]);
          final args = ToolSearchQuery.normalize(operation, provider.profile, {
            'pattern': 'alpha',
          }).arguments;
          final ctx = execution();
          Never deny() => fail('Unauthorized search callback');
          for (final events in [
            tool.execute(args, ctx),
            if (operation == ToolSearchOperation.discovery)
              tool.execute(args, ctx, searchContent: deny)
            else
              tool.execute(args, ctx, discoverFiles: deny),
            tool.execute(args, ctx, discoverFiles: deny, searchContent: deny),
          ]) {
            await expectLater(events.toList(), throwsStateError);
          }
          expect(context.observerRegistrations, 0);
          expect(provider.requests, isEmpty);
          final record = (await _records(probe.connection)).single;
          expect(record['operation'], 'materialize');
          expect(record['environmentId'], fixture.environmentId.value);
          expect(
            record['searchProfile'],
            containsPair('profileId', provider.profile.profileId),
          );
        },
      );
    }

    test(
      'only declared absence reaches the backend and preserves the unrelated sibling',
      () async {
        await expose(singles);
        for (final failure in [
          ModelToolSearchProvider.changed,
          StateError('unexpected'),
        ]) {
          provider.description = Future<EnvironmentSearchProfile>.error(failure)
            ..ignore();
          await expectLater(
            raw(_SearchContext(fixture)),
            throwsA(same(failure)),
          );
        }
        expect(await _records(probe.connection), isEmpty);
        provider.description = Future.error(_absent)..ignore();
        expect((await raw()).single.modelDefinition.alias, 'probe_1');
        final record = (await _records(probe.connection)).single;
        expect(record['searchProfile'], isNull);
        expect(record['environmentId'], fixture.environmentId.value);
        expect(provider.requests, isEmpty);
      },
    );

    test('malformed backend descriptors are not search absence', () async {
      await expose(singles, routes: singleRoutes);
      await control('malform', 'materialize');
      await expectLater(raw(), throwsA(isA<AdeleProtocolException>()));
      _expectPrePolicyDenied((await _records(probe.connection)).single);
      expect(provider.requests, isEmpty);
    });

    for (final absent in [false, true]) {
      test(
        'facet retirement fences held descriptors after ${absent ? 'absence' : 'success'}',
        () async {
          await expose(
            singles,
            routes: absent ? null : singleRoutes,
            hold: true,
          );
          if (absent) provider.description = Future.error(_absent)..ignore();
          final failed = expectLater(
            raw(),
            throwsA(isA<StaleToolBindingException>()),
          );
          await control('ready', 'materialize');
          context.invalid = true;
          await control('release', 'materialize');
          await failed;
          expect(provider.requests, isEmpty);
        },
      );
    }
  });

  test(
    'file reads require independent declaration and descriptor opt-in',
    () async {
      await launch({'read': true});
      expect(
        (await outcome(await tool())).disposition,
        ToolOutcomeDisposition.success,
      );
      expect(provider.fileEnvironmentIds, [fixture.environmentId]);
      expect(provider.environments, [fixture.environmentId]);
    },
  );

  test(
    'a sibling read token cannot open search on the same connection',
    () async {
      await launch({'read': true, 'count': 2, 'hold': 'execute'});
      final sibling = (await compose()).tools.last.executable;
      final pending = outcome(sibling);
      await control('ready', 'execute');
      final live = await token();
      _expectDenied(
        await _control(probe.connection, 'searchReplay', {'token': live}),
        'service_unavailable',
      );
      await control('release', 'execute');
      await pending;
      expect(provider.fileEnvironmentIds, [fixture.environmentId]);
      expect(provider.requests, isEmpty);
      await revoked(live);
    },
  );

  final runId = RunId('read-only');
  Future<ResolvedToolProposal> resolve(
    MaterializedToolSet tools, {
    int index = 0,
    String pattern = 'alpha',
  }) async =>
      await const ToolInvocationResolver().resolve(
            invocationId: ToolInvocationId('proposal-$index'),
            proposal: ProviderToolProposal(
              providerCallId: 'call-$index',
              alias: 'probe_$index',
              arguments: {'value': pattern},
            ),
            tools: tools,
            runId: runId,
            sessionId: fixture.sessionId,
          )
          as ResolvedToolProposal;

  const gate = ToolPolicyGate();
  for (final invalid in [
    {'uncertain': true},
    {'effects': <String>[]},
    {
      'effects': ['fileMutation'],
    },
    {
      'effects': ['resourceInspection'],
    },
    {
      'effects': ['processExecution'],
    },
    {
      'effects': ['fileRead', 'fileMutation'],
    },
  ]) {
    test('rejects $invalid before policy evaluation', () async {
      await launch(invalid);
      final policy = _ReadOnlyPolicy();
      await expectLater(
        gate.evaluate(
          invocation: (await resolve(await compose())).invocation,
          policy: policy,
          interruptionId: RunInterruptionId('invalid'),
        ),
        throwsA(
          isA<ToolEffectDescriptionFailed>().having(
            (e) => e.cause,
            'cause',
            isA<ExtensionContractException>(),
          ),
        ),
      );
      expect(policy.seen, isEmpty);
      expect(provider.requests, isEmpty);
    });
  }

  for (final approve in [false, true]) {
    test(
      'denial and waiting grant nothing; ${approve ? 'approval' : 'rejection'} is authoritative',
      () async {
        await launch({'hold': 'done'});
        final invocation = (await resolve(await compose())).invocation;
        final denied =
            await gate.evaluate(
                  invocation: invocation,
                  policy: const FixedToolPolicy(ToolPolicyDecision.deny),
                  interruptionId: RunInterruptionId('deny'),
                )
                as ToolExecutionDenied;
        expect(denied.outcome.disposition, ToolOutcomeDisposition.policyDenied);
        final ask =
            await gate.evaluate(
                  invocation: invocation,
                  policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                  interruptionId: RunInterruptionId('ask'),
                )
                as ToolApprovalRequired;
        final run = AgentRun(id: runId, sessionId: fixture.sessionId)
          ..start()
          ..interrupt(ask.interruption);
        expect(run.state, RunState.waiting);
        for (final record in await _records(probe.connection)) {
          _expectPrePolicyDenied(record);
          _expectDenied((record['attempts']! as Map)['search']);
        }
        expect(provider.requests, isEmpty);
        expect(context.observers, 0);
        final resolved = run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: ask.interruption.id,
            toolInvocationId: invocation.id,
            approved: approve,
          ),
        );
        if (!approve) {
          expect(
            () => gate.approve(resolved),
            throwsA(isA<InvalidRunOperation>()),
          );
          expect(provider.requests, isEmpty);
          return;
        }
        final events = run.startToolExecution(gate.approve(resolved)).events();
        expect(provider.requests, isEmpty);
        final completed = collectToolExecution(events);
        await control('ready', 'done');
        final live = await token();
        _expectDenied(
          await _control(probe.connection, 'replay', {'token': live}),
          'service_unavailable',
        );
        await control('release', 'done');
        expect(
          (await completed).outcome.disposition,
          ToolOutcomeDisposition.success,
        );
        await revoked(live);
        expect(provider.requests, hasLength(1));
        expect(context.observers, 0);
      },
    );
  }

  test(
    'only the live search grant works, never selectors, sibling services or a foreign connection',
    () async {
      await launch({
        'hold': 'execute',
        'metadata': {
          'hostServices': [
            _searchService,
            authorizedEnvironmentReadServiceId,
            authorizedEnvironmentMutationServiceId,
            authorizedEnvironmentProcessServiceId,
            authorizedEnvironmentShellServiceId,
          ],
        },
      });
      final pending = outcome(await tool());
      await control('ready', 'execute');
      final live = await token();
      final connection = probe.connection;
      for (final attempt in [
        await _control(connection, 'replay', {'token': live}),
        await _mutationReplay(connection, live),
        await _processReplay(connection, live),
        await _control(connection, 'shellReplay', {'token': live}),
        await _control(connection, 'replay', {
          'token': live,
          'service': authorizedEnvironmentBufferedProcessServiceId,
          'method':
              authorizedEnvironmentBufferedProcessServiceCapturedIdentityId,
          'payload': {},
        }),
        await _control(connection, 'replay', {
          'token': live,
          'service': environmentProviderServiceId,
        }),
      ]) {
        _expectDenied(attempt, 'service_unavailable');
      }
      for (final key in ['sessionId', 'environmentId', 'providerId']) {
        _expectDenied(
          await _control(connection, 'searchReplay', {
            'token': live,
            'extra': {key: 'another'},
          }),
          'invalid_request',
        );
      }
      _expectDenied(
        await _control(connection, 'searchReplay', {
          'token': live,
          'method': authorizedEnvironmentSearchServiceSearchContentId,
          'payload': {
            'expectedProfileId': 'first',
            'pattern': 'alpha',
            'relativePath': scope,
            'includeIgnored': false,
            'limit': 1,
            'context': 1,
          },
        }),
        'invalid_request',
      );
      final foreign = await start(
        pluginId: 'dev.adele.test.foreign',
        extensionId: 'dev.adele.test.foreign.tools',
      );
      _expectDenied(
        await _control(foreign.connection, 'searchReplay', {'token': live}),
      );
      await revoked('invented');
      expect(provider.requests, isEmpty);
      await control('release', 'execute');
      expect((await pending).disposition, ToolOutcomeDisposition.success);
      await revoked(live);
      expect(provider.requests, hasLength(1));
      expect(provider.fileEnvironmentIds, isEmpty);
      expect(provider.creations, isEmpty);
      expect(provider.processEnvironmentIds, isEmpty);
    },
  );

  void exercise<T extends Object>(
    String name,
    T result,
    void Function(Stream<T>) respond,
  ) {
    final content = result is EnvironmentContentSearchResult;
    final options = <String, Object?>{
      if (content) 'scope': scope,
      'includeIgnored': true,
    };
    group(name, () {
      test(
        'a Run permits certain file reads while denying direct execution',
        () async {
          await launch({
            ...options,
            'count': 2,
            'metadata': {
              'hostServices': [
                _searchService,
                authorizedEnvironmentProcessServiceId,
              ],
            },
            'executionServices': [
              [_searchService],
              [authorizedEnvironmentProcessServiceId],
            ],
          });
          final tools = await compose();
          final policy = _ReadOnlyPolicy();
          final run = AgentRun(id: runId, sessionId: fixture.sessionId)
            ..start();
          final denied =
              await gate.evaluate(
                    invocation: (await resolve(tools, index: 1)).invocation,
                    policy: policy,
                    interruptionId: RunInterruptionId('command'),
                  )
                  as ToolExecutionDenied;
          expect(
            denied.outcome.disposition,
            ToolOutcomeDisposition.policyDenied,
          );
          final pattern = content ? r'\b(alpha|beta)\b' : '**/[ab]*.dart';
          final allowed =
              await gate.evaluate(
                    invocation: (await resolve(
                      tools,
                      pattern: pattern,
                    )).invocation,
                    policy: policy,
                    interruptionId: RunInterruptionId('read'),
                  )
                  as ToolExecutionAllowed;
          expect(policy.seen, [
            ToolEffect.processExecution,
            ToolEffect.fileRead,
          ]);
          expect(allowed.effects.uncertainty, EffectUncertainty.none);
          expect(
            allowed.effects.targets.single.scope,
            FileSystemScope.workspace,
          );
          expect(provider.requests, isEmpty);
          final observed = await collectToolExecution(
            run.startToolExecution(allowed).events(),
          );
          expect(observed.outcome.disposition, ToolOutcomeDisposition.success);
          expect(provider.environments, [fixture.environmentId]);
          if (content) {
            final request =
                provider.requests.single as EnvironmentContentSearchRequest;
            expect(request.expectedProfileId, 'first');
            expect(request.pattern, pattern);
            expect(request.relativePath, scope);
            expect(request.includeIgnored, isTrue);
            expect(request.limit, 1);
            expect(request.context, 0);
            expect(observed.outcome.hostData, {
              'matches': [
                ['$scope/file', 7, 'alpha'],
              ],
              'coverage': 'complete',
            });
          } else {
            final request =
                provider.requests.single as EnvironmentFileDiscoveryRequest;
            expect(request.expectedProfileId, 'first');
            expect(request.pattern, pattern);
            expect(request.includeIgnored, isTrue);
            expect(request.limit, environmentFileDiscoveryLimit);
            expect(observed.outcome.hostData, {
              'paths': paths.paths,
              'coverage': 'matchLimit',
            });
          }
          await revoked(await token());
          expect(context.observers, 0);
          await fixture.registration.close();
          expect(observed.outcome.disposition, ToolOutcomeDisposition.success);
          expect(provider.processEnvironmentIds, isEmpty);
        },
      );

      test('a valid later ID cannot replace the captured profile', () async {
        await launch({...options, 'expectedProfileId': 'new'});
        final old = await tool();
        provider.profile = EnvironmentSearchProfile(
          profileId: 'new',
          engine: 'fixture',
          version: '2',
        );
        final fresh = await tool();
        expect((await outcome(old)).hostData, {
          'code': environmentSearchProfileChangedCode,
          'details': {'reason': 'captured_profile_mismatch'},
        });
        expect(provider.requests, isEmpty);
        expect(
          (await outcome(fresh)).disposition,
          ToolOutcomeDisposition.success,
        );
        expect(provider.descriptions, hasLength(2));
      });

      test('invalidation before listen cannot start native work', () async {
        await launch(options);
        context.beforeListen = () => context.invalid = true;
        await expectLater(
          outcome(await tool()),
          throwsA(isA<StaleToolBindingException>()),
        );
        expect(provider.requests, isEmpty);
        expect(context.observers, 0);
        await revoked(await token());
      });

      for (final hold in ['execute', 'searched', 'done']) {
        test(
          'retirement at $hold revokes the enclosing invocation without an active search',
          () async {
            await launch({...options, 'hold': hold, 'cancellableHold': true});
            final old = await tool();
            final terminal = Completer<void>();
            final failed = expectLater(
              execute(old)
                  .forEach((event) {
                    expect(event, isA<ToolExecutionTerminal>());
                    terminal.complete();
                  })
                  .timeout(_bound),
              throwsA(isA<StaleToolBindingException>()),
            );
            await control('ready', hold);
            if (hold == 'done') await terminal.future.timeout(_bound);
            final live = await token();
            expect(context.observers, 1);
            expect(terminal.isCompleted, hold == 'done');
            await fixture.registration.close();
            await failed;
            expect(context.observers, 0);
            await revoked(live);
            expect(provider.requests, hasLength(hold == 'execute' ? 0 : 1));
            final replacement = ModelToolSearchProvider();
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
            expect(
              old.validateBinding,
              throwsA(isA<StaleToolBindingException>()),
            );
            expect(
              (await compose(
                _SearchContext(fixture),
              )).tools.single.executable.validateBinding,
              returnsNormally,
            );
            expect(replacement.descriptions, [fixture.environmentId]);
            expect(replacement.requests, isEmpty);
          },
        );
      }

      for (final stage in ['idle', 'paused', 'provisional']) {
        for (final stop in [
          'cancel',
          'provider',
          if (stage == 'idle') ...['contributor', 'disconnect'],
        ]) {
          test(
            '$stop during $stage search cancels producer and detaches observer',
            () async {
              await launch({
                ...options,
                if (stage == 'paused') 'hold': 'paused',
                'cancellableHold': true,
              });
              final started = Completer<void>();
              final cancelled = Completer<void>();
              final producer = StreamController<T>(
                sync: true,
                onListen: started.complete,
                onCancel: cancelled.complete,
              );
              addTearDown(producer.close);
              respond(producer.stream);
              final done = Completer<void>();
              final errors = <Object>[];
              final subscription = execute(await tool()).listen(
                (_) => fail('Published a late result'),
                onError: errors.add,
                onDone: done.complete,
              );
              addTearDown(subscription.cancel);
              await started.future.timeout(_bound);
              if (stage == 'paused') await control('ready', 'paused');
              if (stage == 'provisional') producer.add(result);
              final live = await token();
              expect(context.observers, 1);
              switch (stop) {
                case 'cancel':
                  await subscription.cancel().timeout(_bound);
                case 'provider':
                  await fixture.registration.close();
                case 'contributor':
                  await probe.retire();
                case 'disconnect':
                  await expectLater(
                    _control(probe.connection, 'terminate'),
                    throwsA(isA<PluginRemoteFailure>()),
                  );
                  await probe.connection.terminated.timeout(_bound);
              }
              await cancelled.future.timeout(_bound);
              producer.add(result);
              if (stop != 'cancel') {
                await done.future.timeout(_bound);
                expect(errors, [isA<StaleToolBindingException>()]);
              }
              if (stop != 'disconnect') await revoked(live);
              expect(provider.requests, hasLength(1));
              expect(context.observers, 0);
            },
          );
        }
      }

      test(
        'outer EOF cancels an abandoned search and closes its token',
        () async {
          await launch({...options, 'detachSearch': true, 'hold': 'detached'});
          final started = Completer<void>();
          final cancelled = Completer<void>();
          final producer = StreamController<T>(
            onListen: started.complete,
            onCancel: cancelled.complete,
          );
          addTearDown(producer.close);
          respond(producer.stream);
          final pending = outcome(await tool());
          await started.future.timeout(_bound);
          final live = await token();
          await control('release', 'detached');
          expect((await pending).hostData, {'detached': true});
          await cancelled.future.timeout(_bound);
          expect(context.observers, 0);
          await revoked(live);
        },
      );

      for (final count in [0, 2]) {
        test(
          'rejects $count provider items without publishing a result',
          () async {
            await launch(options);
            respond(Stream.fromIterable(List.filled(count, result)));
            await expectLater(
              execute(await tool()),
              emitsInOrder([emitsError(isA<PluginRemoteFailure>()), emitsDone]),
            );
            expect(context.observers, 0);
          },
        );
      }

      for (final delayed in [true, false]) {
        test(
          'late failure supersedes provisional item despite ${delayed ? 'held' : 'failed'} cleanup',
          () async {
            await launch(options);
            final cleanup = Completer<void>();
            addTearDown(cleanup.complete);
            final started = Completer<void>();
            final producer = StreamController<T>(
              sync: true,
              onListen: started.complete,
              onCancel: () => delayed
                  ? cleanup.future
                  : Future<void>.error(StateError('cleanup')),
            );
            respond(producer.stream);
            final pending = outcome(await tool());
            await started.future.timeout(_bound);
            producer.add(result);
            producer.addError(ModelToolSearchProvider.changed);
            final failed = await pending;
            expect(failed.disposition, ToolOutcomeDisposition.failure);
            expect(
              failed.hostData['code'],
              environmentSearchProfileChangedCode,
            );
            expect(producer.hasListener, isFalse);
            expect(context.observers, 0);
            await producer.close();
          },
        );
      }
    });
  }

  exercise('discoverFiles', paths, (stream) => provider.files = stream);
  exercise('searchContent', lines, (stream) => provider.content = stream);
}

final class _ReadOnlyPolicy implements ToolPolicy {
  final seen = <ToolEffect>[];
  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) {
    final effect = input.effects.effects.single;
    seen.add(effect);
    return effect == ToolEffect.fileRead
        ? ToolPolicyDecision.allow
        : ToolPolicyDecision.deny;
  }
}

/// Count outer retirement observers without replacing native search settlement.
final class _SearchContext
    implements ModelToolHostContext, AuthorizedEnvironmentSearchFacet {
  _SearchContext(ModelToolHostFixture fixture)
    : native = SessionModelToolHostContext(
        sessionId: fixture.sessionId,
        environmentRuntime: fixture.runtime,
      );
  final SessionModelToolHostContext native;
  late AuthorizedEnvironmentSearchFacet search;
  final requested = <Type>[];
  bool foreignSession = false;
  bool foreignEnvironment = false;
  bool invalid = false;
  void Function()? beforeListen;
  int observers = 0;
  int observerRegistrations = 0;

  @override
  Future<T> requireHostService<T extends Object>() async {
    requested.add(T);
    if (T == AuthorizedEnvironmentSearchFacet) {
      search = await native
          .requireHostService<AuthorizedEnvironmentSearchFacet>();
      return this as T;
    }
    return native.requireHostService<T>();
  }

  @override
  SessionId get sessionId =>
      foreignSession ? SessionId('foreign') : native.sessionId;
  @override
  EnvironmentId get environmentId =>
      foreignEnvironment ? EnvironmentId('foreign') : search.environmentId;
  @override
  void validateBinding() {
    if (invalid) {
      throw const AuthorizedEnvironmentBindingStale('Retired search');
    }
    search.validateBinding();
  }

  @override
  void Function() onRetire(void Function() observer) {
    // invokeStream attaches this before openHostInvocation, even if revoked immediately.
    observerRegistrations++;
    final detach = search.onRetire(observer);
    observers++;
    return () {
      detach();
      observers--;
    };
  }

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentFileDiscoveryRequest request,
  ) {
    final stream = search.discoverFiles(request);
    beforeListen?.call();
    return stream;
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentContentSearchRequest request,
  ) {
    final stream = search.searchContent(request);
    beforeListen?.call();
    return stream;
  }
}
