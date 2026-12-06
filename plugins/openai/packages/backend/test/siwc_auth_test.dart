import 'dart:async';

import 'package:openai_model_provider_backend/src/openai_chatgpt_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';
import 'package:openai_model_provider_backend/src/siwc_store.dart';
import 'package:test/test.dart';

import 'support/siwc_tokens.dart';

final class _RefusedBrowser implements OpenAiBrowserLauncher {
  _RefusedBrowser(this.store);
  final SiwcStore store;
  var reserved = false;
  @override
  Future<void> open(Uri url) async {
    try {
      final observation = await store.observe();
      await observation.release();
    } on SiwcFailure catch (e) {
      reserved = e == SiwcFailure.busy;
    }
    throw SiwcFailure.browser;
  }
}

// No timers, real tokens or external endpoints. Sign-out and reauthorization
// can be admitted at exact points on either side of remote settlement.
final class _Remote extends SiwcHttp {
  final started = Completer<void>();
  final reply = Completer<Map<String, dynamic>>();
  final revoking = Completer<void>();
  Future<void> Function()? onRevoke;
  final revoked = <String>[];
  var exchanges = 0;

  @override
  Future<Map<String, dynamic>> getJson(Uri uri, {String? bearer}) async =>
      throw SiwcFailure.temporary;

  @override
  Future<Map<String, dynamic>> refresh(String refreshToken, String clientId) {
    exchanges++;
    if (!started.isCompleted) started.complete();
    return reply.future;
  }

  @override
  Future<void> revoke(String token, String clientId) async {
    revoked.add(token);
    if (!revoking.isCompleted) revoking.complete();
    await onRevoke?.call();
  }
}

Map<String, dynamic> _rotated({String? scope}) => {
  'access_token': 'renewed-access',
  'refresh_token': 'renewed-refresh',
  'token_type': 'bearer',
  'expires_in': 3600,
  'scope': ?scope,
};

