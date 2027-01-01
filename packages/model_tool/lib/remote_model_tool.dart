/// Transport snapshots for exact-generation remote model tools.
library;

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_environment/adele_environment.dart' as environment;
import 'package:adele_model_tool/adele_model_tool.dart' as local;
import 'package:adele_product/adele_product.dart' as product;

part 'remote_model_tool.g.dart';

enum RemoteToolEffect {
  resourceInspection,
  fileRead,
  fileMutation,
  processExecution,
  externalServiceInvocation,
}

enum RemoteEffectUncertainty { none, uncertain }

enum RemoteToolOutcomeDisposition {
  success,
  userRejected,
  policyDenied,
  failure,
  cancelled,
  indeterminate,
}

enum RemoteToolFailureKind { domain, infrastructure, staleBinding }

enum RemoteEffectCertainty { knownNotOccurred, knownOccurred, uncertain }

enum RemoteToolProgressKind { status, stdout, stderr }

enum RemoteToolExecutionEventKind { progress, terminal }

/// Immutable data scoped to the exact host-captured Session, Environment and
/// tool materialization. Neither identity nor profile metadata grants authority;
/// this snapshot contains no invocation token and must not select a new binding.
@AdeleValue('modelTool.materialization')
final class RemoteModelToolMaterialization {
  RemoteModelToolMaterialization({
    required this.sessionId,
    required this.environmentId,
    required this.shellProfile,
    required this.searchProfile,
  }) {
    product.SessionId(sessionId);
    if (environmentId case final String value) product.EnvironmentId(value);
    if (shellProfile != null && environmentId == null) {
      throw const FormatException(
        'A shell profile requires an Environment ID.',
      );
    }
    if (searchProfile != null && environmentId == null) {
      throw const FormatException(
        'A search profile requires an Environment ID.',
      );
    }
  }

  final String sessionId;
  final String? environmentId;

  /// Null only when the exposure requested no shell description or its captured
  /// Environment explicitly reported `shell_unavailable`, never on an unexpected
  /// discovery failure. Only exposures declaring the authorized Environment shell
  /// service request discovery; this data does not grant that service.
  final RemoteEnvironmentShellProfile? shellProfile;

  /// Null when search was not requested or the captured Environment explicitly
  /// reported `search_unavailable`. Unexpected discovery failures propagate.
  final RemoteEnvironmentSearchProfile? searchProfile;
}

/// Immutable observation for this materialization, not a provider selector.
@AdeleValue('modelTool.environmentSearchProfile')
final class RemoteEnvironmentSearchProfile {
  RemoteEnvironmentSearchProfile({
    required this.profileId,
    required this.engine,
    required this.version,
  }) {
    toLocal();
  }

  final String profileId;
  final String engine;
  final String version;

  static RemoteEnvironmentSearchProfile fromLocal(
    environment.EnvironmentSearchProfile value,
  ) => RemoteEnvironmentSearchProfile(
    profileId: value.profileId,
    engine: value.engine,
    version: value.version,
  );

  environment.EnvironmentSearchProfile toLocal() =>
      environment.EnvironmentSearchProfile(
        profileId: profileId,
        engine: engine,
        version: version,
      );
}

/// Local wire projection of the canonical Environment shell profile.
/// Its opaque identity is scoped to the captured Environment/provider generation,
/// not a credential, execution authority, or permission to choose an interpreter.
@AdeleValue('modelTool.environmentShellProfile')
final class RemoteEnvironmentShellProfile {
  RemoteEnvironmentShellProfile({
    required this.profileId,
    required this.interpreter,
    required this.dialect,
  }) {
    // Keep semantic validation with the Environment contract owner.
    toLocal();
  }

  final String profileId;
  final String interpreter;
  final String dialect;

  static RemoteEnvironmentShellProfile fromLocal(
    environment.EnvironmentShellProfile value,
  ) => RemoteEnvironmentShellProfile(
    profileId: value.profileId,
    interpreter: value.interpreter,
    dialect: value.dialect,
  );

