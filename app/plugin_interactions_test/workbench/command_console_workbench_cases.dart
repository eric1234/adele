import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart'
    show consoleVisibilityPreference;
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/terminal/environment_terminal_owner.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_desktop/ui/console/console_controller.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_desktop/ui/execution/run_execution_status.dart';
import 'package:adele_desktop/ui/inspection/inspection_host.dart';
import 'package:adele_desktop/ui/inspection/tool_activity_inspection_host.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:command_tools_contract/command_tools_contract.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_eval/widgets.dart' show $StatefulWidget$bridge;
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:xterm2/xterm.dart';

import '../../../tools/git_pty_artifact.dart';
import '../../../tools/stock_frontend_descriptors.dart';
import '../../test/support/git_worktree_fixture.dart';
import '../../test/support/normal_product_chat.dart';
import '../../test/support/prepared_normal_product.dart';
import '../../test/support/review_workspace_fixture.dart';
import '../../tool/terminal_frontend_compiler.dart';

const _terminalPluginId = 'dev.adele.plugin.terminal';

final class PreparedCommandConsoleProduct extends PreparedNormalProduct {
  PreparedCommandConsoleProduct(super.repositoryRoot);
  File get commandProcess => File('${directory.path}/command-process.aot');
  Future<({File frontend, File helper})>? _terminalArtifacts;

  @override
  Future<void> prepare() async {
    await super.prepare();
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: repositoryRoot,
      entrypoint: 'app/test/fixtures/command_output_process.dart',
      artifact: commandProcess,
      stage: 'normal-workbench-command-process',
    );
  }

  Future<({File frontend, File helper})> _prepareTerminal() async {
    // Keep optional artifacts outside the stock tree copied by every case.
    final frontend = File('${directory.path}/terminal.evc');
    await frontend.writeAsBytes(
      await compileTerminalFrontend(repositoryRoot: repositoryRoot),
    );
    final helper = File('${directory.path}/git-pty-helper');
    await prepareGitPtyHelper(repositoryRoot: repositoryRoot, output: helper);
    return (frontend: frontend, helper: helper);
  }

  Future<File> installTerminal(Directory root) async {
    final installed = await Directory(
      '${root.path}/$_terminalPluginId',
    ).create();
    await File(
      '${installed.path}/adele_plugin.installation.json',
    ).writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': _terminalPluginId,
          'version': '1.0.0',
          'displayName': 'Terminal',
        },
        'components': {
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations': stockFrontendDescriptors[_terminalPluginId]!,
            'extensions': stockFrontendExtensionDescriptors[_terminalPluginId]!,
          },
        },
      }),
    );
    final artifacts = await (_terminalArtifacts ??= _prepareTerminal());
    Future<File> privateCopy(File source, String path) async {
      final copy = await source.copy(path);
      expect(
        await FileSystemEntity.type(path, followLinks: false),
        FileSystemEntityType.file,
      );
      expect(await FileSystemEntity.identical(source.path, path), isFalse);
      expect(
        listEquals(await copy.readAsBytes(), await source.readAsBytes()),
        isTrue,
        reason: 'Installed bytes differ from ${source.path}: $path',
      );
      return copy;
    }

    await privateCopy(artifacts.frontend, '${installed.path}/frontend.evc');
    final helper = await privateCopy(
      artifacts.helper,
      '${root.path}/$gitPluginId/git-pty-helper',
    );
    final stat = await helper.stat();
    expect(stat.size, greaterThan(0));
    expect(stat.mode & 0x49, isNot(0));
    return helper;
  }
}

