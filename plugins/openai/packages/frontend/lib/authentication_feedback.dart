import 'package:openai_contract/chatgpt_account_hint.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

const statusUnavailable = 'Local authentication status is unavailable.';
const checkAgain = 'Check status again before taking another action.';
const resultUnavailable =
    'The final result is unknown. Local or remote changes may already have occurred.';

// Generated eval DTOs check wire shape, but do not run native constructors.
bool validStatus(ChatGptStatus status) {
  final state = status.state;
  final hint = status.accountHint;
  return (state == ChatGptAuthState.planAuthorized) ==
          (status.planAccess != ChatGptPlanAccess.notApplicable) &&
      (hint == null ||
          ((state == ChatGptAuthState.identityOnly ||
                  state == ChatGptAuthState.planAuthorized) &&
              isChatGptAccountHint(hint)));
}

List<String> statusLines(ChatGptStatus status) {
  final state = status.state;
  final access = status.planAccess;
  final lines = <String>[];
  if (state == ChatGptAuthState.notConfigured ||
      state == ChatGptAuthState.unregistered) {
    lines.add('No ChatGPT account connected.');
  } else if (state == ChatGptAuthState.signedOut) {
    lines.add('Signed out of ChatGPT.');
  } else if (state == ChatGptAuthState.identityOnly) {
    lines.add('Signed in. ChatGPT plan use is not authorized.');
    lines.add(
      'This provider cannot run model requests without plan permission.',
    );
  } else if (state == ChatGptAuthState.planAuthorized) {
    lines.add('Signed in. ChatGPT plan use is authorized locally.');
    if (access == ChatGptPlanAccess.expiredRenewable) {
      lines.add('Local access has expired. Renewal may be possible.');
    } else if (access == ChatGptPlanAccess.expired) {
      lines.add('Local access has expired. Sign-in is required again.');
    } else if (access == ChatGptPlanAccess.eligible ||
        access == ChatGptPlanAccess.eligibleRenewable) {
      lines.add(
        'Local access has not expired. Plan availability and limits have not been checked.',
      );
    } else {
      return <String>[statusUnavailable];
    }
  } else if (state == ChatGptAuthState.reauthorizationRequired) {
    lines.add('ChatGPT sign-in is required again.');
  } else if (state == ChatGptAuthState.invalidClient) {
    lines.add('This ChatGPT registration is no longer valid.');
  } else if (state == ChatGptAuthState.interrupted) {
    lines.add('Authentication was interrupted. Recovery is required.');
  } else if (state == ChatGptAuthState.reconciliationRequired) {
    lines.add('Local authentication changes need to be reconciled.');
  } else if (state == ChatGptAuthState.missingLocally) {
    lines.add('ChatGPT credentials are missing from this device.');
  } else if (state == ChatGptAuthState.invalidStoredState) {
    lines.add('Stored ChatGPT authentication is invalid.');
  } else if (state == ChatGptAuthState.storageUnavailable) {
    lines.add('Protected credential storage is unavailable on this device.');
  } else if (state == ChatGptAuthState.busy) {
    lines.add('Authentication is busy. Check again later.');
  } else if (state == ChatGptAuthState.captureCapacity) {
    lines.add('Too many credential checks are in progress. Check again later.');
  } else if (state == ChatGptAuthState.recordUnavailable) {
    lines.add('This saved ChatGPT provider is unavailable.');
  } else if (state == ChatGptAuthState.staleConfiguration) {
    lines.add(
      'The saved provider has changed. Reload Settings to check again.',
    );
  } else {
    lines.add(statusUnavailable);
  }
  final hint = status.accountHint;
  if (hint != null) lines.add('Account: $hint');
  if (status.remoteCleanup == ChatGptRemoteCleanup.pending) {
    lines.add('Earlier ChatGPT sessions are still pending cleanup.');
  } else if (status.remoteCleanup == ChatGptRemoteCleanup.unconfirmed) {
    lines.add(
      'Earlier access may still be active. Review connected apps in ChatGPT Settings.',
    );
  }
  return lines;
}

