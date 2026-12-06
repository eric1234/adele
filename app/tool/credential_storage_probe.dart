import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:adele_credential_store/adele_credential_store.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_desktop/core/native_credential_storage_adapter.dart';

const _deadline = Duration(seconds: 20);

/// Shared only by the maintained host smoke and its widget test, not plugins.
bool get isCredentialSmokeFixture {
  final env = Platform.environment;
  final root = env['ADELE_CREDENTIAL_STORAGE_FIXTURE'];
  final bus = env['DBUS_SESSION_BUS_ADDRESS'];
  return Platform.isLinux &&
      env['ADELE_CREDENTIAL_STORAGE_SMOKE'] == '1' &&
      root != null &&
      Directory(root).isAbsolute &&
      root.split('/').last.startsWith('adele-credential-smoke-') &&
      Directory(root).existsSync() &&
      bus != null &&
      bus.startsWith('unix:path=$root/run/') &&
      bus != env['ADELE_CREDENTIAL_STORAGE_PARENT_BUS'] &&
      env['XDG_DATA_HOME'] == '$root/data' &&
      env['XDG_RUNTIME_DIR'] == '$root/run' &&
      env['GNOME_KEYRING_CONTROL'] == '$root/control';
}

String disposableCredentialValue([int asciiBytes = 44]) {
  final random = Random.secure();
  return String.fromCharCodes(
    List.generate(asciiBytes, (_) => 0x61 + random.nextInt(26)),
  );
}

void _require(bool condition) {
  if (!condition) throw StateError('Credential smoke assertion failed.');
}

Future<void> _verifyValue(
  CredentialService service,
  CredentialReference reference,
  String? expected,
) async {
  _require(
    await service.contains(reference).timeout(_deadline) == (expected != null),
  );
  _require(
    (await service.read(reference).timeout(_deadline))?.reveal() == expected,
  );
}

Future<void> _serviceFailure(
  Future<Object?> Function() operation,
  CredentialFailureKind kind,
) async {
  try {
    await operation().timeout(_deadline);
  } on CredentialFailure catch (failure) {
    _require(failure.kind == kind);
    return;
  }
  throw StateError('Expected safe application credential failure.');
}

void _nativeFailure(
  void Function() operation,
  NativeCredentialFailureKind kind,
) {
  try {
    operation();
  } on NativeCredentialFailure catch (failure) {
    _require(failure.kind == kind);
    return;
  }
  throw StateError('Expected safe native credential failure.');
}

