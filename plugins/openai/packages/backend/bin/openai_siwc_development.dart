import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_model_provider/adele_model_catalog.dart';
import 'package:openai_model_provider_backend/src/openai_browser_launcher.dart'
    show DesktopOpenAiBrowserLauncher;
import 'package:openai_model_provider_backend/src/siwc_auth.dart';
import 'package:openai_model_provider_backend/src/siwc_authorization.dart';
import 'package:openai_model_provider_backend/src/siwc_host_id.dart';
import 'package:openai_model_provider_backend/src/siwc_http.dart';
import 'package:openai_model_provider_backend/src/siwc_probe.dart';
import 'package:openai_model_provider_backend/src/siwc_session.dart';

import 'src/siwc_cache_comparison.dart';
import 'src/siwc_text_validation.dart';
import 'src/siwc_tool_continuation.dart';

const _manage =
    'Manage usage: https://chatgpt.com/settings/usage. '
    'To disconnect ADELE, review your connections in ChatGPT Settings.';

enum SiwcDevelopmentMode {
  probe,
  returning,
  tools,
  renewal,
  catalog,
  cacheComparison,
  cacheSessionIdHeader,
}

({SiwcDevelopmentMode mode, String? model})? siwcDevelopmentOptions(
  List<String> args,
) => switch (args) {
  ['live'] => (mode: SiwcDevelopmentMode.probe, model: null),
  ['live', '--returning'] => (mode: SiwcDevelopmentMode.returning, model: null),
  ['live', '--tool-continuation'] => (
    mode: SiwcDevelopmentMode.tools,
    model: null,
  ),
  ['live', '--renewal'] => (mode: SiwcDevelopmentMode.renewal, model: null),
  ['live', '--catalog'] => (mode: SiwcDevelopmentMode.catalog, model: null),
  ['live', '--cache-comparison'] => (
    mode: SiwcDevelopmentMode.cacheComparison,
    model: null,
  ),
  ['live', '--cache-comparison', '--session-id-header'] => (
    mode: SiwcDevelopmentMode.cacheSessionIdHeader,
    model: null,
  ),
  ['live', '--tool-continuation', '--model', final model]
      when model.isNotEmpty && !model.startsWith('-') =>
    (mode: SiwcDevelopmentMode.tools, model: model),
  ['live', '--renewal', '--model', final model]
      when model.isNotEmpty && !model.startsWith('-') =>
    (mode: SiwcDevelopmentMode.renewal, model: model),
  ['live', '--catalog', '--model', final model]
      when model.isNotEmpty && !model.startsWith('-') =>
    (mode: SiwcDevelopmentMode.catalog, model: model),
  _ => null,
};

