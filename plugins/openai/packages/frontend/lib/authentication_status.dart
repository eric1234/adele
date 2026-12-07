import 'package:adele_ui/owning_backend_bridge.dart';
import 'package:flutter/material.dart';
import 'package:openai_contract/chatgpt_authentication.dart';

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

class _AuthenticationStatusState extends State<_AuthenticationStatus> {
  List<String> lines = <String>[];
  bool pending = false;
  bool disposed = false;

  @override
  void dispose() {
    disposed = true;
    super.dispose();
  }

  Future<void> checkStatus() async {
    if (disposed || pending) return;
    setState(() {
      pending = true;
    });
    final ChatGptAuthenticationServiceClient client = widget.client;
    final result = await settleOwningBackendOperation(
      client.readStatus(widget.record),
    );
    if (disposed) return;
    final next = result[0] == true
        ? _statusLines(result[1] as ChatGptStatus)
        : <String>[_unavailable];
    setState(() {
      lines = next;
      pending = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (pending) return Text('Checking local status...');
    final children = <Widget>[Text('On this device')];
    for (final line in lines) {
      children.add(Text(line));
    }
    children.add(
      TextButton(onPressed: () => checkStatus(), child: Text('Check status')),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}

const _unavailable = 'Local authentication status is unavailable.';

List<String> _statusLines(ChatGptStatus status) {
  final state = status.state;
  final access = status.planAccess;
  if ((state == ChatGptAuthState.planAuthorized) !=
      (access != ChatGptPlanAccess.notApplicable)) {
    return <String>[_unavailable];
  }
  final lines = <String>[];
  if (state == ChatGptAuthState.notConfigured ||
      state == ChatGptAuthState.unregistered) {
    lines.add('No ChatGPT account connected.');
  } else if (state == ChatGptAuthState.signedOut) {
    lines.add('Signed out of ChatGPT.');
  } else if (state == ChatGptAuthState.identityOnly) {
    lines.add('Signed in. ChatGPT plan use is not authorized.');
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
      return <String>[_unavailable];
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
  } else if (state == ChatGptAuthState.busy ||
      state == ChatGptAuthState.captureCapacity) {
    lines.add('Authentication is busy. Check again later.');
  } else if (state == ChatGptAuthState.recordUnavailable) {
    lines.add('This saved ChatGPT provider is unavailable.');
  } else if (state == ChatGptAuthState.staleConfiguration) {
    lines.add(
      'The saved provider has changed. Reload Settings to check again.',
    );
  } else {
    lines.add(_unavailable);
  }
  if (status.remoteCleanup == ChatGptRemoteCleanup.pending) {
    lines.add('Earlier ChatGPT sessions are still pending cleanup.');
  } else if (status.remoteCleanup == ChatGptRemoteCleanup.unconfirmed) {
    lines.add(
      'Earlier access may still be active. Review connected apps in ChatGPT Settings.',
    );
  }
  return lines;
}
