import 'dart:async';

import 'package:adele_contract/adele_contract.dart';
import 'package:openai_contract/chatgpt_authentication.dart';
import 'package:test/test.dart';

const _wireRecord = {'recordId': 'work-2'};
const _hint = 'registered@example.invalid';
const _wireStatus = {
  'state': 'planAuthorized',
  'planAccess': 'expiredRenewable',
  'remoteCleanup': 'unconfirmed',
  'accountHint': _hint,
};
const _wireResult = {
  'outcome': 'planAuthorized',
  'publication': 'unconfirmed',
  'status': _wireStatus,
};
const _private = '/private/not-for-diagnostics';

void main() {
  final record = ChatGptRecord(recordId: 'work-2');
  const id = 'dev.adele.openai.authentication';

  test(
    'wire sends only a fixed record selector and method-specific intent',
    () async {
      final channel = _Channel(_wireStatus);
      final client = ChatGptAuthenticationServiceClient(channel);
      final status = await client.readStatus(record);
      expect(chatGptAuthenticationServiceId, id);
      expect(channel.method, '$id.readStatus');
      expect(channel.payload, {'record': _wireRecord});
      expect(status.state, ChatGptAuthState.planAuthorized);
      expect(status.planAccess, ChatGptPlanAccess.expiredRenewable);
      expect(status.remoteCleanup, ChatGptRemoteCleanup.unconfirmed);
      expect(status.accountHint, _hint);
      expect(status.toString(), isNot(contains(_hint)));

      expect(ChatGptAuthorizationIntent.values.map((v) => v.name), [
        'initial',
        'reconnect',
        'enablePlan',
        'recover',
      ]);
      expect(ChatGptChangeIntent.values.map((v) => v.name), [
        'reconcile',
        'signOut',
        'recoverSignOut',
        'forget',
        'forgetLocal',
      ]);
      channel.response = _wireResult;
      for (final intent in ChatGptAuthorizationIntent.values) {
        final stream = client.authorize(record, intent);
        expect(channel.opens, intent.index); // No call until subscription.
        final result = await stream.single;
        expect(channel.method, '$id.authorize');
        expect(channel.payload, {'record': _wireRecord, 'intent': intent.name});
        expect(result.outcome, ChatGptOutcome.planAuthorized);
        expect(result.publication, ChatGptPublication.unconfirmed);
        expect(result.status!.accountHint, _hint);
        expect(() => stream.listen((_) {}), throwsStateError);
      }
      for (final intent in ChatGptChangeIntent.values) {
        final result = await client.change(record, intent);
        expect(channel.method, '$id.change');
        expect(channel.payload, {'record': _wireRecord, 'intent': intent.name});
        expect(result.status!.planAccess, ChatGptPlanAccess.expiredRenewable);
      }
    },
  );

  test('cancel reaches just the selected authorization subscription', () async {
    final channel = _Channel(_wireResult)..holdStreams = true;
    final client = ChatGptAuthenticationServiceClient(channel);
    final first = client
        .authorize(record, ChatGptAuthorizationIntent.initial)
        .listen((_) => fail('cancelled attempt emitted'));
    final second = client
        .authorize(record, ChatGptAuthorizationIntent.recover)
        .single;
    await first.cancel();
    expect(channel.cancellations, [0]);
    channel.pending[1].add(_wireResult);
    await channel.pending[1].close();
    expect((await second).publication, ChatGptPublication.unconfirmed);
    await channel.pending[0].close();
  });

  test(
    'dispatch rejects alternate selectors, wrong kinds and malformed intents before invocation',
    () async {
      final service = _FailingService();
      final dispatcher = ChatGptAuthenticationServiceDispatcher(service);
      addTearDown(dispatcher.close);
      for (final (method, stream, intent) in [
        (chatGptAuthenticationServiceReadStatusId, false, null),
        (chatGptAuthenticationServiceAuthorizeId, true, 'initial'),
        (chatGptAuthenticationServiceChangeId, false, 'reconcile'),
      ]) {
        final previousCalls = service.calls;
        final payload = <String, Object?>{
          'record': _wireRecord,
          'intent': ?intent,
        };
        final command = {
          'kind': stream ? 'streamOpen' : 'request',
          'requestId': 1,
          'method': method,
          'payload': payload,
        };
        for (final invalid in <Map<Object?, Object?>>[
          for (final malformed in [
            null,
            _private,
            0,
            <String, Object?>{},
            {'id': 'work-2'},
            {..._wireRecord, _private: 'junk'},
            for (final invalidId in [
              null,
              false,
              <Object?>[],
              '',
              ' work',
              'UPPER',
              'aux',
              'lpt1',
              'work--2',
              'x' * 65,
              _private,
              'dev.adele.openai.siwc.work',
            ])
              {'recordId': invalidId},
          ])
            {
              ...command,
              'payload': {...payload, 'record': malformed},
            },
          for (final field in [
            'configurationContext',
            'hostInvocationContext',
            'captureId',
            'slot',
            'token',
            'accountHint',
            _private,
          ])
            {
              ...command,
              'payload': {...payload, field: _private},
            },
          {...command, _private: _private},
          {
            ...command,
            'payload': {...payload}..remove('record'),
          },
          if (intent != null) ...[
            {
              ...command,
              'payload': {...payload}..remove('intent'),
            },
            for (final wrong in [
              null,
              1,
              true,
              _private,
              stream ? 'reconcile' : 'recover',
            ])
              {
                ...command,
                'payload': {...payload, 'intent': wrong},
              },
          ] else
            {
              ...command,
              'payload': {...payload, 'intent': 'initial'},
            },
        ]) {
          final replies = <Map<String, Object?>>[];
          await dispatcher.handle(invalid, replies.add);
          final error = replies.single['error']! as Map;
          expect(error['code'], 'invalid_request');
          expect(error['details'], isEmpty);
          expect(error.toString(), isNot(contains(_private)));
          expect(error.toString().length, lessThan(256));
        }
        final replies = <Map<String, Object?>>[];
        await dispatcher.handle({
          ...command,
          'kind': stream ? 'request' : 'streamOpen',
        }, replies.add);
        expect((replies.single['error']! as Map)['code'], 'wrong_method_kind');
        expect(service.calls, previousCalls);

        // A correctly shaped request reaches the service. Its exception must
        // not become a protocol diagnostic or raw failure details.
        replies.clear();
        await dispatcher.handle(command, replies.add);
        final failure = replies.single['error']! as Map;
        expect(failure['code'], 'internal_error');
        expect(failure['details'], isEmpty);
        expect(failure.toString(), isNot(contains(_private)));
        expect(service.calls, previousCalls + 1);
      }
      expect(ChatGptRecord(recordId: 'x' * 64).recordId.length, 64);
      expect(
        () => ChatGptRecord(recordId: _private),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'sanitized',
            isNot(contains(_private)),
          ),
        ),
      );
    },
  );

  test(
    'results reject wrong shapes, unknown enum names and contradictory plan status',
    () async {
      final channel = _Channel(null);
      final client = ChatGptAuthenticationServiceClient(channel);
      final invalidStatus = [
        null,
        _private,
        for (final key in _wireStatus.keys) {..._wireStatus}..remove(key),
        for (final key in _wireStatus.keys) ...[
          {..._wireStatus, key: _private},
          {..._wireStatus, key: true},
        ],
        {..._wireStatus, _private: _private},
        {..._wireStatus, 'planAccess': 'notApplicable'},
        {..._wireStatus, 'state': 'identityOnly'},
        for (final hint in [
          '@example.invalid',
          'missing-domain@',
          'a@b@c',
          '${'a' * 253}@b',
          'invalid\u202e@example.invalid',
          'invalid@ example.invalid',
          'invalid@example.invalid\n',
        ])
          {..._wireStatus, 'accountHint': hint},
        for (final state in ChatGptAuthState.values)
          if (state != ChatGptAuthState.identityOnly &&
              state != ChatGptAuthState.planAuthorized)
            {
              ..._wireStatus,
              'state': state.name,
              'planAccess': 'notApplicable',
            },
      ];
      final failsSafely = throwsA(
        isA<AdeleProtocolException>().having(
          (e) => e.toString(),
          'diagnosis',
          allOf(isNot(contains(_private)), isNot(contains(_hint))),
        ),
      );
      for (final invalid in invalidStatus) {
        channel.response = invalid;
        await expectLater(client.readStatus(record), failsSafely);
      }
      for (final invalid in [
        null,
        <Object?>[],
        for (final key in _wireResult.keys) {..._wireResult}..remove(key),
        {..._wireResult, _private: _private},
        {..._wireResult, 'outcome': _private},
        {..._wireResult, 'publication': _private},
        for (final status in invalidStatus.where((s) => s != null))
          {..._wireResult, 'status': status},
      ]) {
        channel.response = invalid;
        await expectLater(
          client.change(record, ChatGptChangeIntent.signOut),
          failsSafely,
        );
        await expectLater(
          client.authorize(record, ChatGptAuthorizationIntent.initial).single,
          failsSafely,
        );
      }
    },
  );

  test(
    'known authentication settlement is independent of route publication',
    () async {
      final channel = _Channel(null);
      final client = ChatGptAuthenticationServiceClient(channel);
      for (final publication in ChatGptPublication.values) {
        channel.response = {
          'outcome': 'signedOutUnconfirmed',
          'publication': publication.name,
          'status': {
            'state': 'signedOut',
            'planAccess': 'notApplicable',
            'remoteCleanup': 'unconfirmed',
            'accountHint': null,
          },
        };
        final result = await client.change(record, ChatGptChangeIntent.signOut);
        expect(result.outcome, ChatGptOutcome.signedOutUnconfirmed);
        expect(result.publication, publication);
        expect(result.status!.state, ChatGptAuthState.signedOut);
        expect(result.status!.accountHint, isNull);
      }
      channel.response = {
        'outcome': 'settlementUnconfirmed',
        'publication': 'notAttempted',
        'status': null,
      };
      expect(
        (await client.change(record, ChatGptChangeIntent.forget)).status,
        isNull,
      );
    },
  );
}

final class _Channel implements AdeleStreamChannel {
  _Channel(this.response);
  Object? response;
  String? method;
  Map<String, Object?>? payload;
  int opens = 0;
  bool holdStreams = false;
  final pending = <StreamController<Object?>>[];
  final cancellations = <int>[];

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    this.method = method;
    this.payload = payload;
    return response;
  }

  @override
  Stream<Object?> stream(String method, Map<String, Object?> payload) {
    this.method = method;
    this.payload = payload;
    opens++;
    if (!holdStreams) return Stream.value(response);
    final index = pending.length;
    final controller = StreamController<Object?>(
      onCancel: () => cancellations.add(index),
    );
    pending.add(controller);
    return controller.stream;
  }
}

final class _FailingService implements ChatGptAuthenticationService {
  int calls = 0;
  Never _fail() {
    calls++;
    throw StateError(_private);
  }

  @override
  Future<ChatGptStatus> readStatus(ChatGptRecord record) => _fail();
  @override
  Stream<ChatGptResult> authorize(
    ChatGptRecord record,
    ChatGptAuthorizationIntent intent,
  ) => _fail();
  @override
  Future<ChatGptResult> change(
    ChatGptRecord record,
    ChatGptChangeIntent intent,
  ) => _fail();
}
