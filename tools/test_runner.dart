import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

const defaultTestDirectory = 'test';

final class TestNameFilter {
  const TestNameFilter.plain(this.value) : option = '--plain-name';
  const TestNameFilter.regex(this.value) : option = '--name';

  final String option;
  final String value;

  List<String> get arguments {
    // Both SDKs inspect standalone flags before the test runner sees them.
    // package:args 2.7.0 only accepts CR/LF in a separate value, though.
    if (!value.contains('\r') && !value.contains('\n')) {
      return ['$option=$value'];
    }
    if (!value.startsWith('--')) return [option, value];

    // Dart also strips some flag prefixes, even with a multiline suffix.
    // A zero-width prefix keeps the pattern out of option position.
    final pattern = option == '--plain-name' ? RegExp.escape(value) : value;
    return ['--name', '(?:)$pattern'];
  }
}

final class TestTarget {
  const TestTarget({
    required this.name,
    required this.path,
    required this.executable,
    required this.arguments,
    this.testDirectory = defaultTestDirectory,
    this.testConcurrency,
    this.ciTestConcurrency,
    this.ciShards = 1,
    this.ciTestFileCosts,
    this.linuxDesktopDeps = false,
    this.linuxPtyDeps = false,
    this.nativeCodeEditor = false,
    this.nativeCodeEditorExemptFiles = const {},
    this.nativeToml = false,
  });

  final List<String> arguments;
  final int? ciTestConcurrency;
  final int ciShards;
  final Map<String, int>? ciTestFileCosts;
  final String executable;
  final bool linuxDesktopDeps;
  final bool linuxPtyDeps;
  final bool nativeCodeEditor;
  final Set<String> nativeCodeEditorExemptFiles;
  final bool nativeToml;
  final String name;
  final String path;
  final String testDirectory;
  final int? testConcurrency;

  bool get supportsTestFilters =>
      (executable == 'dart' || executable == 'flutter') &&
      arguments.firstOrNull == 'test';

  bool requiresNativeCodeEditor(List<String>? testFiles) =>
      nativeCodeEditor &&
      (testFiles == null ||
          testFiles.isEmpty ||
          !testFiles.every(nativeCodeEditorExemptFiles.contains));

  List<String> argumentsFor({
    bool ci = false,
    List<String>? testFiles,
    TestNameFilter? nameFilter,
  }) {
    if (testFiles != null && testFiles.isEmpty) {
      throw ArgumentError('An explicit test file selection must not be empty.');
    }
    final int? concurrency = ci
        ? ciTestConcurrency ?? testConcurrency
        : testConcurrency;
    return <String>[
      ...arguments,
      if (concurrency != null) ...<String>['--concurrency', '$concurrency'],
      if (nameFilter != null) ...nameFilter.arguments,
      if (testFiles != null)
        ...testFiles
      else if (testDirectory != defaultTestDirectory)
        testDirectory,
    ];
  }
}

/// Matches Flutter's recursive directory discovery, returning package-relative
/// paths with '/' separators.
List<String> discoverTestFiles(
  Directory packageRoot, {
  String testDirectory = defaultTestDirectory,
}) {
  final root = packageRoot.absolute;
  final directory = Directory.fromUri(
    root.uri.resolveUri(Uri.directory(testDirectory)),
  );
  return directory
      // Flutter does not traverse linked directories, but accepts file symlinks.
      .listSync(recursive: true, followLinks: false)
      .where(
        (file) =>
            file.path.endsWith('_test.dart') &&
            FileSystemEntity.isFileSync(file.path),
      )
      .map(
        (file) => file.uri.pathSegments
            .skip(root.uri.pathSegments.length - 1)
            .join('/'),
      )
      .toList()
    ..sort();
}

/// Without [costs], FNV-1a keeps existing assignments stable when files are
/// added. With costs, longest-processing-time-first (LPT) assigns whole files by
/// descending cost, then path, to the least-loaded shard (lowest shard id breaks
/// ties). Unlisted files cost 1; hints never filter files.
List<List<String>> partitionTestFiles(
  Directory packageRoot,
  int shardCount, {
  String testDirectory = defaultTestDirectory,
  Map<String, int>? costs,
}) {
  if (shardCount < 1) {
    throw ArgumentError.value(shardCount, 'shardCount', 'must be positive');
  }
  if (costs != null && costs.values.any((cost) => cost < 1)) {
    throw ArgumentError.value(costs, 'costs', 'must be positive');
  }
  final files = discoverTestFiles(packageRoot, testDirectory: testDirectory);
  final shards = List.generate(shardCount, (_) => <String>[]);
  if (costs == null) {
    for (final path in files) {
      // FNV-1a, unsigned 32-bit, over the UTF-8 package-relative path.
      var hash = 0x811c9dc5;
      for (final byte in utf8.encode(path)) {
        hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
      }
      shards[hash % shardCount].add(path);
    }
  } else {
    files.sort((left, right) {
      final byCost = (costs[right] ?? 1).compareTo(costs[left] ?? 1);
      return byCost != 0 ? byCost : left.compareTo(right);
    });
    final loads = List.filled(shardCount, 0);
    for (final path in files) {
      var selected = 0;
      for (var index = 1; index < shardCount; index++) {
        if (loads[index] < loads[selected]) selected = index;
      }
      shards[selected].add(path);
      loads[selected] += costs[path] ?? 1;
    }
  }
  for (var index = 0; index < shards.length; index++) {
    if (shards[index].isEmpty) {
      throw StateError(
        'Test shard ${index + 1}/$shardCount is empty under '
        '${packageRoot.absolute.path}/$testDirectory.',
      );
    }
  }
  return shards;
}