void registerCommandConsoleWorkbenchCases(
  PreparedCommandConsoleProduct prepared,
  ReviewWorkspaceFixture reviewFixture,
) {
  testWidgets(
    'normal application concurrently runs separate Sessions and retains hidden approvals and output',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await NormalProductFixture.create();
      final processServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final children = <_PresentationProcess>[];
      final processSubscription = processServer.listen((socket) {
        children.add(_PresentationProcess(socket));
      });
      Map<String, Object?> arguments(String label) => {
        'program': prepared.dartaotruntime,
        'arguments': [
          prepared.commandProcess.path,
          '${processServer.port}',
          'concurrent',
          label,
        ],
        'workingDirectory': '',
        'timeoutSeconds': 180,
      };
      const prompts = {
        'A':
            'Session A: run my two controlled commands with separate approvals.',
        'B': 'Session B: run my controlled command independently of Session A.',
      };
      const answers = {
        'A': 'Session A completed both commands in its own worktree.',
        'B': 'Session B completed its command in its separate worktree.',
      };
      final outbound = <String, List<Map<String, Object?>>>{'A': [], 'B': []};
      final endpointFailures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          final body = await readWorkbenchModelRequest(request);
          final input = (body['input']! as List<Object?>)
              .cast<Map<String, Object?>>();
          final users = input.where((item) => item['role'] == 'user').toList();
          expect(users, hasLength(1));
          // Route by this Session's own conversation and tool replay. Neither
          // interleaving nor a global request count selects the response.
          final prompt =
              ((users.single['content']! as List).single as Map)['text'];
          final label = prompts.entries
              .singleWhere((entry) => plainMarkdown(entry.value) == prompt)
              .key;
          final other = label == 'A' ? 'B' : 'A';
          expect(users.single, userInput(prompts[label]!));
          expect(
            body['instructions'],
            contains('CONCURRENT_${label}_INSTRUCTIONS'),
          );
          expect(
            body['instructions'],
            isNot(contains('CONCURRENT_${other}_INSTRUCTIONS')),
          );
          expect(jsonEncode(input), isNot(contains('CONCURRENT_${other}1_')));
          outbound[label]!.add(body);
          final results = input
              .where((item) => item['type'] == 'function_call_output')
              .map((item) => item['call_id'])
              .toSet();
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          final first = '${label}1';
          if (!results.contains(first)) {
            expect(results, isEmpty);
            writeResponseOutput(
              request.response,
              responseFunctionCall(first, 'run_command', arguments(first)),
            );
          } else {
            expect(
              toolOutput(body, first),
              contains('CONCURRENT_${first}_END'),
            );
            expect(toolOutput(body, first), contains('Exit code: 0'));
            if (label == 'A' && !results.contains('A2')) {
              expect(results, {'A1'});
              writeResponseOutput(
                request.response,
                responseFunctionCall('A2', 'run_command', arguments('A2')),
              );
            } else {
              expect(results, label == 'A' ? {'A1', 'A2'} : {'B1'});
              if (label == 'A') {
                expect(toolOutput(body, 'A2'), contains('CONCURRENT_A2_END'));
              }
              writeResponseOutput(
                request.response,
                assistantMessage('$label-final', answers[label]!),
              );
            }
          }
          writeResponseEvent(request.response, {
            'type': 'response.completed',
            'response': {
              'id': '$label-${results.length}',
              'model': workbenchModel,
            },
          });
        } on Object catch (error, stack) {
          endpointFailures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
        await processSubscription.cancel();
        await processServer.close();
      });
      await fixture.launch(
        tester,
        prepared,
        modelPreference: await fixture.prepareOpenAiModel(
          prepared.root,
          server,
        ),
      );
      expect(find.byType(MainContentHost), findsNothing);
      // Registered after launch so failed assertions unblock owned Run drainage
      // before application/backend teardown. Socket EOF also releases an as-yet
      // unobserved child whose PID has not reached the first handshake.
      addTearDown(() async {
        for (final child in children) {
          if (!child.exited && child.pid != null) {
            Process.killPid(child.pid!, ProcessSignal.sigterm);
          }
          child.socket.destroy();
          await child.lines.cancel();
        }
      });
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      for (final id in [chatPluginId, commandPluginId, gitPluginId]) {
        final backend = runtime.plugins.backends.singleWhere(
          (backend) => backend.installation.metadata.id.value == id,
        );
        expect(backend.state, InstalledBackendState.active);
        expect(
          backend.installation.backendArtifactUri,
          prepared.backend(id).uri,
        );
      }
      final chat = chatClient(
        runtime.plugins.backends
            .singleWhere(
              (backend) =>
                  backend.installation.metadata.id.value == chatPluginId,
            )
            .connection!,
      );
      final commandConnection = runtime.plugins.backends
          .singleWhere(
            (backend) =>
                backend.installation.metadata.id.value == commandPluginId,
          )
          .connection!;
      final command = CommandOutputServiceClient(
        commandConnection.channelFor(
          commandConnection.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      final inspection = find.byType(ToolActivityInspectionHost).first;
      final consoleHost = find.byType(WorkbenchConsole);

      Future<void> browse() async {
        await breadcrumb(tester, 'project-breadcrumb');
        await terminalUntil(
          tester,
          () => find.byType(MainContentHost).evaluate().isEmpty,
          'leave the active Session without draining execution',
        );
        expect(fixture.shell(tester).navigationError, isNull);
        expect(fixture.shell(tester).inspection, isNull);
        expect(find.byType(InspectionHost), findsNothing);
        expect(consoleHost, findsNothing);
      }

      Future<void> open(Task task, Session session) async {
        await terminalTap(tester, find.text(task.title));
        await terminalTap(tester, sessionRow(session.id));
        await terminalUntil(
          tester,
          () => composer().evaluate().isNotEmpty,
          'fresh Chat presentation for ${session.id.value}',
        );
        expect(currentSession(tester), same(session));
        expect(
          tester.widget<WorkbenchConsole>(consoleHost).controller.session,
          same(session),
        );
        expect(fixture.shell(tester).inspection, isNull);
      }

      Future<_PresentedCapture> inspect(
        Session session,
        RunId runId,
        int index,
      ) async {
        final compact = find.descendant(
          of: chatView(),
          matching: find.textContaining('Run Command:'),
        );
        await terminalUntil(
          tester,
          () => compact.evaluate().length > index,
          'reattached Chat command activity',
        );
        await terminalTap(
          tester,
          find
              .ancestor(
                of: compact.at(index),
                matching: find.byType(TextButton),
              )
              .first,
        );
        await terminalUntil(
          tester,
          () => inspection.evaluate().isNotEmpty,
          'stock Command Inspection',
        );
        final source = tester
            .widget<ToolActivityInspectionHost>(inspection)
            .source;
        expect(source.sessionId, session.id);
        expect(source.runId, runId);
        return _PresentedCapture(
          command,
          session.id.value,
          runId.value,
          source.snapshot.id.value,
        );
      }

      Future<void> expand() => terminalTap(
        tester,
        find.descendant(of: inspection, matching: find.text('Show more')),
      );

      await fixture.openTask(tester);
      final project = fixture.shell(tester).project!;
      final taskA = fixture.shell(tester).task!;
      final environmentA = fixture.shell(tester).environment!;
      final worktreeA = await Directory(
        gitWorktreeFixturePath(project, environmentA),
      ).resolveSymbolicLinks();
      await File(
        '$worktreeA/AGENTS.md',
      ).writeAsString('CONCURRENT_A_INSTRUCTIONS\n');
      await tap(tester, 'New Chat Session');
      await sendChat(tester, prompts['A']!);
      await terminalUntil(
        tester,
        () => fixture.status(tester).pendingApproval != null,
        'A first approval',
      );
      final sessionA = currentSession(tester);
      expect(sessionA, same(runtime.store.session(sessionA.id)));
      final runA = fixture.runIds.values.single;
      final statusA = fixture.status(tester);
      final approvalA1 = statusA.pendingApproval!;
      expect(jsonDecode(approvalA1.canonicalArgumentsJson), arguments('A1'));
      final captureA1 = await inspect(sessionA, runA, 0);
      expect((await captureA1.state()).state, 'absent');
      await terminalTap(tester, find.text('Allow once'));
      await terminalUntil(
        tester,
        () => children.length == 1,
        'A command started',
      );
      final childA1 = children.single;
      await childA1.stage('connected');
      expect(childA1.workingDirectory, worktreeA);
      childA1.release('produce');
      await childA1.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_A1_START');
      await expand();
      await _projectionText(tester, consoleHost, 'CONCURRENT_A1_START');
      final console = tester.widget<WorkbenchConsole>(consoleHost).controller;
      final tabA1 = console.selectedTab!;
      expect(console.eligibleTabs, [tabA1]);
      expect(console.session, same(sessionA));
      expect(currentSession(tester), same(sessionA));
      await browse();
      expect(console.session, isNull);
      expect(find.textContaining('1 running'), findsWidgets);
      expect(await childA1.isAlive(), isTrue);
      expect((await captureA1.state()).state, 'capturing');

      // A is still blocked in a real process, not an approval or fabricated
      // controller state, while B establishes a different Environment and runs.
      await fixture.createTask(tester, 'Concurrent Task B');
      final taskB = fixture.shell(tester).task!;
      final environmentB = fixture.shell(tester).environment!;
      final worktreeB = await Directory(
        gitWorktreeFixturePath(project, environmentB),
      ).resolveSymbolicLinks();
      expect(worktreeB, isNot(worktreeA));
      expect(environmentB.id, isNot(environmentA.id));
      await File(
        '$worktreeB/AGENTS.md',
      ).writeAsString('CONCURRENT_B_INSTRUCTIONS\n');
      await tap(tester, 'New Chat Session');
      await sendChat(tester, prompts['B']!);
      await terminalUntil(
        tester,
        () => fixture.status(tester).pendingApproval != null,
        'B independent approval',
      );
      final sessionB = currentSession(tester);
      expect(sessionB, same(runtime.store.session(sessionB.id)));
      expect(console.session, same(sessionB));
      expect(fixture.shell(tester).inspection, isNull);
      final runB = fixture.runIds.values.last;
      final statusB = fixture.status(tester);
      expect(sessionB.id, isNot(sessionA.id));
      expect(runB, isNot(runA));
      expect(runtime.lifecycle.databaseForSession(sessionA.id), isNotNull);
      expect(
        runtime.lifecycle.databaseForSession(sessionB.id),
        same(runtime.lifecycle.databaseForSession(sessionA.id)),
      );
      expect(console.eligibleTabs, isEmpty);
      expect(
        jsonDecode(statusB.pendingApproval!.canonicalArgumentsJson),
        arguments('B1'),
      );
      final captureB1 = await inspect(sessionB, runB, 0);
      await terminalTap(tester, find.text('Allow once'));
      await terminalUntil(
        tester,
        () => children.length == 2,
        'B command started while A lives',
      );
      final childB1 = children.last;
      await childB1.stage('connected');
      expect(childB1.workingDirectory, worktreeB);
      expect(childB1.pid, isNot(childA1.pid));
      childB1.release('produce');
      await childB1.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_B1_START');
      await expand();
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_START');
      final tabB1 = console.selectedTab!;
      expect(console.eligibleTabs, [tabB1]);
      childB1.release('progress');
      await childB1.stage('progress');
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_PROGRESS');
      expect(
        _terminalBuffer(_projectionEngine(tester, consoleHost)),
        isNot(contains('CONCURRENT_A')),
      );
      childA1.release('progress');
      await childA1.stage('progress');
      await terminalUntil(
        tester,
        () async => (await captureA1.tail()).contains('CONCURRENT_A1_PROGRESS'),
        'hidden A continues capture',
      );
      expect(currentSession(tester), same(sessionB));
      expect(console.session, same(sessionB));
      expect(
        tester.widget<ToolActivityInspectionHost>(inspection).source.sessionId,
        sessionB.id,
      );
      for (final (capture, child, environment) in [
        (captureA1, childA1, environmentA),
        (captureB1, childB1, environmentB),
      ]) {
        final state = await capture.state();
        expect(state.state, 'capturing');
        expect(state.environmentId, environment.id.value);
        expect(state.totalCodeUnits, greaterThan(0));
        expect(await child.isAlive(), isTrue);
        expect(runtime.store.runRecord(RunId(capture.runId)), isNull);
      }
      expect(outbound['A'], hasLength(1));
      expect(outbound['B'], hasLength(1));
      expect(fixture.runIds.values, [runA, runB]);
      await expectLater(
        command.getState(sessionB.id.value, runA.value, captureA1.invocationId),
        throwsA(
          isA<CommandOutputFailure>().having(
            (error) => error.code,
            'code',
            'association_mismatch',
          ),
        ),
      );

      await browse();
      expect(find.textContaining('1 running'), findsNWidgets(2));
      await open(taskA, sessionA);
      await _projectionText(tester, consoleHost, 'CONCURRENT_A1_PROGRESS');
      expect(console.selectedTab, same(tabA1));
      expect(console.eligibleTabs, [tabA1]);
      final reattachedA1 = await inspect(sessionA, runA, 0);
      expect(reattachedA1.invocationId, captureA1.invocationId);
      await _projectionText(tester, inspection, 'CONCURRENT_A1_PROGRESS');
      expect(fixture.status(tester).isAdvancing, isTrue);
      expect(children, hasLength(2));
      expect(await childA1.isAlive(), isTrue);
      expect(await childB1.isAlive(), isTrue);
      expect(
        _terminalBuffer(_projectionEngine(tester, consoleHost)),
        isNot(contains('CONCURRENT_B')),
      );
      await browse();
      await open(taskB, sessionB);
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_PROGRESS');
      expect(console.selectedTab, same(tabB1));

      childA1.release('exit');
      await terminalUntil(
        tester,
        () async =>
            (await captureA1.state()).state == 'complete' &&
            outbound['A']!.length == 2,
        'hidden A finishes its first command and proposes another',
      );
      childA1.exited = true;
      expect(fixture.status(tester).pendingApproval, isNot(same(approvalA1)));
      expect(fixture.status(tester).isAdvancing, isTrue);
      expect(
        children,
        hasLength(2),
        reason: 'The second A command has not been approved.',
      );
      // B makes independent model/tool/output progress and completes while A is
      // hidden waiting for its next approval. Its composer remains usable.
      childB1.release('exit');
      await terminalUntil(
        tester,
        () => chatMessageText(answers['B']!).evaluate().isNotEmpty,
        'B finishes while A awaits approval',
      );
      childB1.exited = true;
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_END');
      expect(composerState(tester).editable, isTrue);
      const draftB = 'B remains usable while A needs attention.';
      await enterComposer(tester, draftB);
      await browse();
      expect(find.textContaining('1 waiting'), findsOneWidget);
      await terminalTap(tester, find.text(taskA.title));
      expect(
        find.descendant(
          of: sessionRow(sessionA.id),
          matching: find.textContaining('Waiting for approval'),
        ),
        findsOneWidget,
      );
      await terminalTap(tester, sessionRow(sessionA.id));
      await terminalUntil(
        tester,
        () =>
            find.byType(RunExecutionStatus).evaluate().isNotEmpty &&
            fixture.status(tester).pendingApproval != null,
        'reattached exact second A approval',
      );
      final approvalA2 = fixture.status(tester).pendingApproval!;
      expect(approvalA2, isNot(same(approvalA1)));
      expect(jsonDecode(approvalA2.canonicalArgumentsJson), arguments('A2'));
      expect(runtime.store.runRecord(runA), isNull);
      expect(
        (await chat.snapshot(
          sessionA.id.value,
        )).entries.map((entry) => (entry.role, entry.content, entry.runId)),
        [('user', plainMarkdown(prompts['A']!), runA.value)],
      );
      // Old A and foreign B view callbacks have no current presentation authority.
      statusA.onDecision(approvalA1, true);
      statusA.onDecision(approvalA2, true);
      statusB.onDecision(approvalA2, true);
      await tester.pump();
      expect(fixture.status(tester).pendingApproval, same(approvalA2));
      expect(fixture.status(tester).isAdvancing, isFalse);
      expect(children, hasLength(2));
      final captureA2 = await inspect(sessionA, runA, 1);
      expect(captureA2.invocationId, isNot(captureA1.invocationId));
      expect((await captureA2.state()).state, 'absent');
      await terminalTap(tester, find.text('Allow once'));
      await terminalUntil(
        tester,
        () => children.length == 3,
        'only the exact second A command admitted',
      );
      final childA2 = children.last;
      await childA2.stage('connected');
      expect(childA2.workingDirectory, worktreeA);
      childA2.release('produce');
      await childA2.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_A2_START');
      await expand();
      await _projectionText(tester, consoleHost, 'CONCURRENT_A2_START');
      expect(console.eligibleTabs, hasLength(2));
      final tabA2 = console.selectedTab!;
      childA2.release('progress');
      await childA2.stage('progress');
      await browse();
      await open(taskB, sessionB);
      await _projectionText(tester, consoleHost, 'CONCURRENT_B1_END');
      expect(console.selectedTab, same(tabB1));
      expect(console.eligibleTabs, [tabB1]);
      expect(composerMarkdown(tester), draftB);
      expect(
        composerState(
          tester,
        ).document.root.children.single.delta!.toPlainText(),
        draftB,
      );
      childA2.release('exit');
      await terminalUntil(
        tester,
        () async =>
            (await chat.snapshot(sessionA.id.value)).entries.last.content ==
            answers['A'],
        'hidden A persists canonical final answer',
      );
      childA2.exited = true;
      expect(currentSession(tester), same(sessionB));
      expect(console.session, same(sessionB));
      expect(fixture.shell(tester).inspection, isNull);
      expect(find.byType(InspectionHost), findsNothing);
      expect(chatMessageText(answers['A']!), findsNothing);
      expect(chatMessageText(answers['B']!), findsOneWidget);
      rethrowEndpointFailure(endpointFailures);
      expect(outbound['A'], hasLength(3));
      expect(outbound['B'], hasLength(2));
      expect(fixture.runIds.values, [runA, runB]);
      expect(children, hasLength(3));

      for (final (session, runId, label, toolCount) in [
        (sessionA, runA, 'A', 2),
        (sessionB, runB, 'B', 1),
      ]) {
        final canonical = await chat.snapshot(session.id.value);
        expect(
          canonical.entries.map(
            (entry) => (entry.role, entry.content, entry.runId),
          ),
          [
            ('user', plainMarkdown(prompts[label]!), runId.value),
            ('assistant', answers[label], null),
          ],
        );
        final activity = runtime.lifecycle.runActivity(runId)!;
        expect(activity.sessionId, session.id);
        expect(activity.state, RunState.completed);
        expect(activity.tools, hasLength(toolCount));
        expect(activity.models, hasLength(toolCount + 1));
        expect(
          activity.tools.map((tool) => tool.providerCallId),
          label == 'A' ? ['A1', 'A2'] : ['B1'],
        );
        for (final tool in activity.tools) {
          expect(
            tool.changes.where(
              (change) => change.kind == ToolActivityKind.approvalRequested,
            ),
            hasLength(1),
          );
          expect(
            tool.changes
                .where(
                  (change) => change.kind == ToolActivityKind.approvalResolved,
                )
                .map((change) => change.approved),
            [true],
          );
          expect(
            tool.changes.where(
              (change) => change.kind == ToolActivityKind.executionStarted,
            ),
            hasLength(1),
          );
          expect(tool.outcome!.hostData['exitCode'], 0);
        }
        expect(runtime.store.runsForSession(session.id).single.id, runId);
      }
      for (final (capture, label, worktree, otherWorktree) in [
        (captureA1, 'A1', worktreeA, worktreeB),
        (captureA2, 'A2', worktreeA, worktreeB),
        (captureB1, 'B1', worktreeB, worktreeA),
      ]) {
        final state = await capture.state();
        expect(
          (state.state, state.exitCode, state.failure),
          ('complete', 0, null),
        );
        final output = await capture.tail();
        for (final stage in ['START', 'PROGRESS', 'STDERR', 'END']) {
          expect(output, contains('CONCURRENT_${label}_$stage'));
        }
        for (final other in ['A1', 'A2', 'B1']) {
          if (other != label) {
            expect(output, isNot(contains('CONCURRENT_${other}_')));
          }
        }
        expect(await File('$worktree/concurrent-$label.txt').exists(), isTrue);
        expect(
          await File('$otherWorktree/concurrent-$label.txt').exists(),
          isFalse,
        );
        expect(
          await File('${fixture.source.path}/concurrent-$label.txt').exists(),
          isFalse,
        );
      }
      expect(
        await File('${fixture.source.path}/AGENTS.md').readAsString(),
        agentsText,
      );
      expect(await git(fixture.source, ['diff', '--binary', 'HEAD']), '');
      await browse();
      expect(find.textContaining('1 waiting'), findsNothing);
      await open(taskA, sessionA);
      await terminalUntil(
        tester,
        () => chatMessageText(answers['A']!).evaluate().isNotEmpty,
        'reopened hidden completion',
      );
      expect(chatMessageText(answers['B']!), findsNothing);
      await _projectionText(tester, consoleHost, 'CONCURRENT_A2_END');
      expect(console.selectedTab, same(tabA2));
      final historicalA1 = await inspect(sessionA, runA, 0);
      expect(historicalA1.invocationId, captureA1.invocationId);
      await _projectionText(tester, inspection, 'CONCURRENT_A1_END');
      await expand();
      expect(console.selectedTab, same(tabA1));
      expect(console.eligibleTabs, hasLength(2));
      await _projectionText(tester, consoleHost, 'CONCURRENT_A1_END');
      expect(fixture.status(tester).pendingApproval, isNull);
      expect(fixture.status(tester).failureMessage, isNull);
      expect(composerState(tester).editable, isTrue);
      expect(fixture.runIds.values, [runA, runB]);
      await _terminalReaped(
        tester,
        children.map((child) => child.pid!).toList(),
      );
      expect(tester.takeException(), isNull);
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      expect(console.isClosed, isTrue);
      expect(console.session, same(sessionA));
      expect(commandConnection.isClosed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'S2b normal Chat approves raw shell execution, searches capture, preserves direct argv and denies shell',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await NormalProductFixture.create();
      final interpreter = await File('/bin/sh').resolveSymbolicLinks();
      final processServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final children = <_PresentationProcess>[];
      final processSubscription = processServer.listen((socket) {
        children.add(_PresentationProcess(socket));
      });
      final childCommand =
          '${_shellQuote(prepared.dartaotruntime)} '
          '${_shellQuote(prepared.commandProcess.path)} '
          '${processServer.port} concurrent';
      const quotedOutput = r'S2B quoted $HOME ; | > && "text"';
      const pipedOutput = 'S2B PIPED VALUE';
      final shellCommand =
          '  : > "shell started.txt"\n'
          '$childCommand S2B &&\n'
          r'''printf '%s\n' 'S2B quoted $HOME ; | > && "text"' > 'shell result.txt' &&
printf '%s\n' 's2b piped value' | tr '[:lower:]' '[:upper:]' >> 'shell result.txt' &&
cat 'shell result.txt'
printf '%s\n' 'S2B_SHELL_STDERR' >&2
printf '%s\n' 'S2B_SHELL_DONE'
'''
          '  \n';
      final shellProposal = <String, Object?>{
        'shellCommand': shellCommand,
        'workingDirectory': 'lib//./',
        'previewTailLines': 0,
      };
      final shellArguments = <String, Object?>{
        ...shellProposal,
        'workingDirectory': 'lib',
        'timeoutSeconds': 120,
      };
      const directText = r'S2B_DIRECT $HOME ; | > && "literal"';
      const directProposal = <String, Object?>{
        'program': '/usr/bin/printf',
        'arguments': ['%s\n', directText],
        'workingDirectory': '.',
        'timeoutSeconds': 5,
      };
      final directArguments = <String, Object?>{
        ...directProposal,
        'workingDirectory': '',
      };
      final deniedArguments = <String, Object?>{
        'shellCommand': ': > "denied shell.txt"\n$childCommand DENIED\n',
        'workingDirectory': 'lib',
        'timeoutSeconds': 5,
      };
      const answer =
          'Shell and direct commands completed; the last shell was denied.';
      final outbound = <Map<String, Object?>>[];
      final endpointFailures = <(Object, StackTrace)>[];
      late Map<String, Object?> captureReference;
      Map<String, Object?> commandReference(String output) {
        const prefix =
            'Termination: exited\nExit code: 0\nCapture: complete\n'
            'Retained command output: ';
        expect(output, startsWith(prefix));
        return jsonDecode(output.substring(prefix.length).split('\n').first)
            as Map<String, Object?>;
      }

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          final body = await readWorkbenchModelRequest(request);
          outbound.add(body);
          final tools = (body['tools']! as List<Object?>)
              .cast<Map<String, Object?>>();
          final command = tools.singleWhere(
            (tool) => tool['name'] == 'run_command',
          );
          expect(command['description'], contains(interpreter));
          expect(command['description'], contains('posix'));
          expect(command['strict'], isFalse);
          final schema = command['parameters']! as Map<String, Object?>;
          expect(schema['type'], 'object');
          expect(schema['additionalProperties'], isFalse);
          expect(schema.containsKey('oneOf'), isFalse);
          expect(schema.containsKey('anyOf'), isFalse);
          expect(schema['required'] ?? const [], isNot(contains('program')));
          final properties = schema['properties']! as Map<String, Object?>;
          expect(
            properties.keys,
            unorderedEquals([
              'program',
              'arguments',
              'shellCommand',
              'workingDirectory',
              'timeoutSeconds',
              'previewHeadLines',
              'previewTailLines',
            ]),
          );
          for (final field in ['previewHeadLines', 'previewTailLines']) {
            final preview = properties[field]! as Map;
            expect(preview['type'], 'integer');
            expect(preview['minimum'], 0);
          }
          final shellSchema =
              properties['shellCommand']! as Map<String, Object?>;
          expect(shellSchema['type'], 'string');
          expect(shellSchema['maxLength'], 16384);
          expect((properties['program']! as Map)['type'], 'string');
          expect((properties['arguments']! as Map)['type'], 'array');
          expect(
            tools.where((tool) => tool['name'] == 'search_command_output'),
            hasLength(1),
          );
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          switch (outbound.length) {
            case 1:
              writeResponseOutput(
                request.response,
                responseFunctionCall('shell', 'run_command', shellProposal),
              );
            case 2:
              final output = toolOutput(body, 'shell');
              captureReference = commandReference(output);
              expect(const LineSplitter().convert(output).skip(4), [
                'Preview: stdout omitted, stderr omitted',
              ]);
              expect(output, isNot(contains('CONCURRENT_S2B_PROGRESS')));
              expect(output, isNot(contains(pipedOutput)));
              // Only the pipeline produces the uppercase line.
              writeResponseOutput(
                request.response,
                responseFunctionCall('search-shell', 'search_command_output', {
                  ...captureReference,
                  'pattern': '^S2B PIPED',
                  'before': 1,
                  'after': 0,
                }),
              );
            case 3:
              final search =
                  jsonDecode(toolOutput(body, 'search-shell')) as Map;
              expect(search['runId'], captureReference['runId']);
              expect(
                search['toolInvocationId'],
                captureReference['toolInvocationId'],
              );
              expect(search['captureState'], 'complete');
              expect(search['matchCount'], 1);
              expect(search['exhaustive'], isTrue);
              expect(search['reachedEnd'], isTrue);
              final fields = (search['lineFields'] as List).cast<String>();
              final lines = (search['lines'] as List).cast<List<Object?>>().map(
                (row) => Map<String, Object?>.fromIterables(fields, row),
              );
              expect(
                lines.map(
                  (line) => (line['stream'], line['text'], line['kind']),
                ),
                [
                  ('stdout', quotedOutput, 'context'),
                  ('stdout', pipedOutput, 'hit'),
                ],
              );
              writeResponseOutput(
                request.response,
                responseFunctionCall('direct', 'run_command', directProposal),
              );
            case 4:
              final output = toolOutput(body, 'direct');
              expect(output, isNot(contains('/usr/bin/printf')));
              expect(output, isNot(contains('Arguments:')));
              expect(output, contains(directText));
              writeResponseOutput(
                request.response,
                responseFunctionCall(
                  'denied-shell',
                  'run_command',
                  deniedArguments,
                ),
              );
            case 5:
              final rejected = toolOutput(body, 'denied-shell');
              expect(rejected, contains('rejected'));
              expect(rejected, isNot(contains('Exit code:')));
              expect(rejected, isNot(contains('Retained command output:')));
              writeResponseOutput(
                request.response,
                assistantMessage('s2b-final', answer),
              );
            default:
              fail('Unexpected shell model invocation ${outbound.length}.');
          }
          writeResponseEvent(request.response, {
            'type': 'response.completed',
            'response': {
              'id': 's2b-${outbound.length}',
              'model': workbenchModel,
            },
          });
        } on Object catch (error, stack) {
          endpointFailures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
        await processSubscription.cancel();
        await processServer.close();
      });
      await fixture.launch(
        tester,
        prepared,
        dartaotruntimeExecutable: await fixture.isolatedRuntime(prepared),
        modelPreference: await fixture.prepareOpenAiModel(
          prepared.root,
          server,
        ),
      );
      addTearDown(() async {
        for (final child in children) {
          if (!child.exited && child.pid != null) {
            Process.killPid(child.pid!, ProcessSignal.sigterm);
          }
          child.socket.destroy();
          await child.lines.cancel();
        }
      });
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      final commandBackend = runtime.plugins.backends.singleWhere(
        (backend) => backend.installation.metadata.id.value == commandPluginId,
      );
      expect(commandBackend.state, InstalledBackendState.active);
      final command = CommandOutputServiceClient(
        commandBackend.connection!.channelFor(
          commandBackend.connection!.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      await fixture.openTask(tester);
      final environment = fixture.shell(tester).environment!;
      final worktree = Directory(
        gitWorktreeFixturePath(fixture.shell(tester).project!, environment),
      );
      expect(worktree.path, isNot(fixture.source.path));
      expect(
        runtime.lifecycle.environmentRuntime
            .currentMaterialization(environment.id)!
            .provider,
        isA<GeneratedEnvironmentProvider>(),
      );
      final sourceBefore = await sourceSnapshot(
        fixture.source,
        taskWorktree: worktree,
      );
      await tap(tester, 'New Chat Session');
      await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
      final session = currentSession(tester);
      expect(
        runtime.store.requireSessionAuthority(session.id).environmentId,
        environment.id,
      );
      await sendChat(
        tester,
        'Run the shell, search its output, run direct argv, and deny the last shell.',
      );
      await terminalUntil(
        tester,
        () => fixture.status(tester).pendingApproval != null,
        'ordinary shell approval',
      );
      rethrowEndpointFailure(endpointFailures);
      final shellApproval = fixture.status(tester).pendingApproval!;
      expect(shellApproval.toolId, '$commandPluginId.run-command');
      expect(shellApproval.toolAlias, 'run_command');
      expect(jsonDecode(shellApproval.canonicalArgumentsJson), shellArguments);
      expect(shellApproval.effects, {ToolEffect.processExecution});
      expect(shellApproval.uncertainty, EffectUncertainty.uncertain);
      expect(
        shellApproval.targets.single.uri.toString(),
        'adele-environment:/${environment.id.value}/',
      );
      expect(shellApproval.targets.single.scope, isNull);
      expect(shellApproval.summary, contains(interpreter));
      expect(shellApproval.summary, contains('posix'));
      expect(shellApproval.summary, contains(r'\n'));
      expect(shellApproval.summary, isNot(contains('\n')));
      expect(shellApproval.hasUnsafeAuthorityText, isFalse);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Allow once'),
            )
            .onPressed,
        isNotNull,
      );
      final approvalView = find.byType(RunExecutionStatus);
      await terminalTap(
        tester,
        find.descendant(of: approvalView, matching: find.text('Details')),
      );
      expect(
        find.descendant(
          of: approvalView,
          matching: find.textContaining(
            'Target: adele-environment:/${environment.id.value}/',
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: approvalView,
          matching: find.text(shellApproval.canonicalArgumentsJson),
        ),
        findsOneWidget,
      );
      await terminalTap(
        tester,
        find.descendant(of: approvalView, matching: find.text('Details')),
      );
      final compact = find
          .ancestor(
            of: find
                .descendant(
                  of: chatView(),
                  matching: find.textContaining('Run Command (shell):'),
                )
                .last,
            matching: find.byType(TextButton),
          )
          .first;
      await terminalTap(tester, compact);
      final inspection = find.byType(ToolActivityInspectionHost);
      await terminalUntil(
        tester,
        () => inspection.evaluate().isNotEmpty,
        'stock shell Inspection',
      );
      final activitySource = tester
          .widget<ToolActivityInspectionHost>(inspection)
          .source;
      final runId = fixture.runIds.values.single;
      final capture = _PresentedCapture(
        command,
        session.id.value,
        runId.value,
        activitySource.snapshot.id.value,
      );
      expect(activitySource.snapshot.canonicalArguments, shellArguments);
      expect(
        activitySource.snapshot.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.executionStarted)),
      );
      expect((await capture.state()).state, 'absent');
      await terminalUntil(
        tester,
        () => find
            .text('No output capture has been admitted.')
            .evaluate()
            .isNotEmpty,
        'stock shell reader observes absent capture',
      );
      expect(children, isEmpty);
      expect(
        await File('${worktree.path}/lib/shell started.txt').exists(),
        isFalse,
      );
      expect(
        await File('${worktree.path}/lib/shell result.txt').exists(),
        isFalse,
      );
      expect(outbound, hasLength(1));

      await terminalTap(tester, find.text('Allow once'));
      await terminalUntil(
        tester,
        () => children.length == 1,
        'approved shell process',
      );
      final child = children.single;
      await child.stage('connected');
      expect(
        child.workingDirectory,
        await Directory('${worktree.path}/lib').resolveSymbolicLinks(),
      );
      expect(
        await File('${worktree.path}/lib/shell started.txt').exists(),
        isTrue,
      );
      expect((await capture.state()).state, 'capturing');
      child.release('produce');
      await child.stage('started');
      await _projectionText(tester, inspection, 'CONCURRENT_S2B_START');
      child.release('progress');
      await child.stage('progress');
      await _projectionText(tester, inspection, 'CONCURRENT_S2B_PROGRESS');
      _expectOutputPainted(tester, inspection, 'CONCURRENT_S2B_PROGRESS');
      expect((await capture.state()).state, 'capturing');
      expect(outbound, hasLength(1));
      expect(await child.isAlive(), isTrue);
      child.release('exit');
      await terminalUntil(
        tester,
        () =>
            fixture.status(tester).pendingApproval != null &&
            !identical(fixture.status(tester).pendingApproval, shellApproval),
        'direct argv approval after retained shell search',
      );
      rethrowEndpointFailure(endpointFailures);
      expect(outbound, hasLength(3));
      expect(children, [child], reason: 'Search must not rerun the shell.');
      expect(await child.isAlive(), isFalse);
      child.exited = true;
      expect(captureReference, {
        'runId': runId.value,
        'toolInvocationId': capture.invocationId,
      });
      expect(
        await File('${worktree.path}/lib/shell result.txt').readAsString(),
        '$quotedOutput\n$pipedOutput\n',
      );
      final shellCapture = await capture.state();
      expect(shellCapture.state, 'complete');
      expect(shellCapture.termination, 'exited');
      expect(shellCapture.exitCode, 0);
      expect(shellCapture.program, interpreter);
      expect(shellCapture.workingDirectory, 'lib');
      expect(shellCapture.environmentId, environment.id.value);
      expect(shellCapture.timeoutSeconds, 120);
      final metadata = jsonDecode(shellCapture.argumentsJson!) as Map;
      expect(metadata['executionForm'], 'shell');
      expect(metadata['shellCommand'], shellCommand);
      final profile = metadata['shellProfile'] as Map;
      expect(profile['interpreter'], interpreter);
      expect(profile['dialect'], 'posix');
      expect(profile['profileId'], startsWith('git-shell-v1:'));
      expect(
        await capture.tail(),
        allOf(contains(quotedOutput), contains(pipedOutput)),
      );
      await _projectionText(tester, inspection, 'S2B_SHELL_DONE');
      await terminalTap(tester, find.byTooltip('Dismiss Inspection').first);

      final directApproval = fixture.status(tester).pendingApproval!;
      expect(
        jsonDecode(directApproval.canonicalArgumentsJson),
        directArguments,
      );
      expect(directApproval.effects, {ToolEffect.processExecution});
      expect(directApproval.targets.single.scope, isNull);
      await terminalTap(tester, find.text('Allow once'));
      await terminalUntil(
        tester,
        () =>
            fixture.status(tester).pendingApproval != null &&
            !identical(fixture.status(tester).pendingApproval, directApproval),
        'denied shell approval',
      );
      rethrowEndpointFailure(endpointFailures);
      expect(
        jsonDecode(
          fixture.status(tester).pendingApproval!.canonicalArgumentsJson,
        ),
        deniedArguments,
      );
      expect(outbound, hasLength(4));
      expect(children, hasLength(1));
      expect(
        await File('${worktree.path}/lib/denied shell.txt').exists(),
        isFalse,
      );
      await terminalTap(tester, find.text('Deny'));
      await terminalUntil(
        tester,
        () => chatMessageText(answer).evaluate().isNotEmpty,
        'shell Run settlement',
      );
      rethrowEndpointFailure(endpointFailures);
      expect(outbound, hasLength(5));
      expect(fixture.status(tester).failureMessage, isNull);
      expect(fixture.status(tester).pendingApproval, isNull);
      expect(children, hasLength(1));
      expect(
        await File('${worktree.path}/lib/denied shell.txt').exists(),
        isFalse,
      );
      expect(
        await sourceSnapshot(fixture.source, taskWorktree: worktree),
        sourceBefore,
      );

      final activity = runtime.lifecycle.runActivity(runId)!;
      expect(activity.state, RunState.completed);
      expect(activity.tools.map((tool) => tool.providerCallId), [
        'shell',
        'search-shell',
        'direct',
        'denied-shell',
      ]);
      final shell = activity.tools[0];
      expect(shell.id.value, capture.invocationId);
      expect(shell.canonicalArguments, shellArguments);
      expect(shell.outcome!.effectCertainty, EffectCertainty.knownOccurred);
      expect(shell.outcome!.hostData['executionForm'], 'shell');
      expect(shell.outcome!.hostData['shellCommand'], shellCommand);
      expect(shell.outcome!.hostData['shellProfile'], profile);
      expect(shell.outcome!.hostData.containsKey('program'), isFalse);
      expect(shell.outcome!.hostData.containsKey('arguments'), isFalse);
      expect(shell.outcome!.hostData['captureState'], 'complete');
      expect(shell.outcome!.hostData['stdout'], contains(quotedOutput));
      expect(shell.outcome!.hostData['stderr'], contains('S2B_SHELL_STDERR'));
      final search = activity.tools[1];
      expect(search.canonicalArguments['runId'], runId.value);
      expect(search.canonicalArguments['toolInvocationId'], shell.id.value);
      expect(search.effects!.effects, {ToolEffect.resourceInspection});
      expect(search.effects!.uncertainty, EffectUncertainty.none);
      expect(
        search.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.approvalRequested)),
      );
      final direct = activity.tools[2];
      expect(commandReference(toolOutput(outbound[3], 'direct')), {
        'runId': runId.value,
        'toolInvocationId': direct.id.value,
      });
      expect(direct.canonicalArguments, directArguments);
      expect(direct.outcome!.hostData['stdout'], '$directText\n');
      expect(direct.outcome!.hostData['exitCode'], 0);
      for (final approved in [shell, direct]) {
        final decision = approved.changes.singleWhere(
          (change) => change.kind == ToolActivityKind.approvalResolved,
        );
        final execution = approved.changes.singleWhere(
          (change) => change.kind == ToolActivityKind.executionStarted,
        );
        expect(decision.approved, isTrue);
        expect(execution.sequence, greaterThan(decision.sequence));
      }
      final directCapture = await command.getState(
        session.id.value,
        runId.value,
        direct.id.value,
      );
      expect(directCapture.state, 'complete');
      expect(directCapture.program, '/usr/bin/printf');
      expect(
        jsonDecode(directCapture.argumentsJson!),
        directArguments['arguments'],
      );
      final denied = activity.tools[3];
      for (final (tool, proposal) in [
        (shell, shellProposal),
        (direct, directProposal),
        (denied, deniedArguments),
      ]) {
        expect(
          outbound.last['input'],
          contains(
            equals(
              responseFunctionCall(
                tool.providerCallId,
                'run_command',
                proposal,
              ),
            ),
          ),
        );
        expect(
          toolOutput(outbound.last, tool.providerCallId),
          tool.outcome!.modelContent,
        );
      }
      expect(denied.canonicalArguments, deniedArguments);
      expect(denied.outcome!.disposition, ToolOutcomeDisposition.userRejected);
      expect(denied.outcome!.effectCertainty, EffectCertainty.knownNotOccurred);
      expect(
        denied.changes
            .singleWhere(
              (change) => change.kind == ToolActivityKind.approvalResolved,
            )
            .approved,
        isFalse,
      );
      expect(
        denied.changes.map((change) => change.kind),
        isNot(contains(ToolActivityKind.executionStarted)),
      );
      expect(
        (await command.getState(
          session.id.value,
          runId.value,
          denied.id.value,
        )).state,
        'absent',
      );
      expect((await capture.state()).version, shellCapture.version);
      expect(fixture.runIds.values, hasLength(1));
      expect(tester.takeException(), isNull);
      // Native/backend shutdown needs real async work, not fake-async teardown.
      expect(
        await tester.binding.handleRequestAppExit().timeout(
          const Duration(seconds: 30),
        ),
        AppExitResponse.exit,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'T3b normal Chat keeps stock output tabs warm and restores cold Session history',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await NormalProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      final helper = await prepared.installTerminal(root);
      final processServer = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final children = <_PresentationProcess>[];
      final processSubscription = processServer.listen((socket) {
        children.add(_PresentationProcess(socket));
      });
      final arguments = <String, Object?>{
        'program': prepared.dartaotruntime,
        'arguments': [
          prepared.commandProcess.path,
          '${processServer.port}',
          'presentation',
        ],
        'workingDirectory': '',
        'timeoutSeconds': 180,
      };
      final outbound = <Map<String, Object?>>[];
      final endpointFailures = <(Object, StackTrace)>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        try {
          final body = await readWorkbenchModelRequest(request);
          outbound.add(body);
          request.response.headers.contentType = ContentType(
            'text',
            'event-stream',
            charset: 'utf-8',
          );
          if (outbound.length <= 2) {
            if (outbound.length == 2) {
              expect(
                toolOutput(body, 'presentation-1'),
                contains('Exit code: 23'),
              );
            }
            writeResponseOutput(
              request.response,
              responseFunctionCall(
                'presentation-${outbound.length}',
                'run_command',
                arguments,
              ),
            );
          } else {
            expect(outbound, hasLength(3));
            expect(
              toolOutput(body, 'presentation-2'),
              contains('Exit code: 23'),
            );
            writeResponseOutput(
              request.response,
              assistantMessage(
                'presentation-final',
                'Both commands exited with code 23.',
              ),
            );
          }
          writeResponseEvent(request.response, {
            'type': 'response.completed',
            'response': {
              'id': 't3b-${outbound.length}',
              'model': workbenchModel,
            },
          });
        } on Object catch (error, stack) {
          endpointFailures.add((error, stack));
        } finally {
          await request.response.close();
        }
      });
      addTearDown(() async {
        await server.close(force: true);
        await subscription.cancel();
        await processSubscription.cancel();
        await processServer.close();
      });
      await fixture.launch(
        tester,
        prepared,
        root: root,
        dartaotruntimeExecutable: await fixture.isolatedRuntime(prepared),
        modelPreference: await fixture.prepareOpenAiModel(root, server),
        startupArguments: {
          gitPluginId: ['--pty-helper=${helper.path}'],
        },
      );
      // Kill only fixture children on failed assertions, before application exit
      // drains an accepted Run. Observation must never be its cancellation route.
      addTearDown(() async {
        for (final child in children) {
          if (!child.exited && child.pid != null) {
            Process.killPid(child.pid!, ProcessSignal.sigterm);
          }
          child.socket.destroy();
          await child.lines.cancel();
        }
      });
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      final commandBackend = runtime.plugins.backends.singleWhere(
        (backend) => backend.installation.metadata.id.value == commandPluginId,
      );
      expect(commandBackend.state, InstalledBackendState.active);
      final command = CommandOutputServiceClient(
        commandBackend.connection!.channelFor(
          commandBackend.connection!.defaultConfigurationContext,
          commandOutputServiceId,
        ),
      );
      await fixture.openTask(tester);
      final project = fixture.shell(tester).project!;
      final task = fixture.shell(tester).task!;
      final environment = fixture.shell(tester).environment!;
      final worktree = gitWorktreeFixturePath(project, environment);
      expect(
        runtime.lifecycle.environmentRuntime
            .currentMaterialization(environment.id)!
            .provider,
        isA<GeneratedEnvironmentProvider>(),
      );
      await tap(tester, 'New Chat Session');
      await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
      final session = currentSession(tester);
      final console = tester
          .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
          .controller;
      expect(console.eligibleTabs, isEmpty);
      expect(console.visible, isFalse);
      await sendChat(
        tester,
        'Run the same controlled command twice and report both exit codes.',
      );
      final captures = <_PresentedCapture>[];
      final completed = <CommandCaptureState>[];
      final outputTabs = <ConsoleTab>[];
      final outputEngines = <Terminal>[];
      final outputMounts = <TerminalViewState>[];
      late ConsoleTab shellTab;
      Object? previousApproval;

      Future<void> selectTab(ConsoleTab tab) => terminalTap(
        tester,
        find.descendant(
          of: find.byKey(ObjectKey(tab)),
          matching: find.byType(TextButton),
        ),
      );

      for (var index = 0; index < 2; index++) {
        await terminalUntil(
          tester,
          () =>
              fixture.status(tester).pendingApproval != null &&
              !identical(
                fixture.status(tester).pendingApproval,
                previousApproval,
              ),
          'ordinary command approval',
        );
        previousApproval = fixture.status(tester).pendingApproval;
        expect(
          jsonDecode(
            fixture.status(tester).pendingApproval!.canonicalArgumentsJson,
          ),
          arguments,
        );
        rethrowEndpointFailure(endpointFailures);
        final compactText = find
            .descendant(
              of: chatView(),
              matching: find.textContaining('Run Command:'),
            )
            .last;
        final compact = find
            .ancestor(of: compactText, matching: find.byType(TextButton))
            .first;
        await terminalTap(tester, compact);
        await terminalUntil(
          tester,
          () => find.byType(ToolActivityInspectionHost).evaluate().isNotEmpty,
          'stock rich Command Inspection',
        );
        final inspection = find.byType(ToolActivityInspectionHost).first;
        final source = tester
            .widget<ToolActivityInspectionHost>(inspection)
            .source;
        final capture = _PresentedCapture(
          command,
          session.id.value,
          fixture.runIds.values.single.value,
          source.snapshot.id.value,
        );
        captures.add(capture);
        expect(source.sessionId, session.id);
        expect(source.runId.value, capture.runId);
        expect(source.snapshot.canonicalArguments, arguments);
        expect(
          find.descendant(
            of: inspection,
            matching: find.byWidgetPredicate(
              (widget) => widget is $StatefulWidget$bridge,
            ),
          ),
          findsWidgets,
        );
        expect((await capture.state()).state, 'absent');
        await terminalUntil(
          tester,
          () => find
              .descendant(
                of: inspection,
                matching: find.text('No output capture has been admitted.'),
              )
              .evaluate()
              .isNotEmpty,
          'stock pre-admission watch is subscribed',
        );
        expect(
          find.descendant(of: inspection, matching: find.text('Show more')),
          findsNothing,
        );
        expect(children, hasLength(index));
        expect(console.eligibleTabs, hasLength(index == 0 ? 0 : 2));
        await terminalTap(tester, find.text('Allow once'));
        await terminalUntil(
          tester,
          () => children.length == index + 1,
          'one admitted foreground process',
        );
        final child = children[index];
        await child.stage('connected');
        expect(
          child.workingDirectory,
          await Directory(worktree).resolveSymbolicLinks(),
        );
        child.release('produce');
        await child.stage('started');
        await _projectionText(tester, inspection, 'T3B_PART');
        final preview = _projectionEngine(tester, inspection);
        expect(_terminalBuffer(preview), contains('T3B_BEGIN'));
        expect(_terminalBuffer(preview), contains('T3B_CR\nT3B_PART'));
        expect(_terminalBuffer(preview), isNot(contains('obsolete status')));
        final red = [
          for (var line = 0; line < preview.buffer.height; line++)
            preview.buffer.lines[line],
        ].singleWhere((line) => line.getText().trimRight() == 'T3B_RED');
        expect(red.getForeground(0) & CellColor.valueMask, 1);
        expect((await capture.state()).state, 'capturing');
        expect(await Directory('/proc/${child.pid}').exists(), isTrue);
        await terminalTap(
          tester,
          find.descendant(of: inspection, matching: find.text('Show more')),
        );
        final consoleHost = find.byType(WorkbenchConsole);
        await _projectionText(tester, consoleHost, 'T3B_PART');
        expect(console.visible, isTrue);
        expect(
          runtime.lifecycle.presentationPreferences.readBool(
            session,
            consoleVisibilityPreference,
          ),
          isTrue,
        );
        final tab = console.selectedTab!;
        final initialEngine = _projectionEngine(tester, consoleHost);
        final initialMount = tester.state<TerminalViewState>(
          _projectionView(consoleHost),
        );
        expect(console.eligibleTabs, hasLength(index == 0 ? 1 : 3));
        expect(_projectionEngine(tester, consoleHost), isNot(same(preview)));
        for (final parent in [inspection, consoleHost]) {
          expect(
            tester.widget<TerminalView>(_projectionView(parent)).readOnly,
            isTrue,
          );
          _expectOutputPainted(tester, parent, 'T3B_PART');
        }
        await terminalTap(
          tester,
          find.descendant(of: inspection, matching: find.text('Show more')),
        );
        expect(console.selectedTab, same(tab));
        expect(_projectionEngine(tester, consoleHost), same(initialEngine));
        expect(
          tester.state<TerminalViewState>(_projectionView(consoleHost)),
          same(initialMount),
        );
        expect(console.eligibleTabs, hasLength(index == 0 ? 1 : 3));
        expect(children, hasLength(index + 1));
        expect(fixture.runIds.values, hasLength(1));
        child.release('middle');
        await child.stage('middle');
        await _projectionText(tester, consoleHost, 'T3B_BULK_END');
        await _projectionText(tester, inspection, 'T3B_BULK_END');
        expect(_projectionEngine(tester, consoleHost).maxLines, 200);
        expect(
          _terminalBuffer(_projectionEngine(tester, consoleHost)),
          isNot(contains('T3B_BEGIN')),
        );
        expect(
          _terminalBuffer(_projectionEngine(tester, consoleHost)),
          isNot(contains('T3B_MIDDLE')),
        );

        if (index == 0) {
          // Actual native scroll freezes this reader before later output arrives;
          // the independently mounted Inspection must continue following.
          await tester.drag(_projectionView(consoleHost), const Offset(0, 180));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          await terminalUntil(
            tester,
            () => find
                .descendant(
                  of: consoleHost,
                  matching: find.text('Reading history'),
                )
                .evaluate()
                .isNotEmpty,
            'scroll-away pauses follow',
          );
          final frozen = _terminalBuffer(
            _projectionEngine(tester, consoleHost),
          );
          child.release('late');
          await child.stage('late');
          await _projectionText(tester, inspection, 'T3B_LATE_PART');
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            frozen,
          );
          await tester.sendEventToBinding(
            PointerScrollEvent(
              position:
                  tester.getTopLeft(_projectionView(consoleHost)) +
                  const Offset(50, 30),
              scrollDelta: const Offset(0, 20000),
            ),
          );
          await _projectionText(tester, consoleHost, 'T3B_LATE_PART');
          expect((await capture.state()).state, 'capturing');
          await terminalTap(
            tester,
            find.descendant(of: consoleHost, matching: find.text('Beginning')),
          );
          await _projectionText(tester, consoleHost, 'T3B_BEGIN');
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            contains('T3B_PART-continued'),
          );
          await terminalTap(
            tester,
            find.descendant(of: consoleHost, matching: find.text('Middle')),
          );
          await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
          await tester.drag(_projectionView(consoleHost), const Offset(0, -72));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          final historicalScroll = tester
              .widget<TerminalView>(_projectionView(consoleHost))
              .scrollController!
              .offset;
          expect(historicalScroll, greaterThan(0));

          final historicalBuffer = _terminalBuffer(
            _projectionEngine(tester, consoleHost),
          );
          final collapsedEngine = _projectionEngine(tester, consoleHost);
          final collapsedMount = tester.state<TerminalViewState>(
            _projectionView(consoleHost),
          );
          final collapsedResident = console.residentPresentations.single;
          await terminalTap(tester, find.byTooltip('Hide console'));
          expect(_projectionView(consoleHost), findsNothing);
          expect(console.residentPresentations, isEmpty);
          expect(collapsedResident.access.isActive, isFalse);
          expect(collapsedMount.mounted, isFalse);
          child.release('hidden');
          await child.stage('hidden');
          await _projectionText(tester, inspection, 'T3B_HIDDEN');
          expect(console.visible, isFalse);
          expect(
            runtime.lifecycle.presentationPreferences.readBool(
              session,
              consoleVisibilityPreference,
            ),
            isFalse,
          );
          await _showConsole(tester);
          await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
          expect(console.selectedTab, same(tab));
          expect(
            console.residentPresentations.single.access,
            isNot(same(collapsedResident.access)),
          );
          expect(collapsedResident.access.isActive, isFalse);
          expect(
            tester.widget<TerminalView>(_projectionView(consoleHost)).readOnly,
            isTrue,
          );
          expect(
            _projectionEngine(tester, consoleHost),
            isNot(same(collapsedEngine)),
          );
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            historicalBuffer,
          );
          expect(
            tester
                .widget<TerminalView>(_projectionView(consoleHost))
                .scrollController!
                .offset,
            closeTo(historicalScroll, 1),
          );
          await terminalTap(
            tester,
            find.descendant(
              of: consoleHost,
              matching: find.byTooltip('Follow output'),
            ),
          );
          await _projectionText(tester, consoleHost, 'T3B_HIDDEN');
          final beforeTerminal = _projectionEngine(tester, consoleHost);

          // The interactive stock Terminal remains a different resource and mode.
          await _newTerminal(tester);
          await terminalUntil(
            tester,
            () =>
                runtime.terminals.forEnvironment(environment.id).length == 1 &&
                _projectionView(consoleHost).evaluate().isNotEmpty,
            'interactive Terminal coexists',
          );
          final shell = runtime.terminals.forEnvironment(environment.id).single;
          shellTab = console.selectedTab!;
          expect(
            tester.widget<TerminalView>(_projectionView(consoleHost)).readOnly,
            isFalse,
          );
          await _terminalCommandIn(
            tester,
            consoleHost,
            r'''stty -echo; PS1=; printf '\nT3B_SHELL_READY\n' ''',
          );
          await _projectionText(tester, consoleHost, 'T3B_SHELL_READY');
          expect(console.eligibleTabs, hasLength(2));
          await terminalTap(
            tester,
            find.descendant(
              of: find.byKey(ObjectKey(tab)),
              matching: find.byType(TextButton),
            ),
          );
          await _projectionText(tester, consoleHost, 'T3B_HIDDEN');
          expect(_projectionEngine(tester, consoleHost), same(beforeTerminal));
          expect(shell.state, EnvironmentTerminalState.running);
          await terminalTap(
            tester,
            find.descendant(
              of: find.byKey(ObjectKey(tab)),
              matching: find.byType(IconButton),
            ),
          );
          await terminalUntil(
            tester,
            () => console.eligibleTabs.length == 1,
            'close output without confirmation',
          );
          expect(find.byType(AlertDialog), findsNothing);
          await terminalTap(tester, find.byTooltip('Dismiss Inspection').first);
          expect(find.byType(ToolActivityInspectionHost), findsNothing);
          child.release('closed');
          await child.stage('closed');
          await terminalUntil(
            tester,
            () async => (await capture.tail()).contains('T3B_AFTER_CLOSE'),
            'capture commits with neither Command reader mounted',
          );
          expect((await capture.state()).state, 'capturing');
          expect(await Directory('/proc/${child.pid}').exists(), isTrue);
          await terminalTap(tester, compact);
          await _projectionText(tester, inspection, 'T3B_AFTER_CLOSE');
          await terminalTap(
            tester,
            find.descendant(of: inspection, matching: find.text('Show more')),
          );
          await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
          expect(console.eligibleTabs, hasLength(2));
          expect(console.selectedTab, isNot(same(tab)));
          expect(runtime.terminals.forEnvironment(environment.id), [
            same(shell),
          ]);
        } else {
          final firstTab = outputTabs.single;
          final firstEngine = outputEngines.single;
          final firstMount = outputMounts.single;
          final secondEngine = _projectionEngine(tester, consoleHost);
          final secondMount = tester.state<TerminalViewState>(
            _projectionView(consoleHost),
          );
          final secondResident = console.residentPresentations.singleWhere(
            (resident) => identical(resident.tab, tab),
          );
          final selectedEpoch = secondResident.access.interaction!;
          expect(console.residentPresentations, hasLength(2));
          expect(firstMount.mounted, isTrue);
          expect(secondEngine, isNot(same(firstEngine)));
          expect(
            _terminalBuffer(secondEngine),
            isNot(contains('T3B_LATE_PART')),
          );
          final firstBuffer = _terminalBuffer(firstEngine);
          await terminalTap(tester, find.byTooltip('Dismiss Inspection').first);
          expect(find.byType(ToolActivityInspectionHost), findsNothing);
          expect((await capture.state()).state, 'capturing');
          await selectTab(firstTab);
          expect(_projectionEngine(tester, consoleHost), same(firstEngine));
          expect(
            tester.state<TerminalViewState>(_projectionView(consoleHost)),
            same(firstMount),
          );
          expect(secondMount.mounted, isTrue);
          expect(secondResident.access.isActive, isTrue);
          expect(secondResident.access.interaction, isNull);
          expect(selectedEpoch.isActive, isFalse);

          // Only the hidden console reader can advance this exact emulator: the
          // Inspection is gone and the real process is still waiting for exit.
          child.release('late');
          await child.stage('late');
          await terminalUntil(
            tester,
            () async =>
                (await capture.tail()).contains('T3B_LATE_PART') &&
                _terminalBuffer(secondEngine).contains('T3B_LATE_PART'),
            'hidden resident consumes a later committed partial line',
          );
          expect(console.selectedTab, same(firstTab));
          expect(_terminalBuffer(firstEngine), firstBuffer);
          expect(await child.isAlive(), isTrue);
          await terminalTap(tester, compact);
          await _projectionText(tester, inspection, 'T3B_LATE_PART');
          for (var opening = 0; opening < 2; opening++) {
            await terminalTap(
              tester,
              find.descendant(of: inspection, matching: find.text('Show more')),
            );
            expect(console.selectedTab, same(tab));
            expect(console.eligibleTabs, hasLength(3));
            expect(console.residentPresentations, hasLength(2));
            expect(
              console.residentPresentations.singleWhere(
                (resident) => identical(resident.tab, tab),
              ),
              same(secondResident),
            );
            expect(_projectionEngine(tester, consoleHost), same(secondEngine));
            expect(
              tester.state<TerminalViewState>(_projectionView(consoleHost)),
              same(secondMount),
            );
            expect(
              find.descendant(
                of: consoleHost,
                matching: find.text('Replaying output...'),
              ),
              findsNothing,
            );
            _expectOutputPainted(tester, consoleHost, 'T3B_LATE_PART');
          }
          expect(selectedEpoch.isActive, isFalse);
          expect(secondResident.access.interaction!.isActive, isTrue);

          // A selected-only interactive Terminal consumes a slot too, without
          // evicting either of the two opted-in output residents at this bound.
          await selectTab(shellTab);
          await _projectionText(tester, consoleHost, 'T3B_SHELL_READY');
          final shellMount = tester.state<TerminalViewState>(
            _projectionView(consoleHost),
          );
          expect(console.residentPresentations, hasLength(3));
          expect(
            tester.widget<TerminalView>(_projectionView(consoleHost)).readOnly,
            isFalse,
          );
          expect(firstMount.mounted, isTrue);
          expect(secondMount.mounted, isTrue);
          secondMount.widget.terminal.textInput(
            "printf '\\nT3B_FORBIDDEN_HIDDEN_INPUT\\n'\n",
          );
          await _terminalCommandIn(
            tester,
            consoleHost,
            r'''printf '\nT3B_SELECTED_INPUT\n' ''',
          );
          await _projectionText(tester, consoleHost, 'T3B_SELECTED_INPUT');
          expect(
            _terminalBuffer(_projectionEngine(tester, consoleHost)),
            isNot(contains('T3B_FORBIDDEN_HIDDEN_INPUT')),
          );
          expect(
            _terminalBuffer(secondEngine),
            isNot(contains('T3B_SELECTED_INPUT')),
          );
          child.release('hidden');
          await child.stage('hidden');
          await terminalUntil(
            tester,
            () async =>
                (await capture.tail()).contains('T3B_HIDDEN') &&
                _terminalBuffer(secondEngine).contains('T3B_HIDDEN'),
            'output reader advances while interactive Terminal is selected',
          );
          expect(console.selectedTab, same(shellTab));
          await terminalTap(
            tester,
            find.descendant(of: inspection, matching: find.text('Show more')),
          );
          expect(shellMount.mounted, isFalse);
          expect(console.residentPresentations, hasLength(2));
          expect(_projectionEngine(tester, consoleHost), same(secondEngine));
          expect(
            tester.state<TerminalViewState>(_projectionView(consoleHost)),
            same(secondMount),
          );
          child.release('closed');
          await child.stage('closed');
          await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
          expect(console.selectedTab, same(tab));
          expect((await capture.state()).state, 'capturing');
          await terminalTap(tester, compact);
          await _projectionText(tester, inspection, 'T3B_AFTER_CLOSE');
          expect(
            captures.last.invocationId,
            isNot(captures.first.invocationId),
          );
          expect(await children.first.isAlive(), isFalse);
        }
        final retainedTab = console.selectedTab;
        child.release('exit');
        final state = await capture.client
            .watch(capture.sessionId, capture.runId, capture.invocationId)
            .firstWhere((state) => state.state == 'complete')
            .timeout(const Duration(seconds: 15));
        completed.add(state);
        child.exited = true;
        expect(state.exitCode, 23);
        expect(state.termination, 'exited');
        expect(state.failure, isNull);
        await terminalUntil(
          tester,
          () => find
              .descendant(of: inspection, matching: find.text('Exit code: 23'))
              .evaluate()
              .isNotEmpty,
          'completed nonzero Inspection',
        );
        await terminalUntil(
          tester,
          () => find
              .descendant(
                of: consoleHost,
                matching: find.textContaining(
                  'Capture: complete | Process: exited | Exit: 23',
                ),
              )
              .evaluate()
              .isNotEmpty,
          'completed nonzero console capture',
        );
        expect(console.eligibleTabs, contains(same(retainedTab)));
        expect(console.selectedTab, same(retainedTab));
        await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
        outputTabs.add(retainedTab!);
        outputEngines.add(_projectionEngine(tester, consoleHost));
        outputMounts.add(
          tester.state<TerminalViewState>(_projectionView(consoleHost)),
        );
        expect(children, hasLength(index + 1));
        await terminalTap(tester, find.byTooltip('Dismiss Inspection').first);
      }
      await terminalUntil(
        tester,
        () => chatMessageText(
          'Both commands exited with code 23.',
        ).evaluate().isNotEmpty,
        'ordinary Chat continuation',
      );
      rethrowEndpointFailure(endpointFailures);
      expect(outbound, hasLength(3));
      expect(children, hasLength(2));
      expect(children[0].pid, isNot(children[1].pid));
      expect(fixture.runIds.values, hasLength(1));
      final runId = fixture.runIds.values.single;
      final retained = runtime.lifecycle.runActivity(runId)!;
      expect(retained.state, RunState.completed);
      expect(retained.tools.map((tool) => tool.canonicalArguments), [
        arguments,
        arguments,
      ]);
      expect(
        retained.tools.map((tool) => tool.id.value),
        captures.map((capture) => capture.invocationId),
      );
      for (final tool in retained.tools) {
        expect(
          tool.changes.where(
            (change) => change.kind == ToolActivityKind.progress,
          ),
          isEmpty,
        );
        expect(tool.outcome!.hostData['stdoutTruncated'], isTrue);
        expect(tool.outcome!.hostData['stdout'], isNot(contains('T3B_MIDDLE')));
      }
      final consoleHost = find.byType(WorkbenchConsole);
      await terminalTap(
        tester,
        find.descendant(of: consoleHost, matching: find.text('Middle')),
      );
      await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
      final historicalEngine = _projectionEngine(tester, consoleHost);
      final historicalBuffer = _terminalBuffer(historicalEngine);
      final residents = console.residentPresentations;
      expect(residents, hasLength(2));
      await breadcrumb(tester, 'project-breadcrumb');
      await terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'Session departure releases the entire resident working set',
      );
      expect(consoleHost, findsNothing);
      expect(console.residentPresentations, isEmpty);
      expect(residents.every((resident) => !resident.access.isActive), isTrue);
      expect(outputMounts.every((mount) => !mount.mounted), isTrue);
      expect(outputTabs.every((tab) => tab.isActive), isTrue);
      expect(
        runtime.terminals.forEnvironment(environment.id).single.state,
        EnvironmentTerminalState.running,
      );
      await terminalTap(tester, find.text(task.title));
      await terminalTap(tester, sessionRow(session.id));
      await _projectionText(tester, consoleHost, 'T3B_MIDDLE');
      expect(currentSession(tester), same(session));
      expect(console.selectedTab, same(outputTabs.last));
      expect(console.eligibleTabs, hasLength(3));
      expect(console.residentPresentations, hasLength(1));
      expect(
        _projectionEngine(tester, consoleHost),
        isNot(same(historicalEngine)),
      );
      expect(
        _terminalBuffer(_projectionEngine(tester, consoleHost)),
        historicalBuffer,
      );
      await selectTab(outputTabs.first);
      await _projectionText(tester, consoleHost, 'T3B_AFTER_CLOSE');
      expect(console.residentPresentations, hasLength(2));
      expect(
        _projectionEngine(tester, consoleHost),
        isNot(same(outputEngines.first)),
      );
      expect(residents.every((resident) => !resident.access.isActive), isTrue);
      expect(fixture.runIds.values, [runId]);
      expect(children, hasLength(2));
      final inventory = await git(fixture.source, [
        'worktree',
        'list',
        '--porcelain',
      ]);
      final marker = await File('$worktree/.git').readAsBytes();
      final exiting = tester.binding.handleRequestAppExit();
      await expectActiveWorkExitConfirmation(tester);
      await terminalTap(tester, find.text('Exit ADELE'));
      expect(await exiting, AppExitResponse.exit);
      expect(console.residentPresentations, isEmpty);
      expect(commandBackend.connection!.isClosed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());

      // Fresh host, Project, backend and EVC. Git is not installed at all; history
      // must not restore an Environment or obtain process/execution authority.
      final freshRootParent = await Directory(
        '${fixture.directory.path}/fresh',
      ).create();
      final freshRoot = await prepared.copyInstallations(freshRootParent);
      await Directory('${freshRoot.path}/$gitPluginId').delete(recursive: true);
      final ids = NoReopenIds();
      final fresh = NativeAdeleRuntime(ids: ids, runIds: ids);
      addTearDown(fresh.close);
      await fixture.launch(
        tester,
        prepared,
        root: freshRoot,
        usingRuntime: fresh,
        usingConfigurationRoots: NormalProductFixture.storageRootsIn(
          freshRootParent,
        ),
        usingRunIds: ids,
      );
      expect(
        fresh.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      expect(fresh.registry.providersFor(modelProviderCapability), isEmpty);
      expect(
        fresh.plugins.backends.any(
          (backend) => backend.installation.metadata.id.value == gitPluginId,
        ),
        isFalse,
      );
      await tap(tester, 'Open Local Directory...');
      await pumpUntil(tester, () => fixture.shell(tester).project != null);
      expect(fixture.shell(tester).project!.id, project.id);
      expect(fixture.shell(tester).project, isNot(same(project)));
      await tap(tester, task.title);
      await openSession(tester, session.id);
      final historicalCommands = find.descendant(
        of: chatView(),
        matching: find.textContaining('Run Command:'),
      );
      await terminalUntil(
        tester,
        () => historicalCommands.evaluate().length == 2,
        'historical Chat compact occurrences',
      );
      final freshConsole = tester
          .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
          .controller;
      expect(freshConsole.visible, isTrue);
      expect(find.byTooltip('Hide console'), findsOneWidget);
      expect(freshConsole.eligibleTabs, isEmpty);
      expect(freshConsole.selectedTab, isNull);
      expect(fresh.terminals.forEnvironment(environment.id), isEmpty);
      final replacement = fresh.plugins.backends.singleWhere(
        (backend) => backend.installation.metadata.id.value == commandPluginId,
      );
      expect(replacement.connection, isNot(same(commandBackend.connection)));
      for (var index = 0; index < 2; index++) {
        final row = find
            .ancestor(
              of: historicalCommands.at(index),
              matching: find.byType(TextButton),
            )
            .first;
        expect(
          find.descendant(of: row, matching: find.text('Exit 23')),
          findsOneWidget,
        );
        await terminalTap(tester, row);
        final inspection = find.byType(ToolActivityInspectionHost).first;
        await _projectionText(tester, inspection, 'T3B_AFTER_CLOSE');
        expect(
          find.descendant(
            of: find.byType(InspectionHost),
            matching: find.text('Exit 23'),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .widget<ToolActivityInspectionHost>(inspection)
              .source
              .snapshot
              .id
              .value,
          captures[index].invocationId,
        );
        await terminalTap(
          tester,
          find.descendant(of: inspection, matching: find.text('Show more')),
        );
        await _projectionText(
          tester,
          find.byType(WorkbenchConsole),
          'T3B_AFTER_CLOSE',
        );
        expect(freshConsole.eligibleTabs, hasLength(index + 1));
        await terminalTap(
          tester,
          find.descendant(
            of: find.byType(WorkbenchConsole),
            matching: find.text('Beginning'),
          ),
        );
        await _projectionText(
          tester,
          find.byType(WorkbenchConsole),
          'T3B_PID=${children[index].pid}',
        );
        expect(
          _terminalBuffer(
            _projectionEngine(tester, find.byType(WorkbenchConsole)),
          ),
          isNot(contains('T3B_PID=${children[1 - index].pid}')),
        );
        final freshCapture = _PresentedCapture(
          CommandOutputServiceClient(
            replacement.connection!.channelFor(
              replacement.connection!.defaultConfigurationContext,
              commandOutputServiceId,
            ),
          ),
          session.id.value,
          runId.value,
          captures[index].invocationId,
        );
        final state = await freshCapture.state();
        expect(
          (
            state.state,
            state.version,
            state.highWater,
            state.totalCodeUnits,
            state.exitCode,
          ),
          (
            'complete',
            completed[index].version,
            completed[index].highWater,
            completed[index].totalCodeUnits,
            23,
          ),
        );
        await terminalTap(tester, find.byTooltip('Dismiss Inspection').first);
      }
      expect(ids.calls, 0);
      expect(outbound, hasLength(3));
      expect(children, hasLength(2));
      expect(
        fresh.lifecycle.environmentRuntime.currentMaterialization(
          environment.id,
        ),
        isNull,
      );
      expect(fresh.terminals.forEnvironment(environment.id), isEmpty);
      expect(
        await git(fixture.source, ['worktree', 'list', '--porcelain']),
        inventory,
      );
      expect(await File('$worktree/.git').readAsBytes(), marker);
      expect(tester.takeException(), isNull);
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'T2 installed Terminal palette and + menu keep real shells across tabs and Session navigation',
    (tester) => tester.runAsync(() async {
      await tester.binding.setSurfaceSize(const Size(1400, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final fixture = await NormalProductFixture.create();
      final root = await prepared.copyInstallations(fixture.directory);
      final helper = await prepared.installTerminal(root);
      await reviewFixture.install(root, stalledExit: true);
      final launcher = await fixture.isolatedRuntime(prepared);
      final home = Directory('${fixture.directory.path}/home');
      await fixture.launch(
        tester,
        prepared,
        root: root,
        dartaotruntimeExecutable: launcher,
        exitPreflightThreshold: const Duration(milliseconds: 100),
        startupArguments: {
          gitPluginId: ['--pty-helper=${helper.path}'],
        },
      );
      final runtime = fixture.runtime;
      expect(runtime.plugins.catalog!.issues, isEmpty);
      final installed = runtime.plugins.catalog!.installations.singleWhere(
        (entry) => entry.metadata.id.value == _terminalPluginId,
      );
      expect(installed.backendArtifactUri, isNull);
      expect(
        installed.frontend!.artifactUri,
        File('${root.path}/$_terminalPluginId/frontend.evc').uri,
      );
      final commands = CommandResolver(runtime.extensions);
      final commandId = CommandId('$_terminalPluginId.new-terminal');
      await terminalUntil(
        tester,
        () =>
            runtime.extensions
                .discover(consoleContributions)
                .any(
                  (entry) => entry.id.value == '$_terminalPluginId.console',
                ) &&
            commands.discover().any((entry) => entry.id == commandId),
        'prepared stock console and Command registrations',
      );
      final newTerminal = commands.resolve(commandId);
      expect(
        newTerminal.binding.id,
        ExtensionId('$_terminalPluginId.command.new-terminal'),
      );
      expect(newTerminal.label, 'New Terminal');

      Future<void> expectHiddenNewTerminal() async {
        expect(newTerminal.availability, CommandAvailability.hidden);
        await terminalTap(
          tester,
          find.byKey(const ValueKey('command-palette-button')),
        );
        expect(find.byType(CommandPalette), findsOneWidget);
        expect(find.widgetWithText(ListTile, 'New Terminal'), findsNothing);
        expect(find.text(commandId.value), findsNothing);
        await terminalTap(tester, find.byTooltip('Close Command Palette'));
        expect(find.byType(CommandPalette), findsNothing);
      }

      expect(
        runtime.extensions
            .discover(consoleContributions)
            .map((entry) => entry.id.value),
        contains('$_terminalPluginId.console'),
      );
      expect(runtime.plugins.host, isA<PluginBackendHost>());
      expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
      expect(find.byType(WorkbenchConsole), findsNothing);
      expect(fixture.shell(tester).project, isNull);
      await expectHiddenNewTerminal();
      await fixture.openTask(tester);
      final task = fixture.shell(tester).task!;
      final environment = fixture.shell(tester).environment!;
      final worktree = await Directory(
        gitWorktreeFixturePath(fixture.shell(tester).project!, environment),
      ).resolveSymbolicLinks();
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      expect(find.byType(WorkbenchConsole), findsNothing);
      await expectHiddenNewTerminal();
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      await tap(tester, 'New Chat Session');
      await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
      final session = currentSession(tester);
      expect(runtime.store.session(session.id), same(session));
      expect(
        runtime.store.requireSessionAuthority(session.id).environmentId,
        environment.id,
      );
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      final console = tester
          .widget<WorkbenchConsole>(find.byType(WorkbenchConsole))
          .controller;
      expect(console.session, same(session));
      expect(console.eligibleTabs, isEmpty);
      expect(newTerminal.availability, CommandAvailability.enabled);
      expect(console.visible, isFalse);
      await _showConsole(tester);
      expect(console.actions.single.label, 'New Terminal');
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      await terminalTap(tester, find.byTooltip('Hide console'));
      expect(console.visible, isFalse);
      expect(console.actions, isEmpty);
      await terminalTap(
        tester,
        find.byKey(const ValueKey('command-palette-button')),
      );
      expect(find.byType(CommandPalette), findsOneWidget);
      final paletteAction = find.widgetWithText(ListTile, 'New Terminal');
      expect(tester.widget<ListTile>(paletteAction).enabled, isTrue);
      expect(find.text(commandId.value), findsOneWidget);
      expect(console.visible, isFalse);
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      await terminalTap(tester, paletteAction);
      await terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).length == 1 &&
            find.byType(TerminalView).evaluate().isNotEmpty,
        'palette reveals console and creates the first stock Terminal',
      );
      final first = runtime.terminals.forEnvironment(environment.id).single;
      final firstEngine = _terminalEngine(tester);
      final firstTab = console.eligibleTabs.single;
      expect(find.byType(CommandPalette), findsNothing);
      expect(console.visible, isTrue);
      expect(console.selectedTab, same(firstTab));
      expect(
        runtime.lifecycle.presentationPreferences.readBool(
          session,
          consoleVisibilityPreference,
        ),
        isTrue,
      );
      expect(firstTab.metadata.title, 'Terminal 1');
      expect(first.environmentId, environment.id);
      expect(
        first.request.launchKind,
        EnvironmentTerminalLaunchKind.defaultShell,
      );
      expect(first.request.program, isNull);
      expect(first.request.arguments, isEmpty);
      expect(first.request.relativeWorkingDirectory, '');
      expect(_terminalTab('Terminal 1'), findsOneWidget);
      final materialization = runtime.lifecycle.environmentRuntime
          .currentMaterialization(environment.id)!;
      expect(materialization.provider, isA<GeneratedEnvironmentProvider>());
      expect(materialization.validateBinding, returnsNormally);

      // Separate one-shot FIFOs prevent a previous writer's EOF from consuming
      // the next handshake before the next hidden output request is sent.
      await _terminalCommand(
        tester,
        'stty -echo; PS1=; T2_VALUE=first; mkfifo t2-title-1 t2-title-2 t2-exit; '
        r'''(for gate in 1 2; do IFS= read -r n < "t2-title-$gate"; printf '\033]0;First title %s\007\nHIDDEN_FIRST=%s\n' "$n" "$n"; done) & '''
        r'''printf '\nFIRST_PID=%s\nFIRST_CWD=%s\nFIRST_HOME=%s\nFIRST_SHELL=%s\nFIRST_READY\n' "$$" "$PWD" "$HOME" "$SHELL"''',
      );
      await _terminalText(tester, firstEngine, 'FIRST_READY');
      expect(_terminalBuffer(firstEngine), contains('FIRST_CWD=$worktree\n'));
      expect(
        _terminalBuffer(firstEngine),
        contains('FIRST_HOME=${home.path}\n'),
      );
      expect(_terminalBuffer(firstEngine), contains('FIRST_SHELL=/bin/sh\n'));
      final firstPid = _terminalPid(firstEngine, 'FIRST');
      final firstHelperPid = await _terminalParentPid(firstPid);
      expect(
        await _terminalParentPid(firstHelperPid),
        runtime.plugins.host!.processId,
      );
      expect(
        (await File('/proc/$firstPid/cmdline').readAsString()).split('\u0000'),
        ['/bin/sh', '-i', ''],
      );
      // Native keyboard input, not direct owner.write or emulator injection.
      for (final (key, character) in [
        (LogicalKeyboardKey.keyP, 'p'),
        (LogicalKeyboardKey.keyW, 'w'),
        (LogicalKeyboardKey.keyD, 'd'),
      ]) {
        await tester.sendKeyEvent(key, character: character);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _terminalText(tester, firstEngine, worktree);

      final oldColumns = firstEngine.viewWidth;
      await tester.binding.setSurfaceSize(const Size(1100, 1000));
      await tester.pump();
      expect(firstEngine.viewWidth, lessThan(oldColumns));
      final size = '${firstEngine.viewHeight} ${firstEngine.viewWidth}';
      // Ask the actual PTY for geometry; shell-specific SIGWINCH trap timing
      // while waiting for interactive input is not part of the contract.
      await _terminalCommand(
        tester,
        r'''printf '\nSTTY=%s\n' "$(stty size)"''',
      );
      await _terminalText(tester, firstEngine, 'STTY=$size');

      await _newTerminal(tester);
      await terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).length == 2 &&
            find.byType(TerminalView).evaluate().isNotEmpty &&
            !identical(_terminalEngine(tester), firstEngine),
        'independent second shell',
      );
      final second = runtime.terminals.forEnvironment(environment.id).last;
      final secondEngine = _terminalEngine(tester);
      expect(second, isNot(same(first)));
      expect(second.surface, isNot(same(first.surface)));
      expect(second.environmentId, environment.id);
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      expect(console.eligibleTabs, hasLength(2));
      expect(console.eligibleTabs.first, same(firstTab));
      expect(console.selectedTab, same(console.eligibleTabs.last));
      expect(console.selectedTab!.metadata.title, 'Terminal 2');
      expect(_terminalTab('Terminal 1'), findsOneWidget);
      expect(_terminalTab('Terminal 2'), findsOneWidget);
      await _terminalCommand(
        tester,
        r'''stty -echo; PS1=; printf '\nSECOND_INHERITED=%s\n' "${T2_VALUE-unset}"; T2_VALUE=second; printf 'SECOND_PID=%s\nSECOND_CWD=%s\nSECOND_READY\n' "$$" "$PWD"''',
      );
      await _terminalText(tester, secondEngine, 'SECOND_READY');
      expect(_terminalBuffer(secondEngine), contains('SECOND_CWD=$worktree\n'));
      expect(
        _terminalBuffer(secondEngine),
        contains('SECOND_INHERITED=unset\n'),
      );
      expect(_terminalBuffer(secondEngine), isNot(contains('FIRST_READY')));
      expect(_terminalBuffer(firstEngine), isNot(contains('SECOND_READY')));
      final secondPid = _terminalPid(secondEngine, 'SECOND');
      final secondHelperPid = await _terminalParentPid(secondPid);
      expect(secondPid, isNot(firstPid));
      expect(
        await _terminalParentPid(secondHelperPid),
        runtime.plugins.host!.processId,
      );
      expect(firstEngine.listeners, isEmpty);
      final cancelledExit = requestExitWithStalledCheck(tester);
      await expectIncompleteExitConfirmation(tester);
      expect(find.text('Exit with active work?'), findsNothing);
      await terminalTap(tester, find.text('Keep Working'));
      expect(await cancelledExit, AppExitResponse.cancel);
      expect(runtime.store.session(session.id), same(session));
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      expect(_terminalEngine(tester), same(secondEngine));
      expect(first.shellCompleted, isFalse);
      expect(second.shellCompleted, isFalse);
      expect(newTerminal.binding.validate, returnsNormally);
      await File(
        '$worktree/t2-title-1',
      ).writeAsString('1\n').timeout(const Duration(seconds: 15));
      await _terminalText(tester, firstEngine, 'HIDDEN_FIRST=1');
      await terminalUntil(
        tester,
        () => _terminalTab('First title 1').evaluate().isNotEmpty,
        'hidden tab title follows OSC',
      );
      expect(_terminalEngine(tester), same(secondEngine));

      final oldAccess = console.residentPresentations.single.access;
      final oldInput = oldAccess.interaction!;
      await terminalTap(tester, find.byTooltip('Hide console'));
      expect(oldInput.isActive, isFalse);
      expect(oldAccess.isActive, isFalse);
      expect(find.byType(TerminalView), findsNothing);
      await File(
        '$worktree/t2-title-2',
      ).writeAsString('2\n').timeout(const Duration(seconds: 15));
      await _terminalText(tester, firstEngine, 'HIDDEN_FIRST=2');
      expect(first.title, 'First title 2');
      expect(console.visible, isFalse);
      await _showConsole(tester);
      await terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'show retained console',
      );
      expect(_terminalEngine(tester), same(secondEngine));
      expect(
        console.residentPresentations.single.access.interaction!.isActive,
        isTrue,
      );
      expect(oldInput.isActive, isFalse);
      await terminalTap(tester, _terminalTab('First title 2'));
      expect(_terminalEngine(tester), same(firstEngine));
      expect(_terminalBuffer(firstEngine), contains('FIRST_READY'));
      expect(_terminalBuffer(firstEngine), contains('HIDDEN_FIRST=2'));
      await _terminalCommand(tester, r'''printf '\nREOPENED_PID=%s\n' "$$"''');
      await _terminalText(tester, firstEngine, 'REOPENED_PID=$firstPid');
      await terminalTap(tester, _terminalTab('Terminal 2'));

      await breadcrumb(tester, 'task-breadcrumb');
      await terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'Task Browser navigation',
      );
      expect(find.byType(TerminalView), findsNothing);
      expect(find.byType(WorkbenchConsole), findsNothing);
      await expectHiddenNewTerminal();
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      await terminalTap(tester, sessionRow(session.id));
      await terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'same Session console',
      );
      expect(currentSession(tester), same(session));
      expect(_terminalEngine(tester), same(secondEngine));
      await breadcrumb(tester, 'task-breadcrumb');
      await terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'browse sibling Session',
      );
      await terminalTap(tester, find.text('New Chat Session'));
      await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
      final sibling = currentSession(tester);
      expect(sibling.id, isNot(session.id));
      expect(console.visible, isFalse);
      expect(find.byType(TerminalView), findsNothing);
      expect(
        runtime.lifecycle.presentationPreferences.readBool(
          sibling,
          consoleVisibilityPreference,
        ),
        isNull,
      );
      await _showConsole(tester);
      await terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'same Environment sibling Session console',
      );
      expect(_terminalTab('First title 2'), findsOneWidget);
      expect(_terminalTab('Terminal 2'), findsOneWidget);
      await terminalTap(tester, _terminalTab('First title 2'));
      expect(_terminalEngine(tester), same(firstEngine));
      expect(_terminalBuffer(firstEngine), contains('FIRST_READY'));
      expect(_terminalBuffer(firstEngine), contains('HIDDEN_FIRST=2'));
      await _terminalCommand(tester, r'''printf '\nSIBLING_PID=%s\n' "$$"''');
      await _terminalText(tester, firstEngine, 'SIBLING_PID=$firstPid');
      await terminalTap(tester, find.byTooltip('Hide console'));

      await breadcrumb(tester, 'project-breadcrumb');
      await terminalUntil(
        tester,
        () => fixture.shell(tester).task == null,
        'Project browser',
      );
      await fixture.createTask(tester, 'Other Terminal Environment');
      final otherEnvironment = fixture.shell(tester).environment!;
      await tap(tester, 'New Chat Session');
      await pumpUntil(tester, () => composer().evaluate().isNotEmpty);
      final otherSession = currentSession(tester);
      expect(find.byType(TerminalView), findsNothing);
      expect(console.eligibleTabs, isEmpty);
      expect(_terminalTab('First title 2'), findsNothing);
      expect(_terminalTab('Terminal 2'), findsNothing);
      expect(runtime.terminals.forEnvironment(otherEnvironment.id), isEmpty);
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      await breadcrumb(tester, 'project-breadcrumb');
      await terminalUntil(
        tester,
        () => fixture.shell(tester).task == null,
        'return to original Task',
      );
      await terminalTap(tester, find.text(task.title));
      await terminalUntil(
        tester,
        () => sessionRow(session.id).evaluate().isNotEmpty,
        'original Session row',
      );
      await terminalTap(tester, sessionRow(session.id));
      await terminalUntil(
        tester,
        () => find.byType(TerminalView).evaluate().isNotEmpty,
        'original Environment console',
      );
      expect(_terminalEngine(tester), same(secondEngine));
      expect(
        runtime.lifecycle.environmentRuntime.currentMaterialization(
          environment.id,
        ),
        same(materialization),
      );
      await terminalTap(tester, _terminalTab('First title 2'));
      expect(_terminalEngine(tester), same(firstEngine));
      await _terminalCommand(
        tester,
        r'''printf '\nFIRST_STILL=%s:%s\n' "$$" "$T2_VALUE"''',
      );
      await _terminalText(tester, firstEngine, 'FIRST_STILL=$firstPid:first');
      expect(_terminalBuffer(firstEngine), contains('HIDDEN_FIRST=2\n'));
      await terminalTap(tester, _terminalTab('Terminal 2'));
      expect(_terminalEngine(tester), same(secondEngine));

      await terminalTap(tester, find.byTooltip('Close Terminal 2'));
      await terminalUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'live shell close confirmation',
      );
      await terminalTap(tester, find.text('Cancel'));
      expect(second.state, EnvironmentTerminalState.running);
      expect(await Directory('/proc/$secondPid').exists(), isTrue);
      expect(runtime.terminals.forEnvironment(environment.id), [
        same(first),
        same(second),
      ]);
      await _terminalCommand(
        tester,
        r'''printf '\nSECOND_STILL=%s:%s\n' "$$" "$T2_VALUE"''',
      );
      await _terminalText(
        tester,
        secondEngine,
        'SECOND_STILL=$secondPid:second',
      );
      await terminalTap(tester, find.byTooltip('Close Terminal 2'));
      await terminalUntil(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
        'confirmed shell close',
      );
      await terminalTap(tester, find.text('Close'));
      await terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).length == 1 &&
            second.cleanupSettled,
        'only confirmed shell removed',
      );
      expect(second.surface.isDisposed, isTrue);
      expect(second.cleanupError, isNull);
      expect(first.state, EnvironmentTerminalState.running);
      await _terminalReaped(tester, [secondPid, secondHelperPid]);

      await _terminalCommand(
        tester,
        r'''printf '\nEXIT_ARMED\n'; IFS= read -r finish < t2-exit; exit 23''',
      );
      await _terminalText(tester, firstEngine, 'EXIT_ARMED');

      // No mounted Console observes this exit. The retained stock policy must
      // remove the tab and owner from actual shell completion, not view disposal.
      await breadcrumb(tester, 'task-breadcrumb');
      await terminalUntil(
        tester,
        () => find.byType(MainContentHost).evaluate().isEmpty,
        'hide console before actual shell exit',
      );
      expect(find.byType(TerminalView), findsNothing);
      await File(
        '$worktree/t2-exit',
      ).writeAsString('exit\n').timeout(const Duration(seconds: 15));
      await terminalUntil(
        tester,
        () =>
            runtime.terminals.forEnvironment(environment.id).isEmpty &&
            first.cleanupSettled,
        'hidden shell exit automatically removes tab',
      );
      expect(
        first.completion!.termination,
        EnvironmentTerminalTermination.exited,
      );
      expect(first.completion!.exitCode, 23);
      expect(first.surface.isDisposed, isTrue);
      expect(first.cleanupError, isNull);
      await _terminalReaped(tester, [firstPid, firstHelperPid]);
      await terminalTap(tester, sessionRow(session.id));
      await terminalUntil(
        tester,
        () => composer().evaluate().isNotEmpty,
        'reopen without automatic shell replacement',
      );
      expect(find.byType(TerminalView), findsNothing);
      expect(_terminalTab('First title 2'), findsNothing);
      expect(_terminalTab('Terminal 2'), findsNothing);
      expect(runtime.terminals.forEnvironment(environment.id), isEmpty);
      expect(console.eligibleTabs, isEmpty);
      expect(console.visible, isTrue);
      expect(runtime.registry.providersFor(modelProviderCapability), isEmpty);
      expect(fixture.runIds.values, isEmpty);
      for (final retained in [session, sibling, otherSession]) {
        expect(runtime.store.runsForSession(retained.id), isEmpty);
      }
      expect(tester.takeException(), isNull);
      // /proc reaping is fixture evidence, not canonical shell-exit evidence.
      // The force-closed second shell still contributes conservative exit risk.
      expect(second.cleanupSucceeded, isTrue);
      expect(second.shellCompleted, isFalse);
      expect(second.hasExitRisk, isTrue);
      expect(first.cleanupSucceeded, isTrue);
      expect(first.shellCompleted, isTrue);
      expect(first.hasExitRisk, isFalse);
      expect(runtime.terminals.hasActiveWork, isTrue);
      final exiting = requestExitWithStalledCheck(tester);
      await expectIncompleteExitConfirmation(tester);
      await terminalTap(tester, find.text('Exit Anyway'));
      await expectActiveWorkExitConfirmation(tester);
      await terminalTap(tester, find.text('Exit ADELE'));
      expect(
        await exiting.timeout(const Duration(seconds: 15)),
        AppExitResponse.exit,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }),
    skip: !Platform.isLinux || Abi.current() != Abi.linuxX64,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