void main() {
  final issued = DateTime.utc(2026, 1, 1);
  final tokens = SiwcTestTokens();
  late DateTime now;
  late _Remote remote;
  late SiwcSession initial;
  late SiwcAuth owner;
  late SiwcAuthBinding binding;

  setUpAll(() async => initial = await tokens.session(now: issued));
  setUp(() {
    remote = _Remote();
    now = issued;
    owner = SiwcAuth(
      initial,
      http: remote,
      now: () => now,
      revocationBackoff: Duration.zero,
    );
    binding = owner.bind();
  });

  test(
    'exact demand window, one exchange and one atomic revision across consumers',
    () async {
      now = issued
          .add(const Duration(minutes: 55))
          .subtract(const Duration(microseconds: 1));
      expect(identical(await binding.acquire(), initial), isTrue);
      expect(remote.exchanges, 0);
      now = now.add(const Duration(microseconds: 1));
      final consumers = List.generate(8, (_) => owner.bind().acquire());
      await remote.started.future;
      expect(remote.exchanges, 1);
      remote.reply.complete(_rotated());
      final results = await Future.wait(consumers);
      expect(results.every((s) => identical(s, results.first)), isTrue);
      expect(owner.revision, 1);
      expect(identical(results.first.registration, owner.registration), isTrue);
      expect(identical(await binding.acquire(), results.first), isTrue);
      expect(
        () => binding.accessToken(initial),
        throwsA(SiwcFailure.sessionChanged),
      );
      expect(await owner.signOut(), SiwcRevocation.confirmed);
      expect(remote.revoked.single == results.first.refreshToken, isTrue);
    },
  );

  test('independent registrations need not wait on one another', () async {
    final otherInitial = await tokens.session(
      now: issued,
      clientId: 'other-issued-client',
      expiresIn: 20,
    );
    final otherRemote = _Remote();
    final other = SiwcAuth(otherInitial, http: otherRemote, now: () => now);
    expect(other.renewalAt, issued.add(const Duration(seconds: 18)));
    now = owner.renewalAt!;
    final first = binding.acquire();
    await remote.started.future;
    otherRemote.reply.complete(_rotated());
    await other.bind().acquire();
    expect(other.revision, 1);
    expect(owner.revision, 0);
    remote.reply.complete(_rotated());
    await first;
  });

  test(
    'scope shrink publishes the new set but no inference admission',
    () async {
      now = owner.renewalAt!;
      remote.reply.complete(_rotated(scope: 'openid'));
      await expectLater(binding.acquire(), throwsA(SiwcFailure.permission));
      expect(owner.revision, 1);
      await expectLater(binding.acquire(), throwsA(SiwcFailure.permission));
      expect(remote.exchanges, 1);
      expect(await owner.signOut(), SiwcRevocation.confirmed);
      expect(remote.revoked.single == 'renewed-refresh', isTrue);
    },
  );

  for (final reason in [
    SiwcFailure.invalidGrant,
    SiwcFailure.invalidRefreshToken,
    SiwcFailure.tokenExpired,
    SiwcFailure.refreshTokenExpired,
    SiwcFailure.refreshTokenInvalidated,
    SiwcFailure.refreshTokenReused,
  ]) {
    test(
      'confirmed ${reason.name} clears unusable credentials, retains registration',
      () async {
        now = owner.renewalAt!;
        final failure = expectLater(binding.acquire(), throwsA(reason));
        await remote.started.future;
        remote.reply.completeError(reason);
        await failure;
        await expectLater(
          binding.acquire(),
          throwsA(SiwcFailure.sessionChanged),
        );
        await expectLater(
          owner.bind().acquire(),
          throwsA(SiwcFailure.authenticationRequired),
        );
        expect(await owner.signOut(), SiwcRevocation.noRefreshToken);
        expect(remote.revoked.isEmpty, isTrue);
        await owner.reauthorize((r, previous) async {
          expect(previous, isNull);
          expect(identical(r, initial.registration), isTrue);
          return tokens.session(now: now);
        });
        await expectLater(
          binding.acquire(),
          throwsA(SiwcFailure.sessionChanged),
        );
        await owner.bind().acquire();
        expect(remote.exchanges, 1);
      },
    );
  }

  test('invalid client blocks renewal; never registers a new client', () async {
    now = owner.renewalAt!;
    final failed = expectLater(
      binding.acquire(),
      throwsA(SiwcFailure.invalidClient),
    );
    await remote.started.future;
    remote.reply.completeError(SiwcFailure.invalidClient);
    await failed;
    now = now.add(const Duration(days: 1));
    await expectLater(binding.acquire(), throwsA(SiwcFailure.sessionChanged));
    await expectLater(
      owner.bind().acquire(),
      throwsA(SiwcFailure.invalidClient),
    );
    expect(remote.exchanges, 1);
    expect(await owner.signOut(), SiwcRevocation.confirmed);
  });

  for (final reason in [SiwcFailure.rateLimited, SiwcFailure.temporary]) {
    test(
      '${reason.name} rejection coalesces and cools down without deletion',
      () async {
        now = owner.renewalAt!;
        final failures = List.generate(
          6,
          (_) => expectLater(binding.acquire(), throwsA(reason)),
        );
        await remote.started.future;
        remote.reply.completeError(reason);
        await Future.wait(failures);
        await expectLater(binding.acquire(), throwsA(reason));
        expect(remote.exchanges, 1);
        now = now.add(const Duration(seconds: 30));
        await expectLater(binding.acquire(), throwsA(reason));
        expect(remote.exchanges, 2);
        expect(owner.revision, 0);
        expect(await owner.signOut(), SiwcRevocation.confirmed);
        expect(remote.revoked.single == initial.refreshToken, isTrue);
      },
    );
  }

  test(
    'too-early defers until expiry; never submits the expired bearer',
    () async {
      now = owner.renewalAt!;
      final first = binding.acquire();
      await remote.started.future;
      remote.reply.completeError(SiwcFailure.refreshTooEarly);
      expect(identical(await first, initial), isTrue);
      expect(identical(await binding.acquire(), initial), isTrue);
      expect(remote.exchanges, 1);
      now = initial.expiresAt!;
      expect(
        () => binding.accessToken(initial),
        throwsA(SiwcFailure.credentialRejected),
      );
      await expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.refreshTooEarly),
      );
      await expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.refreshTooEarly),
      );
      expect(remote.exchanges, 2);
    },
  );

  for (final reason in [
    SiwcFailure.network,
    SiwcFailure.cancelled,
    SiwcFailure.deadline,
    SiwcFailure.malformedResponse,
    SiwcFailure.rotationUncertain,
  ]) {
    test(
      '${reason.name} cannot be retried or treated as confirmed remote cleanup',
      () async {
        now = owner.renewalAt!;
        final failure = expectLater(binding.acquire(), throwsA(reason));
        await remote.started.future;
        if (reason == SiwcFailure.malformedResponse) {
          remote.reply.complete(_rotated()..remove('refresh_token'));
        } else {
          remote.reply.completeError(reason);
        }
        await failure;
        now = now.add(const Duration(days: 1));
        await expectLater(
          binding.acquire(),
          throwsA(SiwcFailure.recoveryRequired),
        );
        expect(remote.exchanges, 1);
        expect(await owner.signOut(recovery: true), SiwcRevocation.unconfirmed);
        expect(remote.revoked.single == initial.refreshToken, isTrue);
        await owner.reauthorize((_, previous) {
          expect(previous, isNull);
          return tokens.session(now: now);
        });
        await owner.bind().acquire();
      },
    );
  }

  test(
    'key-service failure after token HTTP 200 cannot be retried as a temporary rejection',
    () async {
      now = owner.renewalAt!;
      remote.reply.complete(_rotated()..['id_token'] = initial.idToken);
      await expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.rotationUncertain),
      );
      now = now.add(const Duration(hours: 1));
      await expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.recoveryRequired),
      );
      await owner.reauthorize((_, previous) {
        expect(previous, isNull);
        return tokens.session(now: now, refreshToken: 'reconnected-refresh');
      }, recovery: true);
      await owner.bind().acquire();
      expect(remote.exchanges, 1);
      // The new grant is usable. Its revocation cannot confirm the unknown
      // outcome of the old rotation, even after explicit recovery.
      expect(await owner.signOut(), SiwcRevocation.unconfirmed);
      expect(remote.revoked.first == 'reconnected-refresh', isTrue);
      expect(remote.revoked.contains(initial.refreshToken), isTrue);
    },
  );

  test(
    'logout during exchange fences immediately; cleanup waits for the rotated token',
    () async {
      now = owner.renewalAt!;
      final gate = Completer<void>();
      remote.onRevoke = () => gate.future;
      final failure = expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
      await remote.started.future;
      final logout = owner.signOut();
      expect(identical(owner.signOut(), logout), isTrue);
      await expectLater(binding.acquire(), throwsA(SiwcFailure.sessionChanged));
      await expectLater(
        owner.reauthorize((_, _) => fail('Browser must not start')),
        throwsA(SiwcFailure.busy),
      );
      expect(remote.revoked.isEmpty, isTrue);
      remote.reply.complete(_rotated());
      await failure;
      await remote.revoking.future;
      expect(remote.revoked.single == 'renewed-refresh', isTrue);
      await expectLater(
        owner.reauthorize((_, _) => fail('Browser must not start')),
        throwsA(SiwcFailure.busy),
      );
      gate.complete();
      expect(await logout, SiwcRevocation.confirmed);
      await owner.reauthorize((_, previous) {
        expect(previous, isNull);
        return tokens.session(now: now);
      });
      await owner.bind().acquire();
      expect(remote.revoked.length, 1);
    },
  );

  test(
    'reauthorization waits for settlement, then changes lifecycle only on success',
    () async {
      now = owner.renewalAt!;
      final first = expectLater(binding.acquire(), throwsA(SiwcFailure.busy));
      await remote.started.future;
      var launched = false;
      final replacement = owner.reauthorize((registration, previous) async {
        launched = true;
        expect(previous?.refreshToken == 'renewed-refresh', isTrue);
        return tokens.session(now: now, email: 'changed@example.invalid');
      });
      await expectLater(binding.acquire(), throwsA(SiwcFailure.busy));
      expect(launched, isFalse);
      remote.reply.complete(_rotated());
      await first;
      await replacement;
      await expectLater(binding.acquire(), throwsA(SiwcFailure.sessionChanged));
      final current = owner.bind();
      await current.acquire();
      await expectLater(
        owner.reauthorize((_, _) async => throw SiwcFailure.cancelled),
        throwsA(SiwcFailure.cancelled),
      );
      await expectLater(
        owner.reauthorize(
          (_, _) => tokens.session(now: now, subject: 'another-subject'),
          recovery: true,
        ),
        throwsA(SiwcFailure.invalidIdentity),
      );
      await expectLater(
        current.acquire(),
        throwsA(SiwcFailure.recoveryRequired),
      );
    },
  );

  test(
    'repeated returning sign-ins bound cleanup, deduplicate, and revoke only on sign-out',
    () async {
      // Reissuance of the same token does not create a cleanup obligation.
      await owner.reauthorize((_, _) async => initial);
      for (var i = 0; i < 8; i++) {
        await owner.reauthorize(
          (_, _) =>
              tokens.session(now: now, refreshToken: 'returning-refresh-$i'),
        );
      }
      expect(remote.revoked.isEmpty, isTrue);
      await expectLater(
        owner.reauthorize((_, _) => fail('Browser must not start')),
        throwsA(SiwcFailure.busy),
      );
      await owner.bind().acquire();
      expect(await owner.signOut(), SiwcRevocation.confirmed);
      expect(remote.revoked.length, 9);
      expect(remote.revoked.toSet().length, 9);
      expect(remote.revoked.first == 'returning-refresh-7', isTrue);
      await owner.reauthorize((_, _) async => initial);
      await owner.bind().acquire();
    },
  );

  test(
    'failed rotation precedes reconnect; cannot damage the replacement',
    () async {
      now = owner.renewalAt!;
      final first = expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.invalidGrant),
      );
      await remote.started.future;
      final replacement = owner.reauthorize((_, previous) {
        expect(previous, isNull);
        return tokens.session(now: now);
      });
      remote.reply.completeError(SiwcFailure.invalidGrant);
      await first;
      await replacement;
      await owner.bind().acquire();
      expect(remote.exchanges, 1);
    },
  );

  test(
    'logout racing an admitted browser exchange drains its verified result',
    () async {
      final opened = Completer<void>();
      final gate = Completer<SiwcSession>();
      final reconnect = expectLater(
        owner.reauthorize((_, _) {
          opened.complete();
          return gate.future;
        }),
        throwsA(SiwcFailure.sessionChanged),
      );
      await opened.future;
      final logout = owner.signOut();
      await expectLater(binding.acquire(), throwsA(SiwcFailure.sessionChanged));
      gate.complete(
        await tokens.session(now: now, refreshToken: 'returned-renewable'),
      );
      await reconnect;
      expect(await logout, SiwcRevocation.confirmed);
      expect(remote.revoked.contains('returned-renewable'), isTrue);
      expect(remote.revoked.contains(initial.refreshToken), isTrue);
      await expectLater(
        owner.bind().acquire(),
        throwsA(SiwcFailure.authenticationRequired),
      );
    },
  );

  test(
    'retirement does not wait on an external refresh, revoke or reopen',
    () async {
      now = owner.renewalAt!;
      final first = expectLater(
        binding.acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
      await remote.started.future;
      await owner.retire();
      expect(remote.revoked, isEmpty);
      remote.reply.completeError(SiwcFailure.network);
      await first;
      await expectLater(
        owner.reauthorize((_, _) => fail('Retired')),
        throwsA(SiwcFailure.sessionChanged),
      );
      await expectLater(
        owner.bind().acquire(),
        throwsA(SiwcFailure.sessionChanged),
      );
    },
  );

  test(
    'unconfirmed revocation retries only once, leaves no local inference grant',
    () async {
      remote.onRevoke = () async => throw SiwcFailure.temporary;
      expect(await owner.signOut(), SiwcRevocation.unconfirmed);
      expect(remote.revoked.length, 2);
      expect(await owner.signOut(), SiwcRevocation.unconfirmed);
      expect(remote.revoked.length, 2);
      await expectLater(
        owner.bind().acquire(),
        throwsA(SiwcFailure.authenticationRequired),
      );
    },
  );

  for (final returning in [false, true]) {
    test(
      'browser handoff failure under an admitted ${returning ? 'returning' : 'initial'} reservation',
      () async {
        final state = SiwcProtectedState(
          hostId: initial.registration.hostId,
          status: returning ? SiwcStatus.active : SiwcStatus.unregistered,
          registration: returning ? initial.registration : null,
          session: returning ? initial : null,
          lifecycle: returning ? '0' * 32 : null,
        );
        final store = SiwcMemoryStore(state);
        final selected = await SiwcAuth.open(store, now: () => now);
        addTearDown(selected.retire);
        final browser = _RefusedBrowser(store);
        final bound = selected.bind();
        await expectLater(
          selected.authorize(browser: browser),
          throwsA(SiwcFailure.browser),
        );
        expect(browser.reserved, isTrue);
        if (returning) {
          // No code exchange or dynamic registration could have taken place.
          expect((await bound.acquire()).sameCredentials(initial), isTrue);
        } else {
          // First-registration handoff alone can create a client. No automatic
          // browser retry, invented mapping, or conclusive revocation of it.
          await expectLater(
            bound.acquire(),
            throwsA(SiwcFailure.recoveryRequired),
          );
          await expectLater(
            selected.authorize(browser: browser),
            throwsA(SiwcFailure.recoveryRequired),
          );
          expect(
            await selected.signOut(recovery: true),
            SiwcRevocation.unconfirmed,
          );
          final cleared = await store.observe();
          expect(cleared.state?.status, SiwcStatus.unregistered);
          expect(cleared.state?.unknownRemote, isTrue);
          expect(cleared.state?.registration, isNull);
          await cleared.release();
        }
      },
    );
  }

  test(
    'stale sign-out cannot revoke a peer\'s deliberate new sign-in',
    () async {
      final store = SiwcMemoryStore(
        SiwcProtectedState(
          hostId: initial.registration.hostId,
          registration: initial.registration,
          session: initial,
          lifecycle: 'c' * 32,
          status: SiwcStatus.active,
        ),
      );
      final first = await SiwcAuth.open(store, now: () => now, http: remote);
      final peerHttp = _Remote();
      final peer = await SiwcAuth.open(store, now: () => now, http: peerHttp);
      addTearDown(first.retire);
      addTearDown(peer.retire);
      final old = first.bind();
      await old.acquire();
      await peer.reauthorize(
        (_, _) => tokens.session(now: now, refreshToken: 'new-authorization'),
      );
      await expectLater(first.signOut(), throwsA(SiwcFailure.sessionChanged));
      await expectLater(old.acquire(), throwsA(SiwcFailure.sessionChanged));
      expect(remote.revoked.isEmpty, isTrue);
      await peer.bind().acquire();
      expect(await peer.signOut(), SiwcRevocation.confirmed);
      expect(peerHttp.revoked.length, 2);
    },
  );
}
