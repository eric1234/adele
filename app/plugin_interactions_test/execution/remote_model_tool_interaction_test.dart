@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart' show ProviderId;
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:command_tools_contract/command_tools_contract.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart'
    show commandOutputSearchExtensionId, searchCommandOutputToolId;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart'
    show globToolId, searchToolId, searchToolsExtensionId;

import '../../test/support/fixed_tool_policy.dart';
import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/independent_process_environment.dart';
import '../../test/support/model_tool_host_fixture.dart';
import '../../test/support/prepared_git_search.dart';
import '../../test/support/remote_command_fixture.dart';
import '../../test/support/remote_search_fixture.dart';
import '../../test/support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture(const [
    RemoteToolBackend.search,
    RemoteToolBackend.filesystem,
    RemoteToolBackend.command,
    RemoteToolBackend.git,
    RemoteToolBackend.modelToolProbe,
  ], repository: Directory.current.parent);
  setUpAll(remote.prepare);
  late Link selectedShell;
  setUp(() async {
    selectedShell = await startSelectedShellHost(remote);
  });

  test(
    'process-only AOT count reads the Git Worktree, not Project source',
    () async {
      final fixture = await createCommandFixture(remote);
      await File('${fixture.source.path}/probe.txt').writeAsString('project\n');
      await File(
        '${fixture.worktree.path}/probe.txt',
      ).writeAsString('one\ntwo\nthree\n');
      final probe = await remote.start(
        RemoteToolBackend.modelToolProbe,
        arguments: [
          '${RemoteToolBackend.modelToolProbe.pluginId}.tools',
          jsonEncode({'countFile': true}),
        ],
      );
      expect(probe.connection.extensionExposures.single.metadata, {
        'hostServices': [authorizedEnvironmentProcessServiceId],
      });
      final sessionId = fixture.context.sessionId;
      final catalog = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: fixture.lifecycle.environmentRuntime,
        extensions: remote.extensions,
      );
      final run = AgentRun(id: RunId('count'), sessionId: sessionId)..start();
      for (final (unit, expected) in [('lines', '3'), ('bytes', '14')]) {
        final resolved =
            await const ToolInvocationResolver()
                    .resolve(
                      invocationId: ToolInvocationId('count-$unit'),
                      proposal: ProviderToolProposal(
                        providerCallId: 'call-$unit',
                        alias: 'probe_count',
                        arguments: {'unit': unit},
                      ),
                      tools: catalog.materialize(),
                      sessionId: sessionId,
                      runId: run.id,
                    )
                    .timeout(remoteToolBound)
                as ResolvedToolProposal;
        final allowed =
            await const ToolPolicyGate()
                    .evaluate(
                      invocation: resolved.invocation,
                      policy: const FixedToolPolicy(ToolPolicyDecision.allow),
                      interruptionId: RunInterruptionId('count-$unit'),
                    )
                    .timeout(remoteToolBound)
                as ToolExecutionAllowed;
        expect(allowed.effects.effects, {ToolEffect.fileRead});
        expect(allowed.effects.uncertainty, EffectUncertainty.none);
        final target = allowed.effects.targets.single;
        expect(target.scope, FileSystemScope.workspace);
        expect(
          target.uri.toString(),
          'adele-environment:/${fixture.process.environmentId.value}/probe.txt',
        );
        final result = await collectToolExecution(
          run.startToolExecution(allowed).events(),
        ).timeout(remoteToolBound);
        expect(result.outcome.disposition, ToolOutcomeDisposition.success);
        expect(result.outcome.modelContent, expected);
      }
      run.complete();
    },
    skip: !Platform.isLinux ? 'Requires Linux /usr/bin/wc.' : false,
  );

  test(
    'AOT observed rg reads exact NUL-framed Git Worktree names',
    () async {
      final fixture = await createCommandFixture(remote);
      await File('${fixture.source.path}/decoy.txt').create();
      for (final name in ['z.txt', 'a\nb.txt']) {
        await File('${fixture.worktree.path}/$name').create();
      }
      await remote.start(
        RemoteToolBackend.modelToolProbe,
        arguments: [
          '${RemoteToolBackend.modelToolProbe.pluginId}.tools',
          jsonEncode({'systemProgram': true}),
        ],
      );
      final sessionId = fixture.context.sessionId;
      final catalog = await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: fixture.lifecycle.environmentRuntime,
        extensions: remote.extensions,
      );
      final run = AgentRun(id: RunId('files'), sessionId: sessionId)..start();
      final resolved =
          await const ToolInvocationResolver().resolve(
                invocationId: ToolInvocationId('files'),
                proposal: ProviderToolProposal(
                  providerCallId: 'files',
                  alias: 'probe_files',
                  arguments: const {},
                ),
                tools: catalog.materialize(),
                sessionId: sessionId,
                runId: run.id,
              )
              as ResolvedToolProposal;
      final allowed =
          await const ToolPolicyGate().evaluate(
                invocation: resolved.invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.allow),
                interruptionId: RunInterruptionId('files'),
              )
              as ToolExecutionAllowed;
      expect(allowed.effects.effects, {ToolEffect.fileRead});
      expect(allowed.effects.uncertainty, EffectUncertainty.none);
      final target = allowed.effects.targets.single;
      expect(target.scope, FileSystemScope.workspace);
      expect(
        target.uri.toString(),
        'adele-environment:/${fixture.process.environmentId.value}/',
      );
      final result = await collectToolExecution(
        run.startToolExecution(allowed).events(),
      ).timeout(remoteToolBound);
      expect(result.outcome.modelContent, '3 files');
      expect(result.outcome.disposition, ToolOutcomeDisposition.success);
      expect(
        result.outcome.hostData['stdout'],
        utf8.encode('a\nb.txt\x00nested/source.txt\x00z.txt\x00'),
      );
      run.complete();
    },
    skip: stockSearchSkipReason,
  );

  test(
    'AOT verified workspace glob agrees with stock on the same Worktree',
    () async {
      final fixture = await createCommandFixture(remote);
      final root = fixture.worktree;
      await _writeWorkspaceSearchFiles(root);
      await File('${root.path}/.gitignore').writeAsString('ignored/\n');
      for (final file in [
        '${root.path}/.hidden/portable-hidden.txt',
        '${root.path}/ignored/portable-ignored.txt',
        '${root.path}/nested/wrong/portable-depth.txt',
        '${fixture.source.path}/decoy/portable-project.txt',
      ]) {
        await File(file).create(recursive: true);
      }
      await remote.start(RemoteToolBackend.search);
      final probe = await remote.start(
        RemoteToolBackend.modelToolProbe,
        arguments: [
          '${RemoteToolBackend.modelToolProbe.pluginId}.tools',
          jsonEncode({'workspaceGlob': true}),
        ],
      );
      final connection = probe.connection;
      expect(connection.extensionExposures.single.metadata, {
        'hostServices': [
          authorizedEnvironmentSystemProgramServiceId,
          authorizedEnvironmentPathInspectionServiceId,
        ],
      });
      final control = connection.channelFor(
        connection.defaultConfigurationContext,
        'probe',
      );
      final expectedCalls = <String>[];
      Future<void> checkCalls() async {
        final records =
            await control.request('records', {}).timeout(remoteToolBound)
                as List;
        final calls = records.cast<Map<Object?, Object?>>().where(
          (r) => r.containsKey('method'),
        );
        expect(calls, [
          for (final method in expectedCalls)
            {
              'service':
                  method ==
                      authorizedEnvironmentPathInspectionServiceInspectPathsId
                  ? authorizedEnvironmentPathInspectionServiceId
                  : authorizedEnvironmentSystemProgramServiceId,
              'method': method,
            },
        ]);
      }

      final sessionId = fixture.context.sessionId;
      final tools = (await buildModelToolCatalogForSession(
        sessionId: sessionId,
        environmentRuntime: fixture.lifecycle.environmentRuntime,
        extensions: remote.extensions,
      )).materialize();
      var nextRun = 0;
      Future<ToolOutcome> invoke(
        String alias,
        Map<String, Object?> args,
      ) async {
        final run = AgentRun(
          id: RunId('compare-${++nextRun}'),
          sessionId: sessionId,
        )..start();
        final invocation = await resolveSearch(
          tools,
          sessionId,
          args,
          alias: alias,
          runId: run.id,
        );
        const gate = ToolPolicyGate();
        final pending =
            await gate.evaluate(
                  invocation: invocation,
                  policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                  interruptionId: RunInterruptionId('approve-$alias'),
                )
                as ToolApprovalRequired;
        final approval = pending.interruption;
        run.interrupt(approval);
        expect(approval.effects.effects, {ToolEffect.fileRead});
        expect(approval.effects.uncertainty, EffectUncertainty.none);
        final target = approval.effects.targets.single;
        expect(target.scope, FileSystemScope.workspace);
        if (alias == 'probe_glob') {
          expect(approval.canonicalArguments, args);
          expect(
            target.uri.toString(),
            'adele-environment:/${fixture.process.environmentId.value}/',
          );
          await checkCalls();
        }
        final allowed = gate.approve(
          run.resolveInterruption(
            ToolApprovalResolution(
              interruptionId: approval.id,
              toolInvocationId: invocation.id,
              approved: true,
            ),
          ),
        );
        final result = await collectToolExecution(
          run.startToolExecution(allowed).events(),
        ).timeout(remoteToolBound);
        run.complete();
        expect(result.progress, isEmpty);
        expect(
          result.outcome.disposition,
          ToolOutcomeDisposition.success,
          reason: result.outcome.hostDiagnostic,
        );
        expect(result.outcome.effectCertainty, EffectCertainty.knownOccurred);
        return result.outcome;
      }

      for (final (limit, all, capped, empty) in [
        (3, false, false, false),
        (2, false, true, false),
        (4, true, false, false),
        (1, false, false, true),
      ]) {
        final args = {
          'pattern': empty ? '*/absent-*.txt' : '*/portable-*.txt',
          'limit': limit,
          'includeIgnored': all,
        };
        final stock = await invoke('glob', args);
        final verified = await invoke('probe_glob', args);
        expectedCalls.addAll([
          authorizedEnvironmentSystemProgramServiceObserveSystemProgramId,
          authorizedEnvironmentSystemProgramServiceStreamSystemProgramId,
          if (capped)
            authorizedEnvironmentSystemProgramServiceStopSystemProgramId,
          authorizedEnvironmentPathInspectionServiceInspectPathsId,
        ]);
        await checkCalls();
        final paths = empty
            ? <String>[]
            : [
                '.hidden/portable-hidden.txt',
                if (all) 'ignored/portable-ignored.txt',
                '~/portable-exact.txt',
                if (!capped) '~/portable-extra.txt',
              ];
        expect(verified.modelContent, '${paths.length} files');
        expect(verified.hostDiagnostic, isNull);
        expect(verified.hostData, {
          'paths': paths,
          'retainedCount': paths.length,
          'coverage': capped ? 'matchLimit' : 'complete',
          'truncated': capped,
        });
        // Stock renders literal workspace tilde addresses, not home paths.
        expect(stock.hostData['matches'], [
          for (final path
              in (verified.hostData['paths']! as List).cast<String>())
            {'path': path.startsWith('~/') ? './$path' : path, 'kind': 'file'},
        ]);
        for (final key in ['retainedCount', 'coverage', 'truncated']) {
          expect(verified.hostData[key], stock.hostData[key]);
        }
        for (final outcome in [stock, verified]) {
          final surfaces = [
            outcome.modelContent,
            jsonEncode(outcome.hostData),
            outcome.hostDiagnostic ?? '',
          ].join('\n');
          for (final secret in [
            'portable-project',
            'portable-depth',
            'source.txt',
            'PRIVATE',
            'private tail',
            if (!all) 'portable-ignored',
            if (capped) 'portable-extra',
          ]) {
            expect(surfaces, isNot(contains(secret)));
          }
        }
      }
    },
    skip: stockSearchSkipReason,
  );

  test(
    'real Command AOT grants process authority only after policy approval and listen',
    () async {
      final fixture = await createCommandFixture(remote);
      final process = fixture.process;
      expect(fixture.command.connection.capabilityExposures, isEmpty);
      final exposure = fixture.command.connection.extensionExposures
          .singleWhere(
            (item) =>
                item.extensionId ==
                '${RemoteToolBackend.command.pluginId}.model-tools',
          );
      expect(
        exposure.extensionId,
        '${RemoteToolBackend.command.pluginId}.model-tools',
      );
      expect(exposure.metadata, {
        'hostServices': [
          authorizedEnvironmentProcessServiceId,
          authorizedEnvironmentShellServiceId,
        ],
      });
      expect(
        fixture.tools.tools.map((tool) => tool.modelDefinition.alias),
        unorderedEquals(['run_command', 'search_command_output']),
      );
      final searchExposure = fixture.command.connection.extensionExposures
          .singleWhere(
            (item) => item.extensionId == commandOutputSearchExtensionId.value,
          );
      expect(searchExposure.configurationContext, 'command-output-search');
      expect(searchExposure.serviceId, remoteModelToolServiceId);
      expect(searchExposure.metadata, {'hostServices': <String>[]});
      expect(
        fixture.tools.byAlias('search_command_output')!.definition.id,
        searchCommandOutputToolId,
      );
      expect(process.opens, 0);
      final tool = fixture.tools.byAlias('run_command')!;
      await expectLater(
        () => tool.executable.validateAndNormalize({
          'program': 'git',
          'environmentId': 'forged',
        }),
        throwsA(isA<ToolArgumentValidationException>()),
      );
      final invocation = await commandInvocation(
        fixture.tools,
        process.sessionId,
        {'program': 'git'},
      );
      expect(invocation.canonicalArguments, {
        'program': 'git',
        'arguments': <String>[],
        'workingDirectory': '',
        'timeoutSeconds': 120,
      });
      final denied = await const ToolPolicyGate().evaluate(
        invocation: invocation,
        policy: const FixedToolPolicy(ToolPolicyDecision.deny),
        interruptionId: RunInterruptionId('denied'),
      );
      expect(denied, isA<ToolExecutionDenied>());
      expect(process.opens, 0);
      final pending =
          await const ToolPolicyGate().evaluate(
                invocation: invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                interruptionId: RunInterruptionId('command-approval'),
              )
              as ToolApprovalRequired;
      expect(pending.effects.effects, {ToolEffect.processExecution});
      expect(
        pending.effects.targets.single.uri.toString(),
        'adele-environment:/${process.environmentId.value}/',
      );
      expect(pending.effects.uncertainty, EffectUncertainty.uncertain);
      final run = AgentRun(
        id: invocation.context.runId,
        sessionId: process.sessionId,
      )..start();
      run.interrupt(pending.interruption);
      expect(run.state, RunState.waiting);
      expect(
        process.opens,
        0,
        reason: 'Describe and waiting for approval grant no process stream.',
      );
      final approved = const ToolPolicyGate().approve(
        run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: pending.interruption.id,
            toolInvocationId: invocation.id,
            approved: true,
          ),
        ),
      );
      final events = run.startToolExecution(approved).events();
      expect(process.opens, 0, reason: 'Authority starts only on listen.');
      final observation = await collectToolExecution(
        events,
      ).timeout(remoteToolBound);
      expect(observation.outcome.disposition, ToolOutcomeDisposition.success);
      expect(process.opens, 1);
      expect(process.requested, [
        AuthorizedEnvironmentProcessFacet,
        AuthorizedEnvironmentShellDescriptionFacet,
        AuthorizedEnvironmentShellFacet,
      ]);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'real Command shell denial and approval preserve raw metadata without preapproval capture',
    () async {
      final fixture = await createCommandFixture(remote);
      final process = fixture.process;
      final description = await fixture.context
          .requireHostService<AuthorizedEnvironmentShellDescriptionFacet>();
      final profile = await description.describeShell();
      const script = "  printf '%s\\n' 'literal | > &&'\npwd\n";
      final invocation = await commandInvocation(
        fixture.tools,
        process.sessionId,
        {'shellCommand': script, 'workingDirectory': './nested//'},
      );
      expect(invocation.canonicalArguments, {
        'shellCommand': script,
        'workingDirectory': 'nested',
        'timeoutSeconds': 120,
      });
      final output = CommandOutputServiceClient(
        fixture.command.connection.channelFor(
          fixture.command.connection.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      Future<void> expectNotStarted() async {
        expect(process.opens, 0);
        expect(process.shellOpens, 0);
        expect(process.events, isEmpty);
        expect(
          (await output.getState(
            process.sessionId.value,
            invocation.context.runId.value,
            invocation.id.value,
          )).state,
          'absent',
        );
      }

      await expectNotStarted();
      final denied =
          await const ToolPolicyGate().evaluate(
                invocation: invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.deny),
                interruptionId: RunInterruptionId('shell-denied'),
              )
              as ToolExecutionDenied;
      expect(denied.outcome.disposition, ToolOutcomeDisposition.policyDenied);
      await expectNotStarted();
      final pending =
          await const ToolPolicyGate().evaluate(
                invocation: invocation,
                policy: const FixedToolPolicy(ToolPolicyDecision.ask),
                interruptionId: RunInterruptionId('shell-approval'),
              )
              as ToolApprovalRequired;
      expect(pending.effects.effects, {ToolEffect.processExecution});
      expect(pending.effects.uncertainty, EffectUncertainty.uncertain);
      expect(pending.effects.summary, contains(profile.interpreter));
      expect(pending.effects.summary, isNot(contains('\n')));
      final run = AgentRun(
        id: invocation.context.runId,
        sessionId: process.sessionId,
      )..start();
      run.interrupt(pending.interruption);
      await expectNotStarted();
      final approved = const ToolPolicyGate().approve(
        run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: pending.interruption.id,
            toolInvocationId: invocation.id,
            approved: true,
          ),
        ),
      );
      final events = run.startToolExecution(approved).events();
      await expectNotStarted();
      final result = await collectToolExecution(
        events,
      ).timeout(remoteToolBound);
      expect(result.outcome.disposition, ToolOutcomeDisposition.success);
      expect(result.progress, isEmpty);
      expect(result.outcome.hostData['executionForm'], 'shell');
      expect(result.outcome.hostData['shellCommand'], script);
      final shellProfile = {
        'profileId': profile.profileId,
        'interpreter': profile.interpreter,
        'dialect': profile.dialect,
      };
      expect(result.outcome.hostData['shellProfile'], shellProfile);
      expect(result.outcome.hostData, isNot(contains('program')));
      expect(result.outcome.hostData, isNot(contains('arguments')));
      expect(
        result.outcome.hostData['stdout'],
        'literal | > &&\n${fixture.worktree.path}/nested\n',
      );
      expect(process.opens, 0);
      expect(process.shellOpens, 1);
      final snapshot = await commandOutputSnapshot(
        fixture.command.connection,
        process.sessionId,
        commandOutputReference(result.outcome.modelContent),
      );
      final state = snapshot['state']! as Map<String, Object?>;
      expect(state['program'], profile.interpreter);
      expect(jsonDecode(state['argumentsJson']! as String), {
        'executionForm': 'shell',
        'shellCommand': script,
        'shellProfile': shellProfile,
      });
      expect(state['workingDirectory'], 'nested');
      expect(state['timeoutSeconds'], 120);
      run.complete();
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'real Command shell profile drift fails closed and retirement never repairs old catalogs',
    () async {
      final fixture = await createCommandFixture(remote);
      final old = await commandInvocation(
        fixture.tools,
        fixture.process.sessionId,
        {'shellCommand': 'printf started > drift-marker'},
      );
      await selectedShell.delete();
      await selectedShell.create('/bin/bash');
      final failed = await collectToolExecution(
        old.tool.executable.execute(old.arguments, old.context),
      ).timeout(remoteToolBound);
      expect(failed.outcome.disposition, ToolOutcomeDisposition.failure);
      expect(
        failed.outcome.hostData['code'],
        environmentShellProfileChangedCode,
      );
      expect(
        await File('${fixture.worktree.path}/drift-marker').exists(),
        isFalse,
      );
      expect(fixture.process.opens, 0);
      expect(fixture.process.events, isEmpty);
      final capturedProfile = failed.outcome.hostData['shellProfile'] as Map;

      final fresh = (await ModelToolComposer(
        remote.extensions,
      ).materialize(fixture.process)).materialize();
      final next = await commandInvocation(fresh, fixture.process.sessionId, {
        'shellCommand': 'printf fresh',
      });
      final executed = await collectToolExecution(
        next.tool.executable.execute(next.arguments, next.context),
      ).timeout(remoteToolBound);
      expect(executed.outcome.hostData['stdout'], 'fresh');
      expect(
        (executed.outcome.hostData['shellProfile'] as Map)['profileId'],
        isNot(capturedProfile['profileId']),
      );
      expect(executed.outcome.disposition, ToolOutcomeDisposition.success);
      await fixture.git.close();
      await startWithProjectStorage(
        remote,
        RemoteToolBackend.git,
        fixture.lifecycle,
      );
      for (final invocation in [old, next]) {
        expect(
          invocation.tool.executable.validateBinding,
          throwsA(isA<StaleToolBindingException>()),
        );
        await expectLater(
          invocation.tool.executable
              .execute(invocation.arguments, invocation.context)
              .toList(),
          throwsA(isA<StaleToolBindingException>()),
        );
      }
      final replacement = (await ModelToolComposer(
        remote.extensions,
      ).materialize(fixture.context)).materialize();
      final restored = await commandInvocation(
        replacement,
        fixture.process.sessionId,
        {'shellCommand': 'printf replacement'},
      );
      final result = await collectToolExecution(
        restored.tool.executable.execute(restored.arguments, restored.context),
      ).timeout(remoteToolBound);
      expect(result.outcome.hostData['stdout'], 'replacement');
      expect(result.outcome.disposition, ToolOutcomeDisposition.success);
      expect(
        await File('${fixture.worktree.path}/drift-marker').exists(),
        isFalse,
      );
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'real Command shell descriptors and forged routes carry no execution authority',
    () async {
      final fixture = await createCommandFixture(remote);
      final client = RemoteModelToolServiceClient(
        fixture.command.connection.channelFor(
          fixture.command.connection.defaultConfigurationContext,
          remoteModelToolServiceId,
        ),
      );
      final direct = (await client.materialize(
        RemoteModelToolMaterialization(
          sessionId: fixture.process.sessionId.value,
          environmentId: fixture.process.environmentId.value,
          shellProfile: null,
          searchProfile: null,
        ),
      )).single;
      expect(direct.executionHostServices, [
        authorizedEnvironmentProcessServiceId,
      ]);
      expect(
        direct.argumentsSchema['properties'],
        isNot(contains('shellCommand')),
      );
      final forged = (await client.materialize(
        RemoteModelToolMaterialization(
          sessionId: fixture.process.sessionId.value,
          environmentId: fixture.process.environmentId.value,
          searchProfile: null,
          shellProfile: RemoteEnvironmentShellProfile(
            profileId: 'forged-profile',
            interpreter: '/forged/interpreter',
            dialect: 'posix',
          ),
        ),
      )).single;
      expect(forged.routeId, isNot(direct.routeId));
      expect(forged.executionHostServices, [
        authorizedEnvironmentProcessServiceId,
        authorizedEnvironmentShellServiceId,
      ]);
      final arguments = await client.validateAndNormalize(forged.routeId, {
        'shellCommand': 'printf forbidden > forged-marker',
      });
      for (final route in [forged.routeId, '${forged.routeId}tampered']) {
        await expectLater(
          client
              .execute(
                route,
                arguments,
                fixture.process.sessionId.value,
                'forged-run',
                'forged-invocation',
                fixture.process.environmentId.value,
                null,
              )
              .toList()
              .timeout(remoteToolBound),
          throwsA(isA<AdeleRemoteFailure>()),
        );
      }
      expect(fixture.process.opens, 0);
      expect(fixture.process.shellOpens, 0);
      expect(
        await File('${fixture.worktree.path}/forged-marker').exists(),
        isFalse,
      );
      final output = CommandOutputServiceClient(
        fixture.command.connection.channelFor(
          fixture.command.connection.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      expect(
        (await output.getState(
          fixture.process.sessionId.value,
          'forged-run',
          'forged-invocation',
        )).state,
        'absent',
      );
      expect(fixture.command.connection.isClosed, isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'historical Command output search needs no Environment and isolates associations and retired generations',
    () async {
      final fixture = await createCommandFixture(remote);
      final captured = await captureDiagnosticOutput(
        fixture.tools,
        fixture.process,
        fixture.worktree,
      );
      final reference = commandOutputReference(captured.outcome.modelContent);
      final sessionId = fixture.process.sessionId;
      final other = fixture.lifecycle.createSession(
        taskId: fixture.lifecycle.store.session(sessionId)!.taskId,
        strategyId: chatStrategyId,
      );
      final before = await commandOutputSnapshot(
        fixture.command.connection,
        sessionId,
        reference,
      );
      await fixture.git.close();
      expect(
        fixture.tools.byAlias('run_command')!.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(
        fixture.tools
            .byAlias('search_command_output')!
            .executable
            .validateBinding,
        returnsNormally,
      );

      // The overall catalog still needs process authority for run_command.
      // Select the separate advertised contribution, retaining its exact binding.
      final context = _NoEnvironmentContext(sessionId);
      final tools = await _commandOutputSearchTools(remote.extensions, context);
      final run = AgentRun(
        id: RunId('later-historical-output-search'),
        sessionId: sessionId,
      )..start();
      expect(run.id.value, isNot(reference['runId']));
      final arguments = <String, Object?>{
        ...reference,
        'pattern': retainedOutputDiagnostic,
        'before': 1,
        'after': 1,
        'maxMatches': 1,
      };
      final first = await searchCommandOutput(tools, run, arguments);
      expect(first.outcome.disposition, ToolOutcomeDisposition.success);
      final firstBody = commandOutputJson(first.outcome.modelContent);
      expect(firstBody['matchCount'], 1);
      expect(firstBody['captureState'], 'complete');
      Iterable<Object?> hits(Map<String, Object?> page) {
        final fields = page['lineFields']! as List;
        final lines = page['lines']! as Map;
        expect(lines.keys, ['stdout']);
        return (lines['stdout']! as List)
            .cast<List<Object?>>()
            .where((row) => row[fields.indexOf('kind')] == 'hit')
            .map((row) => row[fields.indexOf('text')]);
      }

      expect(hits(firstBody), ['$retainedOutputDiagnostic 1']);
      final cursor = firstBody['cursor']! as String;
      final continuedArguments = {...arguments, 'cursor': cursor};
      final second = await searchCommandOutput(tools, run, continuedArguments);
      expect(second.invocation.id, isNot(first.invocation.id));
      expect(second.outcome.disposition, ToolOutcomeDisposition.success);
      expect(hits(commandOutputJson(second.outcome.modelContent)), [
        '$retainedOutputDiagnostic 2',
      ]);
      expect(
        second.outcome.modelContent,
        isNot(contains('$retainedOutputDiagnostic 1')),
      );

      for (final wrong in [
        {...arguments, 'runId': 'unrelated-run'},
        {...arguments, 'toolInvocationId': 'unrelated-invocation'},
      ]) {
        final missing = await searchCommandOutput(tools, run, wrong);
        final body = commandOutputJson(missing.outcome.modelContent);
        expect(body['captureState'], 'absent');
        expect(body['stop'], 'absent');
        expect(body['exhaustive'], isFalse);
        expect(body['lines'], const <String, Object?>{});
        expect(body['cursor'], isNull);
        expect(
          missing.outcome.modelContent,
          isNot(contains('$retainedOutputDiagnostic 1')),
        );
      }
      final otherContext = _NoEnvironmentContext(other.id);
      final otherTools = await _commandOutputSearchTools(
        remote.extensions,
        otherContext,
      );
      final otherRun = AgentRun(
        id: RunId('other-session-output-search'),
        sessionId: other.id,
      )..start();
      final isolated = await searchCommandOutput(
        otherTools,
        otherRun,
        arguments,
      );
      expect(isolated.outcome.disposition, ToolOutcomeDisposition.failure);
      expect(isolated.outcome.hostData['code'], 'association_mismatch');
      expect(
        isolated.outcome.modelContent,
        isNot(contains('$retainedOutputDiagnostic 1')),
      );
      expect(
        commandOutputJson(isolated.outcome.modelContent),
        isNot(contains('lines')),
      );
      otherRun.complete();
      for (final key in ['sessionId', 'environmentId']) {
        final invalid = await commandOutputSearchResolution(tools, run, {
          ...arguments,
          key: other.id.value,
        });
        expect(
          (invalid as RejectedToolProposal).failure.kind,
          ToolProposalFailureKind.invalidArguments,
        );
      }
      final wrongContext = ToolExecutionContext(
        sessionId: other.id,
        runId: run.id,
        toolInvocationId: 'wrong-session-execution',
      );
      await expectLater(
        () => first.invocation.tool.executable.describe(
          first.invocation.arguments,
          wrongContext,
        ),
        throwsStateError,
      );
      await expectLater(
        first.invocation.tool.executable
            .execute(first.invocation.arguments, wrongContext)
            .toList(),
        throwsStateError,
      );
      expect(context.requested, isEmpty);
      expect(otherContext.requested, isEmpty);

      await fixture.command.close();
      final replacement = await startWithProjectStorage(
        remote,
        RemoteToolBackend.command,
        fixture.lifecycle,
      );
      final fresh = await _commandOutputSearchTools(remote.extensions, context);
      final rejected = await searchCommandOutput(
        fresh,
        run,
        continuedArguments,
      );
      expect(rejected.outcome.disposition, ToolOutcomeDisposition.failure);
      expect(rejected.outcome.hostData['code'], 'invalid_search_cursor');
      final restarted = await searchCommandOutput(fresh, run, arguments);
      expect(restarted.outcome.disposition, ToolOutcomeDisposition.success);
      expect(
        commandOutputJson(restarted.outcome.modelContent)['lines'],
        firstBody['lines'],
      );
      final stale = await commandOutputSearchResolution(tools, run, arguments);
      expect(
        (stale as RejectedToolProposal).failure.kind,
        ToolProposalFailureKind.staleBinding,
      );
      for (final old in [
        tools.byAlias('search_command_output')!,
        fixture.tools.byAlias('search_command_output')!,
      ]) {
        expect(
          old.executable.validateBinding,
          throwsA(isA<StaleToolBindingException>()),
        );
        await expectLater(
          old.executable
              .execute(first.invocation.arguments, first.invocation.context)
              .toList(),
          throwsA(isA<StaleToolBindingException>()),
        );
      }
      expect(
        await commandOutputSnapshot(
          replacement.connection,
          sessionId,
          reference,
        ),
        before,
      );
      expect(context.requested, isEmpty);
      expect(fixture.process.opens, 1);
      expect(fixture.git.connection.isClosed, isTrue);
      expect(replacement.connection.isClosed, isFalse);
      expect(remote.host.isClosed, isFalse);
      run.complete();
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  test(
    'nested Command/Git streams preserve argv, cwd, bounded summaries, completion, timeout and domain failure',
    () async {
      final fixture = await createCommandFixture(remote);
      Future<ToolExecutionObservation> execute(
        Map<String, Object?> arguments,
      ) async {
        final invocation = await commandInvocation(
          fixture.tools,
          fixture.process.sessionId,
          arguments,
        );
        return collectToolExecution(
          invocation.tool.executable.execute(
            invocation.arguments,
            invocation.context,
          ),
        ).timeout(remoteToolBound);
      }

      final literal = await execute({
        'program': '/usr/bin/printf',
        'arguments': ['%s', r'$(touch forbidden); | > literal'],
        'workingDirectory': './nested//',
        'timeoutSeconds': 601,
      });
      expect(
        literal.outcome.hostData['stdout'],
        r'$(touch forbidden); | > literal',
      );
      expect(
        await File('${fixture.worktree.path}/nested/forbidden').exists(),
        isFalse,
      );
      final eventsBefore = fixture.process.events.length;
      final result = await execute({
        'program': '/bin/sh',
        'arguments': [
          '-c',
          'printf "first\\n"; printf "error\\n" >&2; pwd; exit 7',
        ],
        'workingDirectory': 'nested',
        'timeoutSeconds': 1800,
      });
      expect(result.outcome.disposition, ToolOutcomeDisposition.success);
      expect(result.outcome.hostData['timeoutSeconds'], 1800);
      expect(result.outcome.hostData['exitCode'], 7);
      expect(result.outcome.hostData['termination'], 'exited');
      expect(
        result.outcome.hostData['stdout'],
        'first\n${fixture.worktree.path}/nested\n',
      );
      expect(result.outcome.hostData['stderr'], 'error\n');
      expect(result.progress, isEmpty);
      expect(result.outcome.hostData['captureState'], 'complete');
      expect(
        fixture.process.events.last.kind,
        EnvironmentProcessEventKind.completed,
      );
      for (final stream in ['stdout', 'stderr']) {
        expect(
          fixture.process.events
              .skip(eventsBefore)
              .where((event) => event.output?.stream.name == stream)
              .map((event) => event.output!.text)
              .join(),
          result.outcome.hostData[stream],
        );
      }
      final bounded = await execute({
        'program': '/bin/sh',
        'arguments': [
          '-c',
          'head -c 40000 /dev/zero; head -c 40000 /dev/zero >&2',
        ],
      });
      for (final stream in ['stdout', 'stderr']) {
        expect((bounded.outcome.hostData[stream] as String).length, 8192);
        expect(bounded.outcome.hostData['${stream}Truncated'], isTrue);
      }
      final timeout = await execute({
        'program': '/bin/sleep',
        'arguments': ['300'],
        'timeoutSeconds': 1,
      });
      expect(timeout.outcome.disposition, ToolOutcomeDisposition.success);
      expect(timeout.outcome.hostData['termination'], 'timedOut');
      expect(timeout.outcome.hostData['exitCode'], isNull);
      final failed = await execute({'program': '/adele-missing-executable'});
      expect(failed.outcome.failureKind, ToolFailureKind.domain);
      expect(failed.outcome.hostData['code'], 'process_executable_not_found');
      expect(fixture.command.connection.isClosed, isFalse);
      expect(fixture.git.connection.isClosed, isFalse);
      expect(remote.host.isClosed, isFalse);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );

  for (final retirement in ['consumer', 'invocation', 'provider']) {
    test(
      'real Command $retirement cancellation terminates the owned Git process group',
      () async {
        final fixture = await createCommandFixture(remote);
        final invocation = await commandInvocation(
          fixture.tools,
          fixture.process.sessionId,
          {
            'program': '/bin/sh',
            'arguments': [
              '-c',
              r'''sleep 300 & child=$!; trap 'wait "$child"; exit 0' TERM; printf 'owned:%s:%s\n' "$$" "$child"; wait "$child"''',
            ],
            'timeoutSeconds': 60,
          },
        );
        final started = Completer<List<int>>();
        final finished = Completer<void>();
        final received = <ToolExecutionEvent>[];
        final errors = <Object>[];
        var output = '';
        fixture.process.onEvent = (event) {
          if (event.output == null) return;
          output += event.output!.text;
          final match = RegExp(r'owned:(\d+):(\d+)\n').firstMatch(output);
          if (match != null && !started.isCompleted) {
            started.complete([int.parse(match[1]!), int.parse(match[2]!)]);
          }
        };
        final subscription = invocation.tool.executable
            .execute(invocation.arguments, invocation.context)
            .listen(
              (event) {
                received.add(event);
                expect(event, isNot(isA<ToolExecutionProgress>()));
              },
              onError: errors.add,
              onDone: finished.complete,
            );
        addTearDown(subscription.cancel);
        final pids = await started.future.timeout(remoteToolBound);
        // Emergency cleanup also runs on an assertion failure; never leave test children.
        addTearDown(() {
          for (final pid in pids) {
            Process.killPid(pid, ProcessSignal.sigkill);
          }
        });
        for (final pid in pids) {
          expect(await Directory('/proc/$pid').exists(), isTrue);
        }
        if (retirement == 'consumer') {
          await subscription.cancel().timeout(remoteToolBound);
        } else {
          if (retirement == 'invocation') {
            await fixture.command.retire().timeout(remoteToolBound);
          } else {
            await fixture.git.close().timeout(remoteToolBound);
          }
          await finished.future.timeout(remoteToolBound);
          expect(errors, contains(isA<StaleToolBindingException>()));
        }
        await _expectProcessesGone(pids);
        pids.clear();
        final count = received.length;
        expect(received.whereType<ToolExecutionTerminal>(), isEmpty);
        expect(remote.host.isClosed, isFalse);
        if (retirement == 'invocation') {
          await fixture.command.close();
          await startWithProjectStorage(
            remote,
            RemoteToolBackend.command,
            fixture.lifecycle,
          );
        } else if (retirement == 'provider') {
          await startWithProjectStorage(
            remote,
            RemoteToolBackend.git,
            fixture.lifecycle,
          );
        }
        final fresh = (await ModelToolComposer(
          remote.extensions,
        ).materialize(fixture.context)).materialize();
        final next = await commandInvocation(fresh, fixture.process.sessionId, {
          'program': '/bin/echo',
          'arguments': ['replacement'],
        });
        expect(
          (await collectToolExecution(
            next.tool.executable.execute(next.arguments, next.context),
          ).timeout(remoteToolBound)).outcome.hostData['stdout'],
          'replacement\n',
        );
        expect(
          received,
          hasLength(count),
          reason: 'Expired streams cannot reach a replacement.',
        );
        if (retirement != 'consumer') {
          expect(
            invocation.tool.executable.validateBinding,
            throwsA(isA<StaleToolBindingException>()),
          );
        }
      },
      skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
    );
  }

  test('real Filesystem AOT describes four routes, preserves '
      'conditional mutations, and retires independently of Search', () async {
    final authority = _FilesystemProvider();
    final fixture = await createModelToolHostFixture(
      selectedProvider: authority,
    );
    addTearDown(fixture.lifecycle.close);
    final activation = await remote.start(RemoteToolBackend.filesystem);
    expect(activation.connection.capabilityExposures, isEmpty);
    final exposure = activation.connection.extensionExposures.single;
    expect(
      exposure.extensionId,
      '${RemoteToolBackend.filesystem.pluginId}.model-tools',
    );
    expect(exposure.serviceId, remoteModelToolServiceId);
    expect(exposure.metadata, {
      'hostServices': [
        authorizedEnvironmentReadServiceId,
        authorizedEnvironmentExternalFileReadServiceId,
        authorizedEnvironmentMutationServiceId,
      ],
    });
    final tools = (await buildModelToolCatalogForSession(
      sessionId: fixture.sessionId,
      environmentRuntime: fixture.runtime,
      extensions: remote.extensions,
    )).materialize();
    expect(tools.tools.map((tool) => tool.modelDefinition.alias), [
      'read_file',
      'apply_patch',
      'create_file',
      'delete_file',
    ]);
    expect(authority.calls, isEmpty);
    final runId = RunId('filesystem-run');
    Future<ToolOutcome> invoke(
      String alias,
      Map<String, Object?> arguments,
    ) async {
      final resolved = await const ToolInvocationResolver().resolve(
        invocationId: ToolInvocationId('filesystem-$alias'),
        proposal: ProviderToolProposal(
          providerCallId: 'call-$alias',
          alias: alias,
          arguments: arguments,
        ),
        tools: tools,
        runId: runId,
        sessionId: fixture.sessionId,
      );
      expect(resolved, isA<ResolvedToolProposal>());
      final invocation = (resolved as ResolvedToolProposal).invocation;
      final before = authority.calls.toList();
      final allowed = await const ToolPolicyGate().evaluate(
        invocation: invocation,
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
        interruptionId: RunInterruptionId('unused'),
      );
      expect(authority.calls, before);
      final effects = allowed.effects;
      expect(effects.targets.single.scope, FileSystemScope.workspace);
      final pathKey = alias == 'read_file' ? 'path' : 'relativePath';
      expect(
        effects.targets.single.uri.toString(),
        'adele-environment:/${fixture.environmentId.value}/${invocation.canonicalArguments[pathKey]}',
      );
      expect(effects.effects, {
        alias == 'read_file' ? ToolEffect.fileRead : ToolEffect.fileMutation,
      });
      expect(effects.uncertainty, EffectUncertainty.none);
      final run = AgentRun(id: runId, sessionId: fixture.sessionId)..start();
      return (await collectToolExecution(
        run.startToolExecution(allowed as ToolExecutionAllowed).events(),
      )).outcome;
    }

    final invalid = await const ToolInvocationResolver().resolve(
      invocationId: ToolInvocationId('invalid'),
      proposal: ProviderToolProposal(
        providerCallId: 'invalid',
        alias: 'create_file',
        arguments: {'relativePath': '../outside', 'content': 'no'},
      ),
      tools: tools,
      runId: runId,
      sessionId: fixture.sessionId,
    );
    expect(
      (invalid as RejectedToolProposal).failure.kind,
      ToolProposalFailureKind.invalidArguments,
    );
    expect(authority.calls, isEmpty);
    final read = await invoke('read_file', {'path': './source.txt'});
    expect(read.hostData['path'], 'source.txt');
    expect(read.hostData['revision'], 'R1');
    final patch = {
      'relativePath': 'source.txt',
      'expectedRevision': read.hostData['revision'],
      'edits': [
        {'search': 'old', 'replace': 'intermediate'},
        {'search': 'intermediate', 'replace': 'new'},
      ],
    };
    authority.conflict = true;
    final conflict = await invoke('apply_patch', patch);
    expect(conflict.failureKind, ToolFailureKind.domain);
    expect(conflict.hostData['code'], environmentRevisionConflictCode);
    expect(conflict.effectCertainty, EffectCertainty.knownNotOccurred);
    expect(authority.text['source.txt'], 'old\n');
    authority.conflict = false;
    final changed = await invoke('apply_patch', patch);
    expect(changed.effectCertainty, EffectCertainty.knownOccurred);
    expect(authority.text['source.txt'], 'new\n');
    expect(authority.calls, [
      'read:source.txt',
      'read:source.txt',
      'replace:source.txt:R1',
      'read:source.txt',
      'replace:source.txt:R1',
    ]);

    final exists = await invoke('create_file', {
      'relativePath': 'source.txt',
      'content': 'overwrite',
    });
    expect(exists.hostData['code'], environmentFileAlreadyExistsCode);
    expect(authority.text['source.txt'], 'new\n');
    final created = await invoke('create_file', {
      'relativePath': 'new.txt',
      'content': 'new file\n',
    });
    expect(created.disposition, ToolOutcomeDisposition.success);
    final observed = await invoke('read_file', {'path': 'new.txt'});
    expect(observed.hostData['revision'], created.hostData['revision']);
    final deleting = {
      'relativePath': 'new.txt',
      'expectedRevision': observed.hostData['revision'],
    };
    authority.conflict = true;
    final rejected = await invoke('delete_file', deleting);
    expect(rejected.hostData['code'], environmentRevisionConflictCode);
    expect(rejected.effectCertainty, EffectCertainty.knownNotOccurred);
    expect(authority.text, contains('new.txt'));
    authority.conflict = false;
    expect(
      (await invoke('delete_file', deleting)).disposition,
      ToolOutcomeDisposition.success,
    );
    expect(authority.text, isNot(contains('new.txt')));
    expect(activation.connection.isClosed, isFalse);
    final sibling = await remote.start(RemoteToolBackend.search);
    await activation.close();
    for (final tool in tools.tools) {
      expect(
        tool.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
    }
    final searchContext = await SearchContext.create();
    final survivingTools = await searchContext.compose(remote.extensions);
    expect(survivingTools.byAlias('search'), isNotNull);
    expect(survivingTools.byAlias('glob'), isNotNull);
    expect(sibling.connection.isClosed, isFalse);
    expect(remote.host.isClosed, isFalse);
  });

  test(
    'real Git searches the Task worktree or an approved external scope with context; '
    'Search and Environment generations retire independently',
    () async {
      final container = await Directory.systemTemp.createTemp(
        'adele-search-git-',
      );
      addTearDown(() => container.delete(recursive: true));
      final source = Directory.fromUri(container.uri.resolve('source/'));
      await source.create();
      final sourceFile = File.fromUri(source.uri.resolve('src/fixture.txt'));
      await sourceFile.parent.create();
      await sourceFile.writeAsString('needle.* committed Project source\n');
      await runFixtureGit(source, ['init']);
      await runFixtureGit(source, ['add', '.']);
      await runFixtureGit(source, [
        '-c',
        'user.name=ADELE Test',
        '-c',
        'user.email=adele@example.invalid',
        'commit',
        '-m',
        'Search fixture',
      ]);

      late final PluginBackendActivation gitA;
      final searchA = await remote.start(RemoteToolBackend.search);
      final chat = ChatStrategyPlugin();
      addTearDown(chat.activate(remote.extensions).close);
      final store = InMemoryProductStore();
      final lifecycle = ProductLifecycleCoordinator.generated(
        store: store,
        registry: remote.capabilities,
        extensions: remote.extensions,
        ids: MonotonicProductIdSource(seed: 'remote-search'),
        captureEstablishmentOwner: (binding) =>
            gitEstablishmentOwner(gitA, binding),
      );
      addTearDown(lifecycle.close);
      gitA = await startWithProjectStorage(
        remote,
        RemoteToolBackend.git,
        lifecycle,
      );
      final project = lifecycle.createProject(source.uri);
      final created = await lifecycle.createTask(
        projectId: project.id,
        title: 'Search Task source',
      );
      final session = lifecycle.createSession(
        taskId: created.task.id,
        strategyId: chatStrategyId,
      );
      final authority = store.requireSessionAuthority(session.id);
      final materializationA = lifecycle.environmentRuntime
          .currentMaterialization(created.environment.id)!;
      expect(authority.environmentId, created.environment.id);
      final worktree = Directory(
        gitWorktreeFixturePath(project, materializationA.environment),
      );
      expect(worktree.path, isNot(source.path));
      final taskFile = File.fromUri(worktree.uri.resolve('src/fixture.txt'));
      await taskFile.writeAsString(
        'Task-only header\nneedle.* authorized Task source\n',
      );
      await sourceFile.writeAsString('needle.* unauthorized Project source\n');
      await File.fromUri(
        source.uri.resolve('src/project-only.txt'),
      ).writeAsString('Project discovery decoy\n');
      await _writeWorkspaceSearchFiles(worktree);
      final decoy = File('${source.path}/decoy/portable-project.txt');
      await decoy.parent.create();
      await decoy.writeAsString('needle Project decoy\n');

      Future<MaterializedToolSet> sessionTools() async =>
          (await buildModelToolCatalogForSession(
            sessionId: session.id,
            environmentRuntime: lifecycle.environmentRuntime,
            extensions: remote.extensions,
          )).materialize();
      void expectRetired(MaterializedToolSet tools) {
        for (final alias in ['search', 'glob']) {
          expect(
            tools.byAlias(alias)!.executable.validateBinding,
            throwsA(isA<StaleToolBindingException>()),
          );
        }
      }

      final toolsA = await sessionTools();
      expect(toolsA.tools.map((tool) => tool.definition.id.value), [
        'dev.adele.plugin.search-tools.search',
        'dev.adele.plugin.search-tools.glob',
      ]);
      final result = await executeSearch(toolsA, session.id);
      expect(result.disposition, ToolOutcomeDisposition.success);
      expect(result.hostData['engine'], 'ripgrep');
      expect(result.hostData['version'], isNotEmpty);
      if (Platform.environment['GITHUB_ACTIONS'] == 'true') {
        expect(result.hostData['version'], '14.1.1');
      }
      expect(result.hostData['environmentId'], created.environment.id.value);
      expect(result.hostData['matches'], [
        {
          'path': 'src/fixture.txt',
          'lineNumber': 2,
          'snippet': 'needle.* authorized Task source',
        },
      ]);
      expect(result.modelContent, isNot(contains('unauthorized Project')));

      final scopedGlob = await resolveSearch(toolsA, session.id, {
        'path': './src//',
        'pattern': '*.txt',
      }, alias: 'glob');
      expect(scopedGlob.canonicalArguments['path'], 'src');
      final discovered = await executeResolvedSearch(scopedGlob);
      expect(discovered.hostData['path'], 'src');
      expect(discovered.hostData['matches'], [
        {'path': 'src/fixture.txt', 'kind': 'file'},
      ]);
      await _expectWorkspaceSearch(toolsA, session.id, created.environment.id);
      await _expectExternalGitSearch(toolsA, authority, container);

      await remote.host.stopPlugin(RemoteToolBackend.search.pluginId);
      await searchA.connection.terminated.timeout(remoteToolBound);
      expect(remote.extensions.discover(modelToolContributions), isEmpty);
      expectRetired(toolsA);
      expect((await sessionTools()).tools, isEmpty);
      expect(gitA.connection.isClosed, isFalse);
      expect(materializationA.validateBinding, returnsNormally);
      expect(
        (await materializationA.provider.readFile(
          created.environment.id,
          'src/fixture.txt',
        )).text,
        'Task-only header\nneedle.* authorized Task source\n',
      );
      final searchB = await remote.start(RemoteToolBackend.search);
      await searchA.close();
      expect(searchB.connection.isClosed, isFalse);
      final toolsB = await sessionTools();
      expect(
        (await executeSearch(toolsB, session.id)).hostData['matches'],
        result.hostData['matches'],
      );
      expectRetired(toolsA);

      await gitA.close();
      expectRetired(toolsB);
      expect(searchB.connection.isClosed, isFalse);
      final gitB = await startWithProjectStorage(
        remote,
        RemoteToolBackend.git,
        lifecycle,
      );
      final toolsC = await sessionTools();
      final materializationB = lifecycle.environmentRuntime
          .currentMaterialization(created.environment.id)!;
      expect(materializationB, isNot(same(materializationA)));
      expect(materializationB.environment.id, materializationA.environment.id);
      expect(
        (await executeSearch(toolsC, session.id)).hostData['matches'],
        result.hostData['matches'],
      );
      final glob = await resolveSearch(toolsC, session.id, {
        'pattern': 'src/**',
      }, alias: 'glob');
      expect(
        (await executeResolvedSearch(glob)).hostData['matches'],
        discovered.hostData['matches'],
      );
      expectRetired(toolsB);
      expectRetired(toolsA);
      expect(
        await sourceFile.readAsString(),
        'needle.* unauthorized Project source\n',
      );
      expect(
        await taskFile.readAsString(),
        'Task-only header\nneedle.* authorized Task source\n',
      );
      expect(gitB.connection.isClosed, isFalse);
      expect(remote.host.isClosed, isFalse);
    },
    skip: stockSearchSkipReason,
  );

  test(
    'independent nonprimary Environment runs real ripgrep but stock Search Tools omit search and glob',
    () async {
      final executable =
          directSystemRipgrep ?? fail('Required system ripgrep is missing.');
      final container = await Directory.systemTemp.createTemp(
        'adele-search-independent-',
      );
      addTearDown(() => container.delete(recursive: true));
      final source = Directory('${container.path}/source');
      final primary = Directory('${container.path}/primary');
      final additional = Directory('${container.path}/additional');
      await _writeWorkspaceSearchFiles(additional);
      for (final (root, label) in [(primary, 'primary'), (source, 'Project')]) {
        final decoy = File('${root.path}/~/portable-exact.txt');
        await decoy.parent.create(recursive: true);
        await decoy.writeAsString('needle $label decoy\n');
      }

      final (
        :backend,
        :runtime,
        :session,
      ) = await startIndependentProcessEnvironment(
        remote,
        source: source,
        primary: primary,
        additional: additional,
        onlyExecutable: executable,
      );
      final search = await remote
          .start(RemoteToolBackend.search)
          .timeout(remoteToolBound);
      expect(search.connection, isNot(same(backend.connection)));
      final contribution = remote.extensions
          .discover(modelToolContributions)
          .single;
      expect(contribution.id, searchToolsExtensionId);
      contribution.validate();
      final probe = backend.connection.channelFor(
        backend.connection.defaultConfigurationContext,
        'probe',
      );
      Future<({List<Map<Object?, Object?>> requests, List<Object?> processes})>
      snapshot() async {
        final state =
            await probe.request('snapshot', {}).timeout(remoteToolBound) as Map;
        final requests = (state['requests'] as List)
            .cast<Map<Object?, Object?>>();
        for (final request in requests) {
          expect(request['serviceId'], environmentProviderServiceId);
          expect(request['configurationContext'], 'a');
        }
        expect(
          runtime.currentMaterialization(EnvironmentId('primary')),
          isNull,
        );
        expect(backend.connection.isClosed, isFalse);
        expect(search.connection.isClosed, isFalse);
        contribution.validate();
        return (requests: requests, processes: state['processes'] as List);
      }

      final catalog = await buildModelToolCatalogForSession(
        sessionId: session.id,
        environmentRuntime: runtime,
        extensions: remote.extensions,
      ).timeout(remoteToolBound);
      final tools = catalog.materialize();
      final before = await snapshot();

      // The adapter reports search_unavailable, so the stock backend has no profile.
      expect(tools.byAlias('search'), isNull);
      expect(tools.byAlias('glob'), isNull);
      final ids = tools.tools.map((tool) => tool.definition.id);
      expect(ids, isNot(contains(searchToolId)));
      expect(ids, isNot(contains(globToolId)));
      expect(before.requests.map((request) => request['method']), [
        environmentProviderServiceRestoreId,
        environmentProviderServiceDescribeSearchId,
      ]);
      expect(before.requests.last['payload'], {'environmentId': 'additional'});
      expect(before.processes, isEmpty);

      // Test-only positive control, not an invocation or a grant to Search Tools.
      final captured = CapturedSessionEnvironment(
        session: session,
        environmentRuntime: runtime,
      );
      expect(captured.environment.id, EnvironmentId('additional'));
      final selected = runtime.currentMaterialization(captured.environment.id)!;
      final live = await captured.materialize().timeout(remoteToolBound);
      expect(live, same(selected));
      expect(backend.owns(live.binding), isTrue);
      const arguments = [
        '--no-config',
        '--color=never',
        '--no-heading',
        '--no-filename',
        '--no-line-number',
        '--fixed-strings',
        '--',
        'needle',
        './~/portable-exact.txt',
      ];
      final result = await (live.provider as GeneratedEnvironmentProvider)
          .runBufferedProcess(
            captured.environment.id,
            EnvironmentBufferedProcessRequest(
              program: executable,
              arguments: arguments,
              relativeWorkingDirectory: '',
              stdinBase64: '',
              timeoutSeconds: 5,
            ),
          )
          .timeout(remoteToolBound);
      expect(result.exitCode, 0);
      expect(result.stderrBase64, isEmpty);
      expect(
        base64Decode(result.stdoutBase64),
        utf8.encode('needle one needle\nneedle two\n'),
      );
      final after = await snapshot();
      expect(after.requests, [
        ...before.requests,
        containsPair('method', environmentProviderServiceRunBufferedProcessId),
      ]);
      expect(after.processes, [
        {
          'providerId': 'test.environment.a',
          'environmentId': 'additional',
          'cwd': await additional.resolveSymbolicLinks(),
          'program': executable,
          'arguments': arguments,
          'stdinBase64': '',
          'exitCode': 0,
        },
      ]);
    },
    skip: stockSearchSkipReason,
  );
}

Future<void> _writeWorkspaceSearchFiles(Directory root) async {
  final tilde = await Directory('${root.path}/~').create(recursive: true);
  const shared = 'before\nneedle one needle\nbetween\nneedle two\n';
  await File(
    '${tilde.path}/portable-exact.txt',
  ).writeAsString('${shared}after\n');
  await File(
    '${tilde.path}/portable-extra.txt',
  ).writeAsString('${shared}needle PRIVATE\nprivate tail\n');
}

Future<void> _expectWorkspaceSearch(
  MaterializedToolSet tools,
  SessionId sessionId,
  EnvironmentId environmentId,
) async {
  var nextRun = 0;
  Future<ToolOutcome> invoke(
    String alias,
    Map<String, Object?> proposal, {
    String? file,
    required Map<String, Object?> expectedData,
    bool missing = false,
  }) async {
    // resolveSearch reuses the invocation ID for each alias.
    final run = AgentRun(
      id: RunId('workspace-search-${++nextRun}'),
      sessionId: sessionId,
    )..start();
    final invocation = await resolveSearch(
      tools,
      sessionId,
      proposal,
      alias: alias,
      runId: run.id,
    );
    final canonical = {
      ...proposal,
      'path': file == null ? '' : './~/$file',
      'includeIgnored': false,
    };
    expect(invocation.canonicalArguments, canonical);
    final allowed = await const ToolPolicyGate()
        .evaluate(
          invocation: invocation,
          policy: const FixedToolPolicy(ToolPolicyDecision.allow),
          interruptionId: RunInterruptionId('unused'),
        )
        .timeout(remoteToolBound);
    expect(allowed, isA<ToolExecutionAllowed>());
    expect(allowed.effects.effects, {ToolEffect.fileRead});
    expect(allowed.effects.uncertainty, EffectUncertainty.none);
    final target = allowed.effects.targets.single;
    expect(target.scope, FileSystemScope.workspace);
    expect(target.uri.scheme, 'adele-search');
    expect(target.uri.pathSegments, [
      'environment:${environmentId.value}',
      alias == 'glob' ? 'discovery' : 'content',
      'workspace',
      if (file == null) '' else ...['~', file],
    ]);

    final observation = await collectToolExecution(
      run.startToolExecution(allowed as ToolExecutionAllowed).events(),
    ).timeout(remoteToolBound);
    run.complete();
    expect(observation.progress, isEmpty);
    final outcome = observation.outcome;
    expect(
      outcome.disposition,
      missing ? ToolOutcomeDisposition.failure : ToolOutcomeDisposition.success,
      reason: outcome.hostDiagnostic,
    );
    expect(
      outcome.effectCertainty,
      missing ? EffectCertainty.uncertain : EffectCertainty.knownOccurred,
    );
    expect(outcome.hostData, {
      ...canonical,
      'environmentId': environmentId.value,
      'engine': 'ripgrep',
      'version': allOf(isA<String>(), isNotEmpty),
      ...expectedData,
    });
    for (final surface in [
      outcome.modelContent,
      jsonEncode(outcome.hostData),
      outcome.hostDiagnostic ?? '',
    ]) {
      expect(surface, isNot(contains('portable-project.txt')));
      expect(surface, isNot(contains('PRIVATE')));
      expect(surface, isNot(contains('private tail')));
    }
    return outcome;
  }

  final glob = await invoke(
    'glob',
    {'pattern': '*/portable-*.txt'},
    expectedData: {
      'matches': [
        {'path': './~/portable-exact.txt', 'kind': 'file'},
        {'path': './~/portable-extra.txt', 'kind': 'file'},
      ],
      'retainedCount': 2,
      'coverage': 'complete',
      'truncated': false,
    },
  );
  final lines = glob.modelContent.split('\n');
  expect(lines, [
    'Glob results:',
    'Scope: root',
    'Pattern: "*/portable-*.txt"',
    'Project ignores: applied.',
    'Files:',
    '"./~/portable-exact.txt"',
    '"./~/portable-extra.txt"',
    'Complete.',
  ]);
  final [first, second] = [
    for (final line in lines)
      if (line.startsWith('"')) jsonDecode(line) as String,
  ];

  for (final (path, file, truncated) in [
    (first, 'portable-exact.txt', false),
    (second, 'portable-extra.txt', true),
  ]) {
    final expectedPath = './~/$file';
    final search = await invoke(
      'search',
      {'path': path, 'pattern': 'needle', 'limit': 2, 'context': 1},
      file: file,
      expectedData: {
        'matches': [
          {
            'path': expectedPath,
            'lineNumber': 2,
            'snippet': 'needle one needle',
          },
          {'path': expectedPath, 'lineNumber': 4, 'snippet': 'needle two'},
        ],
        'retainedCount': 2,
        'coverage': truncated ? 'matchLimit' : 'complete',
        'truncated': truncated,
        'contextLines': [
          {'matchIndex': 0, 'lineNumber': 1, 'snippet': 'before'},
          {'matchIndex': anyOf(0, 1), 'lineNumber': 3, 'snippet': 'between'},
          if (!truncated)
            {'matchIndex': 1, 'lineNumber': 5, 'snippet': 'after'},
        ],
        'contextIncomplete': truncated,
      },
    );
    expect(search.modelContent.split('\n'), [
      'Search results:',
      'Scope: "$expectedPath"',
      'Project ignores: applied.',
      '1- "before"',
      '2: "needle one needle"',
      '3- "between"',
      '4: "needle two"',
      if (truncated) ...[
        'Results truncated: match limit (2). Raise the limit or narrow the scope or pattern.',
        'Context incomplete. Some surrounding lines were omitted.',
      ] else ...[
        '5- "after"',
        'Complete.',
      ],
    ]);
  }

  final empty = await invoke(
    'search',
    {'path': first, 'pattern': 'absent'},
    file: 'portable-exact.txt',
    expectedData: {
      'matches': [],
      'retainedCount': 0,
      'coverage': 'complete',
      'truncated': false,
    },
  );
  expect(
    empty.modelContent,
    'Search results:\nScope: "./~/portable-exact.txt"\n'
    'Project ignores: applied.\nNo matches.\nComplete.',
  );

  final missing = await invoke(
    'search',
    {'path': './~/portable-missing.txt', 'pattern': 'needle'},
    file: 'portable-missing.txt',
    missing: true,
    expectedData: {'code': 'not_found', 'details': isA<Map<String, Object?>>()},
  );
  expect(missing.failureKind, ToolFailureKind.domain);
  expect(
    missing.modelContent,
    startsWith('Environment search failed (not_found):'),
  );
  expect(missing.modelContent, isNot(contains('needle')));
}

Future<void> _expectExternalGitSearch(
  MaterializedToolSet tools,
  SessionEnvironmentAuthority authority,
  Directory container,
) async {
  // A sibling of the disposable Project, never its parent or the user's home.
  final outside = await Directory('${container.path}/external').create();
  final scope = await outside.resolveSymbolicLinks();
  final file = '$scope/fixture.txt';
  await File(
    file,
  ).writeAsString('Header\nneedle external source\nFooter\nOutside radius\n');
  await Directory('$scope/nested').create();
  await File('$scope/nested/other.txt').writeAsString('Not a direct child.\n');

  final run = AgentRun(
    id: RunId('external-git-search'),
    sessionId: authority.sessionId,
  )..start();
  const gate = ToolPolicyGate();
  Future<ToolOutcome> approved(String alias, String pattern) async {
    final invocation = await resolveSearch(
      tools,
      run.sessionId,
      {
        'path': '$scope//./',
        'pattern': pattern,
        if (alias == 'search') 'context': 1,
      },
      alias: alias,
      runId: run.id,
    );
    final pending =
        await gate.evaluate(
              invocation: invocation,
              policy: const FixedToolPolicy(ToolPolicyDecision.ask),
              interruptionId: RunInterruptionId('approve-$alias'),
            )
            as ToolApprovalRequired;
    final approval = pending.interruption;
    run.interrupt(approval);
    expect(run.state, RunState.waiting);
    expect(approval.canonicalArguments, {
      'path': scope,
      'pattern': pattern,
      'includeIgnored': false,
      if (alias == 'search') 'context': 1,
    });
    expect(approval.effects.effects, {ToolEffect.fileRead});
    expect(approval.effects.uncertainty, EffectUncertainty.none);
    final target = approval.effects.targets.single;
    expect(target.scope, FileSystemScope.external);
    expect(target.uri.scheme, 'adele-search');
    expect(target.uri.pathSegments, [
      'environment:${authority.environmentId.value}',
      alias == 'glob' ? 'discovery' : 'content',
      'filesystemRoot',
      ...scope.split('/').skip(1),
    ]);
    final allowed = gate.approve(
      run.resolveInterruption(
        ToolApprovalResolution(
          interruptionId: approval.id,
          toolInvocationId: invocation.id,
          approved: true,
        ),
      ),
    );
    final result = await collectToolExecution(
      run.startToolExecution(allowed).events(),
    ).timeout(remoteToolBound);
    final outcome = result.outcome;
    expect(
      outcome.disposition,
      ToolOutcomeDisposition.success,
      reason: outcome.hostDiagnostic,
    );
    expect(outcome.hostData['environmentId'], authority.environmentId.value);
    expect(outcome.hostData['engine'], 'ripgrep');
    expect(outcome.hostData['path'], scope);
    expect(outcome.hostData['pattern'], pattern);
    expect(outcome.hostData['coverage'], 'complete');
    return outcome;
  }

  final glob = await approved('glob', '*.txt');
  expect(glob.hostData['matches'], [
    {'path': file, 'kind': 'file'},
  ]);
  expect(
    glob.modelContent,
    'Glob results:\nScope: ${jsonEncode(scope)}\nPattern: "*.txt"\n'
    'Local ignores: applied.\nFiles:\n${jsonEncode(file)}\nComplete.',
  );
  final search = await approved('search', 'needle.*');
  expect(search.hostData['matches'], [
    {'path': file, 'lineNumber': 2, 'snippet': 'needle external source'},
  ]);
  expect(search.hostData['retainedCount'], 1);
  expect(search.hostData['context'], 1);
  expect(search.hostData['contextIncomplete'], false);
  expect(search.hostData['contextLines'], [
    {'matchIndex': 0, 'lineNumber': 1, 'snippet': 'Header'},
    {'matchIndex': 0, 'lineNumber': 3, 'snippet': 'Footer'},
  ]);
  expect(
    search.modelContent,
    'Search results:\nScope: ${jsonEncode(scope)}\nLocal ignores: applied.\n'
    'File: ${jsonEncode(file)}\n1- "Header"\n2: "needle external source"\n'
    '3- "Footer"\nComplete.',
  );
  run.complete();
}

Future<MaterializedToolSet> _commandOutputSearchTools(
  ExtensionRegistry extensions,
  ModelToolHostContext context,
) async {
  final binding = extensions
      .discover(modelToolContributions)
      .singleWhere((binding) => binding.id == commandOutputSearchExtensionId);
  final registrations = await binding.value.materialize(context);
  binding.validate();
  final catalog = ToolCatalog();
  for (final registration in registrations) {
    catalog.register(registration);
  }
  final tools = catalog.materialize();
  expect(tools.tools.single.definition.id, searchCommandOutputToolId);
  return tools;
}

final class _NoEnvironmentContext implements ModelToolHostContext {
  _NoEnvironmentContext(this.sessionId);
  @override
  final SessionId sessionId;
  final requested = <Type>[];
  @override
  Future<T> requireHostService<T extends Object>() async {
    requested.add(T);
    throw StateError('Retained-output search must not request $T.');
  }
}

Future<void> _expectProcessesGone(List<int> pids) async {
  final deadline = DateTime.now().add(remoteToolBound);
  while (true) {
    final alive = <int>[];
    for (final pid in pids) {
      if (await Directory('/proc/$pid').exists()) alive.add(pid);
    }
    if (alive.isEmpty) return;
    if (DateTime.now().isAfter(deadline)) {
      fail('Owned processes were not terminated and reaped: $alive');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

final class _FilesystemProvider extends ModelToolHostProvider {
  _FilesystemProvider() : super(ProviderId('dev.adele.environment.host-test'));

  final text = <String, String>{'source.txt': 'old\n'};
  final revisions = <String, String>{'source.txt': 'R1'};
  final calls = <String>[];
  bool conflict = false;
  int nextRevision = 2;

  @override
  Future<EnvironmentTextFile> readFile(
    EnvironmentId environmentId,
    String relativePath,
  ) async {
    calls.add('read:$relativePath');
    return EnvironmentTextFile(
      relativePath: relativePath,
      text: text[relativePath]!,
      sizeBytes: utf8.encode(text[relativePath]!).length,
      revision: revisions[relativePath]!,
    );
  }

  @override
  Future<EnvironmentDirectoryListing> readDirectory(
    EnvironmentId environmentId,
    String relativePath,
  ) => throw StateError('Filesystem tools must not traverse.');

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    EnvironmentId environmentId,
    String relativePath,
    String content,
  ) async {
    calls.add('create:$relativePath');
    if (text.containsKey(relativePath)) {
      throw const EnvironmentFailure(
        code: environmentFileAlreadyExistsCode,
        message: 'Already exists.',
        details: {},
      );
    }
    text[relativePath] = content;
    final revision = revisions[relativePath] = 'R${nextRevision++}';
    return EnvironmentTextFileCreation(revision: revision);
  }

  void checkRevision(String path, String expected) {
    if (conflict || revisions[path] != expected) {
      throw const EnvironmentFailure(
        code: environmentRevisionConflictCode,
        message: 'Concurrent edit.',
        details: {},
      );
    }
  }

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    EnvironmentId environmentId,
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) async {
    calls.add('replace:$relativePath:$expectedRevision');
    checkRevision(relativePath, expectedRevision);
    text[relativePath] = replacementText;
    final revision = revisions[relativePath] = 'R${nextRevision++}';
    return EnvironmentTextFileReplacement(revision: revision);
  }

  @override
  Future<void> deleteExistingTextFile(
    EnvironmentId environmentId,
    String relativePath,
    String expectedRevision,
  ) async {
    calls.add('delete:$relativePath:$expectedRevision');
    checkRevision(relativePath, expectedRevision);
    text.remove(relativePath);
    revisions.remove(relativePath);
  }
}
