import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/openai_chatgpt_auth.dart'
    show DesktopOpenAiBrowserLauncher;
import 'package:openai_model_provider_backend/src/siwc_authorization.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_probe.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';

import 'src/siwc_tool_continuation.dart';

const _manage =
    'Manage usage: https://chatgpt.com/settings/usage. '
    'To disconnect ADELE, review your connections in ChatGPT Settings.';

({bool returning, bool tools, String? model})? siwcDevelopmentOptions(
  List<String> args,
) => switch (args) {
  ['live'] => (returning: false, tools: false, model: null),
  ['live', '--returning'] => (returning: true, tools: false, model: null),
  ['live', '--tool-continuation'] => (
    returning: false,
    tools: true,
    model: null,
  ),
  ['live', '--tool-continuation', '--model', final model]
      when model.isNotEmpty && !model.startsWith('-') =>
    (returning: false, tools: true, model: model),
  _ => null,
};

Future<void> main(List<String> args) async {
  final options = siwcDevelopmentOptions(args);
  if (options == null) {
    stderr.writeln(
      'Usage: dart run bin/openai_siwc_development.dart live '
      '[--returning | --tool-continuation [--model <visible-slug>]]',
    );
    exitCode = 64;
    return;
  }
  if (!stdin.hasTerminal ||
      !stdout.hasTerminal ||
      Platform.environment.containsKey('CI')) {
    stderr.writeln(
      'Live validation requires your own interactive local terminal, outside CI.',
    );
    exitCode = 1;
    return;
  }

  final lines = StreamIterator(
    stdin.transform(utf8.decoder).transform(const LineSplitter()),
  );
  final interrupted = Completer<void>();
  final probeHttp = SiwcHttp(onProbeDiagnostic: stdout.writeln);
  SiwcAttempt? attempt;
  SiwcToolContinuation? tools;
  final sessions = <SiwcSession>[];
  final signals = <StreamSubscription<ProcessSignal>>[];
  void stop(ProcessSignal _) {
    if (!interrupted.isCompleted) interrupted.complete();
    attempt?.cancel();
    tools?.cancel();
    probeHttp.close();
  }

  Future<bool> confirm(String phrase) async {
    if (interrupted.isCompleted) throw SiwcFailure.cancelled;
    stdout.writeln('Type "$phrase" to continue; anything else skips.');
    final received = await Future.any([
      lines.moveNext(),
      interrupted.future.then<bool>((_) => throw SiwcFailure.cancelled),
    ]);
    return received && lines.current == phrase;
  }

  try {
    signals.add(ProcessSignal.sigint.watch().listen(stop));
    if (!Platform.isWindows) {
      signals.add(ProcessSignal.sigterm.watch().listen(stop));
    }
    stdout.writeln(
      'Developer test only. Stop unless the maintainer has established '
      'ADELE\'s eligibility, rights, and applicable SIWC terms, and presented '
      'the required privacy notice. This command does not establish those prerequisites.',
    );
    stdout.writeln(
      'OpenAI will receive ADELE\'s name and an opaque host ID. '
      'ADELE requests your identity and optional ChatGPT plan use, not chat history. '
      'Only the host ID is saved. Each fresh process can create another registration.',
    );
    stdout.writeln(_manage);
    if (!await confirm('Continue with ChatGPT')) return;

    final hostId = loadSiwcHostId(siwcDevelopmentDirectory());
    Future<void> authorize(SiwcSession? previous) async {
      if (interrupted.isCompleted) throw SiwcFailure.cancelled;
      attempt = startSiwcAuthorization(
        browser: const DesktopOpenAiBrowserLauncher(),
        hostId: hostId,
        returning: previous,
      );
      try {
        final verified = await attempt!.result;
        // Retain earlier renewable sessions for cleanup too.
        sessions.add(verified);
        stdout.writeln(
          'Identity verified. ChatGPT plan authorization: ${verified.planAuthorized ? 'granted' : 'not granted'}.',
        );
      } finally {
        attempt = null;
      }
    }

    await authorize(null);
    if (options.returning &&
        await confirm('Sign in again with this registration')) {
      await authorize(sessions.last);
    }
    if (!sessions.last.planAuthorized) {
      stdout.writeln(
        'No plan-funded probe is available. No model discovery or inference was sent.',
      );
      return;
    }
    if (options.tools) {
      stdout.writeln(
        'Using ChatGPT plan. The tool validation will discover visible models '
        'and send up to two model invocations using your plan or applicable credits. '
        'Each invocation may retry one transport interruption before publishing output. '
        'OpenAI receives a fixed prompt, two harmless tool definitions, and the '
        'returned items and local validation receipts for continuation. No '
        'project data is sent and no project tools run. $_manage',
      );
      if (!await confirm('Run tool continuation')) return;
      if (interrupted.isCompleted) throw SiwcFailure.cancelled;
      tools = SiwcToolContinuation(probeHttp);
      await tools.run(
        sessions.last,
        model: options.model,
        onDiagnostic: stdout.writeln,
      );
      return;
    }
    stdout.writeln(
      'Using ChatGPT plan. The probe will request the available models '
      'and send one short, fixed text prompt to OpenAI using your ChatGPT plan '
      'or applicable credits. No project data is sent. $_manage',
    );
    if (!await confirm('Run one probe')) return;
    final result = await runSiwcProbe(
      probeHttp,
      sessions.last,
      onDiagnostic: stdout.writeln,
    );
    stdout.writeln(
      'Model discovery and streamed assistant response completed. '
      'Requested: ${result.requestedModel}; service-reported: ${result.effectiveModel ?? 'not reported'}.',
    );
  } on SiwcFailure catch (failure) {
    stderr.writeln('SIWC validation stopped: ${failure.name}. $_manage');
    exitCode = 1;
  } catch (_) {
    stderr.writeln('SIWC validation could not be completed. $_manage');
    exitCode = 1;
  } finally {
    probeHttp.close();
    final cleanupHttp = SiwcHttp();
    try {
      while (sessions.isNotEmpty) {
        final latest = sessions.removeLast();
        // A returning sign-in can reissue the same renewable credential.
        sessions.removeWhere(
          (s) =>
              s.refreshToken == latest.refreshToken &&
              s.registration.clientId == latest.registration.clientId,
        );
        switch (await endSiwcTestSession(cleanupHttp, latest)) {
          case SiwcTestCleanup.confirmed:
            stdout.writeln(
              'Renewable session revocation confirmed. The client registration remains.',
            );
          case SiwcTestCleanup.noRefreshToken:
            stdout.writeln(
              'No renewable credential was issued. The client registration remains.',
            );
          case SiwcTestCleanup.unconfirmed:
            stderr.writeln('Remote revocation not confirmed. $_manage');
            exitCode = 1;
        }
      }
    } finally {
      sessions.clear();
      cleanupHttp.close();
      await lines.cancel();
      for (final signal in signals) {
        await signal.cancel();
      }
    }
  }
}

enum SiwcTestCleanup { noRefreshToken, confirmed, unconfirmed }

/// Bounded, best-effort cleanup, not production logout or registration deletion.
Future<SiwcTestCleanup> endSiwcTestSession(
  SiwcHttp http,
  SiwcSession session, {
  Duration backoff = const Duration(milliseconds: 500),
}) async {
  final token = session.refreshToken;
  if (token == null) return SiwcTestCleanup.noRefreshToken;
  for (var attempt = 0; attempt < 2; attempt++) {
    try {
      await http.revoke(token, session.registration.clientId);
      return SiwcTestCleanup.confirmed;
    } catch (e) {
      if (attempt == 0 &&
          (e == SiwcFailure.temporary || e == SiwcFailure.deadline)) {
        await Future<void>.delayed(backoff);
      } else {
        break;
      }
    }
  }
  return SiwcTestCleanup.unconfirmed;
}
