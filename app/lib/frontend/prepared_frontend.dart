import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'interpreted_widget.dart';

abstract interface class PreparedFrontendBridge implements EvalPlugin {
  void invalidate();
}

/// Revokes observation/actions while retaining read-only display during exit.
abstract interface class PreparedFrontendRetainable {
  void retainPresentation();
}

/// Presentation hosts keep their existing subtree while exit observers drain.
/// This does not retain authority or select replacement registrations.
final class PreparedFrontendRetention
    extends InheritedNotifier<ValueNotifier<bool>> {
  const PreparedFrontendRetention({
    super.key,
    required super.notifier,
    required super.child,
  });

  static bool isRetaining(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PreparedFrontendRetention>()
          ?.notifier
          ?.value ??
      false;
}

/// Optional per-view failure notification, bound before runtime configuration.
/// This callback belongs to the native owner and is never exposed to eval.
abstract interface class PreparedFrontendFailureSource {
  set onFailure(VoidCallback? callback);
}

/// A presentation may compose independent native APIs in one eval runtime.
final class PreparedFrontendBridges
    implements
        PreparedFrontendBridge,
        PreparedFrontendFailureSource,
        PreparedFrontendRetainable {
  PreparedFrontendBridges(Iterable<PreparedFrontendBridge> bridges)
    : _bridges = List.unmodifiable(bridges);

  final List<PreparedFrontendBridge> _bridges;
  bool _invalidated = false;

  @override
  String get identifier => 'dev.adele.prepared-frontend-bridges';

  @override
  void configureForCompile(BridgeDeclarationRegistry registry) {
    for (final bridge in _bridges) {
      bridge.configureForCompile(registry);
    }
  }

  @override
  void configureForRuntime(Runtime runtime) {
    for (final bridge in _bridges) {
      bridge.configureForRuntime(runtime);
    }
  }

  @override
  set onFailure(VoidCallback? callback) {
    for (final bridge in _bridges) {
      if (bridge is PreparedFrontendFailureSource) {
        (bridge as PreparedFrontendFailureSource).onFailure = callback;
      }
    }
  }

  @override
  void invalidate() {
    if (_invalidated) return;
    _invalidated = true;
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final bridge in _bridges) {
      try {
        bridge.invalidate();
      } on Object catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  @override
  void retainPresentation() {
    if (_invalidated) return;
    for (final bridge in _bridges) {
      if (bridge is PreparedFrontendRetainable) {
        (bridge as PreparedFrontendRetainable).retainPresentation();
      } else {
        bridge.invalidate();
      }
    }
  }
}

/// Opt-in host-owned factual content for unavailable prepared presentations.
/// It stays outside eval and can update without recreating a retained runtime.
final class PreparedFrontendFallback extends InheritedWidget {
  const PreparedFrontendFallback({
    super.key,
    required this.fallback,
    required super.child,
  });

  final Widget fallback;

  static Widget? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<PreparedFrontendFallback>()
      ?.fallback;

  @override
  bool updateShouldNotify(PreparedFrontendFallback oldWidget) =>
      !identical(fallback, oldWidget.fallback);
}

/// One prepared artifact generation, independent of product or view identity.
final class PreparedFrontend {
  PreparedFrontend._(this._bytes, this.failure);

  final Uint8List? _bytes;
  final Object? failure;
  final Set<_PreparedPresentationState> _presentations = {};
  final Set<PreparedFrontendBridge> _operations = {};
  bool _active = true;
  bool _retaining = false;

  /// A role must not capture new native access for a retained or retired view.
  bool get acceptsPresentations => _active && !_retaining && _bytes != null;

  /// Retains a private immutable copy. Missing artifacts remain explicitly
  /// unavailable; owners choose role-specific decode and entrypoint validation.
  static Future<PreparedFrontend> load(File artifact) async {
    try {
      return PreparedFrontend._(
        (await artifact.readAsBytes()).asUnmodifiableView(),
        null,
      );
    } on Object catch (error) {
      return PreparedFrontend._(null, error);
    }
  }

  /// Decode and resolve behavioral ABI without executing plugin code or granting
  /// native authority. Presentation-only generations retain per-view validation.
  void validateOperation({
    required String library,
    required String entrypoint,
  }) {
    _ValidationRuntime(
      ByteData.sublistView(_requireBytes()),
    ).executeLib(library, entrypoint);
  }

  /// Synchronous data operations share only bytes. No UI plugin, host bridge,
  /// permission, or async callback survives or participates in the evaluation.
  T evaluateData<T>({
    required String library,
    required String entrypoint,
    required List<$Value> arguments,
    required T Function(Object?) decodeResult,
  }) {
    final runtime = _DataRuntime(ByteData.sublistView(_requireBytes()));
    Never rejectAsync() =>
        throw const FormatException('Expected a synchronous data operation.');
    return runZoned(
      () {
        final Object? result;
        try {
          result = runtime.executeLib(library, entrypoint, arguments);
        } on Object {
          // VM exceptions can retain the runtime/arguments and print raw draft
          // values. Never publish those or try to stringify eval-owned objects.
          throw const FormatException('Prepared data operation failed.');
        }
        return decodeResult(result);
      },
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (_, _, _, _) => rejectAsync(),
        createTimer: (_, _, _, _, _) => rejectAsync(),
        createPeriodicTimer: (_, _, _, _, _) => rejectAsync(),
      ),
    );
  }

  /// Host-internal execution of a descriptor-selected operation.
  /// Each call gets a fresh runtime; the role adapter must copy/validate its
  /// result before any eval-owned value can escape. Do not eagerly reify unknown
  /// values: collection reification is recursive and some eval types lose shape.
  Future<T> invoke<T>({
    required String library,
    required String entrypoint,
    required PreparedFrontendBridge Function() createBridge,
    required T Function(Object? value) decodeResult,
    List<$Value> arguments = const [],
    // A native owner may end this operation's access independently of its
    // generation. This settles even operations waiting on an idle stream.
    Future<void>? accessEnded,
  }) {
    // The completion belongs to the caller's zone, not the eval error zone.
    final completion = Completer<T>();
    PreparedFrontendBridge? bridge;
    void release() {
      final owned = bridge;
      bridge = null;
      if (owned == null) return;
      _operations.remove(owned);
      owned.invalidate();
    }

    void fail(Object error, StackTrace stack) {
      if (completion.isCompleted) return;
      try {
        release();
      } on Object {
        // Preserve the operation failure after attempting all bridge cleanup.
      }
      completion.completeError(error, stack);
    }

    late Uint8List bytes;
    late PreparedFrontendBridge operation;
    try {
      bytes = _requireBytes();
      operation = bridge = createBridge();
      _operations.add(operation);
    } on Object catch (error, stack) {
      fail(error, stack);
      return completion.future;
    }
    accessEnded?.then((_) {
      fail(StateError('Prepared operation access ended.'), StackTrace.current);
    });
    runZonedGuarded(() async {
      try {
        final runtime = Runtime(ByteData.sublistView(bytes))
          ..addPlugin(operation);
        final Object? result = await runtime.executeLib(
          library,
          entrypoint,
          arguments,
        );
        _requireBytes();
        if (completion.isCompleted) return;
        final decoded = decodeResult(result);
        release();
        completion.complete(decoded);
      } on Object catch (error, stack) {
        fail(error, stack);
      } finally {
        release();
      }
    }, fail);
    return completion.future;
  }

  Uint8List _requireBytes() {
    if (!_active || _retaining) {
      throw StateError('The prepared frontend is retired.');
    }
    if (failure case final error?) throw error;
    return _bytes!;
  }

  Widget createPresentation({
    required String library,
    required String entrypoint,
    required PreparedFrontendBridge Function() createBridge,
    List<$Value> arguments = const [],
    Key? key,
  }) => _PreparedPresentation(
    key: ValueKey((this, library, entrypoint, key)),
    generation: this,
    library: library,
    entrypoint: entrypoint,
    createBridge: createBridge,
    arguments: arguments,
  );

  void invalidate() {
    if (!_active) return;
    _active = false;
    for (final operation in _operations) {
      operation.invalidate();
    }
    _operations.clear();
    for (final _PreparedPresentationState presentation
        in _presentations.toList()) {
      presentation.invalidate();
    }
  }

  void retainPresentations() {
    if (!_active || _retaining) return;
    _retaining = true;
    for (final operation in _operations) {
      operation.invalidate();
    }
    _operations.clear();
    for (final presentation in _presentations.toList()) {
      presentation.retainPresentation();
    }
  }

  void releasePresentations() {
    _retaining = false;
    if (_active) {
      invalidate();
    } else {
      // Registrations may have retired this generation during exit.
      for (final presentation in _presentations.toList()) {
        presentation.invalidate();
      }
    }
  }
}

/// The eval pin decodes lazily inside executeLib before dispatching execute.
/// Intercept dispatch to validate decoding/entrypoint presence without executing
/// initializers, opening a picker, or installing global runtime overrides.
final class _ValidationRuntime extends Runtime {
  _ValidationRuntime(super.bytes);

  @override
  Object? execute(int entrypoint) {
    if (entrypoint < 0 || entrypoint >= pr.length) {
      throw const FormatException('Invalid prepared operation entrypoint.');
    }
    return null;
  }
}

/// dart_eval installs native SDK functions even when no EvalPlugin is added.
/// Register only core data functions here, not I/O, clocks, print, or Futures.
final class _DataRuntime extends Runtime {
  _DataRuntime(super.bytes);

  // The pin fetches every VM instruction (including callbacks) by indexing pr.
  // Infer its element type: the public runtime exposes this list, not EvcOp.
  late final _instructions = _BudgetedProgram(super.pr);
  @override
  get pr => _instructions;

  @override
  void registerBridgeFunc(
    String library,
    String name,
    EvalCallableFunc fn, {
    bool isBridge = false,
  }) {
    const dataTypes = {
      'String',
      'StringBuffer',
      'List',
      'Map',
      'MapEntry',
      'Set',
      'Iterable',
      'int',
      'double',
      'num',
      'bool',
      'RegExp',
      'Object',
      'Exception',
      'ArgumentError',
      'StateError',
      'FormatException',
      'RangeError',
    };
    if (library == 'dart:core' &&
        (name == 'identical' || dataTypes.contains(name.split('.').first))) {
      super.registerBridgeFunc(library, name, fn, isBridge: isBridge);
    }
  }
}

final class _BudgetedProgram<E> extends ListBase<E> {
  _BudgetedProgram(this._program);
  final List<E> _program;
  int _remaining = 100000;

  @override
  E operator [](int index) {
    if (--_remaining < 0) {
      throw const FormatException(
        'Prepared data operation exceeded its instruction limit.',
      );
    }
    return _program[index];
  }

  @override
  int get length => _program.length;
  @override
  set length(int length) => _program.length = length;
  @override
  void operator []=(int index, E value) => _program[index] = value;
  @override
  void add(E value) => _program.add(value);
}

class _PreparedPresentation extends StatefulWidget {
  const _PreparedPresentation({
    super.key,
    required this.generation,
    required this.library,
    required this.entrypoint,
    required this.createBridge,
    required this.arguments,
  });

  final PreparedFrontend generation;
  final String library;
  final String entrypoint;
  final PreparedFrontendBridge Function() createBridge;
  final List<$Value> arguments;

  @override
  State<_PreparedPresentation> createState() => _PreparedPresentationState();
}

class _PreparedPresentationState extends State<_PreparedPresentation> {
  PreparedFrontendBridge? _bridge;
  InterpretedWidget? _loaded;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    widget.generation._presentations.add(this);
    _load();
  }

  Future<void> _load() async {
    final PreparedFrontend generation = widget.generation;
    final Uint8List? bytes = generation._bytes;
    if (!generation._active || generation._retaining || bytes == null) {
      _failed = true;
      return;
    }
    try {
      final PreparedFrontendBridge bridge = widget.createBridge();
      _bridge = bridge;
      if (bridge is PreparedFrontendFailureSource) {
        (bridge as PreparedFrontendFailureSource).onFailure = _fail;
      }
      // The pin retains eval globals and callbacks inside Runtime. Share bytes,
      // never a Runtime, across presentations (including simultaneous views).
      final FutureOr<InterpretedWidget> pending = loadInterpretedWidget(
        bytes: bytes,
        bridge: bridge,
        library: widget.library,
        entrypoint: widget.entrypoint,
        arguments: widget.arguments,
        onFailure: _fail,
      );
      final InterpretedWidget loaded = pending is Future<InterpretedWidget>
          ? await pending
          : pending;
      if (!mounted || !generation._active || generation._retaining || _failed) {
        return;
      }
      setState(() => _loaded = loaded);
    } on Object {
      _fail();
    }
  }

  void _fail() {
    if (!mounted || _failed) return;
    _failed = true;
    invalidate();
  }

  void _release() {
    final PreparedFrontendBridge? bridge = _bridge;
    _bridge = null;
    _loaded = null;
    if (bridge is PreparedFrontendFailureSource) {
      (bridge as PreparedFrontendFailureSource).onFailure = null;
    }
    bridge?.invalidate();
  }

  void invalidate() {
    if (widget.generation._retaining) {
      retainPresentation();
      return;
    }
    _release();
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void retainPresentation() {
    final bridge = _bridge;
    if (bridge is PreparedFrontendRetainable) {
      (bridge as PreparedFrontendRetainable).retainPresentation();
    } else {
      bridge?.invalidate();
    }
  }

  @override
  void dispose() {
    _release();
    widget.generation._presentations.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.generation._retaining) {
      return _loaded?.widget ?? const SizedBox.shrink();
    }
    if (_failed || !widget.generation._active) {
      return PreparedFrontendFallback.maybeOf(context) ??
          const Text('Frontend unavailable.');
    }
    return _loaded?.widget ??
        PreparedFrontendFallback.maybeOf(context) ??
        const SizedBox.shrink();
  }
}
