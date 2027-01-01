part of 'remote_model_tool_host_test.dart';

void _processCases(
  Future<PluginBackendActivation> Function({
    Map<String, Object?> options,
    ExtensionRegistry? registry,
  })
  start,
) {
  late ModelToolHostFixture fixture;
  late PluginBackendConnection connection;
  late ToolCatalog captured;

  Future<ToolCatalog> catalog() => buildModelToolCatalogForSession(
    sessionId: fixture.sessionId,
    environmentRuntime: fixture.runtime,
    extensions: fixture.extensions,
  );

  Future<Object?> control(String method, String hold) =>
      _control(connection, method, {'operation': hold});

  Future<MaterializedToolSet> prepare({String? hold}) async {
    fixture = await createModelToolHostFixture(restoredAdditional: true);
    addTearDown(fixture.lifecycle.close);
    connection = (await start(
      registry: fixture.extensions,
      options: {'countFile': true, 'hold': hold, 'cancellableHold': true},
    )).connection;
    if (hold != null) addTearDown(() => control('release', hold));
    expect(connection.extensionExposures.single.metadata, {
      'hostServices': [authorizedEnvironmentProcessServiceId],
    });
    captured = await catalog();
    return captured.materialize();
  }

  ProviderToolProposal proposal(Map<String, Object?> arguments) =>
      ProviderToolProposal(
        providerCallId: 'count',
        alias: 'probe_count',
        arguments: arguments,
      );

  Future<ToolProposalResolution> resolve(
    AgentRun run,
    Map<String, Object?> arguments,
  ) => const ToolInvocationResolver()
      .resolve(
        invocationId: ToolInvocationId('count'),
        proposal: proposal(arguments),
        tools: captured.materialize(),
        runId: run.id,
        sessionId: run.sessionId,
      )
      .timeout(_bound);

  void expectRead(EffectDescription effects) {
    expect(effects.effects, {ToolEffect.fileRead});
    expect(effects.uncertainty, EffectUncertainty.none);
    final target = effects.targets.single;
    expect(target.uri.toString(), 'adele-environment:/additional/probe.txt');
    expect(target.scope, FileSystemScope.workspace);
  }

  void expectLaunch(String flag) {
    final provider = fixture.provider;
    expect(provider.processEnvironmentIds, [EnvironmentId('additional')]);
    final request = provider.processRequests.single;
    expect(request.program, '/usr/bin/wc');
    expect(request.arguments, [flag, '--', './probe.txt']);
    expect(request.relativeWorkingDirectory, '');
    expect(request.timeoutSeconds, 5);
    expect(provider.fileEnvironmentIds, isEmpty);
    expect(provider.directoryEnvironmentIds, isEmpty);
    expect(provider.creations, isEmpty);
  }

  test('rejects anything but one literal unit before description', () async {
    await prepare();
    final run = AgentRun(id: RunId('invalid'), sessionId: fixture.sessionId)
      ..start();
    for (final arguments in <Map<String, Object?>>[
      {},
      {'unit': null},
      {'unit': 1},
      {'unit': 'words'},
      {'unit': '--bytes'},
      {'unit': 'lines', 'path': '../other'},
      {'unit': 'bytes', 'environmentId': 'primary'},
    ]) {
      final rejected = await resolve(run, arguments) as RejectedToolProposal;
      expect(rejected.failure.kind, ToolProposalFailureKind.invalidArguments);
    }
    for (final record in await _records(connection)) {
      expect(record['operation'], isIn(['materialize', 'validate']));
      _expectPrePolicyDenied(record);
    }
    expect(fixture.provider.processRequests, isEmpty);
  });

  for (final disposition in [
    ToolOutcomeDisposition.policyDenied,
    ToolOutcomeDisposition.userRejected,
    ToolOutcomeDisposition.success,
  ]) {
    test(
      'Session policy sees the frozen scoped read: ${disposition.name}',
      () async {
        await prepare();
        final decisions = <ToolAuthorizationRequest>[];
        final deny = disposition == ToolOutcomeDisposition.policyDenied;
        final approve = disposition == ToolOutcomeDisposition.success;
        final policy = fixture.extensions.register(
          point: toolAuthorizationPolicies,
          id: ExtensionId('dev.test.count-policy'),
          value: ToolAuthorizationPolicyContribution(
            evaluate: (request) {
              decisions.add(request);
              return deny
                  ? ToolAuthorizationDecision.deny
                  : ToolAuthorizationDecision.ask;
            },
          ),
        );
        addTearDown(policy.close);
        final runId = RunId('count');
        final execution = await createSessionOrchestrationRun(
          lifecycle: fixture.lifecycle,
          sessionId: fixture.sessionId,
          runId: runId,
          maxModelInvocations: 2,
          contextComposer: InferenceContextComposer(fixture.extensions),
          model: _ProbeModel(proposal({'unit': 'lines'})),
          toolCatalog: captured,
          policy: ToolAuthorizationPolicyComposer(
            extensions: fixture.extensions,
            lifecycle: fixture.lifecycle,
            session: fixture.runtime.store.session(fixture.sessionId)!,
            runId: runId,
          ),
        );
        addTearDown(execution.close);
        await execution.start().timeout(_bound);
        final request = decisions.single;
        expect(request.canonicalArguments, {'unit': 'lines'});
        expectRead(request.effects);
        expect(fixture.provider.processRequests, isEmpty);
        if (!deny) {
          final run = execution.run;
          expect(run.state, RunState.waiting);
          final pending =
              run.interruptions.values.single as ToolApprovalInterruption;
          expect(pending.effects, same(request.effects));
          expect(pending.canonicalArguments, request.canonicalArguments);
          expect(
            () => pending.canonicalArguments['unit'] = 'bytes',
            throwsUnsupportedError,
          );
          Stream<EnvironmentProcessEvent> response() async* {
            expect(run.journal.records.last.event, isA<ToolExecutionStarted>());
            yield* Stream.fromIterable(_countEvents());
          }

          fixture.provider.processStream = response();
          await execution
              .resolveApproval(
                ToolApprovalResolution(
                  interruptionId: pending.id,
                  toolInvocationId: pending.toolInvocationId,
                  approved: approve,
                ),
              )
              .timeout(_bound);
        }
        expect(decisions, hasLength(1));
        expect(execution.lastToolOutcome!.disposition, disposition);
        final records = await _records(connection);
        expect(records.map((r) => r['operation']), [
          'materialize',
          'validate',
          'describe',
          if (approve) 'execute',
        ]);
        if (approve) {
          expectLaunch('-l');
          expect(execution.lastToolOutcome!.modelContent, '12');
        } else {
          expect(fixture.provider.processRequests, isEmpty);
        }
      },
    );
  }

  test(
    'approved bytes stay lazy until listen and grant only process',
    () async {
      await prepare(hold: 'done');
      final run = AgentRun(id: RunId('lazy'), sessionId: fixture.sessionId)
        ..start();
      final args = {'unit': 'bytes'};
      final resolved = await resolve(run, args) as ResolvedToolProposal;
      args['unit'] = 'lines';
      final pending =
          await const ToolPolicyGate().evaluate(
                invocation: resolved.invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                interruptionId: RunInterruptionId('approval'),
              )
              as ToolApprovalRequired;
      run.interrupt(pending.interruption);
      expectRead(pending.effects);
      expect(pending.interruption.canonicalArguments, {'unit': 'bytes'});
      expect(fixture.provider.processRequests, isEmpty);
      final approved = const ToolPolicyGate().approve(
        run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: pending.interruption.id,
            toolInvocationId: resolved.invocation.id,
            approved: true,
          ),
        ),
      );
      final dispatch = run.startToolExecution(approved);
      expect(dispatch.invocation, same(resolved.invocation));
      expect(dispatch.effects, same(pending.effects));
      final stream = dispatch.events();
      final before = await _records(connection);
      expect(before.map((r) => r['operation']), [
        'materialize',
        'validate',
        'describe',
      ]);
      for (final record in before) {
        _expectPrePolicyDenied(record);
      }
      expect(fixture.provider.processRequests, isEmpty);
      fixture.provider.processStream = Stream.fromIterable(_countEvents());
      final observation = collectToolExecution(stream);
      await control('ready', 'done');
      final records = await _records(connection);
      final executed = records.singleWhere((r) => r['operation'] == 'execute');
      expect(executed['arguments'], {'unit': 'bytes'});
      expect(executed['environmentId'], 'additional');
      expect(executed['sessionId'], fixture.sessionId.value);
      final token = executed['token']! as String;
      for (final method in ['replay', 'shellReplay', 'searchReplay']) {
        _expectDenied(
          await _control(connection, method, {'token': token}),
          'service_unavailable',
        );
      }
      _expectDenied(
        await _mutationReplay(connection, token),
        'service_unavailable',
      );
      await control('release', 'done');
      final outcome = (await observation.timeout(_bound)).outcome;
      expect(outcome.disposition, ToolOutcomeDisposition.success);
      expect(outcome.modelContent, '12');
      _expectDenied(await _control(connection, 'processReplay'));
      expectLaunch('-c');
    },
  );

  Stream<ToolExecutionEvent> execute(ToolExecutable tool) => tool.execute(
    CanonicalToolArguments({'unit': 'lines'}),
    ToolExecutionContext(
      sessionId: fixture.sessionId,
      runId: RunId('run'),
      toolInvocationId: 'count',
    ),
  );

  test(
    'a count stays provisional through process completion until clean EOF',
    () async {
      final tool = (await prepare()).tools.single.executable;
      Stream<EnvironmentProcessEvent> lateFailure() async* {
        yield* Stream.fromIterable(_countEvents());
        throw const EnvironmentFailure(
          code: 'late',
          message: 'Late failure',
          details: {},
        );
      }

      final valid = _countEvents();
      for (final stream in [
        Stream.fromIterable(valid.take(3)),
        Stream.fromIterable([...valid, valid.last]),
        Stream.fromIterable([_output('12 ./other.txt\n'), valid.last]),
        Stream.fromIterable([_output('1' * 65), valid.last]),
        Stream.fromIterable([_output('warning', stderr: true), ...valid]),
        Stream.fromIterable(_countEvents(exitCode: 1)),
        Stream.fromIterable(_countEvents(stdoutTruncated: true)),
        Stream.fromIterable(_countEvents(stderrTruncated: true)),
        lateFailure(),
      ]) {
        fixture.provider.processStream = stream;
        final calls = fixture.provider.processRequests.length;
        final result = await collectToolExecution(
          execute(tool),
        ).timeout(_bound);
        expect(result.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(result.outcome.modelContent, isNot(contains('12')));
        expect(fixture.provider.processRequests, hasLength(calls + 1));
      }
    },
  );

  for (final hold in ['execute', 'done']) {
    test('retirement at $hold revokes even without a reverse stream', () async {
      final old = (await prepare(hold: hold)).tools.single.executable;
      fixture.provider.processStream = Stream.fromIterable(_countEvents());
      final terminal = Completer<void>();
      final errors = <Object>[];
      final done = Completer<void>();
      final subscription = execute(old).listen(
        (event) {
          if (event is ToolExecutionTerminal) {
            expect(event.outcome.modelContent, '12');
            terminal.complete();
          }
        },
        onError: errors.add,
        onDone: done.complete,
      );
      addTearDown(subscription.cancel);
      await control('ready', hold);
      if (hold == 'done') await terminal.future.timeout(_bound);
      expect(done.isCompleted, isFalse);
      await fixture.registration.close();
      _expectDenied(await _control(connection, 'processReplay'));
      await done.future.timeout(_bound);
      expect(errors, [isA<StaleToolBindingException>()]);
      expect(fixture.provider.processEnvironmentIds, [
        if (hold == 'done') fixture.environmentId,
      ]);
      if (hold == 'execute') {
        await control('release', hold);
        final replacement = ModelToolHostProvider(fixture.providerId)
          ..processStream = Stream.fromIterable(_countEvents());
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
        await expectLater(
          execute(old).toList().timeout(_bound),
          throwsA(isA<StaleToolBindingException>()),
        );
        _expectDenied(await _control(connection, 'processReplay'));
        expect(replacement.processRequests, isEmpty);
        final fresh = (await catalog()).materialize().tools.single.executable;
        final result = await collectToolExecution(
          execute(fresh),
        ).timeout(_bound);
        expect(result.outcome.modelContent, '12');
        expect(replacement.processEnvironmentIds, [fixture.environmentId]);
      }
    });
  }

  test('retirement cancels paused output and revokes before resume', () async {
    final tool = (await prepare()).tools.single.executable;
    final started = Completer<void>();
    final cancelled = Completer<void>();
    final producer = StreamController<EnvironmentProcessEvent>(
      sync: true,
      onListen: started.complete,
      onCancel: cancelled.complete,
    );
    fixture.provider.processStream = producer.stream;
    addTearDown(() => producer.close().timeout(_bound));
    final progress = Completer<void>();
    final done = Completer<void>();
    final errors = <Object>[];
    late final StreamSubscription<ToolExecutionEvent> subscription;
    subscription = execute(tool).listen(
      (event) {
        expect(event, isA<ToolExecutionProgress>());
        subscription.pause();
        progress.complete();
      },
      onError: errors.add,
      onDone: done.complete,
    );
    addTearDown(() => subscription.cancel().timeout(_bound));
    await started.future.timeout(_bound);
    producer.add(_countEvents().first);
    await progress.future.timeout(_bound);
    expect(producer.isPaused, isTrue);
    await fixture.registration.close();
    await cancelled.future.timeout(_bound);
    _expectDenied(await _control(connection, 'processReplay'));
    expect(fixture.provider.processEnvironmentIds, [fixture.environmentId]);
    expect(subscription.isPaused, isTrue);
    subscription.resume();
    await done.future.timeout(_bound);
    expect(errors, [isA<StaleToolBindingException>()]);
  });
}

EnvironmentProcessEvent _output(String text, {bool stderr = false}) =>
    EnvironmentProcessEvent(
      kind: EnvironmentProcessEventKind.output,
      output: EnvironmentProcessOutput(
        stream: stderr
            ? EnvironmentProcessOutputStream.stderr
            : EnvironmentProcessOutputStream.stdout,
        text: text,
      ),
      completed: null,
    );

List<EnvironmentProcessEvent> _countEvents({
  int exitCode = 0,
  bool stdoutTruncated = false,
  bool stderrTruncated = false,
}) => [
  for (final text in ['1', '2 ./pro', 'be.txt\n']) _output(text),
  EnvironmentProcessEvent(
    kind: EnvironmentProcessEventKind.completed,
    output: null,
    completed: EnvironmentProcessCompleted(
      termination: EnvironmentProcessTermination.exited,
      exitCode: exitCode,
      stdoutTruncated: stdoutTruncated,
      stderrTruncated: stderrTruncated,
    ),
  ),
];
