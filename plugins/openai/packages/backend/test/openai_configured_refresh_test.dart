import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:adele_model_provider/adele_model_provider.dart';
import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:openai_model_provider_backend/openai_model_provider_backend.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

import 'support/siwc_provider_http.dart' show SiwcProviderAuthHttp;
import 'support/siwc_store_peer.dart' show storeTestHost, storeTestInitial;
import 'support/siwc_tokens.dart';

const _private = 'private-native-diagnostic-canary';
const _secret = 'secret-key-canary';
const _endpoint = 'https://private-endpoint.invalid/secret-path/responses';
const _siwc = 'dev.adele.openai.siwc';

void main() {
  test('claims exclude admitted and queued same-record applies only', () async {
    final fixture = _Fixture([_record('key')], managedStartup: [_chat('work')]);
    final manager = fixture.manager;
    fixture.host.records = [_record('key'), _chat('work')];
    final gate = fixture.host.hold('captureCurrentConfiguration');
    final sibling = fixture.refresh('key');
    await gate.entered.future;
    final queued = fixture.refresh('work', siwc: true);
    expect(manager.siwcBusy('work'), isTrue);
    expect(() => manager.claimSiwc('work'), throwsA(SiwcFailure.busy));
    gate.release.complete();
    await Future.wait([sibling, queued]);
    final claim = manager.claimSiwc('work');
    expect(() => manager.claimSiwc('work'), throwsA(SiwcFailure.busy));
    for (final siwc in [true, false]) {
      _expectResult(
        await fixture.refresh('work', siwc: siwc),
        'unavailable',
        'record_busy',
      );
    }
    _expectResult(await fixture.refresh('key'), 'applied', 'replaced');
    claim.release();
    expect(manager.siwcBusy('work'), isFalse);
    expect(claim.fence, throwsA(SiwcFailure.staleConfiguration));
    _expectResult(
      await fixture.refresh('work', siwc: true),
      'applied',
      'replaced',
    );
  });

  test(
    'select compares exact current configuration before any fence',
    () async {
      final fixture = _Fixture(
        [_record('key')],
        managedStartup: [_chat('work')],
      );
      final manager = fixture.manager;
      final claim = manager.claimSiwc('work');
      addTearDown(claim.release);
      fixture.host.records = [
        _chat('work', name: 'Renamed'),
        _chat('key'),
        _chat('new'),
      ];
      final scope = await fixture.capture();
      expect(
        () => claim.select(scope),
        throwsA(SiwcFailure.staleConfiguration),
      );
      expect(claim.fence, throwsA(SiwcFailure.staleConfiguration));
      expect(
        () => manager.validateSiwcStatus(scope, 'key'),
        throwsA(SiwcFailure.staleConfiguration),
      );
      expect(manager.validateSiwcStatus(scope, 'new').recordId, 'new');
      expect(
        () => manager.claimSiwc('new'),
        throwsA(SiwcFailure.staleConfiguration),
      );
      expect(fixture.host.methods, ['captureCurrentConfiguration']);
      await fixture.expectRoute(fixture.context('work'));
    },
  );

  test(
    'control fences both lazy current and draining selection before mutation',
    () async {
      final state = _HeldState();
      final fixture = _Fixture(
        [],
        managedStartup: [_chat('work')],
        localState: state,
      );
      await fixture.manager.releaseStartupCreator();
      fixture.host.records = [_chat('work')];
      final draining = fixture.catalog(fixture.context('work'));
      await state.entered.future;
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'applied',
        'replaced',
      );
      final old = fixture.host.lastExposures.first.configurationContext;
      final claim = fixture.manager.claimSiwc('work');
      final scope = await fixture.capture();
      claim.select(scope);
      await claim.fence().timeout(const Duration(seconds: 2));
      expect(state._result.isCompleted, isFalse);
      expect(_error(await fixture.catalog(old)), 'unavailable');
      expect(
        state.calls,
        1,
        reason: 'the still-current cold route is permanently fenced',
      );
      final capturesBeforePublication = fixture.host
          .payloads('captureCurrentConfiguration')
          .length;
      _expectResult(
        await claim.publishFailure(SiwcFailure.notConfigured),
        'applied',
        'replaced',
      );
      claim.release();
      await scope.release();
      final fresh = fixture.host.lastExposures.first.configurationContext;
      await fixture.expectRoute(old, active: false);
      await fixture.expectRoute(fresh);
      expect(_error(await fixture.catalog(fresh)), 'unavailable');
      expect(
        state.calls,
        1,
        reason: 'published failure never reopens on demand',
      );
      expect(
        fixture.host.payloads('captureCurrentConfiguration'),
        hasLength(capturesBeforePublication),
      );
      final root = await Directory.systemTemp.createTemp('siwc-draining-');
      addTearDown(() => root.delete(recursive: true));
      state._result.complete(root.path);
      expect(_error(await draining), 'unavailable');
      expect(
        root.listSync(),
        isEmpty,
        reason: 'draining lazy open cannot establish identity',
      );
      await _pump();
      expect(fixture.manager.drainingRevisionCount, 0);
      expect(
        fixture.host.captures,
        isEmpty,
        reason:
            'a pinned failure cannot borrow credentials or retain a capture',
      );
    },
  );

  test(
    'publication takes only the owner of the selected capture and store',
    () async {
      final fixture = _Fixture([], managedStartup: [_chat('work')]);
      await fixture.manager.releaseStartupCreator();
      fixture.host.records = [_chat('work'), _chat('other')];
      final claim = fixture.manager.claimSiwc('work');
      final selected = await fixture.capture();
      final foreign = await fixture.capture();
      claim.select(selected);
      await claim.fence();
      fixture.host.replies.addAll({
        'managedRead': {
          'observation': 'a' * 32,
          'state': 'ready',
          'payload': storeTestInitial.encode(),
        },
        'managedReleaseObservation': {'done': true},
      });
      Future<SiwcAuth> open(OpenAiSiwcCapture scope, String id) async {
        final selection = scope.retain(scope.select(id));
        final store = selection.openStore(hostId: storeTestHost);
        await selection.release();
        return SiwcAuth.open(store);
      }

      for (final (scope, id) in [(foreign, 'work'), (selected, 'other')]) {
        final owner = await open(scope, id);
        await expectLater(
          claim.publish(owner),
          throwsA(SiwcFailure.staleConfiguration),
        );
        await expectLater(
          owner.bind().acquire(),
          throwsA(SiwcFailure.sessionChanged),
        );
      }
      final owner = await open(selected, 'work');
      _expectResult(await claim.publish(owner), 'applied', 'replaced');
      claim.release();
      await foreign.release();
      await selected.release();
      await _pump();
      expect(fixture.host.captures, hasLength(1));
      final fresh = fixture.host.lastExposures.first.configurationContext;
      expect(_error(await fixture.catalog(fresh)), 'authentication');
      expect(
        fixture.host.payloads('managedRead').last['capture'],
        fixture.host.captures.single,
      );
      expect(
        fixture.host.payloads('managedRead'),
        hasLength(4),
        reason: 'No lazy owner open after publication',
      );
    },
  );

  test(
    'queued control publication inherits a sibling publication fence',
    () async {
      final fixture = _Fixture(
        [_record('key')],
        managedStartup: [_chat('work')],
      );
      fixture.host.records = [_chat('work'), _record('key')];
      final claim = fixture.manager.claimSiwc('work');
      final capture = await fixture.capture();
      claim.select(capture);
      await claim.fence();
      final gate = fixture.host.hold('replace');
      fixture.host.replies['replace'] = {'failure': 'outcomeUnknown'};
      final sibling = fixture.refresh('key');
      await gate.entered.future;
      final pending = claim.publishFailure(SiwcFailure.notConfigured);
      gate.release.complete();
      for (final result in await Future.wait([sibling, pending])) {
        _expectResult(result, 'unavailable', 'publication_outcome_unknown');
      }
      expect(claim.checkLive, throwsA(SiwcFailure.staleConfiguration));
      claim.release();
      expect(
        () => fixture.manager.claimSiwc('work'),
        throwsA(SiwcFailure.staleConfiguration),
      );
      expect(
        fixture.manager.validateSiwcStatus(capture, 'work').recordId,
        'work',
      );
      expect(fixture.host.payloads('replace'), hasLength(1));
      expect(
        _error(await fixture.catalog(fixture.context('work'))),
        'unavailable',
      );
    },
  );

  test(
    'retired control-published route settles its reservation before disposal',
    () async {
      final fixture = _Fixture(
        [_record('key')],
        managedStartup: [_chat('work')],
      );
      await fixture.manager.releaseStartupCreator();
      final issued = DateTime.utc(2030);
      final session = await SiwcTestTokens().session(
        now: issued,
        hostId: storeTestHost,
      );
      final active = SiwcProtectedState(
        hostId: storeTestHost,
        status: SiwcStatus.active,
        registration: session.registration,
        session: session,
        lifecycle: 'af' * 16,
      );
      fixture.host.replies.addAll({
        'managedRead': {
          'observation': 'a' * 32,
          'state': 'ready',
          'payload': active.encode(),
        },
        'managedReleaseObservation': {'done': true},
        'managedBegin': {'reservation': 'c' * 32},
        'managedCommit': {'done': true},
      });
      fixture.host.records = [_chat('work'), _record('key')];
      final first = fixture.manager.claimSiwc('work');
      final capture = await fixture.capture();
      final selection = capture.retain(first.select(capture));
      final exchanged = Completer<Map<String, dynamic>>();
      final oauth = SiwcProviderAuthHttp(() => exchanged.future);
      final owner = await SiwcAuth.open(
        selection.openStore(hostId: storeTestHost),
        now: () => issued.add(const Duration(minutes: 56)),
        http: oauth,
      );
      await selection.release();
      await first.fence();
      _expectResult(await first.publish(owner), 'applied', 'replaced');
      first.release();
      await capture.release();
      final old = fixture.host.lastExposures.first.configurationContext;
      final listing = fixture.catalog(old);
      await oauth.refreshing.future;
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'applied',
        'replaced',
      );
      final second = fixture.manager.claimSiwc('work');
      final current = await fixture.capture();
      second.select(current);
      var settled = false;
      final draining = second.fence().then((_) => settled = true);
      _expectResult(await fixture.refresh('key'), 'applied', 'replaced');
      expect(
        settled,
        isFalse,
        reason: 'the retired revision still owns the reservation',
      );
      expect(fixture.host.payloads('managedAbandon'), isEmpty);
      exchanged.complete({
        'access_token': 'fixture-rotated-access',
        'refresh_token': 'fixture-rotated-renewable',
        'token_type': 'Bearer',
        'expires_in': 3600,
      });
      await draining.timeout(const Duration(seconds: 2));
      expect(_error(await listing), 'unavailable');
      expect(fixture.host.payloads('managedCommit'), hasLength(1));
      expect(fixture.host.payloads('managedAbandon'), isEmpty);
      expect(oauth.refreshes, 1);
      second.release();
      await _pump();
      expect(fixture.manager.drainingRevisionCount, 0);
    },
  );

  test(
    'startup selects exact configuration from each authority and isolates conflicting identities',
    () async {
      final fixture = _Fixture(
        [
          _record('api', name: 'Manual name'),
          _chat('work', name: 'Stale ordinary name'),
          _chat('ordinary-only'),
          _record('conflict'),
          _record('bad-conflict', name: ''),
        ],
        managedStartup: [
          _chat('work', name: 'Managed name'),
          _chat('conflict'),
          _chat('bad-conflict'),
          _chat('bad', extraField: true),
          _record('api', name: 'Ignored name'),
          _record('managed-only-api'),
          _chat('personal'),
        ],
      );
      expect(fixture.manager.initialExposures.map((e) => e.displayName), [
        'Manual name',
        'Manual name',
        'personal',
        'personal',
        'Managed name',
        'Managed name',
      ]);
      _expectPair(fixture.pair('api'), 'api');
      for (final id in ['work', 'personal']) {
        _expectPair(fixture.pair(id), id, siwc: true);
      }
      expect(
        fixture.manager.initialExposures
            .map((e) => e.configurationContext)
            .toSet(),
        hasLength(3),
      );
      expect(
        fixture.rejections,
        containsAll([
          ('conflict', 'openai_record_type_conflict'),
          ('bad-conflict', 'openai_record_type_conflict'),
          ('bad', 'openai_record_invalid_configuration'),
        ]),
      );
      final startup = fixture.host.captures.single;
      await fixture.manager.releaseStartupCreator();
      expect(fixture.host.requests, isEmpty);
      expect(fixture.host.captures, {startup});

      fixture.host.records = [];
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'applied',
        'retired',
      );
      await _pump();
      expect(fixture.host.captures, {startup});
      await fixture.expectRoute(fixture.context('work'), active: false);
      await fixture.expectRoute(fixture.context('personal'));
      _expectResult(
        await fixture.refresh('personal', siwc: true),
        'applied',
        'retired',
      );
      await _pump();
      expect(fixture.host.captures, isEmpty);
      await fixture.expectRoute(fixture.context('api'));
      expect(fixture.host.methods.toSet(), {
        'captureCurrentConfiguration',
        'adoptAdvertised',
        'retire',
        'releaseCapture',
      });
    },
  );

  test(
    'unused startup creator releases only after readiness and cannot create SIWC from ordinary records',
    () async {
      final fixture = _Fixture(
        [_chat('work')],
        managedStartup: [_chat('invalid', extraField: true)],
      );
      expect(fixture.manager.initialExposures, isEmpty);
      expect(fixture.host.methods, isEmpty);
      expect(fixture.host.captures, hasLength(1));
      await fixture.manager.releaseStartupCreator();
      await fixture.manager.releaseStartupCreator();
      expect(fixture.host.methods, ['releaseCapture']);
      expect(fixture.host.captures, isEmpty);
    },
  );

  test(
    'type-bound methods cannot add, switch or delete a different authentication kind',
    () async {
      final fixture = _Fixture(
        [_record('key')],
        managedStartup: [_chat('work')],
      );
      await fixture.manager.releaseStartupCreator();
      fixture.host.records = [
        _record('work'),
        _chat('key'),
        _record('new-key'),
        _chat('new-chat'),
      ];
      for (final (id, siwc) in [
        ('key', true),
        ('work', false),
        ('new-chat', false),
        ('new-key', true),
        ('key', false),
        ('work', true),
      ]) {
        _expectResult(
          await fixture.refresh(id, siwc: siwc),
          'failed',
          'record_type_mismatch',
        );
      }
      fixture.host.records = [];
      _expectResult(
        await fixture.refresh('key', siwc: true),
        'failed',
        'record_type_mismatch',
      );
      _expectResult(
        await fixture.refresh('work'),
        'failed',
        'record_type_mismatch',
      );
      await fixture.expectRoute(fixture.context('work'));
      await fixture.expectRoute(fixture.context('key'));
      expect(fixture.host.methods.toSet(), {
        'captureCurrentConfiguration',
        'releaseCapture',
      });
      expect(fixture.host.captures, hasLength(1));
    },
  );

  test(
    'valid SIWC target survives partial observations; rename replaces only its exact pair',
    () async {
      final fixture = _Fixture([]);
      fixture.host.isComplete = false;
      fixture.host.records = [_chat('work'), _chat('sibling')];
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'applied',
        'added',
      );
      final initial = fixture.host.lastExposures;
      _expectPair(initial, 'work', siwc: true);
      fixture.host.records = [];
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'failed',
        'incomplete_observation',
      );
      fixture.host.records = [_chat('work', extraField: true)];
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'failed',
        'invalid_configuration',
      );
      await fixture.expectRoute(initial.first.configurationContext);
      fixture.host.records = [_chat('work', name: 'Renamed')];
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'applied',
        'replaced',
      );
      _expectPair(fixture.host.lastExposures, 'work', siwc: true);
      final fresh = fixture.host.lastExposures.first;
      expect(fresh.displayName, 'Renamed');
      expect(
        fresh.configurationContext,
        isNot(initial.first.configurationContext),
      );
      await fixture.expectRoute(
        initial.first.configurationContext,
        active: false,
      );
      await fixture.expectRoute(fresh.configurationContext);
      expect(fixture.host.payloads('adoptAdvertised'), isEmpty);
      expect(fixture.manager.activeRevisionCount, 1);
      await fixture.manager.close();
      expect(fixture.host.captures, isEmpty);
      expect(fixture.host.methods.toSet(), {
        'captureCurrentConfiguration',
        'publish',
        'replace',
        'releaseCapture',
      });
    },
  );

  test(
    'SIWC publication rejection preserves exact startup selection; uncertainty drains the admitted candidate',
    () async {
      final state = _HeldState();
      final fixture = _Fixture(
        [_record('sibling')],
        managedStartup: [_chat('work')],
        localState: state,
      );
      await fixture.manager.releaseStartupCreator();
      final startup = fixture.host.captures.single;
      fixture.host.records = [_chat('work', name: 'Replacement')];
      fixture.host.replies['replace'] = {'failure': 'rejected'};
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'failed',
        'publication_rejected',
      );
      await _pump();
      expect(fixture.host.captures, {startup});
      await fixture.expectRoute(fixture.context('work'));

      fixture.host.replies['replace'] = {'failure': 'outcomeUnknown'};
      final publication = fixture.host.hold('replace');
      final refresh = fixture.refresh('work', siwc: true);
      await publication.entered.future;
      final candidate = fixture.host.lastExposures.first.configurationContext;
      final admitted = fixture.catalog(candidate);
      await state.entered.future;
      publication.release.complete();
      final result = await refresh.timeout(const Duration(seconds: 2));
      _expectResult(result, 'unavailable', 'publication_outcome_unknown');
      expect(result['cleanupPending'], true);
      await _pump();
      expect(fixture.host.captures.single, isNot(startup));
      await fixture.expectRoute(candidate, active: false);
      await fixture.expectRoute(fixture.context('work'), active: false);
      await fixture.expectRoute(fixture.context('sibling'));
      _expectResult(
        await fixture.refresh('sibling'),
        'unavailable',
        'publication_outcome_unknown',
      );
      state.fail();
      expect(_error(await admitted), isNotNull);
      await _pump();
      expect(fixture.host.captures, isEmpty);
      expect(fixture.manager.drainingRevisionCount, 0);
      expect(fixture.host.keyReads, isEmpty);
    },
  );

  test(
    'startup shares the eight-capture bound; a confirmed replacement does not wait for an admitted old SIWC catalog',
    () async {
      final state = _HeldState();
      final fixture = _Fixture(
        [],
        managedStartup: [_chat('startup')],
        localState: state,
      );
      await fixture.manager.releaseStartupCreator();
      fixture.host.records = [for (var i = 0; i < 7; i++) _chat('chat-$i')];
      for (var i = 0; i < 6; i++) {
        _expectResult(
          await fixture.refresh('chat-$i', siwc: true),
          'applied',
          'added',
        );
      }
      final old = fixture.host.lastExposures.first.configurationContext;
      final admitted = fixture.catalog(old);
      await state.entered.future;
      final result = await fixture
          .refresh('chat-5', siwc: true)
          .timeout(const Duration(seconds: 2));
      _expectResult(result, 'applied', 'replaced');
      expect(result['cleanupPending'], true);
      expect(fixture.host.captures, hasLength(8));
      _expectResult(
        await fixture.refresh('chat-6', siwc: true),
        'failed',
        'credential_capture_capture_capacity',
      );
      await fixture.expectRoute(old, active: false);
      await fixture.expectRoute(fixture.context('startup'));
      state.fail();
      expect(_error(await admitted), isNotNull);
      await _pump();
      expect(fixture.host.captures, hasLength(7));
      _expectResult(
        await fixture.refresh('chat-6', siwc: true),
        'applied',
        'added',
      );
      expect(fixture.host.maximumCaptures, 8);
      await fixture.manager.close();
      expect(fixture.host.captures, isEmpty);
    },
  );

  test(
    'synchronous SIWC route preparation failure releases the actual candidate',
    () async {
      final fixture = _Fixture([]);
      await fixture.router.close();
      fixture.host.records = [_chat('work')];
      _expectResult(
        await fixture.refresh('work', siwc: true),
        'failed',
        'refresh_failed',
      );
      await _pump();
      expect(fixture.host.methods, [
        'captureCurrentConfiguration',
        'releaseCapture',
      ]);
      expect(fixture.host.captures, isEmpty);
    },
  );

  test('empty startup can publish its first configured pair', () async {
    final fixture = _Fixture([]);
    expect(fixture.manager.initialExposures, isEmpty);
    fixture.host.records = [_record('work')];
    _expectResult(await fixture.refresh('work'), 'applied', 'added');
    expect(fixture.host.methods, ['captureCurrentConfiguration', 'publish']);
    _expectPair(fixture.host.lastExposures, 'work');
    expect(fixture.manager.activeRevisionCount, 1);
    expect(fixture.host.captures, hasLength(1));
    expect(fixture.host.keyReads, isEmpty);
  });

  test('replacements never retire independent constructor routes', () async {
    final fixture = _Fixture([_record('work')]);
    for (var i = 0; i < 12; i++) {
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      for (final context in ['default', openAiChatGptConfigurationContext]) {
        await fixture.expectRoute(context);
        expect((await fixture.catalog(context))['ok'], isTrue);
      }
    }
  });

  test(
    'more than 64 startup accounts adopt only the affected pair lazily',
    () async {
      final fixture = _Fixture([
        for (var i = 0; i < 65; i++) _record('account-$i'),
      ]);
      final initial = fixture.manager.initialExposures;
      expect(initial, hasLength(130));
      expect(fixture.host.requests, isEmpty);
      expect(fixture.host.captures, isEmpty);
      final contexts = <String>{};
      for (var i = 0; i < 65; i++) {
        final pair = fixture.pair('account-$i');
        _expectPair(pair, 'account-$i');
        contexts.add(pair.first.configurationContext);
      }
      expect(contexts, hasLength(65));
      fixture.host.records = [_record('account-17', name: 'Fresh name')];
      _expectResult(await fixture.refresh('account-17'), 'applied', 'replaced');
      expect(fixture.host.methods, [
        'captureCurrentConfiguration',
        'adoptAdvertised',
        'replace',
      ]);
      expect(fixture.host.payloads('adoptAdvertised').single, {
        'exposures': [
          for (final entry in fixture.pair('account-17')) entry.toMap(),
        ],
      });
      final replacement = fixture.host.lastExposures;
      _expectPair(replacement, 'account-17');
      expect(replacement.first.displayName, 'Fresh name');
      expect(contexts, isNot(contains(replacement.first.configurationContext)));
      expect(fixture.manager.activeRevisionCount, 65);
      await fixture.expectRoute(fixture.context('account-17'), active: false);
      await fixture.expectRoute(fixture.context('account-18'));
      expect(fixture.host.keyReads, isEmpty);
    },
  );

  test(
    'refresh captures fresh records without reading keys until routed use',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final httpRequests = <(String, String?)>[];
      final subscription = server.listen((request) async {
        httpRequests.add((
          request.uri.path,
          request.headers.value(HttpHeaders.authorizationHeader),
        ));
        await request.drain<void>();
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'object': 'list',
            'data': [
              {'object': 'model', 'id': 'fresh-model'},
            ],
          }),
        );
        await request.response.close();
      });
      addTearDown(() async {
        await subscription.cancel();
        await server.close(force: true);
      });
      final origin = 'http://${server.address.address}:${server.port}';
      final fixture = _Fixture([
        _record('work', endpoint: '$origin/startup/responses'),
        _record('personal', endpoint: '$origin/personal/responses'),
      ]);
      fixture.host.records = [
        _record('work', name: 'Renamed', endpoint: '$origin/fresh/responses'),
        _record(
          'personal',
          name: 'Not applied',
          endpoint: '$origin/ignored/responses',
        ),
      ];
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      expect(fixture.host.keyReads, isEmpty);
      expect(httpRequests, isEmpty);
      final fresh = fixture.host.lastExposures.first.configurationContext;
      fixture.host.keyResponse = {'secret': _secret};
      for (var i = 0; i < 2; i++) {
        expect((await fixture.catalog(fresh))['ok'], isTrue);
      }
      expect(
        (await fixture.catalog(fixture.context('personal')))['ok'],
        isTrue,
      );
      expect(httpRequests, [
        ('/fresh/models', 'Bearer $_secret'),
        ('/fresh/models', 'Bearer $_secret'),
        ('/personal/models', 'Bearer $_secret'),
      ]);
      final reads = fixture.host.keyReads;
      expect(reads.map((entry) => entry['method']), [
        'readCapturedCredential',
        'readCapturedCredential',
        'readCredential',
      ]);
      final capture = fixture.host.captures.single;
      for (final read in reads.take(2)) {
        expect(read['payload'], {'capture': capture, ..._selectors('work')});
      }
      expect(reads.last['payload'], _selectors('personal'));
      expect(fixture.host.payloads('adoptAdvertised'), hasLength(1));
      // Identical ordinary fields cannot establish unchanged credential authority.
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      expect(fixture.host.keyReads, hasLength(3));
      expect(fixture.host.payloads('adoptAdvertised'), hasLength(1));
      expect(
        fixture.host.lastExposures.first.configurationContext,
        isNot(fresh),
      );
      await fixture.expectRoute(fresh, active: false);
    },
  );

  test(
    'refresh serializes capture and publication, not only final mutation',
    () async {
      final fixture = _Fixture([_record('work'), _record('personal')]);
      final capture = fixture.host.hold('captureCurrentConfiguration');
      final publication = fixture.host.hold('replace');
      final first = fixture.refresh('work');
      await capture.entered.future;
      final second = fixture.refresh('personal');
      await _pump();
      expect(fixture.host.methods, ['captureCurrentConfiguration']);
      capture.release.complete();
      await publication.entered.future;
      expect(fixture.host.methods, [
        'captureCurrentConfiguration',
        'adoptAdvertised',
        'replace',
      ]);
      await _pump();
      expect(
        fixture.host.payloads('captureCurrentConfiguration'),
        hasLength(1),
      );
      publication.release.complete();
      _expectResult(await first, 'applied', 'replaced');
      _expectResult(await second, 'applied', 'replaced');
      expect(fixture.host.methods, [
        'captureCurrentConfiguration',
        'adoptAdvertised',
        'replace',
        'captureCurrentConfiguration',
        'adoptAdvertised',
        'replace',
      ]);
      expect(fixture.host.keyReads, isEmpty);
    },
  );

  test(
    'pre-readiness adoption refusal preserves the healthy startup route',
    () async {
      final fixture = _Fixture([_record('work')]);
      fixture.host.replies['adoptAdvertised'] = {'failure': 'notReady'};
      _expectResult(
        await fixture.refresh('work'),
        'unavailable',
        'publication_not_ready',
      );
      await _pump();
      expect(fixture.host.methods, [
        'captureCurrentConfiguration',
        'adoptAdvertised',
        'releaseCapture',
      ]);
      expect(fixture.manager.activeRevisionCount, 1);
      expect(fixture.host.captures, isEmpty);
      await fixture.expectRoute(fixture.context('work'));
      expect(
        _error(await fixture.catalog(fixture.context('work'))),
        'unavailable',
      );
      expect(fixture.host.keyReads.single['method'], 'readCredential');
      // Only a new explicit refresh retries the rejected adoption.
      fixture.host.replies.remove('adoptAdvertised');
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      expect(fixture.host.payloads('adoptAdvertised'), hasLength(2));
    },
  );

  test('refresh admission is bounded while capture is pending', () async {
    final fixture = _Fixture([_record('work')]);
    final gate = fixture.host.hold('captureCurrentConfiguration');
    final pending = [fixture.refresh('work')];
    await gate.entered.future;
    pending.addAll([for (var i = 1; i < 32; i++) fixture.refresh('work')]);
    _expectResult(
      await fixture.refresh('work'),
      'unavailable',
      'refresh_capacity',
    );
    expect(fixture.host.methods, ['captureCurrentConfiguration']);
    gate.release.complete();
    for (final result in await Future.wait(pending)) {
      _expectResult(result, 'applied', 'replaced');
    }
    await _pump();
    expect(fixture.manager.activeRevisionCount, 1);
    expect(fixture.manager.drainingRevisionCount, 0);
    expect(fixture.host.captures, hasLength(1));
  });

  test(
    'cleanup failure never replaces the primary configuration failure',
    () async {
      final fixture = _Fixture([_record('work')]);
      fixture.host.records = [_record('work', endpoint: 'not-an-endpoint')];
      fixture.host.replies['releaseCapture'] = {'failure': _private};
      final result = await fixture.refresh('work');
      _expectResult(result, 'failed', 'invalid_configuration');
      expect(result['cleanupPending'], isTrue);
      await fixture.expectRoute(fixture.context('work'));
      expect(fixture.host.payloads('adoptAdvertised'), isEmpty);
      expect(fixture.host.keyReads, isEmpty);
    },
  );

  test(
    'malformed IDs and payloads cannot exercise control authority',
    () async {
      final fixture = _Fixture([_record('work')]);
      for (final id in <Object?>[
        null,
        1,
        true,
        {},
        [],
        '',
        'Work',
        'work ',
        'work\n',
        'a/b',
        '../work',
        'work.id',
        'work_id',
        'con',
        'lpt9',
        'a' * 65,
        'work-\u00e9',
      ]) {
        _expectResult(await fixture.refresh(id), 'failed', 'invalid_record_id');
      }
      for (final payload in <Object?>[
        null,
        [],
        'work',
        {},
        {'recordId': 'work', 'endpoint': _endpoint},
        {'recordId': 'work', 'capture': _private},
        {'recordId': 'work', 'secret': _secret},
      ]) {
        final response = await fixture.control({'payload': payload});
        _expectResult(response['payload'], 'failed', 'invalid_request');
      }
      for (final change in <Map<String, Object?>>[
        {'configurationContext': fixture.context('work')},
        {'configurationContext': 'api-key-record:work'},
        {'configurationContext': null},
        {'hostInvocationContext': 'forged-operation'},
        {'hostInvocationContext': null},
        {'method': 'refreshAll'},
      ]) {
        final response = await fixture.control(change);
        _expectResult(response['payload'], 'failed', 'invalid_request');
      }
      final streaming = await fixture.control({'kind': 'streamOpen'});
      expect(streaming['kind'], 'streamFailure');
      expect(_error(streaming), 'invalid_request');
      expect(fixture.host.requests, isEmpty);
      final valid = await fixture.control({});
      expect(valid['kind'], 'response');
      expect(valid['ok'], isTrue);
      _expectResult(valid['payload'], 'applied', 'replaced');
    },
  );

  for (final grants in [(false, true), (true, false), (false, false)]) {
    test('missing grants $grants do not capture or disturb startup', () async {
      final fixture = _Fixture(
        [_record('work')],
        credentials: grants.$1,
        publisher: grants.$2,
      );
      _expectResult(
        await fixture.refresh('work'),
        'unavailable',
        'host_grants_unavailable',
      );
      expect(fixture.host.requests, isEmpty);
      await fixture.expectRoute(fixture.context('work'));
    });
  }

  for (final (failure, code) in [
    ('notAuthorized', 'not_authorized'),
    ('notConfigured', 'not_configured'),
    ('missingLocally', 'missing_locally'),
    ('storageUnavailable', 'storage_unavailable'),
    ('invalidCredentialBinding', 'invalid_credential_binding'),
    ('reconciliationRequired', 'reconciliation_required'),
    ('staleConfiguration', 'stale_configuration'),
    ('generationUnavailable', 'generation_unavailable'),
    ('captureCapacity', 'capture_capacity'),
    ('credentialAccessFailed', 'credential_access_failed'),
  ]) {
    test('capture $failure preserves old route without publication', () async {
      final fixture = _Fixture([_record('work')]);
      fixture.host.replies['captureCurrentConfiguration'] = {
        'failure': failure,
      };
      final unavailable =
          failure == 'notAuthorized' || failure == 'generationUnavailable';
      _expectResult(
        await fixture.refresh('work'),
        unavailable ? 'unavailable' : 'failed',
        'credential_capture_$code',
      );
      expect(fixture.host.methods, ['captureCurrentConfiguration']);
      expect(fixture.host.captures, isEmpty);
      await fixture.expectRoute(fixture.context('work'));
    });
  }

  test(
    'eight retained captures refuse further refresh until admitted work drains',
    () async {
      final fixture = _Fixture([_record('work')]);
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      final pending = <Future<Map<String, Object?>>>[];
      final reads = <_Gate>[];
      for (var i = 0; i < 7; i++) {
        final read = fixture.host.hold('readCapturedCredential');
        reads.add(read);
        pending.add(
          fixture.catalog(
            fixture.host.lastExposures.first.configurationContext,
          ),
        );
        await read.entered.future;
        final result = await fixture.refresh('work');
        _expectResult(result, 'applied', 'replaced');
        expect(result['cleanupPending'], isTrue);
      }
      expect(fixture.manager.drainingRevisionCount, 7);
      expect(fixture.host.captures, hasLength(8));
      final current = fixture.host.lastExposures.first.configurationContext;
      final publications = fixture.host.payloads('replace').length;
      _expectResult(
        await fixture.refresh('work'),
        'failed',
        'credential_capture_capture_capacity',
      );
      expect(fixture.host.payloads('replace'), hasLength(publications));
      await fixture.expectRoute(current);
      for (final read in reads) {
        read.release.complete();
      }
      await Future.wait(pending);
      await _pump();
      expect(fixture.manager.drainingRevisionCount, 0);
      expect(fixture.host.captures, hasLength(1));
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      expect(fixture.host.maximumCaptures, 8);
    },
  );

  for (final (failure, code) in [
    ('capacityExceeded', 'capacity_exceeded'),
    ('rejected', 'rejected'),
  ]) {
    test(
      'publication $failure preserves the old exact route and permits explicit retry',
      () async {
        final fixture = _Fixture([_record('work')]);
        fixture.host.replies['replace'] = {'failure': failure};
        _expectResult(
          await fixture.refresh('work'),
          'failed',
          'publication_$code',
        );
        await _pump();
        final candidate = fixture.host.lastExposures.first.configurationContext;
        await fixture.expectRoute(candidate, active: false);
        await fixture.expectRoute(fixture.context('work'));
        expect(fixture.manager.activeRevisionCount, 1);
        expect(fixture.host.captures, isEmpty);
        expect(fixture.host.payloads('replace'), hasLength(1));
        fixture.host.replies.remove('replace');
        _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
        expect(fixture.host.payloads('adoptAdvertised'), hasLength(1));
        expect(fixture.host.payloads('replace'), hasLength(2));
      },
    );
  }

  test(
    'local publication preflight rejects an oversized name before replacement',
    () async {
      final fixture = _Fixture([_record('work')]);
      fixture.host.records = [_record('work', name: 'n' * 1025)];
      _expectResult(
        await fixture.refresh('work'),
        'failed',
        'publication_invalid_request',
      );
      await _pump();
      expect(fixture.host.payloads('replace'), isEmpty);
      expect(fixture.host.payloads('adoptAdvertised'), hasLength(1));
      expect(fixture.host.captures, isEmpty);
      await fixture.expectRoute(fixture.context('work'));
    },
  );

  test(
    'post-retirement replacementUnavailable fences old and candidate routes',
    () async {
      final fixture = _Fixture([_record('work'), _record('personal')]);
      fixture.host.replies['replace'] = {'failure': 'replacementUnavailable'};
      _expectResult(
        await fixture.refresh('work'),
        'unavailable',
        'publication_replacement_unavailable',
      );
      await _pump();
      await fixture.expectRoute(fixture.context('work'), active: false);
      await fixture.expectRoute(
        fixture.host.lastExposures.first.configurationContext,
        active: false,
      );
      await fixture.expectRoute(fixture.context('personal'));
      expect(fixture.manager.activeRevisionCount, 1);
      expect(fixture.host.captures, isEmpty);
      fixture.host.replies.remove('replace');
      _expectResult(await fixture.refresh('work'), 'applied', 'added');
      expect(fixture.host.payloads('publish'), hasLength(1));
      expect(fixture.host.payloads('replace'), hasLength(1));
    },
  );

  for (final method in ['adoptAdvertised', 'publish', 'replace', 'retire']) {
    test(
      '$method outcomeUnknown never retries automatically or on later refresh',
      () async {
        final fixture = _Fixture(method == 'publish' ? [] : [_record('work')]);
        fixture.host.records = method == 'retire' ? [] : [_record('work')];
        fixture.host.replies[method] = {
          'group': _private,
          'secret': _secret,
          'endpoint': _endpoint,
        };
        _expectResult(
          await fixture.refresh('work'),
          'unavailable',
          'publication_outcome_unknown',
        );
        await _pump();
        final requests = fixture.host.requests.length;
        await _pump();
        expect(fixture.host.requests, hasLength(requests));
        fixture.host.replies.clear();
        for (final id in ['work', 'personal', 'work']) {
          _expectResult(
            await fixture.refresh(id),
            'unavailable',
            'publication_outcome_unknown',
          );
        }
        expect(fixture.host.requests, hasLength(requests));
        expect(fixture.host.captures, isEmpty);
        if (method != 'publish') {
          await fixture.expectRoute(
            fixture.context('work'),
            active: method == 'adoptAdvertised',
          );
        }
      },
    );
  }

  test(
    'unknown acknowledgment fences candidate admission without waiting for its drain',
    () async {
      final fixture = _Fixture([_record('work')]);
      fixture.host.replies['replace'] = {'failure': 'outcomeUnknown'};
      final publication = fixture.host.hold('replace');
      final refreshing = fixture.refresh('work');
      await publication.entered.future;
      final candidate = fixture.host.lastExposures.first.configurationContext;
      final read = fixture.host.hold('readCapturedCredential');
      final admitted = fixture.catalog(candidate);
      await read.entered.future;
      publication.release.complete();
      final result = await refreshing.timeout(const Duration(seconds: 2));
      _expectResult(result, 'unavailable', 'publication_outcome_unknown');
      expect(result['cleanupPending'], isTrue);
      expect(fixture.host.captures, hasLength(1));
      expect(read.release.isCompleted, isFalse);
      await fixture.expectRoute(candidate, active: false);
      await fixture.expectRoute(fixture.context('work'), active: false);
      _expectResult(
        await fixture.refresh('work'),
        'unavailable',
        'publication_outcome_unknown',
      );
      expect(fixture.host.payloads('replace'), hasLength(1));
      read.release.complete();
      expect(_error(await admitted), 'unavailable');
      await _pump();
      expect(fixture.manager.drainingRevisionCount, 0);
      expect(fixture.host.captures, isEmpty);
    },
  );

  test(
    'invalid endpoints and partial absence never imply deletion or default fallback',
    () async {
      final fixture = _Fixture([_record('work')]);
      for (final endpoint in [
        'http://external.invalid/private',
        'https://user:$_secret@host.invalid/responses',
        'https://host.invalid/responses#$_private',
        'https://[invalid',
        '',
      ]) {
        fixture.host.records = [_record('work', endpoint: endpoint)];
        _expectResult(
          await fixture.refresh('work'),
          'failed',
          'invalid_configuration',
        );
        expect(fixture.host.payloads('adoptAdvertised'), isEmpty);
        expect(fixture.host.captures, isEmpty);
        await fixture.expectRoute(fixture.context('work'));
      }
      fixture.host.records = [];
      fixture.host.isComplete = false;
      for (final id in ['work', 'absent']) {
        _expectResult(
          await fixture.refresh(id),
          'failed',
          'incomplete_observation',
        );
      }
      expect(fixture.host.payloads('retire'), isEmpty);
      await fixture.expectRoute(fixture.context('work'));
      fixture.host.isComplete = true;
      _expectResult(await fixture.refresh('work'), 'applied', 'retired');
      await fixture.expectRoute(fixture.context('work'), active: false);
      _expectResult(
        await fixture.refresh('work'),
        'noChange',
        'already_absent',
      );
      expect(fixture.host.payloads('retire'), hasLength(1));
      expect(fixture.manager.activeRevisionCount, 0);
      expect(fixture.host.keyReads, isEmpty);
      expect(fixture.host.captures, isEmpty);
    },
  );

  test(
    'more than eight sequential replacements release exact scopes after route drain',
    () async {
      final fixture = _Fixture([_record('work')]);
      _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
      final contexts = <String>{fixture.context('work')};
      for (var i = 0; i < 12; i++) {
        final old = fixture.host.lastExposures.first.configurationContext;
        expect(contexts.add(old), isTrue);
        final oldCapture = fixture.host.captures.single;
        final read = fixture.host.hold('readCapturedCredential');
        final admitted = fixture.catalog(old);
        await read.entered.future;
        _expectResult(await fixture.refresh('work'), 'applied', 'replaced');
        expect(fixture.manager.drainingRevisionCount, 1);
        expect(fixture.host.captures, hasLength(2));
        expect(fixture.host.captures, contains(oldCapture));
        await fixture.expectRoute(old, active: false);
        await fixture.expectRoute(
          fixture.host.lastExposures.first.configurationContext,
        );
        read.release.complete();
        expect(_error(await admitted), 'unavailable');
        await _pump();
        expect(fixture.manager.drainingRevisionCount, 0);
        expect(fixture.host.captures, hasLength(1));
        expect(fixture.host.captures, isNot(contains(oldCapture)));
        expect(
          fixture.host
              .payloads('releaseCapture')
              .where((payload) => payload['capture'] == oldCapture),
          hasLength(1),
        );
      }
      expect(fixture.host.maximumCaptures, 2);
      expect(fixture.host.payloads('adoptAdvertised'), hasLength(1));
      fixture.host.records = [];
      _expectResult(await fixture.refresh('work'), 'applied', 'retired');
      await _pump();
      expect(fixture.manager.activeRevisionCount, 0);
      expect(fixture.host.captures, isEmpty);
      for (final context in contexts) {
        await fixture.expectRoute(context, active: false);
      }
    },
  );

  for (final method in ['captureCurrentConfiguration', 'adoptAdvertised']) {
    test('shutdown while $method waits settles after mux revocation', () async {
      final fixture = _Fixture([_record('work')]);
      final gate = fixture.host.hold(method);
      final pending = fixture.refresh('work');
      await gate.entered.future;
      final queued = fixture.refresh('work');
      fixture.host.mux.close();
      final closing = fixture.manager.close();
      expect(identical(fixture.manager.close(), closing), isTrue);
      await closing.timeout(const Duration(seconds: 2));
      _expectResult(await pending, 'unavailable', 'shutdown');
      _expectResult(await queued, 'unavailable', 'shutdown');
      expect(gate.release.isCompleted, isFalse);
      expect(fixture.manager.activeRevisionCount, 0);
      expect(fixture.manager.drainingRevisionCount, 0);
      expect(fixture.host.payloads('replace'), isEmpty);
      await fixture.expectRoute(fixture.context('work'), active: false);
      _expectResult(await fixture.refresh('work'), 'unavailable', 'shutdown');
      gate.release.complete();
      await gate.returned.future;
      expect(fixture.manager.activeRevisionCount, 0);
    });
  }
}

