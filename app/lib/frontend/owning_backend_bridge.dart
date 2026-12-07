import 'package:adele_contract/adele_contract.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'backend_invocation_bridge.dart';
import 'prepared_frontend.dart';
import 'structured_bridge_data.dart';

const _bridgeLibrary = 'package:adele_ui/owning_backend_bridge.dart';

/// Build-time ABI only. The public channel is compiled from its Dart source.
class OwningBackendDeclarations implements EvalPlugin {
  const OwningBackendDeclarations();

  @override
  String get identifier => _bridgeLibrary;

  @override
  void configureForCompile(BridgeDeclarationRegistry registry) {
    registry.defineBridgeTopLevelFunction(
      const BridgeFunctionDeclaration(
        _bridgeLibrary,
        'canAdmitCredentialPresentationOperation',
        BridgeFunctionDef(
          returns: BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.bool)),
        ),
      ),
    );
    registry.defineBridgeTopLevelFunction(
      const BridgeFunctionDeclaration(
        _bridgeLibrary,
        'settleOwningBackendOperation',
        BridgeFunctionDef(
          returns: BridgeTypeAnnotation(
            BridgeTypeRef(CoreTypes.future, [
              BridgeTypeAnnotation(
                BridgeTypeRef(CoreTypes.list, [
                  BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.dynamic)),
                ]),
              ),
            ]),
          ),
          params: [
            BridgeParameter(
              'operation',
              BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.future)),
              false,
            ),
          ],
        ),
      ),
    );
    registry.defineBridgeTopLevelFunction(
      const BridgeFunctionDeclaration(
        _bridgeLibrary,
        'streamOwningBackend',
        BridgeFunctionDef(
          returns: BridgeTypeAnnotation(
            BridgeTypeRef(CoreTypes.stream, [
              BridgeTypeAnnotation(
                BridgeTypeRef(CoreTypes.object),
                nullable: true,
              ),
            ]),
          ),
          params: [
            BridgeParameter(
              'serviceId',
              BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string)),
              false,
            ),
            BridgeParameter(
              'method',
              BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string)),
              false,
            ),
            BridgeParameter('payload', structuredBridgeMapType, false),
          ],
        ),
      ),
    );
    registry.defineBridgeTopLevelFunction(
      const BridgeFunctionDeclaration(
        _bridgeLibrary,
        'requestOwningBackend',
        BridgeFunctionDef(
          returns: BridgeTypeAnnotation(
            BridgeTypeRef(CoreTypes.future, [
              BridgeTypeAnnotation(
                BridgeTypeRef(CoreTypes.object),
                nullable: true,
              ),
            ]),
          ),
          params: [
            BridgeParameter(
              'serviceId',
              BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string)),
              false,
            ),
            BridgeParameter(
              'method',
              BridgeTypeAnnotation(BridgeTypeRef(CoreTypes.string)),
              false,
            ),
            BridgeParameter('payload', structuredBridgeMapType, false),
          ],
        ),
      ),
    );
  }

  @override
  void configureForRuntime(Runtime runtime) =>
      throw UnsupportedError('Use a presentation-scoped OwningBackendBridge.');
}

