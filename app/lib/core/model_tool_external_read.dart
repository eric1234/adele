part of 'model_tool_host.dart';

/// A catalog dependency, not a reader. Only the kernel dispatch path supplies
/// the retained decision; ordinary execute() never enters this adapter.
final class _SessionSingleFileRead implements SingleFileReadBinding {
  const _SessionSingleFileRead(this._binding, this._tool, this._authority);

  final ExtensionBinding<ModelToolContribution> _binding;
  final SingleFileReadTool _tool;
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

  @override
  void validateDescription(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
    EffectDescription effects,
  ) {
    if (context.sessionId != _authority.sessionId) {
      throw StateError('The tool is not authorized for this Session.');
    }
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

    late final StreamController<ToolExecutionEvent> controller;
    StreamSubscription<ToolExecutionEvent>? source;
    void Function()? detachTool;
    void Function()? detachProvider;
    final revoked = Completer<void>();
    var used = false;

    void validate() {
      invocation.tool.executable.validateBinding();
      if (revoked.isCompleted ||
          invocation.context.sessionId != _authority.sessionId) {
        throw StateError('External file read is no longer authorized.');
      }
    }

    Future<EnvironmentExternalTextFile> read() async {
      if (used) throw StateError('External file read already used.');
      used = true;
      validate();
      try {
        // Retirement or cancellation must also release a tool awaiting I/O.
        return await Future.any([
          _read(request),
          revoked.future.then<EnvironmentExternalTextFile>((_) {
            throw StateError('External file read revoked.');
          }),
        ]);
      } finally {
        validate();
      }
    }

    void cancelSource() {
      final subscription = source;
      source = null;
      if (subscription != null) {
        unawaited(
          Future<void>.sync(subscription.cancel).catchError((Object _) {}),
        );
      }
    }

    void revoke() {
      if (revoked.isCompleted) return;
      revoked.complete();
      detachTool?.call();
      detachProvider?.call();
      cancelSource();
    }

    void fail(Object error, StackTrace stack) {
      if (revoked.isCompleted) return;
      revoke();
      controller.addError(error, stack);
      unawaited(controller.close());
    }

    void retire() => fail(
      const StaleToolBindingException('The single-file read binding retired.'),
      StackTrace.current,
    );

    void listen() {
      if (revoked.isCompleted) return;
      try {
        validate();
        detachTool = _binding.onRetire(retire);
        detachProvider = _authority.onRetire(retire);
        final events = _tool.execute(
          invocation.arguments,
          invocation.context,
          readExternalFile: read,
        );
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
