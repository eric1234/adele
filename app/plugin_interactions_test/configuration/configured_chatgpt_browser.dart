import 'dart:io';

import 'package:adele_desktop/ui/settings/record_field_editor_host.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../plugins/openai/packages/backend/test/support/managed_siwc_peer.dart';
import '../../test/support/openai_provider_fixture.dart';

/// Edits the existing Work preset after plan authorization. Leaves Settings open.
Future<void> selectChatGptPreset(
  WidgetTester tester,
  OpenaiProviderFixture host,
  ProviderSettings ui,
  ManagedSiwcPeer peer,
) async {
  const review = 'model-presets-review';
  const work = '$openaiRecordType.work-openai';
  const chat = '$openaiSiwcType.stock-chat';
  const sol = 'gpt-6.2-sol';
  const unknown = 'fixture-unknown';
  final apiStart = host.requests.length, peerStart = peer.requests;
  final modelsStart = peer.models.length, credentialSet = peer.issued;
  final browserStart = peer.browserCalls,
      responsesStart = peer.responses.length;
  var rounds = 0;

  void expectTraffic() {
    // Project only routes, never request bodies or authorization headers.
    expect(
      host.requests.skip(apiStart).map((r) => (r['method'], r['path'])),
      List.filled(rounds, ('GET', '/work/models')),
    );
    expect(peer.models.skip(modelsStart), List.filled(rounds, credentialSet));
    expect(peer.browserCalls, browserStart);
    expect(peer.responses.length, responsesStart);
    expect(peer.requests, peerStart + rounds);
  }

  Future<void> browse() async {
    // Aggregate discovery contacts every associated catalog, not just the row
    // selected by the form. Reject ambient registrations before opening it.
    expect(
      host.registry
          .providersFor(modelProviderCapability)
          .map((p) => p.id.value),
      unorderedEquals([work, '$openaiRecordType.personal-openai', chat]),
    );
    expectCatalogAssociations(host.bootstrap, host.registry);
    host.captureSiwc('stock-chat');
    expectTraffic();
    await ui.tap(find.text('Browse models...'));
    rounds++;
    await ui.until(
      () =>
          host.requests.length >= apiStart + rounds &&
          peer.models.length >= modelsStart + rounds,
      'Work and ChatGPT catalog requests',
    );
  }

  Finder row(String id) =>
      find.descendant(of: find.byType(Dialog).last, matching: find.text(id));
  Object? draft() => tester
      .widget<RecordFieldEditorHost>(find.byType(RecordFieldEditorHost))
      .readValue();
  Future<void> select(String label, String provider, String model) async {
    await ui.tap(find.widgetWithText(ChoiceChip, label));
    await ui.until(() => row(model).evaluate().length == 1, '$label: $model');
    await ui.tap(row(model));
    await ui.tap(find.text('Use model'));
    await ui.until(
      () => find.text('Model Browser').evaluate().isEmpty,
      'confirmed $label row',
    );
    expect(draft(), {'provider-id': provider, 'model-id': model});
    expectTraffic();
  }

  final effort = ui.key('record-input-$review-reasoning-effort');
  DropdownButton<String> menu() =>
      tester.widget<DropdownButton<String>>(effort);
  Iterable<String?> choices() =>
      menu().items!.where((item) => item.enabled).map((item) => item.value);

  expect(peer.catalogStatus, HttpStatus.ok);
  await ui.section('Model Presets');
  final record = ui.key('record-$review');
  await ui.until(() => record.evaluate().isNotEmpty, 'saved review preset');
  await ui.tap(find.descendant(of: record, matching: find.text('Code review')));
  await ui.press('record-edit-$review');
  await ui.until(
    () => find.text('Browse models...').evaluate().isNotEmpty,
    'compiled model reference editor',
  );
  expect(draft(), {'provider-id': work, 'model-id': sol});
  expect(menu().value, isNull);

  await browse();
  await select('Stock ChatGPT', chat, unknown);
  expect(
    find.textContaining('Explicit choices are unverified.'),
    findsOneWidget,
  );
  expect(choices(), containsAll(['none', 'medium']));

  peer.catalogStatus = HttpStatus.serviceUnavailable;
  try {
    await browse();
    await ui.tap(find.text('Provider status'));
    await ui.until(
      () => find
          .text('Stock ChatGPT: Catalog request failed.')
          .evaluate()
          .isNotEmpty,
      'failed ChatGPT catalog',
    );
    await select('OpenAI Work', work, sol);
  } finally {
    peer.catalogStatus = HttpStatus.ok;
  }

  await browse();
  await ui.until(
    () => row(sol).evaluate().length == 2,
    'same model on both Work and ChatGPT',
  );
  await select('Stock ChatGPT', chat, sol);
  expect(choices(), [null, 'low', 'medium', 'high', 'xhigh', 'max']);
  expect(menu().value, isNull);
  await ui.tap(effort);
  await ui.tap(find.text('Medium').last);
  expect(menu().value, 'medium');
  await ui.press('record-save-$review');
  await ui.until(
    () => ui.enabled('record-edit-$review'),
    'Save acknowledgement',
  );
  final saved = (await host.settings.loadRecords(
    RecordCollectionId('model-presets'),
  )).records.singleWhere((r) => r.id.value == 'review');
  expect(saved.values, {
    'name': 'Code review',
    'model': {'provider-id': chat, 'model-id': sol},
    'reasoning-effort': 'medium',
  });
  expectTraffic();
}
