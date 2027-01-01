import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_product/adele_product.dart';
import 'package:test/test.dart';

void main() {
  test('external file targets preserve literal segments and origin', () {
    final environment = EnvironmentId('env/A %2F?#\u00e9');
    const path = 'a b/\u96ea/%2F/%2e%2e/#?';
    EffectTarget target(String input) => EffectTarget.externalFile(
      environment,
      EnvironmentFileAddress.parse(input),
    );
    final home = target('~/$path');
    expect(home.scope, FileSystemScope.external);
    expect(
      home.uri.toString(),
      'adele-external-file:/environment:env%2FA%20%252F%3F%23%C3%A9/'
      'home/a%20b/%E9%9B%AA/%252F/%252e%252e/%23%3F',
    );
    expect(home.uri.pathSegments, [
      'environment:${environment.value}',
      'home',
      ...path.split('/'),
    ]);
    expect(EffectTarget.fromJson(home.toJson()).uri, home.uri);
    expect(target('/$path').uri, isNot(home.uri));
    expect(target('/~/$path').uri, isNot(home.uri));
    expect(() => target('./~/$path'), throwsFormatException);
    for (final id in ['.', '..']) {
      final uri = EffectTarget.externalFile(
        EnvironmentId(id),
        EnvironmentFileAddress.parse('/x'),
      ).uri;
      expect(uri.pathSegments, ['environment:$id', 'filesystemRoot', 'x']);
    }
  });

  test('only a canonical path can bind a single-file description', () {
    final environment = EnvironmentId('env');
    final effects = EffectDescription(
      effects: [ToolEffect.fileRead],
      targets: [
        EffectTarget.externalFile(
          environment,
          EnvironmentFileAddress.parse('~/x'),
        ),
      ],
      summary: 'Inspect',
    );
    for (final path in [null, 42, '~/./x', '~//x', '~/../x', './~/x']) {
      expect(
        () => SingleFileReadTool.externalRequest(
          environment,
          CanonicalToolArguments({'path': path}),
          effects,
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'execution context retains opaque invocation identity and rejects blanks',
    () {
      final runId = RunId('run');
      final sessionId = SessionId('session');
      final context = ToolExecutionContext(
        runId: runId,
        sessionId: sessionId,
        toolInvocationId: 'opaque/host:invocation-2',
      );
      expect(context.runId, same(runId));
      expect(context.sessionId, same(sessionId));
      expect(context.toolInvocationId, 'opaque/host:invocation-2');
      for (final invalid in ['', ' \n']) {
        expect(
          () => ToolExecutionContext(
            runId: runId,
            sessionId: sessionId,
            toolInvocationId: invalid,
          ),
          throwsFormatException,
        );
      }
    },
  );

  test('model definitions retain immutable structured schemas', () {
    final ModelToolDefinition definition = ModelToolDefinition(
      alias: 'inspect',
      description: 'Inspect a resource.',
      argumentsSchema: const <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'uri': <String, Object?>{'type': 'string'},
        },
      },
    );

    expect(definition.alias, 'inspect');
    expect(
      () => definition.argumentsSchema['type'] = 'array',
      throwsUnsupportedError,
    );
  });

  test('tool outcomes keep model content separate from host data', () {
    final ToolOutcome outcome = ToolOutcome(
      disposition: ToolOutcomeDisposition.success,
      effectCertainty: EffectCertainty.knownOccurred,
      modelContent: 'Inspection complete.',
      hostData: const <String, Object?>{'privateDiagnostic': 'host-only'},
    );

    expect(outcome.modelContent, isNot(contains('host-only')));
    expect(outcome.hostData['privateDiagnostic'], 'host-only');
  });

  test('effect descriptions represent file mutation explicitly', () {
    final EffectDescription description = EffectDescription(
      effects: const <ToolEffect>[ToolEffect.fileMutation],
      targets: <EffectTarget>[
        EffectTarget(
          uri: Uri.parse('adele-environment:/environment-1/source.dart'),
          scope: FileSystemScope.workspace,
        ),
      ],
      summary: 'Patch Environment file source.dart.',
    );

    expect(description.effects, <ToolEffect>{ToolEffect.fileMutation});
    expect(description.targets.single.scope, FileSystemScope.workspace);
    expect(
      description.targets.single.uri.toString(),
      'adele-environment:/environment-1/source.dart',
    );
  });

  test('only file descriptions require nonempty, fully scoped targets', () {
    final uri = Uri.parse('environment:/source');
    final file = EffectTarget(uri: uri, scope: FileSystemScope.external);
    final other = EffectTarget(uri: uri, scope: null);
    EffectDescription describe(
      List<ToolEffect> effects,
      List<EffectTarget> targets,
    ) => EffectDescription(
      effects: effects,
      targets: targets,
      summary: 'Inspect',
    );
    for (final effects in [
      [ToolEffect.fileRead],
      [ToolEffect.fileMutation],
      [ToolEffect.fileRead, ToolEffect.fileMutation],
    ]) {
      expect(() => describe(effects, []), throwsFormatException);
      expect(() => describe(effects, [file, other]), throwsFormatException);
      expect(describe(effects, [file]).targets.single, file);
    }
    for (final effects in [
      <ToolEffect>[],
      [ToolEffect.resourceInspection],
      [ToolEffect.processExecution],
      [ToolEffect.externalServiceInvocation],
    ]) {
      expect(() => describe(effects, [file]), throwsFormatException);
      expect(describe(effects, [other]).targets.single.scope, isNull);
    }
    expect(
      () => describe([ToolEffect.fileRead, ToolEffect.fileRead], [file]),
      throwsFormatException,
    );
    expect(
      () => EffectTarget(uri: Uri.parse('relative'), scope: null),
      throwsFormatException,
    );
    final targets = [file, other, file];
    final mixed = describe([
      ToolEffect.fileRead,
      ToolEffect.processExecution,
    ], targets);
    targets.clear();
    expect(mixed.targets, [file, other, file]);
    expect(mixed.targets.clear, throwsUnsupportedError);
  });

  test('tool progress distinguishes status and process output', () {
    final ToolProgress status = ToolProgress(content: 'Working');
    final ToolProgress stdout = ToolProgress(
      kind: ToolProgressKind.stdout,
      content: '\n',
    );
    final ToolProgress stderr = ToolProgress(
      kind: ToolProgressKind.stderr,
      content: '\u0000',
    );

    expect(status.kind, ToolProgressKind.status);
    expect(stdout.content, '\n');
    expect(stderr.content, '\u0000');
    expect(() => ToolProgress(content: ''), throwsFormatException);
  });
}
