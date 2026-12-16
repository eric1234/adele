import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

import 'orchestration_test_lifecycle.dart';

final class HostedChatBatchFixture {
  HostedChatBatchFixture._(
    this.session,
    this.strategy,
    this.catalog,
    this.executable,
    this.model,
  );

  static Future<HostedChatBatchFixture> create({
    Map<int, ToolPolicyDecision> decisions = const <int, ToolPolicyDecision>{},
    int? failedStep,
    bool invalidSecondProposal = false,
    bool unknownAlias = false,
    int proposalCount = 3,
    int maxModelInvocations = 8,
    ModelSettlement settlement = ModelSettlement.completed,
    Object? modelFailure,
    BatchInfrastructureFailure? infrastructureFailure,
  }) async {
    final HostedChatBatchExecutable executable = HostedChatBatchExecutable(
      failedStep,
      infrastructureFailure,
    );
    final ToolCatalog catalog = ToolCatalog();
    for (int step = 1; step <= 3; step++) {
      catalog.register(
        ToolRegistration(
          definition: ToolDefinition(
            id: ToolId('batch.tool.$step'),
            description: 'Step $step.',
          ),
          modelDefinition: ModelToolDefinition(
            alias: 'step_$step',
            description: 'Step $step.',
            argumentsSchema: const <String, Object?>{},
          ),
          executable: executable,
        ),
      );
    }
    final ModelNativeEnvelope metadata = ModelNativeEnvelope(
      kind: 'fixture',
      compatibility: const <String, Object?>{},
      data: const <String, Object?>{'retained': true},
    );
    final HostedChatBatchModel model = HostedChatBatchModel(
      executable,
      <ModelOutputItem>[
        if (proposalCount == 0) ModelTextOutput('Complete.'),
        for (int step = 1; step <= proposalCount; step++) ...<ModelOutputItem>[
          if (step == 1 || step == 3)
            ModelNativeOutput(
              providerItemId: 'native-$step',
              providerNativeMetadata: metadata,
            ),
          ModelToolProposalOutput(
            ProviderToolProposal(
              providerCallId: 'call-$step',
              alias: invalidSecondProposal && unknownAlias && step == 2
                  ? 'unknown'
                  : 'step_$step',
              arguments: <String, Object?>{
                'step': step,
                if (invalidSecondProposal && !unknownAlias && step == 2)
                  'invalid': true,
              },
            ),
            providerItemId: 'item-$step',
            providerNativeMetadata: metadata,
          ),
          if (step == 1)
            ModelTextOutput(
              'Between proposals.',
              providerItemId: 'text-1',
              providerNativeMetadata: metadata,
            ),
        ],
      ],
      settlement: settlement,
      failure: modelFailure,
    );
    final ExtensionRegistry extensions = ExtensionRegistry();
    final ChatStrategyPlugin chat = ChatStrategyPlugin();
    addTearDown(chat.activate(extensions).close);
    final OrchestrationTestLifecycle topology =
        await OrchestrationTestLifecycle.create(
          extensions,
          SessionId('batch-session'),
        );
    final Session productSession = topology.createSession(chatStrategyId);
    final ChatSessionState session = chat.sessions.obtain(productSession.id)
      ..appendUserMessage('Perform steps.');
    final SessionOrchestrationRun strategy =
        await createSessionOrchestrationRun(
          maxModelInvocations: maxModelInvocations,
          lifecycle: topology.lifecycle,
          contextComposer: InferenceContextComposer(extensions),
          sessionId: productSession.id,
          runId: RunId('batch-run'),
          model: model,
          toolCatalog: catalog,
          policy: _BatchPolicy(decisions, infrastructureFailure),
        );
    addTearDown(strategy.close);
    return HostedChatBatchFixture._(
      session,
      strategy,
      catalog,
      executable,
      model,
    );
  }

  final ChatSessionState session;
  AgentRun get run => strategy.run;
  final ToolCatalog catalog;
  final HostedChatBatchExecutable executable;
  final HostedChatBatchModel model;
  final SessionOrchestrationRun strategy;

  Iterable<ExecutionEvent> get events =>
      run.journal.records.map((ExecutionEventRecord record) => record.event);
  List<SemanticToolOutcomeInput> get outcomes =>
      model.requests.last.input.whereType<SemanticToolOutcomeInput>().toList();

  void removeTools() {
    for (int step = 1; step <= 3; step++) {
      catalog.remove(ToolId('batch.tool.$step'));
    }
  }

