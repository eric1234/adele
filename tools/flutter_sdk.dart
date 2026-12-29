import 'dart:convert';
import 'dart:io';

const editorTestLoader = 'FRB_DART_LOAD_EXTERNAL_LIBRARY_NATIVE_LIB_DIR';

/// The launcher is also used before pub resolution. Only the running Dart
/// identifies the bundle, never a shim on PATH or an inherited Flutter root.
final class FlutterSdk {
  FlutterSdk._(this.root, this.dart, this.version, this.environment);

  final String root;
  final String dart;
  final Map<String, Object?> version;
  final Map<String, String> environment;

  String get flutter => '$root/bin/flutter';
  String get runtime => '${File(dart).parent.path}/dartaotruntime';

  // Dart AOT compiler inputs beyond the selected dart and dartaotruntime.
  // Compiling a pure Dart tool doesn't require Flutter desktop engine assets.
  List<String> get aotCompilerFiles => [
    for (final path in [
      'bin/dartvm',
      'bin/snapshots/dartdev_aot.dart.snapshot',
      'bin/snapshots/gen_kernel_aot.dart.snapshot',
      'bin/utils/gen_snapshot',
      'lib/_internal/vm_platform_strong.dill',
      'lib/_internal/vm_platform_product.dill',
      'lib/_internal/vm_platform.dill',
    ])
      '$root/bin/cache/dart-sdk/$path',
  ];

  String runner(String name) => switch (name) {
    'dart' => dart,
    'flutter' => flutter,
    _ => throw StateError('Unknown SDK runner: $name'),
  };
}

Never _fail(String message) => throw StateError(
  '$message. Run tools/adele.dart with the bundled Dart from the stable '
  'Flutter SDK pinned in toolchain.json (<flutter>/bin/dart).',
);

Map<String, Object?> _decode(String text, String source) {
  try {
    final value = jsonDecode(text);
    if (value is Map<String, Object?>) return value;
  } on FormatException catch (error) {
    _fail('$source: invalid JSON (${error.message})');
  }
  _fail('$source: expected a JSON object');
}

void _requireExecutable(String root, String path) {
  final stat = FileStat.statSync(path);
  if (stat.type != FileSystemEntityType.file) {
    _fail('Required SDK executable is missing: $path');
  }
  if (stat.mode & 0x49 == 0) _fail('Not executable: $path');
  final resolved = File(path).resolveSymbolicLinksSync();
  if (!resolved.startsWith('$root/')) {
    _fail('$path: expected an executable under $root, found $resolved');
  }
}

Future<FlutterSdk> resolveFlutterSdk(
  Directory repository, {
  bool requireAot = false,
}) async {
  try {
    final dart = File(Platform.resolvedExecutable).resolveSymbolicLinksSync();
    const suffix = '/bin/cache/dart-sdk/bin/dart';
    if (!dart.endsWith(suffix)) {
      _fail('Expected <flutter>$suffix, found $dart');
    }
    final root = dart.substring(0, dart.length - suffix.length);
    final flutter = '$root/bin/flutter';
    _requireExecutable(root, dart);
    _requireExecutable(root, '$root/bin/dart');
    _requireExecutable(root, flutter);
    final pinFile = File('${repository.path}/toolchain.json');
    final pin = _decode(await pinFile.readAsString(), pinFile.path);
    final environment = Map.of(Platform.environment)..remove(editorTestLoader);
    environment['FLUTTER_ROOT'] = root;
    environment['PATH'] = ['$root/bin', ?environment['PATH']].join(':');
    final probe = '$flutter --version --machine';
    final result = await Process.run(
      flutter,
      ['--version', '--machine'],
      workingDirectory: repository.path,
      environment: environment,
      includeParentEnvironment: false,
    );
    if (result.exitCode != 0) {
      final detail = result.stderr.toString().trim().split('\n').first;
      _fail(
        '$probe exited ${result.exitCode}${detail.isEmpty ? '' : ': $detail'}',
      );
    }
    final version = _decode(result.stdout as String, probe);
    final reported = version['flutterRoot'];
    if (reported is! String ||
        !Directory(reported).isAbsolute ||
        !Directory(reported).existsSync() ||
        Directory(reported).resolveSymbolicLinksSync() != root) {
      _fail('$flutter flutterRoot: expected $root, found $reported');
    }
    validateFlutterVersion(pin, version, Platform.version.split(' ').first);
    final sdk = FlutterSdk._(root, dart, version, environment);
    if (requireAot) _requireExecutable(root, sdk.runtime);
    return sdk;
  } on FileSystemException catch (error) {
    _fail('${error.path}: ${error.message} (${error.osError?.message})');
  } on ProcessException catch (error) {
    _fail('${error.executable}: ${error.message}');
  }
}

void validateFlutterVersion(
  Map<String, Object?> pin,
  Map<String, Object?> version,
  String runningDart,
) {
  void check(String field, Object? expected, Object? actual) {
    if (expected != actual) _fail('$field: expected $expected, found $actual');
  }

  check('channel', 'stable', version['channel']);
  for (final entry in const {
    'flutter': 'frameworkVersion',
    'flutterRevision': 'frameworkRevision',
    'engineRevision': 'engineRevision',
    'dart': 'dartSdkVersion',
  }.entries) {
    final expected = pin[entry.key];
    final revision = entry.key.endsWith('Revision');
    final pattern = revision ? r'^[0-9a-f]{40}$' : r'^\d+\.\d+\.\d+$';
    if (expected is! String || !RegExp(pattern).hasMatch(expected)) {
      _fail(
        'toolchain.json ${entry.key}: expected a ${revision ? 'revision' : 'version'}, found $expected',
      );
    }
    check(entry.value, expected, version[entry.value]);
  }
  if (version.containsKey('flutterVersion')) {
    check('flutterVersion', pin['flutter'], version['flutterVersion']);
  }
  check('running Dart', pin['dart'], runningDart);
}
