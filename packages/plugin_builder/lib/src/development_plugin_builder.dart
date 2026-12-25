import 'dart:async';
import 'dart:convert';
import 'dart:io';

final class PluginBuildDiagnostic {
  const PluginBuildDiagnostic({
    required this.stage,
    required this.command,
    required this.workingDirectory,
    required this.exitCode,
    required this.stdoutText,
    required this.stderrText,
  });

  final String stage;
  final List<String> command;
  final String workingDirectory;
  final int exitCode;
  final String stdoutText;
  final String stderrText;
}

final class PluginBuildResult {
  const PluginBuildResult({
    required this.buildId,
    required this.buildDirectory,
    required this.backendArtifact,
    required this.frontendArtifact,
    required this.diagnostics,
  });

  final String buildId;
  final Directory buildDirectory;
  final File backendArtifact;
  final File frontendArtifact;
  final List<PluginBuildDiagnostic> diagnostics;
}

final class BackendHostBuildResult {
  const BackendHostBuildResult({
    required this.artifact,
    required this.diagnostic,
  });

  final File artifact;
  final PluginBuildDiagnostic diagnostic;
}

final class PluginBuildFailure implements Exception {
  const PluginBuildFailure(this.message, {this.diagnostic});

  final String message;
  final PluginBuildDiagnostic? diagnostic;

  @override
  String toString() => 'PluginBuildFailure: $message';
}

/// Compiles one snapshot, leaving source/toolchain selection and artifact
/// lifetime to the caller. Diagnostics are delivered even on compiler failure.
Future<PluginBuildDiagnostic> compileAotSnapshot({
  required String dartExecutable,
  required Directory workingDirectory,
  required String entrypoint,
  required File artifact,
  required String stage,
  File? depfile,
  File? packageConfig,
  Map<String, String>? environment,
  FutureOr<void> Function(PluginBuildDiagnostic diagnostic)? onDiagnostic,
}) async {
  await artifact.parent.create(recursive: true);
  final PluginBuildDiagnostic diagnostic;
  try {
    diagnostic = await _run(
      stage,
      dartExecutable,
      <String>[
        'compile',
        'aot-snapshot',
        entrypoint,
        '-o',
        artifact.absolute.path,
        if (depfile != null) ...['--depfile', depfile.absolute.path],
        if (packageConfig != null) ...[
          '--packages',
          packageConfig.absolute.path,
        ],
      ],
      workingDirectory.path,
      environment: environment,
    );
  } on ProcessException catch (error) {
    throw PluginBuildFailure('$stage could not start: $error');
  }
  await onDiagnostic?.call(diagnostic);
  _requireSuccess(diagnostic);
  if (!await artifact.exists()) {
    throw PluginBuildFailure(
      '$stage produced no artifact: ${artifact.path}',
      diagnostic: diagnostic,
    );
  }
  return diagnostic;
}

final class DevelopmentPluginBuilder {
  const DevelopmentPluginBuilder();

  Future<BackendHostBuildResult> buildBackendHost({
    required Directory repositoryRoot,
    required String dartExecutable,
  }) async {
    final Directory output = Directory(
      '${repositoryRoot.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}adele${Platform.pathSeparator}development-runtime${Platform.pathSeparator}backend-host',
    );
    await output.create(recursive: true);
    final File artifact = File(
      '${output.path}${Platform.pathSeparator}adele_backend_host.aot',
    );
    final String entrypoint =
        '${repositoryRoot.path}${Platform.pathSeparator}packages${Platform.pathSeparator}plugin_backend_host${Platform.pathSeparator}bin${Platform.pathSeparator}adele_backend_host.dart';
    final PluginBuildDiagnostic diagnostic = await compileAotSnapshot(
      stage: 'backend-host-compilation',
      dartExecutable: dartExecutable,
      entrypoint: entrypoint,
      artifact: artifact,
      workingDirectory: repositoryRoot,
    );
    return BackendHostBuildResult(artifact: artifact, diagnostic: diagnostic);
  }

