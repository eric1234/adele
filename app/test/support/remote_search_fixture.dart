import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:test/test.dart';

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

Future<ToolOutcome> executeResolvedSearch(ToolInvocation invocation) async {
  final observation = await collectToolExecution(
    invocation.tool.executable.execute(
      invocation.arguments,
      invocation.context,
    ),
  ).timeout(remoteToolBound);
  expect(observation.progress, isEmpty);
  return observation.outcome;
}

/// Real Session facets over a scripted provider, without any wider grants.
final class SearchContext implements ModelToolHostContext {
  SearchContext._(this.fixture, this.provider)
    : authority = SessionModelToolHostContext(
        sessionId: fixture.sessionId,
        environmentRuntime: fixture.runtime,
      );

  static Future<SearchContext> create({int identity = 1}) async {
    final provider = ModelToolSearchProvider();
    final fixture = await createModelToolHostFixture(
      selectedProvider: provider,
      identity: identity,
    );
    return SearchContext._(fixture, provider);
  }

  final ModelToolHostFixture fixture;
  final ModelToolSearchProvider provider;
  SessionModelToolHostContext authority;
  final requested = <Type>[];

  @override
  SessionId get sessionId => fixture.sessionId;

  @override
  Future<T> requireHostService<T extends Object>() {
    requested.add(T);
    if (T != AuthorizedEnvironmentSearchDescriptionFacet &&
        T != AuthorizedEnvironmentSearchFacet) {
      throw StateError('No authority granted for $T.');
    }
    return authority.requireHostService<T>();
  }
}
