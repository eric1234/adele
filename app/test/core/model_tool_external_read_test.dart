import 'dart:async';
import 'dart:convert';

import 'package:adele_capabilities/adele_capabilities.dart' show ProviderId;
import 'package:adele_contract/adele_contract.dart' show AdeleProtocolException;
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_desktop/core/orchestration_host.dart';
import 'package:adele_desktop/core/tool_authorization_policy_composer.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixed_tool_policy.dart';
import '../support/model_tool_host_fixture.dart';

const _home = '~/.pub-cache/pkg/lib/widget.dart';
const _root = '/.pub-cache/pkg/lib/widget.dart';
const _text = '\ufeffwidget \u96ea\r\n';
final _extensionId = ExtensionId('dev.test.single-file');
final _providerId = ProviderId('dev.adele.environment.host-test');

void main() {
  late ModelToolHostFixture host;
  late _Provider provider;
  late _Probe tool;
  late ExtensionRegistration registration;
  late ToolCatalog catalog;
  final decisions = <ToolAuthorizationRequest>[];

  ExtensionRegistration register(_Probe probe) {
    final registration = host.extensions.register(
      point: modelToolContributions,
      id: _extensionId,
      value: probe,
    );
    addTearDown(registration.close);
    return registration;
  }

  Future<void> prepare({bool supported = true, bool optIn = true}) async {
    decisions.clear();
    provider = _Provider();
    host = await createModelToolHostFixture(
      selectedProvider: supported
          ? provider
          : ModelToolHostProvider(_providerId),
    );
    addTearDown(host.lifecycle.close);
    tool = optIn ? _SingleFileProbe() : _Probe();
    registration = register(tool);
    catalog = await buildModelToolCatalogForSession(
      sessionId: host.sessionId,
      environmentRuntime: host.runtime,
      extensions: host.extensions,
    );
    expect(tool.readers, isEmpty);
    expect(provider.calls, isEmpty);
  }

  Future<SessionOrchestrationRun> session({
    ToolAuthorizationDecision? decision = ToolAuthorizationDecision.allow,
    String path = _home,
  }) async {
    if (decision != null) {
      addTearDown(
        host.extensions
            .register(
              point: toolAuthorizationPolicies,
              id: ExtensionId('dev.test.policy'),
              value: ToolAuthorizationPolicyContribution(
                evaluate: (request) {
                  decisions.add(request);
                  expect(tool.readers, isEmpty);
                  expect(provider.calls, isEmpty);
                  return decision;
                },
              ),
            )
            .close,
      );
    }
    final runId = RunId('external');
    final execution = await createSessionOrchestrationRun(
      lifecycle: host.lifecycle,
      sessionId: host.sessionId,
      runId: runId,
      maxModelInvocations: 2,
      contextComposer: InferenceContextComposer(host.extensions),
      model: _Model(path),
      toolCatalog: catalog,
      policy: ToolAuthorizationPolicyComposer(
        extensions: host.extensions,
        lifecycle: host.lifecycle,
        session: host.runtime.store.session(host.sessionId)!,
        runId: runId,
      ),
    );
    addTearDown(execution.close);
    return execution;
  }

  // Use the same captured catalog for precise control over listen and cancel.
  Future<ToolExecutionStart> start(String path, {SessionId? sessionId}) async {
    final run = AgentRun(
      id: RunId('run-$path'),
      sessionId: sessionId ?? host.sessionId,
    )..start();
    final resolution = await const ToolInvocationResolver().resolve(
      invocationId: ToolInvocationId('invocation-$path'),
      proposal: _proposal(path),
      tools: catalog.materialize(),
      runId: run.id,
      sessionId: run.sessionId,
    );
    final decision = await const ToolPolicyGate().evaluate(
      invocation: (resolution as ResolvedToolProposal).invocation,
      policy: const FixedToolPolicy(ToolPolicyDecision.allow),
      interruptionId: RunInterruptionId('unused'),
    );
    return run.startToolExecution(decision as ToolExecutionAllowed);
  }

  for (final decision in [
    ToolAuthorizationDecision.allow,
    ToolAuthorizationDecision.ask,
    null,
  ]) {
    test(
      'Session $decision dispatches the retained file once after checkpoint',
      () async {
        await prepare();
        final execution = await session(
          decision: decision,
          path: '~/./.pub-cache/pkg/lib/widget.dart',
        );
        provider.beforeRead = () {
          expect(
            execution.run.journal.records.last.event,
            isA<ToolExecutionStarted>(),
          );
        };
        await execution.start();
        if (decision == ToolAuthorizationDecision.ask) {
          expect(execution.run.state, RunState.waiting);
          expect(provider.calls, isEmpty);
          expect(tool.readers, isEmpty);
          final approval = _resolution(execution, true);
          await execution.resolveApproval(approval);
          await expectLater(
            execution.resolveApproval(approval),
            throwsA(isA<InvalidRunOperation>()),
          );
        }
        expect(execution.run.state, RunState.completed);
        expect(
          execution.lastToolOutcome!.disposition,
          ToolOutcomeDisposition.success,
        );
        expect(tool.descriptions, 1);
        expect(decisions, hasLength(decision == null ? 0 : 1));
        if (decision != null) {
          expect(decisions.single.canonicalArguments['path'], _home);
          expect(decisions.single.effects, same(tool.description));
        }
        expect(provider.calls, [(host.environmentId, _home)]);
        expect(tool.files.single, same(provider.result));
        expect(tool.files.single.text, _text);
        expect(tool.files.single.sizeBytes, utf8.encode(_text).length);
        expect(tool.files.single.revision, 'opaque:42');
        await expectLater(tool.readers.single!(), throwsStateError);
        expect(provider.calls, hasLength(1));
      },
    );
  }

  for (final deny in [true, false]) {
    test('${deny ? 'denial' : 'rejection'} never invokes the tool', () async {
      await prepare();
      final execution = await session(
        decision: deny
            ? ToolAuthorizationDecision.deny
            : ToolAuthorizationDecision.ask,
      );
      await execution.start();
      if (!deny) await execution.resolveApproval(_resolution(execution, false));
      expect(
        execution.lastToolOutcome!.disposition,
        deny
            ? ToolOutcomeDisposition.policyDenied
            : ToolOutcomeDisposition.userRejected,
      );
      expect(decisions, hasLength(1));
      expect(tool.readers, isEmpty);
      expect(provider.calls, isEmpty);
    });
  }

  test('execution-start checkpoint failure issues nothing', () async {
    await prepare();
    final execution = await session();
    tool.onStartValidation = () => unawaited(host.lifecycle.close());
    await expectLater(execution.start(), throwsStateError);
    expect(
      execution.run.journal.records.last.event,
      isA<ToolExecutionStarted>(),
    );
    expect(execution.lastToolOutcome, isNull);
    expect(tool.readers, isEmpty);
    expect(provider.calls, isEmpty);
  });

  for (final mismatch in [
    'file',
    'origin',
    'environment',
    'scope',
    'extra',
    'mixed',
    'uncertain',
  ]) {
    test('inconsistent $mismatch fails before an allowing policy', () async {
      await prepare();
      tool.mismatch = mismatch;
      final execution = await session();
      await execution.start();
      expect(execution.lastToolOutcome!.cause, isA<FormatException>());
      expect(
        execution.lastToolOutcome!.effectCertainty,
        EffectCertainty.knownNotOccurred,
      );
      expect(tool.descriptions, 1);
      expect(decisions, isEmpty);
      expect(tool.readers, isEmpty);
      expect(provider.calls, isEmpty);
    });
  }

  test(
    'one registration distinguishes workspace tilde, home and root',
    () async {
      await prepare();
      await expectLater(
        tool.context.requireHostService<ExternalFileReader>(),
        throwsStateError,
      );
      final ordinary = await tool.context
          .requireHostService<AuthorizedEnvironmentFileReadFacet>();
      expect((await ordinary.readFile('x')).text, provider.sourceText);
      await collectToolExecution((await start('./~/x')).events());
      expect(tool.readers.single, isNull);
      expect(provider.fileEnvironmentIds, [
        host.environmentId,
        host.environmentId,
      ]);
      expect(provider.calls, isEmpty);
      for (final path in ['~/x', '/x']) {
        await collectToolExecution((await start(path)).events());
      }
      expect(provider.calls, [
        (host.environmentId, '~/x'),
        (host.environmentId, '/x'),
      ]);
      await expectLater(
        start('/x', sessionId: SessionId('other')),
        throwsA(isA<ToolEffectDescriptionFailed>()),
      );
      expect(provider.calls, hasLength(2));
    },
  );

  test(
    'an unrelated tool can describe external effects without acquiring a reader',
    () async {
      await prepare(optIn: false);
      tool.mismatch = 'mixed';
      final execution = await session();
      await execution.start();
      expect(
        decisions.single.effects.targets.single.scope,
        FileSystemScope.external,
      );
      expect(tool.readers.single, isNull);
      expect(provider.calls, isEmpty);
    },
  );

  test('direct calls and unconsumed dispatch have no reader', () async {
    await prepare();
    final dispatch = await start(_home);
    final invocation = dispatch.invocation;
    final events = dispatch.events();
    expect(tool.readers, isEmpty);
    expect(dispatch.events, throwsA(isA<ToolExecutionAlreadyStarted>()));
    final copy = ToolExecutionContext(
      runId: invocation.context.runId,
      sessionId: invocation.context.sessionId,
      toolInvocationId: invocation.id.value,
    );
    await collectToolExecution(
      tool.execute(CanonicalToolArguments(invocation.canonicalArguments), copy),
    );
    await collectToolExecution(
      invocation.tool.executable.execute(
        invocation.arguments,
        invocation.context,
      ),
    );
    expect(tool.readers, [null, null]);
    expect(provider.calls, isEmpty);
    await collectToolExecution(events);
    expect(provider.calls, hasLength(1));
    await expectLater(collectToolExecution(events), throwsStateError);
  });

  test('overlapping executions have independent one-shot readers', () async {
    await prepare();
    final first = StreamController<ToolExecutionEvent>();
    final second = StreamController<ToolExecutionEvent>();
    tool.stream = first.stream;
    final a = collectToolExecution((await start(_home)).events());
    await tool.entered.future;
    tool.entered = Completer<void>();
    tool.stream = second.stream;
    final b = collectToolExecution((await start(_root)).events());
    await tool.entered.future;
    final read = tool.readers.first!;
    final held = provider.held = Completer<EnvironmentExternalTextFile>();
    final pending = read();
    await expectLater(read(), throwsStateError);
    provider.held = null;
    expect((await tool.readers.last!()).address.render(), _root);
    expect(provider.calls, [
      (host.environmentId, _home),
      (host.environmentId, _root),
    ]);
    second.add(_terminal());
    await second.close();
    await b;
    held.complete(_file(_home));
    expect((await pending).address.render(), _home);
    first.add(_terminal());
    await first.close();
    await a;
  });

  test(
    'a failed attempt cannot be retried even before stream closure',
    () async {
      await prepare();
      final source = StreamController<ToolExecutionEvent>();
      tool.stream = source.stream;
      final running = collectToolExecution((await start(_home)).events());
      await tool.entered.future;
      final read = tool.readers.single!;
      final held = provider.held = Completer<EnvironmentExternalTextFile>();
      final pending = read();
      held.completeError(StateError('provider failure'));
      await expectLater(pending, throwsStateError);
      provider.held = null;
      await expectLater(read(), throwsStateError);
      expect(provider.calls, hasLength(1));
      source.add(_terminal());
      await source.close();
      await running;
    },
  );

  test('application exit immediately revokes an unused reader', () async {
    await prepare();
    final source = StreamController<ToolExecutionEvent>();
    tool.stream = source.stream;
    final execution = await session();
    final running = expectLater(execution.start(), throwsA(anything));
    await tool.entered.future;
    execution.interruptForApplicationExit();
    await expectLater(tool.readers.single!(), throwsStateError);
    await running;
    await source.close();
    expect(provider.calls, isEmpty);
    expect(execution.lastToolOutcome, isNull);
  });

  for (final end in ['done', 'error', 'cancel', 'tool', 'provider', 'read']) {
    test('unused reader after terminal item: $end', () async {
      await prepare();
      final source = StreamController<ToolExecutionEvent>();
      tool.stream = source.stream;
      final events = StreamIterator((await start(_home)).events());
      final next = events.moveNext();
      await tool.entered.future;
      final read = tool.readers.single!;
      source.add(_terminal());
      expect(await next, isTrue);
      if (end == 'cancel') {
        await events.cancel();
      } else if (end == 'done' || end == 'read') {
        if (end == 'read') expect((await read()).text, _text);
        unawaited(source.close());
        expect(await events.moveNext(), isFalse);
      } else {
        if (end == 'error') {
          source.addError(StateError('failed after terminal'));
        } else {
          await (end == 'tool'
              ? registration.close()
              : host.registration.close());
          await expectLater(read(), throwsA(isA<StaleToolBindingException>()));
        }
        await expectLater(
          events.moveNext(),
          end == 'error'
              ? throwsStateError
              : throwsA(isA<StaleToolBindingException>()),
        );
      }
      await expectLater(
        read(),
        throwsA(anyOf(isA<StateError>(), isA<StaleToolBindingException>())),
      );
      expect(provider.calls, hasLength(end == 'read' ? 1 : 0));
      await source.close();
    });
  }

  for (final end in ['tool', 'provider', 'cancel', 'exit']) {
    for (final lateFailure in [true, false]) {
      test(
        '$end fences held read before late ${lateFailure ? 'failure' : 'success'}',
        () async {
          await prepare();
          final held = provider.held = Completer<EnvironmentExternalTextFile>();
          final replacement = _Provider();
          if (end == 'cancel') {
            final subscription = (await start(_home)).events().listen(null);
            await provider.entered.future;
            await subscription.cancel();
          } else {
            final execution = await session();
            final running = execution.start();
            await provider.entered.future;
            if (end == 'exit') {
              execution.interruptForApplicationExit();
              await expectLater(running, throwsA(anything));
            } else {
              if (end == 'tool') {
                await registration.close();
                register(_SingleFileProbe());
              } else {
                await host.registration.close();
                addTearDown(
                  host.registry
                      .register(
                        provider: host.registration.binding.provider,
                        endpoint: ModelToolHostEndpoint(replacement),
                      )
                      .close,
                );
              }
              await running;
              expect(
                execution.lastToolOutcome!.cause,
                isA<StaleToolBindingException>(),
              );
              expect(
                execution.lastToolOutcome!.effectCertainty,
                EffectCertainty.uncertain,
              );
            }
            await execution.close();
          }
          final failure = await tool.readFailure.future;
          expect(
            failure,
            anyOf(isA<StateError>(), isA<StaleToolBindingException>()),
          );
          if (lateFailure) {
            held.completeError(StateError('private provider failure'));
          } else {
            held.complete(_file(_home));
          }
          await pumpEventQueue();
          expect(tool.files, isEmpty);
          expect(provider.calls, hasLength(1));
          expect(replacement.calls, isEmpty);
        },
      );
    }
  }

  for (final retirement in ['tool', 'provider', 'unavailable']) {
    test('$retirement during approval prevents start', () async {
      await prepare();
      final execution = await session(decision: ToolAuthorizationDecision.ask);
      await execution.start();
      switch (retirement) {
        case 'tool':
          await registration.close();
        case 'provider':
          await host.registration.close();
        case 'unavailable':
          host.endpoint.available = false;
      }
      await execution.resolveApproval(_resolution(execution, true));
      expect(
        execution.lastToolOutcome!.failureKind,
        retirement == 'unavailable'
            ? ToolFailureKind.infrastructure
            : ToolFailureKind.staleBinding,
      );
      expect(
        execution.lastToolOutcome!.effectCertainty,
        EffectCertainty.knownNotOccurred,
      );
      expect(tool.readers, isEmpty);
      expect(provider.calls, isEmpty);
    });
  }

  for (final problem in [
    'unsupported',
    'declared',
    'origin',
    'path',
    'unavailable',
  ]) {
    test('$problem consumes the reader without fallback', () async {
      await prepare(supported: problem != 'unsupported');
      const error = EnvironmentFailure(
        code: 'not_found',
        message: 'missing',
        details: {'key': 'value'},
      );
      final held = provider.held = Completer<EnvironmentExternalTextFile>();
      final execution = await session();
      final running = execution.start();
      if (problem != 'unsupported') {
        await provider.entered.future;
        if (problem == 'unavailable') host.endpoint.available = false;
        if (problem == 'declared' || problem == 'unavailable') {
          held.completeError(error);
        } else {
          held.complete(_file(problem == 'origin' ? _root : '~/neighbor'));
        }
      }
      await running;
      final failure = await tool.readFailure.future;
      switch (problem) {
        case 'unsupported':
          expect(
            (failure as EnvironmentFailure).code,
            environmentExternalFileReadUnavailableCode,
          );
        case 'declared':
          expect(failure, same(error));
        case 'unavailable':
          expect(failure, isA<ToolBindingUnavailableException>());
        default:
          expect(failure, isA<AdeleProtocolException>());
      }
      expect(
        execution.lastToolOutcome!.failureKind,
        ToolFailureKind.infrastructure,
      );
      expect(tool.files, isEmpty);
      await expectLater(tool.readers.single!(), throwsStateError);
      expect(provider.calls, hasLength(problem == 'unsupported' ? 0 : 1));
      expect(host.provider.fileEnvironmentIds, isEmpty);
      expect(host.provider.directoryEnvironmentIds, isEmpty);
      expect(host.provider.processEnvironmentIds, isEmpty);
    });
  }
}

