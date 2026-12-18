part of 'model_tool_host.dart';

/// A catalog dependency, not a reader. Only the kernel dispatch path supplies
/// the retained decision; ordinary execute() never enters this adapter.
abstract base class _SessionFileRead implements ToolFileReadBinding {
  const _SessionFileRead(this._binding, this._authority);

  final ExtensionBinding<ModelToolContribution> _binding;
  final _SessionEnvironmentAuthority _authority;

  @override
  void validateBinding() {
    try {
      _authority.validateBinding();
    } on AuthorizedEnvironmentBindingStale catch (error) {
      throw StaleToolBindingException(error.message, cause: error);
    } on AuthorizedEnvironmentBindingUnavailable catch (error) {
      throw ToolBindingUnavailableException(error.message, cause: error);
    }
  }

  void _validateSession(ToolExecutionContext context) {
    if (context.sessionId != _authority.sessionId) {
      throw StateError('The tool is not authorized for this Session.');
    }
  }
}

/// Lifetime shared by the enclosing tool stream and its one admitted read.
final class _FileReadExecution {
  _FileReadExecution(this.binding, this.invocation);

  final _SessionFileRead binding;
  final ToolInvocation invocation;
  final revoked = Completer<void>();
  void Function(Object)? cancelSearch;
  bool _used = false;

  void validate() {
    invocation.tool.executable.validateBinding();
    binding._validateSession(invocation.context);
    if (revoked.isCompleted) throw StateError('File read revoked.');
  }

  void reserve() {
    if (_used) throw StateError('File read already used.');
    _used = true;
    validate();
  }

  Stream<ToolExecutionEvent> run(Stream<ToolExecutionEvent> Function() start) {
    late final StreamController<ToolExecutionEvent> controller;
    StreamSubscription<ToolExecutionEvent>? source;
    void Function()? detachTool;
    void Function()? detachProvider;

    void cancelSource() {
      final subscription = source;
      source = null;
      if (subscription != null) {
        unawaited(
          Future<void>.sync(subscription.cancel).catchError((Object _) {}),
        );
      }
    }

    void revoke([Object? reason]) {
      if (revoked.isCompleted) return;
      revoked.complete();
      detachTool?.call();
      detachProvider?.call();
      cancelSearch?.call(reason ?? StateError('Search revoked.'));
      cancelSource();
    }

    void fail(Object error, StackTrace stack) {
      if (revoked.isCompleted) return;
      revoke(error);
      controller.addError(error, stack);
      unawaited(controller.close());
    }

    void retire() => fail(
      const StaleToolBindingException('The file read binding retired.'),
      StackTrace.current,
    );

    void listen() {
      if (revoked.isCompleted) return;
      try {
        validate();
        detachTool = binding._binding.onRetire(retire);
        detachProvider = binding._authority.onRetire(retire);
        final events = start();
        if (revoked.isCompleted) return;
        source = events.listen(
          (event) {
            if (!revoked.isCompleted) controller.add(event);
          },
          onError: fail,
          onDone: () {
            if (revoked.isCompleted) return;
            source = null;
            revoke();
            unawaited(controller.close());
          },
        );
        // Native code may synchronously retire either registration on listen.
        if (revoked.isCompleted) {
          cancelSource();
        } else if (controller.isPaused) {
          source!.pause();
        }
      } on Object catch (error, stack) {
        fail(error, stack);
      }
    }

    controller = StreamController<ToolExecutionEvent>(
      onListen: () => scheduleMicrotask(listen),
      onPause: () => source?.pause(),
      onResume: () => source?.resume(),
      onCancel: revoke,
    );
    return controller.stream;
  }
}

final class _SessionSingleFileRead extends _SessionFileRead {
  const _SessionSingleFileRead(super.binding, super.authority, this._tool);

  final SingleFileReadTool _tool;

  @override
  void validateDescription(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
    EffectDescription effects,
  ) {
    _validateSession(context);
    SingleFileReadTool.externalRequest(
      _authority.environmentId,
      arguments,
      effects,
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    ToolInvocation invocation,
    EffectDescription effects,
  ) {
    final request = SingleFileReadTool.externalRequest(
      _authority.environmentId,
      invocation.arguments,
      effects,
    );
    if (request == null) {
      return invocation.tool.executable.execute(
        invocation.arguments,
        invocation.context,
      );
    }
    final execution = _FileReadExecution(this, invocation);
    Future<EnvironmentExternalTextFile> read() async {
      execution.reserve();
      try {
        return await Future.any([
          _read(request),
          execution.revoked.future.then<EnvironmentExternalTextFile>((_) {
            throw StateError('External file read revoked.');
          }),
        ]);
      } finally {
        execution.validate();
      }
    }

    return execution.run(
      () => _tool.execute(
        invocation.arguments,
        invocation.context,
        readExternalFile: read,
      ),
    );
  }

  Future<EnvironmentExternalTextFile> _read(
    EnvironmentExternalFileReadRequest request,
  ) => _authority._perform(() async {
    final provider = _authority._materialization.provider;
    if (provider is! EnvironmentExternalFileReadProvider) {
      throw const EnvironmentFailure(
        code: environmentExternalFileReadUnavailableCode,
        message:
            'This Environment provider does not support external file reads.',
        details: {},
      );
    }
    return request.validateResult(
      await (provider as EnvironmentExternalFileReadProvider).readExternalFile(
        _authority.environmentId,
        request,
      ),
    );
  }, validateOnSettlement: true);
}
