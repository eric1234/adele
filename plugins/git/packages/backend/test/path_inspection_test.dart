@TestOn('linux')
library;

import 'dart:async';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:git_backend/git_backend.dart';
import 'package:test/test.dart';

const _workspace = EnvironmentFileOrigin.workspace;
const _home = EnvironmentFileOrigin.home;
const _absolute = EnvironmentFileOrigin.filesystemRoot;
const _file = EnvironmentDirectoryEntryKind.file;
const _directory = EnvironmentDirectoryEntryKind.directory;
const _other = EnvironmentDirectoryEntryKind.other;

void main() {
  final id = EnvironmentId('live');
  late Directory root;
  late WorktreeEnvironment live;
  late GitWorktreeEnvironmentProvider provider;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('adele-inspect-');
    addTearDown(() => temp.delete(recursive: true));
    root = await Directory(
      '${await temp.resolveSymbolicLinks()}/VeIL/work',
    ).create(recursive: true);
    provider = GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    final variables = {'HOME': root.path};
    live = WorktreeEnvironment(root, fileEnvironment: variables);
    variables.clear();
    provider.liveObjects.bind(id, live);
  });

  Future<EnvironmentPathInspectionResult> inspect(
    List<String> paths, {
    EnvironmentFileOrigin origin = _workspace,
    String? excluded,
  }) => provider.inspectPaths(
    id,
    EnvironmentPathInspectionRequest(
      origin: origin,
      paths: paths,
      excludedComponent: excluded,
    ),
  );

  Matcher fails(String code, [int? index]) => throwsA(
    isA<EnvironmentFailure>()
        .having((e) => e.code, 'code', code)
        .having(
          (e) => e.details,
          'safe details',
          index == null ? isNot(contains('index')) : {'index': index},
        )
        .having(
          (e) => '${e.message} ${e.details}',
          'sanitized',
          isNot(matches(r'VeIL|private|OS Error|FileSystemException|/')),
        ),
  );

  test(
    'only direct metadata at all roots; literal tilde, binary, FIFO, device and socket',
    () async {
      const name = '~/ line\n*?[x]\\ ';
      final binary = File('${root.path}/$name');
      await binary.parent.create();
      await binary.writeAsBytes([0xff, 0, 0xfe]);
      expect((await Process.run('mkfifo', ['${root.path}/pipe'])).exitCode, 0);
      final socket = await ServerSocket.bind(
        InternetAddress('${root.path}/sock', type: InternetAddressType.unix),
        0,
      );
      addTearDown(socket.close);

      final native = Zone.current;
      await IOOverrides.runZoned(
        () async {
          final batch = await inspect(['', '~', name, 'pipe', 'sock']);
          expect(batch.entries.map((e) => e.kind), [
            _directory,
            _directory,
            _file,
            _other,
            _other,
          ]);
          expect(batch.entries[2].path, name);
          final home = await inspect(['', name], origin: _home);
          expect(home.origin, _home);
          expect(home.entries.map((e) => e.kind), [_directory, _file]);
          final absolute = await inspect([
            '',
            binary.path.substring(1),
            'dev/null',
          ], origin: _absolute);
          expect(absolute.origin, _absolute);
          expect(absolute.entries.map((e) => e.kind), [
            _directory,
            _file,
            _other,
          ]);
          expect({
            batch.entries[2].observationId,
            home.entries[1].observationId,
            absolute.entries[1].observationId,
          }, hasLength(3));
          expect(
            batch.entries[2].observationId,
            (await inspect([name])).entries.single.observationId,
          );
        },
        createDirectory: (_) => fail('Must not list children'),
        createFile: (path) => _MetadataOnly(native.run(() => File(path))),
        fseGetType: _nativeType,
      );
    },
  );

  test(
    'literal exclusion checks hidden HOME but not workspace ancestors before lookup',
    () async {
      await Directory('${root.path}/unveiled').create();
      await File('${root.path}/.GiT').writeAsString('ordinary file');
      await inspect(['', 'unveiled', '.GiT'], excluded: 'veil');
      await inspect(['', 'unveiled'], origin: _home);
      await inspect([''], origin: _home, excluded: 'vei');
      await expectLater(
        inspect(['', 'private/vEiL/data'], excluded: 'VEIL'),
        fails('path_component_excluded', 1),
      );
      await expectLater(
        inspect([root.path.substring(1)], origin: _absolute, excluded: 'veil'),
        fails('path_component_excluded', 0),
      );
      await IOOverrides.runZoned(() async {
        for (final path in ['', 'private']) {
          await expectLater(
            inspect([path], origin: _home, excluded: 'vEil'),
            fails('path_component_excluded', 0),
          );
        }
      }, fseGetType: (_, _) => fail('No lookup before exclusion'));
    },
  );

  test(
    'first failed item only; no links, missing paths, native errors or failed stats as other',
    () async {
      await Link('${root.path}/private').create(root.path);
      for (final origin in [_workspace, _home]) {
        for (final path in ['private', 'private/child']) {
          await expectLater(
            inspect(['', path], origin: origin),
            fails('path_alias_unsupported', 1),
          );
        }
        await expectLater(
          inspect(['', 'private-missing', 'private'], origin: origin),
          fails('not_found', 1),
        );
        await expectLater(
          inspect(['private${'x' * 256}'], origin: origin),
          fails('unreadable', 0),
        );
      }
      final missing = await FileStat.stat('${root.path}/missing');
      await IOOverrides.runZoned(
        () => expectLater(inspect(['']), fails('unreadable', 0)),
        fseGetType: _nativeType,
        stat: expectAsync1((_) async => missing),
      );
      await IOOverrides.runZoned(
        () => expectLater(inspect(['']), fails('unreadable', 0)),
        fseGetType: _nativeType,
        stat: expectAsync1(
          (_) async => throw FileSystemException('private', root.path),
        ),
      );
      provider.liveObjects.unbind(id);
      provider.liveObjects.bind(
        id,
        WorktreeEnvironment(root, fileEnvironment: {}),
      );
      await expectLater(
        inspect(['private'], origin: _home),
        fails('home_unavailable'),
      );
      await inspect(['']);
    },
  );

  test(
    'IDs change with same-kind metadata drift, binding revision and generation',
    () async {
      final file = await File('${root.path}/item').writeAsString('one');
      Future<String> observe() async =>
          (await inspect(['item'])).entries.single.observationId;
      final modified = DateTime.utc(2000);
      await file.setLastModified(modified);
      final initial = await file.stat();
      final before = await observe();
      // Same size and mtime. Wait for observable metadata drift, not a sleep
      // tailored to this filesystem's timestamp resolution.
      var current = initial;
      for (var i = 0; i < 100 && current.changed == initial.changed; i++) {
        await file.writeAsString('two');
        await file.setLastModified(modified);
        current = await file.stat();
      }
      expect(current.changed, isNot(initial.changed));
      expect(current.modified, initial.modified);
      expect(current.size, initial.size);
      final after = await observe();
      expect(after, isNot(before));
      expect(await observe(), after);
      provider.liveObjects.unbind(id);
      provider.liveObjects.bind(id, live);
      expect(await observe(), isNot(after));
      provider = GitWorktreeEnvironmentProvider();
      addTearDown(provider.close);
      provider.liveObjects.bind(id, live);
      expect(await observe(), isNot(after));
    },
  );

  test('a link substituted during stat invalidates the observation', () async {
    final file = await File('${root.path}/private').create();
    final original = await file.stat();
    await IOOverrides.runZoned(
      () =>
          expectLater(inspect(['private']), fails('path_alias_unsupported', 0)),
      fseGetType: _nativeType,
      stat: (_) async {
        await file.delete();
        await Link(file.path).create(root.path);
        return original;
      },
    );
  });

  for (final exists in [true, false]) {
    for (final code in [
      'environment_not_live',
      'environment_provider_closed',
      'git_checkout_changed',
    ]) {
      test('$code fences pending ${exists ? 'success' : 'absence'}', () async {
        final metadata = await Directory(
          '${root.parent.path}/metadata',
        ).create();
        final marker = 'gitdir: ${metadata.path}\n';
        final gitfile = await File('${root.path}/.git').writeAsString(marker);
        live = WorktreeEnvironment(
          root,
          gitCheckout: (root: root, gitDirectory: metadata, marker: marker),
        );
        provider.liveObjects.unbind(id);
        provider.liveObjects.bind(id, live);
        final target = File('${root.path}/private');
        if (exists) await target.create();
        await File('${root.path}/later').create();
        final reached = Completer<void>();
        final release = Completer<void>();
        var laterLookups = 0;
        await IOOverrides.runZoned(
          () async {
            final pending = expectLater(
              inspect(['private', 'later']),
              fails(code),
            );
            try {
              await reached.future.timeout(const Duration(seconds: 5));
              switch (code) {
                case 'environment_not_live':
                  provider.liveObjects.unbind(id);
                  provider.liveObjects.bind(id, live);
                case 'environment_provider_closed':
                  await provider.close();
                case 'git_checkout_changed':
                  await gitfile.writeAsString('gitdir: changed\n');
              }
            } finally {
              release.complete();
            }
            await pending;
          },
          fseGetType: (path, followLinks) async {
            final type = await _nativeType(path, followLinks);
            if (path == target.path && !reached.isCompleted) {
              reached.complete();
              await release.future;
            }
            if (path.endsWith('/later')) laterLookups++;
            return type;
          },
        );
        if (code != 'git_checkout_changed') expect(laterLookups, 0);
      });
    }
  }
}

Future<FileSystemEntityType> _nativeType(String path, bool followLinks) =>
    Zone.root.run(() => FileSystemEntity.type(path, followLinks: followLinks));

final class _MetadataOnly implements File {
  _MetadataOnly(this.file);
  final File file;

  @override
  Future<String> resolveSymbolicLinks() => file.resolveSymbolicLinks();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('Unexpected file access: ${invocation.memberName}');
}
