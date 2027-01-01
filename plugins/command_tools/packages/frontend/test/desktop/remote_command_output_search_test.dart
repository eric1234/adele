@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/model_provider_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../../app/test/support/remote_command_fixture.dart';
import '../../../../../../app/test/support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture(const [
    RemoteToolBackend.command,
    RemoteToolBackend.git,
  ], repository: Directory.current.parent.parent.parent.parent);
  setUpAll(remote.prepare);
  setUp(() async {
    await startSelectedShellHost(remote);
  });

  test(
    'real Command AOT recovers an omitted diagnostic through model-facing search continuations without rerunning',
    () async {
      final fixture = await createCommandFixture(remote);
      final captured = await captureDiagnosticOutput(
        fixture.tools,
        fixture.process,
        fixture.worktree,
      );
      expect(captured.output.length, greaterThan(8192));
      expect(
        captured.outcome.modelContent,
        isNot(contains(retainedOutputDiagnostic)),
      );
      expect(captured.outcome.hostData['stdoutTruncated'], isTrue);
      expect(
        captured.outcome.hostData['stdout'],
        isNot(contains(retainedOutputDiagnostic)),
      );
      expect(captured.outcome.hostData['captureState'], 'complete');
      expect(captured.outcome.hostData['exitCode'], 7);
      expect(fixture.process.opens, 1);

      final reference = commandOutputReference(captured.outcome.modelContent);
      expect(reference, {
        'runId': captured.invocation.context.runId.value,
        'toolInvocationId': captured.invocation.id.value,
      });
      final before = await commandOutputSnapshot(
        fixture.command.connection,
        fixture.process.sessionId,
        reference,
      );
      expect(
        (before['chunks']! as List<Map<String, Object?>>)
            .map((chunk) => chunk['text'])
            .join(),
        captured.output,
      );

      // This peer sees the actual provider request, not ToolOutcome.hostData.
      final peer = _OutputSearchModel();
      final model = ModelProviderCapabilityAdapter(
        _outputSearchModelBinding(peer),
        selectedModel: 'scripted-output-search',
      );
      final input = <SemanticModelInputItem>[
        SemanticToolProposalInput(proposal: captured.invocation.proposal),
        SemanticToolOutcomeInput(
          providerCallId: captured.invocation.proposal.providerCallId,
          outcome: captured.outcome,
        ),
      ];
      final run = AgentRun(
        id: RunId('model-output-search-run'),
        sessionId: fixture.process.sessionId,
      )..start();
      final invocations = <ToolInvocationId>[];
      String? answer;
      String? expectedCursor;
      for (var turn = 0; turn < 4; turn++) {
        final events = await model
            .invoke(
              SemanticModelRequest(
                invocationId: ModelInvocationId('output-search-model-$turn'),
                context: InferenceContextSnapshot.fromStrategy(
                  StrategyInferenceMaterial(input: input),
                ),
                tools: fixture.tools,
              ),
            )
            .toList()
            .timeout(remoteToolBound);
        expect(events.last, isA<ModelInvocationSettledEvent>());
        final item = events.whereType<ModelOutputItemCompleted>().single.item;
        if (item is ModelTextOutput) {
          answer = item.content;
          break;
        }
        final proposal = (item as ModelToolProposalOutput).proposal;
        expect(proposal.alias, 'search_command_output');
        expect(proposal.arguments['cursor'], expectedCursor);
        final result = await searchCommandOutput(
          fixture.tools,
          run,
          proposal.arguments,
          proposal: proposal,
        );
        invocations.add(result.invocation.id);
        expect(result.outcome.disposition, ToolOutcomeDisposition.success);
        final body = commandOutputJson(result.outcome.modelContent);
        expectedCursor = body['cursor'] as String?;
        expect(body['captureState'], 'complete');
        expect(body['termination'], 'exited');
        expect(body['exitCode'], 7);
        expect(body['committedOutputOnly'], isFalse);
        expect(body['contextIncomplete'], isFalse);
        expect(body['cursorTooLarge'], isFalse);
        if (turn < 2) {
          final lines = _lines(body).toList();
          expect(body['stop'], 'matchLimit');
          expect(body['reachedEnd'], isFalse);
          expect(body['exhaustive'], isFalse);
          expect(body['continuation'], 'available');
          expect(body['cursor'], isA<String>());
          expect(lines.take(3).map((line) => line['text']), [
            'context before ${turn + 1}',
            '$retainedOutputDiagnostic ${turn + 1}',
            'context after ${turn + 1}',
          ]);
          expect(lines.map((line) => line['lineNumber']), [
            for (var line = 81 + turn * 4; line <= 86 + turn * 4; line++) line,
          ]);
          if (turn == 0) {
            expect(lines.last['text'], '$retainedOutputDiagnostic 2');
          }
          expect(lines.map((line) => line['kind']), [
            'context',
            'hit',
            ...List.filled(4, 'context'),
          ]);
          for (final line in lines) {
            expect(line['stream'], 'stdout');
            if (line['kind'] == 'hit') {
              expect(line['details?'], {
                'matchStart': 0,
                'matchEnd': retainedOutputDiagnostic.length,
              });
            } else {
              expect(line, isNot(contains('details?')));
            }
          }
        } else {
          expect(body['lines'], const <String, Object?>{});
          expect(body, isNot(contains('lineFields')));
          expect(body['stop'], 'end');
          expect(body['reachedEnd'], isTrue);
          expect(body['exhaustive'], isTrue);
          expect(body['continuation'], 'none');
          expect(body['cursor'], isNull);
        }
        input.add(SemanticToolProposalInput(proposal: proposal));
        input.add(
          SemanticToolOutcomeInput(
            providerCallId: proposal.providerCallId,
            outcome: result.outcome,
          ),
        );
        expect(fixture.process.opens, 1);
      }
      expect(
        answer,
        'Recovered: $retainedOutputDiagnostic 1; $retainedOutputDiagnostic 2',
      );
      expect(peer.calls, 4);
      expect(peer.reference, reference);
      expect(invocations.toSet(), hasLength(3));
      run.complete();
      expect(
        await commandOutputSnapshot(
          fixture.command.connection,
          fixture.process.sessionId,
          reference,
        ),
        before,
        reason:
            'Search must not alter retained text, metadata, or capture state.',
      );
      expect(fixture.process.opens, 1);
      expect(fixture.process.requested, [
        AuthorizedEnvironmentProcessFacet,
        AuthorizedEnvironmentShellDescriptionFacet,
        AuthorizedEnvironmentShellFacet,
      ]);
    },
    skip: !Platform.isLinux ? 'Foreground execution is Linux-only.' : false,
  );
}

