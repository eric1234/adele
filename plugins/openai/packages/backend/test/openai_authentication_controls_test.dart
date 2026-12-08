import 'dart:async';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_contract/chatgpt_authentication.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/openai_authentication_controls.dart';
import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:test/test.dart';

import 'support/siwc_provider_http.dart';
import 'support/siwc_store_peer.dart';
import 'support/siwc_tokens.dart';

part 'openai_authentication_settlement_cases.dart';

final _work = ChatGptRecord(recordId: 'work');

void main() {
  _settlementCases();

  test(
    'reconciliation is not an alternative apply for a healthy record',
    () async {
      final f = await _Fixture.open();
      final result = await f.change(ChatGptChangeIntent.reconcile);
      expect(result.outcome, ChatGptOutcome.wrongState);
      expect(result.publication, ChatGptPublication.notAttempted);
      expect(f.payloads('managedReconcile'), isEmpty);
      expect(f.payloads('replace'), isEmpty);
    },
  );

  test(
    'pristine status creates no installation identity or association',
    () async {
      final f = await _Fixture.open(seedIdentity: false);
      f.peer.state = 'notConfigured';
      expect((await f.status()).state, ChatGptAuthState.notConfigured);
      expect(f.root.listSync(recursive: true), isEmpty);
      expect(f.captures, {f.startup});
      f.expectReadOnly();
    },
  );

  test(
    'status re-reads and releases exact evidence without acquiring access',
    () async {
      final f = await _Fixture.open();
      final tokens = SiwcTestTokens();
      final session = await tokens.session(now: f.now, hostId: storeTestHost);
      final identity = await tokens.session(
        now: f.now,
        hostId: storeTestHost,
        email: 'identity@example.invalid',
        scope: 'openid profile',
        accessToken: null,
        refreshToken: null,
      );
      String active(SiwcSession s) => SiwcProtectedState(
        hostId: storeTestHost,
        status: SiwcStatus.active,
        registration: s.registration,
        lifecycle: 'ab' * 16,
        session: s,
      ).encode();
      f.peer.payload = active(session);
      final eligible = await f.status();
      expect(eligible.state, ChatGptAuthState.planAuthorized);
      expect(eligible.planAccess, ChatGptPlanAccess.eligibleRenewable);
      expect(eligible.remoteCleanup, ChatGptRemoteCleanup.noneKnown);
      expect(eligible.accountHint, 'example@example.invalid');
      f.now = session.expiresAt!;
      expect((await f.status()).planAccess, ChatGptPlanAccess.expiredRenewable);
      f.peer.payload = active(identity);
      final withheld = await f.status();
      expect(withheld.state, ChatGptAuthState.identityOnly);
      expect(withheld.planAccess, ChatGptPlanAccess.notApplicable);
      expect(withheld.accountHint, 'identity@example.invalid');
      for (final (raw, safe) in [
        ('notConfigured', ChatGptAuthState.notConfigured),
        ('missingLocally', ChatGptAuthState.missingLocally),
        ('interrupted', ChatGptAuthState.interrupted),
      ]) {
        f.peer.state = raw;
        final observed = await f.status();
        expect(observed.state, safe);
        expect(observed.accountHint, isNull);
      }
      expect(f.payloads('captureCurrentConfiguration'), hasLength(6));
      for (final read in f.payloads('managedRead')) {
        expect(read, {
          'capture': isNot(f.startup),
          'collection': 'providers',
          'recordType': storeTestRecord['type'],
          'recordId': 'work',
          'slot': 'session',
        });
      }
      expect(
        f.payloads('managedRead').map((p) => p['capture']).toSet(),
        hasLength(6),
      );
      expect(f.payloads('managedReleaseObservation'), hasLength(6));
      expect(f.payloads('releaseCapture'), hasLength(6));
      expect(f.captures, {f.startup});
      f.expectReadOnly();
    },
  );

  test(
    'a missing or unsafe email never falls back to an account identifier',
    () async {
      final f = await _Fixture.open();
      final tokens = SiwcTestTokens();
      for (final email in [null, 'unsafe\u202e@example.invalid']) {
        final session = await tokens.session(
          now: f.now,
          hostId: storeTestHost,
          email: email,
          subject: 'private-subject@example.invalid',
        );
        f.peer.payload = SiwcProtectedState(
          hostId: storeTestHost,
          status: SiwcStatus.active,
          registration: session.registration,
          lifecycle: 'ab' * 16,
          session: session,
        ).encode();
        final status = await f.status();
        expect(status.state, ChatGptAuthState.planAuthorized);
        expect(status.accountHint, isNull);
      }
      f.expectReadOnly();
    },
  );

  test(
    'wrong, absent and edited records never select a managed slot',
    () async {
      final f = await _Fixture.open();
      for (final (id, records) in <(String, List<Map<String, Object>>)>[
        ('absent', []),
        ('key', f.peer.records),
        ('work', []),
        (
          'work',
          [
            {...storeTestRecord, 'type': openAiApiKeyProviderId},
          ],
        ),
        (
          'work',
          [
            {
              ...storeTestRecord,
              'values': {'display-name': 'Edited'},
            },
          ],
        ),
      ]) {
        f.peer.records = records;
        final status = await f.status(id);
        expect(
          status.state,
          isIn([
            ChatGptAuthState.recordUnavailable,
            ChatGptAuthState.staleConfiguration,
          ]),
        );
        final change = await f.change(ChatGptChangeIntent.signOut, id);
        expect(
          change.outcome,
          isIn([
            ChatGptOutcome.recordUnavailable,
            ChatGptOutcome.staleConfiguration,
          ]),
        );
        expect(change.publication, ChatGptPublication.notAttempted);
        final result = await f.controls
            .authorize(
              ChatGptRecord(recordId: id),
              ChatGptAuthorizationIntent.initial,
            )
            .single;
        expect(result.outcome, change.outcome);
        expect(result.publication, ChatGptPublication.notAttempted);
        expect(f.captures, {f.startup});
      }
      expect(
        f.peer.methods.toSet().difference({
          'captureCurrentConfiguration',
          'releaseCapture',
        }),
        isEmpty,
      );
      expect(f.browser.calls, 0);
    },
  );

  test(
    'storage access failure is neither missing nor denied authority',
    () async {
      final f = await _Fixture.open();
      for (final (error, expected) in [
        ('storageUnavailable', ChatGptAuthState.storageUnavailable),
        ('notAuthorized', ChatGptAuthState.unavailable),
      ]) {
        f.peer.overrides['managedRead'] = () => {'failure': error};
        final status = await f.status();
        expect(status.state, expected);
        expect(status.remoteCleanup, ChatGptRemoteCleanup.notObserved);
        expect(status.accountHint, isNull);
      }
      f.expectReadOnly();
    },
  );

  test(
    'host capture capacity is distinct from busy; releasing one permits retry',
    () async {
      final f = await _Fixture.open();
      final extra = [
        for (var i = 0; i < 7; i++)
          await f.peer.client.captureCurrentConfiguration(),
      ];
      expect((await f.status()).state, ChatGptAuthState.captureCapacity);
      final denied = await f.change(ChatGptChangeIntent.signOut);
      expect(denied.outcome, ChatGptOutcome.captureCapacity);
      expect(denied.publication, ChatGptPublication.notAttempted);
      expect(f.payloads('managedRead'), isEmpty);
      await extra.removeLast().release();
      expect((await f.status()).state, ChatGptAuthState.unregistered);
      for (final capture in extra) {
        await capture.release();
      }
      expect(f.captures, {f.startup});
      f.expectReadOnly();
    },
  );

  test(
    'eight pending operations share admission; a ninth never reaches the host',
    () async {
      final f = await _Fixture.open(chatRecords: 9);
      final gates = <_Gate>[];
      final pending = <Future<ChatGptResult>>[];
      for (var i = 0; i < 8; i++) {
        // Block before allocating a host capture. The bound under test is the
        // coordinator's, not the host's independent eight captured snapshots.
        final gate = _Gate();
        gates.add(gate);
        f._gates.add(gate);
        f.peer.overrides['captureCurrentConfiguration'] = () async {
          gate.entered.complete();
          await gate.release.future;
          return f.capture();
        };
        pending.add(
          f.controls
              .authorize(
                ChatGptRecord(recordId: i == 0 ? 'work' : 'chat-$i'),
                ChatGptAuthorizationIntent.reconnect,
              )
              .single,
        );
        await gate.entered.future;
      }
      f.peer.overrides['captureCurrentConfiguration'] = f.capture;
      expect((await f.status('chat-8')).state, ChatGptAuthState.busy);
      expect(
        (await f.change(ChatGptChangeIntent.signOut, 'chat-8')).outcome,
        ChatGptOutcome.busy,
      );
      expect(f.payloads('captureCurrentConfiguration'), hasLength(8));
      expect(f.captures, {f.startup});
      gates.first.release.complete();
      expect((await pending.first).outcome, ChatGptOutcome.wrongState);
      expect((await f.status('chat-8')).state, ChatGptAuthState.unregistered);
      for (var i = 1; i < gates.length; i++) {
        gates[i].release.complete();
        expect((await pending[i]).outcome, ChatGptOutcome.wrongState);
      }
      expect(f.captures, {f.startup});
      f.expectReadOnly();
    },
  );

  test(
    'an admitted apply excludes control even before capture returns',
    () async {
      final f = await _Fixture.open();
      final gate = f.hold('captureCurrentConfiguration');
      final applying = f.apply('work');
      await gate.entered.future;
      expect(
        (await f.change(ChatGptChangeIntent.reconcile)).outcome,
        ChatGptOutcome.busy,
      );
      expect(
        (await f.controls
                .authorize(_work, ChatGptAuthorizationIntent.initial)
                .single)
            .outcome,
        ChatGptOutcome.busy,
      );
      expect(f.peer.methods, ['captureCurrentConfiguration']);
      gate.release.complete();
      expect((await applying)['status'], 'applied');
      expect((await f.status()).state, ChatGptAuthState.unregistered);
    },
  );

  test(
    'control excludes same-record apply and control, not unrelated apply',
    () async {
      final f = await _Fixture.open();
      final gate = f.hold('managedRead');
      final pending = f.controls
          .authorize(_work, ChatGptAuthorizationIntent.reconnect)
          .single;
      await gate.entered.future;
      expect((await f.apply('work'))['code'], 'record_busy');
      expect(
        (await f.change(ChatGptChangeIntent.signOut)).outcome,
        ChatGptOutcome.busy,
      );
      expect(f.payloads('captureCurrentConfiguration'), hasLength(1));
      expect((await f.apply('key', siwc: false))['status'], 'applied');
      gate.release.complete();
      expect((await pending).outcome, ChatGptOutcome.wrongState);
      expect(f.browser.calls, 0);
      expect(f.payloads('managedBegin'), isEmpty);
      expect((await f.apply('work'))['status'], 'applied');
    },
  );

  for (final method in [
    'captureCurrentConfiguration',
    backendLocalStateServiceGetLocalStateRootId,
    'managedRead',
    'managedBegin',
  ]) {
    test('cancel authorization with $method pending before browser', () async {
      final resolving = method == backendLocalStateServiceGetLocalStateRootId;
      final f = await _Fixture.open(seedIdentity: !resolving);
      final gate = f.hold(method);
      final seen = <ChatGptResult>[];
      final cold = f.controls.authorize(
        _work,
        ChatGptAuthorizationIntent.initial,
      );
      expect(f.peer.calls, isEmpty);
      final sub = cold.listen(seen.add);
      await gate.entered.future;
      final freed = f.hold('releaseCapture');
      final cancelled = sub.cancel();
      gate.release.complete();
      await freed.entered.future;
      freed.release.complete();
      await cancelled;
      expect(seen, isEmpty);
      expect(f.browser.calls, 0);
      expect(f.http.revocations + f.http.refreshes, 0);
      expect(f.payloads('managedCommit'), isEmpty);
      if (resolving) expect(f.root.listSync(recursive: true), isEmpty);
      if (method != 'managedBegin') {
        expect(f.captures, {f.startup});
        expect(f.payloads('managedBegin'), isEmpty);
        expect(f.payloads('managedAttach'), isEmpty);
        expect(f.payloads('managedEstablish'), isEmpty);
        expect(f.payloads('replace'), isEmpty);
      } else {
        // The old route was permanently fenced before reserve. Replacing it
        // with the same confirmed lifecycle is not a second authorization.
        expect(f.captures, hasLength(1));
        expect(f.captures, isNot(contains(f.startup)));
        expect(f.payloads('managedConfirmNoEffect'), hasLength(1));
        expect(f.payloads('replace'), hasLength(1));
      }
    });
  }

  test('shutdown fences late selection and refuses a fresh request', () async {
    final f = await _Fixture.open();
    final held = f.hold('managedRead');
    final attempt = f.controls
        .authorize(_work, ChatGptAuthorizationIntent.initial)
        .toList();
    await held.entered.future;
    final shutdown = f.controls.close();
    final before = f.peer.calls.length;
    expect(
      (await f.change(ChatGptChangeIntent.reconcile)).outcome,
      ChatGptOutcome.staleConfiguration,
    );
    expect(f.peer.calls.length, before);
    held.release.complete();
    await shutdown;
    final terminal = await attempt;
    expect(terminal.single.outcome, ChatGptOutcome.staleConfiguration);
    expect(terminal.single.status, isNull);
    expect(f.captures, {f.startup});
    expect(f.browser.calls, 0);
    f.expectReadOnly();
  });

  test(
    'shutdown while releasing an observed status suppresses its stale value',
    () async {
      final f = await _Fixture.open();
      final release = f.hold('releaseCapture');
      final observed = f.status();
      await release.entered.future;
      expect(f.payloads('managedReleaseObservation'), hasLength(1));
      final closed = f.controls.close();
      release.release.complete();
      final result = await observed;
      await closed;
      expect(result.state, ChatGptAuthState.staleConfiguration);
      expect(result.remoteCleanup, ChatGptRemoteCleanup.notObserved);
      expect(f.captures, {f.startup});
      f.expectReadOnly();
    },
  );

  test(
    'stale reservation cannot follow newer selection or launch browser',
    () async {
      final f = await _Fixture.open();
      f.peer.overrides['managedBegin'] = () => {'failure': 'staleObservation'};
      final result = await f.controls
          .authorize(_work, ChatGptAuthorizationIntent.initial)
          .single;
      expect(result.outcome, ChatGptOutcome.staleConfiguration);
      expect(result.status, isNull);
      expect(f.payloads('replace'), isEmpty);
      expect(f.browser.calls, 0);
      expect(f.payloads('managedBegin'), hasLength(1));
      expect(f.payloads('managedRead'), hasLength(1));
      expect(f.payloads('managedCommit'), isEmpty);
      expect(f.captures, {f.startup});
    },
  );

  for (final (state, method) in [
    ('notConfigured', 'managedAttach'),
    ('missingLocally', 'managedEstablish'),
  ]) {
    test('cancel during conditional $method preflight never writes', () async {
      final f = await _Fixture.open();
      f.peer.state = state;
      final firstRead = f.hold('managedRead');
      final seen = <ChatGptResult>[];
      final sub = f.controls
          .authorize(_work, ChatGptAuthorizationIntent.initial)
          .listen(seen.add);
      await firstRead.entered.future;
      final conditional = f.hold('managedRead');
      firstRead.release.complete();
      await conditional.entered.future;
      final freed = f.hold('releaseCapture');
      final cancelled = sub.cancel();
      conditional.release.complete();
      await freed.entered.future;
      freed.release.complete();
      await cancelled;
      expect(seen, isEmpty);
      expect(f.peer.state, state);
      expect(f.captures, {f.startup});
      f.expectReadOnly();
    });

    test(
      'initial $method cannot authorize a competing unregistered state',
      () async {
        final f = await _Fixture.open();
        f.peer.state = state;
        final write = f.hold(method);
        final pending = f.controls
            .authorize(_work, ChatGptAuthorizationIntent.initial)
            .single;
        await write.entered.future;
        // Another owner installs the same *kind* of state, but it is not the
        // local establishment the interactive request was allowed to continue.
        f.peer.payload = SiwcProtectedState.unregistered(
          storeTestHost,
        ).encode();
        write.release.complete();
        final stale = await pending;
        expect(stale.outcome, ChatGptOutcome.staleConfiguration);
        expect(stale.status, isNull);
        final initial = f.payloads(method).single['capture'];
        final pinned = f.payloads('managedRead').last['capture'];
        expect(pinned == initial, method == 'managedEstablish');
        expect(f.payloads('managedBegin'), isEmpty);
        expect(f.payloads('replace'), isEmpty);
        expect(f.captures, {f.startup});
        expect(f.browser.calls, 0);
      },
    );
  }
}

