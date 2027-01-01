part of 'model_tool_host.dart';

/// Adapts transport only; tool multiplicity and collisions remain composer-owned.
final class RemoteModelToolAdapter
    implements RemoteExtensionAdapter<ModelToolContribution> {
  const RemoteModelToolAdapter();

  @override
  ExtensionPoint<ModelToolContribution> get point => modelToolContributions;

  @override
  ModelToolContribution createContribution(RemoteExtensionContext remote) {
    if (remote.exposure.serviceId != remoteModelToolServiceId) {
      throw const ExtensionContractException('Unsupported model-tool service.');
    }
    final metadata = remote.exposure.metadata;
    final services = metadata['hostServices'];
    if (metadata.length != 1 || services is! List<Object?>) {
      throw const ExtensionContractException(
        'Model-tool metadata requires only a hostServices list.',
      );
    }
    if (services.toSet().length != services.length ||
        services.any((service) => !_knownHostServices.contains(service))) {
      throw const ExtensionContractException(
        'Unsupported or duplicate model-tool host service.',
      );
    }
    if (services.contains(authorizedEnvironmentExternalFileReadServiceId) &&
        !services.contains(authorizedEnvironmentReadServiceId)) {
      throw const ExtensionContractException(
        'External file reads require the workspace read dependency.',
      );
    }
    return _RemoteModelTools(
      remote,
      Set<String>.unmodifiable(services.cast<String>()),
    );
  }
}

const _singleSearchOperations = {
  authorizedEnvironmentSingleFileDiscoveryServiceId:
      ToolSearchOperation.discovery,
  authorizedEnvironmentSingleContentSearchServiceId:
      ToolSearchOperation.content,
};

const _dispatchServices = {
  authorizedEnvironmentSystemProgramServiceId,
  authorizedEnvironmentPathInspectionServiceId,
};

final _knownHostServices = {
  ..._singleSearchOperations.keys,
  ..._dispatchServices,
  authorizedEnvironmentReadServiceId,
  authorizedEnvironmentExternalFileReadServiceId,
  authorizedEnvironmentSearchServiceId,
  authorizedEnvironmentMutationServiceId,
  authorizedEnvironmentProcessServiceId,
  authorizedEnvironmentShellServiceId,
};

final class _RemoteModelTools implements ModelToolContribution {
  const _RemoteModelTools(this.remote, this.hostServices);

