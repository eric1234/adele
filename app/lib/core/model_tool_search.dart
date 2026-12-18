part of 'model_tool_host.dart';

final class _SessionSearch extends _SessionFileRead
    implements ToolSearchBinding {
  const _SessionSearch(
    super.binding,
    super.authority,
    this._tool,
    this._operation,
    this._profile,
  );

  final SingleSearchTool _tool;
  final ToolSearchOperation _operation;
  final EnvironmentSearchProfile _profile;

  @override
  Future<CanonicalToolArguments> validateAndNormalize(
    Map<String, Object?> proposed,
  ) async {
    // A delegate cannot silently discard selectors or change the proposed query.
    final query = ToolSearchQuery.normalize(_operation, _profile, proposed);
    final arguments = await _tool.validateAndNormalize(proposed);
    query.validateSnapshot(arguments);
    return arguments;
  }

  @override
  void validateDescription(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
    EffectDescription effects,
  ) {
    _validateSession(context);
    _query(arguments, effects);
  }

  ToolSearchQuery _query(
    CanonicalToolArguments arguments,
    EffectDescription effects,
  ) =>
      ToolSearchQuery.canonical(_operation, _profile, arguments)
        ..validateDescription(_authority.environmentId, effects);

  @override
  Stream<ToolExecutionEvent> execute(
    ToolInvocation invocation,
    EffectDescription effects,
  ) {
    final execution = _FileReadExecution(this, invocation);
    Stream<T> attempt<T extends Object>(Stream<T> Function() open) {
      execution.reserve();
      return _authority._performStream(
        _StreamKind.search,
        open,
        execution: execution,
      );
    }

    return execution.run(() {
      final query = _query(invocation.arguments, effects);
      return switch (query) {
        ToolFileDiscovery() => _tool.execute(
          invocation.arguments,
          invocation.context,
          discoverFiles: () => attempt(() => _discover(query)),
        ),
        ToolContentSearch() => _tool.execute(
          invocation.arguments,
          invocation.context,
          searchContent: () => attempt(() => _search(query)),
        ),
      };
    });
  }

  Stream<EnvironmentFileDiscoveryResult> _discover(ToolFileDiscovery query) {
    final provider = _authority._searchProvider;
    final id = _authority.environmentId;
    final root = query.workspaceRootRequest;
    if (root != null) {
      return provider.discoverFiles(id, root).map(root.validateResult);
    }
    if (provider is! EnvironmentScopedFileDiscoveryProvider) {
      throw const EnvironmentFailure(
        code: environmentScopedFileDiscoveryUnavailableCode,
        message:
            'This Environment provider does not support scoped file discovery.',
        details: {},
      );
    }
    final request = query.scopedRequest;
    return provider
        .discoverScopedFiles(id, request)
        .map((result) => request.validateResult(result).files);
  }

  Stream<EnvironmentContentSearchResult> _search(ToolContentSearch query) {
    final provider = _authority._searchProvider;
    final id = _authority.environmentId;
    final workspace = query.workspaceRequest;
    if (workspace != null) {
      return provider.searchContent(id, workspace).map((result) {
        workspace.validateResult(result);
        // Workspace replies have no scope echo. Like an external result, they
        // can name the file itself or descendants of a directory, never both.
        final path = workspace.relativePath;
        final matches = result.matches;
        if (path.isNotEmpty && matches.isNotEmpty) {
          final exact = matches.first.path == path;
          for (final match in matches) {
            if (exact ? match.path != path : !match.path.startsWith('$path/')) {
              throw const AdeleProtocolException(
                'Content search scope mismatch.',
              );
            }
          }
        }
        return result;
      });
    }
    if (provider is! EnvironmentExternalContentSearchProvider) {
      throw const EnvironmentFailure(
        code: environmentExternalContentSearchUnavailableCode,
        message:
            'This Environment provider does not support external content search.',
        details: {},
      );
    }
    final request = query.externalRequest;
    return provider
        .searchExternalContent(id, request)
        .map((result) => request.validateResult(result).content);
  }
}
