@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:test/test.dart';

import '../../test/fixtures/byte_stream_glob.dart';
import '../../test/support/byte_stream.dart';
import '../../test/support/prepared_git_search.dart';

typedef _Report = Map<String, Object?>;

void main() {
  test('only a complete simple pattern can add a private type', () {
    final plain = GlobWalk('*/*.dart', optimize: false).arguments;
    expect(plain, [
      '--no-config',
      '--hidden',
      '--no-ignore-parent',
      '--no-ignore-global',
      '--no-ignore-exclude',
      '--no-require-git',
      '--sort',
      'path',
      '--iglob',
      '!.git',
      '--files',
      '--null',
    ]);
    for (final name in ['pubspec.yaml', '*.dart']) {
      expect(GlobWalk('*/$name').arguments, [
        ...plain,
        '--type-clear',
        'adele',
        '--type-add',
        'adele:$name',
        '--type',
        'adele',
      ]);
    }
    for (final pattern in [
      r'\*/*.dart',
      '{a,b}/*.dart',
      '[ab]/*.dart',
      '*/x:y.dart',
      '*//*.dart',
      '**/*.dart',
      '*/**.dart',
      '*/a?.dart',
      '*/x.dart\n',
    ]) {
      expect(GlobWalk(pattern).arguments, plain);
    }
    for (final invalid in ['', '../x', '/x', '[', '*/[', 'x' * 513]) {
      expect(() => GlobWalk(invalid), throwsFormatException);
    }
  });

  test('first N exact hits are sorted; only the next exact hit caps', () {
    for (final extra in [false, true]) {
      final walk = GlobWalk('*/*.dart', limit: 2);
      for (final path in [
        'z/z.dart',
        'a/a.dart',
        'b/b.DART',
        'b/c/d.dart',
        if (extra) 'a/0.dart',
      ]) {
        walk.add(utf8.encode('$path\x00'));
      }
      final result = walk.finish(0);
      expect(result.paths, ['a/a.dart', 'z/z.dart']);
      expect(result.truncated, extra);
    }
  });

  test('NUL framing preserves BOMs and strictly bounds unfinished UTF-8', () {
    final walk = GlobWalk('**', limit: 2);
    const name = '\ufeffdir/\u00e9\n';
    for (final byte in utf8.encode('$name\x00')) {
      walk.add([byte]);
    }
    final full = '\u00e9' * 2048;
    walk.add([...utf8.encode(full), 0]);
    expect(walk.peak, 4096);
    expect(walk.finish(0).paths, [full, name]);
    for (final bytes in [
      [0xff, 0],
      [0],
      utf8.encode('${full}a'),
      for (final path in ['/root', './a', 'a/../b', 'a//b', '.GiT/a'])
        utf8.encode('$path\x00'),
    ]) {
      expect(() => GlobWalk('*').add(bytes), throwsFormatException);
    }
    final partial = GlobWalk('*')..add([97]);
    expect(() => partial.finish(0), throwsFormatException);
  });

  test('exit 1 requires no candidates, not merely no exact hits', () {
    expect(GlobWalk('x').finish(1).paths, isEmpty);
    final miss = GlobWalk('x')..add([97, 0]);
    expect(() => miss.finish(1), throwsFormatException);
    expect(() => GlobWalk('x').finish(2), throwsFormatException);
  });

  final skip = stockSearchSkipReason;
  if (skip != null) {
    test('AOT glob over ripgrep', () {}, skip: skip);
    return;
  }
  late Directory build;
  late String large;
  late String small;
  setUpAll(() async {
    final executable =
        directSystemRipgrep ?? fail('Missing required direct system ripgrep.');
    build = await prepareByteStreams();
    final root = await Directory.systemTemp.createTemp('byte-glob-');
    addTearDown(
      () => root.delete(recursive: true).timeout(const Duration(seconds: 30)),
    );
    final lateRoot = Directory('${root.path}/late')..createSync();
    large = byteStreamOptions(executable, lateRoot);
    final prefix = Directory('${lateRoot.path}/${'a' * 220}')..createSync();
    for (var i = 0; i <= 10000; i++) {
      File('${prefix.path}/${i.toString().padLeft(5, '0')}').createSync();
    }
    for (var i = 0; i <= 100; i++) {
      File(
        '${lateRoot.path}/b/deep/${i.toString().padLeft(3, '0')}.dart',
      ).createSync(recursive: true);
    }
    File('${lateRoot.path}/z/last.dart').createSync(recursive: true);

    final other = Directory('${root.path}/small')..createSync();
    small = byteStreamOptions(executable, other);
    File(
      '${other.path}/.gitignore',
    ).writeAsStringSync('a/pubspec.yaml\nignored/pubspec.yaml\n');
    File('${other.path}/.ignore').writeAsStringSync('!a/pubspec.yaml\n');
    for (final path in [
      'pubspec.yaml',
      'a/deep/pubspec.yaml',
      'a/pubspec.yaml',
      'ignored/pubspec.yaml',
      'a/Pubspec.yaml',
      '.GiT/pubspec.yaml',
      'root.dart',
      'a/deep/.dart',
    ]) {
      File('${other.path}/$path').createSync(recursive: true);
    }
  });

  for (final name in [
    'control',
    'optimized',
    if (Platform.environment['ADELE_BYTE_DELAY'] == '1') 'delayed',
  ]) {
    test('one late exact hit through both AOT backends: $name', () async {
      final report = await runByteConsumer(build, large, consumerCase: name);
      final typed = name == 'optimized';
      final summary = _checkRun(
        report,
        typed: typed,
        records: typed ? 102 : 10103,
        exact: 1,
      );
      expect(summary['stdout'], typed ? 1628 : 2271855);
      expect(summary['peakPath'], typed ? 15 : 226);
      expect(summary['rejectedDeep'], 101);
      expect(summary['lateUs'], isA<int>());
      expect(summary['waits'], name == 'delayed' ? summary['items'] : 0);
      if (!typed) _checkPause(report);
      final provider = report['settled'] as _Report;
      print(
        '$name: provider=${provider['items']} relay=${report['items']} '
        'peakBacking=${provider['peak']} consumer=$summary outerEofUs=${report['eofUs']}',
      );
    });
  }

  for (final (name, typed, records, exact) in [
    ('literal', true, 3, 1),
    ('ignored', true, 4, 2),
    ('brace', false, 8, 2),
    ('empty', true, 0, 0),
    ('wrong-depth', true, 2, 0),
  ]) {
    test('real ripgrep candidates and exact paths: $name', () async {
      final report = await runByteConsumer(build, small, consumerCase: name);
      _checkRun(report, typed: typed, records: records, exact: exact);
    });
  }
}

