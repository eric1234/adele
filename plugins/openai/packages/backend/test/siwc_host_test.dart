import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_host_id.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('adele-siwc-'));
  tearDown(() => root.deleteSync(recursive: true));

  test(
    'two concurrent first invocations share only a nonsecret host identifier',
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
          [script],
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
      for (final lines in outputs) {
        expect(await lines.moveNext(), isTrue);
        digests.add(lines.current);
        expect(await lines.moveNext(), isFalse);
      }
      expect(await Future.wait(children.map((p) => p.exitCode)), [0, 0]);
      expect(digests.length, 1);
      final files = root.listSync(recursive: true).whereType<File>().toList();
      expect(
        files.map((f) => f.uri.pathSegments.last),
        unorderedEquals(['host-id', 'host-id.lock']),
      );
      final state = files.singleWhere((f) => f.path.endsWith('host-id'));
      expect(validSiwcHostId(state.readAsStringSync()), isTrue);
      expect(loadSiwcHostId(state.parent) == state.readAsStringSync(), isTrue);
    },
  );

  test('malformed, non-file, and checkout-local state are not replaced', () {
    final file = File('${root.path}/host-id')..writeAsStringSync('corrupt');
    expect(() => loadSiwcHostId(root), throwsA(SiwcFailure.hostIdentity));
    expect(file.readAsStringSync(), 'corrupt');
    file.deleteSync();
    Directory(file.path).createSync();
    expect(() => loadSiwcHostId(root), throwsA(SiwcFailure.hostIdentity));
    if (!Platform.isWindows) {
      Directory(file.path).deleteSync();
      Link(file.path).createSync('${root.path}/missing');
      expect(() => loadSiwcHostId(root), throwsA(SiwcFailure.hostIdentity));
      expect(File('${root.path}/missing').existsSync(), isFalse);
    }
    File('${root.path}/.git').createSync();
    final nested = Directory('${root.path}/dev');
    expect(() => loadSiwcHostId(nested), throwsA(SiwcFailure.hostIdentity));
    expect(nested.existsSync(), isFalse);
  });
}
