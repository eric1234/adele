import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:openai_model_provider_backend/src/siwc_http.dart';

import 'src/cache_comparison.dart';

const _confirmation = 'Run two billable API requests';

Future<void> main(List<String> args) async {
  final stop = Completer<void>();
  final signals = <StreamSubscription<ProcessSignal>>[];
  void cancel(ProcessSignal _) {
    if (!stop.isCompleted) stop.complete();
  }

  try {
    signals.add(ProcessSignal.sigint.watch().listen(cancel));
    if (!Platform.isWindows) {
      signals.add(ProcessSignal.sigterm.watch().listen(cancel));
    }
    exitCode = await runApiKeyControl(
      args,
      environment: Platform.environment,
      interactive:
          stdin.hasTerminal && stdout.hasTerminal && stderr.hasTerminal,
      lines: stdin.transform(utf8.decoder).transform(const LineSplitter()),
      report: stdout.writeln,
      cancelled: stop.future,
    );
  } catch (_) {
    // Never include exceptions, terminal input, arguments or stack traces.
    exitCode = 1;
    stderr.writeln('API cache control stopped.');
  } finally {
    for (final signal in signals) {
      await signal.cancel();
    }
  }
}

Future<int> runApiKeyControl(
  List<String> args, {
  required Map<String, String> environment,
  required bool interactive,
  required Stream<String> lines,
  required void Function(String) report,
  required Future<void> cancelled,
  Timer Function(Duration, void Function()) startTimer = Timer.new,
}) async {
  if (args.length != 1 ||
      args.single != 'live' ||
      !interactive ||
      const [
        'CI',
        'SSH_CONNECTION',
        'SSH_CLIENT',
        'SSH_TTY',
      ].any(environment.containsKey) ||
      environment['ADELE_OPENAI_API_CACHE_CONTROL'] != '1') {
    report(
      'Requires live, a local interactive terminal outside CI and ADELE_OPENAI_API_CACHE_CONTROL=1.',
    );
    return 64;
  }
  final key = environment['OPENAI_API_KEY'];
  if (key == null ||
      key.isEmpty ||
      key.codeUnits.any((c) => c < 0x21 || c > 0x7e)) {
    report('A valid process-only OPENAI_API_KEY is required.');
    return 64;
  }

  report(
    'Two potentially billable OpenAI API submissions: $cacheComparisonModel, '
    'synthetic input, 15-second pause, 256 output tokens per call including reasoning. '
    r'Estimated $0.08048 for 6000 input and 512 output tokens, not a spending cap. '
    'No retries. Ctrl-C stops the control.',
  );
  report('Type "$_confirmation" to continue; anything else skips.');
  final input = StreamIterator(lines);
  // Only the bounded Responses POST is shared. No SIWC session, discovery,
  // refresh, saved record or configurable endpoint participates in this run.
  final http = SiwcHttp();
  var stopped = false;
  unawaited(
    cancelled.then((_) {
      stopped = true;
      http.close();
    }),
  );
  try {
    final received = await Future.any([
      input.moveNext(),
      cancelled.then<bool>((_) => throw SiwcFailure.cancelled),
    ]);
    if (!received || input.current != _confirmation) {
      report('Skipped. No submissions.');
      return 0;
    }
    await runCachePair(
      http,
      apiKey: true,
      authorize: () {
        if (stopped) throw SiwcFailure.cancelled;
        return key;
      },
      validate: null,
      containsPrivateValue: (id) => id.contains(key),
      safeModelId: (model) => model.length <= 256 && !model.contains(key),
      cancelled: cancelled,
      onDiagnostic: report,
      startTimer: startTimer,
    );
    return 0;
  } on SiwcFailure catch (failure) {
    report('API cache control stopped: ${failure.name}.');
    return 1;
  } catch (_) {
    report('API cache control stopped.');
    return 1;
  } finally {
    http.close();
    await input.cancel();
  }
}
