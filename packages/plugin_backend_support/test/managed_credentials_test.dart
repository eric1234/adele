import 'dart:async';

import 'package:adele_plugin_backend_support/adele_plugin_backend_support.dart';
import 'package:test/test.dart';

const _capture = '0123456789abcdef0123456789abcdef-0000000000000001';
const _otherCapture = '0123456789abcdef0123456789abcdef-0000000000000002';
const _observation = 'a123456789abcdef0123456789abcdef';
const _reservation = 'b123456789abcdef0123456789abcdef';
const _marker = 'private-synthetic-marker';
const _selector = {
  'capture': _capture,
  'collection': 'providers',
  'recordType': 'dev.example.provider',
  'recordId': 'work',
  'slot': 'authentication',
};

typedef _Kind = AdeleManagedCredentialFailureKind;

Matcher _failure(_Kind kind) => isA<AdeleManagedCredentialFailure>()
    .having((e) => e.kind, 'kind', kind)
    .having(
      (e) => e.toString(),
      'diagnostic',
      'Managed credential access failed (${kind.name}).',
    );

void main() {
  late AdeleHostRequestMultiplexer host;
  late AdeleCredentialClient client;
  late AdeleCredentialCapture capture;
  late AdeleManagedCredential selection;
  late List<Map<String, Object?>> sent;
  Completer<void>? releaseRequested;

  void reply(Object? value, {Object? requestId}) => host.handleResponse({
    'kind': 'hostResponse',
    'requestId': requestId ?? sent.last['requestId'],
    'ok': true,
    'payload': value,
  });
  void expectCall(String method, [Map<String, Object?> extra = const {}]) {
    expect(sent.last, {
      'kind': 'hostRequest',
      'requestId': sent.length - 1,
      'hostContextKind': 'infrastructure',
      'hostContext': 'generation',
      'serviceId': 'adele.credentials',
      'method': method,
      'payload': {..._selector, ...extra},
    });
  }

  Future<AdeleCredentialCapture> captureAs(String handle) {
    final result = client.captureCurrentConfiguration();
    reply({'capture': handle, 'records': <Object?>[], 'isComplete': true});
    return result;
  }

  AdeleManagedCredential select(AdeleCredentialCapture scope) =>
      scope.managedCredential(
        collection: _selector['collection']!,
        recordType: _selector['recordType']!,
        recordId: _selector['recordId']!,
        slot: _selector['slot']!,
      );
  Future<AdeleManagedObservation> observe(
    String state, {
    String? payload,
    bool reconcile = false,
  }) {
    final result = reconcile ? selection.reconcile() : selection.read();
    expectCall(reconcile ? 'managedReconcile' : 'managedRead');
    final body = {
      'state': state,
      'observation': _observation,
      'payload': ?payload,
    };
    reply(body);
    body.clear(); // The multiplexer snapshots before any async publication.
    return result;
  }

  Future<AdeleManagedReady> ready() async =>
      await observe('ready', payload: _marker) as AdeleManagedReady;
  Future<AdeleManagedMutationReservation> begin(AdeleManagedReady ready) {
    final pending = ready.beginMutation();
    expectCall('managedBegin', {'observation': _observation});
    reply({'reservation': _reservation});
    return pending;
  }

  Future<void> ack(
    Future<void> result,
    String method,
    Map<String, Object?> fields,
  ) {
    expectCall(method, fields);
    reply({'done': true});
    return result;
  }

  setUp(() async {
    sent = [];
    releaseRequested = null;
    host = AdeleHostRequestMultiplexer(
      send: (message) {
        sent.add(message);
        if (message['method'] == 'releaseCapture') {
          if (releaseRequested case final gate?) {
            gate.complete();
          } else {
            reply({'released': true});
          }
        }
      },
    );
    client = AdeleCredentialClient(
      hostRequests: host,
      hostInfrastructureContext: 'generation',
    );
    capture = await captureAs(_capture);
    selection = select(capture);
  });
  tearDown(() => host.close());

  test(
    'no-association and confirmed missing evidence have distinct operations',
    () async {
      final absent =
          await observe('notConfigured') as AdeleManagedNotConfigured;
      await ack(absent.attach(_marker), 'managedAttach', {
        'observation': _observation,
        'payload': _marker,
      });
      final missing =
          await observe('missingLocally', reconcile: true)
              as AdeleManagedMissingLocally;
      await ack(missing.establish(_marker), 'managedEstablish', {
        'observation': _observation,
        'payload': _marker,
      });
      await ack(missing.forget(), 'managedForget', {
        'observation': _observation,
      });
      for (final dynamic observation in [absent, missing]) {
        expect(() => observation.payload, throwsNoSuchMethodError);
        expect(() => observation.beginMutation(), throwsNoSuchMethodError);
      }
    },
  );

  test('ready payload is deliberate and settlement is one-use', () async {
    final observed = await ready();
    expect(observed.payload.reveal(), _marker);
    final admitted = await begin(observed);
    final releasing = observed.release();
    expect(identical(observed.release(), releasing), isTrue);
    await ack(releasing, 'managedReleaseObservation', {
      'observation': _observation,
    });
    final before = sent.length;
    await expectLater(
      observed.beginMutation(),
      throwsA(_failure(_Kind.staleObservation)),
    );
    expect(sent, hasLength(before));

    // Releasing evidence doesn't retire a reservation already admitted from it.
    final committing = admitted.commit(_marker);
    await expectLater(
      admitted.abandon(),
      throwsA(_failure(_Kind.retiredReservation)),
    );
    await ack(committing, 'managedCommit', {
      'reservation': _reservation,
      'payload': _marker,
    });
    final other = await ready();
    await ack(
      (await begin(other)).confirmNoEffect(),
      'managedConfirmNoEffect',
      {'reservation': _reservation},
    );
    await ack((await begin(other)).abandon(), 'managedAbandon', {
      'reservation': _reservation,
    });
    await ack(other.forget(), 'managedForget', {'observation': _observation});
    for (final value in [selection, observed, observed.payload, admitted]) {
      for (final data in [_marker, _observation, _reservation, _capture]) {
        expect(value.toString(), isNot(contains(data)));
      }
    }
    for (final dynamic opaque in [observed, admitted]) {
      expect(() => opaque.revision, throwsNoSuchMethodError);
      expect(() => opaque.reference, throwsNoSuchMethodError);
      expect(() => opaque.handle, throwsNoSuchMethodError);
      expect(() => opaque.envelope, throwsNoSuchMethodError);
      expect(() => opaque.channel, throwsNoSuchMethodError);
    }
  });

  test(
    'only exclusive recovery reveals retained contents; no no-effect operation',
    () async {
      final interrupted =
          await observe('interrupted', reconcile: true)
              as AdeleManagedInterrupted;
      expect(() => (interrupted as dynamic).payload, throwsNoSuchMethodError);
      expect(
        () => (interrupted as dynamic).beginMutation(),
        throwsNoSuchMethodError,
      );
      final result = interrupted.beginRecovery();
      expectCall('managedBeginRecovery', {'observation': _observation});
      reply({'reservation': _reservation, 'payload': _marker});
      final recovery = await result;
      expect(recovery.payload.reveal(), _marker);
      expect(recovery.toString(), isNot(contains(_marker)));
      expect(recovery.payload.toString(), isNot(contains(_marker)));
      expect(
        () => (recovery as dynamic).confirmNoEffect(),
        throwsNoSuchMethodError,
      );
      await ack(recovery.commit('replacement'), 'managedCommit', {
        'reservation': _reservation,
        'payload': 'replacement',
      });
      await ack(interrupted.forget(), 'managedForget', {
        'observation': _observation,
      });
    },
  );

  test('bounded R1 selectors fail locally without disclosing input', () {
    bool valid({
      Object? collection = 'providers',
      Object? type = 'dev.example.type',
      Object? id = 'work',
      Object? slot = 'auth',
    }) => adeleValidManagedCredentialSelector(
      collection: collection,
      recordType: type,
      recordId: id,
      slot: slot,
    );
    expect(
      valid(
        collection: 'a' * 64,
        type: 'a.${'b' * 254}',
        id: 'b' * 64,
        slot: 'c' * 64,
      ),
      isTrue,
    );
    expect(valid(slot: 'con'), isTrue); // Slot ids are not filenames.
    for (final value in [42, '', 'X', 'a--b', 'a\n', '../$_marker', 'a' * 65]) {
      expect(valid(collection: value), isFalse);
      expect(valid(id: value), isFalse);
      expect(valid(slot: value), isFalse);
    }
    for (final value in ['com1', 'lpt9', 'nul', 'aux']) {
      expect(valid(collection: value), isFalse);
      expect(valid(id: value), isFalse);
    }
    for (final value in [
      null,
      '',
      'bare',
      'a.b\n',
      'a..b',
      'a.b-',
      'a.${'b' * 255}',
    ]) {
      expect(valid(type: value), isFalse);
    }
    expect(
      () => capture.managedCredential(
        collection: '../$_marker',
        recordType: 'a.b',
        recordId: 'work',
        slot: 'x',
      ),
      throwsA(_failure(_Kind.notAuthorized)),
    );
    expect(sent, hasLength(1));
  });

  final invalidHandles = [
    null,
    7,
    <String, Object?>{},
    '',
    _capture,
    'a' * 31,
    '${'a' * 31}\n',
    '${'a' * 31}g',
    _observation.toUpperCase(),
    'a' * 33,
  ];
  final invalidText = [
    '',
    'a\u0000b',
    '\ud800',
    '\udfff',
    '\ud800x',
    '\ud800\ud800',
    'a' * 65537,
    '\u00e9' * 32769,
    '\u{1f600}' * 16385,
  ];

  test('handles are exact lower hex and independent of capture grammar', () {
    for (final handle in invalidHandles) {
      expect(adeleValidManagedCredentialHandle(handle), isFalse);
    }
    for (final handle in [_observation, _reservation, '0' * 32]) {
      expect(adeleValidManagedCredentialHandle(handle), isTrue);
    }
  });
  test(
    'strict payload validation rejects locally before spending reservation',
    () async {
      final reservation = await begin(await ready());
      for (final value in [null, 0, false, <Object?>[], ...invalidText]) {
        expect(adeleValidManagedCredentialPayload(value), isFalse);
        if (value is String) {
          await expectLater(
            reservation.commit(value),
            throwsA(_failure(_Kind.invalidPayload)),
          );
        }
      }
      expect(sent, hasLength(3));
      for (final valid in [
        ' ',
        '\u00e9' * 32768,
        '\u{1f600}' * 16384,
        '${'a' * 65532}\u{1f600}',
      ]) {
        expect(adeleValidManagedCredentialPayload(valid), isTrue);
        expect(
          (await observe('ready', payload: valid) as AdeleManagedReady).payload
              .reveal(),
          valid,
        );
      }
      final exact = 'a' * 65536;
      await ack(reservation.commit(exact), 'managedCommit', {
        'reservation': _reservation,
        'payload': exact,
      });
    },
  );

  test(
    'all fixed semantic failures retained; never publish protected host details',
    () async {
      final present = await ready();
      for (final kind in _Kind.values) {
        final result = present.forget();
        reply({'failure': kind.name});
        await expectLater(result, throwsA(_failure(kind)));
      }
      for (final payload in [
        null,
        <String, Object?>{},
        {'done': false},
        {'done': 1},
        {'done': 'true'},
        {'done': true, 'value': _marker},
        {'failure': _marker},
        {'failure': 'busy', 'message': _marker},
        {'done': true, 'failure': 'missingLocally'},
      ]) {
        final result = present.forget();
        reply(payload);
        await expectLater(
          result,
          throwsA(_failure(_Kind.credentialAccessFailed)),
        );
      }
    },
  );

  test(
    'rejects wrong/extra observation fields and malformed protected text',
    () async {
      for (final payload in [
        for (final value in invalidHandles)
          {'state': 'notConfigured', 'observation': value},
        for (final value in [null, 42, <String, Object?>{}, ...invalidText])
          {'state': 'ready', 'observation': _observation, 'payload': value},
        {'state': 'ready', 'observation': _observation},
        for (final state in ['notConfigured', 'missingLocally', 'interrupted'])
          {'state': state, 'observation': _observation, 'payload': _marker},
        {
          'state': 'ready',
          'observation': _observation,
          'payload': _marker,
          'revision': _marker,
        },
        {'state': 'unknown', 'observation': _observation},
        {'state': 'interrupted', 'reference': _marker},
        {'failure': 'busy', 'details': _marker},
        {'failure': _marker},
      ]) {
        final fresh = select(await captureAs(_capture));
        final pending = fresh.read();
        reply(payload);
        await expectLater(
          pending,
          throwsA(_failure(_Kind.credentialAccessFailed)),
        );
        expect(sent.last['method'], 'releaseCapture');
        expect(sent.last['payload'], {'capture': _capture});
        await expectLater(
          fresh.read(),
          throwsA(_failure(_Kind.staleConfiguration)),
        );
      }
    },
  );

  for (final recovery in [false, true]) {
    test(
      'malformed ${recovery ? 'recovery' : 'mutation'} admission retires entire capture',
      () async {
        for (final malformed in [
          null,
          <String, Object?>{},
          {'reservation': _capture},
          {'observation': _reservation},
          for (final value in invalidHandles)
            {'reservation': value, if (recovery) 'payload': _marker},
          if (recovery) {'reservation': _reservation},
          if (recovery) {'reservation': _reservation, 'payload': '\ud800'},
          if (!recovery) {'reservation': _reservation, 'payload': _marker},
          {
            'reservation': _reservation,
            if (recovery) 'payload': _marker,
            'reference': _marker,
          },
          {'failure': _marker},
          {'failure': 'busy', 'details': _marker},
        ]) {
          capture = await captureAs(_capture);
          selection = select(capture);
          final pending = recovery
              ? (await observe('interrupted') as AdeleManagedInterrupted)
                    .beginRecovery()
              : (await ready()).beginMutation();
          final before = sent.length;
          reply(malformed);
          await expectLater(
            pending,
            throwsA(_failure(_Kind.credentialAccessFailed)),
          );
          expect(sent, hasLength(before + 1));
          expect(sent.last['method'], 'releaseCapture');
          expect(sent.last['payload'], {'capture': _capture});
          await capture
              .release(); // Joins the same cleanup, never retries admission.
          expect(sent, hasLength(before + 1));
        }
      },
    );
  }

  test(
    'uncertain transport admission waits for scope retirement, not no-effect',
    () async {
      final sibling = select(await captureAs(_otherCapture));
      final evidence = await ready();
      final release = releaseRequested = Completer<void>();
      final pending = evidence.beginMutation();
      var settled = false;
      final check = expectLater(
        pending,
        throwsA(_failure(_Kind.credentialAccessFailed)),
      ).then((_) => settled = true);
      host.handleResponse({
        'kind': 'hostResponse',
        'requestId': sent.last['requestId'],
        'ok': false,
        'error': {
          'code': _marker,
          'message': _marker,
          'details': {'value': _marker},
        },
      });
      await release.future;
      expect(settled, isFalse);
      expect(sent.last['method'], 'releaseCapture');
      expect(sent.last['payload'], {'capture': _capture});
      await expectLater(
        selection.read(),
        throwsA(_failure(_Kind.staleConfiguration)),
      );
      reply({'released': true});
      await check;
      final next = sibling.read();
      expectCall('managedRead', {'capture': _otherCapture});
      reply({'state': 'interrupted', 'observation': _observation});
      expect(await next, isA<AdeleManagedInterrupted>());
    },
  );

  test(
    'malformed outer success and lost settlement ack release known scope',
    () async {
      final reservation = await begin(await ready());
      final pending = reservation.commit(_marker);
      host.handleResponse({
        'kind': 'hostResponse',
        'requestId': sent.last['requestId'],
        'ok': true,
        'payload': {'done': true},
        'extra': _marker,
      });
      await expectLater(
        pending,
        throwsA(_failure(_Kind.credentialAccessFailed)),
      );
      expect(sent.last['method'], 'releaseCapture');
      expect(sent.last['payload'], {'capture': _capture});
      expect(
        sent.where((m) => m['method'] == 'managedConfirmNoEffect'),
        isEmpty,
      );
    },
  );

  test(
    'admission refusal is not storage uncertainty or a mandatory recapture',
    () async {
      final evidence = await ready();
      for (final kind in [
        _Kind.busy,
        _Kind.staleObservation,
        _Kind.invalidCredentialBinding,
        _Kind.recoveryRequired,
      ]) {
        final pending = evidence.beginMutation();
        reply({'failure': kind.name});
        await expectLater(pending, throwsA(_failure(kind)));
        expect(sent.last['method'], 'managedBegin');
      }
    },
  );

  test(
    'release fences late reservation authority even after transport success',
    () async {
      final observed = await ready();
      final pending = observed.beginMutation();
      reply({'reservation': _reservation});
      final releasing = capture.release();
      await expectLater(pending, throwsA(_failure(_Kind.staleConfiguration)));
      await releasing;
      final before = sent.length;
      expect(
        () => select(capture),
        throwsA(_failure(_Kind.staleConfiguration)),
      );
      await expectLater(
        observed.beginMutation(),
        throwsA(_failure(_Kind.staleConfiguration)),
      );
      await observed.release();
      expect(sent, hasLength(before));
    },
  );

  test(
    'outstanding bound spans selectors and never blocks capture retirement',
    () async {
      final calls = <Future<void>>[];
      final ids = <Object?>[];
      for (
        var i = 0;
        i < AdeleManagedCredential.maxConcurrentRequestsPerCapture;
        i++
      ) {
        final pending = select(capture).read();
        ids.add(sent.last['requestId']);
        calls.add(
          expectLater(pending, throwsA(_failure(_Kind.staleConfiguration))),
        );
      }
      await expectLater(selection.read(), throwsA(_failure(_Kind.busy)));
      expect(sent, hasLength(ids.length + 1));
      await capture.release();
      for (final id in ids) {
        reply({
          'state': 'ready',
          'payload': _marker,
          'observation': _observation,
        }, requestId: id);
      }
      await Future.wait(calls);
    },
  );
}