ToolApprovalResolution _resolution(
  SessionOrchestrationRun execution,
  bool approved,
) {
  final interruption =
      execution.run.interruptions.values.single as ToolApprovalInterruption;
  return ToolApprovalResolution(
    interruptionId: interruption.id,
    toolInvocationId: interruption.toolInvocationId,
    approved: approved,
  );
}

ProviderToolProposal _proposal(String path) => ProviderToolProposal(
  providerCallId: 'call',
  alias: 'probe',
  arguments: {'path': path},
);

final class _Model implements ModelPort {
  _Model(this.path);
  final String path;
  bool proposed = false;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: proposed
          ? ModelTextOutput('Done')
          : ModelToolProposalOutput(_proposal(path)),
    );
    proposed = true;
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

EnvironmentExternalTextFile _file(String path) => EnvironmentExternalTextFile(
  address: EnvironmentFileAddress.parse(path),
  text: _text,
  sizeBytes: utf8.encode(_text).length,
  revision: 'opaque:42',
);

final class _Provider extends ModelToolHostProvider
    implements EnvironmentExternalFileReadProvider {
  _Provider() : super(_providerId);

  final calls = <(EnvironmentId, String)>[];
  final entered = Completer<void>();
  Completer<EnvironmentExternalTextFile>? held;
  late EnvironmentExternalTextFile result;
  void Function()? beforeRead;

  @override
  Future<EnvironmentExternalTextFile> readExternalFile(
    EnvironmentId environmentId,
    EnvironmentExternalFileReadRequest request,
  ) async {
    beforeRead?.call();
    calls.add((environmentId, request.address.render()));
    if (!entered.isCompleted) entered.complete();
    final pending = held;
    return result = pending == null
        ? _file(request.address.render())
        : await pending.future;
  }
}

