import 'dart:convert';
import 'dart:io';

import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../test/support/prepared_normal_product.dart';

void registerStartupWorkbenchCases(PreparedNormalProduct prepared) {
  testWidgets(
    'normal startup accepts additional unrelated frontend contributions',
    (tester) => tester.runAsync(() async {
      final fixture = await NormalProductFixture.create();
      final additionalSource = fixture.runtime.extensions.register(
        point: displaySourceFileContributions,
        id: ExtensionId('test.additional-source'),
        value: DisplaySourceFileContribution(
          display: (_) async =>
              throw StateError('Must not select this provider.'),
        ),
      );
      addTearDown(additionalSource.close);
      final root = await prepared.copyInstallations(fixture.directory);
      // Reuse compiled stock factories with distinct test-only semantic IDs.
      // Both additions activate through the ordinary prepared catalog before
      // launch can observe the required Task Browser registration.
      for (final (owner, presentation) in [
        (
          filesystemPluginId,
          {
            'role': 'toolActivity',
            'library':
                'package:filesystem_tools_frontend/filesystem_tools_frontend.dart',
            'toolId': 'test.additional-tool',
            'inspectionExtensionId': 'test.additional-tool.inspection',
            // The two roles register at independent extension points.
            'compactExtensionId': 'test.additional-tool.inspection',
            'inspectionEntrypoint': 'buildReadFileInspection',
            'compactEntrypoint': 'buildReadFileCompact',
          },
        ),
        (
          openAiPluginId,
          {
            'role': 'modelNativeActivity',
            'library': 'package:openai_frontend/openai_frontend.dart',
            'presentationKind': 'test.additional-model-kind',
            'inspectionExtensionId': 'test.additional-model.inspection',
            'compactExtensionId': 'test.additional-model.compact',
            'inspectionEntrypoint': 'buildOpenAiReasoningInspection',
            'compactEntrypoint': 'buildOpenAiReasoningCompact',
          },
        ),
      ]) {
        final manifest = File(
          '${root.path}/$owner/adele_plugin.installation.json',
        );
        final json =
            jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
        (json['components']['frontend']['presentations'] as List<dynamic>).add(
          presentation,
        );
        await manifest.writeAsString(jsonEncode(json));
      }
      try {
        await fixture.launch(
          tester,
          prepared,
          root: root,
          configureModel: false,
        );
        final extensions = fixture.runtime.extensions;
        expect(fixture.runtime.plugins.catalog!.issues, isEmpty);
        expect(
          ToolActivityInspectionResolver(
            extensions,
          ).resolve(ToolId('test.additional-tool')).id.value,
          'test.additional-tool.inspection',
        );
        expect(
          ToolActivityCompactPresentationResolver(
            extensions,
          ).resolve(ToolId('test.additional-tool')).id.value,
          'test.additional-tool.inspection',
        );
        expect(
          () => DisplaySourceFileResolver(extensions).resolve(),
          throwsA(isA<AmbiguousDisplaySourceFile>()),
        );
        expect(
          ModelNativeActivityPresentationResolver(
            extensions,
          ).resolve('test.additional-model-kind').id.value,
          'test.additional-model.inspection',
        );
        expectRequiredActivityPresentations(extensions);
        expect(find.text('Open Local Directory...'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.binding.handleRequestAppExit();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    }),
  );
}
