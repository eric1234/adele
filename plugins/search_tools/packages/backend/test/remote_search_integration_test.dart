@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/remote_search_fixture.dart';
import '../../../../../app/test/support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture([
    RemoteToolBackend.search,
  ], repository: Directory.current.parent.parent.parent.parent);
  setUpAll(remote.prepare);
  late SearchContext context;
  setUp(() async {
    await remote.startHost();
    context = await SearchContext.create();
  });

  Future<MaterializedToolSet> compose([SearchContext? capture]) async =>
      (await ModelToolComposer(
        remote.extensions,
      ).materialize(capture ?? context)).materialize();

  test(
    'readiness is independent of search availability; only declared absence omits both tools',
    () async {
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
        'hostServices': [authorizedEnvironmentSearchServiceId],
      });
      expect(context.requested, isEmpty);
      final provider = context.provider;
      expect(provider.descriptions, isEmpty);
      provider.description = Future.error(
        const EnvironmentFailure(
          code: environmentSearchUnavailableCode,
          message: 'No compatible search.',
          details: {},
        ),
      )..ignore();
      expect((await compose()).tools, isEmpty);
      expect(context.requested, [
        AuthorizedEnvironmentSearchDescriptionFacet,
        AuthorizedEnvironmentSearchFacet,
      ]);
      expect(activation.connection.isClosed, isFalse);
      final error = StateError('discovery lost');
      provider.description = Future.error(error)..ignore();
      await expectLater(compose(), throwsA(same(error)));
      provider.description = null;
      final tools = await compose();
      expect(tools.tools.map((tool) => tool.modelDefinition.alias), [
        'search',
        'glob',
      ]);
      for (final alias in ['search', 'glob']) {
        final tool = tools.byAlias(alias)!;
        expect(
          tool.definition.id.value,
          '${RemoteToolBackend.search.pluginId}.$alias',
        );
        expect(tool.modelDefinition.argumentsSchema, {
          'type': 'object',
          'required': ['pattern'],
          'properties': {
            'pattern': {'type': 'string', 'minLength': 1, 'maxLength': 512},
            if (alias == 'search')
              'path': {
                'type': 'string',
                'maxLength': environmentDiscoveryPathByteLimit,
              },
            'includeIgnored': {'type': 'boolean', 'default': false},
          },
          'additionalProperties': false,
        });
      }
      expect(
        provider.descriptions,
        List.filled(3, context.fixture.environmentId),
      );
      expect(provider.requests, isEmpty);
    },
  );

  test(
    'a route and profile are not execution authority on the prepared backend',
    () async {
      final activation = await remote.start(RemoteToolBackend.search);
      final client = RemoteModelToolServiceClient(
        activation.connection.channelFor(
          activation.connection.defaultConfigurationContext,
          remoteModelToolServiceId,
        ),
      );
      final descriptors = await client.materialize(
        RemoteModelToolMaterialization(
          sessionId: context.sessionId.value,
          environmentId: context.fixture.environmentId.value,
          shellProfile: null,
          searchProfile: RemoteEnvironmentSearchProfile.fromLocal(
            context.provider.profile,
          ),
        ),
      );
      expect(descriptors, hasLength(2));
      for (final descriptor in descriptors) {
        final route = descriptor.routeId;
        expect(descriptor.executionHostServices, [
          authorizedEnvironmentSearchServiceId,
        ]);
        final args = await client.validateAndNormalize(route, {
          'pattern': 'needle',
        });
        await expectLater(
          client.validateAndNormalize('$route!', {'pattern': 'needle'}),
          throwsA(
            isA<AdeleRemoteFailure>().having(
              (e) => e.declaredFailureType,
              'type',
              isNull,
            ),
          ),
        );
        final expired = await client
            .execute(
              route,
              args,
              context.sessionId.value,
              'forged-run',
              'forged-invocation',
              context.fixture.environmentId.value,
              'invented-token',
            )
            .single
            .timeout(remoteToolBound);
        expect(
          expired.outcome!.failureKind,
          RemoteToolFailureKind.infrastructure,
        );
        expect(
          expired.outcome!.effectCertainty,
          RemoteEffectCertainty.uncertain,
        );
        expect(expired.outcome!.hostData, isNot(contains('coverage')));
      }
      expect(context.requested, isEmpty);
      expect(context.provider.requests, isEmpty);
    },
  );

  for (final alias in ['search', 'glob']) {
    final content = alias == 'search';
    test(
      '$alias rejects structural errors and authority fields but leaves syntax to the provider',
      () async {
        await remote.start(RemoteToolBackend.search);
        final tools = await compose();
        for (final invalid in <Map<String, Object?>>[
          {},
          {'pattern': ''},
          {'pattern': 'x' * 513},
          {'pattern': 'bad\ud800'},
          {'pattern': 'a\u0000b'},
          {'pattern': 'needle', 'includeIgnored': 'true'},
          {'pattern': 'needle', 'query': 'needle'},
          if (content) ...[
            {'pattern': 'a\nb'},
            {'pattern': 'needle', 'path': '/outside'},
            {'pattern': 'needle', 'path': 'src/../outside'},
            {'pattern': 'needle', 'path': 'bad\ud800'},
            {'pattern': 'needle', 'path': null},
          ] else ...[
            {'pattern': '../outside'},
            {'pattern': '*', 'path': ''},
          ],
          for (final key in [
            'sessionId',
            'runId',
            'environmentId',
            'profileId',
            'expectedProfileId',
            'hostInvocationContext',
          ])
            {'pattern': 'needle', key: 'forged-authority'},
        ]) {
          final result = await searchResolution(
            tools,
            context.sessionId,
            invalid,
            alias: alias,
          );
          expect(result, isA<RejectedToolProposal>(), reason: '$invalid');
          final failure = (result as RejectedToolProposal).failure;
          expect(failure.kind, ToolProposalFailureKind.invalidArguments);
          expect(failure.cause, isA<ToolArgumentValidationException>());
          expect(failure.message, isNotEmpty);
        }
        final invocation = await resolveSearch(tools, context.sessionId, {
          'pattern': '[',
        }, alias: alias);
        expect(invocation.canonicalArguments, {
          'pattern': '[',
          if (content) 'path': '',
          'includeIgnored': false,
        });
        expect(context.provider.requests, isEmpty);
        const invalid = EnvironmentFailure(
          code: 'search_invalid_pattern',
          message: 'Invalid pattern.',
          details: {'reason': 'syntax'},
        );
        if (content) {
          context.provider.content = Stream.error(invalid);
        } else {
          context.provider.files = Stream.error(invalid);
        }
        final failure = await executeResolvedSearch(invocation);
        expect(failure.failureKind, ToolFailureKind.domain);
        expect(failure.effectCertainty, EffectCertainty.uncertain);
        expect(failure.hostData['code'], invalid.code);
        expect(failure.hostData['details'], invalid.details);
        expect(failure.cause, isNull);
        expect(failure.hostData, isNot(contains('coverage')));
        expect(context.provider.requests, hasLength(1));
      },
    );

    test(
      '$alias needs only a certain source read; denial and pending approval start nothing',
      () async {
        await remote.start(RemoteToolBackend.search);
        final tools = await compose();
        const scope = 'build/ [literal] ';
        final pattern = content ? r' \bneedle\b ' : 'build/**/*.txt';
        final proposed = <String, Object?>{
          'pattern': pattern,
          if (content) 'path': './$scope//./',
          'includeIgnored': true,
        };
        final invocation = await resolveSearch(
          tools,
          context.sessionId,
          proposed,
          alias: alias,
        );
        final canonical = {...proposed, if (content) 'path': scope};
        expect(invocation.canonicalArguments, canonical);
        expect(invocation.proposal.arguments, proposed);
        expect(
          () => invocation.canonicalArguments.clear(),
          throwsUnsupportedError,
        );
        const gate = ToolPolicyGate();
        final deny =
            await gate.evaluate(
                  invocation: invocation,
                  policy: const FixedToolPolicy(ToolPolicyDecision.deny),
                  interruptionId: RunInterruptionId('deny'),
                )
                as ToolExecutionDenied;
        expect(deny.outcome.disposition, ToolOutcomeDisposition.policyDenied);
        final ask =
            await gate.evaluate(
                  invocation: invocation,
                  policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                  interruptionId: RunInterruptionId('ask'),
                )
                as ToolApprovalRequired;
        expect(ask.effects.effects, {ToolEffect.sourceRead});
        expect(ask.effects.uncertainty, EffectUncertainty.none);
        expect(ask.effects.targets.single.uri.pathSegments, [
          context.fixture.environmentId.value,
          if (content) ...scope.split('/'),
        ]);
        expect(ask.effects.summary, contains('project ignores disabled'));
        final run =
            AgentRun(id: invocation.context.runId, sessionId: context.sessionId)
              ..start()
              ..interrupt(ask.interruption);
        expect(run.state, RunState.waiting);
        final provider = context.provider;
        expect(provider.requests, isEmpty);
        final approved = gate.approve(
          run.resolveInterruption(
            ToolApprovalResolution(
              interruptionId: ask.interruption.id,
              toolInvocationId: invocation.id,
              approved: true,
            ),
          ),
        );
        final events = run.startToolExecution(approved).events();
        expect(provider.requests, isEmpty);
        const name = 'a"\n.txt';
        final path = content ? '$scope/$name' : 'build/src/$name';
        const snippet = 'prefix \t"needle"';
        if (content) {
          provider.content = Stream.value(
            EnvironmentContentSearchResult(
              matches: [
                EnvironmentContentMatch(
                  path: path,
                  lineNumber: 7,
                  snippet: snippet,
                ),
              ],
              coverage: EnvironmentContentSearchCoverage.complete,
            ),
          );
        } else {
          provider.files = Stream.value(
            EnvironmentFileDiscoveryResult(
              paths: [path],
              coverage: EnvironmentFileDiscoveryCoverage.complete,
            ),
          );
        }
        final terminal =
            await events.single.timeout(remoteToolBound)
                as ToolExecutionTerminal;
        final outcome = terminal.outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.success);
        expect(outcome.effectCertainty, EffectCertainty.knownOccurred);
        final match = {
          'relativePath': path,
          if (content) ...{
            'lineNumber': 7,
            'snippet': snippet,
          } else
            'kind': 'file',
        };
        expect(outcome.hostData, {
          ...canonical,
          'environmentId': context.fixture.environmentId.value,
          'engine': provider.profile.engine,
          'version': provider.profile.version,
          'matches': [match],
          'coverage': 'complete',
          'truncated': false,
          'retainedCount': 1,
        });
        expect(() => outcome.hostData.clear(), throwsUnsupportedError);
        expect(
          outcome.modelContent,
          content
              ? 'Search results:\nScope: ${jsonEncode(scope)}\n'
                    'Project ignores: disabled.\nFile: ${jsonEncode(path)}\n'
                    '7: ${jsonEncode(snippet)}\nComplete.'
              : 'Glob results:\nPattern: ${jsonEncode(pattern)}\n'
                    'Project ignores: disabled.\nFiles:\n${jsonEncode(path)}\nComplete.',
        );
        expect(provider.descriptions, [context.fixture.environmentId]);
        expect(provider.environments, [context.fixture.environmentId]);
        if (content) {
          final request =
              provider.requests.single as EnvironmentContentSearchRequest;
          expect(request.expectedProfileId, provider.profile.profileId);
          expect(request.pattern, pattern);
          expect(request.relativePath, scope);
          expect(request.includeIgnored, isTrue);
        } else {
          final request =
              provider.requests.single as EnvironmentFileDiscoveryRequest;
          expect(request.expectedProfileId, provider.profile.profileId);
          expect(request.pattern, pattern);
          expect(request.includeIgnored, isTrue);
        }
        expect(context.requested, [
          AuthorizedEnvironmentSearchDescriptionFacet,
          AuthorizedEnvironmentSearchFacet,
        ]);
        expect(provider.fileEnvironmentIds, isEmpty);
        expect(provider.directoryEnvironmentIds, isEmpty);
        expect(provider.processEnvironmentIds, isEmpty);
      },
    );
  }

  test(
    'one backend retains independent Sessions and catalogs without retrying obsolete profiles',
    () async {
      await remote.start(RemoteToolBackend.search);
      final other = await SearchContext.create(identity: 2);
      other.provider.profile = EnvironmentSearchProfile(
        profileId: 'second',
        engine: 'other',
        version: '2',
      );
      final old = await compose();
      final sibling = await compose(other);
      final provider = context.provider;
      provider.profile = EnvironmentSearchProfile(
        profileId: 'replacement',
        engine: 'next',
        version: '3',
      );
      final fresh = await compose();

      final changed = await executeSearch(old, context.sessionId);
      expect(changed.failureKind, ToolFailureKind.domain);
      expect(changed.hostData['code'], environmentSearchProfileChangedCode);
      expect(changed.hostData['engine'], 'fixture');
      expect(changed.hostData['version'], '1');
      expect(changed.hostData, isNot(contains('coverage')));
      expect(
        (provider.requests.single as EnvironmentContentSearchRequest)
            .expectedProfileId,
        'first',
      );

      other.provider.files = Stream.value(
        EnvironmentFileDiscoveryResult(
          paths: List.generate(
            100,
            (i) => 'lib/${i.toString().padLeft(2, '0')}.dart',
          ),
          coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
        ),
      );
      final bounded = await executeResolvedSearch(
        await resolveSearch(sibling, other.sessionId, {
          'pattern': '**/*.dart',
        }, alias: 'glob'),
      );
      expect(bounded.hostData['coverage'], 'matchLimit');
      expect(bounded.hostData['truncated'], isTrue);
      expect(bounded.hostData['retainedCount'], 100);
      expect(bounded.hostData['engine'], 'other');
      expect(bounded.hostData['version'], '2');
      expect(
        bounded.modelContent,
        endsWith(
          '"lib/99.dart"\nResults truncated: match limit (100). Narrow the pattern.',
        ),
      );
      expect(
        (other.provider.requests.single as EnvironmentFileDiscoveryRequest)
            .expectedProfileId,
        'second',
      );

      provider.content = Stream.value(
        EnvironmentContentSearchResult(
          matches: [],
          coverage: EnvironmentContentSearchCoverage.complete,
        ),
      );
      final empty = await executeSearch(fresh, context.sessionId);
      expect(empty.hostData['coverage'], 'complete');
      expect(empty.hostData['matches'], isEmpty);
      expect(empty.hostData['engine'], 'next');
      expect(empty.hostData['version'], '3');
      expect(
        empty.modelContent,
        contains('Project ignores: applied.\nNo matches.\nComplete.'),
      );
      expect(
        provider.requests.cast<EnvironmentContentSearchRequest>().map(
          (r) => r.expectedProfileId,
        ),
        ['first', 'replacement'],
      );
      expect(
        provider.descriptions,
        List.filled(2, context.fixture.environmentId),
      );
      expect(other.provider.descriptions, [other.fixture.environmentId]);
    },
  );
}
