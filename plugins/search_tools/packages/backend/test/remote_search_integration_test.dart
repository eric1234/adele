@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';
import 'package:test/test.dart';

import '../../../../../app/test/support/fixed_tool_policy.dart';
import '../../../../../app/test/support/model_tool_host_fixture.dart';
import '../../../../../app/test/support/remote_search_fixture.dart';
import '../../../../../app/test/support/remote_tool_fixture.dart';

void main() {
  group('native', _sessionCases);
  group('generated', () {
    final remote = RemoteToolFixture([
      RemoteToolBackend.search,
    ], repository: Directory.current.parent.parent.parent.parent);
    setUpAll(remote.prepare);
    setUp(remote.startHost);
    _backendCases(remote);
    group('Session', () => _sessionCases(remote));
  });
}

void _backendCases(RemoteToolFixture remote) {
  test(
    'readiness is independent of search availability; only declared absence omits both tools',
    () async {
      final context = await SearchContext.create();
      Future<MaterializedToolSet> compose() =>
          context.compose(remote.extensions);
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
        'hostServices': [
          authorizedEnvironmentSingleFileDiscoveryServiceId,
          authorizedEnvironmentSingleContentSearchServiceId,
        ],
      });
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
      expect(provider.descriptions, [context.fixture.environmentId]);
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
            'path': {'type': 'string', 'maxLength': 4098},
            'includeIgnored': {'type': 'boolean', 'default': false},
            'limit': {
              'type': 'integer',
              'minimum': 1,
              'maximum': 100,
              'default': 100,
            },
            if (alias == 'search')
              'context': {
                'type': 'integer',
                'minimum': 0,
                'maximum': 5,
                'default': 0,
              },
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
      final context = await SearchContext.create();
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
        final content = descriptor.modelAlias == 'search';
        expect(descriptor.executionHostServices, [
          content
              ? authorizedEnvironmentSingleContentSearchServiceId
              : authorizedEnvironmentSingleFileDiscoveryServiceId,
        ]);
        final args = await client.validateAndNormalize(route, {
          'pattern': 'needle',
        });
        final environmentId = context.fixture.environmentId.value;
        final description = await client.describe(
          route,
          args,
          context.sessionId.value,
          'forged-run',
          'forged-invocation',
          environmentId,
        );
        expect(description.effects, [RemoteToolEffect.fileRead]);
        expect(description.uncertainty, RemoteEffectUncertainty.none);
        expect(description.targets.single.scope, 'workspace');
        expect(
          description.targets.single.uri.toString(),
          'adele-search:/environment:$environmentId/${content ? 'content' : 'discovery'}/workspace/',
        );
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
              environmentId,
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
      expect(context.provider.descriptions, isEmpty);
      expect(context.provider.requests, isEmpty);
    },
  );
}

