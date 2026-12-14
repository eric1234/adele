import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:command_tools_contract/command_tools_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'fixed_tool_policy.dart';
import 'git_worktree_fixture.dart';
import 'remote_tool_fixture.dart';

int _nextCommandInvocation = 0;

Future<Link> startSelectedShellHost(RemoteToolFixture remote) async {
  final home = await Directory.systemTemp.createTemp('adele-remote-home-');
  addTearDown(() => home.delete(recursive: true));
  final selectedShell = Link('${home.path}/selected-shell');
  if (Platform.isLinux) await selectedShell.create('/bin/sh');
  await remote.startHost(
    environment: Platform.isLinux
        ? {
            'HOME': home.path,
            'SHELL': selectedShell.path,
            'PATH': '/usr/bin:/bin',
          }
        : null,
  );
  return selectedShell;
}

Future<PluginBackendActivation> startWithProjectStorage(
  RemoteToolFixture remote,
  RemoteToolBackend backend,
  ProductLifecycleCoordinator lifecycle, {
  List<String> arguments = const [],
}) => remote.start(
  backend,
  arguments: arguments,
  createInfrastructureServices: (connection) =>
      projectStorageServices(lifecycle, connection),
);

Future<
  ({
    ObservedCommandProcess process,
    MaterializedToolSet tools,
    PluginBackendActivation command,
    PluginBackendActivation git,
    Directory worktree,
    SessionModelToolHostContext context,
    ProductLifecycleCoordinator lifecycle,
  })
>
createCommandFixture(RemoteToolFixture remote) async {
  final container = await Directory.systemTemp.createTemp('adele-command-git-');
  addTearDown(() => container.delete(recursive: true));
  final source = await Directory('${container.path}/source').create();
  await Directory('${source.path}/nested').create();
  await File('${source.path}/nested/source.txt').writeAsString('Task source\n');
  await runFixtureGit(source, ['init']);
  await runFixtureGit(source, ['add', '.']);
  await runFixtureGit(source, [
    '-c',
    'user.name=ADELE Test',
    '-c',
    'user.email=adele@example.invalid',
    'commit',
    '-m',
    'Command fixture',
  ]);
  late final PluginBackendActivation git;
  addTearDown(ChatStrategyPlugin().activate(remote.extensions).close);
  final lifecycle = ProductLifecycleCoordinator.generated(
    store: InMemoryProductStore(),
    registry: remote.capabilities,
    extensions: remote.extensions,
    ids: MonotonicProductIdSource(seed: 'remote-command'),
    captureEstablishmentOwner: (binding) => gitEstablishmentOwner(git, binding),
  );
  addTearDown(lifecycle.close);
  git = await startWithProjectStorage(remote, RemoteToolBackend.git, lifecycle);
  final command = await startWithProjectStorage(
    remote,
    RemoteToolBackend.command,
    lifecycle,
  );
  final project = lifecycle.createProject(source.uri);
  final created = await lifecycle.createTask(
    projectId: project.id,
    title: 'Command',
  );
  final session = lifecycle.createSession(
    taskId: created.task.id,
    strategyId: chatStrategyId,
  );
  final context = SessionModelToolHostContext(
    sessionId: session.id,
    environmentRuntime: lifecycle.environmentRuntime,
  );
  final process = ObservedCommandProcess(
    context,
    await context.requireHostService<AuthorizedEnvironmentProcessFacet>(),
  );
  final tools = (await ModelToolComposer(
    remote.extensions,
  ).materialize(process)).materialize();
  // A fresh context is required after provider replacement; the first remains exact.
  return (
    process: process,
    tools: tools,
    command: command,
    git: git,
    lifecycle: lifecycle,
    worktree: Directory(gitWorktreeFixturePath(project, created.environment)),
    context: SessionModelToolHostContext(
      sessionId: session.id,
      environmentRuntime: lifecycle.environmentRuntime,
    ),
  );
}

const retainedOutputDiagnostic = 'ADELE_RETAINED_MIDDLE_DIAGNOSTIC';

