@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:session_evaluator_backend/src/session_evaluation_summary.dart';
import 'package:session_evaluator_contract/session_evaluator_contract.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import '../../../tools/stock_frontend_descriptors.dart';
import '../../test/fixtures/command_output_process.dart'
    show captureBulk, captureEvidenceBlocks, captureMarker;
import '../../test/support/prepared_evaluation_handoff.dart';
import '../../test/support/project_provider.dart';
import '../../test/support/session_evaluator_fixture.dart';

void main() {
  final fixture = SessionEvaluatorFixture(
    repositoryRoot: Directory.current.parent,
    interaction: true,
  );
  setUpAll(fixture.prepare);
  setUp(fixture.setUpCase);

  test('exports source-valid padded ToolId and deep tool values from a '
      'normally retained failed Chat Run without writes', () async {
    Map<String, Object?> nested = {'value': 7};
    for (var depth = 0; depth < 80; depth++) {
      nested = {'nested': nested};
    }
    final toolId = ToolId(' \tdev.adele.test.evidence-tool\n ');
    final canonicalArguments = CanonicalToolArguments({'normalized': nested});
    final hostData = {'result': nested};
    await fixture.chat.appendUserMessage(
      fixture.session.id.value,
      'Retain deep tool values.',
    );
    final model = EvidenceModel(
      'Not reached after transport failure.',
      withTools: true,
    );
    final run = await fixture.createRun(
      fixture.session,
      'deep-tool-run',
      model,
      toolId: toolId,
      tool: EvidenceTool(
        canonicalArguments: canonicalArguments,
        hostData: hostData,
      ),
    );
    // Chat's reverse transport has a separate depth bound. The successful tool
    // outcome is journaled before that transport fails and the Run is retained.
    await expectLater(
      run.start(),
      throwsA(
        isA<PluginRemoteFailure>().having(
          (failure) => failure.code,
          'code',
          'internal_error',
        ),
      ),
    );
    expect(run.run.state, RunState.failed);
    expect(model.calls, 1);
    expect(
      fixture.runtime.store.runRecord(run.run.id)!.state,
      RunTerminalState.failed,
    );
    final before = inspectProject(fixture.source, projectSnapshot);
    final document = await fixture.collect(fixture.session);
    expect(document['identity'], {
      'session_id': fixture.session.id.value,
      'task_id': fixture.task.task.id.value,
      'project_id': fixture.project.id.value,
      'source_location': fixture.project.sourceLocation.toString(),
      'task_title': fixture.task.task.title,
      'strategy_id': chatStrategyId.value,
      'environment_id': fixture.task.environment.id.value,
      'environment_task_id': fixture.task.task.id.value,
      'environment_role': 'primary',
      'environment_provider_id': fixtureEnvironmentProvider.value,
    });
    final retained = jsonMaps(document['runs']).single;
    expect(retained['id'], run.run.id.value);
    expect(retained['session_id'], fixture.session.id.value);
    expect(retained['terminal_state'], 'failed');
    final evidence = jsonMap(retained['evidence']);
    expect(
      evidence,
      inspectProject(
        fixture.source,
        (database) => storedRunEvidence(database, run.run.id.value),
      ),
    );
    final tool = jsonMaps(evidence['tool_invocations']).single;
    expect(tool['tool_id'], toolId.value);
    expect(
      tool['canonical_arguments_json'],
      jsonEncode(canonicalArguments.snapshot),
    );
    final outcome = jsonMaps(evidence['tool_changes']).last;
    expect(outcome['tool_invocation_id'], tool['invocation_id']);
    expect(outcome['outcome_disposition'], 'success');
    expect(outcome['host_data_json'], jsonEncode(hostData));
    // Deep canonical arguments come from normalization, not the bounded proposal.
    expect(
      jsonMaps(evidence['model_outputs']).singleWhere(
        (row) => row['sequence'] == tool['proposal_sequence'],
      )['arguments_json'],
      jsonEncode({'value': 7}),
    );
    expect(jsonMap(document['coverage'])['status'], 'partial');
    expect(
      jsonMap(document['coverage'])['retained_session_evidence'],
      'complete_retained_evidence',
    );
    expect(inspectProject(fixture.source, projectSnapshot), before);
  });

  test('exports exact retained Chat and Run evidence, isolates Sessions, and '
      'does not retarget a retired generated route', () async {
    await fixture.chat.configureSession(
      fixture.session.id.value,
      fixtureInstructions,
    );
    await fixture.chat.appendUserMessage(
      fixture.session.id.value,
      '  First question.\n',
    );
    final first = await fixture.createRun(
      fixture.session,
      'z-first-run',
      EvidenceModel('First answer.', withTools: true),
    );
    await first.start();
    expect(first.run.state, RunState.completed);
    await fixture.chat.appendUserMessage(
      fixture.session.id.value,
      'Second question.',
    );
    final second = await fixture.createRun(
      fixture.session,
      'a-second-run',
      EvidenceModel('Second answer.'),
    );
    await second.start();
    expect(second.run.state, RunState.completed);
    await fixture.chat.setDraftRequest(
      fixture.session.id.value,
      'Unsubmitted draft is not Chat.',
    );

    final other = fixture.otherSession();
    await fixture.chat.appendUserMessage(
      other.id.value,
      'OTHER-SESSION-QUESTION',
    );
    final otherRun = await fixture.createRun(
      other,
      'other-run',
      EvidenceModel('OTHER-SESSION-ANSWER'),
    );
    await otherRun.start();
    final before = inspectProject(fixture.source, projectSnapshot);
    final document = await fixture.collect(fixture.session);
    expect(document['schema'], 'dev.adele.session-evidence.v2');
    expect(document['command_tools'], {
      'status': 'unavailable',
      'schema_version': null,
      'captures': <Object?>[],
    });
    expect(document['identity'], {
      'session_id': fixture.session.id.value,
      'task_id': fixture.task.task.id.value,
      'project_id': fixture.project.id.value,
      'source_location': fixture.project.sourceLocation.toString(),
      'task_title': fixture.task.task.title,
      'strategy_id': chatStrategyId.value,
      'environment_id': fixture.task.environment.id.value,
      'environment_task_id': fixture.task.task.id.value,
      'environment_role': 'primary',
      'environment_provider_id': fixtureEnvironmentProvider.value,
    });
    final conversation = jsonMap(document['conversation']);
    expect(conversation['status'], 'available');
    expect(conversation['configuration'], {
      'instructions': fixtureInstructions,
      'next_entry': 4,
    });
    expect(
      conversation['entries'],
      inspectProject(
        fixture.source,
        (database) => queryRows(
          database,
          'SELECT * FROM adele_chat_entries WHERE session_id = ? ORDER BY sequence',
          [fixture.session.id.value],
        ),
      ),
    );
    final entries = jsonMaps(conversation['entries']);
    expect(entries.map((row) => (row['role'], row['content'], row['run_id'])), [
      ('user', '  First question.\n', first.run.id.value),
      ('assistant', 'First answer.', null),
      ('user', 'Second question.', second.run.id.value),
      ('assistant', 'Second answer.', null),
    ]);
    final runs = jsonMaps(document['runs']);
    expect(runs.map((row) => row['id']), ['a-second-run', 'z-first-run']);
    for (final run in runs) {
      expect(run['session_id'], fixture.session.id.value);
      expect(run['terminal_state'], 'completed');
      expect(
        run['evidence'],
        inspectProject(
          fixture.source,
          (database) => storedRunEvidence(database, run['id']! as String),
        ),
      );
    }
    final evidence = jsonMap(runs.last['evidence']);
    final models = jsonMaps(evidence['model_invocations']);
    expect(models, hasLength(2));
    expect(models.first['usage_present'], 1);
    expect(models.first['input_tokens'], 0);
    expect(models.first['output_tokens'], isNull);
    expect(models.first['cache_read_tokens'], 0);
    expect(models.first['cache_write_tokens'], isNull);
    expect(models.last['usage_present'], 0);
    expect(models.last['input_tokens'], isNull);
    final tools = jsonMaps(evidence['tool_invocations']);
    expect(tools, hasLength(1));
    final outputs = jsonMaps(evidence['model_outputs']);
    final proposal = outputs.singleWhere(
      (row) => row['sequence'] == tools.single['proposal_sequence'],
    );
    expect(proposal['kind'], 'toolProposal');
    expect(
      proposal['model_invocation_id'],
      tools.single['model_invocation_id'],
    );
    expect(proposal['provider_call_id'], tools.single['provider_call_id']);
    expect(jsonDecode(tools.single['canonical_arguments_json']! as String), {
      'value': 7,
    });
    expect(
      jsonMaps(evidence['tool_changes']).last['outcome_disposition'],
      'success',
    );
    expect(jsonMaps(evidence['rejected_proposals']), hasLength(1));
    expect(
      outputs.singleWhere(
        (row) => row['kind'] == 'native',
      )['presentation_compact_text'],
      'Safe native summary',
    );
    final coverage = jsonMap(document['coverage']);
    expect(coverage['status'], 'partial');
    expect(coverage['retained_session_evidence'], 'complete_retained_evidence');
    expect(coverage['command_transcripts'], {
      'status': 'unavailable',
      'invocations_without_capture': <Object?>[],
    });
    expect(coverage['associated_runs_without_terminal_evidence'], isEmpty);
    expect(coverage['consistency'], 'independent_reads_not_atomic_snapshot');
    expect(coverage['run_order'], 'lexical_id_not_chronology');
    expect(coverage['exclusions'], isNotEmpty);
    expect(coverage['limitations'], isNotEmpty);

    final encoded = jsonEncode(document);
    expect(encoded, isNot(contains(opaque)));
    expect(encoded, isNot(contains('OTHER-SESSION')));
    expect(encoded, isNot(contains('Unsubmitted draft')));
    // The caller owns the export file; the production collector only streams.
    final export = File('${fixture.source.path}/caller-evidence.json');
    await export.writeAsString(encoded);
    expect(jsonDecode(await export.readAsString()), document);
    final isolated = await fixture.collect(other);
    expect(jsonMaps(isolated['runs']).single['id'], 'other-run');
    expect(
      jsonMaps(jsonMap(isolated['conversation'])['entries']),
      hasLength(2),
    );
    expect(inspectProject(fixture.source, projectSnapshot), before);

    final oldConnection = backendConnection(
      fixture.runtime.plugins,
      evaluatorPlugin,
    );
    await fixture.runtime.plugins.close();
    expect(oldConnection.isClosed, isTrue);
    await expectLater(
      fixture.collect(fixture.session),
      throwsA(isA<PluginConnectionClosed>()),
    );
    final replacement = ApplicationPluginBootstrap(
      fixture.runtime.registry,
      fixture.runtime.extensions,
      createInfrastructureServices: (connection) =>
          projectStorageServices(fixture.runtime.lifecycle, connection),
    );
    addTearDown(replacement.close);
    await fixture.start(replacement, fixture.evaluatorOnly);
    final newConnection = backendConnection(replacement, evaluatorPlugin);
    expect(newConnection, isNot(same(oldConnection)));
    expect(
      await readSessionEvidence(
        evaluatorClient(newConnection),
        fixture.session.id.value,
      ),
      document,
    );
    await expectLater(
      fixture.collect(fixture.session),
      throwsA(isA<PluginConnectionClosed>()),
    );
    expect(inspectProject(fixture.source, projectSnapshot), before);
  });

  test('distinguishes absent schema, uninitialized Chat, and valid empty Chat '
      'without initializing or mutating storage', () async {
    final absent = inspectProject(fixture.source, projectSnapshot);
    final unavailable = await fixture.collect(fixture.session);
    expect(unavailable['conversation'], {
      'status': 'unavailable',
      'configuration': null,
      'entries': <Object?>[],
    });
    expect(unavailable['runs'], isEmpty);
    expect(unavailable['command_tools'], {
      'status': 'unavailable',
      'schema_version': null,
      'captures': <Object?>[],
    });
    expect(
      jsonMap(unavailable['coverage'])['retained_session_evidence'],
      'partial',
    );
    expect(jsonMap(unavailable['coverage'])['command_transcripts'], {
      'status': 'unavailable',
      'invocations_without_capture': <Object?>[],
    });
    expect(inspectProject(fixture.source, projectSnapshot), absent);

    final other = fixture.otherSession();
    await fixture.chat.snapshot(other.id.value);
    final uninitialized = inspectProject(fixture.source, projectSnapshot);
    expect((await fixture.collect(fixture.session))['conversation'], {
      'status': 'uninitialized',
      'configuration': null,
      'entries': <Object?>[],
    });
    expect(inspectProject(fixture.source, projectSnapshot), uninitialized);

    final empty = await fixture.chat.snapshot(fixture.session.id.value);
    final initialized = inspectProject(fixture.source, projectSnapshot);
    expect((await fixture.collect(fixture.session))['conversation'], {
      'status': 'available',
      'configuration': {'instructions': empty.instructions, 'next_entry': 0},
      'entries': <Object?>[],
    });
    expect(inspectProject(fixture.source, projectSnapshot), initialized);
  });

  for (final waiting in [false, true]) {
    test('${waiting ? 'waiting' : 'unstarted'} Chat association is partial '
        'evidence, not a fabricated terminal Run', () async {
      await fixture.chat.appendUserMessage(
        fixture.session.id.value,
        'Pending question.',
      );
      final model = EvidenceModel('Not yet answered.', withTools: true);
      final run = await fixture.createRun(
        fixture.session,
        'pending-run',
        model,
        decision: ToolPolicyDecision.ask,
      );
      if (waiting) await run.start();
      expect(run.run.state, waiting ? RunState.waiting : RunState.created);
      expect(model.calls, waiting ? 1 : 0);
      expect(fixture.runtime.store.runRecord(run.run.id), isNull);
      final before = inspectProject(fixture.source, projectSnapshot);
      final document = await fixture.collect(fixture.session);
      expect(document['runs'], isEmpty);
      expect(
        jsonMaps(jsonMap(document['conversation'])['entries']).single['run_id'],
        'pending-run',
      );
      final coverage = jsonMap(document['coverage']);
      expect(coverage['status'], 'partial');
      expect(coverage['retained_session_evidence'], 'partial');
      expect(coverage['associated_runs_without_terminal_evidence'], [
        'pending-run',
      ]);
      expect(inspectProject(fixture.source, projectSnapshot), before);
      await run.close();
      expect(await fixture.collect(fixture.session), document);
      expect(inspectProject(fixture.source, projectSnapshot), before);
    });
  }

  test(
    'unsealed Run ownership rejects foreign Chat provenance without export',
    () async {
      final other = fixture.otherSession();
      await fixture.chat.appendUserMessage(
        other.id.value,
        'Foreign pending question.',
      );
      final run = await fixture.createRun(
        other,
        'foreign-unsealed',
        EvidenceModel('Not yet answered.', withTools: true),
        decision: ToolPolicyDecision.ask,
      );
      await run.start();
      expect(run.run.state, RunState.waiting);
      expect(fixture.runtime.store.runRecord(run.run.id), isNull);
      await fixture.chat.appendUserMessage(
        fixture.session.id.value,
        'Our question.',
      );
      inspectProject(
        fixture.source,
        (database) => database.execute(
          'UPDATE adele_chat_entries SET run_id = ? WHERE session_id = ?',
          [run.run.id.value, fixture.session.id.value],
        ),
        write: true,
      );
      final before = inspectProject(fixture.source, projectSnapshot);
      final emitted = <String>[];
      await expectLater(
        fixture.evaluator
            .collectSession(fixture.session.id.value)
            .forEach(emitted.add),
        throwsA(
          isA<SessionEvidenceFailure>().having(
            (failure) => failure.code,
            'code',
            'malformed_data',
          ),
        ),
      );
      expect(emitted, isEmpty);
      expect(inspectProject(fixture.source, projectSnapshot), before);
      expect((await fixture.collect(other))['runs'], isEmpty);
    },
  );

  test('keyset pagination retains over 1000 canonical messages and bounded '
      'stream chunks without truncation', () async {
    // These remain normal Chat writes, not synthetic successful evidence rows.
    final padding = 'x' * 1100;
    for (var index = 0; index < 1005; index++) {
      await fixture.chat.appendUserMessage(
        fixture.session.id.value,
        'message-$index $padding',
      );
    }
    final before = inspectProject(fixture.source, projectSnapshot);
    final chunks = await fixture.evaluator
        .collectSession(fixture.session.id.value)
        .toList();
    expect(chunks.length, greaterThan(1));
    expect(
      chunks,
      everyElement(
        predicate<String>(
          (chunk) => chunk.isNotEmpty && chunk.length <= 16 * 1024,
        ),
      ),
    );
    final document = await fixture.collect(fixture.session);
    expect(jsonDecode(chunks.join()), document);
    expect(utf8.encode(chunks.join()).length, greaterThan(1024 * 1024));
    final entries = jsonMaps(jsonMap(document['conversation'])['entries']);
    expect(entries, hasLength(1005));
    expect(
      entries.map((row) => row['sequence']),
      List.generate(1005, (i) => i),
    );
    expect(entries.last['content'], 'message-1004 $padding');
    expect(inspectProject(fixture.source, projectSnapshot), before);
  });

  test('real SQL corruption and query bounds cross generated transport as '
      'declared failures without partial exports or writes', () async {
    await fixture.chat.appendUserMessage(
      fixture.session.id.value,
      'Persist before corruption.',
    );
    final run = await fixture.createRun(
      fixture.session,
      'corruption-run',
      EvidenceModel('Retained.'),
    );
    await run.start();
    final foreignSession = fixture.otherSession();

    Future<void> failure(String code) async {
      final before = inspectProject(fixture.source, projectSnapshot);
      final emitted = <String>[];
      await expectLater(
        fixture.evaluator
            .collectSession(fixture.session.id.value)
            .forEach(emitted.add),
        throwsA(
          isA<SessionEvidenceFailure>().having(
            (failure) => failure.code,
            'code',
            code,
          ),
        ),
      );
      expect(emitted, isEmpty);
      expect(inspectProject(fixture.source, projectSnapshot), before);
    }

    final original = inspectProject(fixture.source, projectSnapshot);
    final validDocument = await fixture.collect(fixture.session);
    for (final (sql, invalidValue, originalValue, id) in [
      (
        'UPDATE adele_product_sessions SET strategy_id = ? WHERE id = ?',
        ' ${chatStrategyId.value} ',
        chatStrategyId.value,
        fixture.session.id.value,
      ),
      (
        'UPDATE adele_product_environments SET provider_id = ? WHERE id = ?',
        'invalid provider id',
        fixtureEnvironmentProvider.value,
        fixture.task.environment.id.value,
      ),
      (
        'UPDATE adele_execution_run_activity SET session_id = ? WHERE run_id = ?',
        foreignSession.id.value,
        fixture.session.id.value,
        run.run.id.value,
      ),
      (
        'UPDATE adele_execution_run_activity SET terminal_run_id = ? WHERE run_id = ?',
        null,
        run.run.id.value,
        run.run.id.value,
      ),
    ]) {
      inspectProject(
        fixture.source,
        (database) => database.execute(sql, [invalidValue, id]),
        write: true,
      );
      await failure('malformed_data');
      inspectProject(
        fixture.source,
        (database) => database.execute(sql, [originalValue, id]),
        write: true,
      );
      expect(await fixture.collect(fixture.session), validDocument);
      expect(inspectProject(fixture.source, projectSnapshot), original);
    }

    inspectProject(
      fixture.source,
      (database) => database.execute(
        "UPDATE adele_schema_versions SET version = 99 WHERE owner_id = ?",
        [chatPlugin],
      ),
      write: true,
    );
    await failure('incompatible_schema');
    inspectProject(
      fixture.source,
      (database) => database.execute(
        'UPDATE adele_schema_versions SET version = 1 WHERE owner_id = ?',
        [chatPlugin],
      ),
      write: true,
    );

    inspectProject(
      fixture.source,
      (database) => database.execute(
        'UPDATE adele_execution_model_invocations '
        "SET usage_provider_details_json = 'not-json' WHERE run_id = ?",
        [run.run.id.value],
      ),
      write: true,
    );
    await failure('malformed_data');
    inspectProject(
      fixture.source,
      (database) => database.execute(
        'UPDATE adele_execution_model_invocations '
        'SET usage_provider_details_json = NULL WHERE run_id = ?',
        [run.run.id.value],
      ),
      write: true,
    );

    inspectProject(
      fixture.source,
      (database) => database.execute(
        'UPDATE adele_chat_entries SET content = ? WHERE session_id = ? AND sequence = 0',
        ['x' * (1024 * 1024 + 1), fixture.session.id.value],
      ),
      write: true,
    );
    await failure('storage_query_failed');
    inspectProject(
      fixture.source,
      (database) => database.execute(
        'UPDATE adele_chat_entries SET content = ? WHERE session_id = ? AND sequence = 0',
        ['Persist before corruption.', fixture.session.id.value],
      ),
      write: true,
    );

    inspectProject(
      fixture.source,
      (database) => database.execute(
        'DELETE FROM adele_execution_run_activity WHERE run_id = ?',
        [run.run.id.value],
      ),
      write: true,
    );
    await failure('malformed_data');
    await expectLater(
      readSessionEvidence(fixture.evaluator, 'unknown-session'),
      throwsA(
        isA<SessionEvidenceFailure>().having(
          (failure) => failure.code,
          'code',
          'storage_query_failed',
        ),
      ),
    );
  });

  group('prepared evaluation handoff', () {
    final handoffFixture = PreparedEvaluationHandoff(fixture);
    setUp(handoffFixture.setUpCase);

    for (final outcome in [
      'success',
      'clipboard failure',
      'absent evaluator',
    ]) {
      final installed = outcome != 'absent evaluator';
      testWidgets(
        'ordinary application bootstrap $outcome preserves selected Session evidence and plugin ownership',
        (tester) async {
          handoffFixture.clipboardFails = outcome == 'clipboard failure';
          late Map<String, Object?> expected;
          late Directory root;
          await tester.runAsync(() async {
            await fixture.chat.appendUserMessage(
              fixture.session.id.value,
              'Application-selected Session evidence.',
            );
            final other = fixture.otherSession();
            await fixture.chat.appendUserMessage(
              other.id.value,
              'OTHER-APPLICATION-SESSION',
            );
            expected = await fixture.collect(fixture.session);
            root = await fixture.install('application-$outcome', [
              if (installed) evaluatorPlugin,
            ], browser: true);
          });
          final before = inspectProject(fixture.source, projectSnapshot);
          try {
            final native = await handoffFixture.mountApplication(
              tester,
              root,
              evaluatorInstalled: installed,
            );
            final evaluatorCommands = handoffFixture.commands.discover().where(
              (command) => command.id == exportSessionEvidenceCommandId,
            );
            expect(evaluatorCommands, hasLength(installed ? 1 : 0));
            expect(
              native.extensions.discover(taskBrowserContributions),
              hasLength(1),
            );
            expect(
              native.extensions.discover(mainContentContributions),
              isEmpty,
            );
            expect(native.extensions.discover(consoleContributions), isEmpty);
            await tester.runAsync(() async {
              await tester.tap(
                find.byKey(const ValueKey('command-palette-button')),
              );
              await tester.pumpAndSettle();
            });
            if (installed) {
              final installation = native.plugins.catalog!.installations
                  .singleWhere(
                    (entry) => entry.metadata.id.value == evaluatorPlugin,
                  );
              expect(installation.backendArtifactUri, isNotNull);
              expect(installation.frontend, isNotNull);
              expect(installation.frontend!.presentations, isEmpty);
              expect(installation.frontend!.extensions, hasLength(1));
              expect(
                native.plugins.backends.single.state,
                InstalledBackendState.active,
              );
              expect(
                native.plugins.backends.single.connection!.extensionExposures,
                isEmpty,
              );
              final command = evaluatorCommands.single;
              expect(
                command.binding.id.value,
                stockFrontendExtensionDescriptors[evaluatorPlugin]!
                    .single['extensionId'],
              );
              expect(command.availability, CommandAvailability.enabled);
              await tester.runAsync(() async {
                final completed = command.binding.value.availabilityChanges!
                    .firstWhere(
                      (_) =>
                          command.availability == CommandAvailability.enabled,
                    );
                await tester.tap(find.text('Prepare Evaluation Handoff...'));
                await tester.pumpAndSettle();
                expect(find.byType(AlertDialog), findsNothing);
                expect(find.text('Continue'), findsNothing);
                await completed.timeout(const Duration(seconds: 20));
              });
              await tester.pumpAndSettle();
              expect(
                find.text('The command could not be completed.'),
                findsNothing,
              );
              expect(handoffFixture.clipboard, hasLength(1));
              final handoff = handoffFixture.handoffs().single;
              expect(
                handoffFixture.evidence(handoff).readAsBytesSync(),
                utf8.encode(jsonEncode(expected)),
              );
              expect(
                handoffFixture.summary(handoff),
                summarizeSessionEvidence(expected),
              );
              expect(
                handoffFixture.readme(handoff),
                contains(fixture.session.id.value),
              );
              if (handoffFixture.clipboardFails) {
                handoffFixture.expectClipboardFailure(handoff);
              } else {
                handoffFixture.expectReady(handoff);
              }
              expect(handoffFixture.clipboard, hasLength(1));
              expect(find.byType(CommandPalette), findsNothing);
            } else {
              expect(native.plugins.backends, isEmpty);
              expect(
                native.plugins.catalog!.installations.map(
                  (entry) => entry.metadata.id.value,
                ),
                [browserPlugin],
              );
              expect(find.text('Prepare Evaluation Handoff...'), findsNothing);
              expect(
                () => handoffFixture.commands.resolve(
                  exportSessionEvidenceCommandId,
                ),
                throwsA(isA<CommandNotFound>()),
              );
              expect(fixture.outputRoot.existsSync(), isFalse);
              expect(handoffFixture.clipboard, isEmpty);
            }
            expect(handoffFixture.picker.calls, 0);
            expect(find.text('Copy README path'), findsNothing);
            expect(inspectProject(fixture.source, projectSnapshot), before);
          } finally {
            await handoffFixture.unmountApplication(tester);
          }
        },
      );
    }

    testWidgets(
      'palette exports a deterministic summary and exact v2 document from '
      'retained Chat/Run and full Command output without collecting a draft '
      'or changing storage',
      (tester) async {
        fixture.localState = Directory(
          '${fixture.localState.path}/with spaces # percent%',
        );
        fixture.outputRoot = Directory(
          '${fixture.localState.path}/evaluations',
        );
        final arguments = <String, Object?>{
          'program': fixture.aotRuntime,
          'arguments': ['${fixture.artifacts.path}/child.aot', 'export'],
          'workingDirectory': '',
          'timeoutSeconds': 30,
        };
        final model = EvidenceModel(
          'Exact retained answer.',
          withTools: true,
          commandArguments: arguments,
        );
        late Map<String, Object?> expected;
        late SessionOrchestrationRun denied;
        await tester.runAsync(() async {
          await fixture.chat.configureSession(
            fixture.session.id.value,
            fixtureInstructions,
          );
          await fixture.chat.appendUserMessage(
            fixture.session.id.value,
            '  Exact question.\n',
          );
          final beforeMaterialization = inspectProject(
            fixture.source,
            projectSnapshot,
          );
          expect(fixture.processes.shellDescriptions, 0);
          final catalog = await buildModelToolCatalogForSession(
            sessionId: fixture.session.id,
            environmentRuntime: fixture.runtime.lifecycle.environmentRuntime,
            extensions: fixture.runtime.extensions,
          );
          final command = catalog.materialize().byAlias('run_command')!;
          expect(command.modelDefinition.argumentsSchema['required'], [
            'program',
          ]);
          expect(
            (command.modelDefinition.argumentsSchema['properties']! as Map)
                .keys,
            unorderedEquals([
              'program',
              'arguments',
              'workingDirectory',
              'timeoutSeconds',
              'previewHeadLines',
              'previewTailLines',
            ]),
          );
          await expectLater(
            command.executable.validateAndNormalize({'shellCommand': 'exit 0'}),
            throwsA(isA<ToolArgumentValidationException>()),
          );
          expect(fixture.processes.shellDescriptions, 1);
          expect(fixture.processes.calls, 0);
          expect(
            inspectProject(fixture.source, projectSnapshot),
            beforeMaterialization,
          );
          final run = await fixture.createRun(
            fixture.session,
            'native-export-run',
            model,
            toolCatalog: catalog,
          );
          await run.start();
          expect(run.run.state, RunState.completed);
          final outcome = run.activity.snapshot.tools.single.outcome!;
          expect(outcome.disposition, ToolOutcomeDisposition.success);
          expect(outcome.hostData['exitCode'], 23);
          for (final stream in ['stdout', 'stderr']) {
            expect(outcome.hostData['${stream}Truncated'], isTrue);
            expect(
              outcome.hostData[stream]! as String,
              isNot(contains(captureMarker(stream, 'MIDDLE'))),
            );
          }
          await fixture.chat.appendUserMessage(
            fixture.session.id.value,
            'Deny the same command.',
          );
          denied = await fixture.createRun(
            fixture.session,
            'native-denied-run',
            EvidenceModel(
              'Denied without execution.',
              withTools: true,
              commandArguments: arguments,
            ),
            toolCatalog: catalog,
            decision: ToolPolicyDecision.deny,
          );
          await denied.start();
          expect(denied.run.state, RunState.completed);
          expect(
            denied.activity.snapshot.tools.single.changes.where(
              (change) => change.kind == ToolActivityKind.executionStarted,
            ),
            isEmpty,
          );
          expect(fixture.processes.calls, 1);
          await fixture.chat.setDraftRequest(
            fixture.session.id.value,
            'Unsubmitted private draft',
          );
          final other = fixture.otherSession();
          await fixture.chat.appendUserMessage(other.id.value, 'OTHER-SESSION');
          expected = await fixture.collect(fixture.session);
        });
        final before = inspectProject(fixture.source, projectSnapshot);
        handoffFixture.window.presentSession(fixture.session);
        await handoffFixture.mount(tester);
        await handoffFixture.openPalette(tester);
        expect(find.text('Prepare Evaluation Handoff...'), findsOneWidget);
        await tester.tap(find.text('Prepare Evaluation Handoff...'));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final command = await handoffFixture.paletteSelection;
          expect(command!.id, exportSessionEvidenceCommandId);
          handoffFixture.exporting = command.invoke();
        });
        await tester.pumpAndSettle();
        expect(find.byType(CommandPalette), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Continue'), findsNothing);
        expect(find.text('Copy README path'), findsNothing);
        expect(handoffFixture.picker.calls, 0);

        await handoffFixture.finish(tester);
        final handoff = handoffFixture.handoffs().single;
        final destination = handoffFixture.evidence(handoff);
        expect(
          destination.readAsBytesSync(),
          utf8.encode(jsonEncode(expected)),
        );
        final evaluation = handoffFixture.summary(handoff);
        expect(evaluation['schema'], sessionEvaluationSummarySchema);
        expect(
          evaluation['source_evidence_schema'],
          'dev.adele.session-evidence.v2',
        );
        expect(evaluation['session_id'], fixture.session.id.value);
        final runs = jsonMap(evaluation['runs']);
        expect(runs['exported_terminal'], 2);
        expect(runs['by_terminal_state'], {
          'completed': 2,
          'failed': 0,
          'cancelled': 0,
        });
        expect(runs['associated_without_terminal_evidence'], 0);
        final models = jsonMap(evaluation['models']);
        expect(models['invocations'], 4);
        expect(models['by_status'], {
          'completed': 4,
          'refused': 0,
          'incomplete': 0,
          'failed': 0,
          'no_terminal_record': 0,
        });
        expect(models['with_reported_usage'], 2);
        final usage = jsonMap(models['usage']);
        for (final field in ['input_tokens', 'cache_read_tokens']) {
          expect(usage[field], {
            'reported_total': 0,
            'contributing_invocations': 2,
            'denominator_invocations': 4,
            'coverage': 'partial',
          });
        }
        for (final field in ['output_tokens', 'cache_write_tokens']) {
          expect(usage[field], {
            'reported_total': null,
            'contributing_invocations': 0,
            'denominator_invocations': 4,
            'coverage': 'none',
          });
        }
        final commandSummary = jsonMap(evaluation['commands']);
        expect(commandSummary['storage_status'], 'available');
        expect(commandSummary['captures'], 1);
        expect(commandSummary['by_completeness'], {
          'complete': 1,
          'incomplete': 0,
          'unsealed_liveness_unknown': 0,
        });
        expect(commandSummary['by_terminal_provenance'], {
          'matched': 1,
          'terminal_evidence_unavailable': 0,
        });
        expect(commandSummary['known_nonzero_exits'], 1);
        expect(commandSummary['timeouts'], 0);
        expect(commandSummary['capture_failures'], 0);
        expect(commandSummary['unsealed'], 0);
        expect(commandSummary['invocations_without_capture'], {
          'total': 1,
          'by_execution': {'started': 0, 'not_executed': 1, 'not_observed': 0},
        });
        final instructions = handoffFixture.readme(handoff);
        expect(instructions, contains(fixture.session.id.value));
        expect(instructions, contains(fixture.task.task.id.value));
        expect(instructions, contains(fixture.project.id.value));
        expect(instructions, contains(fixture.task.environment.id.value));
        expect(instructions, contains(fixtureEnvironmentProvider.value));
        expect(instructions, contains('summary.json'));
        expect(instructions, contains('evidence.json'));
        expect(instructions, contains('## Evaluation Instructions'));
        expect(instructions.toLowerCase(), contains('unavailable'));
        expect(instructions, isNot(contains('Unsubmitted private draft')));
        expect(instructions, isNot(contains('OTHER-SESSION')));
        expect(expected['schema'], 'dev.adele.session-evidence.v2');
        expect(
          jsonMap(expected['coverage'])['status'],
          'complete_retained_evidence',
        );
        expect(
          jsonMap(expected['coverage'])['retained_session_evidence'],
          'complete_retained_evidence',
        );
        expect(jsonMap(expected['coverage'])['command_transcripts'], {
          'status': 'complete_retained_captures',
          'invocations_without_capture': [
            {
              'run_id': denied.run.id.value,
              'invocation_id': denied.activity.snapshot.tools.single.id.value,
              'execution': 'not_executed',
            },
          ],
        });
        final commands = jsonMap(expected['command_tools']);
        expect(commands['status'], 'available');
        expect(commands['schema_version'], 1);
        final capture = jsonMaps(commands['captures']).single;
        expect(
          capture['header'],
          inspectProject(
            fixture.source,
            (database) => queryRows(
              database,
              'SELECT * FROM adele_command_captures WHERE session_id = ?',
              [fixture.session.id.value],
            ).single,
          ),
        );
        expect(
          capture['chunks'],
          inspectProject(
            fixture.source,
            (database) => queryRows(
              database,
              'SELECT position, stream, text FROM adele_command_chunks WHERE run_id = ? AND invocation_id = ? ORDER BY position',
              [
                jsonMap(capture['header'])['run_id'],
                jsonMap(capture['header'])['invocation_id'],
              ],
            ),
          ),
        );
        expect(capture['completeness'], 'complete');
        expect(capture['terminal_provenance'], 'matched');
        expect(capture['consistency'], 'committed_high_water_snapshot');
        final chunks = jsonMaps(capture['chunks']);
        for (final stream in ['stdout', 'stderr']) {
          expect(
            chunks
                .where((chunk) => chunk['stream'] == stream)
                .map((chunk) => chunk['text'])
                .join(),
            captureBulk(stream, blocks: captureEvidenceBlocks),
          );
        }
        final encoded = destination.readAsStringSync();
        expect(encoded, isNot(contains(opaque)));
        expect(encoded, isNot(contains('OTHER-SESSION')));
        expect(encoded, isNot(contains('Unsubmitted private draft')));
        expect(model.calls, 2);
        expect(inspectProject(fixture.source, projectSnapshot), before);
        handoffFixture.expectReady(handoff);
        final readmeFile = File(
          '${handoff.absolute.path}${Platform.pathSeparator}README.md',
        );
        expect(readmeFile.isAbsolute, isTrue);
        expect(readmeFile.readAsStringSync(), instructions);
        expect(handoffFixture.clipboard.single.arguments, {
          'text': readmeFile.path,
        });
        expect(handoffFixture.picker.calls, 0);
      },
    );

    testWidgets('stock Git handoff uses the nonprimary Session Environment and '
        'nested source scope without changing Git or materializing a checkout', (
      tester,
    ) async {
      late Directory repository;
      late Directory gitSource;
      late Directory primaryRoot;
      late Directory selectedRoot;
      late AdeleRuntime gitRuntime;
      late TaskCreationResult created;
      late Environment additional;
      late Session selected;
      late Map<String, Object?> expected;
      late Map<String, Object?> beforeGit;
      late String primaryBaseline;
      late String selectedBaseline;

      Future<Map<String, Object?>> gitSnapshot() async => {
        'branches': await _git(repository, [
          'for-each-ref',
          '--format=%(refname) %(objectname)',
          'refs/heads',
        ]),
        'worktrees': await _git(repository, [
          'worktree',
          'list',
          '--porcelain',
        ]),
        for (final root in [repository, primaryRoot, selectedRoot])
          root.path: {
            'head': await _git(root, ['rev-parse', 'HEAD']),
            'branch': await _git(root, ['symbolic-ref', 'HEAD']),
            'status': await _git(root, ['status', '--porcelain=v1', '-z']),
            'staged': await _git(root, ['diff', '--cached', '--binary']),
            'unstaged': await _git(root, ['diff', '--binary']),
          },
        'primary_marker': File('${primaryRoot.path}/.git').readAsStringSync(),
        'selected_marker': File('${selectedRoot.path}/.git').readAsStringSync(),
        'selected_text': File(
          '${selectedRoot.path}/nested source/tracked.txt',
        ).readAsStringSync(),
        'untracked_text': File(
          '${selectedRoot.path}/nested source/new.txt',
        ).readAsStringSync(),
      };

      await tester.runAsync(() async {
        repository = await Directory(
          '${fixture.source.path}/repository',
        ).create();
        gitSource = await Directory(
          '${repository.path}/nested source',
        ).create();
        await File('${gitSource.path}/tracked.txt').writeAsString('Baseline\n');
        await File('${repository.path}/outside.txt').writeAsString('Outside\n');
        await _git(repository, ['init', '--initial-branch=main']);
        await _git(repository, ['add', '.']);
        await _git(repository, ['commit', '-m', 'Handoff fixture baseline']);
        primaryBaseline = (await _git(repository, [
          'rev-parse',
          'HEAD',
        ])).trim();

        final establishing = AdeleRuntime(
          ids: MonotonicProductIdSource(seed: 'git-handoff'),
          localStateRoot: () => fixture.localState.path,
        );
        addTearDown(establishing.close);
        final projectProvider = TestProjectProvider(establishing.registry);
        addTearDown(projectProvider.close);
        await fixture.start(establishing.plugins, fixture.gitInstallations);
        final opened = await establishing.lifecycle.openProject(
          sourceLocation: gitSource.uri,
          provider: establishing.lifecycle.resolveProjectProvider(
            testProjectProviderId,
          ),
        );
        created = await establishing.lifecycle.createTask(
          projectId: opened.id,
          title: 'Real Git handoff Task',
          providerId: ProviderId('dev.adele.environment.git-worktree'),
        );
        primaryRoot = Directory.fromUri(
          gitSource.uri.resolve(
            created.environment.providerState!['worktreeRelativePath']!
                as String,
          ),
        );
        await _git(repository, [
          'commit',
          '--allow-empty',
          '-m',
          'Independent additional baseline',
        ]);
        selectedBaseline = (await _git(repository, [
          'rev-parse',
          'HEAD',
        ])).trim();
        expect(selectedBaseline, isNot(primaryBaseline));
        final binding = establishing.registry.resolve(
          environmentProviderCapability,
        );
        final provider = GeneratedEnvironmentProvider(
          providerId: binding.provider.id,
          service: EnvironmentProviderServiceClient(binding.requestChannel),
        );
        final value = Environment(
          id: EnvironmentId('additional-handoff'),
          taskId: created.task.id,
          role: EnvironmentRole.additional,
          providerId: binding.provider.id,
          providerState: null,
        );
        final established = await provider.establish(
          LocalEnvironment(project: opened, task: created.task, value: value),
        );
        additional = Environment(
          id: value.id,
          taskId: value.taskId,
          role: value.role,
          providerId: value.providerId,
          providerState: established.providerState,
        );
        // There is no public additional-Environment creation lifecycle yet.
        // Retain its core row and returned initial inserts atomically, then load
        // the normal durable graph. Do not reenroll from HEAD or provider state.
        final initial = established.initialState!;
        final owner = establishing.lifecycle.captureEstablishmentOwner!(
          binding,
        )!;
        establishing.lifecycle
            .existingDatabaseForProject(opened)!
            .ensurePluginSchema(owner.pluginId.value, [
              initial.schema!,
            ], definitionsOnly: true);
        owner.validate();
        inspectProject(gitSource, (database) {
          database.execute('BEGIN');
          try {
            database.execute(
              'INSERT INTO adele_product_environments '
              '(id, task_id, role, provider_id, provider_state_json) '
              'VALUES (?, ?, ?, ?, ?)',
              [
                additional.id.value,
                additional.taskId.value,
                additional.role.name,
                additional.providerId.value,
                jsonEncode(additional.providerState),
              ],
            );
            for (final insert in initial.inserts) {
              final value = insert.toRelationalStatement();
              final statement = database.prepare(value.sql);
              try {
                statement.executeWith(
                  StatementParameters.named(value.parameters),
                );
                expect(database.updatedRows, value.expectedRows);
              } finally {
                statement.close();
              }
            }
            database.execute('COMMIT');
          } catch (_) {
            database.execute('ROLLBACK');
            rethrow;
          }
          final anchors = database.select(
            'SELECT environment_id, baseline_commit FROM adele_git_task_anchors',
          );
          expect(
            {
              for (final row in anchors)
                row['environment_id']: row['baseline_commit'],
            },
            {
              created.environment.id.value: primaryBaseline,
              additional.id.value: selectedBaseline,
            },
          );
        }, write: true);
        for (final environment in [created.environment, additional]) {
          expect(environment.providerState!['schemaVersion'], 2);
          expect(environment.providerState, isNot(contains('baselineCommit')));
        }
        selectedRoot = Directory.fromUri(
          gitSource.uri.resolve(
            additional.providerState!['worktreeRelativePath']! as String,
          ),
        );
        await _git(selectedRoot, [
          'commit',
          '--allow-empty',
          '-m',
          'Selected Environment progress',
        ]);
        final tracked = File('${selectedRoot.path}/nested source/tracked.txt');
        await tracked.writeAsString('Staged\n');
        await _git(selectedRoot, ['add', 'nested source/tracked.txt']);
        await tracked.writeAsString('Working\n');
        await File(
          '${selectedRoot.path}/nested source/new.txt',
        ).writeAsString('Untracked\n');
        await establishing.close();

        gitRuntime = AdeleRuntime(
          localStateRoot: () => fixture.localState.path,
        );
        addTearDown(gitRuntime.close);
        final freshProvider = TestProjectProvider(gitRuntime.registry);
        addTearDown(freshProvider.close);
        await fixture.start(gitRuntime.plugins, fixture.gitInstallations);
        await gitRuntime.lifecycle.openProject(
          sourceLocation: gitSource.uri,
          provider: gitRuntime.lifecycle.resolveProjectProvider(
            testProjectProviderId,
          ),
        );
        selected = gitRuntime.lifecycle.createSession(
          taskId: created.task.id,
          strategyId: chatStrategyId,
          environmentId: additional.id,
        );
        final connection = backendConnection(gitRuntime.plugins, chatPlugin);
        final gitChat = ChatSessionServiceClient(
          connection.channelFor(
            connection.defaultConfigurationContext,
            chatSessionServiceId,
          ),
        );
        await gitChat.appendUserMessage(
          selected.id.value,
          'Inspect this exact checkout.',
        );
        expected = await readSessionEvidence(
          evaluatorClient(
            backendConnection(gitRuntime.plugins, evaluatorPlugin),
          ),
          selected.id.value,
        );
        beforeGit = await gitSnapshot();
      });
      final beforeStorage = inspectProject(gitSource, projectSnapshot);
      handoffFixture.window.presentSession(selected);
      await handoffFixture.mount(tester, owner: gitRuntime);
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);

      final handoff = handoffFixture.handoffs().single;
      expect(
        handoffFixture.evidence(handoff).readAsBytesSync(),
        utf8.encode(jsonEncode(expected)),
      );
      final evaluation = handoffFixture.summary(handoff);
      expect(evaluation['session_id'], selected.id.value);
      expect(jsonMap(evaluation['runs'])['exported_terminal'], 0);
      expect(jsonMap(evaluation['models'])['invocations'], 0);
      expect(jsonMap(evaluation['commands'])['storage_status'], 'unavailable');
      expect(jsonMap(evaluation['commands'])['captures'], 0);
      expect(
        jsonMap(expected['identity'])['environment_id'],
        additional.id.value,
      );
      expect(jsonMap(expected['identity'])['environment_role'], 'additional');
      final instructions = handoffFixture.readme(handoff);
      for (final value in [
        selected.id.value,
        created.task.id.value,
        additional.id.value,
        selectedRoot.path,
        '${selectedRoot.path}/nested source',
        selectedBaseline,
        additional.providerState!['branch']! as String,
      ]) {
        expect(instructions, contains(value));
      }
      expect(
        instructions,
        contains('Source-relative scope: `"nested source"`'),
      );
      expect(instructions, contains(':(top,literal)nested source'));
      expect(instructions, isNot(contains(primaryRoot.path)));
      expect(instructions, isNot(contains(primaryBaseline)));
      expect(
        instructions.toLowerCase(),
        isNot(contains('metadata unavailable')),
      );
      for (final environment in [created.environment, additional]) {
        expect(
          gitRuntime.lifecycle.environmentRuntime.currentMaterialization(
            environment.id,
          ),
          isNull,
        );
      }
      expect(inspectProject(gitSource, projectSnapshot), beforeStorage);
      await tester.runAsync(() async {
        expect(await gitSnapshot(), beforeGit);
        expect(
          (await _git(selectedRoot, ['rev-parse', 'HEAD'])).trim(),
          isNot(selectedBaseline),
        );
      });
      handoffFixture.expectReady(handoff);
    });

    testWidgets('exports partial evidence without completing a waiting Run', (
      tester,
    ) async {
      final model = EvidenceModel('Not yet answered.', withTools: true);
      late SessionOrchestrationRun run;
      late Map<String, Object?> expected;
      await tester.runAsync(() async {
        await fixture.chat.appendUserMessage(
          fixture.session.id.value,
          'Pending question.',
        );
        run = await fixture.createRun(
          fixture.session,
          'native-pending-run',
          model,
          decision: ToolPolicyDecision.ask,
        );
        await run.start();
        expected = await fixture.collect(fixture.session);
      });
      final before = inspectProject(fixture.source, projectSnapshot);
      handoffFixture.window.presentSession(fixture.session);
      await handoffFixture.mount(tester);
      await handoffFixture.invoke(tester);
      await handoffFixture.finish(tester);
      final handoff = handoffFixture.handoffs().single;
      final destination = handoffFixture.evidence(handoff);
      expect(destination.readAsBytesSync(), utf8.encode(jsonEncode(expected)));
      final document = jsonMap(jsonDecode(destination.readAsStringSync()));
      expect(document, expected);
      expect(document['runs'], isEmpty);
      expect(jsonMap(document['coverage'])['status'], 'partial');
      expect(
        jsonMap(
          document['coverage'],
        )['associated_runs_without_terminal_evidence'],
        ['native-pending-run'],
      );
      final evaluation = handoffFixture.summary(handoff);
      expect(evaluation['session_id'], fixture.session.id.value);
      final runs = jsonMap(evaluation['runs']);
      expect(runs['exported_terminal'], 0);
      expect(runs['associated_without_terminal_evidence'], 1);
      final models = jsonMap(evaluation['models']);
      expect(models['invocations'], 0);
      expect(models['with_reported_usage'], 0);
      for (final usage in jsonMap(models['usage']).values) {
        expect(usage, {
          'reported_total': null,
          'contributing_invocations': 0,
          'denominator_invocations': 0,
          'coverage': 'none',
        });
      }
      expect(jsonMap(evaluation['commands'])['storage_status'], 'unavailable');
      expect(jsonMap(evaluation['commands'])['captures'], 0);
      expect(run.run.state, RunState.waiting);
      expect(fixture.runtime.store.runRecord(run.run.id), isNull);
      expect(model.calls, 1);
      expect(inspectProject(fixture.source, projectSnapshot), before);
      handoffFixture.expectReady(handoff);
    });

    testWidgets('startup and retirement refresh the open palette without '
        'duplicating or retargeting a Command', (tester) async {
      final fresh = await handoffFixture.reopenRuntime(tester);
      await tester.runAsync(
        () => fixture.start(fresh.plugins, fixture.installations),
      );
      await handoffFixture.mount(tester, owner: fresh);
      await handoffFixture.openPalette(tester);
      await tester.pumpAndSettle();
      final command = handoffFixture.commands.resolve(
        exportSessionEvidenceCommandId,
      );
      expect(command.availability, CommandAvailability.enabled);
      expect(fresh.extensions.discover(commandContributions), hasLength(1));
      expect(find.text('Prepare Evaluation Handoff...'), findsOneWidget);

      await tester.runAsync(() async {
        final retired = fresh.plugins.changes.firstWhere(
          (_) =>
              fresh.plugins.backends
                  .singleWhere(
                    (item) => item.installation.metadata.id.value == chatPlugin,
                  )
                  .state ==
              InstalledBackendState.terminated,
        );
        await backendConnection(fresh.plugins, chatPlugin).close();
        await retired.timeout(const Duration(seconds: 10));
      });
      await tester.pumpAndSettle();
      expect(fresh.extensions.discover(commandContributions), hasLength(1));
      expect(
        handoffFixture.commands
            .resolve(exportSessionEvidenceCommandId)
            .binding
            .isSameRegistration(command.binding),
        isTrue,
      );
      expect(find.text('Prepare Evaluation Handoff...'), findsOneWidget);
      await tester.runAsync(fresh.plugins.close);
      await tester.pumpAndSettle();
      expect(find.byType(CommandPalette), findsOneWidget);
      expect(find.text('Prepare Evaluation Handoff...'), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, 'Prepare Evaluation Handoff...'),
            )
            .enabled,
        isFalse,
      );
      expect(fresh.extensions.discover(commandContributions), hasLength(1));
      expect(command.availability, CommandAvailability.disabled);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      await tester.runAsync(handoffFixture.frontends.close);
      expect(fresh.extensions.discover(commandContributions), isEmpty);
      final replacement = ApplicationFrontendBootstrap(
        extensions: fresh.extensions,
        backends: fresh.plugins,
        sessionContext: handoffFixture.window.context,
        loadSettings: (catalog) async =>
            PreparedSettingsSnapshot.resolve(catalog),
      );
      addTearDown(replacement.close);
      await tester.runAsync(() => replacement.start(fresh.plugins.catalog!));
      final newCommand = handoffFixture.commands.resolve(
        exportSessionEvidenceCommandId,
      );
      expect(newCommand.binding.isSameRegistration(command.binding), isFalse);
      expect(newCommand.availability, CommandAvailability.disabled);
      await expectLater(
        command.invoke(),
        throwsA(isA<StaleExtensionBinding>()),
      );
      expect(tester.takeException(), isNull);
    });
  });
}

Future<String> _git(Directory directory, List<String> arguments) async {
  final result = await Process.run('git', [
    '--no-optional-locks',
    '-c',
    'user.name=ADELE Test',
    '-c',
    'user.email=adele-test@example.invalid',
    '-c',
    'commit.gpgsign=false',
    ...arguments,
  ], workingDirectory: directory.path);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return result.stdout as String;
}
