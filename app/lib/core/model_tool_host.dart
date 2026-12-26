import 'dart:async';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart' show AdeleProtocolException;
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart'
    show
        ModelToolComposer,
        ToolFileReadBinding,
        ToolSearchBinding,
        ToolCatalog,
        ToolInvocation;

import 'product_lifecycle.dart';

part 'model_tool_external_read.dart';
part 'model_tool_search.dart';

Future<ToolCatalog> buildModelToolCatalogForSession({
  required SessionId sessionId,
  required EnvironmentRuntime environmentRuntime,
  required ExtensionRegistry extensions,
}) {
  final context = SessionModelToolHostContext(
    sessionId: sessionId,
    environmentRuntime: environmentRuntime,
  );
  return ModelToolComposer(extensions).materialize(
    context,
    bindSingleFileRead: (binding, tool) async => _SessionSingleFileRead(
      binding,
      (await context._requireEnvironmentFacets()).authority,
      tool,
    ),
    bindSearch: (binding, tool) async {
      final operation = tool.searchOperation;
      final profile = await context
          .requireHostService<EnvironmentSearchProfile>();
      final authority = (await context._requireEnvironmentFacets()).authority;
      return _SessionSearch(binding, authority, tool, operation, profile);
    },
  );
}

final class SessionModelToolHostContext implements ModelToolHostContext {
  SessionModelToolHostContext({
    required this.sessionId,
    required EnvironmentRuntime environmentRuntime,
  }) : _environmentRuntime = environmentRuntime;

  @override
  final SessionId sessionId;
  final EnvironmentRuntime _environmentRuntime;
  Future<_SessionEnvironmentFacets>? _environmentFacets;

  @override
  Future<T> requireHostService<T extends Object>() async {
    if (T == AuthorizedEnvironmentAuthority) {
      return (await _requireEnvironmentFacets()).authority as T;
    }
    if (T == AuthorizedEnvironmentFileSystem) {
      return (await _requireEnvironmentFacets()).authority as T;
    }
    if (T == AuthorizedEnvironmentFileReadFacet) {
      return (await _requireEnvironmentFacets()).read as T;
    }
    if (T == AuthorizedEnvironmentFileMutationFacet) {
      return (await _requireEnvironmentFacets()).mutation as T;
    }
    if (T == AuthorizedEnvironmentProcessFacet) {
      return (await _requireEnvironmentFacets()).process as T;
    }
    if (T == AuthorizedEnvironmentSearchDescriptionFacet) {
      return (await _requireEnvironmentFacets()).searchDescription as T;
    }
    if (T == EnvironmentSearchProfile) {
      final facets = await _requireEnvironmentFacets();
      final profile = await facets.searchProfile;
      facets.authority.validateBinding();
      return profile as T;
    }
    if (T == AuthorizedEnvironmentSearchFacet) {
      return (await _requireEnvironmentFacets()).search as T;
    }
    if (T == AuthorizedEnvironmentShellDescriptionFacet) {
      return (await _requireEnvironmentFacets()).shellDescription as T;
    }
    if (T == AuthorizedEnvironmentShellFacet) {
      return (await _requireEnvironmentFacets()).shell as T;
    }
    throw StateError('No Session host service is registered for $T.');
  }

  Future<_SessionEnvironmentFacets> _requireEnvironmentFacets() =>
      _environmentFacets ??= _materializeEnvironmentFacets();

  Future<_SessionEnvironmentFacets> _materializeEnvironmentFacets() async {
    final SessionEnvironmentAuthority authority = _environmentRuntime.store
        .requireSessionAuthority(sessionId);
    final EnvironmentMaterialization materialization = await _environmentRuntime
        .materialize(authority.environmentId);
    if (materialization.environment.taskId != authority.taskId) {
      throw StateError(
        'Session $sessionId has inconsistent Task and Environment authority.',
      );
    }
    final _SessionEnvironmentAuthority environmentAuthority =
        _SessionEnvironmentAuthority(
          authority: authority,
          materialization: materialization,
        );
    return _SessionEnvironmentFacets(environmentAuthority);
  }
}

final class _SessionEnvironmentFacets {
  _SessionEnvironmentFacets(this.authority)
    : read = _SessionEnvironmentFileReadFacet(authority),
      mutation = _SessionEnvironmentFileMutationFacet(authority),
      process = _SessionEnvironmentProcessFacet(authority),
      searchDescription = _SessionEnvironmentSearchDescriptionFacet(authority),
      search = _SessionEnvironmentSearchFacet(authority),
      shellDescription = _SessionEnvironmentShellDescriptionFacet(authority),
      shell = _SessionEnvironmentShellFacet(authority);

