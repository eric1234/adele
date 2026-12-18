part of 'remote_model_tool_host_test.dart';

const _externalService = authorizedEnvironmentExternalFileReadServiceId;
const _externalMethod =
    authorizedEnvironmentExternalFileReadServiceReadExternalFileId;
const _home = '~/.pub-cache/pkg/%2F/\u96ea.dart';
const _root = '/.pub-cache/pkg/%2F/\u96ea.dart';
const _text = '\ufeffwidget \u96ea\r\n';

void _externalReadCases(
  Future<PluginBackendActivation> Function({
    String pluginId,
    String extensionId,
    Map<String, Object?> options,
    ExtensionRegistry? registry,
  })
  start,
) {
  late ModelToolHostFixture fixture;
  late _ExternalProvider provider;
  late PluginBackendActivation probe;
  late PluginBackendConnection connection;
  late ToolCatalog catalog;
  final decisions = <ToolAuthorizationRequest>[];

  Future<void> prepare({
    Map<String, Object?> options = const {},
    bool supported = true,
  }) async {
    decisions.clear();
    provider = _ExternalProvider();
    fixture = await createModelToolHostFixture(
      selectedProvider: supported ? provider : null,
    );
    addTearDown(fixture.lifecycle.close);
    probe = await start(
      registry: fixture.extensions,
      options: {'external': true, ...options},
    );
    connection = probe.connection;
    catalog = await buildModelToolCatalogForSession(
      sessionId: fixture.sessionId,
      environmentRuntime: fixture.runtime,
      extensions: fixture.extensions,
    );
    expect(provider.calls, isEmpty);
  }

  Future<SessionOrchestrationRun> session({
    String path = _home,
    ToolAuthorizationDecision decision = ToolAuthorizationDecision.allow,
  }) async {
    final policy = fixture.extensions.register(
      point: toolAuthorizationPolicies,
      id: ExtensionId('dev.test.policy'),
      value: ToolAuthorizationPolicyContribution(
        evaluate: (request) {
          decisions.add(request);
          expect(provider.calls, isEmpty);
          return decision;
        },
      ),
    );
    addTearDown(policy.close);
    final runId = RunId('remote-read');
    final execution = await createSessionOrchestrationRun(
      lifecycle: fixture.lifecycle,
      sessionId: fixture.sessionId,
      runId: runId,
      maxModelInvocations: 2,
      contextComposer: InferenceContextComposer(fixture.extensions),
      model: _ProbeModel(_fileProposal(path, 0)),
      toolCatalog: catalog,
      policy: ToolAuthorizationPolicyComposer(
        extensions: fixture.extensions,
        lifecycle: fixture.lifecycle,
        session: fixture.runtime.store.session(fixture.sessionId)!,
        runId: runId,
      ),
    );
    addTearDown(execution.close);
    return execution;
  }

  Future<void> resolve(SessionOrchestrationRun execution, bool approved) async {
    expect(execution.run.state, RunState.waiting);
    final pending =
        execution.run.interruptions.values.single as ToolApprovalInterruption;
    expect(pending.effects, same(decisions.single.effects));
    expect(provider.calls, isEmpty);
    expect((await _records(connection)).map((r) => r['operation']), [
      'materialize',
      'validate',
      'describe',
    ]);
    await execution.resolveApproval(
      ToolApprovalResolution(
        interruptionId: pending.id,
        toolInvocationId: pending.toolInvocationId,
        approved: approved,
      ),
    );
  }

  // Keep real catalog composition and dispatch while controlling subscription lifetime.
  Future<Stream<ToolExecutionEvent>> events(
    String path, {
    int index = 0,
  }) async {
    final run = AgentRun(
      id: RunId('run-$index-$path'),
      sessionId: fixture.sessionId,
    )..start();
    final resolved = await const ToolInvocationResolver().resolve(
      invocationId: ToolInvocationId('invocation-$index-$path'),
      proposal: _fileProposal(path, index),
      tools: catalog.materialize(),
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

  Future<Object?> read(
    String token, {
    PluginBackendConnection? via,
    String method = _externalMethod,
    Map<String, Object?> payload = const {},
  }) => _control(via ?? connection, 'replay', {
    'token': token,
    'service': _externalService,
    'method': method,
    'payload': payload,
  });

  void expectNoFallback() {
    expect(fixture.provider.fileEnvironmentIds, isEmpty);
    expect(fixture.provider.directoryEnvironmentIds, isEmpty);
    expect(fixture.provider.processEnvironmentIds, isEmpty);
    expect(fixture.provider.creations, isEmpty);
  }

  for (final (decision, path) in [
    (ToolAuthorizationDecision.allow, _home),
    (ToolAuthorizationDecision.ask, _root),
  ]) {
    test(
      '$decision uses the original decision and exact generated file after checkpoint',
      () async {
        await prepare();
        final execution = await session(
          decision: decision,
          path: path.replaceFirst('pkg/', 'pkg/./'),
        );
        provider.beforeRead = () {
          expect(
            execution.run.journal.records.last.event,
            isA<ToolExecutionStarted>(),
          );
        };
        await execution.start();
        if (decision == ToolAuthorizationDecision.ask) {
          await resolve(execution, true);
        }
        expect(execution.run.state, RunState.completed);
        expect(
          execution.lastToolOutcome!.disposition,
          ToolOutcomeDisposition.success,
        );
        expect(decisions.single.canonicalArguments, {'path': path});
        expect(
          decisions.single.effects.targets.single.uri,
          EffectTarget.externalFile(
            fixture.environmentId,
            EnvironmentFileAddress.parse(path),
          ).uri,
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
          _expectDenied((record['attempts']! as Map)['external']);
        }
        expect(records.last['arguments'], {'path': path});
        expect(records.last['external'], {
          'address': path,
          'text': _text,
          'sizeBytes': utf8.encode(_text).length,
          'revision': 'opaque:42',
        });
        _expectDenied(await read(records.last['token']! as String));
        expect(provider.calls, [(fixture.environmentId, path)]);
        expectNoFallback();
      },
    );
  }

  for (final (decision, reason) in [
    (ToolAuthorizationDecision.allow, 'target mismatch before policy'),
    (ToolAuthorizationDecision.ask, 'user rejection'),
    (ToolAuthorizationDecision.deny, 'policy denial'),
  ]) {
    test('$reason never reaches execution', () async {
      final mismatch = decision == ToolAuthorizationDecision.allow;
      await prepare(options: {if (mismatch) 'effectPath': _root});
      final execution = await session(decision: decision);
      await execution.start();
      if (decision == ToolAuthorizationDecision.ask) {
        await resolve(execution, false);
      }
      if (mismatch) {
        expect(execution.lastToolOutcome!.cause, isA<FormatException>());
        expect(decisions, isEmpty);
      } else {
        expect(decisions, hasLength(1));
        expect(
          execution.lastToolOutcome!.disposition,
          decision == ToolAuthorizationDecision.ask
              ? ToolOutcomeDisposition.userRejected
              : ToolOutcomeDisposition.policyDenied,
        );
      }
      expect((await _records(connection)).map((r) => r['operation']), [
        'materialize',
        'validate',
        'describe',
      ]);
      expect(provider.calls, isEmpty);
      expectNoFallback();
    });
  }

  test(
    'direct execution cannot substitute a workspace token or attach a reader to workspace',
    () async {
      await prepare(options: {'count': 2});
      final tools = await fixture.extensions
          .discover(modelToolContributions)
          .single
          .value
          .materialize(
            SessionModelToolHostContext(
              sessionId: fixture.sessionId,
              environmentRuntime: fixture.runtime,
            ),
          );
      final single = tools.first.executable as SingleFileReadTool;
      expect(tools.last.executable, isNot(isA<SingleFileReadTool>()));
      final context = ToolExecutionContext(
        runId: RunId('direct'),
        sessionId: fixture.sessionId,
        toolInvocationId: 'direct',
      );
      await expectLater(
        catalog
            .materialize()
            .tools
            .first
            .executable
            .execute(CanonicalToolArguments({'path': _home}), context)
            .toList(),
        throwsStateError,
      );
      await expectLater(
        single
            .execute(
              CanonicalToolArguments({'path': './~/notes'}),
              context,
              readExternalFile: () => fail('Unexpected read'),
            )
            .toList(),
        throwsStateError,
      );
      expect((await _records(connection)).map((r) => r['operation']), [
        'materialize',
        'materialize',
      ]);
      expect(provider.calls, isEmpty);
      expectNoFallback();
    },
  );

  test(
    'one descriptor narrows both ways; sibling reads and no-service calls stay separate',
    () async {
      await prepare(
        options: {
          'count': 3,
          'hold': 'execute',
          'metadata': {
            'hostServices': [
              _externalService,
              authorizedEnvironmentReadServiceId,
              authorizedEnvironmentMutationServiceId,
            ],
          },
          'executionServices': [
            [_externalService, authorizedEnvironmentReadServiceId],
            [authorizedEnvironmentReadServiceId],
            <String>[],
          ],
        },
      );
      final foreign = await start(
        pluginId: 'dev.test.foreign',
        extensionId: 'dev.test.foreign.tools',
      );
      final homeEvents = await events(_home);
      final workspaceEvents = await events('./~/notes');
      final siblingEvents = await events('ordinary', index: 1);
      final emptyEvents = await events('empty', index: 2);
      for (final record in await _records(connection)) {
        _expectPrePolicyDenied(record);
        _expectDenied((record['attempts']! as Map)['external']);
      }
      final running = collectToolExecution(homeEvents);
      final external = await token();
      _expectDenied(await read('invented'));
      _expectDenied(await read(external, via: foreign.connection));
      for (final field in [
        'path',
        'address',
        'origin',
        'environmentId',
        'sessionId',
        'providerId',
        'hostInvocationContext',
      ]) {
        _expectDenied(
          await read(external, payload: {field: 'other'}),
          'invalid_request',
        );
      }
      _expectDenied(
        await read(
          external,
          method: environmentProviderServiceReadExternalFileId,
        ),
        'unknown_method',
      );
      for (final method in [
        authorizedEnvironmentReadServiceAuthorityId,
        authorizedEnvironmentReadServiceReadFileId,
        authorizedEnvironmentReadServiceReadDirectoryId,
      ]) {
        _expectDenied(
          await _control(connection, 'replay', {
            'token': external,
            'method': method,
            'payload': {
              if (method != authorizedEnvironmentReadServiceAuthorityId)
                'relativePath': 'probe.txt',
            },
          }),
          'service_unavailable',
        );
      }
      _expectDenied(
        await _mutationReplay(connection, external),
        'service_unavailable',
      );
      _expectDenied(
        await _processReplay(connection, external),
        'service_unavailable',
      );
      for (final method in ['shellReplay', 'searchReplay']) {
        _expectDenied(
          await _control(connection, method, {'token': external}),
          'service_unavailable',
        );
      }
      expect(provider.calls, isEmpty);
      expectNoFallback();
      final workspace = collectToolExecution(workspaceEvents);
      final workspaceToken = await token('execute:2');
      _expectDenied(await read(workspaceToken), 'service_unavailable');
      final sibling = collectToolExecution(siblingEvents);
      final siblingToken = await token('execute:3');
      _expectDenied(await read(siblingToken), 'service_unavailable');
      final empty = collectToolExecution(emptyEvents);
      await control('ready', 'execute:4');
      expect((await _records(connection)).last['token'], isNull);
      await control('release', 'execute');
      await Future.wait([running, workspace, sibling, empty]);
      final executions = (await _records(
        connection,
      )).where((r) => r['operation'] == 'execute').toList();
      expect(executions[0]['external'], isNotNull);
      expect(executions[1]['workspace'], '~/notes');
      expect(executions[2]['text'], provider.sourceText);
      expect(provider.fileEnvironmentIds, [
        fixture.environmentId,
        fixture.environmentId,
      ]);
      expect(provider.directoryEnvironmentIds, [fixture.environmentId]);
      expect(provider.calls, [(fixture.environmentId, _home)]);
    },
  );

  test(
    'a duplicate fails during held I/O while another file has an independent reader',
    () async {
      await prepare();
      final held = provider.held = Completer<EnvironmentExternalTextFile>();
      final first = collectToolExecution(await events(_home));
      await provider.entered.future.timeout(_bound);
      final original = await token();
      _expectDenied(await read(original), 'internal_error');
      expect(provider.calls, [(fixture.environmentId, _home)]);
      provider.held = null;
      await collectToolExecution(await events(_root)).timeout(_bound);
      final other = (await _records(connection)).last;
      expect(other['token'], isNot(original));
      expect((other['external']! as Map)['address'], _root);
      _expectDenied(await read(other['token']! as String));
      held.complete(_externalFile(_home));
      await first;
      expect(provider.calls, [
        (fixture.environmentId, _home),
        (fixture.environmentId, _root),
      ]);
      expectNoFallback();
    },
  );

  for (final supported in [true, false]) {
    test(
      'declared ${supported ? 'failure' : 'absence'} consumes the attempt before EOF',
      () async {
        await prepare(supported: supported, options: {'hold': 'done'});
        provider.failure = const EnvironmentFailure(
          code: 'not_found',
          message: 'Missing.',
          details: {'why': 'absent'},
        );
        final running = collectToolExecution(await events(_home));
        final active = await token('done');
        _expectDenied(await read(active), 'internal_error');
        await control('release', 'done');
        final outcome = (await running).outcome;
        expect(outcome.failureKind, ToolFailureKind.domain);
        expect(outcome.hostData, {
          'code': supported
              ? 'not_found'
              : environmentExternalFileReadUnavailableCode,
          'details': {if (supported) 'why': 'absent'},
        });
        expect(provider.calls, hasLength(supported ? 1 : 0));
        expectNoFallback();
      },
    );
  }

  for (final end in ['read', 'done', 'error', 'provider', 'tool']) {
    test('unused grant between terminal item and EOF: $end', () async {
      await prepare(
        options: {
          'skipRead': true,
          'hold': 'done',
          'cancellableHold': true,
          'failAfterTerminal': end == 'error',
        },
      );
      final terminal = Completer<void>();
      final subscription = (await events(_home)).listen((event) {
        expect(event, isA<ToolExecutionTerminal>());
        terminal.complete();
      });
      final finished = subscription.asFuture<void>();
      await terminal.future.timeout(_bound);
      final active = await token('done');
      if (end == 'provider' || end == 'tool') {
        subscription.pause();
        if (end == 'provider') {
          await fixture.registration.close();
        } else {
          await probe.retire();
        }
        _expectDenied(await read(active));
        subscription.resume();
        await expectLater(finished, throwsA(isA<StaleToolBindingException>()));
      } else {
        if (end == 'read') expect((await read(active) as Map)['ok'], isTrue);
        final settled = end == 'error'
            ? expectLater(finished, throwsA(isA<PluginRemoteFailure>()))
            : finished;
        await control('release', 'done');
        await settled;
      }
      _expectDenied(await read(active));
      expect(provider.calls, hasLength(end == 'read' ? 1 : 0));
    });
  }

  for (final end in ['cancel', 'provider', 'exit', 'terminate']) {
    for (final lateFailure in [false, true]) {
      test(
        '$end revokes a held call before late ${lateFailure ? 'failure' : 'success'}',
        () async {
          await prepare(
            options: {
              'skipRead': true,
              'hold': 'execute',
              'cancellableHold': true,
            },
          );
          final held = provider.held = Completer<EnvironmentExternalTextFile>();
          final execution = end == 'exit' ? await session() : null;
          final running = execution?.start();
          final subscription = execution == null
              ? (await events(_home)).listen(null)
              : null;
          final active = await token();
          final pending = read(active);
          await provider.entered.future.timeout(_bound);
          if (end == 'terminate') {
            final failure = expectLater(
              pending,
              throwsA(isA<PluginRemoteFailure>()),
            );
            final stopped = expectLater(
              subscription!.asFuture<void>(),
              throwsA(isA<StaleToolBindingException>()),
            );
            await expectLater(
              _control(connection, 'terminate'),
              throwsA(isA<PluginRemoteFailure>()),
            );
            await Future.wait([failure, stopped]).timeout(_bound);
            await connection.terminated.timeout(_bound);
            await probe.close();
            final replacement = await start(
              registry: fixture.extensions,
              options: {'external': true},
            );
            _expectDenied(await read(active, via: replacement.connection));
            expect(await _records(replacement.connection), isEmpty);
          } else {
            switch (end) {
              case 'cancel':
                await subscription!.cancel().timeout(_bound);
              case 'provider':
                final stopped = expectLater(
                  subscription!.asFuture<void>(),
                  throwsA(isA<StaleToolBindingException>()),
                );
                await fixture.registration.close();
                await stopped.timeout(_bound);
              case 'exit':
                final stopped = expectLater(running!, throwsA(anything));
                execution!.interruptForApplicationExit();
                await stopped.timeout(_bound);
            }
            _expectDenied(await pending);
            _expectDenied(await read(active));
          }
          if (lateFailure) {
            held.completeError(StateError('private late failure'));
          } else {
            held.complete(_externalFile(_home));
          }
          await provider.settled.future.timeout(_bound);
          expect(provider.calls, [(fixture.environmentId, _home)]);
          expectNoFallback();
        },
      );
    }
  }
}

ProviderToolProposal _fileProposal(String path, int index) =>
    ProviderToolProposal(
      providerCallId: 'file',
      alias: 'probe_$index',
      arguments: {'value': path},
    );

final class _ProbeModel implements ModelPort {
  _ProbeModel(this.proposal);
  final ProviderToolProposal proposal;
  bool proposed = false;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: proposed
          ? ModelTextOutput('Done')
          : ModelToolProposalOutput(proposal),
    );
    proposed = true;
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

EnvironmentExternalTextFile _externalFile(String path) =>
    EnvironmentExternalTextFile(
      address: EnvironmentFileAddress.parse(path),
      text: _text,
      sizeBytes: utf8.encode(_text).length,
      revision: 'opaque:42',
    );

final class _ExternalProvider extends ModelToolHostProvider
    implements EnvironmentExternalFileReadProvider {
  _ExternalProvider() : super(ProviderId('dev.adele.environment.host-test'));

  final calls = <(EnvironmentId, String)>[];
  final entered = Completer<void>();
  final settled = Completer<void>();
  void Function()? beforeRead;
  Completer<EnvironmentExternalTextFile>? held;
  EnvironmentFailure? failure;

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async {
    beforeRead?.call();
    calls.add((environmentId, request.address.render()));
    if (!entered.isCompleted) entered.complete();
    try {
      if (failure case final error?) throw error;
      if (held case final pending?) return await pending.future;
      return _externalFile(request.address.render());
    } finally {
      if (!settled.isCompleted) settled.complete();
    }
  }
}