Map<String, Object?> _record(String id, {String? name, String? endpoint}) => {
  'collection': 'providers',
  'type': openAiApiKeyProviderId,
  'id': id,
  'values': {'display-name': name ?? id, 'endpoint': ?endpoint},
};

Map<String, Object?> _chat(
  String id, {
  String? name,
  bool extraField = false,
}) => {
  'collection': 'providers',
  'type': _siwc,
  'id': id,
  'values': {'display-name': name ?? id, if (extraField) 'endpoint': _endpoint},
};

Map<String, Object?> _selectors(String id) => {
  'collection': 'providers',
  'recordType': openAiApiKeyProviderId,
  'recordId': id,
  'slot': 'api-key',
};

void _expectPair(
  List<AdeleCapabilityExposure> pair,
  String id, {
  bool siwc = false,
}) {
  expect(pair, hasLength(2));
  expect(pair.map((entry) => entry.serviceId), [
    modelProviderServiceId,
    modelCatalogServiceId,
  ]);
  expect(pair.map((entry) => entry.providerId), [
    siwc ? '$_siwc.$id' : '$openAiApiKeyProviderId.$id',
    siwc ? '$_siwc.model-catalog.$id' : 'dev.adele.openai.model-catalog.$id',
  ]);
  expect(pair.first.configurationContext, matches(r'^dynamic:[0-9]+$'));
  expect(pair.last.configurationContext, pair.first.configurationContext);
  expect(pair.last.association?.providerId, pair.first.providerId);
  expect(pair.last.association?.capabilityId, pair.first.capabilityId);
  expect(
    pair.last.association?.capabilityMajorVersion,
    pair.first.capabilityMajorVersion,
  );
}