final class _PresentationProcess {
  _PresentationProcess(this.socket)
    : lines = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );

  final Socket socket;
  final StreamIterator<String> lines;
  int? pid;
  bool exited = false;
  late String workingDirectory;

  Future<void> stage(String stage) async {
    expect(await lines.moveNext().timeout(const Duration(seconds: 15)), isTrue);
    final parts = lines.current.split(':');
    expect(parts.first, stage);
    pid = int.parse(parts[1]);
    workingDirectory = parts.skip(2).join(':');
  }

  void release(String stage) => socket.writeln(stage);
  Future<bool> isAlive() => Directory('/proc/$pid').exists();
}

final class _PresentedCapture {
  const _PresentedCapture(
    this.client,
    this.sessionId,
    this.runId,
    this.invocationId,
  );
  final CommandOutputServiceClient client;
  final String sessionId;
  final String runId;
  final String invocationId;

  Future<CommandCaptureState> state() => client
      .getState(sessionId, runId, invocationId)
      .timeout(const Duration(seconds: 15));

  Future<String> tail() async {
    final page = await client
        .readBefore(
          sessionId,
          runId,
          invocationId,
          null,
          commandOutputPageChunks,
          commandOutputPageCodeUnits,
        )
        .timeout(const Duration(seconds: 15));
    return page.chunks.map((chunk) => chunk.text).join();
  }
}

