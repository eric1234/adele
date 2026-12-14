import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../support/source_coding_live_test_support.dart';

void main() {
  final bool enabled =
      Platform.environment['ADELE_OPENAI_SOURCE_CODING_LIVE_TEST'] == '1';
  late SourceCodingLiveArtifacts artifacts;

  setUpAll(() async {
    if (!enabled) return;
    artifacts = await SourceCodingLiveArtifacts.compile(
      'phase-v-a5-openai-source-live',
      enableSearch: true,
    );
  });

  test(
    'OpenAI API key searches and reads a maintained ADELE setting declaration',
    () async {
      final SourceCodingLiveHarness harness =
          await SourceCodingLiveHarness.start(
            artifacts: artifacts,
            withLiveOpenai: true,
            identity: 'openai-api-key',
            taskTitle: 'Inspect ADELE source with OpenAI API key',
          );
      addTearDown(harness.close);
      expect(
        harness.catalog.materialize().tools.map(
          (tool) => tool.modelDefinition.alias,
        ),
        containsAll(['search', 'glob', 'read_file']),
        reason: 'Verify stock search availability before paid inference.',
      );
      final checkout = File(
        '${artifacts.repository}/$sourceCodingSettingsPath',
      );
      final original = await checkout.readAsString();

      final SourceCodingLiveResult result = await harness.run(
        identity: 'openai-api-key',
        model: harness.liveOpenaiModel(),
      );

      expectSuccessfulSourceCodingRun(
        result: result,
        authority: harness.authority,
      );
      expect(harness.taskWorktreePath, isNot(harness.projectSourcePath));
      expect(
        await harness.readTaskWorktreeFile(sourceCodingSettingsPath),
        original,
      );
      expect(
        await harness.readProjectSourceFile(sourceCodingSettingsPath),
        original,
      );
      expect(await checkout.readAsString(), original);
    },
    skip: enabled
        ? false
        : 'Set ADELE_OPENAI_SOURCE_CODING_LIVE_TEST=1 and provide '
              'ADELE_OPENAI_TEST_API_KEY plus ADELE_OPENAI_TEST_MODEL to enable the '
              'paid full-stack source-coding smoke.',
    timeout: const Timeout(Duration(minutes: 6)),
  );
}
