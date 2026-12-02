@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/remote_search_fixture.dart';
import '../../../../../app/test/support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture([
    RemoteToolBackend.search,
  ], repository: Directory.current.parent.parent.parent.parent);
  setUpAll(remote.prepare);
  late SearchFiles files;
  late SearchContext context;
  setUp(() async {
    await remote.startHost();
    files = SearchFiles();
    context = SearchContext(files);
  });

  Future<MaterializedToolSet> compose() async => (await ModelToolComposer(
    remote.extensions,
  ).materialize(context)).materialize();

  test('real Search readiness advertises and composes without file access; '
      'describes canonical arguments without reading source', () async {
    expect((await compose()).tools, isEmpty);
    final activation = await remote.start(RemoteToolBackend.search);
    expect(activation.connection.pluginId, RemoteToolBackend.search.pluginId);
    expect(activation.connection.capabilityExposures, isEmpty);
    final exposure = activation.connection.extensionExposures.single;
    expect(exposure.extensionPointId, modelToolContributions.value);
    expect(
      exposure.extensionId,
      '${RemoteToolBackend.search.pluginId}.model-tools',
    );
    expect(exposure.serviceId, remoteModelToolServiceId);
    expect(exposure.metadata, {
      'hostServices': [authorizedEnvironmentReadServiceId],
    });
    expect(context.requested, isEmpty);
    expect(files.calls, isEmpty);

    final tools = await compose();
    expect(tools.tools.map((tool) => tool.modelDefinition.alias), [
      'search',
      'glob',
    ]);
    final search = tools.byAlias('search')!;
    expect(
      search.definition.id.value,
      '${RemoteToolBackend.search.pluginId}.search',
    );
    expect(search.modelDefinition.argumentsSchema, {
      'type': 'object',
      'required': ['pattern'],
      'properties': {
        'pattern': {'type': 'string', 'minLength': 1, 'maxLength': 256},
        'path': {'type': 'string'},
      },
      'additionalProperties': false,
    });
    expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
    expect(files.calls, isEmpty);

    final proposed = <String, Object?>{
      'pattern': 'needle.*',
      'path': './src//nested/./',
    };
    final invocation = await resolveSearch(tools, context.sessionId, proposed);
    expect(invocation.canonicalArguments, {
      'pattern': 'needle.*',
      'path': 'src/nested',
    });
    expect(invocation.proposal.arguments, proposed);
    expect(() => invocation.canonicalArguments.clear(), throwsUnsupportedError);
    final effects = await search.executable.describe(
      invocation.arguments,
      invocation.context,
    );
    expect(effects.effects, {ToolEffect.sourceRead});
    expect(effects.uncertainty, EffectUncertainty.none);
    expect(
      effects.targets.single.uri.toString(),
      'adele-environment:/${files.environmentId.value}/src/nested',
    );
    expect(
      effects.summary,
      'Search the authorized Environment scope "src/nested".',
    );
    final root = await resolveSearch(tools, context.sessionId, {
      'pattern': ' spaced ',
    });
    expect(root.canonicalArguments, {'pattern': ' spaced ', 'path': ''});
    expect(
      files.calls,
      isEmpty,
      reason: 'Validation and description do not read source.',
    );
    expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
  });

  test('plugin pattern/path validation becomes resolver invalidArguments; '
      'model-supplied authority identifiers are rejected', () async {
    await remote.start(RemoteToolBackend.search);
    final tools = await compose();
    for (final invalid in <Map<String, Object?>>[
      {},
      {'pattern': ''},
      {'pattern': '['},
      {'query': 'needle'},
      {'pattern': 'needle', 'query': 'needle'},
      {'pattern': 'a\nb'},
      {'pattern': 'a\u0000b'},
      {'pattern': 'a\u2028b'},
      {'pattern': 'x' * 257},
      {'pattern': 'needle', 'path': '/outside'},
      {'pattern': 'needle', 'path': 'src/../outside'},
      {'pattern': 'needle', 'path': 'bad\u0000path'},
      {'pattern': 'needle', 'path': 'bad\ud800'},
      {'pattern': 'needle', 'path': null},
      for (final key in ['sessionId', 'runId', 'environmentId'])
        {'pattern': 'needle', key: 'forged-authority'},
    ]) {
      final result = await searchResolution(tools, context.sessionId, invalid);
      expect(result, isA<RejectedToolProposal>(), reason: '$invalid');
      final failure = (result as RejectedToolProposal).failure;
      expect(failure.kind, ToolProposalFailureKind.invalidArguments);
      expect(failure.cause, isA<ToolArgumentValidationException>());
      expect(failure.message, isNotEmpty);
    }
    expect(files.calls, isEmpty);
    expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
    expect(
      (await executeSearch(tools, context.sessionId)).disposition,
      ToolOutcomeDisposition.success,
    );
  });

  test('server stream composes nested reads in sorted order with exact '
      'regex matches, exclusions, line numbers and bounded snippets', () async {
    await remote.start(RemoteToolBackend.search);
    files.text['src/z.txt'] = '${'x' * 600}needle regex${'😀' * 600}\n';
    files.directories['src'] = [
      searchEntry('src/z.txt'),
      searchEntry('src/nested', directory: true),
      searchEntry('src/NODE_MODULES', directory: true),
      searchEntry('src/a.txt'),
      searchEntry('src/.GiT', directory: true),
      searchEntry('src/.DART_TOOL', directory: true),
      searchEntry('src/BuIlD', directory: true),
      const EnvironmentDirectoryEntry(
        name: 'link',
        relativePath: 'src/link',
        kind: EnvironmentDirectoryEntryKind.other,
      ),
    ];
    final tools = await compose();
    final invocation = await resolveSearch(tools, context.sessionId, {
      'pattern': 'needle.*',
      'path': './src//',
    });
    final events = await invocation.tool.executable
        .execute(invocation.arguments, invocation.context)
        .toList()
        .timeout(remoteToolBound);
    expect(events, hasLength(1));
    expect(events.single, isA<ToolExecutionTerminal>());
    final outcome = (events.single as ToolExecutionTerminal).outcome;
    final matches = [
      {
        'relativePath': 'src/a.txt',
        'lineNumber': 2,
        'snippet': 'needle.* first',
      },
      {
        'relativePath': 'src/nested/b.txt',
        'lineNumber': 1,
        'snippet': 'prefix needle.* nested',
      },
      {
        'relativePath': 'src/z.txt',
        'lineNumber': 1,
        'snippet': 'needle regex${'😀' * 244}',
      },
    ];
    expect(outcome.disposition, ToolOutcomeDisposition.success);
    expect(outcome.failureKind, isNull);
    expect(outcome.effectCertainty, EffectCertainty.knownOccurred);
    expect(outcome.hostData, {
      'pattern': 'needle.*',
      'path': 'src',
      'matches': matches,
      'truncated': false,
      'incomplete': false,
      'stopReason': null,
      'stopLimit': null,
      'entriesVisited': 9,
      'searchedBytes': files.text.values.fold<int>(
        0,
        (n, s) => n + utf8.encode(s).length,
      ),
      'failedFileReads': 0,
      'failedDirectoryReads': 0,
      'environmentId': files.environmentId.value,
    });
    expect(
      outcome.modelContent,
      'Search results:\nScope: "src"\n${matches.map(jsonEncode).join('\n')}',
    );
    expect(files.calls, [
      'directory:src',
      'file:src/a.txt',
      'directory:src/nested',
      'file:src/nested/b.txt',
      'file:src/z.txt',
    ]);
    expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
    expect(() => outcome.hostData.clear(), throwsUnsupportedError);
  });

  test(
    'file scope fallback, missing scope and excluded scope retain Search semantics',
    () async {
      await remote.start(RemoteToolBackend.search);
      final tools = await compose();
      final file = await executeSearch(
        tools,
        context.sessionId,
        path: 'src/a.txt',
      );
      expect(file.disposition, ToolOutcomeDisposition.success);
      expect(file.hostData['matches'], [
        {
          'relativePath': 'src/a.txt',
          'lineNumber': 2,
          'snippet': 'needle.* first',
        },
      ]);
      expect(file.hostData['entriesVisited'], 0);
      expect(
        file.hostData['searchedBytes'],
        utf8.encode(files.text['src/a.txt']!).length,
      );
      expect(files.calls, ['directory:src/a.txt', 'file:src/a.txt']);
      files.calls.clear();
      final missing = await executeSearch(
        tools,
        context.sessionId,
        path: 'missing',
      );
      expect(missing.disposition, ToolOutcomeDisposition.failure);
      expect(missing.failureKind, ToolFailureKind.domain);
      expect(missing.hostData['code'], 'not_found');
      expect(missing.hostData['environmentId'], files.environmentId.value);
      expect(missing.hostData['matches'], isEmpty);
      expect(files.calls, ['directory:missing']);
      files.calls.clear();
      final excluded = await executeSearch(
        tools,
        context.sessionId,
        path: 'src/BuIlD',
      );
      expect(excluded.disposition, ToolOutcomeDisposition.failure);
      expect(excluded.failureKind, ToolFailureKind.domain);
      expect(excluded.effectCertainty, EffectCertainty.knownNotOccurred);
      expect(
        excluded.modelContent,
        contains('excluded by stock Search defaults'),
      );
      expect(files.calls, isEmpty);
    },
  );

  test(
    'remote outcomes distinguish match bounds from skipped failed reads',
    () async {
      await remote.start(RemoteToolBackend.search);
      files.text['many.txt'] = List.filled(101, 'needle.*').join('\n');
      final tools = await compose();
      final bounded = await executeSearch(
        tools,
        context.sessionId,
        path: 'many.txt',
      );
      expect(bounded.disposition, ToolOutcomeDisposition.success);
      expect(bounded.hostData['truncated'], isTrue);
      expect(bounded.hostData['incomplete'], isFalse);
      expect(bounded.hostData['stopReason'], 'max_matches');
      expect(bounded.hostData['stopLimit'], 100);
      expect(bounded.hostData['matches'], [
        for (var line = 1; line <= 100; line++)
          {
            'relativePath': 'many.txt',
            'lineNumber': line,
            'snippet': 'needle.*',
          },
      ]);
      expect(
        bounded.modelContent,
        contains('Search truncated: max_matches limit (100) reached.'),
      );
      files.calls.clear();
      files.directories['src']!.add(searchEntry('src/unreadable.txt'));
      final partial = await executeSearch(tools, context.sessionId);
      expect(partial.disposition, ToolOutcomeDisposition.success);
      expect(partial.hostData['truncated'], isFalse);
      expect(partial.hostData['incomplete'], isTrue);
      expect(partial.hostData['stopReason'], isNull);
      expect(partial.hostData['failedFileReads'], 1);
      expect(partial.hostData['matches'], hasLength(2));
      expect(partial.modelContent, contains('Search incomplete:'));
      expect(
        partial.modelContent,
        contains('no search resource limit stopped it.'),
      );
    },
  );
}
