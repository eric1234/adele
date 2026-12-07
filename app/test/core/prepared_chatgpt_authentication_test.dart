@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_desktop/core/credential_service.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_settings/adele_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import '../../../plugins/openai/packages/backend/test/support/managed_siwc_peer.dart';
import '../support/openai_provider_fixture.dart';

final _record = ChatGptRecord(recordId: 'stock-chat');

void main() {
  final prepared = PreparedOpenaiProvider(Directory.current.parent);
  setUpAll(
    () => prepared.prepare(
      entrypoint: 'app/test/core/fixtures/openai_siwc_loopback.dart',
    ),
  );
  late OpenaiProviderFixture host;
  late ManagedSiwcPeer peer;
  late ChatGptAuthenticationServiceClient controls;
  ChatGptAuthenticationServiceClient bind() =>
      ChatGptAuthenticationServiceClient(
        host.connection.channelFor(
          host.connection.defaultConfigurationContext,
          chatGptAuthenticationServiceId,
        ),
      );
  setUp(() async {
    host = await prepared.prepareFixture();
    peer = await ManagedSiwcPeer.start(now: DateTime.now);
    addTearDown(peer.close);
    await host.settings.createRecord(
      RecordTypeId(openaiSiwcType),
      ConfigurationRecordId(_record.recordId),
      {'display-name': _record.recordId},
    );
    host.startupArguments[openaiId] = ['${peer.port}', '${host.server.port}'];
    await host.start();
    controls = bind();
    expect(host.storage.calls, isEmpty);
    expect(peer.requests, 0);
    expect(
      host.connection.capabilityExposures.map((e) => e.serviceId),
      isNot(contains(chatGptAuthenticationServiceId)),
    );
  });

  Future<ChatGptStatus> status() => controls.readStatus(_record);
  Future<ChatGptResult> authorize(ChatGptAuthorizationIntent intent) =>
      controls.authorize(_record, intent).single;
  Future<ChatGptResult> change(ChatGptChangeIntent intent) =>
      controls.change(_record, intent);
  ConfiguredBinding pair() => host.captureSiwc(_record.recordId);
  File recordFile() => host.providerFile('${_record.recordId}.toml');
  CredentialReference reference() {
    final source = recordFile().readAsStringSync();
    return host.storage.values.keys.singleWhere(
      (r) => source.contains(r.value),
    );
  }

  Map<String, Object?> envelope() =>
      jsonDecode(host.storage.values[reference()]!) as Map<String, Object?>;
  Map<String, Object?> contents() =>
      jsonDecode(envelope()['secret'] as String) as Map<String, Object?>;
  ProviderReadGate verify(String state) {
    final gate = ProviderReadGate();
    addTearDown(gate.release);
    host.storage.verifyManagedState = state;
    host.storage.verifyNextWrite = gate;
    return gate;
  }

  Future<void> consume(ConfiguredBinding binding, int set) async {
    final models = peer.models.length, responses = peer.responses.length;
    final model =
        (await binding.catalogClient.listModels()).models.single.modelId;
    expect(model, 'fixture-model');
    final events = await binding.inferenceClient
        .invoke(providerRequest(model))
        .toList();
    expect(events.last.terminal!.settlement, ModelProviderSettlement.completed);
    expect(events.map((e) => e.output?.text).whereType<String>(), ['Hello.']);
    expect(peer.models.skip(models), [set]);
    expect(peer.responses.skip(responses), [set]);
  }

  Future<void> denied(ConfiguredBinding binding, String code) async {
    final before = peer.requests, api = host.requests.length;
    final events = await binding.inferenceClient
        .invoke(providerRequest('fixture-model'))
        .toList();
    expect(events.single.terminal!.failure!.providerCode, 'siwc_$code');
    await expectLater(
      binding.catalogClient.listModels(),
      throwsA(isA<ModelCatalogFailure>()),
    );
    expect(peer.requests, before);
    expect(host.requests.length, api);
  }

  test(
    'only the owning default context can inspect a saved ChatGPT record',
    () async {
      for (final id in ['work-openai', 'absent-chat']) {
        expect(
          (await controls.readStatus(ChatGptRecord(recordId: id))).state,
          ChatGptAuthState.recordUnavailable,
        );
      }
      final connection = host.connection;
      final route = connection.capabilityExposures
          .singleWhere(
            (e) => e.providerId == pair().inference.provider.id.value,
          )
          .configurationContext;
      final onProvider = ChatGptAuthenticationServiceClient(
        connection.channelFor(
          connection.configurationContext(route),
          chatGptAuthenticationServiceId,
        ),
      );
      await expectLater(
        onProvider.readStatus(_record),
        throwsA(isA<AdeleRemoteFailure>()),
      );
      expect(
        () => connection.channelFor(
          connection.defaultConfigurationContext,
          openaiConfigurationService,
        ),
        throwsStateError,
      );
      expect(host.storage.calls, isEmpty);
      expect(peer.requests, 0);
      expect(host.requests, isEmpty);
    },
  );

  test(
    'stock authorization waits for verified writes and publishes only the returned grant',
    () async {
      final cold = pair(),
          api = host.capture('work'),
          personal = host.capture('personal');
      final ordinary = recordFile().readAsStringSync();
      // More reads than the host capture budget prove observations are released.
      for (var i = 0; i < 10; i++) {
        expect((await status()).state, ChatGptAuthState.notConfigured);
      }
      expect(host.storage.calls, isEmpty);
      expect(recordFile().readAsStringSync() == ordinary, true);
      expect(
        File(
          '${host.roots.localStateRoot}/plugins/openai/siwc/host-id',
        ).existsSync(),
        false,
      );
      expect(peer.requests, 0);
      peer.grantPlan = false;
      final admission = verify('P');
      final browser = peer.browserGate = ManagedPeerGate();
      final initial = authorize(ChatGptAuthorizationIntent.initial);
      await _atGate(admission.entered.future, initial);
      expect(envelope()['state'], 'P');
      expect(
        peer.browserCalls,
        0,
        reason: 'Unverified pending storage is not browser authority.',
      );
      admission.release();
      await _atGate(browser.entered.future, initial);
      expect((await status()).state, ChatGptAuthState.busy);
      expect(
        (await change(ChatGptChangeIntent.signOut)).outcome,
        ChatGptOutcome.busy,
      );
      expect(
        await host.refresh(_record.recordId, openaiSiwcType),
        refreshResult('unavailable', 'record_busy'),
      );
      await host.expectRoutes(
        api,
        'work',
        'test-work-key',
        host.reference('work'),
      );
      expect(await host.refresh(), refreshResult('applied', 'replaced'));
      api.expectReplacement(host.capture('work'));
      personal.expectSame(host.capture('personal'));
      final committed = verify('R');
      browser.release();
      await _atGate(committed.entered.future, initial);
      expect(contents()['status'], 'active');
      cold.expectSame(pair());
      await denied(cold, 'sessionChanged');
      committed.release();
      _result(
        await initial,
        ChatGptOutcome.identityOnly,
        ChatGptAuthState.identityOnly,
      );
      final identity = pair();
      cold.expectReplacement(identity);
      await cold.expectRetired(host);
      await denied(identity, 'permission');
      final attached = reference();
      final config = recordFile().readAsStringSync();
      expect((await status()).planAccess, ChatGptPlanAccess.notApplicable);
      // Consent was requested; an identity-only response is not a plan grant.
      _result(
        await authorize(ChatGptAuthorizationIntent.enablePlan),
        ChatGptOutcome.identityOnly,
        ChatGptAuthState.identityOnly,
      );
      peer.grantPlan = true;
      _result(
        await authorize(ChatGptAuthorizationIntent.enablePlan),
        ChatGptOutcome.planAuthorized,
        ChatGptAuthState.planAuthorized,
      );
      expect(peer.requestedConsent, [false, true, true]);
      expect(peer.models, isEmpty);
      expect(peer.responses, isEmpty);
      final usable = pair();
      identity.expectReplacement(usable);
      await consume(usable, 3);
      expect((await status()).planAccess, ChatGptPlanAccess.eligibleRenewable);
      expect(reference() == attached, true);
      expect(recordFile().readAsStringSync() == config, true);
      expect(
        (await change(ChatGptChangeIntent.forget)).outcome,
        ChatGptOutcome.signOutRequired,
      );
      usable.expectSame(pair());

      final durable = host.storage.values[attached]!;
      final requests = peer.requests;
      await host.restart();
      controls = bind();
      expect(host.storage.values[attached] == durable, true);
      expect(host.storage.calls, isEmpty);
      expect(peer.requests, requests);
      expect(peer.revocations, isEmpty);
      final uninitialized = pair();
      usable.expectReplacement(uninitialized);
      // First demand on this exact same-reference revision occurs after a new
      // ready envelope is written but before settlement verification returns.
      // A lazy data-plane revision cannot follow the newly authorized lifecycle.
      final gate = verify('R');
      final reconnect = authorize(ChatGptAuthorizationIntent.reconnect);
      await _atGate(gate.entered.future, reconnect);
      uninitialized.expectSame(pair());
      expect(peer.requestedConsent.last, false);
      await denied(uninitialized, 'sessionChanged');
      gate.release();
      _result(
        await reconnect,
        ChatGptOutcome.planAuthorized,
        ChatGptAuthState.planAuthorized,
      );
      final reconnected = pair();
      uninitialized.expectReplacement(reconnected);
      await uninitialized.expectRetired(host);
      await consume(reconnected, 4);
      _result(
        await change(ChatGptChangeIntent.signOut),
        ChatGptOutcome.signedOutRevoked,
        ChatGptAuthState.signedOut,
      );
      expect(peer.revocations, unorderedEquals([3, 4]));
      expect(contents().containsKey('session'), false);
      expect(contents().containsKey('registration'), true);
      expect(contents()['prior_renewables'], isEmpty);
      final signedOut = pair();
      reconnected.expectReplacement(signedOut);
      await reconnected.expectRetired(host);
      await denied(signedOut, 'authenticationRequired');
      _result(
        await change(ChatGptChangeIntent.forget),
        ChatGptOutcome.forgotten,
        ChatGptAuthState.notConfigured,
      );
      signedOut.expectReplacement(pair());
      expect(host.storage.values.containsKey(attached), false);
      expect(recordFile().readAsStringSync().contains(attached.value), false);
      expect(
        (await host.settings.loadRecords(
          RecordCollectionId('providers'),
        )).records.any(
          (r) =>
              r.id.value == _record.recordId &&
              r.type == RecordTypeId(openaiSiwcType),
        ),
        true,
      );
      expect((await status()).state, ChatGptAuthState.notConfigured);
      expect(peer.badRequests, 0);
    },
  );

  test(
    'stock renewal keeps the pair; cancellation settles harmless and ambiguous attempts differently',
    () async {
      peer.expiresIn = 4;
      _result(
        await authorize(ChatGptAuthorizationIntent.initial),
        ChatGptOutcome.planAuthorized,
        ChatGptAuthState.planAuthorized,
      );
      final active = pair();
      final expiry = DateTime.fromMicrosecondsSinceEpoch(
        (contents()['session'] as Map)['expires_at_us'] as int,
      );
      // Actual stock clock, not a production time override. Wait for precisely
      // this issued grant's expiry, never a guessed delay or polling loop.
      await Future<void>.delayed(
        expiry.difference(DateTime.now()) + const Duration(milliseconds: 2),
      );
      expect((await status()).planAccess, ChatGptPlanAccess.expiredRenewable);
      expect(peer.refreshCalls, 0);
      await consume(active, 2);
      expect(peer.refreshed, [1]);
      active.expectSame(pair());
      peer.expiresIn = 3600;
      Future<ChatGptAuthState> cancelAt(ManagedPeerGate gate) async {
        final old = pair();
        final retired = Completer<void>();
        final detach = old.inference.onRetire(retired.complete);
        addTearDown(detach);
        final received = <ChatGptResult>[];
        final sub = controls
            .authorize(_record, ChatGptAuthorizationIntent.reconnect)
            .listen(received.add);
        await _atGate(gate.entered.future, sub.asFuture<void>());
        expect(envelope()['state'], 'P');
        await sub.cancel();
        // The stream acknowledges withdrawal, not the subsequent host write or
        // route publication. Wait for the actual superseded pair to retire.
        await retired.future.timeout(const Duration(seconds: 12));
        gate.release();
        expect(received, isEmpty);
        // The transport has no job handle after cancellation. Even the host's
        // registry event precedes the backend's acknowledgement and final
        // claim release. Observe real status, not a guessed scheduling delay.
        const deadline = Duration(seconds: 12);
        final clock = Stopwatch()..start();
        while (clock.elapsed < deadline) {
          final state = (await status().timeout(
            deadline - clock.elapsed,
          )).state;
          if (state != ChatGptAuthState.busy) return state;
        }
        fail('Cancelled operation did not release its record claim.');
      }

      // Returning registration: no new client and no exchange occurred. A known
      // no-effect settles ready without signing the confirmed user out.
      final browser = peer.browserGate = ManagedPeerGate();
      expect(await cancelAt(browser), ChatGptAuthState.planAuthorized);
      expect(envelope()['state'], 'R');
      await consume(pair(), 2);
      expect(peer.issued, 2);
      // Remote has already issued set 3. Its unacknowledged credentials may not
      // be adopted, and the prior refresh token cannot be replayed for recovery.
      final exchange = peer.exchangeGate = ManagedPeerGate();
      expect(await cancelAt(exchange), ChatGptAuthState.interrupted);
      expect(envelope()['state'], 'P');
      expect(peer.issued, 3);
      final before = peer.requests;
      expect(
        (await authorize(ChatGptAuthorizationIntent.reconnect)).outcome,
        ChatGptOutcome.recoveryRequired,
      );
      expect(peer.requests, before);
      _result(
        await authorize(ChatGptAuthorizationIntent.recover),
        ChatGptOutcome.planAuthorized,
        ChatGptAuthState.planAuthorized,
      );
      await consume(pair(), 4);
      expect(peer.refreshed, [1]);
      expect(peer.requestedConsent, [false, false, false, false]);
      final cleared = await change(ChatGptChangeIntent.signOut);
      _result(
        cleared,
        ChatGptOutcome.signedOutUnconfirmed,
        ChatGptAuthState.signedOut,
      );
      expect(cleared.status!.remoteCleanup, ChatGptRemoteCleanup.unconfirmed);
      expect(peer.revocations, unorderedEquals([2, 4]));
      _result(
        await change(ChatGptChangeIntent.forgetLocal),
        ChatGptOutcome.forgottenLocally,
        ChatGptAuthState.notConfigured,
      );
      expect(peer.badRequests, 0);
    },
  );

  test(
    'a failed host replacement leaves verified sign-in intact for explicit apply',
    () async {
      final old = pair(), api = host.capture('work');
      final observer = Completer<void>();
      final detach = old.inference.onRetire(() {
        observer.complete();
        throw StateError('Synthetic host retirement failure.');
      });
      addTearDown(detach);
      final gate = peer.exchangeGate = ManagedPeerGate();
      final operation = authorize(ChatGptAuthorizationIntent.initial);
      await _atGate(gate.entered.future, operation);
      final settlement = verify('R');
      gate.release();
      await _atGate(settlement.entered.future, operation);
      expect(observer.isCompleted, false);
      final durable = envelope()['secret'] as String;
      settlement.release();
      final result = await operation;
      expect(observer.isCompleted, true);
      expect(result.outcome, ChatGptOutcome.planAuthorized);
      expect(result.status!.state, ChatGptAuthState.planAuthorized);
      expect(result.publication, ChatGptPublication.unavailable);
      expect((await status()).state, ChatGptAuthState.planAuthorized);
      expect(envelope()['secret'] == durable, true);
      api.expectSame(host.capture('work'));
      await old.expectRetired(host);
      expect(
        await host.refresh(_record.recordId, openaiSiwcType),
        refreshResult('applied', 'added'),
      );
      final repaired = pair();
      old.expectReplacement(repaired);
      await consume(repaired, 1);
      expect(peer.browserCalls, 1);
      expect(peer.issued, 1);
      expect(peer.revocations, isEmpty);
      expect(envelope()['secret'] == durable, true);
      expect(peer.badRequests, 0);
    },
  );

  test(
    'uncertain stock settlement requires explicit local reconciliation without another exchange',
    () async {
      final exchange = peer.exchangeGate = ManagedPeerGate();
      final operation = authorize(ChatGptAuthorizationIntent.initial);
      await _atGate(exchange.entered.future, operation);
      // The adapter persists the requested write, then loses its acknowledgement.
      host.storage.writeFailure = const CredentialFailure(
        CredentialFailureKind.unavailable,
      );
      exchange.release();
      final failed = await operation;
      host.storage.writeFailure = null;
      expect(failed.outcome, ChatGptOutcome.settlementUnconfirmed);
      expect((await status()).state, ChatGptAuthState.reconciliationRequired);
      expect(host.credentials.requiresReconciliation(reference()), true);
      final before = peer.requests;
      _result(
        await change(ChatGptChangeIntent.reconcile),
        ChatGptOutcome.reconciled,
        ChatGptAuthState.planAuthorized,
      );
      expect(host.credentials.requiresReconciliation(reference()), false);
      expect(peer.requests, before);
      await consume(pair(), 1);
      expect(peer.issued, 1);
      expect(peer.revocations, isEmpty);
      expect(peer.badRequests, 0);
    },
  );

  test(
    'retiring the stock generation during exchange cannot resurrect a route',
    () async {
      _result(
        await authorize(ChatGptAuthorizationIntent.initial),
        ChatGptOutcome.planAuthorized,
        ChatGptAuthState.planAuthorized,
      );
      final old = pair(), generation = host.connection;
      final exchange = peer.exchangeGate = ManagedPeerGate();
      final attempt = authorize(ChatGptAuthorizationIntent.reconnect)
          .then<Object?>(
            (result) => result.outcome,
            onError: (Object _) =>
                null, // Transport can close before a terminal value.
          );
      await _atGate(exchange.entered.future, attempt);
      expect(envelope()['state'], 'P');
      await host.bootstrap.close();
      expect(generation.isClosed, true);
      expect(await attempt, anyOf(isNull, ChatGptOutcome.staleConfiguration));
      exchange.release();
      expect(envelope()['state'], 'P');
      await host.start();
      controls = bind();
      final fresh = pair();
      old.expectReplacement(fresh);
      expect((await status()).state, ChatGptAuthState.interrupted);
      await denied(fresh, 'recoveryRequired');
      expect(peer.issued, 2);
      expect(peer.browserCalls, 2);
      expect(peer.refreshCalls, 0);
      expect(peer.revocations, isEmpty);
      expect(peer.badRequests, 0);
    },
  );
}

void _result(
  ChatGptResult value,
  ChatGptOutcome outcome,
  ChatGptAuthState state,
) {
  expect(value.outcome, outcome);
  expect(value.publication, ChatGptPublication.applied);
  expect(value.status?.state, state);
}

Future<void> _atGate(Future<void> gate, Future<void> operation) => Future.any([
  gate,
  operation.then<void>((_) => fail('Operation settled before its gate.')),
]).timeout(const Duration(seconds: 12));
