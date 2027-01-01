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
      expect(
        await _control(connection, 'programReplay', {'token': token}),
        'service_unavailable',
      );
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

void _systemProgramCases(
  Future<PluginBackendActivation> Function({
    Map<String, Object?> options,
    ExtensionRegistry? registry,
  })
  start,
) {
  late ModelToolHostFixture fixture;
  late PluginBackendConnection connection;
  late MaterializedToolSet tools;
  late _ProgramProvider provider;
  late AgentRun run;
  var next = 0;
  const gate = ToolPolicyGate();

  Future<Object?> replay([Map<String, Object?> args = const {}]) =>
      _control(connection, 'programReplay', args);
  Future<Object?> barrier(String method, String name) =>
      _control(connection, method, {'operation': name});

  Future<void> prepare({
    String? hold,
    String? mismatch,
    ModelToolHostProvider? generated,
    ModelToolHostProvider? native,
    Map<String, Object?>? options,
  }) async {
    provider = _ProgramProvider();
    fixture = await createModelToolHostFixture(
      restoredAdditional: true,
      selectedProvider: generated ?? native ?? provider,
      generated: generated != null,
    );
    addTearDown(fixture.lifecycle.close);
    connection = (await start(
      registry: fixture.extensions,
      options: {
        ...?options,
        if (options == null) 'systemProgram': true,
        'hold': hold,
        'mismatch': mismatch,
      },
    )).connection;
    if (hold != null) addTearDown(() => barrier('release', hold));
    if (options == null) {
      expect(connection.extensionExposures.single.metadata, {
        'hostServices': [authorizedEnvironmentSystemProgramServiceId],
      });
    }
    tools = (await buildModelToolCatalogForSession(
      sessionId: fixture.sessionId,
      environmentRuntime: fixture.runtime,
      extensions: fixture.extensions,
    )).materialize();
    run = AgentRun(id: RunId('files'), sessionId: fixture.sessionId)..start();
  }

  Future<ToolProposalResolution> resolve([
    Map<String, Object?> args = const {},
    String alias = 'probe_files',
  ]) => const ToolInvocationResolver().resolve(
    invocationId: ToolInvocationId('files-${next++}'),
    proposal: ProviderToolProposal(
      providerCallId: 'files',
      alias: alias,
      arguments: args,
    ),
    tools: tools,
    runId: run.id,
    sessionId: run.sessionId,
  );

  Future<Stream<ToolExecutionEvent>> dispatch({
    String alias = 'probe_files',
    Map<String, Object?> args = const {},
  }) async {
    final resolved = await resolve(args, alias) as ResolvedToolProposal;
    final allowed = await gate.evaluate(
      invocation: resolved.invocation,
      policy: const FixedToolPolicy(ToolPolicyDecision.allow),
      interruptionId: RunInterruptionId('files-$next'),
    );
    return run.startToolExecution(allowed as ToolExecutionAllowed).events();
  }

  Future<ToolOutcome> execute() async =>
      (await collectToolExecution(await dispatch()).timeout(_bound)).outcome;

  const inspection = authorizedEnvironmentPathInspectionServiceId;
  const program = authorizedEnvironmentSystemProgramServiceId;
  const metadataOnly = {
    'inspection': true,
    'metadata': {
      'hostServices': [inspection],
    },
    'executionServices': [
      [inspection],
    ],
    'cancellableHold': true,
  };
  const split = {
    'inspection': true,
    'metadata': {
      'hostServices': [inspection, program],
    },
    'count': 2,
    'executionServices': [
      [inspection],
      [program],
    ],
  };
  const args = {'value': 'probe'};
  Future<Object?> inspect(Object? token, [String origin = 'workspace']) =>
      _control(connection, 'inspectionReplay', {
        'token': token,
        'origin': origin,
      });

  // The compiled backend holds execute open while its independent control
  // channel exercises the actual generated clients on this invocation.
  Future<({Object? token, Future<void> done})> held({
    String alias = 'probe_0',
  }) async {
    final stream = await dispatch(alias: alias, args: args);
    final done = stream.drain<void>();
    await barrier('ready', 'execute');
    return (token: (await _records(connection)).last['token'], done: done);
  }

  test(
    'inspection requires authorized listen and excludes program and reads',
    () async {
      await prepare(options: split, hold: 'execute');
      final invocation =
          (await resolve(args, 'probe_0') as ResolvedToolProposal).invocation;
      final pending =
          await gate.evaluate(
                invocation: invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                interruptionId: RunInterruptionId('inspect'),
              )
              as ToolApprovalRequired;
      run.interrupt(pending.interruption);
      await expectLater(
        invocation.tool.executable
            .execute(invocation.arguments, invocation.context)
            .drain<void>(),
        throwsStateError,
      );
      final allowed = gate.approve(
        run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: pending.interruption.id,
            toolInvocationId: invocation.id,
            approved: true,
          ),
        ),
      );
      final events = run.startToolExecution(allowed).events();
      for (final record in await _records(connection)) {
        _expectPrePolicyDenied(record);
        expect(
          (record['attempts'] as Map)['inspection'],
          'host_invocation_unavailable',
        );
      }
      expect(provider.inspections, isEmpty);
      final done = events.drain<void>();
      await barrier('ready', 'execute');
      final token = (await _records(connection)).last['token'];
      expect(await replay({'token': token}), 'service_unavailable');
      _expectDenied(
        await _control(connection, 'replay', {'token': token}),
        'service_unavailable',
      );
      expect(await inspect(token), 'inspected');
      final batch = provider.inspections.single;
      expect(batch.paths, ['~/literal', '']);
      expect(batch.excludedComponent, 'private');
      expect(provider.probes, isEmpty);
      await barrier('release', 'execute');
      await done;
      expect(await inspect(token), 'host_invocation_unavailable');
    },
  );

  test('sibling program descriptor grants no inspection', () async {
    await prepare(options: split, hold: 'execute');
    final execution = await held(alias: 'probe_1');
    expect(await inspect(execution.token), 'service_unavailable');
    expect(provider.inspections, isEmpty);
    await barrier('release', 'execute');
    await execution.done;
  });

  test('inspection cannot be combined with ordinary reads', () async {
    const mixed = [inspection, authorizedEnvironmentReadServiceId];
    await expectLater(
      prepare(
        options: const {
          'metadata': {'hostServices': mixed},
          'executionServices': [mixed],
        },
      ),
      throwsA(isA<ExtensionContractException>()),
    );
    expect(provider.inspections, isEmpty);
    expect(provider.fileEnvironmentIds, isEmpty);
  });

  for (final origin in ['home', 'filesystemRoot']) {
    test(
      'refused $origin inspection spends the attempt without forwarding',
      () async {
        await prepare(options: metadataOnly, hold: 'execute');
        final execution = await held();
        expect(await inspect(execution.token, origin), 'internal_error');
        expect(await inspect(execution.token), 'internal_error');
        expect(provider.inspections, isEmpty);
        await barrier('release', 'execute');
        await execution.done;
      },
    );
  }

  for (final proxy in [false, true]) {
    test('unsupported inspection stays explicit (generated: $proxy)', () async {
      final unsupported = _ObservationProvider();
      await prepare(
        options: metadataOnly,
        hold: 'execute',
        generated: proxy ? unsupported : null,
        native: proxy ? null : unsupported,
      );
      final execution = await held();
      expect(
        await inspect(execution.token),
        environmentPathInspectionUnavailableCode,
      );
      expect(await inspect(execution.token), 'internal_error');
      await barrier('release', 'execute');
      await execution.done;
    });
  }

  test('native inspection must echo the exact ordered batch', () async {
    await prepare(options: metadataOnly, hold: 'execute');
    provider.inspect = (request) async => _metadata(request.paths.reversed);
    final execution = await held();
    expect(await inspect(execution.token), 'internal_error');
    expect(provider.inspections, hasLength(1));
    await barrier('release', 'execute');
    await execution.done;
  });

  test(
    'pending inspection reserves once; retirement fences the late reply',
    () async {
      await prepare(options: metadataOnly, hold: 'execute');
      final reply = Completer<EnvironmentPathInspectionResult>();
      provider.inspect = (_) => reply.future;
      final execution = await held();
      final stale = expectLater(
        execution.done,
        throwsA(isA<StaleToolBindingException>()),
      );
      final pending = inspect(execution.token);
      await provider.inspecting.future.timeout(_bound);
      expect(await inspect(execution.token), 'internal_error');
      await fixture.registration.close();
      await stale.timeout(_bound);
      expect(await pending, 'host_invocation_unavailable');
      reply.complete(_metadata(provider.inspections.single.paths));
      expect(await inspect(execution.token), 'host_invocation_unavailable');
      expect(connection.isClosed, isFalse);
      expect(provider.inspections, hasLength(1));
    },
  );

  test(
    'compiled glob discards vanished files and private indexed failures',
    () async {
      await prepare(options: const {'workspaceGlob': true});
      for (final (index, expected) in [(0, 'notFound'), (1, 'invalidOutput')]) {
        provider.events = Stream.fromIterable([
          _opened(),
          _bytes(utf8.encode('a\nb.txt\x00')),
          if (index == 1) _bytes(utf8.encode('nested/source.txt\x00')),
          if (index == 1) _exit(-15, stopped: true) else _exit(0),
        ]);
        provider.inspect = (_) async => throw EnvironmentFailure(
          code: index == 0 ? 'not_found' : 'path_alias_unsupported',
          message: 'PRIVATE nested/source.txt',
          details: {'index': index},
        );
        final events = await dispatch(
          alias: 'probe_glob',
          args: const {'pattern': '**', 'limit': 1, 'includeIgnored': false},
        );
        final result = await collectToolExecution(events).timeout(_bound);
        expect(result.progress, isEmpty);
        expect(result.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(result.outcome.modelContent, expected);
        expect(result.outcome.hostData, isEmpty);
        expect(result.outcome.hostDiagnostic, isNull);
        expect(provider.inspections.last.paths, [
          'a\nb.txt',
          if (index == 1) 'nested/source.txt',
          '',
        ]);
      }
      expect(provider.inspections, hasLength(2));
      expect(
        jsonEncode(await _records(connection)),
        isNot(contains('nested/source.txt')),
      );
    },
  );

  test('only approved listen admits a probe and one matching launch', () async {
    await prepare(hold: 'done');
    final invalid = await resolve({'path': '.'}) as RejectedToolProposal;
    expect(invalid.failure.kind, ToolProposalFailureKind.invalidArguments);
    for (final decision in ['deny', 'reject', 'approve']) {
      final invocation = (await resolve() as ResolvedToolProposal).invocation;
      final result = await gate.evaluate(
        invocation: invocation,
        policy: FixedToolPolicy(
          decision == 'deny' ? ToolPolicyDecision.deny : ToolPolicyDecision.ask,
        ),
        interruptionId: RunInterruptionId(decision),
      );
      if (decision == 'deny') {
        expect(result, isA<ToolExecutionDenied>());
        continue;
      }
      final pending = (result as ToolApprovalRequired).interruption;
      run.interrupt(pending);
      expect(
        pending.effects.targets.single.uri.toString(),
        'adele-environment:/additional/',
      );
      await expectLater(
        invocation.tool.executable
            .execute(invocation.arguments, invocation.context)
            .drain<void>(),
        throwsStateError,
      );
      final resolved = run.resolveInterruption(
        ToolApprovalResolution(
          interruptionId: pending.id,
          toolInvocationId: invocation.id,
          approved: decision == 'approve',
        ),
      );
      if (decision == 'reject') {
        expect(
          () => gate.approve(resolved),
          throwsA(isA<InvalidRunOperation>()),
        );
        continue;
      }
      final dispatch = run.startToolExecution(gate.approve(resolved));
      expect(dispatch.invocation, same(invocation));
      expect(dispatch.effects, same(pending.effects));
      final events = dispatch.events();
      for (final record in await _records(connection)) {
        _expectPrePolicyDenied(record);
        expect(
          (record['attempts'] as Map)['program'],
          'host_invocation_unavailable',
        );
      }
      expect(provider.probes, isEmpty);
      expect(provider.launches, isEmpty);
      final collected = collectToolExecution(events);
      await barrier('ready', 'done');
      final token = (await _records(connection)).last['token'];
      _expectDenied(
        await _processReplay(connection, token),
        'service_unavailable',
      );
      expect(await replay({'handle': 'owned'}), 'inactive');
      expect(await replay({'launch': true}), 'internal_error');
      await barrier('release', 'done');
      final outcome = (await collected.timeout(_bound)).outcome;
      expect(outcome.modelContent, '3 files');
      expect(await replay(), 'host_invocation_unavailable');
      expect(provider.probes.single.arguments, ['--no-config', '--version']);
      final launch = provider.launches.single;
      expect(launch.probe.program, 'rg');
      expect(launch.probe.arguments, provider.probes.single.arguments);
      expect(launch.expectedObservationId, 'observed');
      expect(launch.arguments, [
        '--no-config',
        '--files',
        '--null',
        '--sort',
        'path',
      ]);
      expect(launch.workingDirectory, isNull);
      expect(provider.stops, isEmpty);
      expect(provider.processRequests, isEmpty);
    }
  });

  test('generated observation-only provider cannot execute', () async {
    final backend = _ObservationProvider();
    await prepare(generated: backend);
    expect(
      (await execute()).modelContent,
      environmentSystemProgramExecutionUnavailableCode,
    );
    expect(backend.probes, hasLength(1));
    expect(backend.processRequests, isEmpty);
  });

  test('generated proxy reports missing observation support', () async {
    await prepare(
      generated: ModelToolHostProvider(
        ProviderId('dev.adele.environment.host-test'),
      ),
    );
    expect(
      (await execute()).modelContent,
      environmentSystemProgramObservationUnavailableCode,
    );
  });

  test(
    'absence, probe failure, incompatibility and fresh drift stay distinct',
    () async {
      await prepare();
      for (final code in [
        environmentSystemProgramUnavailableCode,
        'probe_io',
        'incompatible',
      ]) {
        provider.observe = () async {
          if (code == 'incompatible') return _observation('other program');
          throw EnvironmentFailure(
            code: code,
            message: 'Observation failed',
            details: const {},
          );
        };
        expect((await execute()).modelContent, code);
      }
      expect(provider.launches, isEmpty);
      provider.observe = () async => _observation();
      provider.events = Stream.error(
        const EnvironmentFailure(
          code: 'system_program_observation_changed',
          message: 'Drift',
          details: {},
        ),
      );
      expect(
        (await execute()).modelContent,
        'system_program_observation_changed',
      );
      expect(provider.probes, hasLength(4));
      expect(provider.launches, hasLength(1));
      expect(provider.processRequests, isEmpty);
    },
  );

  for (final mismatch in ['argv', 'id', 'cwd']) {
    test('rejects mismatched $mismatch before provider launch', () async {
      await prepare(mismatch: mismatch, hold: 'done');
      final result = execute();
      await barrier('ready', 'done');
      expect(await replay({'launch': true}), 'internal_error');
      await barrier('release', 'done');
      expect(
        (await result).modelContent,
        mismatch == 'cwd'
            ? environmentSystemProgramWorkingDirectoryUnavailableCode
            : 'system_program_observation_changed',
      );
      expect(provider.probes, hasLength(1));
      expect(provider.launches, isEmpty);
    });
  }

  test(
    'malformed native streams and late failures never publish bytes',
    () async {
      await prepare();
      final valid = _programEvents();
      for (final sequence in [
        valid.skip(1),
        [valid.first, ...valid],
        valid.take(2),
        [...valid, valid.last],
        [
          ...valid,
          _bytes([1]),
        ],
        [valid.first, _bytes(List.filled(513, 1)), valid.last],
        [
          valid.first,
          _bytes([1], stderr: true),
          ...valid.skip(1),
        ],
        [...valid.take(valid.length - 1), _exit(1)],
        valid,
      ]) {
        Stream<EnvironmentSystemProgramEvent> source() async* {
          yield* Stream.fromIterable(sequence);
          if (identical(sequence, valid)) {
            throw const EnvironmentFailure(
              code: 'late',
              message: 'Late failure',
              details: {},
            );
          }
        }

        provider.events = source();
        final outcome = await execute();
        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.hostData, isEmpty);
      }
    },
  );

  test(
    'pending observation reserves the attempt and retirement fences a late reply',
    () async {
      await prepare();
      final held = Completer<EnvironmentSystemProgramObservation>();
      provider.observe = () => held.future;
      final done = expectLater(
        (await dispatch()).drain<void>(),
        throwsA(isA<StaleToolBindingException>()),
      );
      await provider.observing.future.timeout(_bound);
      expect(await replay(), 'internal_error');
      await fixture.registration.close();
      await done.timeout(_bound);
      expect(await replay(), 'host_invocation_unavailable');
      held.complete(_observation());
      await _records(connection);
      expect(provider.probes, hasLength(1));
      expect(provider.launches, isEmpty);
    },
  );

  for (final retire in [false, true]) {
    test(
      'paused stop ${retire ? 'retires without credit' : 'drains through EOF and excludes siblings'}',
      () async {
        await prepare(hold: 'paused');
        final started = Completer<void>();
        final cancelled = Completer<void>();
        final producer = StreamController<EnvironmentSystemProgramEvent>(
          sync: true,
          onListen: started.complete,
          onCancel: cancelled.complete,
        );
        addTearDown(() => producer.close().timeout(_bound));
        provider.events = producer.stream;
        final result = execute();
        final stale = retire
            ? expectLater(result, throwsA(isA<StaleToolBindingException>()))
            : null;
        await started.future.timeout(_bound);
        expect(await replay({'handle': 'owned'}), 'inactive');
        producer.add(_opened());
        producer.add(_bytes([0xff, 0]));
        await barrier('ready', 'paused'); // The accepted stop reply arrived.
        expect(producer.isPaused, isTrue);
        expect(provider.stops, ['owned']);
        expect(await replay({'handle': 'owned'}), 'duplicate');
        expect(await replay({'handle': 'foreign'}), 'inactive');
        expect(await replay({'launch': true}), 'internal_error');
        expect(provider.launches, hasLength(1));
        if (retire) {
          await fixture.registration.close();
          await cancelled.future.timeout(_bound);
          expect(
            await replay({'handle': 'owned'}),
            'host_invocation_unavailable',
          );
          expect(connection.isClosed, isFalse);
          await barrier('release', 'paused');
          await stale;
        } else {
          // The retained client now belongs to a different live invocation.
          final held = Completer<EnvironmentSystemProgramObservation>();
          provider.observe = () => held.future;
          final sibling = execute();
          await barrier('ready', 'execute:2');
          expect(await replay({'handle': 'owned'}), 'inactive');
          held.complete(_observation('incompatible'));
          expect((await sibling).modelContent, 'incompatible');
          producer.add(_bytes([1, 0x80]));
          producer.add(_bytes([0xfe, 10], stderr: true));
          producer.add(_exit(-9, stopped: true));
          expect(producer.isPaused, isTrue);
          await barrier('release', 'paused');
          await producer.close().timeout(_bound);
          expect((await result).hostData, {
            'stdout': [255, 0, 1, 128],
            'stderr': [254, 10],
            'exit': -9,
            'initial': true,
            'escalation': false,
          });
        }
        expect(provider.stops, ['owned', 'owned']);
      },
    );
  }
}