  final RemoteExtensionContext remote;
  final Set<String> hostServices;

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async {
    remote.validate();
    final files = hostServices.contains(authorizedEnvironmentReadServiceId)
        ? await context.requireHostService<AuthorizedEnvironmentFileReadFacet>()
        : null;
    final mutations =
        hostServices.contains(authorizedEnvironmentMutationServiceId)
        ? await context
              .requireHostService<AuthorizedEnvironmentFileMutationFacet>()
        : null;
    final process = hostServices.contains(authorizedEnvironmentProcessServiceId)
        ? await context.requireHostService<AuthorizedEnvironmentProcessFacet>()
        : null;
    // Keep the materialization private. No executable Session service or
    // provider lookup is exposed to native contributions or catalog callers.
    _SessionEnvironmentAuthority? dispatchAuthority;
    if (hostServices.any(_dispatchServices.contains)) {
      if (context is! SessionModelToolHostContext) {
        throw StateError('Authorized dispatch requires the Session tool host.');
      }
      dispatchAuthority = (await context._requireEnvironmentFacets()).authority;
    }
    final wantsShell = hostServices.contains(
      authorizedEnvironmentShellServiceId,
    );
    final shellDescription = wantsShell
        ? await context
              .requireHostService<AuthorizedEnvironmentShellDescriptionFacet>()
        : null;
    final shell = wantsShell
        ? await context.requireHostService<AuthorizedEnvironmentShellFacet>()
        : null;
    final singleSearch = hostServices.any(_singleSearchOperations.containsKey);
    final workspaceSearch = hostServices.contains(
      authorizedEnvironmentSearchServiceId,
    );
    final searchDescription = workspaceSearch && !singleSearch
        ? await context
              .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>()
        : null;
    // Even a single-search-only exposure needs the Session identity and lifetime.
    final search = workspaceSearch || singleSearch
        ? await context.requireHostService<AuthorizedEnvironmentSearchFacet>()
        : null;
    final authorities = <AuthorizedEnvironmentAuthority>[
      ?files,
      ?mutations,
      ?process,
      ?dispatchAuthority,
      ?shellDescription,
      ?shell,
      ?searchDescription,
      ?search,
    ];
    if (authorities.any(
      (authority) => authority.sessionId != context.sessionId,
    )) {
      throw StateError('The Environment authority belongs to another Session.');
    }
    if (authorities.map((authority) => authority.environmentId).toSet().length >
        1) {
      throw StateError(
        'Captured Environment facets must share an Environment.',
      );
    }
    void validateCapture() {
      remote.validate();
      for (final authority in authorities) {
        authority.validateBinding();
      }
    }

    // Neither a profile nor declared absence survives a stale capture.
    Future<T?> discover<T>(
      Future<T> Function() describe,
      String unavailable,
    ) async {
      validateCapture();
      try {
        return await describe();
      } on EnvironmentFailure catch (error) {
        if (error.code != unavailable) rethrow;
        return null;
      } finally {
        validateCapture();
      }
    }

    final shellProfile = shellDescription == null
        ? null
        : await discover(
            shellDescription.describeShell,
            environmentShellUnavailableCode,
          );
    final searchProfile = search == null
        ? null
        : await discover(
            singleSearch
                ? context.requireHostService<EnvironmentSearchProfile>
                : searchDescription!.describeSearch,
            environmentSearchUnavailableCode,
          );
    final binding = _ModelToolBinding(
      remote,
      context.sessionId,
      files,
      mutations,
      process,
      dispatchAuthority,
      shell,
      shellProfile,
      search,
      searchProfile,
    );
    // Capturing host dependencies does not grant the backend invocation authority.
    final descriptors = await binding.invoke(
      () => RemoteModelToolServiceClient(remote.channel).materialize(
        RemoteModelToolMaterialization(
          sessionId: context.sessionId.value,
          environmentId: binding.environmentId?.value,
          shellProfile: shellProfile == null
              ? null
              : RemoteEnvironmentShellProfile.fromLocal(shellProfile),
          searchProfile: searchProfile == null
              ? null
              : RemoteEnvironmentSearchProfile.fromLocal(searchProfile),
        ),
      ),
    );
    // Description facets are only needed until descriptor publication.
    shellDescription?.validateBinding();
    searchDescription?.validateBinding();
    final registrations = <ToolRegistration>[];
    for (final descriptor in descriptors) {
      final services = descriptor.executionHostServices;
      if (services.toSet().length != services.length ||
          services.any(
            (service) =>
                !_knownHostServices.contains(service) ||
                !hostServices.contains(service),
          )) {
        throw const ExtensionContractException(
          'Tool execution host services must be unique, known captured dependencies.',
        );
      }
      final singleFile = services.contains(
        authorizedEnvironmentExternalFileReadServiceId,
      );
      if (singleFile &&
          (services.length != 2 ||
              !services.contains(authorizedEnvironmentReadServiceId))) {
        throw const ExtensionContractException(
          'Single-file tools require only workspace and external reads.',
        );
      }
      if (services.length > 1 &&
          services.any(_singleSearchOperations.containsKey)) {
        throw const ExtensionContractException(
          'A single search must be the only execution service.',
        );
      }
      final operation = _singleSearchOperations[services.singleOrNull];
      final dispatch = services.any(_dispatchServices.contains);
      if (dispatch && !services.every(_dispatchServices.contains)) {
        throw const ExtensionContractException(
          'System programs and inspection cannot accompany other grants.',
        );
      }
      final ordinarySearch = services.contains(
        authorizedEnvironmentSearchServiceId,
      );
      if ((operation != null || ordinarySearch) && searchProfile == null) {
        throw const ExtensionContractException(
          'Search execution requires a captured search profile.',
        );
      }
      if (ordinarySearch &&
          services.any(
            (service) =>
                service != authorizedEnvironmentSearchServiceId &&
                service != authorizedEnvironmentReadServiceId,
          )) {
        throw const ExtensionContractException(
          'Only file reads may accompany search execution.',
        );
      }
      registrations.add(
        ToolRegistration(
          definition: descriptor.toToolDefinition(),
          modelDefinition: descriptor.toModelDefinition(),
          executable: switch (operation) {
            final operation? => _RemoteSingleSearch(
              binding,
              descriptor,
              operation,
            ),
            null when singleFile => _RemoteSingleFileRead(binding, descriptor),
            null when dispatch => _RemoteDispatchTool(binding, descriptor),
            null => _RemoteToolExecutable(binding, descriptor),
          },
        ),
      );
    }
    return List<ToolRegistration>.unmodifiable(registrations);
  }
}

