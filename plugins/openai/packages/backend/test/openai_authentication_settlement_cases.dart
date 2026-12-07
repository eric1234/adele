part of 'openai_authentication_controls_test.dart';

void _settlementCases() {
  group('control settlement', () {
    late SiwcProtectedState active;
    setUpAll(() async {
      final session = await SiwcTestTokens().session(
        now: DateTime.utc(2026, 12),
        hostId: storeTestHost,
      );
      active = SiwcProtectedState(
        hostId: storeTestHost,
        status: SiwcStatus.active,
        registration: session.registration,
        session: session,
        lifecycle: 'fd' * 16,
      );
    });

    test(
      'only the active registration email crosses the status wire',
      () async {
        final f = await _Fixture.open();
        final dispatcher = ChatGptAuthenticationServiceDispatcher(f.controls);
        addTearDown(dispatcher.close);
        final hint = active.registration!.email!;
        for (final (stored, state) in [
          (SiwcStatus.active, ChatGptAuthState.planAuthorized),
          (SiwcStatus.signedOut, ChatGptAuthState.signedOut),
          (
            SiwcStatus.reauthorizationRequired,
            ChatGptAuthState.reauthorizationRequired,
          ),
          (SiwcStatus.invalidClient, ChatGptAuthState.invalidClient),
        ]) {
          final connected = stored == SiwcStatus.active;
          final contents = connected
              ? active
              : SiwcProtectedState(
                  hostId: storeTestHost,
                  status: stored,
                  registration: active.registration,
                );
          f.peer.payload = contents.encode();
          final replies = <Map<String, Object?>>[];
          await dispatcher.handle({
            'kind': 'request',
            'requestId': 1,
            'method': chatGptAuthenticationServiceReadStatusId,
            'payload': {
              'record': {'recordId': 'work'},
            },
          }, replies.add);
          expect(replies.single['payload'], {
            'state': state.name,
            'planAccess': connected ? 'eligibleRenewable' : 'notApplicable',
            'remoteCleanup': 'noneKnown',
            'accountHint': connected ? hint : null,
          });
        }
        expect(f.peer.calls.toString(), isNot(contains(hint)));
        expect(f.peer.records.toString(), isNot(contains(hint)));
        f.expectReadOnly();
      },
    );

    for (final interrupted in [false, true]) {
      test('local-only Forget: ${interrupted ? 'interrupted' : 'invalid'} '
          'contents are not opened for recovery', () async {
        final f = await _Fixture.open();
        f.peer.state = interrupted ? 'interrupted' : 'ready';
        f.peer.payload = interrupted ? active.encode() : '{invalid-fixture';
        final observed = interrupted
            ? ChatGptAuthState.interrupted
            : ChatGptAuthState.invalidStoredState;
        final status = await f.status();
        expect(status.state, observed);
        expect(status.accountHint, isNull);
        final refused = await f.change(ChatGptChangeIntent.forget);
        expect(
          refused.outcome,
          interrupted
              ? ChatGptOutcome.recoveryRequired
              : ChatGptOutcome.invalidStoredState,
        );
        expect(f.payloads('managedForget'), isEmpty);

        final start = f.peer.calls.length;
        final removed = await f.change(ChatGptChangeIntent.forgetLocal);
        expect(removed.outcome, ChatGptOutcome.forgottenLocally);
        expect(removed.publication, ChatGptPublication.applied);
        expect(removed.status?.state, ChatGptAuthState.notConfigured);
        final calls = f.peer.calls.skip(start).toList();
        final conditional = calls.indexWhere(
          (c) => c['method'] == 'managedForget',
        );
        expect(conditional, greaterThanOrEqualTo(0));
        final before = calls
            .take(conditional)
            .where((c) => c['method'] == 'managedRead');
        // Only one observation can select and authorize this removal. A fresh
        // read after checking the precondition could detach a replacement.
        expect(before.length, 1);
        final removal = f.payloads('managedForget').single;
        final capture = removal['capture'];
        expect((before.single['payload'] as Map)['capture'] == capture, isTrue);
        expect(
          f
              .payloads('managedReleaseObservation')
              .any(
                (p) =>
                    p['capture'] == capture &&
                    p['observation'] == removal['observation'],
              ),
          isTrue,
        );
        expect(
          calls.skip(conditional + 1).map((c) => c['method']),
          contains('captureCurrentConfiguration'),
        );
        expect((await f.status()).state, ChatGptAuthState.notConfigured);
        expect(f.peer.methods, isNot(contains('managedBeginRecovery')));
        expect(f.peer.methods, isNot(contains('managedBegin')));
        expect(f.http.revocations, 0);
        expect(f.browser.calls, 0);
      });
    }

    test('local-only Forget never bypasses host envelope validation', () async {
      final f = await _Fixture.open();
      f.peer.overrides['managedRead'] = () => {
        'failure': 'invalidCredentialBinding',
      };
      final result = await f.change(ChatGptChangeIntent.forgetLocal);
      expect(result.outcome, ChatGptOutcome.invalidStoredState);
      expect(result.publication, ChatGptPublication.notAttempted);
      expect(f.payloads('managedForget'), isEmpty);
      expect(f.payloads('managedBeginRecovery'), isEmpty);
      expect(f.payloads('replace'), isEmpty);
      expect(f.http.revocations, 0);
    });

    test(
      'confirmed Forget survives capacity failure during recapture',
      () async {
        final f = await _Fixture.open();
        f.peer.overrides['managedForget'] = () {
          f.peer.state = 'notConfigured';
          f.peer.overrides['captureCurrentConfiguration'] = () => {
            'failure': 'captureCapacity',
          };
          return {'done': true};
        };
        final removed = await f.change(ChatGptChangeIntent.forget);
        expect(removed.outcome, ChatGptOutcome.forgotten);
        expect(removed.status?.state, ChatGptAuthState.notConfigured);
        expect(removed.publication, ChatGptPublication.capacity);
        expect(f.payloads('managedForget').length, 1);
        expect(f.payloads('replace'), isEmpty);
        f.peer.overrides['captureCurrentConfiguration'] = f.capture;
        expect((await f.status()).state, ChatGptAuthState.notConfigured);
        expect((await f.apply('work'))['status'], 'applied');
        expect(f.http.revocations, 0);
        expect(f.browser.calls, 0);
      },
    );

    test('recovery sign-out clears retained tokens but cannot confirm remote '
        'cleanup of an interrupted operation', () async {
      final f = await _Fixture.open();
      f.peer.state = 'interrupted';
      f.peer.payload = active.encode();
      final ordinary = await f.change(ChatGptChangeIntent.signOut);
      expect(ordinary.outcome, ChatGptOutcome.recoveryRequired);
      expect(f.payloads('managedBeginRecovery'), isEmpty);
      expect(f.http.revocations, 0);

      final cleared = await f.change(ChatGptChangeIntent.recoverSignOut);
      expect(cleared.outcome, ChatGptOutcome.signedOutUnconfirmed);
      expect(cleared.status?.state, ChatGptAuthState.signedOut);
      expect(cleared.status!.accountHint, isNull);
      expect(cleared.status?.remoteCleanup, ChatGptRemoteCleanup.unconfirmed);
      expect(cleared.publication, ChatGptPublication.applied);
      expect(f.payloads('managedBegin'), isEmpty);
      expect(f.payloads('managedBeginRecovery').length, 1);
      expect(f.payloads('managedCommit').length, 1);

      final denied = await f.change(ChatGptChangeIntent.forget);
      expect(denied.outcome, ChatGptOutcome.localOnlyRequired);
      expect(f.payloads('managedForget'), isEmpty);
      expect(
        (await f.change(ChatGptChangeIntent.forgetLocal)).outcome,
        ChatGptOutcome.forgottenLocally,
      );
      expect(f.http.revocations, 1);
      expect(f.http.refreshes, 0);
      expect(f.browser.calls, 0);
    });

    test(
      'neither Forget discards a renewable session or known cleanup token',
      () async {
        final f = await _Fixture.open();
        for (final state in [
          active,
          SiwcProtectedState(
            hostId: storeTestHost,
            registration: active.registration,
            status: SiwcStatus.invalidClient,
            priorRenewables: ['fixture-previous-renewable'],
          ),
        ]) {
          f.peer.payload = state.encode();
          for (final intent in [
            ChatGptChangeIntent.forget,
            ChatGptChangeIntent.forgetLocal,
          ]) {
            expect(
              (await f.change(intent)).outcome,
              ChatGptOutcome.signOutRequired,
            );
          }
        }
        expect(f.payloads('managedForget'), isEmpty);
        expect(f.payloads('replace'), isEmpty);
        expect(f.http.revocations, 0);
      },
    );

    test(
      'stale conditional Forget cannot follow a new active association',
      () async {
        final f = await _Fixture.open();
        f.peer.state = 'interrupted';
        final entered = Completer<void>(), release = Completer<void>();
        f.peer.overrides['managedForget'] = () async {
          entered.complete();
          await release.future;
          return {'failure': 'staleObservation'};
        };
        final pending = f.change(ChatGptChangeIntent.forgetLocal);
        await entered.future;
        f.peer.state = 'ready';
        f.peer.payload = active.encode();
        release.complete();
        expect((await pending).outcome, ChatGptOutcome.staleConfiguration);
        expect(f.payloads('managedForget').length, 1);
        expect(f.payloads('managedBegin'), isEmpty);
        expect((await f.status()).state, ChatGptAuthState.planAuthorized);
        expect(f.http.revocations, 0);
      },
    );

    for (final wrote in [false, true]) {
      test('lost sign-out settlement: explicit reconciliation sees '
          '${wrote ? 'signed out' : 'interrupted'} without replay', () async {
        final f = await _Fixture.open();
        f.peer.payload = active.encode();
        // Both outcomes look identical to the caller. Only the host knows
        // whether the new ready value or its previous pending value survived.
        f.peer.overrides['managedCommit'] = () {
          if (wrote) {
            f.peer.payload =
                f.payloads('managedCommit').single['payload']! as String;
            f.peer.state = 'ready';
          } else {
            f.peer.state = 'interrupted';
          }
          f.peer.overrides['managedRead'] = () => {
            'failure': 'reconciliationRequired',
          };
          return {'failure': 'credentialAccessFailed'};
        };
        final failed = await f.change(ChatGptChangeIntent.signOut);
        expect(failed.outcome, ChatGptOutcome.settlementUnconfirmed);
        expect(f.http.revocations, 1);
        expect(
          (await f.status()).state,
          ChatGptAuthState.reconciliationRequired,
        );
        expect(f.payloads('managedReconcile'), isEmpty);

        // Reconciliation clears host-side uncertainty; an ordinary read before
        // this explicit call was not permitted to do so.
        f.peer.overrides['managedReconcile'] = () {
          f.peer.overrides['managedRead'] = f.read;
          return f.read();
        };
        final reconciled = await f.change(ChatGptChangeIntent.reconcile);
        final actual = wrote
            ? ChatGptAuthState.signedOut
            : ChatGptAuthState.interrupted;
        expect(reconciled.status?.state, actual);
        expect(reconciled.outcome, ChatGptOutcome.reconciled);
        expect((await f.status()).state, actual);
        expect(f.payloads('managedReconcile').length, 1);
        final oldCapture = f.payloads('managedCommit').single['capture'];
        expect(
          f.payloads('managedReconcile').single['capture'] != oldCapture,
          isTrue,
        );
        expect(f.payloads('managedBegin').length, 1);
        expect(f.payloads('managedBeginRecovery'), isEmpty);
        expect(f.payloads('managedConfirmNoEffect'), isEmpty);
        expect(f.http.revocations, 1);
        expect(f.http.refreshes, 0);
        expect(f.browser.calls, 0);
      });
    }

    for (final lostAck in [false, true]) {
      test('confirmed sign-out remains durable after '
          '${lostAck ? 'unconfirmed' : 'rejected'} publication', () async {
        final f = await _Fixture.open();
        f.peer.payload = active.encode();
        final replace = f.peer.overrides['replace']!;
        f.peer.overrides['replace'] = () => {
          'failure': lostAck ? 'outcomeUnknown' : 'rejected',
        };
        final result = await f.change(ChatGptChangeIntent.signOut);
        expect(result.outcome, ChatGptOutcome.signedOutRevoked);
        expect(result.status?.state, ChatGptAuthState.signedOut);
        expect(
          result.publication,
          lostAck
              ? ChatGptPublication.unconfirmed
              : ChatGptPublication.unavailable,
        );
        expect(f.payloads('replace').length, 1);
        final methods = f.peer.methods.toList();
        expect(
          methods.indexOf('managedCommit'),
          lessThan(methods.indexOf('replace')),
        );

        // This exact cold route must not open even when a rejected replace
        // left the host advertising its original pair. The durable state is
        // signed out, so an erroneous open still cannot send a real request.
        final old = f.manager.initialExposures.singleWhere(
          (e) =>
              e.serviceId == modelCatalogServiceId &&
              e.providerId.endsWith('.work'),
        );
        final replies = <Map<String, Object?>>[];
        final reads = f.payloads('managedRead').length;
        await f.manager.router.handle({
          'kind': 'request',
          'requestId': 1,
          'configurationContext': old.configurationContext,
          'serviceId': old.serviceId,
          'method': modelCatalogServiceListModelsId,
          'payload': <String, Object?>{},
        }, replies.add);
        expect(replies.single['ok'], isFalse);
        expect(f.payloads('managedRead').length, reads);

        // Fresh status must work even if the manager could not retain a route.
        expect((await f.status()).state, ChatGptAuthState.signedOut);
        f.peer.overrides['replace'] = replace;
        final apply = await f.apply('work');
        expect(apply['status'], lostAck ? 'unavailable' : 'applied');
        if (lostAck) {
          expect(apply['code'], 'publication_outcome_unknown');
        } else {
          expect((await f.status()).state, ChatGptAuthState.signedOut);
        }
        expect(f.payloads('managedCommit').length, 1);
        expect(f.payloads('managedBegin').length, 1);
        expect(f.http.revocations, 1);
        expect(f.http.refreshes, 0);
        expect(f.browser.calls, 0);
      });
    }
  });
}
