import 'dart:async';

import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_orchestration/adele_orchestration.dart'
    show ProviderToolProposal, ToolProposalFailure, ToolProposalFailureKind;
import 'package:adele_plugin_api/adele_plugin_api.dart';

import 'identifiers.dart';

export 'package:adele_orchestration/adele_orchestration.dart'
    show ProviderToolProposal, ToolProposalFailure, ToolProposalFailureKind;

final class ToolCatalog {
  final Map<ToolId, ToolRegistration> _registrations =
      <ToolId, ToolRegistration>{};

  void register(ToolRegistration registration) {
    _registrations[registration.definition.id] = registration;
  }

  bool remove(ToolId id) => _registrations.remove(id) != null;

  MaterializedToolSet materialize({Iterable<ToolId>? selected}) {
    final Iterable<ToolRegistration> registrations;
    if (selected == null) {
      registrations = _registrations.values;
    } else {
      registrations = selected.map((ToolId id) {
        final ToolRegistration? registration = _registrations[id];
        if (registration == null) {
          throw ToolMaterializationException('Tool $id is not registered.');
        }
        return registration;
      });
    }
    return MaterializedToolSet(
      registrations.map(
        (ToolRegistration registration) => MaterializedTool(
          definition: registration.definition,
          modelDefinition: registration.modelDefinition,
          executable: registration.executable,
        ),
      ),
    );
  }
}

/// Host-only dependency captured alongside a participating contribution. Never
/// exposed through the plugin's materialization or invocation context.
abstract interface class ToolFileReadBinding {
  void validateBinding();
  void validateDescription(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
    EffectDescription effects,
  );
  Stream<ToolExecutionEvent> execute(
    ToolInvocation invocation,
    EffectDescription effects,
  );
}

abstract interface class ToolSearchBinding implements ToolFileReadBinding {
  Future<CanonicalToolArguments> validateAndNormalize(
    Map<String, Object?> proposed,
  );
}

/// Host-only entry point retained privately by the catalog, not available via
/// the public executable even with the original arguments and context.
typedef ToolDispatch =
    Stream<ToolExecutionEvent> Function(
      ToolInvocation invocation,
      EffectDescription effects,
    );

/// Generic adapter from public plugin contributions to kernel registrations.
final class ModelToolComposer {
  const ModelToolComposer(this.registry);

  final ExtensionRegistry registry;

  Future<ToolCatalog> materialize(
    ModelToolHostContext context, {
    ToolDispatch? Function(ToolExecutable)? bindDispatch,
    Future<ToolFileReadBinding> Function(
      ExtensionBinding<ModelToolContribution>,
      SingleFileReadTool,
    )?
    bindSingleFileRead,
    Future<ToolSearchBinding> Function(
      ExtensionBinding<ModelToolContribution>,
      SingleSearchTool,
    )?
    bindSearch,
  }) async {
    final ToolCatalog catalog = ToolCatalog();
    final Set<ToolId> toolIds = <ToolId>{};
    for (final ExtensionBinding<ModelToolContribution> binding
        in registry.discover(modelToolContributions)) {
      final Iterable<ToolRegistration> registrations = await binding.value
          .materialize(context);
      binding.validate();
      for (final ToolRegistration registration in registrations) {
        if (!toolIds.add(registration.definition.id)) {
          throw ToolMaterializationException(
            'Tool ${registration.definition.id} is contributed more than once.',
          );
        }
        final executable = registration.executable;
        ToolFileReadBinding? fileRead;
        if (executable is SingleFileReadTool) {
          if (executable is SingleSearchTool) {
            throw ToolMaterializationException(
              'Ambiguous file read operation.',
            );
          }
          if (bindSingleFileRead == null) {
            throw ToolMaterializationException(
              'Missing single-file read host.',
            );
          }
          fileRead = await bindSingleFileRead(binding, executable);
          binding.validate();
        } else if (executable is SingleSearchTool) {
          if (bindSearch == null) {
            throw ToolMaterializationException('Missing search host.');
          }
          fileRead = await bindSearch(binding, executable);
          binding.validate();
        }
        catalog.register(
          ToolRegistration(
            definition: registration.definition,
            modelDefinition: registration.modelDefinition,
            executable: _ExtensionBoundExecutable(
              binding: binding,
              delegate: executable,
              fileRead: fileRead,
              dispatch: fileRead?.execute ?? bindDispatch?.call(executable),
            ),
          ),
        );
      }
    }
    // Alias composition semantics belong to this extension point.
    catalog.materialize();
    return catalog;
  }
}