  Future<void> resolveApproval(bool approved) {
    final ToolApprovalInterruption interruption =
        run.interruptions.values.single as ToolApprovalInterruption;
    return strategy.resolveApproval(
      ToolApprovalResolution(
        interruptionId: interruption.id,
        toolInvocationId: interruption.toolInvocationId,
        approved: approved,
      ),
    );
  }
}

final class HostedChatBatchModel implements ModelPort {
  HostedChatBatchModel(
    this.executable,
    this.output, {
    required this.settlement,
    this.failure,
  });

  final HostedChatBatchExecutable executable;
  final List<ModelOutputItem> output;
  List<ModelOutputItem>? secondOutput;
  final ModelSettlement settlement;
  final Object? failure;
  final List<SemanticModelRequest> requests = <SemanticModelRequest>[];
  final List<List<int>> completedAtInvocation = <List<int>>[];

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    requests.add(request);
    completedAtInvocation.add(List<int>.of(executable.completed));
    for (final ModelOutputItem item
        in requests.length == 1
            ? output
            : requests.length == 2 && secondOutput != null
            ? secondOutput!
            : <ModelOutputItem>[ModelTextOutput('Complete.')]) {
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: item,
      );
    }
    if (failure != null) {
      yield ModelInvocationFailedEvent(
        invocationId: request.invocationId,
        error: failure!,
      );
    } else {
      yield ModelInvocationSettledEvent(
        invocationId: request.invocationId,
        settlement: settlement,
        incompleteReason: settlement == ModelSettlement.incomplete
            ? ModelIncompleteReason.outputLimit
            : null,
      );
    }
  }
}

enum BatchInfrastructureFailure {
  effectDescription,
  policyEvaluation,
  execution,
  missingTerminal,
}

final class _BatchPolicy implements ToolPolicy {
  const _BatchPolicy(this.decisions, this.failure);
  final Map<int, ToolPolicyDecision> decisions;
  final BatchInfrastructureFailure? failure;

  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) {
    final Object? step = input.invocation.canonicalArguments['step'];
    if (step == 2 && failure == BatchInfrastructureFailure.policyEvaluation) {
      throw StateError('Policy evaluation failed.');
    }
    return decisions[step] ?? ToolPolicyDecision.allow;
  }
}

final class HostedChatBatchExecutable implements ToolExecutable {
  HostedChatBatchExecutable(this.failedStep, this.infrastructureFailure);

  final int? failedStep;
  final BatchInfrastructureFailure? infrastructureFailure;
  final List<int> completed = <int>[];
  final List<String> timeline = <String>[];
  final List<ToolExecutionContext> descriptionContexts = [];
  final List<ToolExecutionContext> executionContexts = [];
  Future<void> Function(int step)? beforeTerminal;
  bool stale = false;

  @override
  CanonicalToolArguments validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) {
    if (proposedArguments['invalid'] == true) {
      throw const FormatException('Invalid step.');
    }
    return CanonicalToolArguments(proposedArguments);
  }

  @override
  void validateBinding() {
    if (stale) {
      throw const StaleToolBindingException('Fixture binding retired.');
    }
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    if (arguments.snapshot['step'] == 2 &&
        infrastructureFailure == BatchInfrastructureFailure.effectDescription) {
      throw StateError('Effect description failed.');
    }
    descriptionContexts.add(context);
    return EffectDescription(
      effects: const <ToolEffect>[ToolEffect.fileMutation],
      targets: [
        EffectTarget(
          uri: Uri.parse('file:///step'),
          scope: FileSystemScope.workspace,
        ),
      ],
      summary: 'Perform step.',
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    final int step = arguments.snapshot['step']! as int;
    executionContexts.add(context);
    timeline.add('start-$step');
    if (step == 2) {
      if (infrastructureFailure == BatchInfrastructureFailure.execution) {
        throw StateError('Execution failed.');
      }
      if (infrastructureFailure == BatchInfrastructureFailure.missingTerminal) {
        return;
      }
    }
    await beforeTerminal?.call(step);
    completed.add(step);
    timeline.add('complete-$step');
    yield ToolExecutionTerminal(
      ToolOutcome(
        disposition: step == failedStep
            ? ToolOutcomeDisposition.failure
            : ToolOutcomeDisposition.success,
        failureKind: step == failedStep ? ToolFailureKind.domain : null,
        effectCertainty: EffectCertainty.knownOccurred,
        modelContent: 'Handled $step.',
      ),
    );
  }
}