  environment.EnvironmentShellProfile toLocal() =>
      environment.EnvironmentShellProfile(
        profileId: profileId,
        interpreter: interpreter,
        dialect: dialect,
      );
}

@AdeleValue('modelTool.descriptor')
final class RemoteToolDescriptor {
  RemoteToolDescriptor({
    required this.toolId,
    required this.toolDescription,
    required this.modelAlias,
    required this.modelDescription,
    required Map<String, Object?> argumentsSchema,
    required this.routeId,
    required List<String> executionHostServices,
  }) : argumentsSchema = adeleSnapshotJsonMap(argumentsSchema),
       executionHostServices = List<String>.unmodifiable(
         executionHostServices,
       ) {
    _requireNonBlank(toolId, 'Tool ID');
    _requireNonBlank(toolDescription, 'Tool description');
    _requireNonBlank(modelAlias, 'Model tool alias');
    _requireNonBlank(modelDescription, 'Model tool description');
    _requireNonBlank(routeId, 'Tool route ID');
  }

  final String toolId;
  final String toolDescription;
  final String modelAlias;
  final String modelDescription;
  final Map<String, Object?> argumentsSchema;

  /// Opaque route to the exact materialized executable, never a tool alias.
  final String routeId;

  /// Requested execution services, not an authority grant or selector.
  final List<String> executionHostServices;

  static RemoteToolDescriptor fromLocal(
    local.ToolRegistration registration, {
    required String routeId,
    required List<String> executionHostServices,
  }) => RemoteToolDescriptor(
    toolId: registration.definition.id.value,
    toolDescription: registration.definition.description,
    modelAlias: registration.modelDefinition.alias,
    modelDescription: registration.modelDefinition.description,
    argumentsSchema: registration.modelDefinition.argumentsSchema,
    routeId: routeId,
    executionHostServices: executionHostServices,
  );

  local.ToolDefinition toToolDefinition() => local.ToolDefinition(
    id: local.ToolId(toolId),
    description: toolDescription,
  );

  local.ModelToolDefinition toModelDefinition() => local.ModelToolDefinition(
    alias: modelAlias,
    description: modelDescription,
    argumentsSchema: argumentsSchema,
  );
}

@AdeleValue('modelTool.canonicalArguments')
final class RemoteCanonicalToolArguments {
  RemoteCanonicalToolArguments({required Map<String, Object?> snapshot})
    : snapshot = adeleSnapshotJsonMap(snapshot);

  final Map<String, Object?> snapshot;

  static RemoteCanonicalToolArguments fromLocal(
    local.CanonicalToolArguments arguments,
  ) => RemoteCanonicalToolArguments(snapshot: arguments.snapshot);

  local.CanonicalToolArguments toLocal() =>
      local.CanonicalToolArguments(snapshot);
}

@AdeleValue('modelTool.effectTarget')
final class RemoteEffectTarget {
  RemoteEffectTarget({required this.uri, required this.scope}) {
    toLocal();
  }

  final Uri uri;

  // The generated schema reserves `external` as an identifier. Keep its wire
  // spelling and validate with the native enum rather than introducing aliases.
  final String? scope;

  static RemoteEffectTarget fromLocal(local.EffectTarget target) =>
      RemoteEffectTarget(uri: target.uri, scope: target.scope?.name);

  local.EffectTarget toLocal() => local.EffectTarget(
    uri: uri,
    scope: local.FileSystemScope.fromJson(scope),
  );
}

@AdeleValue('modelTool.effectDescription')
final class RemoteEffectDescription {
  RemoteEffectDescription({
    required List<RemoteToolEffect> effects,
    required List<RemoteEffectTarget> targets,
    required this.summary,
    required this.uncertainty,
  }) : effects = List<RemoteToolEffect>.unmodifiable(effects),
       targets = List<RemoteEffectTarget>.unmodifiable(targets) {
    // Apply the same description invariants to tool replies and policy input.
    toLocal();
  }

  final List<RemoteToolEffect> effects;
  final List<RemoteEffectTarget> targets;
  final String summary;
  final RemoteEffectUncertainty uncertainty;