  final _SessionEnvironmentAuthority authority;
  final AuthorizedEnvironmentFileReadFacet read;
  final AuthorizedEnvironmentFileMutationFacet mutation;
  final AuthorizedEnvironmentProcessFacet process;
  final AuthorizedEnvironmentSearchDescriptionFacet searchDescription;
  // A shared catalog observation, not a cache on ordinary describeSearch().
  late final Future<EnvironmentSearchProfile> searchProfile = searchDescription
      .describeSearch();
  final AuthorizedEnvironmentSearchFacet search;
  final AuthorizedEnvironmentShellDescriptionFacet shellDescription;
  final AuthorizedEnvironmentShellFacet shell;
}

enum _StreamKind { directProcess, shell, search }

final class _SessionEnvironmentAuthority
    implements AuthorizedEnvironmentFileSystem {
  const _SessionEnvironmentAuthority({
    required SessionEnvironmentAuthority authority,
    required EnvironmentMaterialization materialization,
  }) : _authority = authority,
       _materialization = materialization;

  final SessionEnvironmentAuthority _authority;
  final EnvironmentMaterialization _materialization;

  @override
  SessionId get sessionId => _authority.sessionId;

  @override
  EnvironmentId get environmentId => _authority.environmentId;

  @override
  void validateBinding() {
    try {
      _materialization.validateBinding();
    } on ProviderUnavailable catch (error) {
      if (error.stale) {
        throw AuthorizedEnvironmentBindingStale(
          'The authorized Environment provider generation is stale.',
          cause: error,
        );
      }
      throw AuthorizedEnvironmentBindingUnavailable(
        'The authorized Environment provider is unavailable.',
        cause: error,
      );
    } on ProviderEndpointUnavailable catch (error) {
      throw AuthorizedEnvironmentBindingUnavailable(
        'The authorized Environment provider endpoint is unavailable.',
        cause: error,
      );
    }
  }

  Future<EnvironmentTextFile> readFile(String relativePath) => _perform(
    () => _materialization.provider.readFile(
      _authority.environmentId,
      relativePath,
    ),
  );

  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) =>
      _perform(
        () => _materialization.provider.readDirectory(
          _authority.environmentId,
          relativePath,
        ),
      );

  Future<EnvironmentTextFileCreation> createTextFile(
    String relativePath,
    String text,
  ) => _perform(
    () => _materialization.provider.createTextFile(
      _authority.environmentId,
      relativePath,
      text,
    ),
  );

  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) {
    return _perform(
      () => _materialization.provider.replaceExistingTextFile(
        _authority.environmentId,
        relativePath,
        replacementText,
        expectedRevision,
      ),
    );
  }

  Future<void> deleteExistingTextFile(
    String relativePath,
    String expectedRevision,
  ) => _perform(
    () => _materialization.provider.deleteExistingTextFile(
      _authority.environmentId,
      relativePath,
      expectedRevision,
    ),
  );

  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  ) => _performStream(
    _StreamKind.directProcess,
    () => _materialization.provider.runForegroundProcess(
      _authority.environmentId,
      request,
    ),
  );

  EnvironmentSearchProvider get _searchProvider {
    final provider = _materialization.provider;
    if (provider is EnvironmentSearchProvider) {
      return provider as EnvironmentSearchProvider;
    }
    throw const EnvironmentFailure(
      code: environmentSearchUnavailableCode,
      message: 'This Environment provider does not support search.',
      details: <String, Object?>{},
    );
  }

  Future<EnvironmentSearchProfile> describeSearch() => _perform(
    () => _searchProvider.describeSearch(environmentId),
    validateOnSettlement: true,
  );

  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentFileDiscoveryRequest request,
  ) => _performStream(
    _StreamKind.search,
    () => _searchProvider
        .discoverFiles(environmentId, request)
        .map(request.validateResult),
  );

  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentContentSearchRequest request,
  ) => _performStream(_StreamKind.search, () {
    // Only the one-shot callback binds a radius to an authorized query.
    if (request.context != 0) {
      throw StateError('Search context requires an authorized single search.');
    }
    return _searchProvider
        .searchContent(environmentId, request)
        .map(request.validateResult);
  });

  EnvironmentShellProvider get _shellProvider {
    final provider = _materialization.provider;
    if (provider is EnvironmentShellProvider) {
      return provider as EnvironmentShellProvider;
    }
    throw const EnvironmentFailure(
      code: environmentShellUnavailableCode,
      message: 'This Environment provider does not support shell commands.',
      details: <String, Object?>{},
    );
  }

  Future<EnvironmentShellProfile> describeShell() => _perform(
    () => _shellProvider.describeShell(environmentId),
    validateOnSettlement: true,
  );

  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  ) => _performStream(
    _StreamKind.shell,
    () => _shellProvider.runShellCommand(_authority.environmentId, request),
  );

  void Function() onRetire(void Function() observer) {
    validateBinding();
    return _materialization.binding.onRetire(observer);
  }

  Future<T> _perform<T>(
    Future<T> Function() operation, {
    bool validateOnSettlement = false,
  }) async {
    validateBinding();
    try {
      return await operation();
    } on ProviderUnavailable catch (error) {
      if (error.stale) {
        throw AuthorizedEnvironmentBindingStale(
          'The authorized Environment provider generation is stale.',
          cause: error,
        );
      }
      throw AuthorizedEnvironmentBindingUnavailable(
        'The authorized Environment provider is unavailable.',
        cause: error,
      );
    } on ProviderEndpointUnavailable catch (error) {
      throw AuthorizedEnvironmentBindingUnavailable(
        'The authorized Environment provider endpoint is unavailable.',
        cause: error,
      );
    } finally {
      // Retirement fences both successful discovery and unavailable results.
      if (validateOnSettlement) validateBinding();
    }
  }

  Stream<T> _performStream<T extends Object>(
    _StreamKind kind,
    Stream<T> Function() operation, {
    _FileReadExecution? execution,
  }) {
    void validateSearch() {
      if (execution != null) {
        execution.validate();
      } else {
        validateBinding();
      }
    }

    Object mapError(Object error) {
      if (kind == _StreamKind.search) {
        // Even a declared search failure must come from the live binding.
        try {
          validateSearch();
        } on Object catch (bindingError) {
          return bindingError;
        }
      }
      if (error is ProviderUnavailable) {
        return error.stale
            ? AuthorizedEnvironmentBindingStale(
                'The authorized Environment provider generation is stale.',
                cause: error,
              )
            : AuthorizedEnvironmentBindingUnavailable(
                'The authorized Environment provider is unavailable.',
                cause: error,
              );
      }
      if (error is ProviderEndpointUnavailable) {
        return AuthorizedEnvironmentBindingUnavailable(
          'The authorized Environment provider endpoint is unavailable.',
          cause: error,
        );
      }
      if (kind == _StreamKind.search || error is EnvironmentFailure) {
        return error;
      }
      try {
        validateBinding();
      } on AuthorizedEnvironmentBindingStale {
        return AuthorizedEnvironmentBindingStale(
          'The authorized Environment provider generation became stale '
          'during the process stream.',
          cause: error,
        );
      } on AuthorizedEnvironmentBindingUnavailable {
        return AuthorizedEnvironmentBindingUnavailable(
          'The authorized Environment provider became unavailable during '
          'the process stream.',
          cause: error,
        );
      } on Object {
        // Revalidation is only used to recognize binding lifecycle changes.
      }
      return error;
    }

    late final StreamController<T> controller;
    StreamSubscription<T>? subscription;
    Future<void>? cancellation;
    void Function()? detachRetirement;
    T? searchResult;
    var terminated = false;
    var failed = false;

    Future<void> cancel() {
      terminated = true;
      detachRetirement?.call();
      execution?.cancelSearch = null;
      final current = subscription;
      if (current == null) return Future<void>.value();
      final pending = cancellation ??= Future<void>.sync(current.cancel);
      if (!failed && execution == null) return pending;
      // cancelOnError must deliver the primary failure even if cleanup stalls.
      unawaited(pending.catchError((Object _) {}));
      return Future<void>.value();
    }

    void fail(Object error, StackTrace stackTrace) {
      if (terminated) return;
      failed = true;
      unawaited(cancel());
      controller.addError(error, stackTrace);
      unawaited(controller.close());
    }

    // Forward cancellation directly, even while the provider produces no output.
    controller = StreamController<T>(
      sync: true,
      onListen: () {
        try {
          if (execution != null) {
            execution.validate();
            execution.cancelSearch = (error) => fail(error, StackTrace.current);
          } else if (kind == _StreamKind.directProcess) {
            validateBinding();
          } else {
            detachRetirement = onRetire(() {
              fail(
                const AuthorizedEnvironmentBindingStale(
                  'The authorized Environment provider generation retired.',
                ),
                StackTrace.current,
              );
            });
          }
        } on Object catch (error, stackTrace) {
          fail(error, stackTrace);
          return;
        }
        try {
          final source = operation();
          // A native provider can retire synchronously while returning its stream.
          if (terminated) return;
          execution?.validate();
          if (terminated) return;
          subscription = source.listen(
            (event) {
              if (terminated) return;
              if (kind != _StreamKind.search) {
                controller.add(event);
              } else if (searchResult != null) {
                fail(
                  mapError(
                    const AdeleProtocolException('Duplicate search result.'),
                  ),
                  StackTrace.current,
                );
              } else {
                searchResult = event;
              }
            },
            onError: (Object error, StackTrace stackTrace) =>
                fail(mapError(error), stackTrace),
            onDone: () {
              if (terminated) return;
              // A search item is provisional until clean EOF, even for a
              // native provider with no generated transport checking cardinality.
              if (kind == _StreamKind.search) {
                try {
                  validateSearch();
                  if (searchResult == null) {
                    throw const AdeleProtocolException(
                      'Missing search result.',
                    );
                  }
                } on Object catch (error, stackTrace) {
                  fail(error, stackTrace);
                  return;
                }
              }
              if (terminated) return;
              terminated = true;
              detachRetirement?.call();
              execution?.cancelSearch = null;
              if (searchResult != null) controller.add(searchResult!);
              unawaited(controller.close());
            },
          );
          if (terminated) {
            unawaited(cancel().catchError((Object _) {}));
          } else if (controller.isPaused) {
            subscription!.pause();
          }
        } on Object catch (error, stackTrace) {
          fail(mapError(error), stackTrace);
        }
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: cancel,
    );
    return controller.stream;
  }
}