String outcomeText(ChatGptOutcome outcome) {
  if (outcome == ChatGptOutcome.identityOnly) {
    return 'ChatGPT account connected without plan permission.';
  }
  if (outcome == ChatGptOutcome.planAuthorized) {
    return 'ChatGPT account connected with plan permission.';
  }
  if (outcome == ChatGptOutcome.reconciled) {
    return 'Local authentication state reconciled. No new sign-in was started.';
  }
  if (outcome == ChatGptOutcome.signedOutRevoked) {
    return 'Signed out on this device. OpenAI confirmed revocation of the retained renewable access.';
  }
  if (outcome == ChatGptOutcome.signedOutNoRefreshToken) {
    return 'Signed out on this device. There was no renewable token to revoke. This does not confirm remote disconnection.';
  }
  if (outcome == ChatGptOutcome.signedOutUnconfirmed) {
    return 'Signed out on this device. Remote revocation was not confirmed. Disconnect ADELE in ChatGPT Settings.';
  }
  if (outcome == ChatGptOutcome.forgotten) {
    return 'Local association and retained registration removed. The provider record was not deleted.';
  }
  if (outcome == ChatGptOutcome.forgottenLocally) {
    return 'Local association removed. Remote disconnection is not confirmed. Disconnect ADELE in ChatGPT Settings.';
  }
  if (outcome == ChatGptOutcome.cancelled) {
    return 'Authorization was cancelled. This does not undo any earlier local or remote changes.';
  }
  if (outcome == ChatGptOutcome.denied) {
    return 'OpenAI did not grant the requested authorization. Check the saved state before trying again.';
  }
  if (outcome == ChatGptOutcome.timedOut) {
    return 'Authorization timed out. This does not confirm that no local or remote changes occurred.';
  }
  if (outcome == ChatGptOutcome.browserUnavailable) {
    return 'The system browser or local callback was unavailable. Check the saved state before trying again.';
  }
  if (outcome == ChatGptOutcome.authorizationFailed) {
    return 'Authorization could not be completed. Check the saved state before trying again.';
  }
  if (outcome == ChatGptOutcome.wrongState) {
    return 'This action does not match the current authentication state.';
  }
  if (outcome == ChatGptOutcome.signOutRequired) {
    return 'Sign out first to clear retained sessions.';
  }
  if (outcome == ChatGptOutcome.localOnlyRequired) {
    return 'Remote cleanup is unconfirmed. Only explicit local-only removal is available.';
  }
  if (outcome == ChatGptOutcome.busy ||
      outcome == ChatGptOutcome.captureCapacity) {
    return 'Authentication is busy. Check again later.';
  }
  if (outcome == ChatGptOutcome.invalidClient) {
    return 'This registration is invalid. Check its status before removing it.';
  }
  if (outcome == ChatGptOutcome.invalidStoredState) {
    return 'Stored authentication could not be validated.';
  }
  if (outcome == ChatGptOutcome.recoveryRequired) {
    return 'An interrupted operation requires explicit recovery.';
  }
  if (outcome == ChatGptOutcome.reconciliationRequired) {
    return 'An uncertain local write requires reconciliation.';
  }
  if (outcome == ChatGptOutcome.settlementUnconfirmed) {
    return 'The local credential change was not confirmed. Do not assume sign-in, sign-out or removal succeeded.';
  }
  if (outcome == ChatGptOutcome.staleConfiguration ||
      outcome == ChatGptOutcome.recordUnavailable) {
    return 'This saved provider changed or is unavailable. Reload Settings.';
  }
  if (outcome == ChatGptOutcome.notConfigured) {
    return 'No association was found for this saved provider.';
  }
  if (outcome == ChatGptOutcome.missingLocally) {
    return 'Associated credentials are missing from this device.';
  }
  return 'Authentication is unavailable. No change is confirmed.';
}

String publicationText(ChatGptPublication publication) {
  if (publication == ChatGptPublication.applied) {
    return 'Runtime provider configuration updated.';
  }
  if (publication == ChatGptPublication.unconfirmed) {
    return 'The runtime update is unconfirmed. Restart ADELE before relying on this provider. Do not repeat sign-in to repair the update.';
  }
  if (publication == ChatGptPublication.capacity ||
      publication == ChatGptPublication.unavailable) {
    return 'The runtime provider update is unavailable. Use Retry application in Settings, reloading first if required. Do not repeat sign-in to repair the update.';
  }
  return 'No runtime provider update was attempted.';
}
