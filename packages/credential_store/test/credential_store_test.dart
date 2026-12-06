import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:adele_credential_store/adele_credential_store.dart';
import 'package:adele_credential_store/src/native.dart';
import 'package:ffi/ffi.dart';
import 'package:test/test.dart';

const _reference = 'cred_0123456789abcdef0123456789abcdef';
const _asset = 'package:adele_credential_store/src/native.dart';
const _capacity = NativeCredentialStore.maximumBytes;

@Native<
  Uint32 Function(
    Uint32,
    Pointer<Uint8>,
    UintPtr,
    Pointer<Uint8>,
    UintPtr,
    Pointer<Uint8>,
    UintPtr,
    Pointer<UintPtr>,
  )
>(symbol: 'adele_credentials_request', assetId: _asset)
external int _request(
  int operation,
  Pointer<Uint8> reference,
  int referenceLength,
  Pointer<Uint8> secret,
  int secretLength,
  Pointer<Uint8> output,
  int capacity,
  Pointer<UintPtr> length,
);

Matcher _failure(NativeCredentialFailureKind kind) =>
    isA<NativeCredentialFailure>().having((error) => error.kind, 'kind', kind);

void main() {
  test('platform support is explicit and has no keyring initialization', () {
    expect(NativeCredentialStore.isSupported, Abi.current() == Abi.linuxX64);
    expect(_capacity, 65536);
  });

  test('references are exact lowercase ASCII with no diagnostic payload', () {
    expect(encodeReference(_reference), _reference.codeUnits);
    for (final reference in [
      '',
      '../private',
      '${_reference}a',
      _reference.substring(1),
      _reference.toUpperCase(),
      '$_reference\n',
      'cred_${'0' * 31}\u0000',
      'cred_${'0' * 31}\u00e9',
    ]) {
      for (final call in <void Function()>[
        () => NativeCredentialStore.read(reference),
        () => NativeCredentialStore.contains(reference),
        () => NativeCredentialStore.write(reference, 'fixture'),
        () => NativeCredentialStore.delete(reference),
      ]) {
        expect(
          call,
          throwsA(_failure(NativeCredentialFailureKind.invalidReference)),
        );
      }
    }
  });

  test('invalid secrets are rejected before native access', () {
    for (final value in [
      '',
      '\u0000',
      'a\u0000b',
      'x' * (_capacity + 1),
      '${'\u{1f512}' * (_capacity ~/ 4)}x',
      String.fromCharCode(0xd800),
      String.fromCharCode(0xdc00),
      String.fromCharCodes([0xd800, 0x61]),
      String.fromCharCodes([0xd800, 0xd800, 0xdc00]),
    ]) {
      expect(
        () => NativeCredentialStore.write(_reference, value),
        throwsA(_failure(NativeCredentialFailureKind.invalidSecret)),
      );
    }
  });

  test('limit counts strict UTF-8 bytes, including exact-bound Unicode', () {
    for (final value in [
      'x' * _capacity,
      '\u00e9' * (_capacity ~/ 2),
      '\u{1f512}' * (_capacity ~/ 4),
    ]) {
      final bytes = encodeSecret(value);
      expect(bytes.length, _capacity);
      expect(utf8.decode(bytes) == value, isTrue);
      bytes.fillRange(0, bytes.length, 0);
      expect(bytes.every((byte) => byte == 0), isTrue);
    }
    expect(encodeSecret(' '), [32]);
    expect(encodeSecret('\n'), [10]);
    expect(encodeSecret('x' * 2561).length, 2561);
  });

  test('all exception strings are fixed and expose no native cause', () {
    for (final kind in NativeCredentialFailureKind.values) {
      expect(
        NativeCredentialFailure(kind).toString(),
        'NativeCredentialFailure(${kind.name})',
      );
    }
  });

  test('only successful absence maps to null or false, never failed write', () {
    for (final operation in [1, 3, 4]) {
      expect(decodeResponse(operation, 1, 0, null), (false, null));
    }
    expect(
      () => decodeResponse(2, 1, 0, null),
      throwsA(_failure(NativeCredentialFailureKind.failed)),
    );
    for (final operation in [2, 3, 4]) {
      expect(decodeResponse(operation, 0, 0, null), (true, null));
    }
  });

  test('fixed error statuses and unknown/ambiguous codes fail closed', () {
    for (final operation in [0, 5]) {
      for (final status in [0, 1]) {
        expect(
          () => decodeResponse(operation, status, 0, null),
          throwsA(_failure(NativeCredentialFailureKind.failed)),
        );
      }
    }
    for (final entry in {
      2: NativeCredentialFailureKind.unavailable,
      3: NativeCredentialFailureKind.failed,
      4: NativeCredentialFailureKind.invalidReference,
      5: NativeCredentialFailureKind.invalidSecret,
      6: NativeCredentialFailureKind.corruptData,
      7: NativeCredentialFailureKind.failed,
      8: NativeCredentialFailureKind.failed,
      999: NativeCredentialFailureKind.failed,
    }.entries) {
      expect(
        () => decodeResponse(1, entry.key, 0, null),
        throwsA(_failure(entry.value)),
      );
    }
  });

  test(
    'malformed returned bytes are corrupt, not replacement text or missing',
    () {
      for (final bytes in <List<int>>[
        [],
        [0],
        [0xff],
        [0xc0, 0x80],
        [0xed, 0xa0, 0x80],
        [0xf0, 0x90],
        [97, 0, 98],
      ]) {
        expect(
          () => decodeResponse(1, 0, bytes.length, Uint8List.fromList(bytes)),
          throwsA(_failure(NativeCredentialFailureKind.corruptData)),
        );
      }
    },
  );

  test('response lengths are bounded and checked before reading output', () {
    for (final length in [-1, _capacity + 1]) {
      expect(
        () => decodeResponse(1, 0, length, null),
        throwsA(_failure(NativeCredentialFailureKind.failed)),
      );
    }
    for (final status in [1, 2, 3, 4, 5, 6, 999]) {
      expect(
        () => decodeResponse(1, status, 1, null),
        throwsA(_failure(NativeCredentialFailureKind.failed)),
      );
    }
    expect(
      () => decodeResponse(4, 0, 1, null),
      throwsA(_failure(NativeCredentialFailureKind.failed)),
    );
    expect(
      () => decodeResponse(1, 0, 2, Uint8List(1)),
      throwsA(_failure(NativeCredentialFailureKind.corruptData)),
    );
  });

  test('decoded string owns its data after caller clears native output', () {
    final value = '\u{1f512}' * (_capacity ~/ 4);
    final bytes = encodeSecret(value);
    final result = decodeResponse(1, 0, bytes.length, bytes);
    bytes.fillRange(0, bytes.length, 0);
    expect(result.$1, isTrue);
    expect(result.$2 == value, isTrue);
  });

  test('leading BOM bytes round-trip as part of the opaque value', () {
    for (final value in ['\ufeff', '\ufeff\ufeff${'x' * (_capacity - 6)}']) {
      final bytes = encodeSecret(value);
      expect(decodeResponse(1, 0, bytes.length, bytes).$2 == value, isTrue);
      bytes.fillRange(0, bytes.length, 0);
    }
  });

  test(
    'unsupported platforms refuse valid calls without loading native ABI',
    () {
      if (NativeCredentialStore.isSupported) return;
      for (final call in <void Function()>[
        () => NativeCredentialStore.read(_reference),
        () => NativeCredentialStore.contains(_reference),
        () => NativeCredentialStore.write(_reference, 'fixture'),
        () => NativeCredentialStore.delete(_reference),
      ]) {
        expect(
          call,
          throwsA(_failure(NativeCredentialFailureKind.unavailable)),
        );
      }
    },
  );

  test('native ABI validation leaves caller-owned output untouched', () {
    final keyLength = _reference.length; // Valid references are ASCII.
    final key = calloc<Uint8>(keyLength);
    final secret = calloc<Uint8>(2);
    final output = calloc<Uint8>(_capacity);
    final length = calloc<UintPtr>();
    try {
      final keyBytes = key.asTypedList(keyLength)
        ..setAll(0, _reference.codeUnits);
      secret.asTypedList(2).setAll(0, [0xff, 0]);
      final outputBytes = output.asTypedList(_capacity);
      outputBytes.fillRange(0, _capacity, 0xa5);
      for (var i = 0; i < 3; i++) {
        length.value = 99;
        expect(_request(2, key, keyLength, secret, 1, nullptr, 0, length), 5);
        expect(length.value, 0);
        length.value = 99;
        expect(
          _request(
            1,
            key,
            keyLength - 1,
            nullptr,
            0,
            output,
            _capacity,
            length,
          ),
          4,
        );
        expect(length.value, 0);
        expect(outputBytes.every((byte) => byte == 0xa5), isTrue);
        expect(keyBytes, _reference.codeUnits);
        expect(secret.asTypedList(2), [0xff, 0]);
      }
    } finally {
      key.asTypedList(keyLength).fillRange(0, keyLength, 0);
      secret.asTypedList(2).fillRange(0, 2, 0);
      output.asTypedList(_capacity).fillRange(0, _capacity, 0);
      length.value = 0;
      calloc.free(key);
      calloc.free(secret);
      calloc.free(output);
      calloc.free(length);
    }
  });
}