void _expectResult(Object? value, String status, String code) {
  expect(value, {
    'status': status,
    'code': code,
    'cleanupPending': isA<bool>(),
  });
  expect(code, matches(r'^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$'));
  final encoded = jsonEncode(value);
  for (final private in [
    _private,
    _secret,
    _endpoint,
    'generation-grant',
    'dynamic:',
    'group',
  ]) {
    expect(encoded, isNot(contains(private)));
  }
  expect(encoded, isNot(matches(r'[0-9a-f]{32}-[0-9a-f]{16}')));
}

String? _error(Map<String, Object?> response) =>
    (response['error'] as Map?)?['code'] as String?;
Future<void> _pump() => Future<void>.delayed(Duration.zero);

final class _Fixture {
  _Fixture(
    List<Map<String, Object?>> startup, {
    List<Map<String, Object?>>? managedStartup,
    BackendLocalStateService? localState,
    bool credentials = true,
    bool publisher = true,
  }) {
    final client = credentials
        ? AdeleCredentialClient(
            hostRequests: host.mux,
            hostInfrastructureContext: 'generation-grant',
          )
        : null;
    host.records = managedStartup ?? startup;
    final managed = managedStartup == null
        ? null
        : client!.takeStartupManagedCapture({
            'hostInfrastructureContext': 'generation-grant',
            'startupManagedCapture': host._respond(
              'captureCurrentConfiguration',
              {},
            ),
          });
    host.records = startup;
    manager = OpenAiConfiguredProviders(
      router: router,
      defaultConfigurationContext: 'default',
      credentials: client,
      publisher: publisher
          ? AdeleCapabilityPublisher(
              hostRequests: host.mux,
              hostInfrastructureContext: 'generation-grant',
            )
          : null,
      localState: localState ?? noDemand,
      startupRecords: AdeleBackendRecords(startup),
      startupManagedCapture: managed,
      onRejected: (id, code) => rejections.add((id, code)),
    );
    addTearDown(() async {
      host.mux.close();
      await manager.close();
      host.releaseGates();
      expect(noDemand.calls, 0);
    });
  }