_Report _checkRun(
  _Report report, {
  required bool typed,
  required int records,
  required int exact,
}) {
  final summary = report['summary'] as _Report;
  final settled = report['settled'] as _Report;
  final items = summary['items'] as int;
  final largest = summary['largest'] as int;
  expect(summary['typed'], typed);
  expect(summary['records'], records);
  expect(summary['exact'], exact);
  expect(summary['coverage'], 'complete');
  expect(largest, inInclusiveRange(records == 0 ? 0 : 1, 32 * 1024));
  expect(report['largestEncoded'], (largest + 2) ~/ 3 * 4);
  expect(settled['peak'], inInclusiveRange(largest, 1024 * 1024));
  for (final hop in [settled, report]) {
    expect(hop['items'], items);
    expect(hop['encoded'], summary['encoded']);
    expect(hop['terminals'], 1);
  }
  expect(settled['launches'], 1);
  expect(settled['exitCode'], records == 0 ? anyOf(0, 1) : equals(0));
  expect(settled['stdout'], summary['stdout']);
  expect(settled['stderr'], 0);
  expect(settled['stdoutEof'], isTrue);
  expect(settled['stderrEof'], isTrue);
  expect(settled['cleaned'], isTrue);
  expect(settled['pauses'], items);
  for (final key in [
    'termAttempts',
    'killAttempts',
    'deadlines',
    'remaining',
    'pending',
    'subscriptions',
  ]) {
    expect(settled[key], 0, reason: key);
  }
  expect(report['stops'], 0);
  expect(report['reverseEof'], isTrue);
  expect(report['eofUs'], isA<int>());
  expect(report['connected'], isTrue);
  expect(report['lateEntries'], 0);
  expect(report['late'], {
    'code': 'host_invocation_unavailable',
    'stops': 0,
    'moves': items + 2,
  });
  expect(report['after'], settled);
  return summary;
}

void _checkPause(_Report report) {
  final paused = report['paused'] as _Report;
  expect(report['reversePause'], paused);
  expect(report['checkpoint'], {
    'items': 1,
    'stdout': 1,
    'encoded': 4,
    'largest': 1,
    'records': 0,
    'peakPath': 1,
  });
  expect(report['pausedItems'], 1);
  expect(report['pausedEncoded'], 4);
  expect(report['pausedStops'], 0);
  expect(paused['items'], 1);
  expect(paused['encoded'], 4);
  expect(paused['pauses'], 1);
  expect(paused['exitCode'], isNull);
  expect(paused['paused'], isTrue);
  expect(paused['stdoutPaused'], isTrue);
  expect(paused['stderrPaused'], isTrue);
  expect(paused['stderr'], 0);
  final remaining = paused['remaining'] as int;
  expect(paused['stdout'], 1 + remaining);
  expect(
    paused['pending'],
    remaining == 0 ? equals(0) : greaterThan(remaining),
  );
  expect(
    paused['peak'],
    inInclusiveRange(paused['pending'] as int, 1024 * 1024),
  );
}
