import 'package:adele_ui/owning_backend_bridge.dart';
import 'package:flutter/material.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

import 'authentication_feedback.dart';
import 'chatgpt_button.dart';

Widget buildAuthenticationStatus(String recordId) => _AuthenticationStatus(
  ChatGptRecord(recordId: recordId),
  ChatGptAuthenticationServiceClient(
    OwningBackendRequestChannel(chatGptAuthenticationServiceId),
  ),
);

class _AuthenticationStatus extends StatefulWidget {
  _AuthenticationStatus(this.record, this.client);

  final ChatGptRecord record;
  final ChatGptAuthenticationServiceClient client;

  @override
  State<_AuthenticationStatus> createState() => _AuthenticationStatusState();
}

const _notice =
    'ADELE connects this saved provider to a ChatGPT account through OpenAI in your system browser. '
    'ADELE processes the account and registration information needed to sign in and stores authentication credentials in protected storage on this device. '
    'If you grant plan permission, eligible model requests and their supplied context are sent to OpenAI when this provider is used. '
    'To help reuse cached input, ADELE sends a temporary identifier that lets OpenAI link requests in one live Session. '
    'You can sign out or remove the local association here. Check status reads local credentials and may show an account email.';

class _AuthenticationStatusState extends State<_AuthenticationStatus> {
  // The pinned interpreter requires explicit initializers for nullable DTOs.
  // ignore: avoid_init_to_null
  ChatGptStatus? status = null;
  List<String> feedback = <String>[];
  // ignore: avoid_init_to_null
  ChatGptAuthorizationIntent? authorization = null;
  // ignore: avoid_init_to_null
  ChatGptChangeIntent? change = null;
  // The pin declares Stream.listen as returning Future, not StreamSubscription.
  // ignore: avoid_init_to_null
  dynamic subscription = null;
  // ignore: avoid_init_to_null
  ChatGptResult? terminal = null;
  String pending = '';
  int revision = 0;
  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    subscription?.cancel();
    super.dispose();
  }

  bool current(int ticket) => !disposed && revision == ticket;

  bool admit(int ticket) =>
      current(ticket) &&
      pending.isEmpty &&
      canAdmitCredentialPresentationOperation();

  void select(
    int ticket,
    ChatGptAuthorizationIntent? auth,
    ChatGptChangeIntent? edit,
  ) {
    if (!admit(ticket)) return;
    setState(() {
      revision++;
      authorization = auth;
      change = edit;
    });
  }

  int begin(String operation) {
    setState(() {
      revision++;
      pending = operation;
      status = null;
      feedback = <String>[];
      authorization = null;
      change = null;
      terminal = null;
    });
    return revision;
  }

  Future<void> checkStatus(int ticket) async {
    if (!admit(ticket)) return;
    final attempt = begin('read');
    final ChatGptAuthenticationServiceClient client = widget.client;
    final reply = await settleOwningBackendOperation(
      client.readStatus(widget.record),
    );
    if (!current(attempt)) return;
    final observed = reply[0] == true ? reply[1] as ChatGptStatus : null;
    setState(() {
      pending = '';
      if (observed != null && validStatus(observed)) {
        status = observed;
      } else {
        feedback = <String>[statusUnavailable];
      }
    });
  }

  void finish(int attempt, ChatGptResult? result, String reason) {
    if (!current(attempt)) return;
    // Fence duplicate/late delivery and retained Cancel callbacks before release.
    final stream = subscription;
    subscription = null;
    setState(() {
      revision++;
      terminal = null;
      pending = '';
      if (result == null) {
        feedback = <String>[reason, resultUnavailable, checkAgain];
      } else {
        feedback = <String>[
          outcomeText(result.outcome),
          publicationText(result.publication),
        ];
        final observed = result.status;
        if (observed != null && validStatus(observed)) {
          status = observed;
        } else {
          feedback.add(checkAgain);
        }
      }
    });
    stream?.cancel();
  }

  void authorize(int ticket, ChatGptAuthorizationIntent intent) {
    if (!admit(ticket) || authorization != intent) return;
    final attempt = begin('browser');
    final ChatGptAuthenticationServiceClient client = widget.client;
    final Stream<ChatGptResult> events = client.authorize(
      widget.record,
      intent,
    );
    final dynamic exact = events.listen(
      (ChatGptResult value) {
        if (!current(attempt)) return;
        if (terminal != null) {
          finish(attempt, null, 'Unexpected authorization response.');
        } else {
          terminal = value;
        }
      },
      onDone: () {
        finish(attempt, terminal, 'Authorization ended without a result.');
      },
      onError: (Object error) {
        finish(attempt, null, 'Authorization could not be confirmed.');
      },
    );
    if (current(attempt)) {
      subscription = exact;
    } else {
      exact.cancel();
    }
  }

  Future<void> applyChange(int ticket, ChatGptChangeIntent intent) async {
    if (!admit(ticket) || change != intent) return;
    final attempt = begin('change');
    final ChatGptAuthenticationServiceClient client = widget.client;
    final reply = await settleOwningBackendOperation(
      client.change(widget.record, intent),
    );
    if (!current(attempt)) return;
    final result = reply[0] == true ? reply[1] as ChatGptResult : null;
    finish(
      attempt,
      result,
      'The authentication change could not be confirmed.',
    );
  }

  Widget action(String label, void Function() pressed) =>
      TextButton(onPressed: pressed, child: Text(label));

  Widget authAction(
    String label,
    ChatGptAuthorizationIntent intent,
    int ticket,
  ) => action(label, () => select(ticket, intent, null));

  Widget changeAction(String label, ChatGptChangeIntent intent, int ticket) =>
      action(label, () => select(ticket, null, intent));

  @override
  Widget build(BuildContext context) {
    final ticket = revision;
    final children = <Widget>[Text('On this device')];
    final auth = authorization;
    final edit = change;
    final observed = status;
    if (pending == 'browser') {
      children.add(Text('Continue in your browser to authorize ADELE.'));
      children.add(
        action(
          'Cancel authorization',
          () => finish(ticket, null, 'Authorization cancellation requested.'),
        ),
      );
    } else if (pending.isNotEmpty) {
      children.add(
        Text(
          pending == 'read'
              ? 'Checking local status...'
              : 'Updating authentication...',
        ),
      );
    } else {
      for (final line in feedback) {
        children.add(Text(line));
      }
      if (observed != null) {
        for (final line in statusLines(observed)) {
          children.add(Text(line));
        }
      }
      if (!canAdmitCredentialPresentationOperation()) {
        children.add(
          Text('Reload Settings before another authentication action.'),
        );
      } else if (auth != null) {
        children.add(Text(_authConsent(auth)));
        children.add(continueWithChatGpt(() => authorize(ticket, auth)));
        children.add(action('Back', () => select(ticket, null, null)));
      } else if (edit != null) {
        children.add(Text(_changeConsent(edit)));
        children.add(
          action(_confirmLabel(edit), () => applyChange(ticket, edit)),
        );
        children.add(action('Back', () => select(ticket, null, null)));
      } else {
        if (observed == null) {
          children.add(
            Text(
              'Your account and privacy',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          );
          children.add(Text(_notice));
        } else {
          addActions(children, observed, ticket);
        }
        children.add(action('Check status', () => checkStatus(ticket)));
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }

  void addActions(List<Widget> children, ChatGptStatus observed, int ticket) {
    final state = observed.state;
    final cleanup = observed.remoteCleanup;
    if (state == ChatGptAuthState.notConfigured ||
        state == ChatGptAuthState.missingLocally ||
        state == ChatGptAuthState.unregistered) {
      children.add(
        authAction(
          'Connect account',
          ChatGptAuthorizationIntent.initial,
          ticket,
        ),
      );
    }
    if (state == ChatGptAuthState.identityOnly) {
      children.add(
        authAction(
          'Enable plan access',
          ChatGptAuthorizationIntent.enablePlan,
          ticket,
        ),
      );
    }
    if (state == ChatGptAuthState.signedOut ||
        state == ChatGptAuthState.identityOnly ||
        state == ChatGptAuthState.planAuthorized ||
        state == ChatGptAuthState.reauthorizationRequired) {
      children.add(
        authAction(
          'Reconnect account',
          ChatGptAuthorizationIntent.reconnect,
          ticket,
        ),
      );
    }
    if (state == ChatGptAuthState.identityOnly ||
        state == ChatGptAuthState.planAuthorized ||
        state == ChatGptAuthState.reauthorizationRequired ||
        state == ChatGptAuthState.invalidClient) {
      children.add(
        changeAction('Sign out', ChatGptChangeIntent.signOut, ticket),
      );
    }
    if (state == ChatGptAuthState.interrupted) {
      children.add(
        authAction(
          'Recover authentication',
          ChatGptAuthorizationIntent.recover,
          ticket,
        ),
      );
      children.add(
        changeAction(
          'Recover sign-out',
          ChatGptChangeIntent.recoverSignOut,
          ticket,
        ),
      );
    }
    if (state == ChatGptAuthState.reconciliationRequired) {
      children.add(
        changeAction(
          'Reconcile local state',
          ChatGptChangeIntent.reconcile,
          ticket,
        ),
      );
    }
    if (state == ChatGptAuthState.missingLocally ||
        state == ChatGptAuthState.interrupted ||
        state == ChatGptAuthState.invalidStoredState) {
      children.add(
        changeAction('Forget locally', ChatGptChangeIntent.forgetLocal, ticket),
      );
    } else if (state == ChatGptAuthState.unregistered ||
        state == ChatGptAuthState.signedOut ||
        state == ChatGptAuthState.invalidClient) {
      if (cleanup == ChatGptRemoteCleanup.unconfirmed) {
        children.add(
          changeAction(
            'Forget locally',
            ChatGptChangeIntent.forgetLocal,
            ticket,
          ),
        );
      } else if (cleanup == ChatGptRemoteCleanup.noneKnown) {
        children.add(
          changeAction(
            'Forget association',
            ChatGptChangeIntent.forget,
            ticket,
          ),
        );
      }
    }
  }
}

String _authConsent(ChatGptAuthorizationIntent intent) {
  if (intent == ChatGptAuthorizationIntent.initial) {
    return 'Create a registration for this saved provider and sign in to ChatGPT in your system browser. Review the permissions OpenAI offers, including whether ADELE can use your ChatGPT plan.';
  }
  if (intent == ChatGptAuthorizationIntent.reconnect) {
    return "Reuse this provider's registration and sign in to the same ChatGPT account in your browser. To connect a different account, create another provider.";
  }
  if (intent == ChatGptAuthorizationIntent.enablePlan) {
    return 'Ask OpenAI for plan permission for this connected account. If granted, eligible AI requests and supplied context can be sent to OpenAI using your ChatGPT plan. Review your choice in the browser.';
  }
  return 'Start a fresh authorization to recover the interrupted connection. The previous attempt may already have had an effect. Review the account and permissions in your browser.';
}

String _changeConsent(ChatGptChangeIntent intent) {
  if (intent == ChatGptChangeIntent.reconcile) {
    return 'Check what was saved in protected storage after an uncertain write. This does not start a new browser authorization.';
  }
  if (intent == ChatGptChangeIntent.signOut) {
    return 'Sign out on this device and ask OpenAI to revoke known renewable sessions. The registration, provider record and Model Presets are retained.';
  }
  if (intent == ChatGptChangeIntent.recoverSignOut) {
    return 'Recover the interrupted operation by signing out locally and revoking known renewable sessions. Earlier remote access may remain active.';
  }
  if (intent == ChatGptChangeIntent.forgetLocal) {
    return 'Remove only the local association and any retained registration. Remote disconnection cannot be established. Disconnect ADELE in ChatGPT Settings. This does not delete the provider record; signing in again may require a new registration.';
  }
  return 'Remove the local association and retained registration. This does not delete the provider record or disconnect an app remotely. Signing in again may require a new registration.';
}

String _confirmLabel(ChatGptChangeIntent intent) {
  if (intent == ChatGptChangeIntent.reconcile) return 'Confirm reconciliation';
  if (intent == ChatGptChangeIntent.signOut) return 'Confirm sign-out';
  if (intent == ChatGptChangeIntent.recoverSignOut) {
    return 'Confirm recovery sign-out';
  }
  if (intent == ChatGptChangeIntent.forgetLocal) {
    return 'Confirm local-only removal';
  }
  return 'Confirm Forget';
}