final class TestTargetResult {
  const TestTargetResult({
    required this.target,
    required this.exitCode,
    required this.elapsed,
    this.error,
  });

  final Duration elapsed;
  final Object? error;
  final int exitCode;
  final TestTarget target;

  bool get passed => exitCode == 0;
}

final class TestRunSummary {
  const TestRunSummary({required this.results, required this.elapsed});

  final Duration elapsed;
  final List<TestTargetResult> results;

  List<TestTargetResult> get failures => <TestTargetResult>[
    for (final TestTargetResult result in results)
      if (!result.passed) result,
  ];

  int get passed => results.length - failures.length;

  bool get succeeded => failures.isEmpty;
}

typedef TestTargetExecutor = Future<int> Function(TestTarget target);
typedef TestTargetCallback = void Function(TestTarget target);
typedef TestResultCallback = void Function(TestTargetResult result);

Future<TestRunSummary> runTestTargets({
  required List<TestTarget> targets,
  required int jobs,
  required TestTargetExecutor execute,
  TestTargetCallback? onStart,
  TestResultCallback? onComplete,
}) async {
  if (jobs < 1) {
    throw ArgumentError.value(jobs, 'jobs', 'must be a positive integer');
  }

  final Stopwatch total = Stopwatch()..start();
  final List<TestTargetResult?> results = List<TestTargetResult?>.filled(
    targets.length,
    null,
  );
  Uri directoryKey(String path) {
    var absolute = Directory(path).absolute.path;
    if (Platform.isWindows) absolute = absolute.replaceAll(r'\', '/');
    // Keep the Windows UNC prefix when collapsing redundant separators.
    final unc = Platform.isWindows && absolute.startsWith('//');
    final normalized = absolute.replaceAll(RegExp('/+'), '/');
    return Uri.directory(unc ? '/$normalized' : normalized).normalizePath();
  }

  final directories = <Uri?>[
    for (final target in targets)
      target.executable == 'flutter' ? directoryKey(target.path) : null,
  ];
  final activeDirectories = <Uri>{};
  final pending = <int>{for (var i = 0; i < targets.length; i++) i};

  Future<void> worker() async {
    while (pending.isNotEmpty) {
      final index = pending.firstWhere(
        (i) => !activeDirectories.contains(directories[i]),
        orElse: () => -1,
      );
      // When all pending targets are blocked, their active workers will drain them.
      if (index < 0) return;
      pending.remove(index);
      final directory = directories[index];
      final TestTarget target = targets[index];
      onStart?.call(target);
      final Stopwatch elapsed = Stopwatch()..start();
      int targetExitCode;
      Object? error;
      if (directory != null) activeDirectories.add(directory);
      try {
        targetExitCode = await execute(target);
      } on Object catch (caught) {
        targetExitCode = 1;
        error = caught;
      } finally {
        if (directory != null) activeDirectories.remove(directory);
      }
      elapsed.stop();
      final TestTargetResult result = TestTargetResult(
        target: target,
        exitCode: targetExitCode,
        elapsed: elapsed.elapsed,
        error: error,
      );
      results[index] = result;
      onComplete?.call(result);
    }
  }

  await Future.wait(<Future<void>>[
    for (int index = 0; index < math.min(jobs, targets.length); index++)
      worker(),
  ]);
  total.stop();
  return TestRunSummary(
    results: <TestTargetResult>[
      for (final TestTargetResult? result in results) result!,
    ],
    elapsed: total.elapsed,
  );
}

String formatTestDuration(Duration duration) {
  if (duration.inSeconds < 1) return '${duration.inMilliseconds}ms';
  final int minutes = duration.inMinutes;
  final int seconds = duration.inSeconds.remainder(60);
  return minutes == 0 ? '${seconds}s' : '${minutes}m ${seconds}s';
}
