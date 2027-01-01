/// Public ADELE model-tool contribution and execution API.
library;

import 'dart:async';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';

part 'tool_search.dart';

final ExtensionPoint<ModelToolContribution> modelToolContributions =
    ExtensionPoint<ModelToolContribution>('dev.adele.extension.model-tools');

final class ToolId {
  ToolId(String value) : value = _requireNonEmpty(value, 'Tool ID');

  final String value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is ToolId && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}

final class ToolDefinition {
  ToolDefinition({required this.id, required String description})
    : description = _requireNonEmpty(description, 'Tool description');

  final ToolId id;
  final String description;
}

final class ModelToolDefinition {
  ModelToolDefinition({
    required String alias,
    required String description,
    required Map<String, Object?> argumentsSchema,
  }) : alias = _requireNonEmpty(alias, 'Model tool alias'),
       description = _requireNonEmpty(description, 'Model tool description'),
       argumentsSchema = _freezeMap(argumentsSchema);

  final String alias;
  final String description;
  final Map<String, Object?> argumentsSchema;
}

final class CanonicalToolArguments {
  CanonicalToolArguments(Map<String, Object?> snapshot)
    : snapshot = _freezeMap(snapshot);

  final Map<String, Object?> snapshot;
}

final class ToolExecutionContext {
  ToolExecutionContext({
    required this.runId,
    required this.sessionId,
    required String toolInvocationId,
  }) : toolInvocationId = _requireNonEmpty(
         toolInvocationId,
         'Tool invocation ID',
       );

  final RunId runId;
  final SessionId sessionId;

  /// Opaque value of the host-allocated orchestration ToolInvocationId.
  /// Correlates this invocation within its Run; it grants no execution authority.
  final String toolInvocationId;
}

abstract interface class ToolExecutable {
  FutureOr<CanonicalToolArguments> validateAndNormalize(
    Map<String, Object?> proposedArguments,
  );

  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  );

  void validateBinding();

  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  );
}

/// One attempt to read the exact external file authorized for this execution.
typedef ExternalFileReader = Future<EnvironmentExternalTextFile> Function();

/// Opts into a single canonical `path`. Workspace calls use ordinary [execute]
/// with no reader. Neither the arguments nor the context grant access.
abstract interface class SingleFileReadTool implements ToolExecutable {
  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    ExternalFileReader? readExternalFile,
  });

  /// The frozen address used for both preflight and execution service selection.
  static EnvironmentFileAddress canonicalAddress(
    CanonicalToolArguments arguments,
  ) {
    final path = arguments.snapshot['path'];
    if (path is! String) {
      throw const FormatException('Expected a single file path.');
    }
    final address = EnvironmentFileAddress.parse(path);
    if (path != address.render()) {
      throw const FormatException('Expected a canonical file path.');
    }
    return address;
  }

  /// Check the prediction, never derive a file address from a target URI.
  static EnvironmentExternalFileReadRequest? externalRequest(
    EnvironmentId environmentId,
    CanonicalToolArguments arguments,
    EffectDescription description,
  ) {
    final address = canonicalAddress(arguments);
    final workspace = address.origin == EnvironmentFileOrigin.workspace;
    if (description.effects.length != 1 ||
        !description.effects.contains(ToolEffect.fileRead) ||
        description.uncertainty != EffectUncertainty.none ||
        description.targets.length != 1 ||
        description.targets.single.scope !=
            (workspace
                ? FileSystemScope.workspace
                : FileSystemScope.external) ||
        (!workspace &&
            EffectTarget.externalFile(environmentId, address).uri !=
                description.targets.single.uri)) {
      throw const FormatException('Inconsistent single-file read description.');
    }
    return workspace
        ? null
        : EnvironmentExternalFileReadRequest(address: address);
  }
}

final class ToolRegistration {
  const ToolRegistration({
    required this.definition,
    required this.modelDefinition,
    required this.executable,
  });

  final ToolDefinition definition;
  final ModelToolDefinition modelDefinition;
  final ToolExecutable executable;
}

abstract interface class ModelToolHostContext {
  SessionId get sessionId;

  /// Resolves an authority-safe host service for this Session.
  Future<T> requireHostService<T extends Object>();
}

abstract interface class ModelToolContribution {
  Future<Iterable<ToolRegistration>> materialize(ModelToolHostContext context);
}