final class _SessionEnvironmentFileReadFacet
    implements AuthorizedEnvironmentFileReadFacet {
  const _SessionEnvironmentFileReadFacet(this._authority);

  final _SessionEnvironmentAuthority _authority;

  @override
  SessionId get sessionId => _authority.sessionId;

  @override
  EnvironmentId get environmentId => _authority.environmentId;

  @override
  void validateBinding() => _authority.validateBinding();

  @override
  Future<EnvironmentTextFile> readFile(String relativePath) =>
      _authority.readFile(relativePath);

  @override
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) =>
      _authority.readDirectory(relativePath);
}

final class _SessionEnvironmentFileMutationFacet
    implements AuthorizedEnvironmentFileMutationFacet {
  const _SessionEnvironmentFileMutationFacet(this._authority);

  final _SessionEnvironmentAuthority _authority;

  @override
  SessionId get sessionId => _authority.sessionId;

  @override
  EnvironmentId get environmentId => _authority.environmentId;

  @override
  void validateBinding() => _authority.validateBinding();

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    String relativePath,
    String text,
  ) => _authority.createTextFile(relativePath, text);

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) => _authority.replaceExistingTextFile(
    relativePath,
    replacementText,
    expectedRevision,
  );

  @override
  Future<void> deleteExistingTextFile(
    String relativePath,
    String expectedRevision,
  ) => _authority.deleteExistingTextFile(relativePath, expectedRevision);
}