  /// The same wire fields for contracts that cannot import this value schema.
  Map<String, Object?> toJson() => {
    'effects': [for (final effect in effects) effect.name],
    'targets': [for (final target in targets) target.toLocal().toJson()],
    'summary': summary,
    'uncertainty': uncertainty.name,
  };

  static RemoteEffectDescription fromJson(Map<String, Object?> value) {
    final effects = value['effects'];
    final targets = value['targets'];
    final summary = value['summary'];
    final uncertainty = value['uncertainty'];
    if (value.length != 4 ||
        effects is! List<Object?> ||
        targets is! List<Object?> ||
        summary is! String ||
        uncertainty is! String) {
      throw const FormatException('Invalid effect description fields.');
    }

    T enumValue<T extends Enum>(List<T> values, Object? name) {
      for (final value in values) {
        if (value.name == name) return value;
      }
      throw const FormatException('Invalid effect description enum.');
    }

    return RemoteEffectDescription(
      effects: [
        for (final effect in effects)
          enumValue(RemoteToolEffect.values, effect),
      ],
      targets: [
        for (final target in targets)
          RemoteEffectTarget.fromLocal(local.EffectTarget.fromJson(target)),
      ],
      summary: summary,
      uncertainty: enumValue(RemoteEffectUncertainty.values, uncertainty),
    );
  }

  static RemoteEffectDescription fromLocal(local.EffectDescription value) =>
      RemoteEffectDescription(
        effects: [
          for (final effect in value.effects)
            RemoteToolEffect.values.byName(effect.name),
        ],
        targets: value.targets.map(RemoteEffectTarget.fromLocal).toList(),
        summary: value.summary,
        uncertainty: RemoteEffectUncertainty.values.byName(
          value.uncertainty.name,
        ),
      );

  local.EffectDescription toLocal() => local.EffectDescription(
    effects: [
      for (final effect in effects) local.ToolEffect.values.byName(effect.name),
    ],
    targets: targets.map((target) => target.toLocal()),
    summary: summary,
    uncertainty: local.EffectUncertainty.values.byName(uncertainty.name),
  );
}

@AdeleValue('modelTool.progress')
final class RemoteToolProgress {
  RemoteToolProgress({required this.kind, required this.content}) {
    if (content.isEmpty) {
      throw const FormatException('Tool progress content must not be empty.');
    }
  }

  final RemoteToolProgressKind kind;
  final String content;

  static RemoteToolProgress fromLocal(local.ToolProgress value) =>
      RemoteToolProgress(
        kind: RemoteToolProgressKind.values.byName(value.kind.name),
        content: value.content,
      );

  local.ToolProgress toLocal() => local.ToolProgress(
    kind: local.ToolProgressKind.values.byName(kind.name),
    content: content,
  );
}

@AdeleValue('modelTool.outcome')
final class RemoteToolOutcome {
  RemoteToolOutcome({
    required this.disposition,
    required this.failureKind,
    required this.effectCertainty,
    required this.modelContent,
    required Map<String, Object?> hostData,
    required this.hostDiagnostic,
  }) : hostData = adeleSnapshotJsonMap(hostData) {
    _requireNonBlank(modelContent, 'Tool model content');
    if ((disposition == RemoteToolOutcomeDisposition.failure) !=
        (failureKind != null)) {
      throw const FormatException(
        'Only failure outcomes require a failure kind.',
      );
    }
  }

  final RemoteToolOutcomeDisposition disposition;
  final RemoteToolFailureKind? failureKind;
  final RemoteEffectCertainty effectCertainty;
  final String modelContent;
  final Map<String, Object?> hostData;
  final String? hostDiagnostic;

  /// Exception objects are deliberately not transported.
  static RemoteToolOutcome fromLocal(local.ToolOutcome value) =>
      RemoteToolOutcome(
        disposition: RemoteToolOutcomeDisposition.values.byName(
          value.disposition.name,
        ),
        failureKind: value.failureKind == null
            ? null
            : RemoteToolFailureKind.values.byName(value.failureKind!.name),
        effectCertainty: RemoteEffectCertainty.values.byName(
          value.effectCertainty.name,
        ),
        modelContent: value.modelContent,
        hostData: value.hostData,
        hostDiagnostic: value.hostDiagnostic,
      );