final class ToolArgumentValidationException implements FormatException {
  const ToolArgumentValidationException(this.message);

  @override
  final String message;

  @override
  int? get offset => null;

  @override
  Object? get source => null;

  @override
  String toString() => 'ToolArgumentValidationException: $message';
}

enum ToolEffect {
  resourceInspection,
  fileRead,
  fileMutation,
  processExecution,

  /// Intentionally calls a configured external service. This implies neither
  /// read-only access nor trust in the service, and says nothing about success.
  externalServiceInvocation,
}

enum EffectUncertainty { none, uncertain }

/// Location within the same Environment, not a grant or provider selector.
enum FileSystemScope {
  workspace,
  external;

  static FileSystemScope? fromJson(Object? value) => switch (value) {
    'workspace' => workspace,
    'external' => external,
    null => null,
    _ => throw const FormatException('Invalid filesystem scope.'),
  };
}

final class EffectTarget {
  EffectTarget({required this.uri, required this.scope}) {
    if (!uri.hasScheme) {
      throw const FormatException('Effect target URIs must be absolute.');
    }
  }

  factory EffectTarget.externalFile(
    EnvironmentId environmentId,
    EnvironmentFileAddress address,
  ) {
    if (address.origin == EnvironmentFileOrigin.workspace) {
      throw const FormatException('Expected an external file address.');
    }
    return EffectTarget(
      uri: Uri(
        scheme: 'adele-external-file',
        pathSegments: [
          '',
          // Even an ID of '.' or '..' must survive URI normalization.
          'environment:${environmentId.value}',
          address.origin.name,
          ...address.path.split('/'),
        ],
      ),
      scope: FileSystemScope.external,
    );
  }

  factory EffectTarget.fromJson(Object? value) {
    if (value is! Map<String, Object?> ||
        value.length != 2 ||
        !value.containsKey('scope') ||
        value['uri'] is! String) {
      throw const FormatException('Invalid effect target fields.');
    }
    return EffectTarget(
      uri: Uri.parse(value['uri']! as String),
      scope: FileSystemScope.fromJson(value['scope']),
    );
  }

  final Uri uri;

  /// Null for a non-file target, including a command's working directory.
  final FileSystemScope? scope;

  Map<String, Object?> toJson() => {
    'uri': uri.toString(),
    'scope': scope?.name,
  };
}

final class EffectDescription {
  EffectDescription({
    required Iterable<ToolEffect> effects,
    required Iterable<EffectTarget> targets,
    required this.summary,
    this.uncertainty = EffectUncertainty.none,
  }) : effects = _uniqueEffects(effects),
       targets = List<EffectTarget>.unmodifiable(targets) {
    if (summary.trim().isEmpty) {
      throw const FormatException('Effect summary must not be empty.');
    }
    final fileEffects = this.effects
        .where(
          (effect) =>
              effect == ToolEffect.fileRead ||
              effect == ToolEffect.fileMutation,
        )
        .length;
    if (fileEffects == 0) {
      if (this.targets.any((target) => target.scope != null)) {
        throw const FormatException(
          'Non-file effects cannot have filesystem scope.',
        );
      }
    } else if (fileEffects == this.effects.length &&
        (this.targets.isEmpty ||
            this.targets.any((target) => target.scope == null))) {
      throw const FormatException('File effects require scoped targets.');
    }
  }

  static Set<ToolEffect> _uniqueEffects(Iterable<ToolEffect> effects) {
    final result = <ToolEffect>{};
    for (final effect in effects) {
      if (!result.add(effect)) {
        throw const FormatException(
          'Tool effects must not contain duplicates.',
        );
      }
    }
    return Set.unmodifiable(result);
  }

  final Set<ToolEffect> effects;
  final List<EffectTarget> targets;
  final String summary;
  final EffectUncertainty uncertainty;
}

enum ToolOutcomeDisposition {
  success,
  userRejected,
  policyDenied,
  failure,
  cancelled,
  indeterminate,
}

enum ToolFailureKind { domain, infrastructure, staleBinding }

enum EffectCertainty { knownNotOccurred, knownOccurred, uncertain }