/// Retains host-side authority and the exact extension, never an invocation token.
final class _ModelToolBinding {
  const _ModelToolBinding(
    this.remote,
    this.sessionId,
    this.files,
    this.mutations,
    this.process,
    this.dispatchAuthority,
    this.shell,
    this.shellProfile,
    this.search,
    this.searchProfile,
  );

  final RemoteExtensionContext remote;
  final SessionId sessionId;
  final AuthorizedEnvironmentFileReadFacet? files;
  final AuthorizedEnvironmentFileMutationFacet? mutations;
  final AuthorizedEnvironmentProcessFacet? process;
  final _SessionEnvironmentAuthority? dispatchAuthority;
  final AuthorizedEnvironmentShellFacet? shell;
  final EnvironmentShellProfile? shellProfile;
  final AuthorizedEnvironmentSearchFacet? search;
  final EnvironmentSearchProfile? searchProfile;

  EnvironmentId? get environmentId =>
      files?.environmentId ??
      mutations?.environmentId ??
      process?.environmentId ??
      dispatchAuthority?.environmentId ??
      shell?.environmentId ??
      search?.environmentId;

  void validate() => _checkBinding(() {
    remote.validate();
    files?.validateBinding();
    mutations?.validateBinding();
    process?.validateBinding();
    dispatchAuthority?.validateBinding();
    shell?.validateBinding();
    search?.validateBinding();
  });

  void _checkBinding(void Function() check) {
    try {
      check();
    } on StaleExtensionBinding catch (error) {
      throw StaleToolBindingException(
        'The remote model-tool contributor generation is stale.',
        cause: error,
      );
    } on AuthorizedEnvironmentBindingStale catch (error) {
      throw StaleToolBindingException(error.message, cause: error);
    } on AuthorizedEnvironmentBindingUnavailable catch (error) {
      throw ToolBindingUnavailableException(error.message, cause: error);
    }
  }

  // Observe the enclosing invocation, including periods with no reverse stream.
  void Function() observeRetirement(void Function(Object) invalidate) {
    final observers = <void Function()>[];
    var active = true;
    void detach() {
      active = false;
      while (observers.isNotEmpty) {
        observers.removeLast()();
      }
    }

    void retire() {
      if (!active) return;
      active = false;
      invalidate(
        const StaleToolBindingException(
          'The authorized Environment provider generation retired.',
          cause: AuthorizedEnvironmentBindingStale(
            'The authorized Environment provider generation retired.',
          ),
        ),
      );
    }

    try {
      _checkBinding(() {
        for (final observe in [
          ?process?.onRetire,
          ?dispatchAuthority?.onRetire,
          ?shell?.onRetire,
          ?search?.onRetire,
        ]) {
          observers.add(observe(retire));
          // invokeStream detaches even when invalidated during subscription.
          if (!active) break;
        }
      });
      return detach;
    } on Object {
      detach();
      rethrow;
    }
  }

  void validateContext(ToolExecutionContext context) {
    validate();
    if (context.sessionId != sessionId) {
      throw StateError('The tool is not authorized for this Session.');
    }
  }

