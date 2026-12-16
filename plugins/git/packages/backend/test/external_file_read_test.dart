import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:crypto/crypto.dart';
import 'package:git_backend/git_backend.dart';
import 'package:test/test.dart';

void main() {
  final id = EnvironmentId('live');
  late Directory workspace;
  late Directory home;
  late GitWorktreeEnvironmentProvider provider;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('adele-external-');
    addTearDown(() => temp.delete(recursive: true));
    final root = await temp.resolveSymbolicLinks();
    workspace = await Directory('$root/workspace').create();
    home = await Directory('$root/private home').create();
    provider = GitWorktreeEnvironmentProvider();
    addTearDown(provider.close);
    provider.liveObjects.bind(
      id,
      WorktreeEnvironment(workspace, fileEnvironment: {'HOME': home.path}),
    );
  });

  Future<EnvironmentExternalTextFile> read(
    String path, [
    EnvironmentId? target,
  ]) => provider.readExternalFile(
    target ?? id,
    EnvironmentExternalFileReadRequest(
      address: EnvironmentFileAddress.parse(path),
    ),
  );

  Matcher fails(String code) => throwsA(
    isA<EnvironmentFailure>()
        .having((e) => e.code, 'code', code)
        .having(
          (e) => '${e.message} ${e.details}',
          'sanitized failure',
          allOf(
            isNot(contains(home.path)),
            isNot(contains('private contents')),
            isNot(contains('OS Error')),
          ),
        ),
  );

  test(
    'root and home preserve bytes and identity without broadening workspace reads',
    () async {
      const name = ' source \u00e9 %2f *?[x] ';
      const text = '\ufeffprivate contents\x00\u{1d11e}\r\n';
      final bytes = utf8.encode(text);
      final outside = await File('${home.path}/$name').writeAsBytes(bytes);
      final local = File('${workspace.path}/~/$name');
      await local.parent.create();
      await local.writeAsString('workspace only');
      for (final path in ['~/$name', outside.path]) {
        final file = await read(path);
        expect(file.address.render(), path);
        expect(file.text, text);
        expect(file.sizeBytes, bytes.length);
        expect(
          file.revision,
          sha256.convert(bytes).toString().substring(0, 16),
        );
      }
      final absoluteLocal = await read(local.path);
      expect(
        absoluteLocal.address.origin,
        EnvironmentFileOrigin.filesystemRoot,
      );
      expect(absoluteLocal.text, 'workspace only');
      for (final path in ['~/$name', './~/$name']) {
        final file = await provider.readFile(id, path);
        expect(file.relativePath, '~/$name');
        expect(file.text, 'workspace only');
      }
      for (final path in [outside.path, '../private home/$name']) {
        await expectLater(
          provider.readFile(id, path),
          throwsA(
            isA<EnvironmentFailure>().having(
              (e) => e.code,
              'code',
              'invalid_path',
            ),
          ),
        );
      }
      await Link('${workspace.path}/escape').create(outside.path);
      await expectLater(
        provider.readFile(id, 'escape'),
        fails('path_alias_unsupported'),
      );
    },
  );

  test('missing or unusable HOME never affects absolute reads', () async {
    final file = await File('${home.path}/file').writeAsString('outside');
    final alias = await Link('${workspace.path}/alias').create(home.path);
    for (final value in [
      null,
      '',
      'relative',
      '${home.path}/missing',
      file.path,
      alias.path,
      '${home.path}/..',
    ]) {
      final other = EnvironmentId('other');
      provider.liveObjects.bind(
        other,
        WorktreeEnvironment(workspace, fileEnvironment: {'HOME': ?value}),
      );
      await expectLater(read('~/file', other), fails('home_unavailable'));
      expect((await read(file.path, other)).text, 'outside');
      provider.liveObjects.unbind(other);
    }
  });

  test(
    'rejects links at any component, including links back into the workspace',
    () async {
      final local = await File(
        '${workspace.path}/file',
      ).writeAsString('workspace');
      await Link('${home.path}/parent').create(workspace.path);
      await Link('${home.path}/leaf').create(local.path);
      await Link('${home.path}/dangling').create('${home.path}/missing');
      for (final prefix in ['~', home.path]) {
        for (final name in ['parent/file', 'leaf', 'dangling']) {
          await expectLater(
            read('$prefix/$name'),
            fails('path_alias_unsupported'),
          );
        }
      }
    },
  );

  test(
    'missing files, directories and special files fail before opening',
    () async {
      await Directory('${home.path}/dir').create();
      final socket = await ServerSocket.bind(
        InternetAddress('${home.path}/socket', type: InternetAddressType.unix),
        0,
      );
      addTearDown(socket.close);
      for (final prefix in ['~', home.path]) {
        await expectLater(read('$prefix/missing'), fails('not_found'));
        await expectLater(read('$prefix/dir'), fails('not_regular_file'));
        await expectLater(read('$prefix/socket'), fails('not_regular_file'));
      }
    },
  );

  test(
    'strict UTF-8 and the inclusive 1 MiB limit apply to original bytes',
    () async {
      final file = File('${home.path}/target');
      await file.writeAsBytes([...utf8.encode('private contents'), 0xff]);
      await expectLater(read('~/target'), fails('invalid_utf8'));
      await file.writeAsBytes([]);
      expect((await read(file.path)).sizeBytes, 0);
      final bytes = Uint8List(1024 * 1024);
      await file.writeAsBytes(bytes);
      final result = await read('~/target');
      expect(result.sizeBytes, bytes.length);
      expect(result.text.length, bytes.length);
      expect(
        result.revision,
        sha256.convert(bytes).toString().substring(0, 16),
      );
      await file.writeAsBytes([0], mode: FileMode.append);
      await expectLater(read('~/target'), fails('file_too_large'));
      await expectLater(read(file.path), fails('file_too_large'));
    },
  );

  test(
    'requires the same live binding through settlement and honors close',
    () async {
      final file = await File('${home.path}/file').writeAsString('outside');
      await expectLater(
        read(file.path, EnvironmentId('unknown')),
        fails('environment_not_live'),
      );
      final pending = read('~/file');
      final live = provider.liveObjects.unbind(id)!;
      provider.liveObjects.bind(id, live);
      await expectLater(pending, fails('environment_not_live'));
      await provider.close();
      await expectLater(read(file.path), fails('environment_provider_closed'));
    },
  );
}