void _sessionCases([RemoteToolFixture? remote]) {
  late ExtensionRegistry extensions;
  late SearchContext context;
  setUp(() async {
    context = await SearchContext.create();
    extensions = remote?.extensions ?? context.fixture.extensions;
    if (remote == null) {
      addTearDown(const SearchToolsPlugin().activate(extensions).close);
    } else {
      await remote.start(RemoteToolBackend.search);
    }
  });

  Future<MaterializedToolSet> compose([SearchContext? capture]) =>
      (capture ?? context).compose(extensions);

  for (final alias in ['search', 'glob']) {
    final content = alias == 'search';
    int requestLimit(Object request) => content
        ? (request as EnvironmentContentSearchRequest).limit
        : (request as EnvironmentFileDiscoveryRequest).limit;

    test(
      '$alias rejects structural errors and authority fields but leaves syntax to the provider',
      () async {
        final tools = await compose();
        for (final invalid in <Map<String, Object?>>[
          {},
          {'pattern': ''},
          {'pattern': 'x' * 513},
          {'pattern': 'bad\ud800'},
          {'pattern': 'a\u0000b'},
          {'pattern': 'needle', 'includeIgnored': 'true'},
          for (final limit in [null, '1', true, 1.0, 0, -1, 101])
            {'pattern': 'needle', 'limit': limit},
          for (final radius in [
            null,
            '1',
            true,
            1.0,
            -1,
            6,
            if (!content) ...[0, 1],
          ])
            {'pattern': 'needle', 'context': radius},
          {'pattern': 'needle', 'contextLines': []},
          {'pattern': 'needle', 'contextIncomplete': false},
          {'pattern': 'needle', 'query': 'needle'},
          {'pattern': 'needle', 'scope': 'external'},
          {'pattern': 'needle', 'path': 'src/../outside'},
          {'pattern': 'needle', 'path': '~/../outside'},
          {'pattern': 'needle', 'path': 'bad\ud800'},
          {'pattern': 'needle', 'path': null},
          if (content) {'pattern': 'a\nb'} else {'pattern': '../outside'},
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
          expect(failure.cause, isFormatException);
          expect(failure.message, isNotEmpty);
        }
        expect(context.provider.requests, isEmpty);
        const invalid = EnvironmentFailure(
          code: 'search_invalid_pattern',
          message: 'Invalid pattern.',
          details: {'reason': 'syntax'},
        );
        for (final (index, (limit, requested)) in [
          (null, null),
          (100, 0),
          (3, 5),
        ].indexed) {
          final radius = content ? requested : null;
          final invocation = await resolveSearch(tools, context.sessionId, {
            'pattern': '[',
            'limit': ?limit,
            'context': ?radius,
          }, alias: alias);
          expect(invocation.canonicalArguments, {
            'pattern': '[',
            'path': '',
            'includeIgnored': false,
            'limit': ?limit,
            'context': ?radius,
          });
          expect(context.provider.requests, hasLength(index));
          if (content) {
            context.provider.content = Stream.error(invalid);
          } else {
            context.provider.files = Stream.error(invalid);
          }
          final failure = await executeResolvedSearch(invocation);
          expect(failure.failureKind, ToolFailureKind.domain);
          expect(failure.effectCertainty, EffectCertainty.uncertain);
          expect(failure.hostData, {
            ...invocation.canonicalArguments,
            'environmentId': context.fixture.environmentId.value,
            'engine': context.provider.profile.engine,
            'version': context.provider.profile.version,
            'code': invalid.code,
            'details': invalid.details,
          });
          expect(failure.cause, remote == null ? same(invalid) : isNull);
        }
        expect(context.provider.requests.map(requestLimit), [100, 100, 3]);
        if (content) {
          expect(
            context.provider.requests
                .cast<EnvironmentContentSearchRequest>()
                .map((r) => r.context),
            [0, 0, 5],
          );
        }
      },
    );

    const snippet = 'prefix \t"needle"';
    void respond(
      List<String> paths, {
      required EnvironmentSearchScope scope,
      required int limit,
      bool truncated = false,
      int radius = 0,
      bool contextIncomplete = false,
    }) {
      final provider = context.provider;
      if (content) {
        final lines = EnvironmentContentSearchResult(
          matches: [
            for (final path in paths)
              EnvironmentContentMatch(
                path: path,
                lineNumber: 2,
                snippet: snippet,
              ),
          ],
          coverage: truncated
              ? EnvironmentContentSearchCoverage.matchLimit
              : EnvironmentContentSearchCoverage.complete,
          limit: limit,
          context: radius,
          contextLines: [
            if (radius > 0)
              for (var i = 0; i < paths.length; i++)
                EnvironmentContentContextLine(
                  matchIndex: i,
                  lineNumber: 1,
                  snippet: 'before "quote"\u2028',
                ),
          ],
          contextIncomplete: contextIncomplete,
        );
        if (scope.origin == EnvironmentFileOrigin.workspace) {
          provider.content = Stream.value(lines);
        } else {
          provider.external = Stream.value(
            EnvironmentExternalContentSearchResult(
              scope: scope,
              content: lines,
            ),
          );
        }
      } else {
        final files = EnvironmentFileDiscoveryResult(
          paths: paths,
          coverage: truncated
              ? EnvironmentFileDiscoveryCoverage.matchLimit
              : EnvironmentFileDiscoveryCoverage.complete,
          limit: limit,
        );
        if (scope.render().isEmpty) {
          provider.files = Stream.value(files);
        } else {
          provider.scoped = Stream.value(
            EnvironmentScopedFileDiscoveryResult(scope: scope, files: files),
          );
        }
      }
    }

    for (final (path, limit, truncated, requested) in [
      ('', null, false, null),
      ('./~/build/ [literal] ', 100, false, 1),
      ('~/build/ [literal] ', 1, false, 5),
      ('/build/ [literal] ', 1, true, 1),
      ('~/', 3, false, 0),
      ('/', 3, true, 1),
    ]) {
      final scope = EnvironmentSearchScope.parse(path);
      final workspace = scope.origin == EnvironmentFileOrigin.workspace;
      final effective = limit ?? 100;
      final coverage = truncated ? 'matchLimit' : 'complete';
      final radius = content ? requested : null;
      final surrounding = (radius ?? 0) > 0;
      final contextIncomplete = surrounding && truncated && limit == 1;
      final description = limit == null
          ? '$alias needs only a certain file read; denial and pending approval start nothing'
          : '$alias preserves $path and limit $limit through approval ($coverage)';
      test(description, () async {
        final tools = await compose();
        final pattern = content ? r' \bneedle\b ' : '*.txt';
        final proposed = <String, Object?>{
          'pattern': pattern,
          if (path.isNotEmpty) 'path': '$path//./',
          'includeIgnored': true,
          'limit': ?limit,
          'context': ?radius,
        };
        Future<ToolInvocation> resolve() =>
            resolveSearch(tools, context.sessionId, proposed, alias: alias);
        const gate = ToolPolicyGate();
        final deny =
            await gate.evaluate(
                  invocation: await resolve(),
                  policy: const FixedToolPolicy(ToolPolicyDecision.deny),
                  interruptionId: RunInterruptionId('deny'),
                )
                as ToolExecutionDenied;
        expect(deny.outcome.disposition, ToolOutcomeDisposition.policyDenied);
        final invocation = await resolve();
        final canonical = {...proposed, 'path': path};
        expect(invocation.canonicalArguments, canonical);
        expect(invocation.proposal.arguments, proposed);
        expect(
          () => invocation.canonicalArguments.clear(),
          throwsUnsupportedError,
        );
        final ask =
            await gate.evaluate(
                  invocation: invocation,
                  policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                  interruptionId: RunInterruptionId('ask'),
                )
                as ToolApprovalRequired;
        expect(ask.effects.effects, {ToolEffect.fileRead});
        expect(ask.effects.uncertainty, EffectUncertainty.none);
        final target = ask.effects.targets.single;
        expect(
          target.scope,
          workspace ? FileSystemScope.workspace : FileSystemScope.external,
        );
        expect(target.uri.scheme, 'adele-search');
        expect(target.uri.pathSegments, [
          'environment:${context.fixture.environmentId.value}',
          content ? 'content' : 'discovery',
          scope.origin.name,
          ...scope.path.split('/'),
        ]);
        expect(ask.interruption.canonicalArguments, canonical);
        expect(ask.effects.summary, contains('ignores disabled'));
        expect(
          ask.effects.summary,
          surrounding
              ? contains('context: $radius')
              : isNot(contains('context:')),
        );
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
        final names = [
          'a"\n.txt',
          if (truncated)
            for (var i = 1; i < effective; i++) 'b$i.txt',
        ];
        final prefix = scope.path.isEmpty ? '' : '${scope.path}/';
        respond(
          [for (final name in names) '$prefix$name'],
          scope: scope,
          limit: effective,
          truncated: truncated,
          radius: radius ?? 0,
          contextIncomplete: contextIncomplete,
        );
        final rendered = path.isEmpty || path.endsWith('/') ? path : '$path/';
        final paths = [for (final name in names) '$rendered$name'];
        final terminal =
            await events.single.timeout(remoteToolBound)
                as ToolExecutionTerminal;
        final outcome = terminal.outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.success);
        expect(outcome.effectCertainty, EffectCertainty.knownOccurred);
        expect(outcome.hostData, {
          ...canonical,
          'environmentId': context.fixture.environmentId.value,
          'engine': provider.profile.engine,
          'version': provider.profile.version,
          'matches': [
            for (final file in paths)
              {
                'path': file,
                if (content) ...{
                  'lineNumber': 2,
                  'snippet': snippet,
                } else
                  'kind': 'file',
              },
          ],
          if (surrounding) ...{
            'contextLines': [
              for (var i = 0; i < paths.length; i++)
                {
                  'matchIndex': i,
                  'lineNumber': 1,
                  'snippet': 'before "quote"\u2028',
                },
            ],
            'contextIncomplete': contextIncomplete,
          },
          'coverage': coverage,
          'truncated': truncated,
          'retainedCount': paths.length,
        });
        expect(() => outcome.hostData.clear(), throwsUnsupportedError);
        expect(outcome.modelContent.split('\n'), [
          content ? 'Search results:' : 'Glob results:',
          'Scope: ${path.isEmpty ? 'root' : jsonEncode(path)}',
          if (!content) 'Pattern: ${jsonEncode(pattern)}',
          workspace ? 'Project ignores: disabled.' : 'Local ignores: disabled.',
          if (!content) 'Files:',
          for (final file in paths)
            if (content) ...[
              'File: ${jsonEncode(file)}',
              if (surrounding) r'1- "before \"quote\"\u2028"',
              '2: ${jsonEncode(snippet)}',
            ] else
              jsonEncode(file),
          if (truncated)
            'Results truncated: match limit ($effective). '
                'Raise the limit or narrow the ${content ? 'scope or pattern' : 'pattern'}.'
          else
            'Complete.',
          if (contextIncomplete)
            'Context incomplete. Some surrounding lines were omitted.',
        ]);
        expect(provider.descriptions, [context.fixture.environmentId]);
        expect(provider.environments, [context.fixture.environmentId]);
        final request = provider.requests.single;
        final query = (provider.profile.profileId, pattern, true, effective);
        if (content && workspace) {
          final r = request as EnvironmentContentSearchRequest;
          expect(r.relativePath, scope.path);
          expect(r.context, radius ?? 0);
          expect((
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
          ), query);
        } else if (content) {
          final r = request as EnvironmentExternalContentSearchRequest;
          expect(r.scope.render(), path);
          expect(r.context, radius ?? 0);
          expect((
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
          ), query);
        } else if (path.isEmpty) {
          final r = request as EnvironmentFileDiscoveryRequest;
          expect((
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
          ), query);
        } else {
          final r = request as EnvironmentScopedFileDiscoveryRequest;
          expect(r.scope.render(), path);
          expect((
            r.expectedProfileId,
            r.pattern,
            r.includeIgnored,
            r.limit,
          ), query);
        }
        expect(provider.fileEnvironmentIds, isEmpty);
        expect(provider.directoryEnvironmentIds, isEmpty);
        expect(provider.processEnvironmentIds, isEmpty);
      });
    }

    test(
      content
          ? 'exact external file uses Scope alone'
          : 'a literal ~/ in a glob never selects home',
      () async {
        const file = '~/build/\u96ea %2F.txt';
        final path = content ? '~/sdk/$file' : '';
        final pattern = content ? 'needle' : '~/build/**';
        final scope = EnvironmentSearchScope.parse(path);
        final invocation = await resolveSearch(
          await compose(),
          context.sessionId,
          {
            'pattern': pattern,
            if (content) ...{'path': path, 'context': 1},
          },
          alias: alias,
        );
        respond(
          [content ? scope.path : file],
          scope: scope,
          limit: 100,
          radius: content ? 1 : 0,
        );
        final outcome = await executeResolvedSearch(invocation);
        expect(outcome.hostData['path'], path);
        final records = outcome.modelContent.split('\n');
        expect(records, isNot(contains(startsWith('File: '))));
        final visible = content
            ? records[1].substring('Scope: '.length)
            : records[records.indexOf('Files:') + 1];
        final decoded = jsonDecode(visible) as String;
        expect(decoded, content ? path : './$file');
        expect(outcome.hostData['matches'], [containsPair('path', decoded)]);
        final request = context.provider.requests.single;
        if (content) {
          expect(records, contains(r'1- "before \"quote\"\u2028"'));
          expect(
            (request as EnvironmentExternalContentSearchRequest).scope.render(),
            path,
          );
        } else {
          expect((request as EnvironmentFileDiscoveryRequest).pattern, pattern);
        }
      },
    );

    for (final field in ['limit', if (content) 'context']) {
      test('$alias rejects a valid response for a different $field', () async {
        final invocation = await resolveSearch(
          await compose(),
          context.sessionId,
          {
            'pattern': 'needle',
            'limit': 1,
            if (field == 'context') 'context': 1,
          },
          alias: alias,
        );
        final provider = context.provider;
        respond(
          ['needle'],
          scope: EnvironmentSearchScope.parse(),
          limit: field == 'limit' ? 2 : 1,
        );
        final failure = await executeResolvedSearch(invocation);
        expect(requestLimit(provider.requests.single), 1);
        if (field == 'context') {
          expect(
            (provider.requests.single as EnvironmentContentSearchRequest)
                .context,
            1,
          );
        }
        expect(failure.disposition, ToolOutcomeDisposition.failure);
        expect(failure.failureKind, ToolFailureKind.infrastructure);
        expect(failure.effectCertainty, EffectCertainty.uncertain);
        expect(failure.hostData, {
          ...invocation.canonicalArguments,
          'environmentId': context.fixture.environmentId.value,
          'engine': provider.profile.engine,
          'version': provider.profile.version,
        });
      });
    }
  }

  test('missing scoped routes never fall back to workspace search', () async {
    final baseline = ModelToolSearchProvider();
    final fixture = await createModelToolHostFixture(
      selectedProvider: baseline,
    );
    addTearDown(fixture.lifecycle.close);
    final tools = (await buildModelToolCatalogForSession(
      sessionId: fixture.sessionId,
      environmentRuntime: fixture.runtime,
      extensions: extensions,
    )).materialize();
    for (final (alias, path, code) in [
      ('glob', 'src', environmentScopedFileDiscoveryUnavailableCode),
      ('glob', '~/src', environmentScopedFileDiscoveryUnavailableCode),
      ('search', '/src', environmentExternalContentSearchUnavailableCode),
    ]) {
      final invocation = await resolveSearch(tools, fixture.sessionId, {
        'pattern': 'needle',
        'path': path,
      }, alias: alias);
      final failure = await executeResolvedSearch(invocation);
      expect(failure.failureKind, ToolFailureKind.domain);
      expect(failure.hostData['code'], code);
      expect(failure.hostData['path'], path);
      expect(failure.hostData, isNot(contains('coverage')));
    }
    expect(baseline.descriptions, [fixture.environmentId]);
    expect(baseline.requests, isEmpty);
    expect(baseline.fileEnvironmentIds, isEmpty);
    expect(baseline.directoryEnvironmentIds, isEmpty);
    expect(baseline.processEnvironmentIds, isEmpty);
  });

  test(
    'later Sessions and catalogs cannot refresh or retry authorized searches',
    () async {
      final other = await SearchContext.create(identity: 2);
      other.provider.profile = EnvironmentSearchProfile(
        profileId: 'second',
        engine: 'other',
        version: '2',
      );
      final old = await compose();
      final authorized = [
        for (final alias in ['search', 'glob'])
          await startResolvedSearch(
            await resolveSearch(old, context.sessionId, {
              'pattern': 'needle',
              'path': '~/src',
            }, alias: alias),
          ),
      ];
      final sibling = await compose(other);
      final provider = context.provider;
      provider.profile = EnvironmentSearchProfile(
        profileId: 'replacement',
        engine: 'next',
        version: '3',
      );
      final fresh = await compose();

      expect(provider.requests, isEmpty);
      for (final events in authorized) {
        final changed = (await collectToolExecution(
          events,
        ).timeout(remoteToolBound)).outcome;
        expect(changed.failureKind, ToolFailureKind.domain);
        expect(changed.hostData['code'], environmentSearchProfileChangedCode);
        expect(changed.hostData['engine'], 'fixture');
        expect(changed.hostData['version'], '1');
        expect(changed.hostData['path'], '~/src');
        expect(changed.hostData, isNot(contains('coverage')));
      }
      expect(provider.requests, hasLength(2));
      final content =
          provider.requests.first as EnvironmentExternalContentSearchRequest;
      final files =
          provider.requests.last as EnvironmentScopedFileDiscoveryRequest;
      expect(
        (content.expectedProfileId, content.scope.render()),
        ('first', '~/src'),
      );
      expect(
        (files.expectedProfileId, files.scope.render()),
        ('first', '~/src'),
      );

      other.provider.files = Stream.value(
        EnvironmentFileDiscoveryResult(
          paths: List.generate(
            100,
            (i) => 'lib/${i.toString().padLeft(2, '0')}.dart',
          ),
          coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
          limit: 100,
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
          limit: 100,
          context: 0,
          contextLines: [],
          contextIncomplete: false,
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
      expect(provider.requests, hasLength(3));
      expect(
        (provider.requests.last as EnvironmentContentSearchRequest)
            .expectedProfileId,
        'replacement',
      );
      expect(
        provider.descriptions,
        List.filled(2, context.fixture.environmentId),
      );
      expect(other.provider.descriptions, [other.fixture.environmentId]);
    },
  );
}
