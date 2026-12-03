import 'dart:async';
import 'dart:io';

import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:workspace_demo_contract/workspace_demo_contract.dart';

import '../../../../../../app/test/support/workspace_demo_eval_fixture.dart';
import '../../../../../../app/tool/development_runtime_smoke/workspace_demo/workspace_demo_eval_bridge.dart';

void main() {
  testWidgets('interpreted frontend calls typed service and renders text', (
    WidgetTester tester,
  ) async {
    final WorkspaceDemoEvalBridge bridge = WorkspaceDemoEvalBridge(
      service: FakeWorkspaceDemoService(),
      developmentRoot: ResourceRef(uri: Uri.parse('file:///demo/')),
    );
    await tester.pumpWidget(MaterialApp(home: await _createWidget(bridge)));
    expect(find.text('first.txt'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);
    await tester.tap(find.text('notes.txt'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Selected: notes.txt'), findsOneWidget);
    expect(find.text('typed backend text'), findsOneWidget);
    bridge.invalidate();
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('ignores a delayed response after interpreted disposal', (
    WidgetTester tester,
  ) async {
    final _DelayedWorkspaceDemoService service = _DelayedWorkspaceDemoService();
    final WorkspaceDemoEvalBridge bridge = WorkspaceDemoEvalBridge(
      service: service,
      developmentRoot: ResourceRef(uri: Uri.parse('file:///demo/')),
    );
    await tester.pumpWidget(MaterialApp(home: await _createWidget(bridge)));
    await tester.tap(find.text('notes.txt'));
    await tester.pumpWidget(const SizedBox.shrink());
    service.completeDelayed();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('returns cancellation when invalidated before a request', (
    WidgetTester tester,
  ) async {
    final WorkspaceDemoEvalBridge bridge = WorkspaceDemoEvalBridge(
      service: FakeWorkspaceDemoService(),
      developmentRoot: ResourceRef(uri: Uri.parse('file:///demo/')),
    )..invalidate();
    await tester.pumpWidget(MaterialApp(home: await _createWidget(bridge)));
    expect(find.byType(SizedBox), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ignores completion after invalidation while pending', (
    WidgetTester tester,
  ) async {
    final _DelayedWorkspaceDemoService service = _DelayedWorkspaceDemoService();
    final WorkspaceDemoEvalBridge bridge = WorkspaceDemoEvalBridge(
      service: service,
      developmentRoot: ResourceRef(uri: Uri.parse('file:///demo/')),
    );
    await tester.pumpWidget(MaterialApp(home: await _createWidget(bridge)));
    await tester.tap(find.text('notes.txt'));
    bridge.invalidate();
    service.completeDelayed();
    await tester.pump();
    expect(find.text('late text'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ignores failure after invalidation while pending', (
    WidgetTester tester,
  ) async {
    final _DelayedWorkspaceDemoService service = _DelayedWorkspaceDemoService();
    final WorkspaceDemoEvalBridge bridge = WorkspaceDemoEvalBridge(
      service: service,
      developmentRoot: ResourceRef(uri: Uri.parse('file:///demo/')),
    );
    await tester.pumpWidget(MaterialApp(home: await _createWidget(bridge)));
    await tester.tap(find.text('notes.txt'));
    bridge.invalidate();
    service.completeError(
      const PluginConnectionClosed('Plugin stopped during reload.'),
    );
    await tester.pump();
    expect(find.text('Selected: notes.txt'), findsNothing);
    expect(find.text('Plugin stopped during reload.'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<Widget> _createWidget(WorkspaceDemoEvalBridge bridge) async {
  final Compiler compiler = Compiler()
    ..addPlugin(flutterEvalPlugin)
    ..addPlugin(bridge)
    ..entrypoints.add(
      'package:workspace_demo_frontend/workspace_demo_frontend.dart',
    );
  final Program program = compiler.compile(<String, Map<String, String>>{
    'workspace_demo_frontend': <String, String>{
      'workspace_demo_frontend.dart': File(
        'lib/workspace_demo_frontend.dart',
      ).readAsStringSync(),
      'src/adele_eval_bridge.dart': workspaceDemoBridgeSource,
    },
  });
  final Runtime runtime = Runtime(program.write().buffer.asByteData())
    ..addPlugin(flutterEvalPlugin)
    ..addPlugin(bridge);
  final Object? pending = runtime.executeLib(
    'package:workspace_demo_frontend/workspace_demo_frontend.dart',
    'buildWorkspaceDemo',
  );
  final Object? value = await (pending! as Future<Object?>);
  return (value is $Value ? value.$reified : value)! as Widget;
}

final class _DelayedWorkspaceDemoService extends FakeWorkspaceDemoService {
  final Completer<TextFileContents> _delayed = Completer<TextFileContents>();

  @override
  Future<TextFileContents> readTextFile(ResourceRef file) => _delayed.future;

  void completeDelayed() {
    _delayed.complete(
      TextFileContents(
        resource: ResourceRef(uri: Uri.parse('file:///demo/notes.txt')),
        text: 'late text',
      ),
    );
  }

  void completeError(Object error, [StackTrace? stackTrace]) {
    _delayed.completeError(error, stackTrace);
  }
}