final class _ExtensionBoundExecutable implements ToolExecutable {
  const _ExtensionBoundExecutable({
    required ExtensionBinding<ModelToolContribution> binding,
    required ToolExecutable delegate,
    required ToolFileReadBinding? fileRead,
    required ToolDispatch? dispatch,
  }) : _binding = binding,
       _delegate = delegate,
       _dispatch = dispatch,
       _fileRead = fileRead;

  final ExtensionBinding<ModelToolContribution> _binding;
  final ToolExecutable _delegate;
  final ToolFileReadBinding? _fileRead;
  final ToolDispatch? _dispatch;

  @override
  FutureOr<CanonicalToolArguments> validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) {
    _validateContribution();
    if (_fileRead case final ToolSearchBinding search) {
      return search.validateAndNormalize(proposedArguments);
    }
    return _delegate.validateAndNormalize(proposedArguments);
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    _validateContribution();
    final effects = await _delegate.describe(arguments, context);
    if (_fileRead is ToolSearchBinding) validateBinding();
    _fileRead?.validateDescription(arguments, context, effects);
    return effects;
  }

  @override
  void validateBinding() {
    _validateContribution();
    _delegate.validateBinding();
    _fileRead?.validateBinding();
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    // Tool streams are lazy, so check the generation when execution starts.
    _validateContribution();
    yield* _delegate.execute(arguments, context);
  }

  void _validateContribution() {
    try {
      _binding.validate();
    } on StaleExtensionBinding catch (error) {
      throw StaleToolBindingException(
        'The model-tool contributor generation is stale.',
        cause: error,
      );
    }
  }
}

// Internal to the kernel. In particular, public execute() on the materialized
// wrapper is not this dispatch path, even with the exact arguments and context.
Stream<ToolExecutionEvent> dispatchToolExecution(
  ToolInvocation invocation,
  EffectDescription effects,
) {
  final executable = invocation.tool.executable;
  if (executable is _ExtensionBoundExecutable && executable._dispatch != null) {
    return executable._dispatch(invocation, effects);
  }
  return executable.execute(invocation.arguments, invocation.context);
}

final class MaterializedTool {
  const MaterializedTool({
    required this.definition,
    required this.modelDefinition,
    required this.executable,
  });

  final ToolDefinition definition;
  final ModelToolDefinition modelDefinition;
  final ToolExecutable executable;
}

final class MaterializedToolSet {
  MaterializedToolSet(Iterable<MaterializedTool> tools)
    : tools = List<MaterializedTool>.unmodifiable(tools) {
    final Map<String, MaterializedTool> byAlias = <String, MaterializedTool>{};
    for (final MaterializedTool tool in this.tools) {
      final String alias = tool.modelDefinition.alias;
      if (byAlias.containsKey(alias)) {
        throw ToolMaterializationException(
          'Model tool alias is not unique in this materialization: $alias.',
        );
      }
      byAlias[alias] = tool;
    }
    _byAlias = Map<String, MaterializedTool>.unmodifiable(byAlias);
  }

  final List<MaterializedTool> tools;
  late final Map<String, MaterializedTool> _byAlias;

  MaterializedTool? byAlias(String alias) => _byAlias[alias];
}

final class ToolInvocation {
  ToolInvocation._({
    required this.id,
    required this.proposal,
    required this.tool,
    required this.arguments,
    required this.context,
  }) : canonicalArguments = _freezeMap(arguments.snapshot);