  Future<PluginBuildResult> prepareBackend({
    required Directory repositoryRoot,
    required Directory pluginDirectory,
    required String dartExecutable,
    required String flutterExecutable,
    required String expectedDartVersion,
    required String expectedFlutterVersion,
  }) async {
    final Map<String, String> manifest = await _readManifest(pluginDirectory);
    final String pluginId = _required(manifest, 'id');
    final String contractRelative = _required(manifest, 'contract');
    final String backendRelative = _required(manifest, 'backend');
    final String backendEntrypoint = _required(manifest, 'backendEntrypoint');
    final Directory contractDirectory = Directory(
      '${pluginDirectory.path}${Platform.pathSeparator}$contractRelative',
    ).absolute;
    if (!contractDirectory.existsSync()) {
      throw PluginBuildFailure(
        'Contract package does not exist: ${contractDirectory.path}',
      );
    }
    final Directory backendDirectory = Directory(
      '${pluginDirectory.path}${Platform.pathSeparator}$backendRelative',
    ).absolute;
    if (!backendDirectory.existsSync()) {
      throw PluginBuildFailure(
        'Backend package does not exist: ${backendDirectory.path}',
      );
    }

    final List<PluginBuildDiagnostic> diagnostics = <PluginBuildDiagnostic>[];
    final PluginBuildDiagnostic dartVersion = await _run(
      'configuration',
      dartExecutable,
      const <String>['--version'],
      repositoryRoot.path,
    );
    diagnostics.add(dartVersion);
    if (!dartVersion.stderrText.contains(expectedDartVersion) &&
        !dartVersion.stdoutText.contains(expectedDartVersion)) {
      throw PluginBuildFailure(
        'Dart toolchain mismatch; expected $expectedDartVersion.',
        diagnostic: dartVersion,
      );
    }
    _requireSuccess(dartVersion);

    final String contractPackageName = await _readPackageName(
      contractDirectory,
    );
    final File contractSource = File(
      '${contractDirectory.path}${Platform.pathSeparator}lib${Platform.pathSeparator}$contractPackageName.dart',
    ).absolute;
    if (!contractSource.existsSync()) {
      throw PluginBuildFailure(
        'Contract source does not exist: ${contractSource.path}',
      );
    }
    final String generator = File(
      '${repositoryRoot.absolute.path}${Platform.pathSeparator}packages${Platform.pathSeparator}contract_codegen${Platform.pathSeparator}bin${Platform.pathSeparator}contract_codegen.dart',
    ).path;
    final PluginBuildDiagnostic generation;
    try {
      generation = await _run('contract-generation', dartExecutable, <String>[
        'run',
        generator,
        '--source',
        contractSource.path,
      ], repositoryRoot.absolute.path);
    } on ProcessException catch (error) {
      throw PluginBuildFailure('contract-generation could not start: $error');
    }
    diagnostics.add(generation);
    _requireSuccess(generation);

    final PluginBuildDiagnostic flutterVersion = await _run(
      'configuration',
      flutterExecutable,
      const <String>['--version', '--machine'],
      repositoryRoot.path,
    );
    diagnostics.add(flutterVersion);
    if (!flutterVersion.stdoutText.contains(
          '"frameworkVersion":"$expectedFlutterVersion"',
        ) &&
        !flutterVersion.stdoutText.contains(
          '"frameworkVersion": "$expectedFlutterVersion"',
        )) {
      throw PluginBuildFailure(
        'Flutter toolchain mismatch; expected $expectedFlutterVersion.',
        diagnostic: flutterVersion,
      );
    }

    final String buildId = DateTime.now()
        .toUtc()
        .microsecondsSinceEpoch
        .toString();
    final Directory buildDirectory = Directory(
      '${repositoryRoot.path}${Platform.pathSeparator}.dart_tool${Platform.pathSeparator}adele${Platform.pathSeparator}development-runtime${Platform.pathSeparator}plugins${Platform.pathSeparator}$pluginId${Platform.pathSeparator}builds${Platform.pathSeparator}$buildId',
    );
    await buildDirectory.create(recursive: true);
    final File backendArtifact = File(
      '${buildDirectory.path}${Platform.pathSeparator}backend.aot',
    );
    final File frontendArtifact = File(
      '${buildDirectory.path}${Platform.pathSeparator}frontend.evc',
    );

    final PluginBuildDiagnostic resolution = await _run(
      'dependency-resolution',
      dartExecutable,
      const <String>['pub', 'get'],
      backendDirectory.path,
    );
    diagnostics.add(resolution);
    _requireSuccess(resolution);
    final String entrypoint =
        '${backendDirectory.path}${Platform.pathSeparator}${backendEntrypoint.replaceAll('/', Platform.pathSeparator)}';
    if (!File(entrypoint).existsSync()) {
      throw PluginBuildFailure(
        'Backend entrypoint does not exist: $entrypoint',
      );
    }
    await compileAotSnapshot(
      stage: 'backend-compilation',
      dartExecutable: dartExecutable,
      entrypoint: entrypoint,
      artifact: backendArtifact,
      workingDirectory: backendDirectory,
      onDiagnostic: (PluginBuildDiagnostic compilation) async {
        diagnostics.add(compilation);
        await File(
          '${buildDirectory.path}${Platform.pathSeparator}backend.stdout.txt',
        ).writeAsString(compilation.stdoutText);
        await File(
          '${buildDirectory.path}${Platform.pathSeparator}backend.stderr.txt',
        ).writeAsString(compilation.stderrText);
      },
    );
    return PluginBuildResult(
      buildId: buildId,
      buildDirectory: buildDirectory,
      backendArtifact: backendArtifact,
      frontendArtifact: frontendArtifact,
      diagnostics: List<PluginBuildDiagnostic>.unmodifiable(diagnostics),
    );
  }

