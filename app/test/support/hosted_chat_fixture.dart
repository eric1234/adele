import 'dart:async';

import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:chat_strategy_backend/chat_strategy_backend.dart';
import 'package:test/test.dart';

import 'fixed_tool_policy.dart';
import 'orchestration_test_lifecycle.dart';

Future<HostedChatFixture> createHostedChatFixture(
  ToolPolicyDecision decision, {
  String instructions = '',
  String modelAlias = 'inspect_resource',
  bool proposalBeforeText = false,
  ModelSettlement settlement = ModelSettlement.completed,
  bool alwaysPropose = false,
  int maxModelInvocations = 8,
  List<ToolProgress> progress = const <ToolProgress>[],
  ApplicationExitExecutionFence? applicationExitFence,
  InferenceContextSourceContribution? source,
}) async {
  final ExtensionRegistry extensions = ExtensionRegistry();
  if (source != null) {
    addTearDown(
      extensions
          .register(
            point: inferenceContextSources,
            id: ExtensionId('dev.adele.test.chat.context'),
            value: source,
          )
          .close,
    );
  }
  final ChatStrategyPlugin chat = ChatStrategyPlugin();
  final ExtensionRegistration strategyRegistration = chat.activate(extensions);
  addTearDown(strategyRegistration.close);
  final OrchestrationTestLifecycle topology =
      await OrchestrationTestLifecycle.create(
        extensions,
        SessionId('session-1'),
      );
  final Session session = topology.createSession(chatStrategyId);
  final ChatSessionState history = chat.sessions.obtain(session.id)
    ..instructions = instructions
    ..appendUserMessage('Inspect.');
  final HostedChatModel model = HostedChatModel(
    alias: modelAlias,
    proposalBeforeText: proposalBeforeText,
    settlement: settlement,
    alwaysPropose: alwaysPropose,
  );
  final InspectionExecutable executable = InspectionExecutable(
    progress: progress,
  );
  final ToolCatalog catalog = inspectionToolCatalog(executable);
  final HostedChatFixture fixture = HostedChatFixture(
    lifecycle: topology.lifecycle,
    extensions: extensions,
    strategyRegistration: strategyRegistration,
    session: session,
    history: history,
    model: model,
    executable: executable,
    strategy: await createSessionOrchestrationRun(
      maxModelInvocations: maxModelInvocations,
      lifecycle: topology.lifecycle,
      contextComposer: InferenceContextComposer(extensions),
      sessionId: session.id,
      runId: RunId('run-1'),
      model: model,
      toolCatalog: catalog,
      policy: FixedToolPolicy(decision),
      applicationExitFence: applicationExitFence,
    ),
  );
  addTearDown(fixture.strategy.close);
  return fixture;
}

final class HostedChatFixture {
  const HostedChatFixture({
    required this.lifecycle,
    required this.extensions,
    required this.strategyRegistration,
    required this.session,
    required this.history,
    required this.model,
    required this.executable,
    required this.strategy,
  });

  AgentRun get run => strategy.run;
  final ProductLifecycleCoordinator lifecycle;
  final ExtensionRegistry extensions;
  final ExtensionRegistration strategyRegistration;
  final Session session;
  final ChatSessionState history;
  final HostedChatModel model;
  final InspectionExecutable executable;
  final SessionOrchestrationRun strategy;

  ExtensionRegistration registerSource(
    ExtensionId id, {
    InferenceContextFailureMode failureMode =
        InferenceContextFailureMode.required,
    required Future<Iterable<InferenceContextMaterial>> Function(
      InferenceContextSourceContext,
    )
    snapshot,
  }) {
    final ExtensionRegistration registration = extensions.register(
      point: inferenceContextSources,
      id: id,
      value: InferenceContextSourceContribution(
        failureMode: failureMode,
        snapshot: snapshot,
      ),
    );
    addTearDown(registration.close);
    return registration;
  }
}

final class HostedChatModel implements ModelPort {
  HostedChatModel({
    this.alias = 'inspect_resource',
    this.proposalBeforeText = false,
    this.settlement = ModelSettlement.completed,
    this.alwaysPropose = false,
  });