  Future<T> invoke<T>(Future<T> Function() operation) async {
    validate();
    try {
      return await operation();
    } finally {
      validate();
    }
  }
}

final class _RemoteToolExecutable implements ToolExecutable {
  const _RemoteToolExecutable(this.binding, this.descriptor);

  final _ModelToolBinding binding;
  final RemoteToolDescriptor descriptor;

  String get routeId => descriptor.routeId;

  RemoteModelToolServiceClient get client =>
      RemoteModelToolServiceClient(binding.remote.channel);

  @override
  void validateBinding() => binding.validate();

  @override
  Future<CanonicalToolArguments> validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) async {
    validateBinding();
    try {
      // Argument validation has no host context and receives no host authority.
      final result = await client.validateAndNormalize(
        routeId,
        proposedArguments,
      );
      return result.toLocal();
    } on RemoteToolArgumentValidationFailure catch (error) {
      throw ToolArgumentValidationException(error.message);
    } on AdeleProtocolException catch (error) {
      // Protocol exceptions also implement FormatException, but are not a
      // plugin's semantic argument rejection.
      throw PluginRemoteFailure(
        code: 'invalid_response',
        message: error.message,
      );
    } finally {
      validateBinding();
    }
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) {
    binding.validateContext(context);
    return binding.invoke(() async {
      final result = await client.describe(
        routeId,
        RemoteCanonicalToolArguments(snapshot: arguments.snapshot),
        context.sessionId.value,
        context.runId.value,
        context.toolInvocationId,
        binding.environmentId?.value,
      );
      if (descriptor.executionHostServices.contains(
            authorizedEnvironmentShellServiceId,
          ) &&
          (result.effects.length != 1 ||
              result.effects.single != RemoteToolEffect.processExecution ||
              result.uncertainty != RemoteEffectUncertainty.uncertain)) {
        throw const ExtensionContractException(
          'Shell execution requires uncertain process-execution effects.',
        );
      }
      if (descriptor.executionHostServices.contains(
            authorizedEnvironmentSearchServiceId,
          ) &&
          (result.effects.length != 1 ||
              result.effects.single != RemoteToolEffect.fileRead ||
              result.uncertainty != RemoteEffectUncertainty.none)) {
        throw const ExtensionContractException(
          'Search requires exactly one certain file-read effect.',
        );
      }
      return result.toLocal();
    });
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    yield* _execute(arguments, context, descriptor.executionHostServices);
  }

  Stream<ToolExecutionEvent> _execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
    List<String> allowed, {
    ExternalFileReader? reader,
    AuthorizedFileDiscovery? discoverFiles,
    AuthorizedContentSearch? searchContent,
  }) {
    binding.validateContext(context);
    final environment = _ModelToolEnvironmentServices(
      binding,
      reader: reader,
      discovery: discoverFiles,
      content: searchContent,
    );
    return binding.remote
        .invokeStream(
          environment.services(allowed),
          (invocation) {
            binding.validateContext(context);
            environment.invocation = invocation;
            return client
                .execute(
                  routeId,
                  RemoteCanonicalToolArguments(snapshot: arguments.snapshot),
                  context.sessionId.value,
                  context.runId.value,
                  context.toolInvocationId,
                  binding.environmentId?.value,
                  allowed.isEmpty ? null : invocation.id,
                )
                .map((event) {
                  validateBinding();
                  return event.toLocal();
                })
                .transform(
                  StreamTransformer<
                    ToolExecutionEvent,
                    ToolExecutionEvent
                  >.fromHandlers(
                    handleDone: (sink) {
                      try {
                        validateBinding();
                      } on Object catch (error, stackTrace) {
                        sink.addError(error, stackTrace);
                      } finally {
                        sink.close();
                      }
                    },
                  ),
                );
          },
          observeBindingInvalidation: binding.observeRetirement,
        )
        .handleError((Object error, StackTrace stackTrace) {
          // Recognize exact binding retirement without relabeling protocol failures.
          validateBinding();
          Error.throwWithStackTrace(error, stackTrace);
        });
  }
}

