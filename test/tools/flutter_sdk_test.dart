import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../tools/flutter_sdk.dart';

void main() {
  test(
    'raw bundled Dart selects its own SDK despite conflicting PATH and root',
    () async {
      final temp = Directory.systemTemp.createTempSync('adele sdk ');
      addTearDown(() => temp.deleteSync(recursive: true));
      final dart = File(Platform.resolvedExecutable).resolveSymbolicLinksSync();
      final root = File(dart).parent.parent.parent.parent.parent.path;
      final selected = Link('${temp.path}/selected dart')..createSync(dart);
      for (final command in ['flutter', 'dart']) {
        Link('${temp.path}/$command').createSync('/usr/bin/false');
      }
      // Exercise the unmodified resolver in this real checkout, not the
      // synthetic desktop repository. Only print the SDK-related fields.
      final script = File('${temp.path}/probe.dart')
        ..writeAsStringSync('''
import 'dart:convert';
import 'dart:io';
import '${File('tools/flutter_sdk.dart').absolute.uri}';
Future<void> main() async {
  final sdk = await resolveFlutterSdk(Directory.current, requireAot: true);
  print(jsonEncode([Platform.environment['FLUTTER_ROOT'], sdk.dart, sdk.flutter,
    sdk.runtime, sdk.environment['FLUTTER_ROOT'], sdk.environment['PATH'],
    sdk.environment.containsKey(editorTestLoader)]));
}
''');
      for (final inherited in [null, '${temp.path}/stale']) {
        final environment = Map.of(Platform.environment)
          ..remove('FLUTTER_ROOT');
        final path = '${temp.path}:${environment['PATH']}';
        final result = await Process.run(
          selected.path,
          [script.path],
          environment: {
            ...environment,
            'PATH': path,
            'FLUTTER_ROOT': ?inherited,
            editorTestLoader: temp.path,
          },
          includeParentEnvironment: false,
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(jsonDecode(result.stdout as String), [
          inherited,
          dart,
          '$root/bin/flutter',
          '${File(dart).parent.path}/dartaotruntime',
          root,
          '$root/bin:$path',
          false,
        ]);
      }
    },
  );
}