  final ToolInvocationId id;
  final ProviderToolProposal proposal;
  final MaterializedTool tool;
  final CanonicalToolArguments arguments;
  final ToolExecutionContext context;
  final Map<String, Object?> canonicalArguments;

  ToolId get toolId => tool.definition.id;
}

sealed class ToolProposalResolution {
  const ToolProposalResolution();
}

final class ResolvedToolProposal extends ToolProposalResolution {
  const ResolvedToolProposal(this.invocation);

  final ToolInvocation invocation;
}

final class RejectedToolProposal extends ToolProposalResolution {
  const RejectedToolProposal(this.failure);

  final ToolProposalFailure failure;
}

final class ToolInvocationResolver {
  const ToolInvocationResolver();

  Future<ToolProposalResolution> resolve({
    required ToolInvocationId invocationId,
    required ProviderToolProposal proposal,
    required MaterializedToolSet tools,
    required RunId runId,
    required SessionId sessionId,
  }) async {
    final MaterializedTool? tool = tools.byAlias(proposal.alias);
    if (tool == null) {
      return RejectedToolProposal(
        ToolProposalFailure(
          kind: ToolProposalFailureKind.unknownAlias,
          providerCallId: proposal.providerCallId,
          alias: proposal.alias,
          message: 'The proposed model tool alias is not available.',
        ),
      );
    }
    try {
      tool.executable.validateBinding();
      final CanonicalToolArguments arguments = await tool.executable
          .validateAndNormalize(proposal.arguments);
      // Validation may await plugin code; retain the exact live binding.
      tool.executable.validateBinding();
      return ResolvedToolProposal(
        ToolInvocation._(
          id: invocationId,
          proposal: proposal,
          tool: tool,
          arguments: arguments,
          context: ToolExecutionContext(
            runId: runId,
            sessionId: sessionId,
            toolInvocationId: invocationId.value,
          ),
        ),
      );
    } on StaleToolBindingException catch (error) {
      return RejectedToolProposal(
        ToolProposalFailure(
          kind: ToolProposalFailureKind.staleBinding,
          providerCallId: proposal.providerCallId,
          alias: proposal.alias,
          message: 'The proposed tool binding is stale.',
          cause: error,
        ),
      );
    } on ToolBindingUnavailableException catch (error) {
      return RejectedToolProposal(
        ToolProposalFailure(
          kind: ToolProposalFailureKind.bindingUnavailable,
          providerCallId: proposal.providerCallId,
          alias: proposal.alias,
          message: 'The proposed tool binding is unavailable.',
          cause: error,
        ),
      );
    } on FormatException catch (error) {
      return RejectedToolProposal(
        ToolProposalFailure(
          kind: ToolProposalFailureKind.invalidArguments,
          providerCallId: proposal.providerCallId,
          alias: proposal.alias,
          message: error.message.trim().isEmpty
              ? 'The proposed tool arguments are invalid.'
              : error.message,
          cause: error,
        ),
      );
    }
  }
}

final class ToolPolicyInput {
  const ToolPolicyInput({
    required this.invocation,
    required this.effects,
    required this.context,
  });

  final ToolInvocation invocation;
  final EffectDescription effects;
  final ToolExecutionContext context;
}

enum ToolPolicyDecision { allow, deny, ask }

abstract interface class ToolPolicy {
  FutureOr<ToolPolicyDecision> evaluate(ToolPolicyInput input);
}

final class ToolExecutionAlreadyStarted implements Exception {
  const ToolExecutionAlreadyStarted(this.invocationId);

  final ToolInvocationId invocationId;

  @override
  String toString() =>
      'ToolExecutionAlreadyStarted: Tool invocation $invocationId already started.';
}

final class ToolMaterializationException implements Exception {
  const ToolMaterializationException(this.message);

  final String message;

  @override
  String toString() => 'ToolMaterializationException: $message';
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
