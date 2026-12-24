import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:crypto/crypto.dart';

import 'openai_response_observations.dart';

const _kind = 'openai.continuity.v1';
const _maxItems = 4096;
const _maxEntries = 16;
const _lifetimeMs = 30 * 60 * 1000;

// One store per registration, never per Session routing ID. Only the Run
// adapter has the one-use reference; a new Run cannot look up its predecessor.
final class OpenAiContinuity {
  OpenAiContinuity({int Function()? elapsedMs})
    : _elapsedMs = elapsedMs ?? (() => _clock.elapsedMilliseconds);

  static final _clock = Stopwatch()..start();
  final int Function() _elapsedMs;
  final _entries = <String, _Baseline>{};
  late final _random = Random.secure();
  late final _mac = Hmac(sha256, _randomBytes(32));

  List<int> _randomBytes(int length) =>
      List.generate(length, (_) => _random.nextInt(256));

  void clear() => _entries.clear();

  // Consume on subscription, before validation, cancellation or HTTP. A lost
  // terminal cannot accidentally allow the same handle to bridge a gap.
  OpenAiSubmission begin(ModelProviderAffinity? affinity) {
    final state = affinity?.state;
    _Baseline? previous;
    final ref = state?.data['ref'];
    if (state != null &&
        state.kind == _kind &&
        state.compatibility.isEmpty &&
        state.data.length == 1 &&
        ref is String &&
        ref.length == 24) {
      final candidate = _entries[ref];
      if (candidate != null && candidate.route == affinity!.id) {
        previous = _entries.remove(ref);
      }
    }
    return OpenAiSubmission._(this, affinity, previous);
  }

  ModelProviderNativeEnvelope _retain(_Baseline value) {
    final ref = base64Url.encode(_randomBytes(16));
    if (_entries.length >= _maxEntries) _entries.remove(_entries.keys.first);
    _entries[ref] = value;
    return _state({'ref': ref});
  }

  // Feed the same compact JSON encoding into HMAC in chunks, including exact
  // string values, unnormalized argument spelling and nested map order.
  List<int> _digest(Object? value) {
    final sink = _DigestSink();
    JsonUtf8Encoder().startChunkedConversion(_mac.startChunkedConversion(sink))
      ..add(value)
      ..close();
    return sink.value.bytes;
  }
}

ModelProviderNativeEnvelope _state(Map<String, Object?> data) =>
    ModelProviderNativeEnvelope(
      kind: _kind,
      compatibility: const {},
      data: data,
    );

final class _DigestSink implements Sink<Digest> {
  late final Digest value;
  @override
  void add(Digest digest) => value = digest;
  @override
  void close() {}
}

enum _Type {
  developer,
  user,
  assistant,
  reasoning,
  functionCall,
  functionCallOutput,
  compaction,
  other;

  String get label => switch (this) {
    functionCall => 'function_call',
    functionCallOutput => 'function_call_output',
    _ => name,
  };

  static _Type of(Object? item) {
    if (item is Map) {
      final type = item['role'] ?? item['type'];
      for (final candidate in values) {
        if (type == candidate.label) return candidate;
      }
    }
    return other;
  }
}

// Packed fixed-width fingerprints: three groups and 33 bytes per input item.
// The owner is an opaque lifetime marker, not a binding, credential or scope.
final class _Baseline {
  _Baseline(
    this.route,
    this.owner,
    List<Object?> input,
    Map<String, Object?> payload,
    OpenAiContinuity store,
  ) : types = Uint8List(input.length),
      hashes = Uint8List((3 + input.length) * 32) {
    void record(int index, Object? value) =>
        hashes.setAll(index * 32, store._digest(value));
    for (var i = 0; i < input.length; i++) {
      types[i] = _Type.of(input[i]).index;
      record(3 + i, input[i]);
    }
    record(
      0,
      payload['instructions'] ??
          (types.isNotEmpty && types.first == _Type.developer.index
              ? input.first
              : null),
    );
    record(1, payload['tools']);
    record(
      2,
      {...payload}..removeWhere(
        (key, _) => key == 'input' || key == 'instructions' || key == 'tools',
      ),
    );
  }

  final String route;
  final Object owner;
  final Uint8List types;
  final Uint8List hashes;
  int? submittedMs;