Finder _projectionView(Finder parent) =>
    find.descendant(of: parent, matching: find.byType(TerminalView));

void _expectOutputPainted(WidgetTester tester, Finder parent, String text) {
  final view = _projectionView(parent);
  final buffer = tester.widget<TerminalView>(view).terminal.buffer;
  final row = List.generate(
    buffer.height,
    (index) => index,
  ).singleWhere((index) => buffer.lines[index].getText().contains(text));
  final render = tester.state<TerminalViewState>(view).renderTerminal;
  final top = render.getOffset(CellOffset(0, row)).dy;
  expect(top, greaterThanOrEqualTo(-0.01));
  expect(top + render.lineHeight, lessThanOrEqualTo(render.size.height + 0.01));
}

Terminal _projectionEngine(WidgetTester tester, Finder parent) =>
    tester
            .widget<TerminalView>(_projectionView(parent))
            .terminal
            .buffer
            .terminal
        as Terminal;

Future<void> _projectionText(
  WidgetTester tester,
  Finder parent,
  String text,
) async {
  try {
    await terminalUntil(tester, () {
      final views = _projectionView(parent).evaluate();
      return views.length == 1 &&
          find
              .descendant(
                of: parent,
                matching: find.text('Replaying output...'),
              )
              .evaluate()
              .isEmpty &&
          _terminalBuffer(_projectionEngine(tester, parent)).contains(text);
    }, 'native projection contains $text');
  } on TestFailure {
    final labels = tester
        .widgetList<Text>(
          find.descendant(of: parent, matching: find.byType(Text)),
        )
        .map((widget) => widget.data)
        .whereType<String>()
        .join('\n');
    final views = _projectionView(parent).evaluate();
    final buffer = views.length == 1
        ? _terminalBuffer(_projectionEngine(tester, parent))
        : 'No unique projection';
    fail('Missing $text. Reader state:\n$labels\nEmulator:\n$buffer');
  }
}