EnvironmentSystemProgramObservation _observation([
  String banner = 'ripgrep 14.1.0\n',
]) => EnvironmentSystemProgramObservation(
  observationId: 'observed',
  result: EnvironmentBufferedProcessResult(
    exitCode: 0,
    stdoutBase64: base64Encode(utf8.encode(banner)),
    stderrBase64: '',
  ),
);

class _ObservationProvider extends ModelToolHostProvider
    implements EnvironmentSystemProgramProvider {
  _ObservationProvider() : super(ProviderId('dev.adele.environment.host-test'));
  final probes = <EnvironmentSystemProgramRequest>[];
  final observing = Completer<void>();
  Future<EnvironmentSystemProgramObservation> Function() observe = () async =>
      _observation();

  @override
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    EnvironmentId id,
    EnvironmentSystemProgramRequest request,
  ) {
    expect(id.value, 'additional');
    expect(request.program, 'rg');
    probes.add(request);
    if (!observing.isCompleted) observing.complete();
    return observe();
  }
}

EnvironmentPathInspectionResult _metadata(Iterable<String> paths) =>
    EnvironmentPathInspectionResult(
      origin: EnvironmentFileOrigin.workspace,
      entries: [
        for (final path in paths)
          EnvironmentPathInspectionEntry(
            path: path,
            kind: path.isEmpty
                ? EnvironmentDirectoryEntryKind.directory
                : EnvironmentDirectoryEntryKind.file,
            observationId: 'private-id',
          ),
      ],
    );

