import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:contract_codegen/contract_codegen.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:test/test.dart';

import 'backend_test_sdk.dart';

const _bound = Duration(seconds: 10);

String byteStreamOptions(
  String executable,
  Directory cwd, {
  String? scenario,
}) => jsonEncode({
  'executable': executable,
  'cwd': cwd.path,
  'scenario': scenario,
  'exposures': <Object>[],
});

Future<Directory> prepareByteStreams() async {
  final sdk = backendTestSdk();
  final parent = await Directory('.dart_tool').absolute.create(recursive: true);
  final build = await parent.createTemp('byte-stream-');
  addTearDown(() => build.delete(recursive: true).timeout(_bound));
  for (final name in [
    'byte_stream_contract',
    'byte_stream_backend',
    'byte_stream_consumer',
    'byte_stream_driver',
    'prepared_environment_capability_support',
  ]) {
    await File('test/fixtures/$name.dart.txt').copy('${build.path}/$name.dart');
  }
  await File(
    'test/fixtures/byte_stream_glob.dart',
  ).copy('${build.path}/byte_stream_glob.dart');
  const compileBound = Duration(minutes: 1);
  await ContractGenerator(sdkPath: File(sdk.dart).parent.parent.path)
      .apply(File('${build.path}/byte_stream_contract.dart'), check: false)
      .timeout(compileBound);
  // The driver needs the temporary dispatcher too. Compile once, but start
  // a fresh host with both activations for each consumer invocation.
  for (final (entrypoint, artifact) in [
    ('packages/plugin_backend_host/bin/adele_backend_host.dart', 'host.aot'),
    ('${build.path}/byte_stream_backend.dart', 'backend.aot'),
    ('${build.path}/byte_stream_consumer.dart', 'consumer.aot'),
    ('${build.path}/byte_stream_driver.dart', 'driver.aot'),
  ]) {
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: Directory.current.parent,
      entrypoint: entrypoint,
      artifact: File('${build.path}/$artifact'),
      stage: 'byte-stream-integration $artifact',
    ).timeout(compileBound);
  }
  return build;
}

Future<Map<String, Object?>> runByteConsumer(
  Directory build,
  String providerOptions, {
  bool retire = false,
  String? consumerCase,
}) async {
  final sdk = backendTestSdk();
  final driver = await Process.start(sdk.aotRuntime, [
    '${build.path}/driver.aot',
    sdk.aotRuntime,
    providerOptions,
    retire ? 'retire' : 'continue',
    ?consumerCase,
  ]).timeout(_bound);
  const limit = 16 * 1024;
  Future<List<int>> capture(Stream<List<int>> pipe) =>
      pipe.expand((chunk) => chunk).take(limit + 1).toList();
  final output = capture(driver.stdout);
  final errors = capture(driver.stderr);
  try {
    final code = await driver.exitCode.timeout(const Duration(minutes: 1));
    final diagnostic = utf8.decode(await errors.timeout(_bound));
    expect(code, 0, reason: diagnostic);
    expect(diagnostic, isEmpty);
    final bytes = await output.timeout(_bound);
    expect(bytes.length, lessThanOrEqualTo(limit));
    return jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
  } on TimeoutException {
    driver.kill(ProcessSignal.sigkill);
    await driver.exitCode.timeout(_bound);
    rethrow;
  }
}