Future<void> main(List<String> args) async {
  final reopening = args.length == 2 && args.first == '--reopen';
  if (!isCredentialSmokeFixture ||
      !(reopening ||
          (args.length == 1 &&
              ['--recover', '--unavailable'].contains(args.single)))) {
    stderr.writeln('Refusing probe outside maintained private fixture.');
    exitCode = 2;
    return;
  }
  // `dart run` may leave its hook progress on an unterminated stdout line.
  stdout.writeln();
  final a = CredentialReference.generate();
  final b = CredentialReference.generate();
  var service = createNativeCredentialService();
  var mutationAdmitted = false;
  try {
    _require(NativeCredentialStore.isSupported);
    const maximum = 64 * 1024;
    _require(NativeCredentialStore.maximumBytes == maximum);
    _require(CredentialSecret.maximumBytes == maximum);
    if (reopening) {
      final reference = CredentialReference.parse(args[1]);
      final expected = await stdin
          .transform(utf8.decoder)
          .join()
          .timeout(_deadline);
      _require(utf8.encode(expected).length == maximum);
      await _verifyValue(service, reference, expected);
      return;
    }
    // A leading BOM is data in opaque storage, not a text signature.
    final small = '\ufeff${disposableCredentialValue()}';

    // These synchronous calls run in this dedicated CLI process, never Flutter's
    // UI isolate. Retrying below in this same isolate catches global init caches.
    for (final operation in <void Function()>[
      () => NativeCredentialStore.contains(a.value),
      () => NativeCredentialStore.read(a.value),
      () => NativeCredentialStore.write(a.value, small),
      () => NativeCredentialStore.delete(a.value),
    ]) {
      _nativeFailure(operation, NativeCredentialFailureKind.unavailable);
    }
    await _serviceFailure(
      () => service.contains(a),
      CredentialFailureKind.unavailable,
    );
    await _serviceFailure(
      () => service.read(a),
      CredentialFailureKind.unavailable,
    );
    if (args.single == '--unavailable') {
      stdout.writeln('PASS_UNAVAILABLE');
      return;
    }
    stdout.writeln('UNAVAILABLE');
    final retry = await stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(_deadline);
    _require(retry == 'retry');
    _require(!NativeCredentialStore.contains(a.value));
    _require(!await service.contains(a).timeout(_deadline));
    stdout.writeln('PASS_RECOVERY');

    _nativeFailure(
      () => NativeCredentialStore.read('../outside'),
      NativeCredentialFailureKind.invalidReference,
    );
    final over = '${'\u00e9' * (maximum ~/ 2)}x';
    _require(utf8.encode(over).length == maximum + 1);
    _nativeFailure(
      () => NativeCredentialStore.write(a.value, over),
      NativeCredentialFailureKind.invalidSecret,
    );
    await _serviceFailure(
      () => service.store(a, CredentialSecret(over)),
      CredentialFailureKind.invalidSecret,
    );
    await _verifyValue(service, a, null);

    // Representative token sizes, not a production bundle format.
    final bundle = jsonEncode({
      'tokens': [
        for (final size in [2106, 196, 1157]) disposableCredentialValue(size),
      ],
      'metadata': disposableCredentialValue(650),
    });
    _require(utf8.encode(bundle).length > 2560);
    final created = disposableCredentialValue(maximum);
    final replaced = disposableCredentialValue(maximum);
    _require(created != replaced);
    mutationAdmitted = true;
    await service.store(a, CredentialSecret(bundle)).timeout(_deadline);
    await service.store(b, CredentialSecret(created)).timeout(_deadline);
    await _verifyValue(service, a, bundle);
    await _verifyValue(service, b, created);
    await service.replace(a, CredentialSecret(small)).timeout(_deadline);
    await _verifyValue(service, a, small);
    await service.replace(a, CredentialSecret(replaced)).timeout(_deadline);
    await _verifyValue(service, a, replaced);
    await _serviceFailure(
      () => service.replace(a, CredentialSecret(over)),
      CredentialFailureKind.invalidSecret,
    );
    await service.close().timeout(_deadline);
    service = createNativeCredentialService();
    await _verifyValue(service, a, replaced);
    await _verifyValue(service, b, created);
    stdout.writeln('PASS_CAPACITY');

    // Admit all work without yielding: the production owner must preserve FIFO
    // across its Isolate.run adapter and fence close synchronously while draining.
    final replacing = service.replace(a, CredentialSecret(bundle));
    final reading = service.read(a);
    final deleting = service.delete(b);
    final closing = service.close();
    final work = Future.wait<Object?>([replacing, reading, deleting, closing]);
    await _serviceFailure(
      () => service.contains(a),
      CredentialFailureKind.closed,
    );
    final results = await work.timeout(_deadline);
    _require((results[1] as CredentialSecret?)?.reveal() == bundle);
    service = createNativeCredentialService();
    await _verifyValue(service, b, null);
    await _verifyValue(service, a, bundle);
    await service.delete(a).timeout(_deadline);
    await _verifyValue(service, a, null);
    stdout.writeln('PASS_SERVICE');
  } on Object {
    stderr.writeln('FAIL production credential probe (details redacted)');
    exitCode = 1;
  } finally {
    try {
      await service.close().timeout(_deadline);
      if (mutationAdmitted) {
        final cleanup = createNativeCredentialService();
        try {
          await (() async {
            for (final reference in [a, b]) {
              await cleanup.read(reference);
              await cleanup.delete(reference);
              _require(!await cleanup.contains(reference));
            }
          })().timeout(_deadline);
          stdout.writeln('PASS_CLEANUP');
        } finally {
          await cleanup.close().timeout(_deadline);
        }
      }
    } on Object {
      stderr.writeln(
        'FAIL production credential probe cleanup (details redacted)',
      );
      exitCode = 1;
    }
  }
}
