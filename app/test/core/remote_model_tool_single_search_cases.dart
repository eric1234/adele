part of 'remote_model_tool_host_test.dart';

const _discovery = authorizedEnvironmentSingleFileDiscoveryServiceId;
const _content = authorizedEnvironmentSingleContentSearchServiceId;
const _query = {'path': '~/sdk/lib', 'pattern': 'SelectableRegion', 'limit': 5};
const _contentQuery = {..._query, 'context': 2};

void _singleSearchCases(
  Future<PluginBackendActivation> Function({
    String pluginId,
    String extensionId,
    Map<String, Object?> options,
    ExtensionRegistry? registry,
  })
  start,
) {
  late ModelToolHostFixture host;
  late ModelToolScopedSearchProvider provider;
  late PluginBackendActivation probe;
  late PluginBackendConnection connection;
  late ToolCatalog catalog;
  final decisions = <ToolAuthorizationRequest>[];

  Future<ToolCatalog> build(ModelToolHostFixture fixture) =>
      buildModelToolCatalogForSession(
        sessionId: fixture.sessionId,
        environmentRuntime: fixture.runtime,
        extensions: host.extensions,
      );

  Future<void> prepare({
    List<String> services = const [_content, _discovery],
    Map<String, Object?> options = const {},
    ModelToolSearchProvider? baseline,
  }) async {
    decisions.clear();
    provider = ModelToolScopedSearchProvider();
    host = await createModelToolHostFixture(
      selectedProvider: baseline ?? provider,
    );
    addTearDown(host.lifecycle.close);
    probe = await start(
      registry: host.extensions,
      options: {
        'metadata': {'hostServices': services},
        'count': services.length,
        'executionServices': [
          for (final service in services) [service],
        ],
        'cancellableHold': true,
        ...options,
      },
    );
    connection = probe.connection;
    catalog = await build(host);
    expect((baseline ?? provider).descriptions, [host.environmentId]);
    expect((baseline ?? provider).requests, isEmpty);
  }

  ProviderToolProposal proposal(int index, Map<String, Object?> arguments) =>
      ProviderToolProposal(
        providerCallId: 'call',
        alias: 'probe_$index',
        arguments: arguments,
      );

  Future<SessionOrchestrationRun> session({
    Map<String, Object?> arguments = _contentQuery,
    ToolAuthorizationDecision decision = ToolAuthorizationDecision.allow,
  }) async {
    final policy = host.extensions.register(
      point: toolAuthorizationPolicies,
      id: ExtensionId('dev.test.policy'),
      value: ToolAuthorizationPolicyContribution(
        evaluate: (request) {
          decisions.add(request);
          expect(provider.requests, isEmpty);
          return decision;
        },
      ),
    );
    addTearDown(policy.close);
    final id = RunId('remote-search');
    final execution = await createSessionOrchestrationRun(
      lifecycle: host.lifecycle,
      sessionId: host.sessionId,
      runId: id,
      maxModelInvocations: 2,
      contextComposer: InferenceContextComposer(host.extensions),
      model: _ProbeModel(proposal(0, arguments)),
      toolCatalog: catalog,
      policy: ToolAuthorizationPolicyComposer(
        extensions: host.extensions,
        lifecycle: host.lifecycle,
        session: host.runtime.store.session(host.sessionId)!,
        runId: id,
      ),
    );
    addTearDown(execution.close);
    return execution;
  }

  Future<void> resume(SessionOrchestrationRun run, {bool approved = true}) {
    expect(run.run.state, RunState.waiting);
    final pending =
        run.run.interruptions.values.single as ToolApprovalInterruption;
    expect(pending.effects, same(decisions.single.effects));
    expect(pending.canonicalArguments, decisions.single.canonicalArguments);
    expect(provider.requests, isEmpty);
    return run.resolveApproval(
      ToolApprovalResolution(
        interruptionId: pending.id,
        toolInvocationId: pending.toolInvocationId,
        approved: approved,
      ),
    );
  }

  // Use kernel dispatch when the test needs control of the outer subscription.
  Future<Stream<ToolExecutionEvent>> events({
    int index = 0,
    Map<String, Object?> arguments = _contentQuery,
    SessionId? sessionId,
    ToolCatalog? tools,
  }) async {
    final run = AgentRun(
      id: RunId('run-$index'),
      sessionId: sessionId ?? host.sessionId,
    )..start();
    final resolved = await const ToolInvocationResolver().resolve(
      invocationId: ToolInvocationId('invocation-$index'),
      proposal: proposal(index, arguments),
      tools: (tools ?? catalog).materialize(),
      runId: run.id,
      sessionId: run.sessionId,
    );
    final allowed = await const ToolPolicyGate().evaluate(
      invocation: (resolved as ResolvedToolProposal).invocation,
      policy: const FixedToolPolicy(ToolPolicyDecision.allow),
      interruptionId: RunInterruptionId('unused'),
    );
    return run.startToolExecution(allowed as ToolExecutionAllowed).events();
  }

  Future<Object?> control(String method, String operation) =>
      _control(connection, method, {'operation': operation});

  Future<String> token([String operation = 'execute']) async {
    await control('ready', operation);
    return (await _records(connection)).last['token']! as String;
  }

  Future<Object?> replay(
    String token, {
    PluginBackendConnection? via,
    String service = _content,
    String? method,
    Map<String, Object?> payload = const {},
  }) => _control(via ?? connection, 'searchReplay', {
    'token': token,
    'service': service,
    'method':
        method ??
        (service == _content
            ? authorizedEnvironmentSingleContentSearchServiceSearchAuthorizedContentId
            : authorizedEnvironmentSingleFileDiscoveryServiceDiscoverAuthorizedFilesId),
    'payload': payload,
  });

  void noOtherAccess() {
    expect(host.provider.fileEnvironmentIds, isEmpty);
    expect(host.provider.directoryEnvironmentIds, isEmpty);
    expect(host.provider.processEnvironmentIds, isEmpty);
    expect(host.provider.creations, isEmpty);
  }

  for (final (service, path, radius) in [
    (_discovery, null, null),
    (_discovery, './~/sdk', null),
    (_discovery, '~/sdk', null),
    (_discovery, '/', null),
    (_content, null, 1),
    (_content, './~//sdk', 2),
    (_content, 'src/a.dart', 0),
    (_content, '~/sdk/lib', 2),
    (_content, '~/', null),
    (_content, '/src/\u96ea %2F?#.dart', 1),
    (_content, '/', 0),
  ]) {
    test(
      '$service at $path forwards the retained query and result (context $radius)',
      () async {
        await prepare(services: [service]);
        final scope = EnvironmentSearchScope.parse(path ?? '');
        final workspace = scope.origin == EnvironmentFileOrigin.workspace;
        final discovery = service == _discovery;
        final pattern = discovery ? '~/**.dart' : ' SelectableRegion|\u96ea ';
        final explicit = scope.path.isNotEmpty;
        final limit = explicit
            ? 2
            : discovery
            ? environmentFileDiscoveryLimit
            : environmentContentSearchLimit;
        final args = {
          'path': ?path,
          'pattern': pattern,
          'context': ?radius,
          if (explicit) 'limit': limit,
          if (explicit) 'includeIgnored': true,
        };
        final run = await session(
          arguments: args,
          decision: workspace
              ? ToolAuthorizationDecision.allow
              : ToolAuthorizationDecision.ask,
        );
        final prefix = scope.path.isEmpty ? '' : '${scope.path}/';
        final paths = ['${prefix}a.dart', '${prefix}b.dart'];
        final file = scope.path.endsWith('.dart') ? scope.path : paths.first;
        final files = EnvironmentFileDiscoveryResult(
          paths: paths,
          limit: limit,
          coverage: explicit
              ? EnvironmentFileDiscoveryCoverage.matchLimit
              : EnvironmentFileDiscoveryCoverage.complete,
        );
        final context = radius ?? 0;
        // In the two-line window the private extra hit at 9 cuts off the tail.
        final neighbors = [
          if (context == 2) (0, 1),
          if (context > 0) ...[(0, 2), (0, 4)],
          if (context == 2) (0, 5),
          if (context > 0) ...[(1, 6), (1, 8)],
        ];
        final lines = EnvironmentContentSearchResult(
          matches: [
            for (final n in [3, 7])
              EnvironmentContentMatch(
                path: file,
                lineNumber: n,
                snippet: 'line $n \u96ea',
              ),
          ],
          limit: limit,
          context: context,
          contextIncomplete: context == 2,
          contextLines: [
            for (final (index, n) in neighbors)
              EnvironmentContentContextLine(
                matchIndex: index,
                lineNumber: n,
                snippet: 'context $n \u96ea',
              ),
          ],
          coverage: explicit
              ? EnvironmentContentSearchCoverage.matchLimit
              : EnvironmentContentSearchCoverage.complete,
        );
        provider.beforeReturn = () => expect(
          run.run.journal.records.last.event,
          isA<ToolExecutionStarted>(),
        );
        if (discovery && workspace && !explicit) {
          provider.files = Stream.value(files);
        } else if (discovery) {
          provider.scoped = Stream.value(
            EnvironmentScopedFileDiscoveryResult(scope: scope, files: files),
          );
        } else if (workspace) {
          provider.content = Stream.value(lines);
        } else {
          provider.external = Stream.value(
            EnvironmentExternalContentSearchResult(
              scope: scope,
              content: lines,
            ),
          );
        }
        await run.start();
        if (!workspace) {
          expect((await _records(connection)).map((r) => r['operation']), [
            'materialize',
            'validate',
            'describe',
          ]);
          await resume(run);
        }
        expect(run.run.state, RunState.completed);
        final request = decisions.single;
        expect(request.canonicalArguments, {
          ...args,
          'path': scope.render(),
          'includeIgnored': explicit,
        });
        expect(request.effects.effects, {ToolEffect.fileRead});
        expect(request.effects.uncertainty, EffectUncertainty.none);
        expect(
          request.effects.targets.single.toJson(),
          ToolSearchQuery.normalize(
            _singleSearchServices[service]!,
            provider.profile,
            args,
          ).target(host.environmentId).toJson(),
        );
        final records = await _records(connection);
        expect(records.map((r) => r['operation']), [
          'materialize',
          'validate',
          'describe',
          'execute',
        ]);
        for (final record in records.take(3)) {
          _expectPrePolicyDenied(record);
        }
        expect(records.first['searchProfile'], {
          'profileId': 'first',
          'engine': 'fixture',
          'version': '1',
        });
        for (final record in [records.first, ...records.skip(2)]) {
          expect(record['environmentId'], host.environmentId.value);
          expect(record['sessionId'], host.sessionId.value);
        }
        expect(records[1]['arguments'], args);
        expect(records[2]['arguments'], request.canonicalArguments);
        expect(records.last['arguments'], request.canonicalArguments);
        expect(
          records.last['toolInvocationId'],
          records[2]['toolInvocationId'],
        );
        expect(run.lastToolOutcome!.hostData, {
          if (discovery)
            'paths': paths
          else ...{
            'matches': [
              [file, 3, 'line 3 \u96ea'],
              [file, 7, 'line 7 \u96ea'],
            ],
            'context': context,
            'contextIncomplete': context == 2,
            'contextLines': [
              for (final (index, n) in neighbors)
                [index, n, 'context $n \u96ea'],
            ],
          },
          'limit': limit,
          'truncated': explicit,
          'coverage': explicit ? 'matchLimit' : 'complete',
        });
        final (
          route,
          actualPath,
          id,
          actualPattern,
          ignored,
          actualLimit,
          actualContext,
        ) = switch (provider.requests.single) {
          EnvironmentFileDiscoveryRequest r => (
            'root',
            '',
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
            null,
          ),
          EnvironmentScopedFileDiscoveryRequest r => (
            'scoped',
            r.scope.render(),
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
            null,
          ),
          EnvironmentContentSearchRequest r => (
            'workspace',
            r.relativePath,
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
            r.context,
          ),
          EnvironmentExternalContentSearchRequest r => (
            'external',
            r.scope.render(),
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
            r.context,
          ),
          _ => fail('Unexpected provider request'),
        };
        expect(
          route,
          discovery
              ? path == null
                    ? 'root'
                    : 'scoped'
              : workspace
              ? 'workspace'
              : 'external',
        );
        expect(
          actualPath,
          workspace && !discovery ? scope.path : scope.render(),
        );
        expect(
          (id, actualPattern, ignored, actualLimit),
          ('first', pattern, explicit, limit),
        );
        expect(actualContext, discovery ? null : context);
        expect(provider.descriptions, [host.environmentId]);
        expect(provider.environments, [host.environmentId]);
        _expectDenied(
          await replay(records.last['token']! as String, service: service),
        );
        noOtherAccess();
      },
    );
  }

  test(
    'mixed exposure shares one observation; later catalogs and Sessions cannot redirect approval',
    () async {
      await prepare(services: [_content, _discovery, _searchService]);
      final pending = await session(decision: ToolAuthorizationDecision.ask);
      await pending.start();
      final other = ModelToolScopedSearchProvider()
        ..profile = EnvironmentSearchProfile(
          profileId: 'other',
          engine: 'other',
          version: '2',
        );
      final second = await createModelToolHostFixture(
        selectedProvider: other,
        identity: 2,
      );
      addTearDown(second.lifecycle.close);
      other.external = Stream.value(_externalLines());
      await collectToolExecution(
        await events(sessionId: second.sessionId, tools: await build(second)),
      );
      expect(other.descriptions, [second.environmentId]);
      expect(other.environments, [second.environmentId]);
      expect(
        (other.requests.single as EnvironmentExternalContentSearchRequest)
            .expectedProfileId,
        'other',
      );
      provider.profile = EnvironmentSearchProfile(
        profileId: 'later',
        engine: 'changed',
        version: '3',
      );
      final fresh = await build(host);
      await resume(pending);
      expect(
        pending.lastToolOutcome!.hostData['code'],
        environmentSearchProfileChangedCode,
      );
      expect(decisions, hasLength(1));
      final approved =
          provider.requests.single as EnvironmentExternalContentSearchRequest;
      expect((approved.expectedProfileId, approved.context), ('first', 2));
      provider.external = Stream.value(_externalLines());
      final result = await collectToolExecution(await events(tools: fresh));
      expect(result.outcome.disposition, ToolOutcomeDisposition.success);
      expect(
        (provider.requests.last as EnvironmentExternalContentSearchRequest)
            .expectedProfileId,
        'later',
      );
      expect(provider.descriptions, [host.environmentId, host.environmentId]);
      expect(provider.environments, [host.environmentId, host.environmentId]);
      final records = await _records(connection);
      expect(
        records
            .where((r) => r['operation'] == 'execute')
            .map((r) => r['routeId']),
        ['route-1-0', 'route-0-0', 'route-2-0'],
      );
    },
  );

  for (final end in ['reject', 'deny', 'checkpoint', 'provider', 'tool']) {
    test('$end prevents backend execution and provider access', () async {
      await prepare();
      final run = await session(
        decision: end == 'deny'
            ? ToolAuthorizationDecision.deny
            : ToolAuthorizationDecision.ask,
      );
      await run.start();
      if (end != 'deny') {
        final invocation = run.lastToolInvocation!;
        final context = invocation.context;
        for (final copy in [
          context,
          ToolExecutionContext(
            runId: context.runId,
            sessionId: context.sessionId,
            toolInvocationId: context.toolInvocationId,
          ),
        ]) {
          await expectLater(
            invocation.tool.executable
                .execute(invocation.arguments, copy)
                .drain<void>(),
            throwsStateError,
          );
        }
        if (end == 'provider') await host.registration.close();
        if (end == 'tool') await probe.retire();
        if (end == 'checkpoint') {
          // Invalidate persistence at the dispatch binding check, after resume.
          host.endpoint.onValidate = () => unawaited(host.lifecycle.close());
          await expectLater(resume(run), throwsStateError);
          expect(
            run.run.journal.records.last.event,
            isA<ToolExecutionStarted>(),
          );
          expect(run.lastToolOutcome, isNull);
        } else {
          await resume(run, approved: end != 'reject');
        }
      }
      if (end != 'checkpoint') {
        expect(run.lastToolOutcome!.disposition, switch (end) {
          'reject' => ToolOutcomeDisposition.userRejected,
          'deny' => ToolOutcomeDisposition.policyDenied,
          _ => ToolOutcomeDisposition.failure,
        });
      }
      expect(decisions.single.canonicalArguments['context'], 2);
      expect((await _records(connection)).map((r) => r['operation']), [
        'materialize',
        'validate',
        'describe',
      ]);
      expect(provider.requests, isEmpty);
    });
  }

  test('invalid radius never reaches backend validation', () async {
    await prepare();
    final tools = catalog.materialize();
    for (final (index, radius) in [
      for (final invalid in <Object?>[-1, 6, null, true, '1', 2.0, 0.5])
        (0, invalid),
      (1, 0),
      (1, 1),
    ]) {
      final resolution = await const ToolInvocationResolver().resolve(
        invocationId: ToolInvocationId('invalid'),
        proposal: proposal(index, {..._query, 'context': radius}),
        tools: tools,
        runId: RunId('run'),
        sessionId: host.sessionId,
      );
      expect(
        (resolution as RejectedToolProposal).failure.kind,
        ToolProposalFailureKind.invalidArguments,
        reason: 'probe_$index context $radius',
      );
    }
    expect((await _records(connection)).single['operation'], 'materialize');
    expect(provider.requests, isEmpty);
  });

  for (final (radius, key, value) in [
    (2, 'pattern', 'other'),
    (2, 'path', './~/sdk/lib'),
    (2, 'includeIgnored', true),
    (2, 'limit', 4),
    (2, 'limit', 5.0),
    (2, 'limit', null),
    (2, 'context', 1),
    (2, 'context', 2.0),
    (2, 'context', null),
    (0, 'context', null),
    (null, 'context', 0),
  ]) {
    test(
      'rejects $key rewrite to $value with context $radius before description',
      () async {
        await prepare(
          options: {
            if (value == null) 'omit': key else 'rewrite': {key: value},
          },
        );
        final run = await session(arguments: {..._query, 'context': ?radius});
        await run.start();
        expect((await _records(connection)).map((r) => r['operation']), [
          'materialize',
          'validate',
        ]);
        expect(decisions, isEmpty);
        expect(provider.requests, isEmpty);
      },
    );
  }

  for (final bad in [
    {'effectOperation': 'discovery'},
    {'effectEnvironment': 'another'},
    {'effectPath': '/sdk/lib'},
    {'effectPath': './~/sdk/lib'},
    {
      'effects': ['fileRead', 'fileMutation'],
    },
    {'uncertain': true},
  ]) {
    test('rejects $bad before permissive policy', () async {
      await prepare(options: bad);
      final run = await session(arguments: _query);
      await run.start();
      expect((await _records(connection)).map((r) => r['operation']), [
        'materialize',
        'validate',
        'describe',
      ]);
      expect(decisions, isEmpty);
      expect(provider.requests, isEmpty);
    });
  }

  test(
    'sibling tokens, foreign connections, wrong methods and selectors confer no search',
    () async {
      await prepare(
        services: [
          _content,
          _discovery,
          _searchService,
          authorizedEnvironmentReadServiceId,
        ],
        options: {'hold': 'execute', 'skipSearch': true},
      );
      final foreign = await start(
        pluginId: 'dev.test.foreign',
        extensionId: 'dev.test.foreign.tools',
      );
      final streams = [
        await events(),
        await events(index: 1, arguments: {'pattern': '*.dart'}),
        await events(index: 2, arguments: {'value': '*.dart'}),
        await events(index: 3, arguments: {'value': 'read'}),
      ];
      expect(
        (await _records(connection)).any((r) => r['operation'] == 'execute'),
        isFalse,
      );
      final pending = <Future<ToolExecutionObservation>>[];
      for (final (i, stream) in streams.indexed) {
        pending.add(collectToolExecution(stream));
        final live = await token('execute:${i + 1}');
        for (final (j, service) in [_content, _discovery].indexed) {
          if (i != j) {
            _expectDenied(
              await replay(live, service: service),
              'service_unavailable',
            );
            continue;
          }
          _expectDenied(await replay('invented', service: service));
          _expectDenied(
            await replay(live, via: foreign.connection, service: service),
          );
          _expectDenied(
            await replay(
              live,
              service: service,
              method: authorizedEnvironmentSearchServiceSearchContentId,
            ),
            'unknown_method',
          );
          for (final field in [
            'pattern',
            'path',
            'includeIgnored',
            'limit',
            'expectedProfileId',
            'scope',
            'environmentId',
            'sessionId',
            'hostInvocationContext',
          ]) {
            _expectDenied(
              await replay(live, service: service, payload: {field: 'other'}),
              'invalid_request',
            );
          }
          for (final method in [
            authorizedEnvironmentReadServiceAuthorityId,
            authorizedEnvironmentReadServiceReadFileId,
            authorizedEnvironmentReadServiceReadDirectoryId,
          ]) {
            _expectDenied(
              await _control(connection, 'replay', {
                'token': live,
                'method': method,
                'payload': {
                  if (method != authorizedEnvironmentReadServiceAuthorityId)
                    'relativePath': 'probe.txt',
                },
              }),
              'service_unavailable',
            );
          }
          for (final attempt in [
            await _control(connection, 'replay', {
              'token': live,
              'service': _externalService,
              'method': _externalMethod,
              'payload': {},
            }),
            await _control(connection, 'searchReplay', {'token': live}),
            await _control(connection, 'shellReplay', {'token': live}),
            await _processReplay(connection, live),
            await _mutationReplay(connection, live),
          ]) {
            _expectDenied(attempt, 'service_unavailable');
          }
          noOtherAccess();
        }
      }
      await control('release', 'execute');
      await Future.wait(pending);
      expect(provider.requests, isEmpty);
      expect(provider.fileEnvironmentIds, [host.environmentId]);
    },
  );

  for (final service in [_content, _discovery]) {
    test(
      '$service rejects duplicates during I/O without blocking another query',
      () async {
        await prepare(services: [service]);
        final started = Completer<void>();
        final first = StreamController<EnvironmentExternalContentSearchResult>(
          onListen: started.complete,
        );
        final files = StreamController<EnvironmentScopedFileDiscoveryResult>(
          onListen: started.complete,
        );
        final content = service == _content;
        final discovery = EnvironmentScopedFileDiscoveryResult(
          scope: EnvironmentSearchScope.parse('~/sdk/lib'),
          files: EnvironmentFileDiscoveryResult(
            paths: ['sdk/lib/file.dart'],
            limit: 5,
            coverage: EnvironmentFileDiscoveryCoverage.complete,
          ),
        );
        provider.external = first.stream;
        provider.scoped = files.stream;
        final pending = collectToolExecution(
          await events(arguments: content ? _contentQuery : _query),
        );
        await started.future.timeout(_bound);
        final live = await token();
        _expectDenied(await replay(live, service: service), 'internal_error');
        expect(provider.requests, hasLength(1));
        provider.external = Stream.value(_externalLines(context: 0));
        provider.scoped = Stream.value(discovery);
        final other = await collectToolExecution(
          await events(arguments: {..._query, 'pattern': 'other'}),
        ).timeout(_bound);
        expect(other.outcome.disposition, ToolOutcomeDisposition.success);
        expect(await token('execute:2'), isNot(live));
        if (content) {
          expect(
            provider.requests
                .cast<EnvironmentExternalContentSearchRequest>()
                .map((r) => r.context),
            [2, 0],
          );
          first.add(_externalLines());
          await first.close();
        } else {
          files.add(discovery);
          await files.close();
        }
        expect(
          (await pending).outcome.disposition,
          ToolOutcomeDisposition.success,
        );
        expect(
          provider.requests.map(
            (r) => switch (r) {
              EnvironmentExternalContentSearchRequest() => r.pattern,
              EnvironmentScopedFileDiscoveryRequest() => r.pattern,
              _ => fail('Unexpected route'),
            },
          ),
          ['SelectableRegion', 'other'],
        );
        _expectDenied(await replay(live, service: service));
      },
    );

    test(
      '$service without its provider extension fails once before EOF',
      () async {
        final baseline = ModelToolSearchProvider();
        await prepare(
          services: [service],
          baseline: baseline,
          options: {'hold': 'done'},
        );
        final pending = collectToolExecution(
          await events(arguments: service == _content ? _contentQuery : _query),
        );
        final live = await token('done');
        _expectDenied(await replay(live, service: service), 'internal_error');
        await control('release', 'done');
        final result = (await pending).outcome;
        expect(result.failureKind, ToolFailureKind.domain);
        expect(
          result.hostData['code'],
          service == _content
              ? environmentExternalContentSearchUnavailableCode
              : environmentScopedFileDiscoveryUnavailableCode,
        );
        expect(baseline.requests, isEmpty);
        noOtherAccess();
      },
    );
  }

  test('workspace result must echo radius even without hits', () async {
    await prepare();
    provider.content = Stream.value(
      EnvironmentContentSearchResult(
        matches: const [],
        limit: 5,
        coverage: EnvironmentContentSearchCoverage.complete,
        context: 0,
        contextIncomplete: false,
        contextLines: const [],
      ),
    );
    await expectLater(
      collectToolExecution(
        await events(arguments: {..._contentQuery, 'path': './~/sdk'}),
      ),
      throwsA(isA<PluginRemoteFailure>()),
    );
    expect((await _records(connection)).last.containsKey('published'), isFalse);
    expect(
      (provider.requests.single as EnvironmentContentSearchRequest).context,
      2,
    );
    noOtherAccess();
  });

  for (final problem in [
    'missing',
    'duplicate',
    'wrong scope',
    'over limit',
    'wider context',
    'narrower context',
    'late failure',
  ]) {
    test('$problem never publishes a provisional item', () async {
      await prepare();
      final entered = Completer<void>();
      final source = StreamController<EnvironmentExternalContentSearchResult>(
        sync: true,
        onListen: entered.complete,
      );
      provider.external = source.stream;
      final pending = collectToolExecution(await events());
      final failed = problem == 'late failure'
          ? null
          : expectLater(pending, throwsA(isA<PluginRemoteFailure>()));
      await entered.future.timeout(_bound);
      switch (problem) {
        case 'missing':
          break;
        case 'duplicate':
          source
            ..add(_externalLines())
            ..add(_externalLines());
        case 'wrong scope':
          source.add(_externalLines(path: '/sdk/lib'));
        case 'over limit':
          source.add(_externalLines(limit: 6));
        case 'wider context':
          source.add(_externalLines(context: 3));
        case 'narrower context':
          source.add(_externalLines(context: 1));
        case 'late failure':
          source
            ..add(_externalLines())
            ..addError(ModelToolSearchProvider.changed);
      }
      await source.close();
      if (failed != null) {
        await failed;
      } else {
        expect(
          (await pending).outcome.hostData['code'],
          environmentSearchProfileChangedCode,
        );
      }
      expect(
        (await _records(connection)).last.containsKey('published'),
        isFalse,
      );
      expect(provider.requests, hasLength(1));
      noOtherAccess();
    });
  }

  test(
    'a terminal item leaves the attempt live until EOF; a late listener cannot use it',
    () async {
      await prepare(options: {'skipSearch': true, 'hold': 'done'});
      provider.external = Stream.value(_externalLines());
      final terminal = Completer<void>();
      final pending = (await events()).forEach((event) {
        expect(event, isA<ToolExecutionTerminal>());
        terminal.complete();
      });
      await terminal.future.timeout(_bound);
      final live = await token('done');
      expect(provider.requests, isEmpty);
      _expectDenied(
        await replay(live, payload: {'context': 1}),
        'invalid_request',
      );
      expect(provider.requests, isEmpty);
      expect((await replay(live) as Map)['ok'], isTrue);
      _expectDenied(await replay(live), 'internal_error');
      await control('release', 'done');
      await pending;
      expect(
        await _control(connection, 'listenLate'),
        'host_invocation_unavailable',
      );
      expect(provider.requests, hasLength(1));
    },
  );

  for (final end in [
    'cancel',
    'reverse',
    'EOF',
    'error',
    'exit',
    'provider',
    'tool',
    'lost',
  ]) {
    test(
      '$end cancels the exact idle search without waiting for cleanup',
      () async {
        final detached = end == 'EOF' || end == 'error';
        await prepare(
          options: {
            if (detached) ...{
              'detachSearch': true,
              'hold': 'done',
              'failAfterTerminal': end == 'error',
            },
            if (end == 'reverse') ...{'cancelSearch': true, 'hold': 'done'},
            if (end == 'cancel') 'hold': 'paused',
          },
        );
        final started = Completer<void>();
        final cancelled = Completer<void>();
        final cleanup = Completer<void>();
        addTearDown(cleanup.complete);
        final source = StreamController<EnvironmentExternalContentSearchResult>(
          sync: true,
          onListen: started.complete,
          onCancel: () {
            cancelled.complete();
            return cleanup.future;
          },
        );
        provider.external = source.stream;
        final run = end == 'exit' ? await session() : null;
        final running = run?.start();
        final errors = <Object>[];
        final items = <ToolExecutionEvent>[];
        final done = Completer<void>();
        final subscription = run == null
            ? (await events()).listen(
                items.add,
                onError: errors.add,
                onDone: done.complete,
              )
            : null;
        await started.future.timeout(_bound);
        final live = await token(
          detached
              ? 'done'
              : end == 'cancel'
              ? 'paused'
              : 'execute',
        );
        if (end == 'provider' || end == 'tool') {
          source.add(_externalLines());
          subscription!.pause();
        }
        switch (end) {
          case 'cancel':
            await subscription!.cancel().timeout(_bound);
          case 'reverse':
            await control('release', 'cancel');
            await control('ready', 'done');
            _expectDenied(await replay(live), 'internal_error');
            await control('release', 'done');
          case 'EOF':
          case 'error':
            expect(cancelled.isCompleted, isFalse);
            await control('release', 'done');
          case 'exit':
            final stopped = expectLater(running!, throwsA(anything));
            run!.interruptForApplicationExit();
            await stopped.timeout(_bound);
          case 'provider':
            await host.registration.close();
          case 'tool':
            await probe.retire();
          case 'lost':
            await expectLater(
              _control(connection, 'terminate'),
              throwsA(isA<PluginRemoteFailure>()),
            );
            await connection.terminated.timeout(_bound);
        }
        await cancelled.future.timeout(_bound);
        expect(source.hasListener, isFalse);
        source
          ..add(_externalLines())
          ..addError(StateError('late failure'));
        unawaited(source.close());
        if (subscription != null && end != 'cancel') {
          if (subscription.isPaused) subscription.resume();
          await done.future.timeout(_bound);
          expect(
            items,
            detached || end == 'reverse'
                ? [isA<ToolExecutionTerminal>()]
                : isEmpty,
          );
          expect(errors, switch (end) {
            'provider' ||
            'tool' ||
            'lost' => [isA<StaleToolBindingException>()],
            'error' => [isA<PluginRemoteFailure>()],
            _ => isEmpty,
          });
        }
        if (end != 'lost') _expectDenied(await replay(live));
        expect(
          (provider.requests.single as EnvironmentExternalContentSearchRequest)
              .context,
          2,
        );
        if (end == 'EOF') {
          provider.external = Stream.value(_externalLines());
          final another = await collectToolExecution(
            await events(),
          ).timeout(_bound);
          expect(another.outcome.disposition, ToolOutcomeDisposition.success);
          expect(provider.requests, hasLength(2));
        }
      },
    );
  }
}

EnvironmentExternalContentSearchResult _externalLines({
  String path = '~/sdk/lib',
  int limit = 5,
  int context = 2,
}) {
  final scope = EnvironmentSearchScope.parse(path);
  return EnvironmentExternalContentSearchResult(
    scope: scope,
    content: EnvironmentContentSearchResult(
      matches: [
        for (var i = 1; i <= limit; i++)
          EnvironmentContentMatch(
            path: '${scope.path}/file.dart',
            lineNumber: i,
            snippet: 'SelectableRegion',
          ),
      ],
      limit: limit,
      context: context,
      contextIncomplete: false,
      contextLines: [
        for (var i = 1; i <= context; i++)
          EnvironmentContentContextLine(
            matchIndex: limit - 1,
            lineNumber: limit + i,
            snippet: 'after $i',
          ),
      ],
      coverage: EnvironmentContentSearchCoverage.complete,
    ),
  );
}