/// Only Session composition can bind this entry point to Run dispatch.
final class _RemoteDispatchTool extends _RemoteToolExecutable {
  const _RemoteDispatchTool(super.binding, super.descriptor);

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) => Stream.error(StateError('This tool requires authorized dispatch.'));

  Stream<ToolExecutionEvent> _dispatch(
    ToolInvocation invocation,
    // Policy already evaluated the plugin's logical effect. It is not a
    // command specification and does not select the Environment.
    EffectDescription _,
  ) => _execute(
    invocation.arguments,
    invocation.context,
    descriptor.executionHostServices,
  );
}

/// Only this descriptor participates in the Session's single-file dispatch.
final class _RemoteSingleFileRead extends _RemoteToolExecutable
    implements SingleFileReadTool {
  const _RemoteSingleFileRead(super.binding, super.descriptor);

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    ExternalFileReader? readExternalFile,
  }) async* {
    final address = SingleFileReadTool.canonicalAddress(arguments);
    final workspace = address.origin == EnvironmentFileOrigin.workspace;
    if (workspace != (readExternalFile == null)) {
      throw StateError('The file address and execution grant do not match.');
    }
    yield* _execute(
      arguments,
      context,
      workspace
          ? const [authorizedEnvironmentReadServiceId]
          : const [authorizedEnvironmentExternalFileReadServiceId],
      reader: readExternalFile,
    );
  }
}

/// The Session binding supplies the one-shot callback, never a backend query.
final class _RemoteSingleSearch extends _RemoteToolExecutable
    implements SingleSearchTool {
  const _RemoteSingleSearch(
    super.binding,
    super.descriptor,
    this.searchOperation,
  );

  @override
  final ToolSearchOperation searchOperation;

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    AuthorizedFileDiscovery? discoverFiles,
    AuthorizedContentSearch? searchContent,
  }) {
    final matches = switch (searchOperation) {
      ToolSearchOperation.discovery =>
        discoverFiles != null && searchContent == null,
      ToolSearchOperation.content =>
        searchContent != null && discoverFiles == null,
    };
    if (!matches) {
      return Stream.error(
        StateError('The search and execution grant do not match.'),
      );
    }
    return _execute(
      arguments,
      context,
      descriptor.executionHostServices,
      discoverFiles: discoverFiles,
      searchContent: searchContent,
    );
  }
}