Iterable<Map<String, Object?>> _lines(Map<String, Object?> result) sync* {
  final groups = result['lines']! as Map<String, Object?>;
  for (final group in groups.entries) {
    final fields = (result['lineFields']! as List).cast<String>();
    for (final row in (group.value! as List).cast<List<Object?>>()) {
      yield {
        'stream': group.key,
        ...Map<String, Object?>.fromIterables(fields.take(row.length), row),
      };
    }
  }
}

ProviderBinding _outputSearchModelBinding(AdeleStreamChannel channel) {
  final registry = CapabilityRegistry();
  registry.register(
    provider: ProviderDescriptor(
      id: ProviderId('dev.adele.test.output-search-model'),
      capability: modelProviderCapability,
      pluginId: 'dev.adele.test.output-search-model',
      displayName: 'Scripted retained-output search',
      serviceId: modelProviderServiceId,
    ),
    endpoint: AdeleRequestChannelEndpoint(
      channel: channel,
      serviceId: modelProviderServiceId,
      isAvailable: () => true,
    ),
  );
  return registry.resolve(modelProviderCapability);
}

final class _OutputSearchModel implements AdeleStreamChannel {
  int calls = 0;
  late Map<String, Object?> reference;
  final matches = <String>[];

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) =>
      throw StateError('Model invocation requires streaming.');

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) async* {
    expect(method, modelProviderServiceInvokeId);
    calls++;
    final request = payload['request']! as Map<String, Object?>;
    final outcomes = (request['input']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .where((item) => item['kind'] == 'toolOutcome')
        .map((item) => item['toolOutcome']! as Map<String, Object?>)
        .toList();
    for (final outcome in outcomes) {
      expect(outcome.keys, unorderedEquals(['callId', 'status', 'content']));
      expect(outcome['status'], 'success');
    }
    String? cursor;
    var finished = false;
    if (calls == 1) {
      expect(outcomes, hasLength(1));
      final content = outcomes.single['content']! as String;
      expect(content, isNot(contains(retainedOutputDiagnostic)));
      reference = commandOutputReference(content);
    } else {
      final result = commandOutputJson(outcomes.last['content']! as String);
      expect(result['runId'], reference['runId']);
      expect(result['toolInvocationId'], reference['toolInvocationId']);
      for (final line in _lines(result)) {
        if (line['kind'] == 'hit') matches.add(line['text']! as String);
      }
      cursor = result['cursor'] as String?;
      finished = result['exhaustive'] == true;
      expect(finished || cursor != null, isTrue);
    }
    yield {
      'kind': 'output',
      'observation': null,
      'terminal': null,
      'output': {
        'kind': finished ? 'text' : 'toolProposal',
        'itemId': null,
        'nativeMetadata': null,
        'nativePresentation': null,
        'text': finished ? 'Recovered: ${matches.join('; ')}' : null,
        'toolProposal': finished
            ? null
            : {
                'callId': 'scripted-output-search-$calls',
                'name': 'search_command_output',
                'arguments': {
                  ...reference,
                  'pattern': retainedOutputDiagnostic,
                  'before': 1,
                  'after': 4,
                  'maxMatches': 1,
                  'cursor': ?cursor,
                },
              },
      },
    };
    yield {
      'kind': 'terminal',
      'observation': null,
      'output': null,
      'terminal': {
        'settlement': 'completed',
        'incompleteReason': null,
        'failure': null,
        'providerStopReason': 'stop',
        'usage': null,
        'effectiveModel': 'scripted-output-search',
        'responseId': null,
        'requestId': null,
        'nativeState': null,
        'affinityState': null,
        'replayScope': null,
      },
    };
  }
}