  Map<String, Object?> compare(_Baseline previous) {
    final interval = submittedMs! - previous.submittedMs!;
    final compatible = identical(previous.owner, owner);
    if (!compatible || interval < 0 || interval >= _lifetimeMs) {
      return {'status': 'unavailable', 'ownerCompatible': compatible};
    }
    bool differs(int index) {
      for (var i = index * 32; i < (index + 1) * 32; i++) {
        if (hashes[i] != previous.hashes[i]) return true;
      }
      return false;
    }

    var common = 0;
    while (common < min(previous.types.length, types.length) &&
        !differs(3 + common)) {
      common++;
    }
    final prefix = common == previous.types.length;
    final instructions = differs(0), tools = differs(1), settings = differs(2);
    final appended = <String, int>{};
    if (prefix) {
      for (final index in types.skip(common)) {
        final name = _Type.values[index].label;
        appended[name] = (appended[name] ?? 0) + 1;
      }
    }
    return {
      'status': prefix && !instructions && !tools && !settings
          ? 'match'
          : 'mismatch',
      'ownerCompatible': true,
      'intervalMs': interval,
      'previousInputItems': previous.types.length,
      'matchingItems': common,
      'inputPrefix': prefix,
      'instructionsChanged': instructions,
      'toolsChanged': tools,
      'settingsChanged': settings,
      if (prefix) ...{
        'appendedItems': types.length - common,
        'appendedTypes': appended,
      } else ...{
        'previousType': _Type.values[previous.types[common]].label,
        'currentType': common == types.length
            ? 'end'
            : _Type.values[types[common]].label,
      },
    };
  }
}

enum OpenAiRequestProfile { siwc, officialApiKey, customOrUnknown }

final class OpenAiSubmission {
  OpenAiSubmission._(this._store, this._affinity, this._previous);

  final OpenAiContinuity _store;
  final ModelProviderAffinity? _affinity;
  final _Baseline? _previous;
  _Baseline? _current;
  final _local = <String, Object?>{'status': 'unavailable'};

  void capture(Map<String, Object?> payload, String body, Object? owner) {
    try {
      final input = payload['input'] as List<Object?>;
      _local['inputItems'] = input.length;
      // JSON escapes unpaired surrogates. A valid pair uses four UTF-8 bytes.
      var bytes = body.length;
      for (var i = 0; i < body.length; i++) {
        final c = body.codeUnitAt(i);
        if (c >= 128) bytes += c < 2048 || (c >= 0xd800 && c <= 0xdfff) ? 1 : 2;
      }
      _local['requestBytes'] = bytes;
      if (payload['reasoning'] case {'effort': final String effort}) {
        if (ModelReasoningEffort.values.any((e) => e.name == effort)) {
          _local['reasoningEffort'] = effort;
        }
      }
      final route = _affinity?.id;
      if (route == null ||
          route.length > 128 ||
          owner == null ||
          input.length > _maxItems) {
        return;
      }
      _current = _Baseline(route, owner, input, payload, _store);
    } on Object {
      // Comparison is never a prerequisite for sending an authorized request.
      _current = null;
    }
  }

  void submitted({
    required OpenAiRequestProfile profile,
    required bool sessionIdHeaderSent,
  }) {
    _local['profile'] = profile.name;
    _local['sessionIdHeaderSent'] = sessionIdHeaderSent;
    try {
      _current?.submittedMs ??= _store._elapsedMs();
    } on Object {
      _current = null;
    }
  }

  Map<String, Object?> details(
    Map<String, Object?> response,
    int attempts,
    int retries,
  ) {
    try {
      final current = _current;
      if (current?.submittedMs != null) {
        if (_previous != null) {
          _local.addAll(current!.compare(_previous));
        } else if (_affinity!.state == null) {
          _local['status'] = 'initial';
        }
      }
      final reported = openAiResponseObservations(response);
      return {
        'openai.requestContinuity.v1': {
          'local': {
            ..._local,
            'httpAttempts': attempts,
            'transportRetries': retries,
          },
          if (reported.isNotEmpty) 'reported': reported,
        },
      };
    } on Object {
      return const {};
    }
  }

  // Even a semantic terminal without usage can supply the next baseline.
  // No provider response (validation/transport failure) breaks the chain.
  ModelProviderNativeEnvelope? finish(bool receivedTerminal) {
    if (_affinity == null) return null;
    try {
      if (receivedTerminal && _current?.submittedMs != null) {
        return _store._retain(_current!);
      }
    } on Object {
      // A gap marker does not name a baseline.
    }
    return _state(const {});
  }
}
