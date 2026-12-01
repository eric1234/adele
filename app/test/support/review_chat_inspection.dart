import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import 'review_project_fixture.dart';

extension ReviewChatInspection on ReviewProjectFixture {
  PluginBackendConnection get chat => connectionFor(chatStrategyPluginId.value);

  ChatFeedbackInspectionServiceClient get feedbackClient =>
      ChatFeedbackInspectionServiceClient(
        chat.channelFor(
          chat.defaultConfigurationContext,
          chatFeedbackInspectionServiceId,
        ),
      );
}

Matcher inspectionFailure(String code) => throwsA(
  isA<ChatFeedbackInspectionFailure>()
      .having((failure) => failure.code, 'code', code)
      .having((failure) => failure.details, 'details', isEmpty),
);

void expectInspectionReadOnly(ReviewProjectFixture fixture, int before) {
  final calls = fixture.probes[fixture.chat]!.calls.skip(before).toList();
  expect(calls, isNotEmpty);
  expect(
    calls,
    everyElement(
      isIn([
        projectStorageServiceIsDurableSessionId,
        projectStorageServiceQueryForSessionId,
      ]),
    ),
  );
}