final class _ProgramProvider extends _ObservationProvider
    implements
        EnvironmentSystemProgramExecutionProvider,
        EnvironmentPathInspectionProvider {
  final inspections = <EnvironmentPathInspectionRequest>[];
  final inspecting = Completer<void>();
  Future<EnvironmentPathInspectionResult> Function(
    EnvironmentPathInspectionRequest,
  )
  inspect = (request) async => _metadata(request.paths);

  @override
  Future<EnvironmentPathInspectionResult> inspectPaths(
    EnvironmentId id,
    EnvironmentPathInspectionRequest request,
  ) {
    expect(id.value, 'additional');
    inspections.add(request);
    if (!inspecting.isCompleted) inspecting.complete();
    return inspect(request);
  }

  final launches = <EnvironmentSystemProgramExecutionRequest>[];
  final stops = <String>[];
  Stream<EnvironmentSystemProgramEvent>? events;

  @override
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    EnvironmentId id,
    EnvironmentSystemProgramExecutionRequest request,
  ) {
    expect(id.value, 'additional');
    launches.add(request);
    return events ?? Stream.fromIterable(_programEvents());
  }

  @override
  Future<EnvironmentSystemProgramStop> stopSystemProgram(
    EnvironmentId id,
    String handle,
  ) async {
    expect(id.value, 'additional');
    stops.add(handle);
    return stops.length == 1
        ? EnvironmentSystemProgramStop.accepted
        : EnvironmentSystemProgramStop.duplicate;
  }
}