final class _SessionEnvironmentProcessFacet
    implements AuthorizedEnvironmentProcessFacet {
  const _SessionEnvironmentProcessFacet(this._authority);

  final _SessionEnvironmentAuthority _authority;

  @override
  SessionId get sessionId => _authority.sessionId;

  @override
  EnvironmentId get environmentId => _authority.environmentId;

  @override
  void validateBinding() => _authority.validateBinding();

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  ) => _authority.runForegroundProcess(request);
}

abstract base class _SessionEnvironmentFacet
    implements AuthorizedEnvironmentAuthority {
  const _SessionEnvironmentFacet(this._authority);

  final _SessionEnvironmentAuthority _authority;

  @override
  SessionId get sessionId => _authority.sessionId;

  @override
  EnvironmentId get environmentId => _authority.environmentId;

  @override
  void validateBinding() => _authority.validateBinding();
}

final class _SessionEnvironmentSearchDescriptionFacet
    extends _SessionEnvironmentFacet
    implements AuthorizedEnvironmentSearchDescriptionFacet {
  const _SessionEnvironmentSearchDescriptionFacet(super.authority);

  @override
  Future<EnvironmentSearchProfile> describeSearch() =>
      _authority.describeSearch();
}

final class _SessionEnvironmentSearchFacet extends _SessionEnvironmentFacet
    implements AuthorizedEnvironmentSearchFacet {
  const _SessionEnvironmentSearchFacet(super.authority);

  @override
  void Function() onRetire(void Function() observer) =>
      _authority.onRetire(observer);

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentFileDiscoveryRequest request,
  ) => _authority.discoverFiles(request);

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentContentSearchRequest request,
  ) => _authority.searchContent(request);
}

final class _SessionEnvironmentShellDescriptionFacet
    extends _SessionEnvironmentFacet
    implements AuthorizedEnvironmentShellDescriptionFacet {
  const _SessionEnvironmentShellDescriptionFacet(super.authority);

  @override
  Future<EnvironmentShellProfile> describeShell() => _authority.describeShell();
}

final class _SessionEnvironmentShellFacet extends _SessionEnvironmentFacet
    implements AuthorizedEnvironmentShellFacet {
  const _SessionEnvironmentShellFacet(super.authority);

  @override
  void Function() onRetire(void Function() observer) =>
      _authority.onRetire(observer);

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  ) => _authority.runShellCommand(request);
}
