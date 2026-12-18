import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:test/test.dart';

import 'fixed_tool_policy.dart';
import 'model_tool_host_fixture.dart';
import 'remote_tool_fixture.dart';

Future<ToolProposalResolution> searchResolution(
  MaterializedToolSet tools,
  SessionId sessionId,
  Map<String, Object?> arguments, {
  String alias = 'search',
  RunId? runId,
}) => const ToolInvocationResolver()
    .resolve(
      invocationId: ToolInvocationId('$alias-invocation'),
      proposal: ProviderToolProposal(
        providerCallId: '$alias-call',
        alias: alias,
        arguments: arguments,
      ),
      tools: tools,
      sessionId: sessionId,
      runId: runId ?? RunId('search-run'),
    )
    .timeout(remoteToolBound);

Future<ToolInvocation> resolveSearch(
  MaterializedToolSet tools,
  SessionId sessionId,
  Map<String, Object?> arguments, {
  String alias = 'search',
  RunId? runId,
}) async {
  final result = await searchResolution(
    tools,
    sessionId,
    arguments,
    alias: alias,
    runId: runId,
  );
  expect(result, isA<ResolvedToolProposal>());
  return (result as ResolvedToolProposal).invocation;
}

Future<ToolOutcome> executeSearch(
  MaterializedToolSet tools,
  SessionId sessionId, {
  String pattern = 'needle.*',
  String path = 'src',
  bool includeIgnored = false,
}) async {
  final invocation = await resolveSearch(tools, sessionId, {
    'pattern': pattern,
    'path': path,
    if (includeIgnored) 'includeIgnored': true,
  });
  return executeResolvedSearch(invocation);
}

/// Each dispatch needs a new policy decision, including after cancellation.
Future<Stream<ToolExecutionEvent>> startResolvedSearch(
  ToolInvocation invocation,
) async {
  final run = AgentRun(
    id: invocation.context.runId,
    sessionId: invocation.context.sessionId,
  )..start();
  final allowed = await const ToolPolicyGate()
      .evaluate(
        invocation: invocation,
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
        interruptionId: RunInterruptionId('unused'),
      )
      .timeout(remoteToolBound);
  return run.startToolExecution(allowed as ToolExecutionAllowed).events();
}

Future<ToolOutcome> executeResolvedSearch(ToolInvocation invocation) async {
  final observation = await collectToolExecution(
    await startResolvedSearch(invocation),
  ).timeout(remoteToolBound);
  expect(observation.progress, isEmpty);
  return observation.outcome;
}

/// A real Session catalog over a scripted Environment provider.
final class SearchContext {
  SearchContext._(this.fixture, this.provider);

  static Future<SearchContext> create({int identity = 1}) async {
    final provider = ModelToolScopedSearchProvider();
    final fixture = await createModelToolHostFixture(
      selectedProvider: provider,
      identity: identity,
    );
    addTearDown(fixture.lifecycle.close);
    return SearchContext._(fixture, provider);
  }

  final ModelToolHostFixture fixture;
  final ModelToolScopedSearchProvider provider;

  SessionId get sessionId => fixture.sessionId;

  Future<MaterializedToolSet> compose(ExtensionRegistry extensions) async =>
      (await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: fixture.runtime,
        extensions: extensions,
      )).materialize();
}