/// Separate generated dispatchers expose only the exact execute-route allowlist.
final class _ModelToolEnvironmentServices
    implements
        AuthorizedEnvironmentReadService,
        AuthorizedEnvironmentExternalFileReadService,
        AuthorizedEnvironmentSingleFileDiscoveryService,
        AuthorizedEnvironmentSingleContentSearchService,
        AuthorizedEnvironmentSearchService,
        AuthorizedEnvironmentMutationService,
        AuthorizedEnvironmentProcessService,
        AuthorizedEnvironmentPathInspectionService,
        AuthorizedEnvironmentShellService {
  _ModelToolEnvironmentServices(
    this.binding, {
    this.reader,
    this.discovery,
    this.content,
  });

  final _ModelToolBinding binding;
  final ExternalFileReader? reader;
  final AuthorizedFileDiscovery? discovery;
  final AuthorizedContentSearch? content;
  PluginHostInvocation? invocation;
  bool _inspectionAttempted = false;

  Map<String, AdeleBackendDispatcher> services(List<String> allowed) => {
    if (allowed.contains(authorizedEnvironmentReadServiceId))
      authorizedEnvironmentReadServiceId:
          AuthorizedEnvironmentReadServiceDispatcher(this),
    if (allowed.contains(authorizedEnvironmentExternalFileReadServiceId))
      // Let the one-shot reader reject duplicates even while I/O is pending.
      authorizedEnvironmentExternalFileReadServiceId:
          AuthorizedEnvironmentExternalFileReadServiceDispatcher(
            this,
            concurrent: true,
          ),
    if (allowed.contains(authorizedEnvironmentSingleFileDiscoveryServiceId))
      authorizedEnvironmentSingleFileDiscoveryServiceId:
          AuthorizedEnvironmentSingleFileDiscoveryServiceDispatcher(
            this,
            concurrent: true,
          ),
    if (allowed.contains(authorizedEnvironmentSingleContentSearchServiceId))
      authorizedEnvironmentSingleContentSearchServiceId:
          AuthorizedEnvironmentSingleContentSearchServiceDispatcher(
            this,
            concurrent: true,
          ),
    if (allowed.contains(authorizedEnvironmentSearchServiceId))
      authorizedEnvironmentSearchServiceId:
          AuthorizedEnvironmentSearchServiceDispatcher(this),
    if (allowed.contains(authorizedEnvironmentMutationServiceId))
      authorizedEnvironmentMutationServiceId:
          AuthorizedEnvironmentMutationServiceDispatcher(this),
    if (allowed.contains(authorizedEnvironmentProcessServiceId))
      authorizedEnvironmentProcessServiceId:
          AuthorizedEnvironmentProcessServiceDispatcher(this),
    if (allowed.contains(authorizedEnvironmentPathInspectionServiceId))
      authorizedEnvironmentPathInspectionServiceId:
          AuthorizedEnvironmentPathInspectionServiceDispatcher(
            this,
            concurrent: true,
          ),
    if (allowed.contains(authorizedEnvironmentSystemProgramServiceId))
      // Stop must run while the byte stream is waiting for credit.
      authorizedEnvironmentSystemProgramServiceId:
          AuthorizedEnvironmentSystemProgramServiceDispatcher(
            _SystemProgramGrant(this),
            concurrent: true,
          ),
    if (allowed.contains(authorizedEnvironmentShellServiceId))
      authorizedEnvironmentShellServiceId:
          AuthorizedEnvironmentShellServiceDispatcher(this),
  };

  void validate() {
    binding.validate();
    if (invocation == null || invocation!.isClosed) {
      throw StateError('The model-tool operation has ended.');
    }
  }

  Future<T> perform<T>(Future<T> Function() operation) async {
    validate();
    try {
      return await operation();
    } finally {
      validate();
    }
  }

  @override
  Future<AuthorizedEnvironmentIdentity> authority() => perform(() async {
    final files = binding.files!;
    return AuthorizedEnvironmentIdentity(
      sessionId: files.sessionId.value,
      environmentId: files.environmentId.value,
    );
  });

  @override
  Future<EnvironmentExternalTextFile> readExternalFile() => perform(reader!);

  @override
  Future<EnvironmentTextFile> readFile(String relativePath) =>
      perform(() => binding.files!.readFile(relativePath));

  @override
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) =>
      perform(() => binding.files!.readDirectory(relativePath));

  @override
  Future<EnvironmentPathInspectionResult> inspectPaths(
    EnvironmentPathInspectionRequest request,
  ) => perform(() async {
    if (_inspectionAttempted) throw StateError('Inspection already attempted.');
    _inspectionAttempted = true;
    if (request.origin != EnvironmentFileOrigin.workspace) {
      throw StateError('Only workspace inspection is authorized.');
    }
    final authority = binding.dispatchAuthority!;
    if (authority._materialization.provider
        case final EnvironmentPathInspectionProvider provider) {
      return request.validateResult(
        await provider.inspectPaths(authority.environmentId, request),
      );
    }
    throw const EnvironmentFailure(
      code: environmentPathInspectionUnavailableCode,
      message: 'Path inspection is unavailable.',
      details: {},
    );
  });

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverAuthorizedFiles() =>
      _performStream(discovery!);

  @override
  Stream<EnvironmentContentSearchResult> searchAuthorizedContent() =>
      _performStream(content!);

  String _searchProfileId(String expected) {
    // A search dispatcher cannot be installed without a captured profile.
    final captured = binding.searchProfile!.profileId;
    if (expected != captured) {
      throw const EnvironmentFailure(
        code: environmentSearchProfileChangedCode,
        message: 'The request does not match the captured search profile.',
        details: {'reason': 'captured_profile_mismatch'},
      );
    }
    return captured;
  }

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    String expectedProfileId,
    String pattern,
    bool includeIgnored,
    int limit,
  ) => _performStream(() {
    final request = EnvironmentFileDiscoveryRequest(
      expectedProfileId: _searchProfileId(expectedProfileId),
      pattern: pattern,
      includeIgnored: includeIgnored,
      limit: limit,
    );
    return binding.search!.discoverFiles(request).map(request.validateResult);
  });

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    String expectedProfileId,
    String pattern,
    String relativePath,
    bool includeIgnored,
    int limit,
  ) => _performStream(() {
    final request = EnvironmentContentSearchRequest(
      expectedProfileId: _searchProfileId(expectedProfileId),
      pattern: pattern,
      relativePath: relativePath,
      includeIgnored: includeIgnored,
      limit: limit,
    );
    return binding.search!.searchContent(request).map(request.validateResult);
  });

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    String relativePath,
    String text,
  ) => perform(() => binding.mutations!.createTextFile(relativePath, text));

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) => perform(
    () => binding.mutations!.replaceExistingTextFile(
      relativePath,
      replacementText,
      expectedRevision,
    ),
  );

  @override
  Future<void> deleteExistingTextFile(
    String relativePath,
    String expectedRevision,
  ) => perform(
    () => binding.mutations!.deleteExistingTextFile(
      relativePath,
      expectedRevision,
    ),
  );

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  ) => _performStream(() => binding.process!.runForegroundProcess(request));

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  ) => _performStream(() {
    final profile = binding.shellProfile;
    if (profile == null) {
      throw const EnvironmentFailure(
        code: environmentShellUnavailableCode,
        message: 'No shell profile was captured for this tool materialization.',
        details: {},
      );
    }
    if (request.expectedProfileId != profile.profileId) {
      throw const EnvironmentFailure(
        code: environmentShellProfileChangedCode,
        message: 'The request does not match the captured shell profile.',
        details: {},
      );
    }
    return binding.shell!.runShellCommand(
      EnvironmentShellCommandRequest(
        command: request.command,
        expectedProfileId: profile.profileId,
        relativeWorkingDirectory: request.relativeWorkingDirectory,
        timeoutSeconds: request.timeoutSeconds,
      ),
    );
  });

  Stream<T> _performStream<T>(
    Stream<T> Function() operation, {
    void Function()? onCancel,
    void Function()? validateDone,
  }) {
    late final StreamController<T> controller;
    StreamSubscription<T>? subscription;
    Future<void>? cancellation;
    var terminated = false;
    var failed = false;

    Future<void> cancel() {
      terminated = true;
      onCancel?.call();
      final current = subscription;
      if (current == null) return Future<void>.value();
      final pending = cancellation ??= Future<void>.sync(current.cancel);
      if (!failed) return pending;
      // Generated dispatch uses cancelOnError; cleanup cannot block its failure.
      unawaited(pending.catchError((Object _) {}));
      return Future<void>.value();
    }

    void fail(Object error, StackTrace stackTrace) {
      if (terminated) return;
      try {
        validate();
      } on Object catch (bindingError, bindingStack) {
        error = bindingError;
        stackTrace = bindingStack;
      }
      failed = true;
      unawaited(cancel());
      controller.addError(error, stackTrace);
      unawaited(controller.close());
    }

    // An idle provider must receive cancellation without waiting for another event.
    controller = StreamController<T>(
      sync: true,
      onListen: () {
        try {
          validate();
          final source = operation();
          // A facet can invalidate the grant synchronously while returning.
          if (terminated) return;
          validate();
          subscription = source.listen(
            (event) {
              if (terminated) return;
              try {
                validate();
                controller.add(event);
              } on Object catch (error, stackTrace) {
                fail(error, stackTrace);
              }
            },
            onError: fail,
            onDone: () {
              if (terminated) return;
              try {
                validate();
                validateDone?.call();
                terminated = true;
                unawaited(controller.close());
              } on Object catch (error, stackTrace) {
                fail(error, stackTrace);
              }
            },
          );
          if (terminated) {
            unawaited(cancel().catchError((Object _) {}));
          } else if (controller.isPaused) {
            subscription!.pause();
          }
        } on Object catch (error, stackTrace) {
          fail(error, stackTrace);
        }
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: cancel,
    );
    return controller.stream;
  }
}