ToolExecutionTerminal _terminal() => ToolExecutionTerminal(
  ToolOutcome(
    disposition: ToolOutcomeDisposition.success,
    effectCertainty: EffectCertainty.knownOccurred,
    modelContent: 'Inspected',
  ),
);

final class _SingleFileProbe extends _Probe implements SingleFileReadTool {}

class _Probe implements ModelToolContribution, ToolExecutable {
  late ModelToolHostContext context;
  late AuthorizedEnvironmentFileReadFacet workspace;
  String? mismatch;
  int descriptions = 0;
  late EffectDescription description;
  void Function()? onStartValidation;
  Stream<ToolExecutionEvent>? stream;
  final readers = <ExternalFileReader?>[];
  final files = <EnvironmentExternalTextFile>[];
  final readFailure = Completer<Object>();
  var entered = Completer<void>();

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async {
    this.context = context;
    workspace = await context
        .requireHostService<AuthorizedEnvironmentFileReadFacet>();
    return [
      ToolRegistration(
        definition: ToolDefinition(
          id: ToolId('dev.test.probe'),
          description: 'Probe',
        ),
        modelDefinition: ModelToolDefinition(
          alias: 'probe',
          description: 'Probe',
          argumentsSchema: const {},
        ),
        executable: this,
      ),
    ];
  }

