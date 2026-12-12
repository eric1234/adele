import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

List<int> _randomBytes() {
  final random = Random.secure();
  return List.generate(32, (_) => random.nextInt(256));
}

/// A live submission owner, never a credential, registration or account ID.
/// Issue the unrelated opaque scope only on the first eligible completion.
final class OpenAiReplayOwner {
  String? _scope;
  String? get scope => _scope;
  String issue() => _scope ??= base64Url.encode(_randomBytes());
}

/// One configured API route reads its key afresh for every invocation. Compare
/// the exact delivered value privately, without keeping it or exposing the tag.
/// Returning to a previous key after a change must not revive its old owner.
final class OpenAiApiKeyReplay {
  late final _mac = Hmac(sha256, _randomBytes());
  Digest? _last;
  OpenAiReplayOwner? _owner;

  OpenAiReplayOwner capture(String key) {
    final bytes = Uint16List.fromList(key.codeUnits).buffer.asUint8List();
    final tag = _mac.convert(bytes);
    if (tag != _last) {
      _last = tag;
      _owner = OpenAiReplayOwner();
    }
    return _owner!;
  }

  void invalidate() {
    _last = null;
    _owner = null;
  }
}