final class ToolOutcome {
  ToolOutcome({
    required this.disposition,
    required this.effectCertainty,
    required this.modelContent,
    Map<String, Object?> hostData = const <String, Object?>{},
    this.failureKind,
    this.hostDiagnostic,
    this.cause,
  }) : hostData = _freezeMap(hostData) {
    if (modelContent.trim().isEmpty) {
      throw const FormatException('Tool model content must not be empty.');
    }
    if (disposition == ToolOutcomeDisposition.failure && failureKind == null) {
      throw const FormatException('A failure outcome needs a failure kind.');
    }
    if (disposition != ToolOutcomeDisposition.failure && failureKind != null) {
      throw const FormatException(
        'Only a failure outcome may carry a failure kind.',
      );
    }
  }

  final ToolOutcomeDisposition disposition;
  final ToolFailureKind? failureKind;
  final EffectCertainty effectCertainty;
  final String modelContent;
  final Map<String, Object?> hostData;
  final String? hostDiagnostic;
  final Object? cause;
}

enum ToolProgressKind { status, stdout, stderr }

final class ToolProgress {
  ToolProgress({this.kind = ToolProgressKind.status, required this.content}) {
    if (content.isEmpty) {
      throw const FormatException('Tool progress content must not be empty.');
    }
  }

  final ToolProgressKind kind;
  final String content;
}

sealed class ToolExecutionEvent {
  const ToolExecutionEvent();
}

final class ToolExecutionProgress extends ToolExecutionEvent {
  const ToolExecutionProgress(this.progress);

  final ToolProgress progress;
}

final class ToolExecutionTerminal extends ToolExecutionEvent {
  const ToolExecutionTerminal(this.outcome);

  final ToolOutcome outcome;
}

final class ToolExecutionObservation {
  ToolExecutionObservation({
    required Iterable<ToolProgress> progress,
    required this.outcome,
  }) : progress = List<ToolProgress>.unmodifiable(progress);

  final List<ToolProgress> progress;
  final ToolOutcome outcome;
}

Future<ToolExecutionObservation> collectToolExecution(
  Stream<ToolExecutionEvent> events, {
  void Function(ToolProgress progress)? onProgress,
  bool retainProgress = true,
}) async {
  final List<ToolProgress> progress = <ToolProgress>[];
  ToolOutcome? outcome;
  await for (final ToolExecutionEvent event in events) {
    switch (event) {
      case ToolExecutionProgress(progress: final ToolProgress progressItem):
        if (outcome != null) {
          throw const ToolExecutionContractException(
            'Tool progress followed the terminal outcome.',
          );
        }
        if (retainProgress) progress.add(progressItem);
        onProgress?.call(progressItem);
      case ToolExecutionTerminal(outcome: final ToolOutcome outcomeItem):
        if (outcome != null) {
          throw const ToolExecutionContractException(
            'Tool execution emitted more than one terminal outcome.',
          );
        }
        outcome = outcomeItem;
    }
  }
  if (outcome == null) {
    throw const ToolExecutionContractException(
      'Tool execution ended without a terminal outcome.',
    );
  }
  return ToolExecutionObservation(progress: progress, outcome: outcome);
}

final class ToolExecutionContractException implements Exception {
  const ToolExecutionContractException(this.message);

  final String message;

  @override
  String toString() => 'ToolExecutionContractException: $message';
}

sealed class ToolBindingException implements Exception {
  const ToolBindingException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => '$runtimeType: $message';
}

final class StaleToolBindingException extends ToolBindingException {
  const StaleToolBindingException(super.message, {super.cause});
}

final class ToolBindingUnavailableException extends ToolBindingException {
  const ToolBindingUnavailableException(super.message, {super.cause});
}

String _requireNonEmpty(String value, String label) {
  if (value.trim().isEmpty) throw FormatException('$label must not be empty.');
  return value;
}

Map<String, Object?> _freezeMap(Map<String, Object?> source) =>
    Map<String, Object?>.unmodifiable(
      source.map(
        (String key, Object? value) =>
            MapEntry<String, Object?>(key, _freezeValue(value)),
      ),
    );

Object? _freezeValue(Object? value) {
  if (value == null || value is bool || value is String || value is int) {
    return value;
  }
  if (value is double) {
    if (!value.isFinite) {
      throw const FormatException('Structured values require finite doubles.');
    }
    return value;
  }
  if (value is List<Object?>) {
    return List<Object?>.unmodifiable(value.map(_freezeValue));
  }
  if (value is Map<String, Object?>) return _freezeMap(value);
  throw FormatException('Unsupported structured value: ${value.runtimeType}.');
}