  final host = _ScriptedHost();
  final noDemand = _NoDemand();
  final rejections = <(String, String)>[];
  final router = AdeleConfigurationContextRouter(
    contexts: {
      for (final context in ['default', openAiChatGptConfigurationContext])
        context: {
          modelCatalogServiceId: ModelCatalogServiceDispatcher(
            _IndependentCatalog(),
          ),
        },
    },
  );
  late final OpenAiConfiguredProviders manager;
  int _requestId = 0;

  Future<OpenAiSiwcCapture> capture() async {
    final scope = OpenAiSiwcCapture(
      await manager.credentials!.captureCurrentConfiguration(),
    );
    addTearDown(scope.release);
    return scope;
  }

  List<AdeleCapabilityExposure> pair(String id) => manager.initialExposures
      .where((entry) => entry.providerId.endsWith('.$id'))
      .toList();
  String context(String id) => pair(id).first.configurationContext;
  Future<Map<String, Object?>> refresh(Object? id, {bool siwc = false}) async =>
      (await control({
            'method': siwc
                ? 'refreshConfiguredSiwcProvider'
                : 'refreshConfiguredProvider',
            'payload': {'recordId': id},
          }))['payload']
          as Map<String, Object?>;

  Future<Map<String, Object?>> control(Map<String, Object?> changes) async {
    final responses = <Map<String, Object?>>[];
    await manager.handleControl({
      'kind': 'request',
      'requestId': ++_requestId,
      'configurationContext': 'default',
      'serviceId': openAiConfigurationServiceId,
      'method': 'refreshConfiguredProvider',
      'payload': {'recordId': 'work'},
      ...changes,
    }, responses.add);
    expect(responses, hasLength(1));
    return responses.single;
  }