Future<({ToolInvocation invocation, ToolOutcome outcome, String output})>
captureDiagnosticOutput(
  MaterializedToolSet tools,
  ObservedCommandProcess process,
  Directory worktree,
) async {
  final output =
      '${[...List.filled(80, 'padding ${'x' * 80}'), 'context before 1', '$retainedOutputDiagnostic 1', 'context after 1', 'between diagnostics', 'context before 2', '$retainedOutputDiagnostic 2', 'context after 2', ...List.filled(80, 'padding ${'y' * 80}')].join('\n')}\n';
  // Keep the diagnostic out of argv, which is itself part of the model preview.
  await File(
    '${worktree.path}/retained-output.sh',
  ).writeAsString("printf '%s' '$output'\nexit 7\n");
  final invocation = await commandInvocation(tools, process.sessionId, {
    'program': '/bin/sh',
    'arguments': ['retained-output.sh'],
  });
  final run = AgentRun(
    id: invocation.context.runId,
    sessionId: process.sessionId,
  )..start();
  final pending = await const ToolPolicyGate().evaluate(
    invocation: invocation,
    policy: const FixedToolPolicy(ToolPolicyDecision.ask),
    interruptionId: RunInterruptionId('capture-output-approval'),
  );
  expect(pending, isA<ToolApprovalRequired>());
  run.interrupt((pending as ToolApprovalRequired).interruption);
  final approved = const ToolPolicyGate().approve(
    run.resolveInterruption(
      ToolApprovalResolution(
        interruptionId: pending.interruption.id,
        toolInvocationId: invocation.id,
        approved: true,
      ),
    ),
  );
  final observation = await collectToolExecution(
    run.startToolExecution(approved).events(),
  ).timeout(remoteToolBound);
  expect(observation.outcome.disposition, ToolOutcomeDisposition.success);
  expect(observation.progress, isEmpty);
  run.complete();
  return (invocation: invocation, outcome: observation.outcome, output: output);
}

Map<String, Object?> commandOutputJson(String text) =>
    Map<String, Object?>.from(jsonDecode(text) as Map);

Map<String, Object?> commandOutputReference(String modelContent) {
  const prefix = 'Retained command output: ';
  final line = const LineSplitter()
      .convert(modelContent)
      .singleWhere((line) => line.startsWith(prefix));
  final reference = commandOutputJson(line.substring(prefix.length));
  expect(reference.keys, unorderedEquals(['runId', 'toolInvocationId']));
  for (final value in reference.values) {
    expect(
      value,
      isA<String>().having((text) => text.isNotEmpty, 'nonempty', true),
    );
  }
  return reference;
}

Future<ToolProposalResolution> commandOutputSearchResolution(
  MaterializedToolSet tools,
  AgentRun run,
  Map<String, Object?> arguments, {
  ProviderToolProposal? proposal,
}) {
  final index = _nextCommandInvocation++;
  return const ToolInvocationResolver()
      .resolve(
        invocationId: ToolInvocationId('output-search-invocation-$index'),
        proposal:
            proposal ??
            ProviderToolProposal(
              providerCallId: 'output-search-call-$index',
              alias: 'search_command_output',
              arguments: arguments,
            ),
        tools: tools,
        sessionId: run.sessionId,
        runId: run.id,
      )
      .timeout(remoteToolBound);
}

Future<({ToolInvocation invocation, ToolOutcome outcome})> searchCommandOutput(
  MaterializedToolSet tools,
  AgentRun run,
  Map<String, Object?> arguments, {
  ProviderToolProposal? proposal,
}) async {
  final resolved = await commandOutputSearchResolution(
    tools,
    run,
    arguments,
    proposal: proposal,
  );
  expect(resolved, isA<ResolvedToolProposal>());
  final invocation = (resolved as ResolvedToolProposal).invocation;
  final allowed = await const ToolPolicyGate().evaluate(
    invocation: invocation,
    policy: const FixedToolPolicy(ToolPolicyDecision.allow),
    interruptionId: RunInterruptionId('output-search-${invocation.id.value}'),
  );
  expect(allowed, isA<ToolExecutionAllowed>());
  expect(allowed.effects.effects, {ToolEffect.resourceInspection});
  expect(allowed.effects.uncertainty, EffectUncertainty.none);
  final observation = await collectToolExecution(
    run.startToolExecution(allowed as ToolExecutionAllowed).events(),
  ).timeout(remoteToolBound);
  expect(observation.progress, isEmpty);
  return (invocation: invocation, outcome: observation.outcome);
}