  final String alias;
  final bool proposalBeforeText;
  final ModelSettlement settlement;
  final bool alwaysPropose;
  final List<SemanticModelRequest> requests = <SemanticModelRequest>[];
  int invocations = 0;
  Future<void> Function()? beforeOutput;
  final List<ModelObservation> observations = [];
  Future<void> Function()? beforeSettlement;
  bool sawCorrelatedContinuation = false;
  bool sawPreservedOutputOrder = false;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    invocations++;
    requests.add(request);
    await beforeOutput?.call();
    for (final observation in observations) {
      yield ModelObservationEvent(
        invocationId: request.invocationId,
        observation: observation,
      );
    }
    final List<SemanticToolOutcomeInput> outcomes = request.input
        .whereType<SemanticToolOutcomeInput>()
        .toList(growable: false);
    final List<SemanticToolProposalFailureInput> proposalFailures = request
        .input
        .whereType<SemanticToolProposalFailureInput>()
        .toList(growable: false);
    if (alwaysPropose || (outcomes.isEmpty && proposalFailures.isEmpty)) {
      if (settlement == ModelSettlement.refused) {
        yield ModelOutputItemCompleted(
          invocationId: request.invocationId,
          item: ModelTextOutput('I cannot perform that request.'),
        );
      } else {
        yield ModelOutputItemCompleted(
          invocationId: request.invocationId,
          item: ModelToolProposalOutput(
            ProviderToolProposal(
              providerCallId: 'provider-1',
              alias: alias,
              arguments: const <String, Object?>{
                'uri': 'file:///tmp/example.dart',
              },
            ),
          ),
        );
        if (proposalBeforeText) {
          yield ModelOutputItemCompleted(
            invocationId: request.invocationId,
            item: ModelTextOutput('Text after proposal.'),
          );
        }
      }
    } else {
      if (outcomes.isNotEmpty) {
        sawCorrelatedContinuation = request.input
            .whereType<SemanticToolProposalInput>()
            .any(
              (SemanticToolProposalInput item) =>
                  item.proposal.providerCallId ==
                  outcomes.single.providerCallId,
            );
      }
      if (proposalBeforeText) {
        final int proposalIndex = request.input.indexWhere(
          (SemanticModelInputItem item) => item is SemanticToolProposalInput,
        );
        final int textIndex = request.input.indexWhere(
          (SemanticModelInputItem item) =>
              item is SemanticMessageInput &&
              item.content == 'Text after proposal.',
        );
        sawPreservedOutputOrder =
            proposalIndex >= 0 && textIndex > proposalIndex;
      }
      yield ModelOutputItemCompleted(
        invocationId: request.invocationId,
        item: ModelTextOutput('Complete.'),
      );
    }
    await beforeSettlement?.call();
    yield ModelInvocationSettledEvent(
      invocationId: request.invocationId,
      settlement: settlement,
      incompleteReason: settlement == ModelSettlement.incomplete
          ? ModelIncompleteReason.outputLimit
          : null,
      metadata: ModelTerminalMetadata(effectiveModel: 'fixture-v1'),
    );
  }
}

final class InspectionExecutable implements ToolExecutable {
  InspectionExecutable({this.progress = const <ToolProgress>[]});

  final List<ToolProgress> progress;
  int executions = 0;
  int dispatches = 0;
  void Function()? onDispatch;
  void Function()? onValidateBinding;
  FutureOr<CanonicalToolArguments> Function(Map<String, Object?>)? validator;
  Future<void> Function()? beforeDescribe;
  Future<void> Function()? beforeTerminal;
  ToolOutcome? outcome;

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    await beforeDescribe?.call();
    return EffectDescription(
      effects: const <ToolEffect>[ToolEffect.resourceInspection],
      targets: <EffectTarget>[
        EffectTarget(
          uri: Uri.parse(arguments.snapshot['uri']! as String),
          scope: null,
        ),
      ],
      summary: 'Inspect.',
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) {
    dispatches++;
    onDispatch?.call();
    return _events();
  }

  Stream<ToolExecutionEvent> _events() async* {
    executions++;
    for (final ToolProgress item in progress) {
      yield ToolExecutionProgress(item);
    }
    await beforeTerminal?.call();
    yield ToolExecutionTerminal(
      outcome ??
          ToolOutcome(
            disposition: ToolOutcomeDisposition.success,
            effectCertainty: EffectCertainty.knownOccurred,
            modelContent: 'Inspected.',
          ),
    );
  }

  @override
  FutureOr<CanonicalToolArguments> validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) =>
      validator?.call(proposedArguments) ??
      CanonicalToolArguments(proposedArguments);

  @override
  void validateBinding() => onValidateBinding?.call();
}

ToolCatalog inspectionToolCatalog(ToolExecutable executable) =>
    ToolCatalog()..register(
      ToolRegistration(
        definition: ToolDefinition(
          id: ToolId('dev.adele.tool.resource-inspection'),
          description: 'Inspect.',
        ),
        modelDefinition: ModelToolDefinition(
          alias: 'inspect_resource',
          description: 'Inspect.',
          argumentsSchema: const <String, Object?>{},
        ),
        executable: executable,
      ),
    );

Iterable<ExecutionEvent> journalEvents(AgentRun run) =>
    run.journal.records.map((ExecutionEventRecord record) => record.event);

ToolApprovalResolution approvePendingTool(AgentRun run) {
  final ToolApprovalInterruption interruption =
      run.interruptions.values.single as ToolApprovalInterruption;
  return ToolApprovalResolution(
    interruptionId: interruption.id,
    toolInvocationId: interruption.toolInvocationId,
    approved: true,
  );
}
