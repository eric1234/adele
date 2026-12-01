import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../test/support/agent_capability_adapters.dart';
import '../../../test/support/resource_inspector_binding_fixture.dart';

void main() {
  test('ResourceInspector validates its exact argument shape', () {
    final ResourceInspectorToolExecutable executable =
        ResourceInspectorToolExecutable(resourceBinding());
    expect(
      executable.validateAndNormalize(const <String, Object?>{
        'uri': 'file:///tmp/example.dart',
      }).snapshot,
      const <String, Object?>{'uri': 'file:///tmp/example.dart'},
    );
    for (final Map<String, Object?> invalid in <Map<String, Object?>>[
      const <String, Object?>{},
      const <String, Object?>{'uri': 42},
      const <String, Object?>{'uri': 'relative/path'},
      const <String, Object?>{'uri': 'file:///tmp/example.dart', 'extra': true},
    ]) {
      expect(
        () => executable.validateAndNormalize(invalid),
        throwsA(isA<ToolArgumentValidationException>()),
      );
    }
  });

  test('ResourceInspector unavailable endpoint does not dispatch', () async {
    final UnusedResourceChannel channel = UnusedResourceChannel();
    bool available = true;
    final ResourceInspectorToolExecutable executable =
        ResourceInspectorToolExecutable(
          resourceBinding(channel: channel, isAvailable: () => available),
        );
    final CanonicalToolArguments arguments = executable.validateAndNormalize(
      const <String, Object?>{'uri': 'file:///tmp/example.dart'},
    );
    available = false;
    final ToolOutcome outcome =
        (await executable
                    .execute(
                      arguments,
                      ToolExecutionContext(
                        runId: RunId('run-1'),
                        sessionId: SessionId('session-1'),
                        toolInvocationId: 'tool-1',
                      ),
                    )
                    .single
                as ToolExecutionTerminal)
            .outcome;
    expect(outcome.failureKind, ToolFailureKind.infrastructure);
    expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
    expect(channel.requestCount, 0);
  });
}