Future<Map<String, Object?>> commandOutputSnapshot(
  PluginBackendConnection connection,
  SessionId sessionId,
  Map<String, Object?> reference,
) async {
  final client = CommandOutputServiceClient(
    connection.channelFor(
      connection.defaultConfigurationContext,
      commandOutputServiceId,
    ),
  );
  final runId = reference['runId']! as String;
  final invocationId = reference['toolInvocationId']! as String;
  final state = await client
      .getState(sessionId.value, runId, invocationId)
      .timeout(remoteToolBound);
  expect(state.state, 'complete');
  final chunks = <Map<String, Object?>>[];
  var cursor = 0;
  while (true) {
    final page = await client
        .readAfter(
          sessionId.value,
          runId,
          invocationId,
          cursor,
          commandOutputPageChunks,
          commandOutputPageCodeUnits,
        )
        .timeout(remoteToolBound);
    expect(page.state.version, state.version);
    expect(page.state.highWater, state.highWater);
    if (page.chunks.isEmpty) break;
    for (final chunk in page.chunks) {
      expect(chunk.cursor, ++cursor);
      chunks.add({
        'cursor': chunk.cursor,
        'stream': chunk.stream,
        'text': chunk.text,
      });
    }
  }
  expect(cursor, state.highWater);
  expect(
    chunks.fold(0, (sum, chunk) => sum + (chunk['text']! as String).length),
    state.totalCodeUnits,
  );
  return {
    'state': {
      'sessionId': state.sessionId,
      'runId': state.runId,
      'toolInvocationId': state.toolInvocationId,
      'state': state.state,
      'version': state.version,
      'highWater': state.highWater,
      'totalCodeUnits': state.totalCodeUnits,
      'program': state.program,
      'argumentsJson': state.argumentsJson,
      'workingDirectory': state.workingDirectory,
      'environmentId': state.environmentId,
      'timeoutSeconds': state.timeoutSeconds,
      'termination': state.termination,
      'exitCode': state.exitCode,
      'failure': state.failure,
    },
    'chunks': chunks,
  };
}

EnvironmentEstablishmentOwner? gitEstablishmentOwner(
  PluginBackendActivation activation,
  ProviderBinding binding,
) {
  if (!activation.ownsProvider(binding)) return null;
  return EnvironmentEstablishmentOwner(
    pluginId: PluginId(activation.connection.pluginId),
    validate: () {
      if (!activation.ownsProvider(binding)) {
        throw StateError('Environment owner retired.');
      }
    },
  );
}

Future<ToolInvocation> commandInvocation(
  MaterializedToolSet tools,
  SessionId sessionId,
  Map<String, Object?> arguments,
) async =>
    (await const ToolInvocationResolver().resolve(
              invocationId: ToolInvocationId(
                'command-invocation-${_nextCommandInvocation++}',
              ),
              proposal: ProviderToolProposal(
                providerCallId: 'command-call',
                alias: 'run_command',
                arguments: arguments,
              ),
              tools: tools,
              sessionId: sessionId,
              runId: RunId('command-run'),
            )
            as ResolvedToolProposal)
        .invocation;

final class ObservedCommandProcess
    implements
        ModelToolHostContext,
        AuthorizedEnvironmentProcessFacet,
        AuthorizedEnvironmentShellFacet {
  ObservedCommandProcess(this.context, this.delegate);
  final SessionModelToolHostContext context;
  final AuthorizedEnvironmentProcessFacet delegate;
  AuthorizedEnvironmentShellFacet? _shell;
  final requested = <Type>[];
  final events = <EnvironmentProcessEvent>[];
  void Function(EnvironmentProcessEvent)? onEvent;
  int opens = 0;
  int shellOpens = 0;
  @override
  SessionId get sessionId => delegate.sessionId;
  @override
  EnvironmentId get environmentId => delegate.environmentId;
  @override
  void validateBinding() => delegate.validateBinding();
  @override
  Future<T> requireHostService<T extends Object>() async {
    requested.add(T);
    if (T == AuthorizedEnvironmentProcessFacet) return this as T;
    if (T == AuthorizedEnvironmentShellDescriptionFacet) {
      return context.requireHostService<T>();
    }
    if (T == AuthorizedEnvironmentShellFacet) {
      _shell ??= await context
          .requireHostService<AuthorizedEnvironmentShellFacet>();
      return this as T;
    }
    throw StateError('Command requested unrelated authority $T.');
  }

  @override
  void Function() onRetire(void Function() observer) =>
      _shell!.onRetire(observer);

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  ) {
    shellOpens++;
    return _shell!.runShellCommand(request).map((event) {
      events.add(event);
      onEvent?.call(event);
      return event;
    });
  }

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  ) {
    opens++;
    return delegate.runForegroundProcess(request).map((event) {
      events.add(event);
      onEvent?.call(event);
      return event;
    });
  }
}

Future<void> runFixtureGit(Directory source, List<String> arguments) async {
  final result = await Process.run('git', ['-C', source.path, ...arguments]);
  expect(result.exitCode, 0, reason: 'git $arguments: ${result.stderr}');
}