  Future<Map<String, Object?>> catalog(
    String context, {
    String method = modelCatalogServiceListModelsId,
  }) async {
    final responses = <Map<String, Object?>>[];
    await router.handle({
      'kind': 'request',
      'requestId': ++_requestId,
      'configurationContext': context,
      'serviceId': modelCatalogServiceId,
      'method': method,
      'payload': <String, Object?>{},
    }, responses.add);
    expect(responses, hasLength(1));
    return responses.single;
  }

  Future<void> expectRoute(String context, {bool active = true}) async {
    expect(
      _error(await catalog(context, method: 'probe')),
      active ? 'unknown_method' : 'configuration_context_unavailable',
    );
  }
}

final class _IndependentCatalog implements ModelCatalogService {
  @override
  Future<ModelCatalogSnapshot> listModels() async =>
      ModelCatalogSnapshot(models: []);
}

final class _NoDemand implements BackendLocalStateService {
  int calls = 0;
  @override
  Future<String> getLocalStateRoot() {
    calls++;
    throw StateError('Unexpected SIWC host identity lookup.');
  }
}

final class _HeldState implements BackendLocalStateService {
  int calls = 0;
  final entered = Completer<void>();
  final _result = Completer<String>();

  @override
  Future<String> getLocalStateRoot() {
    calls++;
    if (!entered.isCompleted) entered.complete();
    return _result.future;
  }