  @override
  void validateBinding() {
    if (descriptions > 0) onStartValidation?.call();
  }

  @override
  CanonicalToolArguments validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) => CanonicalToolArguments({
    'path': EnvironmentFileAddress.parse(
      proposedArguments['path'] as String,
    ).render(),
  });

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    descriptions++;
    final address = EnvironmentFileAddress.parse(
      arguments.snapshot['path'] as String,
    );
    final environmentId = workspace.environmentId;
    final expected = address.origin == EnvironmentFileOrigin.workspace
        ? EffectTarget(
            uri: Uri.parse('adele-environment:/$environmentId/${address.path}'),
            scope: FileSystemScope.workspace,
          )
        : EffectTarget.externalFile(environmentId, address);
    final neighbor = EffectTarget.externalFile(
      environmentId,
      EnvironmentFileAddress.parse('~/neighbor'),
    );
    return description = EffectDescription(
      effects: [
        ToolEffect.fileRead,
        if (mismatch == 'mixed') ToolEffect.processExecution,
      ],
      targets: [
        switch (mismatch) {
          'file' => neighbor,
          'origin' => EffectTarget.externalFile(
            environmentId,
            EnvironmentFileAddress.parse(_root),
          ),
          'environment' => EffectTarget.externalFile(
            EnvironmentId('other'),
            address,
          ),
          'scope' => EffectTarget(
            uri: expected.uri,
            scope: FileSystemScope.workspace,
          ),
          _ => expected,
        },
        if (mismatch == 'extra') neighbor,
      ],
      summary: 'Only inspect workspace README.md',
      uncertainty: mismatch == 'uncertain'
          ? EffectUncertainty.uncertain
          : EffectUncertainty.none,
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    ExternalFileReader? readExternalFile,
  }) {
    readers.add(readExternalFile);
    if (!entered.isCompleted) entered.complete();
    return stream ?? _run(arguments, readExternalFile);
  }

  Stream<ToolExecutionEvent> _run(
    CanonicalToolArguments arguments,
    ExternalFileReader? read,
  ) async* {
    final address = EnvironmentFileAddress.parse(
      arguments.snapshot['path'] as String,
    );
    if (read != null) {
      try {
        files.add(await read());
      } on Object catch (error) {
        readFailure.complete(error);
        rethrow;
      }
    } else if (address.origin == EnvironmentFileOrigin.workspace) {
      await workspace.readFile(address.path);
    }
    yield _terminal();
  }
}
