import 'package:agent_kernel/agent_kernel.dart';

/// Terminal Run evidence established only by the host's admission check.
final class ModelInvocationLimitReached implements Exception {
  const ModelInvocationLimitReached._(this.maximum);

  final int maximum;

  String get summary =>
      'Model invocation limit reached. This Run stopped '
      'after reaching its limit of $maximum model '
      '${maximum == 1 ? 'invocation' : 'invocations'}.';
}

Never refuseModelInvocation(AgentRun run, int maximum) {
  run.fail(ModelInvocationLimitReached._(maximum));
  // The strategy cannot replay the host's failure object in another Run.
  throw const InvalidRunOperation('The Run has no model invocations left.');
}
