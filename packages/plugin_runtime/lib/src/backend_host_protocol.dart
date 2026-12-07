import 'dart:convert';
import 'dart:typed_data';

/// Exact-match runtime/shared-host wire version, not an installed-manifest version.
///
/// Before the first release, unstable wire changes keep this version in place.
/// Rebuild a coherent runtime/host/backend set; prior development artifacts are
/// unsupported even when their protocol version matches. Increment only when
/// released artifacts establish a compatibility boundary.
/// `startPlugin` requires explicit `settings` and `records`, even when empty.
/// Its optional `startupManagedCapture` carries only a validated capture result.
/// Record shape/bounds are owned by public backend support, not framing or ready
/// advertisements; all participating artifacts must be rebuilt together.
const int backendHostProtocolVersion = 1;
const String backendHostRawServiceId = 'plugin';
const int backendHostStreamWindow = 1;
const int maximumBackendHostFrameLength = 8 * 1024 * 1024;

final class BackendHostProtocolException implements Exception {
  const BackendHostProtocolException(this.message);

  final String message;

  @override
  String toString() => 'BackendHostProtocolException: $message';
}

Uint8List encodeBackendHostFrame(Map<String, Object?> message) {
  late final Uint8List payload;
  try {
    payload = utf8.encode(jsonEncode(message));
  } on Object {
    throw const BackendHostProtocolException(
      'Frame payload is not JSON serializable.',
    );
  }
  if (payload.length > maximumBackendHostFrameLength) {
    throw const BackendHostProtocolException('Frame is too large.');
  }
  final ByteData header = ByteData(4)..setUint32(0, payload.length, Endian.big);
  return Uint8List.fromList(<int>[...header.buffer.asUint8List(), ...payload]);
}

final class BackendHostFrameDecoder {
  final BytesBuilder _buffer = BytesBuilder(copy: false);

  List<Map<String, Object?>> add(List<int> bytes) {
    _buffer.add(bytes);
    final Uint8List available = _buffer.takeBytes();
    int offset = 0;
    final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
    while (available.length - offset >= 4) {
      final int length = ByteData.sublistView(
        available,
        offset,
        offset + 4,
      ).getUint32(0, Endian.big);
      if (length > maximumBackendHostFrameLength) {
        throw BackendHostProtocolException(
          'Frame length $length is too large.',
        );
      }
      if (available.length - offset - 4 < length) break;
      final Object? decoded;
      try {
        final String encoded = utf8.decode(
          available.sublist(offset + 4, offset + 4 + length),
          allowMalformed: false,
        );
        decoded = jsonDecode(encoded);
      } on Object {
        // Parser exceptions can retain and print the secret-bearing source frame.
        throw const BackendHostProtocolException(
          'Frame payload is not valid JSON.',
        );
      }
      if (decoded is! Map) {
        throw const BackendHostProtocolException(
          'Frame payload is not an object.',
        );
      }
      final Map<String, Object?> message = <String, Object?>{};
      for (final MapEntry<Object?, Object?> entry in decoded.entries) {
        if (entry.key is! String) {
          throw const BackendHostProtocolException(
            'Frame key is not a string.',
          );
        }
        message[entry.key as String] = entry.value;
      }
      messages.add(message);
      offset += 4 + length;
    }
    if (offset < available.length) _buffer.add(available.sublist(offset));
    return messages;
  }
}
