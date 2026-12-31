@TestOn('linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:git_backend/src/foreground_process.dart' show searchExclusions;
import 'package:test/test.dart';

import 'support/credit_channel.dart';

const _workspace = EnvironmentFileOrigin.workspace;
const _home = EnvironmentFileOrigin.home;
const _absolute = EnvironmentFileOrigin.filesystemRoot;
const _bound = Duration(seconds: 5);
final _id = EnvironmentId('live');

EnvironmentDirectoryNamesRequest _request(
  String path, {
  EnvironmentFileOrigin origin = _workspace,
  String? excluded,
}) => EnvironmentDirectoryNamesRequest(
  origin: origin,
  path: path,
  excludedComponent: excluded,
);

Matcher _fails(String code) => throwsA(
  isA<EnvironmentFailure>()
      .having((e) => e.code, 'code', code)
      .having((e) => e.details, 'details', isEmpty)
      .having(
        (e) => e.message,
        'sanitized',
        isNot(matches(r'private|OS Error|FileSystemException|/')),
      ),
);

void main() {
  late Directory root;
  late WorktreeEnvironment live;
  late GitWorktreeEnvironmentProvider provider;

  void bind(WorktreeEnvironment environment) {
    provider.liveObjects.unbind(_id);
    provider.liveObjects.bind(_id, environment);
  }

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('adele-names-');
    addTearDown(() => temp.delete(recursive: true));
    root = await Directory(
      '${await temp.resolveSymbolicLinks()}/VeIL/work',
    ).create(recursive: true);
    provider = GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    final variables = {'HOME': root.path};
    live = WorktreeEnvironment(root, fileEnvironment: variables);
    variables.clear();
    provider.liveObjects.bind(_id, live);
  });

  Stream<EnvironmentDirectoryNamesBatch> list({
    String path = '',
    EnvironmentFileOrigin origin = _workspace,
    String? excluded,
  }) => provider.streamDirectoryNames(
    _id,
    _request(path, origin: origin, excluded: excluded),
  );

  File file(String name) => File('${root.path}/$name');

  Future<T> withEntries<T>(
    Stream<FileSystemEntity> entries,
    Future<T> Function() run,
  ) => IOOverrides.runZoned(
    run,
    createDirectory: (path) {
      expect(path, root.path);
      return _Directory(entries);
    },
    fseGetType: _nativeType,
  );

  test(
    'literal, immediate names at explicit origins, without classifying children',
    () async {
      final parent = await Directory(
        '${root.path}/~/sub',
      ).create(recursive: true);
      const names = [
        '.GiT',
        'a',
        'A',
        '\ufeffleading',
        ' \n ',
        r'a\b[*]',
        '\u00e9',
        'e\u0301',
      ];
      for (final name in names) {
        await File('${parent.path}/$name').create();
      }
      await File('${parent.path}/child/nested').create(recursive: true);
      await Link('${parent.path}/alias').create('child');
      await Link('${parent.path}/dangling\ufffd').create('missing');
      expect(
        (await Process.run('mkfifo', ['${parent.path}/pipe'])).exitCode,
        0,
      );
      final socket = await ServerSocket.bind(
        InternetAddress(
          '${parent.path}/socket',
          type: InternetAddressType.unix,
        ),
        0,
      );
      addTearDown(socket.close);
      for (final origin in EnvironmentFileOrigin.values) {
        final path = origin == _absolute ? parent.path.substring(1) : '~/sub';
        final checked = <String>[];
        final batches = await IOOverrides.runZoned(
          () => list(path: path, origin: origin, excluded: '.git').toList(),
          fseGetType: (path, follow) {
            if (path.startsWith('${parent.path}/')) {
              expect(follow, isFalse);
              checked.add(path);
            }
            return _nativeType(path, follow);
          },
        );
        expect(checked, ['${parent.path}/dangling\ufffd']);
        expect(batches, hasLength(2));
        expect(
          batches.every((b) => b.origin == origin && b.path == path),
          isTrue,
        );
        expect(
          batches.first.names,
          unorderedEquals([
            ...names,
            'child',
            'alias',
            'dangling\ufffd',
            'pipe',
            'socket',
          ]),
        );
        expect(batches.last.offset, batches.first.names.length);
        expect(batches.last.names, isEmpty);
      }
    },
  );

  test(
    'excluded directory components precede lookup, including hidden HOME only',
    () async {
      for (final origin in [_workspace, _home]) {
        final empty = await list(origin: origin).single;
        expect(empty.names, isEmpty);
        expect(empty.offset, 0);
      }
      await Directory('${root.path}/.Git').create();
      await list(path: '.Git').single;
      await list(excluded: 'veil').drain<void>();
      await IOOverrides.runZoned(() async {
        for (final s in [
          list(origin: _home, excluded: 'veil'),
          list(
            path: root.path.substring(1),
            origin: _absolute,
            excluded: 'Veil',
          ),
          list(path: 'missing/.GiT/child', excluded: '.git'),
        ]) {
          await expectLater(s.toList(), _fails('path_component_excluded'));
        }
      }, fseGetType: (_, _) => fail('Lookup before exclusion'));
    },
  );

  test(
    'rejects aliases and linked ancestors, missing, non-directory and unavailable HOME',
    () async {
      await Link(file('private').path).create(root.path);
      await file('plain').create();
      for (final origin in EnvironmentFileOrigin.values) {
        final prefix = origin == _absolute ? '${root.path.substring(1)}/' : '';
        for (final (path, code) in [
          ('private', 'path_alias_unsupported'),
          ('private/plain', 'path_alias_unsupported'),
          ('absent', 'not_found'),
          ('plain', 'not_directory'),
        ]) {
          await expectLater(
            list(origin: origin, path: '$prefix$path').toList(),
            _fails(code),
          );
        }
      }
      for (final variables in [
        <String, String>{},
        {'HOME': file('private').path},
      ]) {
        bind(WorktreeEnvironment(root, fileEnvironment: variables));
        await expectLater(
          list(origin: _home).toList(),
          _fails('home_unavailable'),
        );
      }
    },
  );

  test(
    'malformed name alone and colliding with literal U+FFFD fail closed',
    () async {
      await File.fromRawPath(
        Uint8List.fromList([...utf8.encode('${root.path}/private'), 0xff]),
      ).create();
      await expectLater(
        list().toList(),
        _fails('unrepresentable_directory_name'),
      );
      await file('private\ufffd').create();
      await expectLater(
        list().toList(),
        _fails('unrepresentable_directory_name'),
      );
    },
  );

  test(
    'capture at listen; same-ID replacement invalidates an admitted listing',
    () async {
      provider.liveObjects.unbind(_id);
      final stream = list();
      provider.liveObjects.bind(_id, live);
      await stream.single;
      expect(() => stream.listen(null), throwsStateError);
      final pending = list().toList();
      bind(live);
      await expectLater(pending, _fails('environment_not_live'));
    },
  );

  test(
    'after the last data, recheck direct location, kind and evidence before completion',
    () async {
      for (final change in [
        'directory_changed',
        'path_alias_unsupported',
        'not_directory',
      ]) {
        final parent = await Directory('${root.path}/$change').create();
        await File('${parent.path}/private').create();
        final reader = StreamIterator(list(path: change));
        expect(await reader.moveNext(), isTrue);
        expect(reader.current.names, ['private']);
        switch (change) {
          case 'directory_changed':
            final mode = (await parent.stat()).mode;
            final changed = (mode & 1) == 0 ? '701' : '700';
            expect(
              (await Process.run('chmod', [changed, parent.path])).exitCode,
              0,
            );
          case 'path_alias_unsupported':
            await parent.delete(recursive: true);
            await Link(parent.path).create(root.path);
          case 'not_directory':
            await parent.delete(recursive: true);
            await File(parent.path).create();
        }
        await expectLater(reader.moveNext(), _fails(change));
      }
    },
  );

  for (final error in [true, false]) {
    test(
      'checkout change fences ${error ? 'late I/O failure' : 'EOF after marker'}',
      () async {
        final metadata = await Directory(
          '${root.parent.path}/metadata',
        ).create();
        final marker = 'gitdir: ${metadata.path}\n';
        final gitfile = await file('.git').writeAsString(marker);
        bind(
          WorktreeEnvironment(
            root,
            gitCheckout: (root: root, gitDirectory: metadata, marker: marker),
          ),
        );
        if (error) {
          Stream<FileSystemEntity> failed() async* {
            await gitfile.writeAsString('gitdir: changed\n');
            throw const FileSystemException('private');
          }

          await withEntries(
            failed(),
            () => expectLater(list().toList(), _fails('git_checkout_changed')),
          );
        } else {
          final reader = StreamIterator(list());
          expect(await reader.moveNext(), isTrue);
          expect(await reader.moveNext(), isTrue);
          expect(reader.current.names, isEmpty);
          await gitfile.writeAsString('gitdir: changed\n');
          await expectLater(reader.moveNext(), _fails('git_checkout_changed'));
        }
      },
    );
  }

  for (final stop in [
    'cancel',
    'environment_provider_closed',
    'directory_names_timed_out',
  ]) {
    test('paused $stop releases listing without another credit', () async {
      var pulled = 0;
      final released = Completer<void>();
      Stream<FileSystemEntity> source() async* {
        try {
          while (pulled < 1024) {
            yield file('${pulled++}');
          }
        } finally {
          released.complete();
        }
      }

      late void Function() expire;
      late Timer deadline;
      await runZoned(
        () => withEntries(source(), () async {
          final reader = StreamIterator(list());
          expect(await reader.moveNext(), isTrue);
          expect(reader.current.names.length, 256);
          expect(deadline.isActive, isTrue);
          switch (stop) {
            case 'cancel':
              await reader.cancel().timeout(_bound);
            case 'environment_provider_closed':
              await provider.close().timeout(_bound);
            case 'directory_names_timed_out':
              expire();
          }
          await released.future.timeout(_bound);
          expect(pulled, 256);
          if (stop != 'cancel') {
            await expectLater(reader.moveNext(), _fails(stop));
          }
          expect(deadline.isActive, isFalse);
        }),
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, delay, callback) {
            final timer = parent.createTimer(zone, delay, callback);
            if (delay == const Duration(seconds: 30)) {
              deadline = timer;
              expire = zone.bindCallback(callback);
            }
            return timer;
          },
        ),
      );
    });
  }

  test(
    'pause while filling admits no further reads; rebind fences resume',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final delivered = Completer<void>();
      var pulled = 0;
      Stream<FileSystemEntity> entries() async* {
        entered.complete();
        await release.future;
        yield file('first');
        pulled++;
        yield file('second');
      }

      await withEntries(
        entries().map((entry) {
          if (!delivered.isCompleted) delivered.complete();
          return entry;
        }),
        () async {
          final errors = <Object>[];
          final done = Completer<void>();
          final subscription = list().listen(
            (_) => fail('Late publication'),
            onError: errors.add,
            onDone: done.complete,
          );
          await entered.future.timeout(_bound);
          subscription.pause();
          release.complete();
          await delivered.future.timeout(_bound);
          await Future<void>.delayed(Duration.zero);
          expect(pulled, 0);
          bind(live);
          subscription.resume();
          await done.future.timeout(_bound);
          expect(
            (errors.single as EnvironmentFailure).code,
            'environment_not_live',
          );
          expect(pulled, 0);
        },
      );
    },
  );

  test('cancel a quiet pending listing and join its native cleanup', () async {
    final listening = Completer<void>();
    final cancelling = Completer<void>();
    final release = Completer<void>();
    final entries = StreamController<FileSystemEntity>(
      onListen: listening.complete,
      onCancel: () {
        cancelling.complete();
        return release.future;
      },
    );
    await withEntries(entries.stream, () async {
      final subscription = list().listen((_) => fail('Late publication'));
      await listening.future.timeout(_bound);
      var settled = false;
      final cancelled = subscription.cancel().then((_) => settled = true);
      await cancelling.future.timeout(_bound);
      await Future<void>.delayed(Duration.zero);
      expect(settled, isFalse);
      release.complete();
      await cancelled.timeout(_bound);
    });
    await entries.close();
  });

  test(
    'shutdown drains pending name verification and suppresses publication',
    () async {
      final pending = await file('private\ufffd').create();
      final entered = Completer<void>();
      final release = Completer<void>();
      await IOOverrides.runZoned(
        () async {
          final result = expectLater(
            list(),
            emitsInOrder([
              emitsError(
                isA<EnvironmentFailure>().having(
                  (e) => e.code,
                  'code',
                  'environment_provider_closed',
                ),
              ),
              emitsDone,
            ]),
          );
          await entered.future.timeout(_bound);
          var settled = false;
          final closing = provider.close().then((_) => settled = true);
          await Future<void>.delayed(Duration.zero);
          expect(settled, isFalse);
          release.complete();
          await closing.timeout(_bound);
          await result;
        },
        fseGetType: (path, follow) async {
          if (path == pending.path) {
            entered.complete();
            await release.future;
          }
          return _nativeType(path, follow);
        },
      );
    },
  );

  test(
    'Git enforces exact whole-directory ceilings and never truncates',
    () async {
      for (final (count, width) in [(4096, 8), (1024, 128)]) {
        Stream<FileSystemEntity> source(int n) => Stream.fromIterable(
          Iterable.generate(n, (i) => file('$i'.padLeft(width, 'x'))),
        );
        final batches = await withEntries(source(count), () => list().toList());
        expect(batches.last.offset, count);
        expect(batches.last.names, isEmpty);
        await withEntries(
          source(count + 1),
          () => expectLater(list().toList(), _fails('directory_too_large')),
        );
      }
    },
  );

  group('test-only generated exclusion consumer', () {
    late GeneratedEnvironmentProvider host;
    late CreditChannel channel;
    var visited = 0;

    setUp(() {
      final dispatcher = EnvironmentProviderServiceDispatcher(
        EnvironmentProviderServiceAdapter(provider),
      );
      addTearDown(dispatcher.close);
      channel = CreditChannel(dispatcher);
      host = GeneratedEnvironmentProvider(
        providerId: provider.providerId,
        service: EnvironmentProviderServiceClient(channel),
      );
      visited = 0;
    });

    Future<List<String>> exclusions() =>
        searchExclusions('selected', (parent, visit) async {
          await for (final batch in host.streamDirectoryNames(
            _id,
            _request(parent),
          )) {
            for (final name in batch.names) {
              visited++;
              visit(name);
            }
          }
        });

    test(
      '2,049 real entries yield precisely 2,048 sibling exclusions',
      () async {
        file('selected').createSync();
        for (var i = 0; i < 2048; i++) {
          file('$i').createSync();
        }
        final filters = await exclusions();
        expect(visited, 2049);
        expect(
          filters,
          unorderedEquals(List.generate(2048, (i) => '--glob=!/{$i}')),
        );
        expect(channel.credits, 11); // Nine data batches, marker and EOF.
      },
    );

    test('caller budget cancels before exhausting the source', () async {
      var pulled = 0;
      final released = Completer<void>();
      Stream<FileSystemEntity> source() async* {
        try {
          yield file('selected');
          while (pulled < 4095) {
            yield file('${pulled++}');
          }
        } finally {
          released.complete();
        }
      }

      await withEntries(
        source(),
        () => expectLater(exclusions(), _fails('search_scope_overflow')),
      );
      await released.future.timeout(_bound);
      expect(visited, 2050);
      expect(channel.credits, 9);
      expect(pulled + 1, 2304);
    });

    test('a late listing error discards provisional filters', () async {
      Stream<FileSystemEntity> source() async* {
        for (var i = 0; i < 256; i++) {
          yield file('$i');
        }
        throw const FileSystemException('private native error');
      }

      await withEntries(
        source(),
        () => expectLater(exclusions(), _fails('unreadable')),
      );
      expect(visited, 256);
    });
  });
}

Future<FileSystemEntityType> _nativeType(String path, bool follow) =>
    Zone.root.run(() => FileSystemEntity.type(path, followLinks: follow));

final class _Directory implements Directory {
  _Directory(this.entries);
  final Stream<FileSystemEntity> entries;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) {
    expect(recursive, isFalse);
    expect(followLinks, isFalse);
    return entries;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected directory access');
}
