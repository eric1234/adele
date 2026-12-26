part of 'adele_model_tool.dart';

enum ToolSearchOperation { discovery, content }

typedef AuthorizedFileDiscovery =
    Stream<EnvironmentFileDiscoveryResult> Function();
typedef AuthorizedContentSearch =
    Stream<EnvironmentContentSearchResult> Function();

/// One fixed operation per registration, for all three origins. Only authorized
/// dispatch supplies the matching callback. Calling it consumes the attempt;
/// listening starts the search. Result paths are relative to the scope's origin.
abstract interface class SingleSearchTool implements ToolExecutable {
  ToolSearchOperation get searchOperation;

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    AuthorizedFileDiscovery? discoverFiles,
    AuthorizedContentSearch? searchContent,
  });
}

/// Pure query data. Neither the profile nor a validated query grants access.
sealed class ToolSearchQuery {
  ToolSearchQuery._(this.scope, this.arguments);

  factory ToolSearchQuery.normalize(
    ToolSearchOperation operation,
    EnvironmentSearchProfile profile,
    Map<String, Object?> proposed,
  ) {
    final pattern = proposed['pattern'];
    if (pattern is! String ||
        proposed.entries.any(
          (entry) => switch (entry.key) {
            'pattern' => false,
            'path' => entry.value is! String,
            'includeIgnored' => entry.value is! bool,
            'limit' => entry.value is! int,
            'context' when operation == ToolSearchOperation.content =>
              entry.value is! int,
            _ => true,
          },
        )) {
      throw ToolArgumentValidationException(
        'Expected string pattern and optional string path, boolean includeIgnored, '
        'integer limit${operation == ToolSearchOperation.content ? ' and integer context' : ''}.',
      );
    }
    final scope = EnvironmentSearchScope.parse(
      proposed['path'] as String? ?? '',
    );
    final includeIgnored = proposed['includeIgnored'] as bool? ?? false;
    final limit = proposed['limit'] as int?;
    final context = proposed['context'] as int?;
    final arguments = CanonicalToolArguments({
      'path': scope.render(),
      'pattern': pattern,
      'includeIgnored': includeIgnored,
      'limit': ?limit,
      'context': ?context,
    });
    return switch (operation) {
      ToolSearchOperation.discovery => ToolFileDiscovery._(
        scope,
        arguments,
        EnvironmentFileDiscoveryRequest(
          expectedProfileId: profile.profileId,
          pattern: pattern,
          includeIgnored: includeIgnored,
          limit: limit ?? environmentFileDiscoveryLimit,
        ),
      ),
      ToolSearchOperation.content => ToolContentSearch._(
        scope,
        arguments,
        EnvironmentContentSearchRequest(
          expectedProfileId: profile.profileId,
          pattern: pattern,
          relativePath: scope.path,
          includeIgnored: includeIgnored,
          limit: limit ?? environmentContentSearchLimit,
          context: context ?? 0,
        ),
      ),
    };
  }

  /// Never silently repair a snapshot returned by a tool or retained for dispatch.
  factory ToolSearchQuery.canonical(
    ToolSearchOperation operation,
    EnvironmentSearchProfile profile,
    CanonicalToolArguments arguments,
  ) {
    final query = ToolSearchQuery.normalize(
      operation,
      profile,
      arguments.snapshot,
    );
    query.validateSnapshot(arguments);
    return query;
  }

  final EnvironmentSearchScope scope;
  final CanonicalToolArguments arguments;
  ToolSearchOperation get operation;

  void validateSnapshot(CanonicalToolArguments candidate) {
    final values = candidate.snapshot;
    if (values.length != arguments.snapshot.length ||
        // Dart numeric equality alone would also accept doubles from a delegate.
        arguments.snapshot.entries.any(
          (entry) =>
              entry.value != values[entry.key] ||
              (entry.value is int && values[entry.key] is! int),
        )) {
      throw const FormatException('Inconsistent canonical search arguments.');
    }
  }

  EffectTarget target(EnvironmentId environmentId) => EffectTarget(
    uri: Uri(
      scheme: 'adele-search',
      pathSegments: [
        '',
        'environment:${environmentId.value}',
        operation.name,
        scope.origin.name,
        ...scope.path.split('/'),
      ],
    ),
    scope: scope.origin == EnvironmentFileOrigin.workspace
        ? FileSystemScope.workspace
        : FileSystemScope.external,
  );

  void validateDescription(
    EnvironmentId environmentId,
    EffectDescription effects,
  ) {
    final expected = target(environmentId);
    if (effects.effects.length != 1 ||
        !effects.effects.contains(ToolEffect.fileRead) ||
        effects.uncertainty != EffectUncertainty.none ||
        effects.targets.length != 1 ||
        expected.scope != effects.targets.single.scope ||
        expected.uri != effects.targets.single.uri) {
      throw const FormatException('Inconsistent search description.');
    }
  }
}

final class ToolFileDiscovery extends ToolSearchQuery {
  ToolFileDiscovery._(super.scope, super.arguments, this._request) : super._();

  @override
  ToolSearchOperation get operation => ToolSearchOperation.discovery;
  final EnvironmentFileDiscoveryRequest _request;

  EnvironmentFileDiscoveryRequest? get workspaceRootRequest =>
      scope.origin == EnvironmentFileOrigin.workspace && scope.path.isEmpty
      ? _request
      : null;

  EnvironmentScopedFileDiscoveryRequest get scopedRequest =>
      EnvironmentScopedFileDiscoveryRequest(
        expectedProfileId: _request.expectedProfileId,
        scope: scope,
        pattern: _request.pattern,
        includeIgnored: _request.includeIgnored,
        limit: _request.limit,
      );
}

final class ToolContentSearch extends ToolSearchQuery {
  ToolContentSearch._(super.scope, super.arguments, this._request) : super._();

  @override
  ToolSearchOperation get operation => ToolSearchOperation.content;
  final EnvironmentContentSearchRequest _request;

  EnvironmentContentSearchRequest? get workspaceRequest =>
      scope.origin == EnvironmentFileOrigin.workspace ? _request : null;

  EnvironmentExternalContentSearchRequest get externalRequest =>
      EnvironmentExternalContentSearchRequest(
        expectedProfileId: _request.expectedProfileId,
        scope: scope,
        pattern: _request.pattern,
        includeIgnored: _request.includeIgnored,
        limit: _request.limit,
        context: _request.context,
      );
}
