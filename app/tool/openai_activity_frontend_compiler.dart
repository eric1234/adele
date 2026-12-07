import 'dart:io';
import 'dart:typed_data';

import 'package:adele_desktop/frontend/model_native_activity_bridge.dart';
import 'package:adele_desktop/frontend/owning_backend_bridge.dart';
import 'package:contract_codegen/contract_codegen.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:flutter_eval/flutter_eval.dart';

Future<Uint8List> compileOpenAiActivityFrontend({
  required Directory repositoryRoot,
}) async {
  var directory = File(Platform.resolvedExecutable).parent;
  while (!File('${directory.path}/dart-sdk/lib/core/core.dart').existsSync()) {
    if (directory.parent.path == directory.path) {
      throw StateError('Cannot locate the pinned Dart SDK.');
    }
    directory = directory.parent;
  }
  final packages = repositoryRoot.uri.resolve('plugins/openai/packages/');
  final contract =
      await ContractGenerator(
        sdkPath: '${directory.path}/dart-sdk',
      ).generateEvalClient(
        File.fromUri(
          packages.resolve('contract/lib/chatgpt_authentication.dart'),
        ),
      );
  const libraries = [
    'openai_frontend.dart',
    'authentication_status.dart',
    'authentication_feedback.dart',
    'chatgpt_button.dart',
  ];
  final Compiler compiler = Compiler()
    ..addPlugin(flutterEvalPlugin)
    ..addPlugin(const ModelNativeActivityDeclarations())
    ..addPlugin(const OwningBackendDeclarations())
    ..entrypoints.addAll([
      'package:adele_contract/adele_contract.dart',
      'package:openai_contract/chatgpt_authentication.dart',
      for (final library in libraries) 'package:openai_frontend/$library',
    ]);
  final Program program = compiler.compile({
    'openai_contract': {
      'chatgpt_authentication.dart': contract,
      'chatgpt_account_hint.dart': await File.fromUri(
        packages.resolve('contract/lib/chatgpt_account_hint.dart'),
      ).readAsString(),
    },
    'openai_frontend': {
      for (final library in libraries)
        library: await File.fromUri(
          packages.resolve('frontend/lib/$library'),
        ).readAsString(),
    },
    'adele_contract': {'adele_contract.dart': evalContractSupportSource},
    'adele_ui': {
      for (final name in [
        'model_native_activity_bridge',
        'inspection_display',
        'owning_backend_bridge',
      ])
        '$name.dart': await File(
          '${repositoryRoot.path}/packages/ui/lib/$name.dart',
        ).readAsString(),
    },
  });
  return program.write();
}