  void fail() =>
      _result.completeError(StateError('Host location unavailable.'));
}

final class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();
  final returned = Completer<void>();
}

// Script only the reverse transport. Credential and publication validation and
// route admission/draining are the real backend implementations.
final class _ScriptedHost {
  _ScriptedHost() {
    mux = AdeleHostRequestMultiplexer(
      send: (request) {
        requests.add(request);
        expect(request['kind'], 'hostRequest');
        expect(request['hostContextKind'], 'infrastructure');
        expect(request['hostContext'], 'generation-grant');
        final method = request['method'] as String;
        final credential =
            method.startsWith('managed') ||
            [
              'captureCurrentConfiguration',
              'releaseCapture',
              'readCredential',
              'readCapturedCredential',
            ].contains(method);
        expect(
          request['serviceId'],
          credential
              ? backendCredentialServiceId
              : backendCapabilityPublicationServiceId,
        );
        final payload = request['payload'] as Map<String, Object?>;
        if (payload['exposures'] != null) {
          lastExposures = adeleDecodeCapabilityPublication(
            payload['exposures'],
          );
        }
        final response = replies.containsKey(method)
            ? replies[method]
            : _respond(method, payload);
        final gate = _gates.remove(method);
        if (gate == null) {
          _reply(request, response);
        } else {
          gate.entered.complete();
          unawaited(
            gate.release.future.then((_) {
              _reply(request, response);
              gate.returned.complete();
            }),
          );
        }
      },
    );
  }

