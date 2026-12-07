import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:adele_plugin_backend_support/backend_local_state.dart';
import 'package:crypto/crypto.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:test/test.dart';

import 'fixtures/siwc_host_process.dart' show TestLocalState;

const _id = 'urn:uuid:a9248f97-fb1b-4452-a63e-1dc2519e70ac';

void main() {
  late Directory root;
  late Directory state;
  late Directory identity;
  setUp(() {
    root = Directory(
      Directory.systemTemp
          .createTempSync('adele-siwc-')
          .resolveSymbolicLinksSync(),
    );
    state = Directory('${root.path}/host-state');
    identity = Directory('${state.path}/plugins/openai/siwc');
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('read-only host lookup never establishes or repairs identity', () async {
    final service = TestLocalState(state.path);
    expect(await readSiwcHostId(service), isNull);
    expect(state.existsSync(), isFalse);
    identity.createSync(recursive: true);
    final pending = File('${identity.path}/host-id.pending')
      ..writeAsStringSync('pending');
    await expectLater(
      readSiwcHostId(service),
      throwsA(SiwcFailure.hostIdentity),
    );
    expect(pending.readAsStringSync(), 'pending');
    pending.deleteSync();
    final issued = await resolveSiwcHostId(service);
    expect(await readSiwcHostId(service) == issued, isTrue);
  });

  test(
    'concurrent processes share the host-supplied ID, separate from the CLI',
    () async {
      final children = <Process>[];
      final outputs = <StreamIterator<String>>[];
      final script = File('test/fixtures/siwc_host_process.dart').absolute.path;
      addTearDown(() {
        for (final child in children) {
          child.kill();
        }
      });
      for (final index in [0, 1]) {
        final dir = Directory('${root.path}/work$index')..createSync();
        final child = await Process.start(
          Platform.resolvedExecutable,
          [script, state.path],
          workingDirectory: dir.path,
          environment: {
            'XDG_STATE_HOME': root.path,
            'HOME': root.path,
            'LOCALAPPDATA': root.path,
          },
        );
        children.add(child);
        outputs.add(
          StreamIterator(
            child.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter()),
          ),
        );
      }
      for (final lines in outputs) {
        expect(await lines.moveNext(), isTrue);
        expect(lines.current == 'ready', isTrue);
      }
      for (final child in children) {
        child.stdin.writeln('start');
      }
      final digests = <String>{};
      final devDigests = <String>{};
      for (final lines in outputs) {
        expect(await lines.moveNext(), isTrue);
        digests.add(lines.current);
        expect(await lines.moveNext(), isTrue);
        devDigests.add(lines.current);
        expect(await lines.moveNext(), isFalse);
      }
      expect(await Future.wait(children.map((p) => p.exitCode)), [0, 0]);
      final id = File('${identity.path}/host-id').readAsStringSync();
      expect(validSiwcHostId(id), isTrue);
      expect(digests, {sha256.convert(ascii.encode(id)).toString()});
      expect(devDigests.length, 1);
      expect(devDigests.intersection(digests), isEmpty);
      final files = state.listSync(recursive: true).whereType<File>();
      expect(
        files.map((f) => f.uri.pathSegments.last),
        unorderedEquals(['host-id', 'host-id.lock']),
      );
      expect(File('${identity.path}/host-id.lock').lengthSync(), 0);
      expect(await resolveSiwcHostId(TestLocalState(state.path)) == id, isTrue);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'first calls from independent isolates in one process converge',
    () async {
      final gate = ReceivePort();
      addTearDown(gate.close);
      final results = Future.wait(
        List.generate(8, (_) => _contend(state.path, gate.sendPort)),
      );
      for (final start in await gate.cast<SendPort>().take(8).toList()) {
        start.send(null);
      }
      final ids = (await results).toSet();
      expect(ids.length, 1);
      expect(validSiwcHostId(ids.single), isTrue);
      expect(
        ids.single == File('${identity.path}/host-id').readAsStringSync(),
        isTrue,
      );
    },
  );

  test(
    'host lookup precedes establishment; retirement never falls back',
    () async {
      final service = _PendingRoot();
      var live = true;
      final pending = resolveSiwcHostId(
        service,
        checkLive: () {
          if (!live) throw SiwcFailure.generationRetired;
        },
      );
      expect(state.existsSync(), isFalse);
      live = false;
      service.reply.complete(state.path);
      await expectLater(pending, throwsA(SiwcFailure.generationRetired));
      expect(state.existsSync(), isFalse);
      final failed = _PendingRoot();
      final lookup = resolveSiwcHostId(failed);
      failed.reply.completeError(StateError('private diagnostic'));
      await expectLater(lookup, throwsA(SiwcFailure.hostIdentity));
      expect(state.existsSync(), isFalse);
    },
  );

  test(
    'existing valid ID reused; invalid and oversized files never replaced',
    () async {
      identity.createSync(recursive: true);
      final file = File('${identity.path}/host-id')..writeAsStringSync(_id);
      final service = TestLocalState(state.path);
      expect(await resolveSiwcHostId(service) == _id, isTrue);
      for (final name in ['host-id.pending', 'host-id.lock']) {
        final extra = File('${identity.path}/$name')..writeAsStringSync('bad');
        await expectLater(
          resolveSiwcHostId(service),
          throwsA(SiwcFailure.hostIdentity),
        );
        expect(file.readAsStringSync() == _id, isTrue);
        expect(extra.readAsStringSync(), 'bad');
        extra.deleteSync();
      }
      for (final bytes in <List<int>>[
        [],
        ascii.encode('corrupt'),
        ascii.encode('$_id\n'),
        List.filled(100, 255),
      ]) {
        file.writeAsBytesSync(bytes);
        await expectLater(
          resolveSiwcHostId(service),
          throwsA(SiwcFailure.hostIdentity),
        );
        expect(file.readAsBytesSync(), bytes);
      }
      file.deleteSync();
      Directory(file.path).createSync();
      await expectLater(
        resolveSiwcHostId(service),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(Directory(file.path).existsSync(), isTrue);
    },
  );

  test('unreadable existing identity is not reset', () async {
    identity.createSync(recursive: true);
    final file = File('${identity.path}/host-id')..writeAsStringSync(_id);
    expect((await Process.run('chmod', ['000', file.path])).exitCode, 0);
    try {
      try {
        file.openSync().closeSync();
        markTestSkipped('This user can read files regardless of mode bits.');
        return;
      } on FileSystemException {
        // This user is actually denied read access.
      }
      await expectLater(
        resolveSiwcHostId(TestLocalState(state.path)),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(File('${identity.path}/host-id.lock').existsSync(), isFalse);
    } finally {
      expect((await Process.run('chmod', ['600', file.path])).exitCode, 0);
      expect(file.readAsStringSync() == _id, isTrue);
    }
  }, skip: Platform.isWindows);

  test('special files fail without opening or blocking', () async {
    identity.createSync(recursive: true);
    for (final name in ['host-id', 'host-id.lock']) {
      final file = File('${identity.path}/$name');
      expect((await Process.run('mkfifo', [file.path])).exitCode, 0);
      await expectLater(
        resolveSiwcHostId(
          TestLocalState(state.path),
        ).timeout(const Duration(seconds: 5)),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(FileSystemEntity.typeSync(file.path), FileSystemEntityType.pipe);
      file.deleteSync();
    }
  }, skip: Platform.isWindows);

  test(
    'incomplete establishment stays intact and cannot block message handling',
    () async {
      identity.createSync(recursive: true);
      File('${identity.path}/host-id.lock').createSync();
      final pending = File('${identity.path}/host-id.pending')
        ..writeAsStringSync('partial');
      var ticks = 0;
      final timer = Timer.periodic(
        const Duration(milliseconds: 50),
        (_) => ticks++,
      );
      addTearDown(timer.cancel);
      await expectLater(
        resolveSiwcHostId(
          TestLocalState(state.path),
        ).timeout(const Duration(seconds: 8)),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(ticks, greaterThan(1));
      expect(File('${identity.path}/host-id').existsSync(), isFalse);
      expect(pending.readAsStringSync(), 'partial');
    },
  );

  test(
    'relative, traversal, and checkout-local paths never create state',
    () async {
      for (final path in [
        '',
        '.',
        'state',
        '${root.path}/misdirected/../state',
      ]) {
        await expectLater(
          resolveSiwcHostId(TestLocalState(path)),
          throwsA(SiwcFailure.hostIdentity),
        );
      }
      expect(root.listSync(), isEmpty);
      File('${root.path}/.git').createSync();
      await expectLater(
        resolveSiwcHostId(TestLocalState(state.path)),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(state.existsSync(), isFalse);
    },
  );

  test('symlinked paths, IDs and claims are never followed', () async {
    final outside = Directory('${root.path}/outside')..createSync();
    for (final path in [state, Directory('${state.path}/plugins'), identity]) {
      path.parent.createSync(recursive: true);
      final link = Link(path.path)..createSync(outside.path);
      await expectLater(
        resolveSiwcHostId(TestLocalState(state.path)),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(outside.listSync(), isEmpty);
      link.deleteSync();
    }
    identity.createSync(recursive: true);
    for (final name in ['host-id', 'host-id.lock', 'host-id.pending']) {
      final target = File('${outside.path}/target');
      final link = Link('${identity.path}/$name')..createSync(target.path);
      await expectLater(
        resolveSiwcHostId(TestLocalState(state.path)),
        throwsA(SiwcFailure.hostIdentity),
      );
      expect(target.existsSync(), isFalse);
      link.deleteSync();
    }
  }, skip: Platform.isWindows);
}

Future<String> _contend(String root, SendPort gate) => Isolate.run(() async {
  final start = ReceivePort();
  try {
    gate.send(start.sendPort);
    await start.first.timeout(const Duration(seconds: 10));
    return await resolveSiwcHostId(TestLocalState(root));
  } finally {
    start.close();
  }
});

final class _PendingRoot implements BackendLocalStateService {
  final reply = Completer<String>();
  @override
  Future<String> getLocalStateRoot() => reply.future;
}