/// Channels and their origin are captured once by the native composition owner.
/// Neither plugin payloads nor replacement generations can select another route.
final class OwningBackendBridge extends OwningBackendDeclarations
    implements PreparedFrontendBridge {
  OwningBackendBridge({
    required Map<String, AdeleRequestChannel> channels,
    required void Function() validateBinding,
  }) : this._(Map.unmodifiable(channels), null, validateBinding);

  OwningBackendBridge.channel(
    OwningBackendChannel channel, {
    required void Function() validateBinding,
  }) : this._(const {}, channel, validateBinding);

  OwningBackendBridge._(
    Map<String, AdeleRequestChannel> channels,
    this._channel,
    this._validateBinding,
  ) {
    final scoped = _channel;
    AdeleRequestChannel? channelFor(String route) =>
        scoped == null ? channels[route] : _OwningBackendRoute(scoped, route);
    _invocations = BackendInvocationBridge(
      channelFor: channelFor,
      validateAdmission: _validate,
      validateSettlement: _validate,
      isPresentationActive: () =>
          _presentationActive &&
          (scoped?.isCredentialPresentation != true || _canAdmit),
      redactEvalFailures: _channel?.isCredentialPresentation ?? false,
    );
    if (scoped?.isCredentialPresentation == true) {
      _mutations = BackendInvocationBridge(
        channelFor: channelFor,
        validateAdmission: _validate,
        validateSettlement: _validateLifetime,
        isPresentationActive: () => _presentationActive,
        redactEvalFailures: true,
      );
    }
  }

  final OwningBackendChannel? _channel;
  final void Function() _validateBinding;
  late final BackendInvocationBridge _invocations;
  BackendInvocationBridge? _mutations;
  Object? _settlingMutation;
  bool _active = true;

  void _validate() {
    if (!_active) throw StateError('The owning backend bridge is retired.');
    _validateBinding();
    _channel?.validate();
  }

  void _validateLifetime() {
    if (!_active) throw StateError('The owning backend bridge is retired.');
    _validateBinding();
    _channel?.validateLifetime();
  }

  BackendInvocationBridge _for(
    String serviceId,
    String method, {
    required bool streaming,
  }) => _channel?.isMutating(serviceId, method, streaming: streaming) == true
      ? _mutations!
      : _invocations;

  BackendInvocationBridge _forEval(
    List<$Value?> args, {
    required bool streaming,
  }) {
    // Never unbox a malformed evaluator value outside the redaction boundary.
    if (args case [final $String service, final $String method, ...]) {
      return _for(service.$value, method.$value, streaming: streaming);
    }
    return _invocations;
  }

  Future<Object?> request(String serviceId, String method, Object? payload) =>
      _for(
        serviceId,
        method,
        streaming: false,
      ).request(serviceId, method, payload);

  Stream<Object?> stream(String serviceId, String method, Object? payload) =>
      _for(
        serviceId,
        method,
        streaming: true,
      ).stream(serviceId, method, payload);

  bool get _canAdmit {
    try {
      _validate();
      return true;
    } on Object {
      return false;
    }
  }

  bool retireSavedBaseline() {
    _invocations.invalidate();
    return _channel!.admittedMutation != null || _settlingMutation != null;
  }

  bool get _presentationActive {
    if (!_active) return false;
    try {
      _validateBinding();
      if (_channel?.isCredentialPresentation ?? false) {
        _channel!.validateLifetime();
      }
      return true;
    } on Object {
      invalidate();
      return false;
    }
  }

  @override
  void configureForRuntime(Runtime runtime) {
    if (_channel?.isCredentialPresentation == true) {
      runtime.registerBridgeFunc(
        _bridgeLibrary,
        'canAdmitCredentialPresentationOperation',
        (_, _, _) => $bool(_canAdmit),
      );
    }
    runtime.registerBridgeFunc(_bridgeLibrary, 'settleOwningBackendOperation', (
      _,
      _,
      args,
    ) {
      final future = args.first;
      final receipt = future is _MutationFuture ? future.claim(this) : null;
      final settlement = BackendInvocationBridge.settleOperation(
        runtime,
        args,
        isPresentationActive: _channel?.isCredentialPresentation == true
            ? () => receipt == null
                  ? _canAdmit
                  : identical(_settlingMutation, receipt) && _presentationActive
            : null,
      );
      if (receipt != null) {
        settlement.$value.whenComplete(() {
          if (identical(_settlingMutation, receipt)) _settlingMutation = null;
        }).ignore();
      }
      return settlement;
    });
    runtime.registerBridgeFunc(
      _bridgeLibrary,
      'streamOwningBackend',
      (_, _, args) => _forEval(args, streaming: true).evalStream(runtime, args),
    );
    runtime.registerBridgeFunc(_bridgeLibrary, 'requestOwningBackend', (
      _,
      _,
      args,
    ) {
      final bridge = _forEval(args, streaming: false);
      final scope = _channel;
      if (scope == null ||
          !identical(bridge, _mutations) ||
          scope.admittedMutation != null) {
        return bridge.evalRequest(runtime, args);
      }
      final raw = bridge.evalRequest(runtime, args);
      final admitted = scope.admittedMutation;
      if (admitted == null) return raw;
      Object? receipt;
      Object? claim(OwningBackendBridge owner) {
        if (receipt != null ||
            !identical(owner, this) ||
            !identical(scope.admittedMutation, admitted) ||
            !_canAdmit) {
          return null;
        }
        return receipt = _settlingMutation = admitted;
      }

      return _MutationFuture(
        raw.$value,
        claim,
        () =>
            _canAdmit ||
            receipt != null &&
                identical(receipt, _settlingMutation) &&
                _presentationActive,
      );
    });
  }

  @override
  void invalidate() {
    if (!_active) return;
    _active = false;
    _settlingMutation = null;
    if (_channel?.isCredentialPresentation == true) _channel!.retire();
    _invocations.invalidate();
    _mutations?.invalidate();
  }
}

/// Generated unary clients synchronously decode one wire value with `.then`.
/// Carry the one-shot native settlement receipt across *that* projection only,
/// never to an unrelated Future, asynchronous continuation, or another mount.
final class _MutationFuture extends $Future<$Value> {
  _MutationFuture(super.value, this.claim, this.mayDecode) : super.wrap();

  final Object? Function(OwningBackendBridge) claim;
  final bool Function()? mayDecode;

  @override
  $Value? $getProperty(Runtime runtime, String identifier) {
    final live = mayDecode;
    if (identifier != 'then' || live == null) {
      return super.$getProperty(runtime, identifier);
    }
    return $Function((runtime, target, args) {
      final decode = args.first as EvalCallable;
      final decoded = $value.then<$Value>((wire) {
        if (!live()) throw $String('Backend request unavailable.');
        final result = decode.call(runtime, target, [wire]);
        if (result is $Future) {
          throw $String('Expected a synchronous backend response.');
        }
        return result ?? const $null();
      });
      decoded.ignore();
      return _MutationFuture(decoded, claim, null);
    });
  }
}

/// Keep owning-backend validation and retirement in the captured owner channel.
final class _OwningBackendRoute implements AdeleStreamChannel {
  _OwningBackendRoute(this.channel, this.serviceId);

  final OwningBackendChannel channel;
  final String serviceId;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) =>
      channel.request(serviceId, method, payload);

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) =>
      channel.stream(serviceId, method, payload);
}