extension on NormalProductFixture {
  Future<String> isolatedRuntime(PreparedNormalProduct prepared) async {
    final home = await Directory('${directory.path}/home').create();
    // Only the child host's ambient environment changes. The stock host and
    // Git AOT entrypoints, default-shell resolution and PTY remain unmodified.
    final launcher = File('${directory.path}/dartaotruntime');
    await launcher.writeAsString(
      '#!/bin/sh\n'
      'exec /usr/bin/env -i HOME=${_shellQuote(home.path)} '
      'SHELL=/bin/sh PATH=/usr/bin:/bin LANG=C.UTF-8 '
      '${_shellQuote(prepared.dartaotruntime)} "\$@"\n',
    );
    final chmod = await Process.run('chmod', ['700', launcher.path]);
    expect(chmod.exitCode, 0, reason: chmod.stderr.toString());
    return launcher.path;
  }
}

Future<void> _showConsole(WidgetTester tester) async {
  expect(tester.getSize(find.byType(WorkbenchConsole)).height, 0);
  expect(find.byTooltip('Hide console'), findsNothing);
  expect(find.byTooltip('Show console'), findsNothing);
  await terminalTap(
    tester,
    find.byKey(const ValueKey('command-palette-button')),
  );
  final toggle = find.widgetWithText(ListTile, 'Toggle Console');
  expect(tester.widget<ListTile>(toggle).enabled, isTrue);
  await terminalTap(tester, toggle);
  expect(find.byType(CommandPalette), findsNothing);
  expect(find.byTooltip('Hide console'), findsOneWidget);
}