final class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();
}

final class _Browser implements OpenAiBrowserLauncher {
  int calls = 0;
  @override
  Future<void> open(Uri uri) async {
    calls++;
    throw StateError('Unscripted browser launch');
  }
}

// The mux peer answers real credential/publication/location clients. No
// manager, store, owner, capture, reservation, or coordinator test doubles.
final class _Fixture {
  _Fixture(this.root);
  final Directory root;
  final peer = SiwcStorePeer();
  final http = SiwcProviderAuthHttp();
  final browser = _Browser();
  var now = DateTime.utc(2026, 12);
  final captures = <String>{};
  late final String startup;
  late final OpenAiConfiguredProviders manager;
  late final OpenAiAuthenticationControls controls;
  final _gates = <_Gate>[];
  int _id = 0;
  String _handle() => (++_id).toRadixString(16).padLeft(32, '0');

  static Future<_Fixture> open({
    int chatRecords = 1,
    bool seedIdentity = true,
  }) async {
    final f = _Fixture(
      await Directory.systemTemp.createTemp('openai-controls-'),
    );
    if (seedIdentity) {
      final dir = await Directory(
        '${f.root.path}/plugins/openai/siwc',
      ).create(recursive: true);
      await File('${dir.path}/host-id').writeAsString(storeTestHost);
    }
    f.peer.records = [
      storeTestRecord,
      for (var i = 1; i < chatRecords; i++)
        {...storeTestRecord, 'id': 'chat-$i'},
      {...storeTestRecord, 'type': openAiApiKeyProviderId, 'id': 'key'},
    ];
    final mux = f.peer.mux;
    f.peer.overrides.addAll({
      'captureCurrentConfiguration': f.capture,
      'releaseCapture': () {
        expect(f.captures.remove(f.lastPayload['capture']), isTrue);
        return {'released': true};
      },
      backendLocalStateServiceGetLocalStateRootId: () => f.root.path,
      'managedRead': f.read,
      'managedReconcile': f.read,
      'managedBegin': () => {'reservation': f._handle()},
      for (final m in ['managedCommit', 'managedAttach', 'managedEstablish'])
        m: () {
          f.peer.payload = f.lastPayload['payload'] as String;
          f.peer.state = 'ready';
          return {'done': true};
        },
      'managedForget': () {
        f.peer.state = 'notConfigured';
        return {'done': true};
      },
      for (final m in ['adoptAdvertised', 'publish', 'replace'])
        m: () => {'group': '${f._handle()}-0000000000000001'},
    });
    final startup = f.capture();
    f.startup = startup['capture'] as String;
    f.manager = OpenAiConfiguredProviders(
      router: AdeleConfigurationContextRouter(contexts: {}),
      defaultConfigurationContext: 'default',
      credentials: f.peer.client,
      publisher: AdeleCapabilityPublisher(
        hostRequests: mux,
        hostInfrastructureContext: 'generation',
      ),
      localState: BackendLocalStateServiceClient(
        mux.bindInfrastructure(
          hostInfrastructureContext: 'generation',
          serviceId: backendLocalStateServiceId,
        ),
      ),
      startupRecords: AdeleBackendRecords(f.peer.records),
      startupManagedCapture: f.peer.client.takeStartupManagedCapture({
        'hostInfrastructureContext': 'generation',
        'startupManagedCapture': startup,
      }),
    );
    f.controls = OpenAiAuthenticationControls(
      () => f.manager,
      browser: f.browser,
      createHttp: () => f.http,
      now: () => f.now,
    );
    addTearDown(() async {
      for (final gate in f._gates) {
        if (!gate.release.isCompleted) gate.release.complete();
      }
      await f.controls.close();
      await f.manager.close();
      mux.close();
      await f.root.delete(recursive: true);
    });
    await f.manager.releaseStartupCreator();
    return f;
  }