List<EnvironmentSystemProgramEvent> _programEvents() => [
  _opened(),
  _bytes(utf8.encode('a\nb.')),
  _bytes(utf8.encode('txt\x00nested/source.txt\x00z.txt\x00')),
  _exit(0),
];

EnvironmentSystemProgramEvent _opened() => EnvironmentSystemProgramEvent(
  kind: EnvironmentSystemProgramEventKind.opened,
  handle: 'owned',
  stream: null,
  bytesBase64: null,
  exitCode: null,
  stop: null,
);
EnvironmentSystemProgramEvent _bytes(List<int> bytes, {bool stderr = false}) =>
    EnvironmentSystemProgramEvent(
      kind: EnvironmentSystemProgramEventKind.bytes,
      handle: null,
      stream: stderr
          ? EnvironmentProcessOutputStream.stderr
          : EnvironmentProcessOutputStream.stdout,
      bytesBase64: base64Encode(bytes),
      exitCode: null,
      stop: null,
    );
EnvironmentSystemProgramEvent _exit(int code, {bool stopped = false}) =>
    EnvironmentSystemProgramEvent(
      kind: EnvironmentSystemProgramEventKind.completed,
      handle: null,
      stream: null,
      bytesBase64: null,
      exitCode: code,
      stop: stopped
          ? const EnvironmentSystemProgramStopEvidence(
              initialAccepted: true,
              escalationAccepted: false,
            )
          : null,
    );