  local.ToolOutcome toLocal() => local.ToolOutcome(
    disposition: local.ToolOutcomeDisposition.values.byName(disposition.name),
    failureKind: failureKind == null
        ? null
        : local.ToolFailureKind.values.byName(failureKind!.name),
    effectCertainty: local.EffectCertainty.values.byName(effectCertainty.name),
    modelContent: modelContent,
    hostData: hostData,
    hostDiagnostic: hostDiagnostic,
  );
}

@AdeleValue('modelTool.executionEvent')
final class RemoteToolExecutionEvent {
  RemoteToolExecutionEvent({
    required this.kind,
    required this.progress,
    required this.outcome,
  }) {
    if ((kind == RemoteToolExecutionEventKind.progress) != (progress != null) ||
        (kind == RemoteToolExecutionEventKind.terminal) != (outcome != null)) {
      throw const FormatException(
        'Tool event kind must match exactly one event payload.',
      );
    }
  }

  final RemoteToolExecutionEventKind kind;
  final RemoteToolProgress? progress;
  final RemoteToolOutcome? outcome;

  static RemoteToolExecutionEvent fromLocal(local.ToolExecutionEvent event) =>
      switch (event) {
        local.ToolExecutionProgress(:final progress) =>
          RemoteToolExecutionEvent(
            kind: RemoteToolExecutionEventKind.progress,
            progress: RemoteToolProgress.fromLocal(progress),
            outcome: null,
          ),
        local.ToolExecutionTerminal(:final outcome) => RemoteToolExecutionEvent(
          kind: RemoteToolExecutionEventKind.terminal,
          progress: null,
          outcome: RemoteToolOutcome.fromLocal(outcome),
        ),
      };

  local.ToolExecutionEvent toLocal() => switch (kind) {
    RemoteToolExecutionEventKind.progress => local.ToolExecutionProgress(
      progress!.toLocal(),
    ),
    RemoteToolExecutionEventKind.terminal => local.ToolExecutionTerminal(
      outcome!.toLocal(),
    ),
  };
}

/// Semantic IDs describe the invocation; only hostInvocationContext grants
/// host-service authority. Materialization, validation, and description receive
/// no authority. toolInvocationId is the existing host-allocated invocation ID,
/// not a provider call ID or a separate tool-specific identity.
@AdeleService('modelTool')
abstract interface class RemoteModelToolService {
  @AdeleMethod('materialize')
  Future<List<RemoteToolDescriptor>> materialize(
    RemoteModelToolMaterialization materialization,
  );

  @AdeleMethod('validateAndNormalize')
  Future<RemoteCanonicalToolArguments> validateAndNormalize(
    String routeId,
    Map<String, Object?> proposedArguments,
  );

  @AdeleMethod('describe')
  Future<RemoteEffectDescription> describe(
    String routeId,
    RemoteCanonicalToolArguments arguments,
    String sessionId,
    String runId,
    String toolInvocationId,
    String? environmentId,
  );

  @AdeleMethod('execute')
  Stream<RemoteToolExecutionEvent> execute(
    String routeId,
    RemoteCanonicalToolArguments arguments,
    String sessionId,
    String runId,
    String toolInvocationId,
    String? environmentId,
    String? hostInvocationContext,
  );
}

/// Only semantic argument validation may be translated into this failure.
/// Other backend and transport failures must not become invalid arguments.
@AdeleFailure('modelTool.argumentValidationFailure')
final class RemoteToolArgumentValidationFailure implements Exception {
  const RemoteToolArgumentValidationFailure({
    required this.code,
    required this.message,
    required this.details,
  });

  final String code;
  final String message;
  final Map<String, Object?> details;

  @override
  String toString() => 'RemoteToolArgumentValidationFailure($code): $message';
}

void _requireNonBlank(String value, String label) {
  if (value.trim().isEmpty) throw FormatException('$label must not be empty.');
}