Future<void> main(List<String> args) async {
  final options = siwcDevelopmentOptions(args);
  if (options == null) {
    stderr.writeln(
      'Usage: dart run bin/openai_siwc_development.dart live '
      '[--returning | --cache-comparison [--session-id-header] | '
      '--tool-continuation [--model <visible-slug>] | '
      '--renewal [--model <visible-slug>] | --catalog [--model <visible-slug>]]',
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
  SiwcHttp? probeHttp;
  SiwcAttempt? attempt;
  SiwcToolContinuation? tools;
  SiwcTextValidation? textValidation;
  SiwcAuth? auth;
  String? proofHost;
  final signals = <StreamSubscription<ProcessSignal>>[];
  void stop(ProcessSignal _) {
    if (!interrupted.isCompleted) interrupted.complete();
    attempt?.cancel();
    tools?.cancel();
    textValidation?.cancel();
    probeHttp?.close();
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
    final sessionIdHeader =
        options.mode == SiwcDevelopmentMode.cacheSessionIdHeader;
    if (sessionIdHeader) {
      stdout.writeln(
        'OpenAI can link the two synthetic requests using a fresh random '
        'identifier sent only on those requests. ADELE does not save it.',
      );
    }
    stdout.writeln(_manage);
    if (!await confirm('Continue with ChatGPT')) return;

    final hostId = loadSiwcHostId(siwcDevelopmentDirectory());
    Future<SiwcSession> authorize(
      SiwcRegistration? registration,
      SiwcSession? previous,
    ) async {
      if (interrupted.isCompleted) throw SiwcFailure.cancelled;
      attempt = startSiwcAuthorization(
        browser: const DesktopOpenAiBrowserLauncher(),
        hostId: hostId,
        returning: previous,
        returningRegistration: registration,
      );
      try {
        final verified = await attempt!.result;
        stdout.writeln(
          'Identity verified. ChatGPT plan authorization: ${verified.planAuthorized ? 'granted' : 'not granted'}.',
        );
        return verified;
      } finally {
        attempt = null;
      }
    }

    var session = await authorize(null, null);
    final owner = auth = SiwcAuth(session);
    if (options.mode == SiwcDevelopmentMode.returning &&
        await confirm('Sign in again with this registration')) {
      session = await owner.reauthorize(authorize);
    }
    final renewal = options.mode == SiwcDevelopmentMode.renewal;
    final catalog = options.mode == SiwcDevelopmentMode.catalog;
    final comparison =
        options.mode == SiwcDevelopmentMode.cacheComparison || sessionIdHeader;
    if (!session.planAuthorized) {
      if (renewal || catalog || comparison) exitCode = 1;
      stdout.writeln(
        'No plan-funded probe is available. No model discovery or inference was sent.',
      );
      return;
    }
    if (comparison) {
      stdout.writeln(
        'Discover visible models and send up to two gpt-6.3-astra requests '
        'using your ChatGPT plan or applicable credits. Only synthetic text; '
        'after validating the first response, wait 15 seconds before repeating '
        'with a diagnostic reference to it. '
        'Estimated total: 4000-6000 input and under 1000 output tokens including '
        'reasoning, not a hard limit. No retries. Ctrl-C stops the proof and '
        'starts cleanup. $_manage',
      );
      await runSiwcCacheComparison(
        probeHttp = SiwcHttp(),
        owner.bind(),
        session,
        sessionIdHeader: sessionIdHeader,
        confirm: confirm,
        cancelled: interrupted.future,
        onDiagnostic: stdout.writeln,
      );
      return;
    }
    if (renewal || catalog) {
      if (session.refreshToken == null) {
        exitCode = 1;
        stdout.writeln(
          'No renewable credential was issued. No model discovery or inference was sent.',
        );
        return;
      }
      stdout.writeln(
        renewal
            ? 'The renewal proof waits up to 65 minutes for the verified token to approach expiry. '
                  'It will rotate the renewable credential, discover visible models, and send '
                  'one fixed text prompt using your ChatGPT plan or applicable credits.'
            : 'The catalog proof will measure credential byte counts in memory, request visible models '
                  'and send one fixed text prompt using your ChatGPT plan or applicable credits. '
                  'Authorization may be renewed near expiry.',
      );
      stdout.writeln(
        'One transport interruption before output may be retried. '
        'No project data is sent. Ctrl-C stops the proof and starts cleanup. $_manage',
      );
      if (!await confirm(renewal ? 'Run renewal proof' : 'Run catalog proof')) {
        return;
      }
      if (interrupted.isCompleted) throw SiwcFailure.cancelled;
      textValidation = SiwcTextValidation();
      proofHost = hostId;
      await textValidation.run(
        owner,
        session,
        requireRenewal: renewal,
        model: options.model,
        onDiagnostic: stdout.writeln,
      );
      return;
    }
    if (options.mode == SiwcDevelopmentMode.tools) {
      stdout.writeln(
        'Using ChatGPT plan. The tool validation will discover visible models '
        'and send up to two model invocations using your plan or applicable credits. '
        'Authorization may be renewed near expiry. Each invocation may retry '
        'one transport interruption before publishing output. '
        'OpenAI receives a fixed prompt, two harmless tool definitions, and the '
        'returned items and local validation receipts for continuation. No '
        'project data is sent and no project tools run. $_manage',
      );
      if (!await confirm('Run tool continuation')) return;
      if (interrupted.isCompleted) throw SiwcFailure.cancelled;
      tools = SiwcToolContinuation();
      await tools.run(
        owner.bind(),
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
    if (interrupted.isCompleted) throw SiwcFailure.cancelled;
    final result = await runSiwcProbe(
      probeHttp = SiwcHttp(onProbeDiagnostic: stdout.writeln),
      session,
      onDiagnostic: stdout.writeln,
    );
    stdout.writeln(
      'Model discovery and streamed assistant response completed. '
      'Requested: ${result.requestedModel}; service-reported: ${result.effectiveModel ?? 'not reported'}.',
    );
  } on ModelCatalogFailure catch (failure) {
    stderr.writeln(
      'SIWC catalog stopped: ${failure.code}. ${failure.message} $_manage',
    );
    exitCode = 1;
  } on SiwcFailure catch (failure) {
    stderr.writeln('SIWC validation stopped: ${failure.name}. $_manage');
    exitCode = 1;
  } catch (_) {
    stderr.writeln('SIWC validation could not be completed. $_manage');
    exitCode = 1;
  } finally {
    probeHttp?.close();
    try {
      if (auth != null) {
        switch (await closeSiwcDevelopmentSession(auth)) {
          case SiwcRevocation.confirmed:
            stdout.writeln(
              'Renewable session revocation confirmed. The client registration remains.',
            );
          case SiwcRevocation.noRefreshToken:
            if (proofHost != null) exitCode = 1;
            stdout.writeln(
              'No renewable credential remains locally. The client registration remains.',
            );
          case SiwcRevocation.unconfirmed:
            stderr.writeln('Remote revocation not confirmed. $_manage');
            exitCode = 1;
        }
      }
      if (proofHost != null) {
        if (await siwcHostOnlyState(siwcDevelopmentDirectory(), proofHost)) {
          stdout.writeln(
            'Development state verified: only the host ID and empty lock remain.',
          );
        } else {
          stderr.writeln(
            'Could not confirm host-only development state. Review your local SIWC state directory.',
          );
          exitCode = 1;
        }
      }
    } on SiwcFailure catch (failure) {
      stderr.writeln('SIWC cleanup not confirmed: ${failure.name}. $_manage');
      exitCode = 1;
    } catch (_) {
      stderr.writeln('SIWC cleanup not confirmed. $_manage');
      exitCode = 1;
    } finally {
      await lines.cancel();
      for (final signal in signals) {
        await signal.cancel();
      }
    }
  }
}

/// These interactive proofs explicitly sign out, even after an interrupted
/// exchange. Revoking known tokens does not confirm cleanup of unknown ones.
Future<SiwcRevocation> closeSiwcDevelopmentSession(SiwcAuth owner) async {
  try {
    return await owner.signOut();
  } on SiwcFailure catch (reason) {
    if (reason != SiwcFailure.recoveryRequired) rethrow;
    return await owner.signOut(recovery: true);
  } finally {
    await owner.retire();
  }
}

/// Verify just this CLI's private directory, not OS or browser storage. Do not
/// modify state, traverse links, or inspect/report any unexpected entry.
Future<bool> siwcHostOnlyState(Directory directory, String expectedHost) async {
  if (!validSiwcHostId(expectedHost)) return false;
  var host = false, lock = false;
  try {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File) return false;
      switch (entry.uri.pathSegments.last) {
        case 'host-id':
          final bytes = await entry
              .openRead(0, expectedHost.length + 1)
              .expand((s) => s)
              .toList();
          host = String.fromCharCodes(bytes) == expectedHost;
        case 'host-id.lock':
          lock = await entry.length() == 0;
        default:
          return false;
      }
    }
    return host && lock;
  } on FileSystemException {
    return false;
  }
}