Future<void> _newTerminal(WidgetTester tester) async {
  await terminalTap(tester, find.byTooltip('New console'));
  await terminalTap(tester, find.text('New Terminal'));
}

Finder _terminalTab(String title) => find.widgetWithText(TextButton, title);

Terminal _terminalEngine(WidgetTester tester) =>
    tester
            .widget<TerminalView>(find.byType(TerminalView))
            .terminal
            .buffer
            .terminal
        as Terminal;

Future<void> _terminalCommand(WidgetTester tester, String command) =>
    _terminalCommandIn(tester, find.byType(WorkbenchConsole), command);

Future<void> _terminalCommandIn(
  WidgetTester tester,
  Finder parent,
  String command,
) async {
  final view = _projectionView(parent);
  await terminalTap(tester, view);
  final context = tester.element(
    find.descendant(of: view, matching: find.byType(Scrollable)).last,
  );
  expect(Focus.of(context).hasFocus, isTrue);
  final messenger = tester.binding.defaultBinaryMessenger;
  final previous = messenger.allMessagesHandler;
  final channel = SystemChannels.platform;
  var reads = 0;
  messenger.allMessagesHandler = (name, handler, message) {
    if (name == channel.name && message != null) {
      final call = channel.codec.decodeMethodCall(message);
      if (call.method == 'Clipboard.getData') {
        expect(call.arguments, Clipboard.kTextPlain);
        reads++;
        return Future.value(
          channel.codec.encodeSuccessEnvelope({'text': '$command\n'}),
        );
      }
    }
    if (previous != null) return previous(name, handler, message);
    return handler != null
        ? handler(message)
        : messenger.delegate.send(name, message);
  };
  try {
    await (Actions.invoke(
          context,
          const PasteTextIntent(SelectionChangedCause.keyboard),
        )
        as Future<Object?>);
    expect(reads, 1);
  } finally {
    messenger.allMessagesHandler = previous;
  }
}