  late final AdeleHostRequestMultiplexer mux;
  final requests = <Map<String, Object?>>[];
  final replies = <String, Object?>{};
  final captures = <String>{};
  final _gates = <String, _Gate>{};
  final _allGates = <_Gate>[];
  List<Map<String, Object?>> records = [];
  List<AdeleCapabilityExposure> lastExposures = [];
  Map<String, Object?> keyResponse = {'failure': 'notConfigured'};
  bool isComplete = true;
  int maximumCaptures = 0;
  int _nextCapture = 0;
  int _nextGroup = 0;

  List<String> get methods => [
    for (final request in requests) request['method'] as String,
  ];
  List<Map<String, Object?>> get keyReads => requests
      .where(
        (request) =>
            request['method'] == 'readCredential' ||
            request['method'] == 'readCapturedCredential',
      )
      .toList();
  List<Map<String, Object?>> payloads(String method) => [
    for (final request in requests)
      if (request['method'] == method)
        request['payload'] as Map<String, Object?>,
  ];

  _Gate hold(String method) {
    expect(_gates, isNot(contains(method)));
    final gate = _Gate();
    _gates[method] = gate;
    _allGates.add(gate);
    return gate;
  }

  void releaseGates() {
    for (final gate in _allGates) {
      if (!gate.release.isCompleted) gate.release.complete();
    }
  }

