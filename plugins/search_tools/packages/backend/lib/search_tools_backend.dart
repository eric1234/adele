/// Remote Search Tools over operation-scoped, host-authorized search.
library;

import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_model_tool/remote_model_tool.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:adele_product/adele_product.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';

final class SearchToolsBackend implements RemoteModelToolService {
  const SearchToolsBackend(this._hostRequests);

  final AdeleHostRequestMultiplexer _hostRequests;

  @override
  Future<List<RemoteToolDescriptor>> materialize(
    RemoteModelToolMaterialization materialization,
  ) async {
    final profile = materialization.searchProfile?.toLocal();
    if (profile == null) return const [];
    return [
      for (final registration in [
        SearchExecutable.unbound(profile).registration,
        GlobExecutable.unbound(profile).registration,
      ])
        RemoteToolDescriptor.fromLocal(
          registration,
          routeId: _route(registration.definition.id, profile),
          executionHostServices: [_serviceId(registration.definition.id)],
        ),
    ];
  }

  @override
  Future<RemoteCanonicalToolArguments> validateAndNormalize(
    String routeId,
    Map<String, Object?> proposedArguments,
  ) async {
    final tool = _SearchRoute.parse(routeId).tool();
    try {
      return RemoteCanonicalToolArguments.fromLocal(
        await tool.validateAndNormalize(proposedArguments),
      );
    } on ToolArgumentValidationException catch (error) {
      throw RemoteToolArgumentValidationFailure(
        code: 'invalid_arguments',
        message: error.message,
        details: const {},
      );
    }
  }

  @override
  Future<RemoteEffectDescription> describe(
    String routeId,
    RemoteCanonicalToolArguments arguments,
    String sessionId,
    String runId,
    String toolInvocationId,
    String? environmentId,
  ) async {
    final route = _SearchRoute.parse(routeId);
    final authority = _OperationAuthority(sessionId, environmentId);
    return RemoteEffectDescription.fromLocal(
      await route
          .tool(authority)
          .describe(
            arguments.toLocal(),
            ToolExecutionContext(
              sessionId: authority.sessionId,
              runId: RunId(runId),
              toolInvocationId: toolInvocationId,
            ),
          ),
    );
  }

  @override
  Stream<RemoteToolExecutionEvent> execute(
    String routeId,
    RemoteCanonicalToolArguments arguments,
    String sessionId,
    String runId,
    String toolInvocationId,
    String? environmentId,
    String? hostInvocationContext,
  ) async* {
    final route = _SearchRoute.parse(routeId);
    if (hostInvocationContext == null) {
      throw StateError(
        'Search requires an authorized host invocation context.',
      );
    }
    final authority = _OperationAuthority(sessionId, environmentId);
    final channel = _hostRequests.bind(
      hostInvocationContext: hostInvocationContext,
      serviceId: _serviceId(route.id),
    );
    final tool = route.tool(authority);
    yield* tool
        .execute(
          arguments.toLocal(),
          ToolExecutionContext(
            sessionId: authority.sessionId,
            runId: RunId(runId),
            toolInvocationId: toolInvocationId,
          ),
          discoverFiles: tool.searchOperation == ToolSearchOperation.discovery
              ? AuthorizedEnvironmentSingleFileDiscoveryServiceClient(
                  channel,
                ).discoverAuthorizedFiles
              : null,
          searchContent: tool.searchOperation == ToolSearchOperation.content
              ? AuthorizedEnvironmentSingleContentSearchServiceClient(
                  channel,
                ).searchAuthorizedContent
              : null,
        )
        .map(RemoteToolExecutionEvent.fromLocal);
  }
}

String _serviceId(ToolId tool) => tool == globToolId
    ? authorizedEnvironmentSingleFileDiscoveryServiceId
    : authorizedEnvironmentSingleContentSearchServiceId;

// One immutable observation per descriptor. No Environment selector or grant:
// the host checks this precondition against the exact invocation's capture.
String _route(ToolId tool, EnvironmentSearchProfile profile) {
  final payload = jsonEncode([
    profile.profileId,
    profile.engine,
    profile.version,
  ]);
  return '${tool.value}/search-v1:${base64Url.encode(utf8.encode(payload))}';
}

final class _SearchRoute {
  _SearchRoute(this.id, this.profile);

  factory _SearchRoute.parse(String route) {
    // Profile fields are bounded ASCII tokens (256 + 64 + 64 characters).
    if (route.length > 1024) {
      throw const FormatException('Oversized Search route.');
    }
    final parts = route.split('/search-v1:');
    if (parts.length != 2 ||
        (parts.first != searchToolId.value &&
            parts.first != globToolId.value)) {
      throw const FormatException('Unknown Search route.');
    }
    final id = parts.first == searchToolId.value ? searchToolId : globToolId;
    final value = jsonDecode(utf8.decode(base64Url.decode(parts.last)));
    if (value case [
      final String profileId,
      final String engine,
      final String version,
    ]) {
      final profile = EnvironmentSearchProfile(
        profileId: profileId,
        engine: engine,
        version: version,
      );
      if (_route(id, profile) == route) return _SearchRoute(id, profile);
    }
    throw const FormatException('Invalid or noncanonical Search route.');
  }

  final ToolId id;
  final EnvironmentSearchProfile profile;

  SingleSearchTool tool([AuthorizedEnvironmentAuthority? authority]) {
    if (id == globToolId) {
      return authority == null
          ? GlobExecutable.unbound(profile)
          : GlobExecutable(authority, profile);
    }
    return authority == null
        ? SearchExecutable.unbound(profile)
        : SearchExecutable(authority, profile);
  }
}

final class _OperationAuthority implements AuthorizedEnvironmentAuthority {
  _OperationAuthority(String sessionId, String? environmentId)
    : sessionId = SessionId(sessionId),
      environmentId = EnvironmentId(
        environmentId ??
            (throw StateError('Search requires a captured Environment ID.')),
      );

  @override
  final SessionId sessionId;

  @override
  final EnvironmentId environmentId;

  // The host owns exact binding validation and operation retirement.
  @override
  void validateBinding() {}
}
