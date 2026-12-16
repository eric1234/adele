@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:adele_desktop/core/global_settings_service.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../test/support/conservative_tool_policy_chat.dart';
import '../../test/support/conservative_tool_policy_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PolicyArtifacts artifacts;
  late PolicyFixture fixture;
  setUpAll(() async {
    artifacts = await PolicyArtifacts.prepare(Directory.current.parent);
  });
  setUp(() async {
    fixture = await artifacts.createRuntime();
  });

  final workspaceRead = policyEffects([ToolEffect.fileRead]);
  final externalRead = EffectDescription(
    effects: workspaceRead.effects,
    targets: [
      EffectTarget(
        uri: workspaceRead.targets.single.uri,
        scope: FileSystemScope.external,
      ),
    ],
    summary: workspaceRead.summary,
  );
  final mutation = policyEffects([ToolEffect.fileMutation]);
  final mixed = policyEffects([ToolEffect.fileRead, ToolEffect.fileMutation]);
  for (final (effects, expected) in [
    (workspaceRead, ToolPolicyDecision.allow),
    (externalRead, ToolPolicyDecision.ask),
    (mutation, ToolPolicyDecision.ask),
    (
      policyEffects([ToolEffect.processExecution], EffectUncertainty.uncertain),
      ToolPolicyDecision.ask,
    ),
    (mixed, ToolPolicyDecision.deny),
  ]) {
    test(
      'default stock: normal Chat ${expected.name} for ${effects.effects}',
      () async {
        await fixture.start();
        await fixture.expectChatDecision(
          effects,
          expected,
          retireWhileWaiting: true,
        );
      },
    );
  }

  test(
    'default stock: rejecting an external read never starts execution',
    () async {
      await fixture.start();
      fixture.tool.effects = externalRead;
      final (controller, runId) = await fixture.runChat();
      expect(controller.stateForRun(runId), RunState.waiting);
      final approval = controller.pendingApproval!;
      expect(approval.targets.single.uri, externalRead.targets.single.uri);
      expect(approval.targets.single.scope, FileSystemScope.external);
      expect(fixture.tool.executions, 0);
      expect(fixture.channels.modelRequests, hasLength(1));

      expect(controller.resolveApproval(approval, approved: false), isTrue);
      expect(controller.resolveApproval(approval, approved: true), isFalse);
      await controller.activeRunFuture;
      expect(controller.failure, isNull);
      expect(controller.stateForRun(runId), RunState.completed);
      expect(controller.pendingApproval, isNull);
      final invocation = controller.activityForRun(runId)!.tools.single;
      expect(
        invocation.outcome!.disposition,
        ToolOutcomeDisposition.userRejected,
      );
      expect(
        invocation.outcome!.effectCertainty,
        EffectCertainty.knownNotOccurred,
      );
      expect(
        invocation.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.executionStarted)),
      );
      expect(fixture.tool.executions, 0);
    },
  );

  for (final stock in [StockPolicy.absent, StockPolicy.disabled]) {
    for (final effects in [externalRead, mutation, mixed]) {
      test('stock ${stock.name}: normal Chat executes ${effects.effects} '
          'without an approval interruption', () async {
        await fixture.start(stock: stock);
        expect(
          fixture.runtime.extensions.discover(toolAuthorizationPolicies),
          isEmpty,
        );
        await fixture.expectChatDecision(effects, ToolPolicyDecision.allow);
      });
    }
  }

  test(
    'Global Settings edits only change stock participation on restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'stock-settings-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final roots = PlatformStorageRoots(
        operatingSystem: Platform.operatingSystem,
        configurationRoot: '${directory.path}/config',
        localStateRoot: '${directory.path}/state',
        localDataRoot: '${directory.path}/data',
        cacheRoot: '${directory.path}/cache',
      );
      late GlobalSettingsService settings;
      late GlobalSettingsView view;
      Future<PreparedSettingsSnapshot> load(
        PreparedPluginCatalog catalog,
      ) async {
        settings = GlobalSettingsService(
          catalog: applicationSettingsCatalog(catalog),
          roots: roots,
        );
        addTearDown(settings.close);
        view = await settings.load();
        return PreparedSettingsSnapshot.fromResolution(
          catalog,
          view.catalog,
          values: view.values,
          failures: view.failures,
        );
      }

      Future<void> restart(StockPolicy expected) async {
        await fixture.runtime.close();
        await settings.close();
        fixture = await artifacts.createRuntime();
        await fixture.start(stock: expected, loadSettings: load);
      }

      await fixture.start(loadSettings: load);
      expect(
        view.values[policyEnabled]!.source,
        SettingValueSource.defaultValue,
      );
      view = await settings.save(view, policyEnabled, false);
      expect(view.values[policyEnabled]!.value, false);
      // The running generation was enabled, including for this *new* Run.
      await fixture.expectChatDecision(mutation, ToolPolicyDecision.ask);

      await restart(StockPolicy.disabled);
      expect(view.values[policyEnabled]!.source, SettingValueSource.global);
      expect(view.values[policyEnabled]!.value, false);
      view = await settings.reset(view, policyEnabled);
      expect(view.values[policyEnabled]!.value, true);
      // Reset restores the default on disk, not the running AOT registration.
      await fixture.expectChatDecision(mutation, ToolPolicyDecision.allow);

      await restart(StockPolicy.enabled);
      expect(
        view.values[policyEnabled]!.source,
        SettingValueSource.defaultValue,
      );
      await fixture.expectChatDecision(mutation, ToolPolicyDecision.ask);
    },
    skip:
        !Platform.isLinux, // The configuration store supports writes on Linux.
  );
}