  Map<String, Object?> capture() {
    if (captures.length >= 8) return {'failure': 'captureCapacity'};
    final handle = '${_handle()}-0000000000000001';
    captures.add(handle);
    return {
      'capture': handle,
      'records': [...peer.records],
      'isComplete': peer.complete,
    };
  }

  Map<String, Object?> read() => {
    'state': peer.state,
    'observation': _handle(),
    if (peer.state == 'ready') 'payload': peer.payload,
  };
  Map<String, Object?> get lastPayload =>
      peer.calls.last['payload'] as Map<String, Object?>;
  List<Map<String, Object?>> payloads(String method) => [
    for (final call in peer.calls)
      if (call['method'] == method) call['payload'] as Map<String, Object?>,
  ];

  _Gate hold(String method) {
    final gate = _Gate();
    _gates.add(gate);
    final respond = peer.overrides[method]!;
    peer.overrides[method] = () async {
      peer.overrides[method] = respond;
      final reply = respond();
      gate.entered.complete();
      await gate.release.future;
      return reply;
    };
    return gate;
  }

  Future<ChatGptStatus> status([String id = 'work']) =>
      controls.readStatus(ChatGptRecord(recordId: id));
  Future<ChatGptResult> change(
    ChatGptChangeIntent intent, [
    String id = 'work',
  ]) => controls.change(ChatGptRecord(recordId: id), intent);
  Future<Map<String, Object?>> apply(String id, {bool siwc = true}) async {
    final replies = <Map<String, Object?>>[];
    await manager.handleControl({
      'kind': 'request',
      'requestId': ++_id,
      'configurationContext': 'default',
      'serviceId': openAiConfigurationServiceId,
      'method': siwc
          ? 'refreshConfiguredSiwcProvider'
          : 'refreshConfiguredProvider',
      'payload': {'recordId': id},
    }, replies.add);
    return replies.single['payload'] as Map<String, Object?>;
  }

  void expectReadOnly() {
    expect(
      peer.methods.toSet().difference({
        'captureCurrentConfiguration',
        'releaseCapture',
        backendLocalStateServiceGetLocalStateRootId,
        'managedRead',
        'managedReleaseObservation',
      }),
      isEmpty,
    );
    expect(browser.calls, 0);
    expect(http.revocations + http.refreshes, 0);
  }
}
