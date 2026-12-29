import 'dart:io';

String _formatElapsed(Duration duration) {
  final milliseconds = duration.inMilliseconds;
  return milliseconds < 1000
      ? '${milliseconds}ms'
      : '${(milliseconds / 1000).toStringAsFixed(1)}s';
}

String formatValidationTiming({
  required Duration elapsed,
  required Duration execution,
}) =>
    'elapsed ${_formatElapsed(elapsed)} '
    '(preparation ${_formatElapsed(elapsed - execution)}, '
    'execution ${_formatElapsed(execution)})';

void reportBuildTiming(
  String stage,
  Stopwatch timer, [
  String status = 'done',
]) {
  stdout.writeln('==> $stage [$status, ${_formatElapsed(timer.elapsed)}]');
}

Future<T> timeBuildStage<T>(String stage, Future<T> Function() action) async {
  final timer = Stopwatch()..start();
  var status = 'failed';
  try {
    final value = await action();
    status = 'done';
    return value;
  } finally {
    reportBuildTiming(stage, timer, status);
  }
}