/// One dispatcher per execution. Neither the observation nor launch ownership
/// survives on the catalog binding, even for concurrent uses of the same tool.
final class _SystemProgramGrant
    implements AuthorizedEnvironmentSystemProgramService {
  _SystemProgramGrant(this.services);

  final _ModelToolEnvironmentServices services;
  _SessionEnvironmentAuthority get authority =>
      services.binding.dispatchAuthority!;
  EnvironmentSystemProgramRequest? _probe;
  String? _observationId;
  bool _attempted = false;
  String? _handle;

  @override
  Future<EnvironmentSystemProgramObservation> observeSystemProgram(
    EnvironmentSystemProgramRequest request,
  ) => services.perform(() async {
    if (_probe != null) throw StateError('Observation already attempted.');
    _probe = request;
    final provider = authority._materialization.provider;
    if (provider is! EnvironmentSystemProgramProvider) {
      throw const EnvironmentFailure(
        code: environmentSystemProgramObservationUnavailableCode,
        message: 'System program observation is unavailable.',
        details: {},
      );
    }
    final observation = await (provider as EnvironmentSystemProgramProvider)
        .observeSystemProgram(authority.environmentId, request);
    services.validate();
    _observationId = observation.observationId;
    return observation;
  });

  EnvironmentSystemProgramExecutionProvider get _execution {
    if (authority._materialization.provider
        case final EnvironmentSystemProgramExecutionProvider provider) {
      return provider;
    }
    throw const EnvironmentFailure(
      code: environmentSystemProgramExecutionUnavailableCode,
      message: 'System program execution is unavailable.',
      details: {},
    );
  }

  @override
  Stream<EnvironmentSystemProgramEvent> streamSystemProgram(
    EnvironmentSystemProgramExecutionRequest request,
  ) {
    services.validate();
    if (_attempted) {
      return Stream.error(StateError('Launch already attempted.'));
    }
    _attempted = true;
    var completed = false;
    return services._performStream(
      () {
        final probe = _probe;
        if (probe == null ||
            request.expectedObservationId != _observationId ||
            request.probe.program != probe.program ||
            request.probe.arguments.length != probe.arguments.length ||
            probe.arguments.indexed.any(
              (entry) => request.probe.arguments[entry.$1] != entry.$2,
            )) {
          throw const EnvironmentFailure(
            code: 'system_program_observation_changed',
            message: 'The launch does not match the observed probe.',
            details: {},
          );
        }
        if (request.workingDirectory != null) {
          throw const EnvironmentFailure(
            code: environmentSystemProgramWorkingDirectoryUnavailableCode,
            message: 'Only the default workspace root is authorized.',
            details: {},
          );
        }
        return _execution
            .streamSystemProgram(authority.environmentId, request)
            .map((event) {
              final opening =
                  event.kind == EnvironmentSystemProgramEventKind.opened;
              if (completed || opening != (_handle == null)) {
                throw const AdeleProtocolException(
                  'Unexpected system program event.',
                );
              }
              if (opening) _handle = event.handle;
              completed =
                  event.kind == EnvironmentSystemProgramEventKind.completed;
              if (completed) _handle = null;
              return event;
            });
      },
      onCancel: () => _handle = null,
      validateDone: () {
        if (!completed) {
          throw const AdeleProtocolException(
            'Incomplete system program stream.',
          );
        }
      },
    );
  }

  @override
  Future<EnvironmentSystemProgramStop> stopSystemProgram(String handle) =>
      services.perform(() async {
        validateEnvironmentSystemProgramHandle(handle);
        if (handle != _handle) return EnvironmentSystemProgramStop.inactive;
        return _execution.stopSystemProgram(authority.environmentId, handle);
      });
}