  Object _respond(String method, Map<String, Object?> payload) {
    switch (method) {
      case 'captureCurrentConfiguration':
        expect(payload, isEmpty);
        if (captures.length == 8) return {'failure': 'captureCapacity'};
        final handle =
            '${'a' * 32}-${(++_nextCapture).toRadixString(16).padLeft(16, '0')}';
        captures.add(handle);
        if (captures.length > maximumCaptures) {
          maximumCaptures = captures.length;
        }
        return {
          'capture': handle,
          'records': records,
          'isComplete': isComplete,
        };
      case 'releaseCapture':
        expect(captures.remove(payload['capture']), isTrue);
        return {'released': true};
      case 'readCredential':
        expect(payload, _selectors(payload['recordId'] as String));
        return keyResponse;
      case 'readCapturedCredential':
        expect(captures, contains(payload['capture']));
        expect(payload, {
          'capture': payload['capture'],
          ..._selectors(payload['recordId'] as String),
        });
        return keyResponse;
      case 'adoptAdvertised':
      case 'publish':
      case 'replace':
        return {
          'group':
              '${'b' * 32}-${(++_nextGroup).toRadixString(16).padLeft(16, '0')}',
        };
      case 'retire':
        return {'retired': true};
      default:
        throw StateError('Unexpected reverse method: $method');
    }
  }

  void _reply(Map<String, Object?> request, Object? response) {
    mux.handleResponse({
      'kind': 'hostResponse',
      'requestId': request['requestId'],
      'ok': true,
      'payload': response,
    });
  }
}
