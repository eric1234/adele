/// Configured ChatGPT authentication in the owning OpenAI backend.
library;

import 'package:adele_contract/adele_contract.dart';
import 'package:adele_settings/adele_settings.dart' as settings;

import 'chatgpt_account_hint.dart' as hints;

part 'chatgpt_authentication.g.dart';

@AdeleService('dev.adele.openai.authentication')
abstract interface class ChatGptAuthenticationService {
  /// A fresh local observation. Does not repair, renew, or open a browser.
  @AdeleMethod('readStatus')
  Future<ChatGptStatus> readStatus(ChatGptRecord record);

  /// One terminal result, not progress events. Cancel the subscription to
  /// withdraw interest and request cancellation of this attempt only. Loss of
  /// a result never establishes that an external effect was rolled back.
  @AdeleMethod('authorize')
  Stream<ChatGptResult> authorize(
    ChatGptRecord record,
    ChatGptAuthorizationIntent intent,
  );

  @AdeleMethod('change')
  Future<ChatGptResult> change(
    ChatGptRecord record,
    ChatGptChangeIntent intent,
  );
}

/// A local record ID, not a provider ID, credential reference, or capability.
/// Collection, type and managed slot are fixed by the owning backend.
@AdeleValue('chatgptAuthentication.record')
final class ChatGptRecord {
  ChatGptRecord({required this.recordId}) {
    try {
      settings.ConfigurationRecordId(recordId);
    } on FormatException {
      throw const FormatException('Invalid ChatGPT record ID.');
    }
  }

  final String recordId;
}

enum ChatGptAuthorizationIntent { initial, reconnect, enablePlan, recover }

enum ChatGptChangeIntent {
  reconcile,
  signOut,
  recoverSignOut,
  forget,
  forgetLocal,
}

/// Local observation only. Plan permission is not proof of current remote
/// eligibility, an available route, or a successful model invocation.
enum ChatGptAuthState {
  recordUnavailable,
  notConfigured,
  missingLocally,
  unregistered,
  signedOut,
  identityOnly,
  planAuthorized,
  reauthorizationRequired,
  invalidClient,
  interrupted,
  reconciliationRequired,
  invalidStoredState,
  busy,
  captureCapacity,
  staleConfiguration,
  storageUnavailable,
  unavailable,
}

/// Report only what the selected local state establishes. `noneKnown` never
/// asserts remote disconnection or deletion of a client registration.
enum ChatGptRemoteCleanup { notObserved, noneKnown, pending, unconfirmed }

/// Eligibility of the locally stored bearer at observation time, not a probe
/// or promise that a later renewal will succeed. Only meaningful with a grant.
enum ChatGptPlanAccess {
  notApplicable,
  eligible,
  eligibleRenewable,
  expired,
  expiredRenewable,
}

@AdeleValue('chatgptAuthentication.status')
final class ChatGptStatus {
  ChatGptStatus({
    required this.state,
    required this.remoteCleanup,
    required this.planAccess,
    required this.accountHint,
  }) {
    final planGranted = state == ChatGptAuthState.planAuthorized;
    if (planGranted != (planAccess != ChatGptPlanAccess.notApplicable)) {
      throw const FormatException('Inconsistent ChatGPT plan observation.');
    }
    final hint = accountHint;
    if (hint != null &&
        ((!planGranted && state != ChatGptAuthState.identityOnly) ||
            !hints.isChatGptAccountHint(hint))) {
      throw const FormatException('Invalid ChatGPT account hint.');
    }
  }

  final ChatGptAuthState state;
  final ChatGptRemoteCleanup remoteCleanup;
  final ChatGptPlanAccess planAccess;

  /// Settings display only. Never an account selector or diagnostic value.
  final String? accountHint;
}

enum ChatGptOutcome {
  identityOnly,
  planAuthorized,
  reconciled,
  signedOutRevoked,
  signedOutNoRefreshToken,
  signedOutUnconfirmed,
  forgotten,
  forgottenLocally,
  recordUnavailable,
  notConfigured,
  missingLocally,
  wrongState,
  signOutRequired,
  localOnlyRequired,
  busy,
  captureCapacity,
  cancelled,
  denied,
  timedOut,
  browserUnavailable,
  authorizationFailed,
  invalidClient,
  invalidStoredState,
  recoveryRequired,
  reconciliationRequired,
  settlementUnconfirmed,
  staleConfiguration,
  unavailable,
}

/// The independently reported result of publishing the inference/catalog pair.
/// In particular, `unconfirmed` is not evidence the old pair is still usable.
enum ChatGptPublication {
  notAttempted,
  applied,
  capacity,
  unavailable,
  unconfirmed,
}

@AdeleValue('chatgptAuthentication.result')
final class ChatGptResult {
  const ChatGptResult({
    required this.outcome,
    required this.publication,
    required this.status,
  });

  final ChatGptOutcome outcome;
  final ChatGptPublication publication;

  /// Null when no resulting local authentication state was safely established.
  final ChatGptStatus? status;
}