String _terminalBuffer(Terminal engine) {
  final text = StringBuffer();
  for (var i = 0; i < engine.buffer.height; i++) {
    final line = engine.buffer.lines[i];
    if (i > 0 && !line.isWrapped) text.writeln();
    text.write(line.getText().trimRight());
  }
  return text.toString();
}

Future<void> _terminalText(
  WidgetTester tester,
  Terminal engine,
  String marker,
) async {
  try {
    await terminalUntil(
      tester,
      () => _terminalBuffer(engine).split('\n').contains(marker),
      'shell output $marker',
    );
  } on TestFailure {
    fail('Missing $marker in emulator screen:\n${_terminalBuffer(engine)}');
  }
}

int _terminalPid(Terminal engine, String prefix) => int.parse(
  RegExp(
    '^${prefix}_PID=(\\d+)\$',
    multiLine: true,
  ).firstMatch(_terminalBuffer(engine))![1]!,
);

Future<int> _terminalParentPid(int pid) async {
  final stat = await File('/proc/$pid/stat').readAsString();
  return int.parse(stat.substring(stat.lastIndexOf(')') + 2).split(' ')[1]);
}

Future<void> _terminalReaped(WidgetTester tester, List<int> pids) =>
    terminalUntil(tester, () async {
      for (final pid in pids) {
        if (await Directory('/proc/$pid').exists()) return false;
      }
      return true;
    }, 'shell/helper reaped: $pids');

String _shellQuote(String value) => "'${value.replaceAll("'", "'\"'\"'")}'";
