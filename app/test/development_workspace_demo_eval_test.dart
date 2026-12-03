import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workspace_demo_contract/workspace_demo_contract.dart';

import '../tool/development_runtime_smoke/workspace_demo/workspace_demo_eval_bridge.dart';
import 'support/workspace_demo_eval_fixture.dart';

void main() {
  test('propagates backend failure while bridge is active', () async {
    final WorkspaceDemoEvalBridge bridge = WorkspaceDemoEvalBridge(
      service: _FailingWorkspaceDemoService(),
      developmentRoot: ResourceRef(uri: Uri.parse('file:///demo/')),
    );
    await expectLater(_callText(bridge), throwsA(isA<WorkspaceDemoFailure>()));
  });
}

Future<Object?> _callText(WorkspaceDemoEvalBridge bridge) async {
  final Compiler compiler = Compiler()
    ..addPlugin(bridge)
    ..entrypoints.add('package:probe/main.dart');
  final Program program = compiler.compile(<String, Map<String, String>>{
    'probe': <String, String>{
      'main.dart': '''
import 'package:workspace_demo_frontend/src/adele_eval_bridge.dart';
Future<WorkspaceDemoTextData> callText() => loadWorkspaceDemoText('file:///demo/notes.txt');
''',
    },
    'workspace_demo_frontend': <String, String>{
      'src/adele_eval_bridge.dart': workspaceDemoBridgeSource,
    },
  });
  final Runtime runtime = Runtime.ofProgram(program)..addPlugin(bridge);
  final Object? result = runtime.executeLib(
    'package:probe/main.dart',
    'callText',
  );
  return await (result! as Future<Object?>);
}

final class _FailingWorkspaceDemoService extends FakeWorkspaceDemoService {
  @override
  Future<TextFileContents> readTextFile(ResourceRef file) {
    throw const WorkspaceDemoFailure(
      code: 'unreadable',
      message: 'Backend read failed.',
      details: {},
    );
  }
}
