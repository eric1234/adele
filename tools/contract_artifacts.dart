import 'dart:io';

// Keep prerequisites runnable before generated contract consumers compile.
// ignore: avoid_relative_lib_imports
import '../packages/plugin_builder/lib/plugin_builder.dart';
import 'desktop_artifact_cache.dart';
import 'desktop_tool_artifacts.dart';
import 'flutter_sdk.dart';

Future<void> prepareValidationContracts(Directory root, FlutterSdk sdk) =>
    withDesktopArtifactCache(root, (cache) async {
      final tools = await DesktopToolArtifacts.prepare(
        repositoryRoot: root,
        cache: cache,
        dartExecutable: sdk.dart,
        runtimeExecutable: sdk.runtime,
        environment: sdk.environment,
        aotCompilerFiles: sdk.aotCompilerFiles,
        sdkVersion: sdk.version,
      );
      await runContractCodegen(
        repositoryRoot: root,
        dartExecutable: sdk.runtime,
        environment: sdk.environment,
        tools: tools,
        options: const ['--incremental'],
      );
      await tools.validate();
      await tools.cache.publishComponents();
    });

Future<void> runContractCodegen({
  required Directory repositoryRoot,
  required String dartExecutable,
  required Map<String, String> environment,
  List<String> options = const <String>[],
  DesktopToolArtifacts? tools,
}) async {
  const stage = 'contract-generation';
  final arguments = <String>[
    if (tools == null) ...[
      'run',
      'packages/contract_codegen/bin/contract_codegen.dart',
    ] else
      tools.generator.path,
    ...options,
  ];
  stdout.writeln('==> $stage${options.isEmpty ? '' : ' ${options.join(' ')}'}');
  final ProcessResult result;
  try {
    result = await Process.run(
      dartExecutable,
      arguments,
      workingDirectory: repositoryRoot.path,
      environment: {
        ...environment,
        if (tools != null)
          'ADELE_CONTRACT_GENERATOR_IDENTITY': tools.generatorIdentity,
      },
      includeParentEnvironment: false,
      runInShell: Platform.isWindows,
    );
  } on ProcessException catch (error) {
    throw PluginBuildFailure('$stage could not start: $error');
  }
  final diagnostic = PluginBuildDiagnostic(
    stage: stage,
    command: <String>[dartExecutable, ...arguments],
    workingDirectory: repositoryRoot.path,
    exitCode: result.exitCode,
    stdoutText: result.stdout.toString(),
    stderrText: result.stderr.toString(),
  );
  stdout.write(diagnostic.stdoutText);
  stderr.write(diagnostic.stderrText);
  if (result.exitCode != 0) {
    throw PluginBuildFailure(
      '$stage failed with exit code ${result.exitCode}.',
      diagnostic: diagnostic,
    );
  }
}