  Future<void> activate(PluginBuildResult build) async {
    if (!build.backendArtifact.existsSync() ||
        !build.frontendArtifact.existsSync()) {
      throw const PluginBuildFailure(
        'Both backend and frontend artifacts must exist before activation.',
      );
    }
    final Directory pluginRoot = build.buildDirectory.parent.parent;
    final File current = File(
      '${pluginRoot.path}${Platform.pathSeparator}current.json',
    );
    final String contents = const JsonEncoder.withIndent('  ')
        .convert(<String, Object?>{
          'buildId': build.buildId,
          'buildDirectory': build.buildDirectory.path,
          'backendArtifact': build.backendArtifact.path,
          'frontendArtifact': build.frontendArtifact.path,
        });
    final File temporary = File('${current.path}.tmp.$pid');
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(current.path);
  }
}

Future<Map<String, String>> _readManifest(Directory pluginDirectory) async {
  final File file = File(
    '${pluginDirectory.path}${Platform.pathSeparator}adele_plugin.yaml',
  );
  if (!file.existsSync()) throw const PluginBuildFailure('Missing manifest.');
  final Map<String, String> values = <String, String>{};
  String? section;
  for (final String rawLine in await file.readAsLines()) {
    final String line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line == 'packages:') {
      section = 'packages';
      continue;
    }
    final int separator = line.indexOf(':');
    if (separator < 1) continue;
    final String key = line.substring(0, separator).trim();
    final String value = line.substring(separator + 1).trim();
    values[section == 'packages' ? key : key] = value;
  }
  if (values['manifestVersion'] != '1') {
    throw const PluginBuildFailure('Unsupported manifest version.');
  }
  return values;
}

Future<String> _readPackageName(Directory packageDirectory) async {
  final File pubspec = File(
    '${packageDirectory.path}${Platform.pathSeparator}pubspec.yaml',
  );
  if (!pubspec.existsSync()) {
    throw PluginBuildFailure(
      'Contract package pubspec does not exist: ${pubspec.path}',
    );
  }
  for (final String rawLine in await pubspec.readAsLines()) {
    if (rawLine.startsWith('name:')) {
      final String name = rawLine.substring('name:'.length).trim();
      if (RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(name)) return name;
      throw PluginBuildFailure(
        'Invalid contract package name in ${pubspec.path}: $name',
      );
    }
  }
  throw PluginBuildFailure(
    'Missing package name in contract pubspec: ${pubspec.path}',
  );
}

String _required(Map<String, String> values, String key) {
  final String? value = values[key];
  if (value == null || value.isEmpty) {
    throw PluginBuildFailure('Missing manifest field: $key.');
  }
  return value;
}

Future<PluginBuildDiagnostic> _run(
  String stage,
  String executable,
  List<String> arguments,
  String workingDirectory, {
  Map<String, String>? environment,
}) async {
  final ProcessResult result = await Process.run(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: environment == null,
    runInShell: Platform.isWindows,
  );
  return PluginBuildDiagnostic(
    stage: stage,
    command: <String>[executable, ...arguments],
    workingDirectory: workingDirectory,
    exitCode: result.exitCode,
    stdoutText: result.stdout.toString(),
    stderrText: result.stderr.toString(),
  );
}

void _requireSuccess(PluginBuildDiagnostic diagnostic) {
  if (diagnostic.exitCode != 0) {
    throw PluginBuildFailure(
      '${diagnostic.stage} failed with exit code ${diagnostic.exitCode}.',
      diagnostic: diagnostic,
    );
  }
}
