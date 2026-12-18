import 'dart:async';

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

const _discovery = ToolSearchOperation.discovery;
const _content = ToolSearchOperation.content;
const _args = {'path': '~/sdk/lib', 'pattern': 'SelectableRegion', 'limit': 5};
const _unusual = 'lib/\u96ea %2F?#';
const _bound = Duration(seconds: 3);
const _failure = EnvironmentFailure(
  code: 'not_found',
  message: 'missing',
  details: {},
);

void main() {
  late ModelToolHostFixture host;
  late _Provider provider;
  late _Probe files;
  late _Probe content;
  late ExtensionRegistration registration;
  late ToolCatalog catalog;
  final decisions = <ToolAuthorizationRequest>[];

  ExtensionRegistration register(_Probe tool) {
    final result = host.extensions.register(
      point: modelToolContributions,
      id: ExtensionId('dev.test.${tool.alias}'),
      value: tool,
    );
    addTearDown(result.close);
    return result;
  }

  Future<ToolCatalog> build() => buildModelToolCatalogForSession(
    sessionId: host.sessionId,
    environmentRuntime: host.runtime,
    extensions: host.extensions,
  );

  Future<void> prepare({ModelToolHostProvider? selected, _Probe? probe}) async {
    decisions.clear();
    provider = _Provider();
    host = await createModelToolHostFixture(
      selectedProvider: selected ?? provider,
    );
    addTearDown(host.lifecycle.close);
    files = _Probe(_discovery);
    content = probe ?? _Probe(_content);
    register(files);
    registration = register(content);
    catalog = await build();
    expect(content.profile, same(files.profile));
    if (selected == null) {
      expect(provider.descriptions, [host.environmentId]);
      expect(provider.requests, isEmpty);
    }
  }

  Future<SessionOrchestrationRun> session({
    ToolAuthorizationDecision? decision = ToolAuthorizationDecision.allow,
    ToolSearchOperation operation = _content,
    Map<String, Object?> arguments = _args,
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
                  expect(provider.requests, isEmpty);
                  expect([...files.attempts, ...content.attempts], isEmpty);
                  return decision;
                },
              ),
            )
            .close,
      );
    }
    final id = RunId('run');
    final execution = await createSessionOrchestrationRun(
      lifecycle: host.lifecycle,
      sessionId: host.sessionId,
      runId: id,
      maxModelInvocations: 2,
      contextComposer: InferenceContextComposer(host.extensions),
      model: _Model(_proposal(operation, arguments)),
      toolCatalog: catalog,
      policy: ToolAuthorizationPolicyComposer(
        extensions: host.extensions,
        lifecycle: host.lifecycle,
        session: host.runtime.store.session(host.sessionId)!,
        runId: id,
      ),
    );
    addTearDown(execution.close);
    return execution;
  }

  Future<ToolExecutionStart> start({
    ToolSearchOperation operation = _content,
    Map<String, Object?> arguments = _args,
    SessionId? sessionId,
  }) async {
    final run = AgentRun(
      id: RunId('run'),
      sessionId: sessionId ?? host.sessionId,
    )..start();
    final resolution = await const ToolInvocationResolver().resolve(
      invocationId: ToolInvocationId('same-id'),
      proposal: _proposal(operation, arguments),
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

  for (final op in ToolSearchOperation.values) {
    for (final path in [
      null,
      './~//sdk',
      '~/',
      '/',
      '~/sdk/lib',
      '/$_unusual',
      _unusual,
    ]) {
      test(
        'Session $op at $path dispatches exactly the checkpointed query',
        () async {
          await prepare();
          final tool = op == _content ? content : files;
          final scope = EnvironmentSearchScope.parse(path ?? '');
          final workspace = scope.origin == EnvironmentFileOrigin.workspace;
          final ask = !workspace;
          final explicit = path != null && scope.path.isNotEmpty;
          final pattern = op == _content
              ? ' SelectableRegion|\u96ea '
              : '~/**.dart';
          final args = {
            'pattern': pattern,
            'path': ?path,
            if (explicit) 'limit': 1,
            if (explicit) 'includeIgnored': true,
          };
          final execution = await session(
            decision: ask
                ? ToolAuthorizationDecision.ask
                : ToolAuthorizationDecision.allow,
            operation: op,
            arguments: args,
          );
          final limit = explicit
              ? 1
              : op == _content
              ? environmentContentSearchLimit
              : environmentFileDiscoveryLimit;
          final file = scope.path.isEmpty ? 'a' : '${scope.path}/a';
          final result = _files(file, limit);
          final lines = _lines([file], limit);
          provider.files = Stream.value(result);
          provider.scoped = Stream.value(
            EnvironmentScopedFileDiscoveryResult(scope: scope, files: result),
          );
          provider.content = Stream.value(lines);
          if (ask) {
            provider.external = Stream.value(
              EnvironmentExternalContentSearchResult(
                scope: scope,
                content: lines,
              ),
            );
          }
          provider.beforeReturn = () => expect(
            execution.run.journal.records.last.event,
            isA<ToolExecutionStarted>(),
          );
          await execution.start();
          final request = decisions.single;
          expect(request.canonicalArguments, {
            ...args,
            'path': scope.render(),
            'includeIgnored': explicit,
          });
          expect(
            request.effects.targets.single.scope,
            workspace ? FileSystemScope.workspace : FileSystemScope.external,
          );
          expect(request.effects.targets.single.uri.pathSegments, [
            'environment:${host.environmentId.value}',
            op.name,
            scope.origin.name,
            ...scope.path.split('/'),
          ]);
          if (ask) {
            expect(execution.run.state, RunState.waiting);
            final pending =
                execution.run.interruptions.values.single
                    as ToolApprovalInterruption;
            expect(pending.effects, same(request.effects));
            expect(pending.canonicalArguments, request.canonicalArguments);
            expect(provider.requests, isEmpty);
            expect(tool.attempts, isEmpty);
            tool.searchOperation = op == _discovery ? _content : _discovery;
            tool.mismatch = 'operation';
            final approval = _resolution(execution, true);
            await execution.resolveApproval(approval);
            await expectLater(
              execution.resolveApproval(approval),
              throwsA(isA<InvalidRunOperation>()),
            );
          }
          expect(
            execution.lastToolOutcome!.disposition,
            ToolOutcomeDisposition.success,
          );
          expect(provider.environments, [host.environmentId]);
          expect(provider.descriptions, [host.environmentId]);
          expect(decisions, hasLength(1));
          expect(tool.descriptions, 1);
          expect(tool.results.single, same(op == _content ? lines : result));
          expect(tool.operations, [op]);
          final actual = provider.requests.single;
          final (profile, query, ignored, count, rendered) = switch (actual) {
            EnvironmentScopedFileDiscoveryRequest r => (
              r.expectedProfileId,
              r.pattern,
              r.includeIgnored,
              r.limit,
              r.scope.render(),
            ),
            EnvironmentFileDiscoveryRequest r => (
              r.expectedProfileId,
              r.pattern,
              r.includeIgnored,
              r.limit,
              '',
            ),
            EnvironmentExternalContentSearchRequest r => (
              r.expectedProfileId,
              r.pattern,
              r.includeIgnored,
              r.limit,
              r.scope.render(),
            ),
            EnvironmentContentSearchRequest r => (
              r.expectedProfileId,
              r.pattern,
              r.includeIgnored,
              r.limit,
              r.relativePath,
            ),
            _ => throw StateError('Unexpected route'),
          };
          expect(
            (profile, query, ignored, count),
            ('first', pattern, explicit, limit),
          );
          expect(
            rendered,
            workspace && op == _content ? scope.path : scope.render(),
          );
          expect(
            actual,
            op == _content
                ? workspace
                      ? isA<EnvironmentContentSearchRequest>()
                      : isA<EnvironmentExternalContentSearchRequest>()
                : scope.render().isEmpty
                ? isA<EnvironmentFileDiscoveryRequest>()
                : isA<EnvironmentScopedFileDiscoveryRequest>(),
          );
          expect(tool.attempts.single!, throwsStateError);
        },
      );
    }
  }

  test(
    'later catalog cannot refresh or redirect an approved external file search',
    () async {
      await prepare();
      final execution = await session(decision: ToolAuthorizationDecision.ask);
      await execution.start();
      provider.profile = EnvironmentSearchProfile(
        profileId: 'new',
        engine: 'fixture',
        version: '2',
      );
      await build();
      expect(provider.descriptions, hasLength(2));
      await execution.resolveApproval(_resolution(execution, true));
      final request =
          provider.requests.single as EnvironmentExternalContentSearchRequest;
      expect(
        (
          request.expectedProfileId,
          request.scope.render(),
          request.pattern,
          request.includeIgnored,
          request.limit,
        ),
        ('first', '~/sdk/lib', 'SelectableRegion', false, 5),
      );
      expect(
        execution.lastToolOutcome!.cause,
        same(ModelToolSearchProvider.changed),
      );
      expect(provider.descriptions, hasLength(2));
      expect(content.results, isEmpty);
    },
  );

  test('without a policy the same attempt is still required', () async {
    await prepare();
    provider.external = Stream.value(_external());
    final execution = await session(decision: null);
    await execution.start();
    expect(decisions, isEmpty);
    expect(content.results.single, isA<EnvironmentContentSearchResult>());
    expect(provider.requests, hasLength(1));
  });

  for (final end in [
    'reject',
    'deny',
    'checkpoint',
    'tool',
    'provider',
    'endpoint',
  ]) {
    test('$end prevents dispatch', () async {
      await prepare();
      final execution = await session(
        decision: end == 'deny'
            ? ToolAuthorizationDecision.deny
            : ToolAuthorizationDecision.ask,
      );
      await execution.start();
      switch (end) {
        case 'tool':
          await registration.close();
          register(_Probe(_content));
        case 'provider':
          await host.registration.close();
          addTearDown(
            host.registry
                .register(
                  provider: host.registration.binding.provider,
                  endpoint: ModelToolHostEndpoint(_Provider()),
                )
                .close,
          );
        case 'endpoint':
          host.endpoint.available = false;
        case 'checkpoint':
          content.onValidate = () => unawaited(host.lifecycle.close());
      }
      if (end != 'deny') {
        final resume = execution.resolveApproval(
          _resolution(execution, end != 'reject'),
        );
        if (end == 'checkpoint') {
          await expectLater(resume, throwsStateError);
          expect(
            execution.run.journal.records.last.event,
            isA<ToolExecutionStarted>(),
          );
          expect(execution.lastToolOutcome, isNull);
        } else {
          await resume;
        }
      }
      if (end != 'checkpoint') {
        expect(
          execution.lastToolOutcome!.effectCertainty,
          EffectCertainty.knownNotOccurred,
        );
        expect(execution.lastToolOutcome!.disposition, switch (end) {
          'deny' => ToolOutcomeDisposition.policyDenied,
          'reject' => ToolOutcomeDisposition.userRejected,
          _ => ToolOutcomeDisposition.failure,
        });
      }
      expect(decisions, hasLength(1));
      expect(content.attempts, isEmpty);
      expect(provider.requests, isEmpty);
    });
  }

  for (final mismatch in [
    'environment',
    'path',
    'operation',
    'scope',
    'extra',
    'mixed',
    'uncertain',
  ]) {
    test('reject $mismatch before policy', () async {
      await prepare();
      content.mismatch = mismatch;
      final execution = await session();
      await execution.start();
      expect(execution.lastToolOutcome!.cause, isA<FormatException>());
      expect(decisions, isEmpty);
      expect(provider.requests, isEmpty);
    });
  }

  test('reject a different Session and ambiguous opt-in', () async {
    await prepare();
    await expectLater(
      start(sessionId: SessionId('other')),
      throwsA(isA<ToolEffectDescriptionFailed>()),
    );
    await registration.close();
    register(_Ambiguous());
    await expectLater(build(), throwsA(isA<ToolMaterializationException>()));
    expect(provider.requests, isEmpty);
  });

  for (final change in [
    'selector',
    'limit',
    'ignored',
    'pattern',
    'path',
    'canonical',
  ]) {
    test('permissive or rewriting delegate cannot smuggle $change', () async {
      await prepare();
      content.rewritten = {
        ..._args,
        'includeIgnored': change == 'ignored',
        if (change == 'limit') 'limit': 6,
        if (change == 'pattern') 'pattern': '.*',
        if (change == 'path') 'path': '~/sdk',
        if (change == 'canonical') 'path': '~/sdk/./lib',
      };
      final execution = await session(
        arguments: {..._args, if (change == 'selector') 'provider': 'other'},
      );
      await execution.start();
      expect(
        execution.run.journal.records
            .map((r) => r.event)
            .whereType<ToolProposalRejected>(),
        hasLength(1),
      );
      expect(content.descriptions, 0);
      expect(decisions, isEmpty);
      expect(provider.requests, isEmpty);
    });
  }

  test('no baseline support preserves search_unavailable', () async {
    final unsupported = ModelToolHostProvider(
      ProviderId('dev.adele.environment.host-test'),
    );
    await expectLater(
      prepare(selected: unsupported),
      throwsA(_code(environmentSearchUnavailableCode)),
    );
  });

  for (final op in ToolSearchOperation.values) {
    test('$op extension absence never widens the search', () async {
      final baseline = ModelToolSearchProvider();
      await prepare(selected: baseline);
      final execution = await session(operation: op);
      await execution.start();
      expect(
        execution.lastToolOutcome!.cause,
        _code(
          op == _content
              ? environmentExternalContentSearchUnavailableCode
              : environmentScopedFileDiscoveryUnavailableCode,
        ),
      );
      expect(baseline.requests, isEmpty);
      expect(baseline.descriptions, hasLength(1));
      expect(baseline.fileEnvironmentIds, isEmpty);
      expect(baseline.directoryEnvironmentIds, isEmpty);
      expect(baseline.processEnvironmentIds, isEmpty);
    });
  }

  test(
    'public calls, copied context, service lookup and unconsumed dispatch grant nothing',
    () async {
      await prepare();
      final context = content.context;
      await expectLater(
        context.requireHostService<AuthorizedFileDiscovery>(),
        throwsStateError,
      );
      await expectLater(
        context.requireHostService<AuthorizedContentSearch>(),
        throwsStateError,
      );
      final description = await context
          .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>();
      await description.describeSearch();
      await description.describeSearch();
      expect(provider.descriptions, hasLength(3));
      final dispatch = await start();
      final invocation = dispatch.invocation;
      final events = dispatch.events();
      expect(dispatch.events, throwsA(isA<ToolExecutionAlreadyStarted>()));
      expect(content.attempts, isEmpty);
      await collectToolExecution(
        content.execute(
          CanonicalToolArguments(invocation.canonicalArguments),
          ToolExecutionContext(
            runId: invocation.context.runId,
            sessionId: invocation.context.sessionId,
            toolInvocationId: invocation.id.value,
          ),
        ),
      );
      await collectToolExecution(
        invocation.tool.executable.execute(
          invocation.arguments,
          invocation.context,
        ),
      );
      expect(content.attempts, [null, null]);
      expect(provider.requests, isEmpty);
      provider.external = Stream.value(_external());
      await collectToolExecution(events);
      await expectLater(collectToolExecution(events), throwsStateError);
      expect(provider.requests, hasLength(1));
    },
  );

  Future<
    ({
      StreamController<ToolExecutionEvent> outer,
      StreamSubscription<ToolExecutionEvent> subscription,
    })
  >
  open({Map<String, Object?> arguments = _args, List<Object>? errors}) async {
    final listening = Completer<void>();
    final outer = StreamController<ToolExecutionEvent>(
      onListen: listening.complete,
    );
    content.outer = outer.stream;
    final subscription = (await start(
      arguments: arguments,
    )).events().listen(null, onError: errors?.add);
    await listening.future;
    addTearDown(() async {
      await subscription.cancel();
      await outer.close();
    });
    return (outer: outer, subscription: subscription);
  }

  test(
    'reserve before listen, competing listeners and failure cannot replay',
    () async {
      await prepare();
      await open();
      final call = content.attempts.single!;
      final stream = call();
      expect(call, throwsStateError);
      expect(provider.requests, isEmpty);
      final producer = StreamController<EnvironmentExternalContentSearchResult>(
        sync: true,
      );
      provider.external = producer.stream;
      final pending = expectLater(stream.single, throwsA(same(_failure)));
      expect(() => stream.listen(null), throwsStateError);
      expect(call, throwsStateError);
      producer.addError(_failure);
      await pending;
      await producer.close();
      expect(call, throwsStateError);
      expect(provider.requests, hasLength(1));
    },
  );

  test(
    'a deferred stream first listened to after revocation is inert',
    () async {
      await prepare();
      final run = await open();
      final deferred = content.attempts.single!();
      await run.subscription.cancel();
      await expectLater(deferred.single, throwsStateError);
      expect(provider.requests, isEmpty);
    },
  );

  test(
    'retirement releases a tool awaiting a silent discovery despite stuck provider cleanup',
    () async {
      await prepare();
      final listening = Completer<void>();
      final cleanup = Completer<void>();
      addTearDown(cleanup.complete);
      final producer = StreamController<EnvironmentScopedFileDiscoveryResult>(
        onListen: listening.complete,
        onCancel: () => cleanup.future,
      );
      provider.scoped = producer.stream;
      final execution = await session(operation: _discovery);
      final running = execution.start();
      await listening.future;
      await host.registration.close();
      await running.timeout(_bound);
      expect(producer.hasListener, isFalse);
      expect(
        execution.lastToolOutcome!.cause,
        isA<StaleToolBindingException>(),
      );
      expect(files.results, isEmpty);
      await producer.close();
    },
  );

  test(
    'overlap at identical IDs: cancellation affects only the intended provider stream',
    () async {
      await prepare();
      final a = await open();
      final b = await open(
        arguments: {..._args, 'path': '/other', 'pattern': 'other'},
      );
      final first = StreamController<EnvironmentExternalContentSearchResult>(
        sync: true,
      );
      final second = StreamController<EnvironmentExternalContentSearchResult>(
        sync: true,
      );
      provider.external = first.stream;
      final pending = expectLater(
        content.attempts.first!().single,
        throwsStateError,
      );
      provider.external = second.stream;
      final received = <Object>[];
      final subscription = content.attempts.last!().listen(received.add);
      final done = subscription.asFuture<void>();
      subscription.pause();
      expect(second.isPaused, isTrue);
      await a.subscription.cancel();
      await pending;
      expect(first.hasListener, isFalse);
      expect(second.hasListener, isTrue);
      subscription.resume();
      expect(second.isPaused, isFalse);
      final other = _external(path: '/other');
      second.add(other);
      expect(received, isEmpty);
      await second.close();
      await done;
      expect(received.single, same(other.content));
      expect(
        provider.requests.cast<EnvironmentExternalContentSearchRequest>().map(
          (r) => (r.scope.render(), r.pattern),
        ),
        [('~/sdk/lib', 'SelectableRegion'), ('/other', 'other')],
      );
      await first.close();
      await b.outer.close();
    },
  );

  for (final end in [
    'done',
    'error',
    'cancel',
    'inner',
    'tool',
    'provider',
    'exit',
  ]) {
    for (final paused in [false, true]) {
      test(
        '$end cancels ${paused ? 'paused' : 'idle'} provider before cleanup and fences late events',
        () async {
          await prepare();
          final cleanup = Completer<void>();
          addTearDown(cleanup.complete);
          var cancellations = 0;
          final producer =
              StreamController<EnvironmentExternalContentSearchResult>(
                sync: true,
                onCancel: () {
                  cancellations++;
                  return cleanup.future;
                },
              );
          provider.external = producer.stream;
          final listening = Completer<void>();
          final outer = StreamController<ToolExecutionEvent>(
            sync: true,
            onListen: listening.complete,
          );
          content.outer = outer.stream;
          final execution = await session();
          final errors = <Object>[];
          StreamSubscription<ToolExecutionEvent>? manual;
          Future<void>? running;
          if (end == 'cancel') {
            manual = (await start()).events().listen(null);
          } else {
            running = end == 'exit'
                ? expectLater(execution.start(), throwsA(anything))
                : execution.start();
          }
          await listening.future;
          outer.add(_terminal());
          final done = Completer<void>();
          final inner = content.attempts.single!().listen(
            (_) => fail('Revoked result'),
            onError: errors.add,
            onDone: done.complete,
          );
          expect(producer.hasListener, isTrue);
          if (paused) {
            producer.add(_external());
            inner.pause();
            expect(producer.isPaused, isTrue);
          }
          switch (end) {
            case 'done':
              await outer.close();
            case 'error':
              outer.addError(StateError('failed after terminal'));
            case 'cancel':
              await manual!.cancel().timeout(_bound);
            case 'inner':
              await inner.cancel().timeout(_bound);
              await outer.close();
            case 'tool':
              await registration.close();
              register(_Probe(_content));
            case 'provider':
              await host.registration.close();
              addTearDown(
                host.registry
                    .register(
                      provider: host.registration.binding.provider,
                      endpoint: ModelToolHostEndpoint(_Provider()),
                    )
                    .close,
              );
            case 'exit':
              execution.interruptForApplicationExit();
          }
          await running?.timeout(_bound);
          expect(cancellations, 1);
          expect(producer.hasListener, isFalse);
          producer.add(_external());
          producer.addError(_failure);
          if (end != 'inner') {
            if (paused) inner.resume();
            await done.future.timeout(_bound);
            expect(
              errors.single,
              end == 'provider' || end == 'tool'
                  ? isA<StaleToolBindingException>()
                  : isA<StateError>(),
            );
          }
          expect(content.attempts.single!, throwsStateError);
          expect(provider.requests, hasLength(1));
          await producer.close();
          await outer.close();
        },
      );
    }
  }

  for (final problem in [
    'missing',
    'duplicate',
    'late error',
    'limit',
    'origin',
    'scope',
    'sibling',
    'mixed',
    'discovery',
    'endpoint',
    'tool',
  ]) {
    test('no publication on $problem', () async {
      await prepare();
      final discovery = problem == 'discovery';
      final workspace = problem == 'sibling' || problem == 'mixed';
      final execution = await session(
        operation: discovery ? _discovery : _content,
        arguments: {..._args, if (workspace) 'path': 'sdk'},
      );
      final listening = Completer<void>();
      final producer = StreamController<EnvironmentExternalContentSearchResult>(
        sync: true,
        onListen: listening.complete,
      );
      provider.external = producer.stream;
      provider.content = Stream.value(
        _lines(problem == 'mixed' ? ['sdk', 'sdk/x'] : ['sdk2/x'], 5),
      );
      provider.scoped = Stream.value(
        EnvironmentScopedFileDiscoveryResult(
          scope: EnvironmentSearchScope.parse('/sdk/lib'),
          files: _files('sdk/lib/x', 5),
        ),
      );
      final running = execution.start();
      if (!discovery && !workspace) {
        await listening.future;
        expect(producer.hasListener, isTrue);
        if (problem != 'missing') {
          producer.add(switch (problem) {
            'origin' => _external(path: '/sdk/lib'),
            'scope' => _external(path: '~/sdk'),
            'limit' => _external(limit: 6),
            _ => _external(),
          });
        }
        if (problem == 'duplicate') producer.add(_external());
        if (problem == 'endpoint') host.endpoint.available = false;
        if (problem == 'tool') {
          content.onValidate = () =>
              throw const ToolBindingUnavailableException('gone');
        }
        if (['late error', 'endpoint', 'tool'].contains(problem)) {
          producer.addError(_failure);
        }
        await producer.close();
      }
      await running;
      expect(execution.lastToolOutcome!.cause, switch (problem) {
        'late error' => same(_failure),
        'endpoint' || 'tool' => isA<ToolBindingUnavailableException>(),
        _ => isA<AdeleProtocolException>(),
      });
      expect([...files.results, ...content.results], isEmpty);
      expect(provider.requests, hasLength(1));
    });
  }
}

Matcher _code(String code) =>
    isA<EnvironmentFailure>().having((e) => e.code, 'code', code);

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

ProviderToolProposal _proposal(
  ToolSearchOperation op,
  Map<String, Object?> args,
) => ProviderToolProposal(
  providerCallId: 'call',
  alias: op.name,
  arguments: args,
);

final class _Model implements ModelPort {
  _Model(this.proposal);
  final ProviderToolProposal proposal;
  bool proposed = false;

  @override
  Stream<ModelEvent> invoke(SemanticModelRequest request) async* {
    yield ModelOutputItemCompleted(
      invocationId: request.invocationId,
      item: proposed
          ? ModelTextOutput('Done')
          : ModelToolProposalOutput(proposal),
    );
    proposed = true;
    yield ModelInvocationSettledEvent(invocationId: request.invocationId);
  }
}

EnvironmentFileDiscoveryResult _files(String path, int limit) =>
    EnvironmentFileDiscoveryResult(
      paths: [path],
      limit: limit,
      coverage: limit == 1
          ? EnvironmentFileDiscoveryCoverage.matchLimit
          : EnvironmentFileDiscoveryCoverage.complete,
    );

EnvironmentContentSearchResult _lines(List<String> paths, int limit) =>
    EnvironmentContentSearchResult(
      matches: [
        for (final path in paths)
          EnvironmentContentMatch(
            path: path,
            lineNumber: 7,
            snippet: 'match \u96ea',
          ),
      ],
      limit: limit,
      coverage: EnvironmentContentSearchCoverage.complete,
    );

EnvironmentExternalContentSearchResult _external({
  String path = '~/sdk/lib',
  int limit = 5,
}) {
  final scope = EnvironmentSearchScope.parse(path);
  return EnvironmentExternalContentSearchResult(
    scope: scope,
    content: _lines([scope.path], limit),
  );
}

final class _Provider extends ModelToolSearchProvider
    implements
        EnvironmentScopedFileDiscoveryProvider,
        EnvironmentExternalContentSearchProvider {
  late Stream<EnvironmentScopedFileDiscoveryResult> scoped;
  late Stream<EnvironmentExternalContentSearchResult> external;

  @override
  Stream<EnvironmentScopedFileDiscoveryResult> discoverScopedFiles(
    EnvironmentId id,
    EnvironmentScopedFileDiscoveryRequest request,
  ) {
    environments.add(id);
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) {
      throw ModelToolSearchProvider.changed;
    }
    beforeReturn?.call();
    return scoped;
  }

  @override
  Stream<EnvironmentExternalContentSearchResult> searchExternalContent(
    EnvironmentId id,
    EnvironmentExternalContentSearchRequest request,
  ) {
    environments.add(id);
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) {
      throw ModelToolSearchProvider.changed;
    }
    beforeReturn?.call();
    return external;
  }
}

ToolExecutionTerminal _terminal() => ToolExecutionTerminal(
  ToolOutcome(
    disposition: ToolOutcomeDisposition.success,
    effectCertainty: EffectCertainty.knownOccurred,
    modelContent: 'Searched',
  ),
);

final class _Ambiguous extends _Probe implements SingleFileReadTool {
  _Ambiguous() : super(_content);
}

class _Probe implements ModelToolContribution, SingleSearchTool {
  _Probe(this.searchOperation) : alias = searchOperation.name;

  final String alias;
  @override
  ToolSearchOperation searchOperation;
  late ModelToolHostContext context;
  late EnvironmentSearchProfile profile;
  late EnvironmentId environment;
  int descriptions = 0;
  String? mismatch;
  Map<String, Object?>? rewritten;
  void Function()? onValidate;
  Stream<ToolExecutionEvent>? outer;
  final attempts = <Stream<Object> Function()?>[];
  final operations = <ToolSearchOperation>[];
  final results = <Object>[];

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async {
    this.context = context;
    profile = await context.requireHostService<EnvironmentSearchProfile>();
    environment =
        (await context
                .requireHostService<
                  AuthorizedEnvironmentSearchDescriptionFacet
                >())
            .environmentId;
    return [
      ToolRegistration(
        definition: ToolDefinition(
          id: ToolId('dev.test.$alias'),
          description: 'Test',
        ),
        modelDefinition: ModelToolDefinition(
          alias: alias,
          description: 'Test',
          argumentsSchema: const {},
        ),
        executable: this,
      ),
    ];
  }

  @override
  void validateBinding() => onValidate?.call();

  @override
  CanonicalToolArguments validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) => rewritten == null
      ? ToolSearchQuery.normalize(
          searchOperation,
          profile,
          proposedArguments,
        ).arguments
      : CanonicalToolArguments(rewritten!);

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    descriptions++;
    final query = ToolSearchQuery.normalize(
      mismatch == 'operation' ? _discovery : searchOperation,
      profile,
      {...arguments.snapshot, if (mismatch == 'path') 'path': '~/sdk'},
    );
    final target = query.target(
      mismatch == 'environment' ? EnvironmentId('other') : environment,
    );
    return EffectDescription(
      effects: [
        ToolEffect.fileRead,
        if (mismatch == 'mixed') ToolEffect.processExecution,
      ],
      targets: [
        mismatch == 'scope'
            ? EffectTarget(uri: target.uri, scope: FileSystemScope.workspace)
            : target,
        if (mismatch == 'extra') target,
      ],
      uncertainty: mismatch == 'uncertain'
          ? EffectUncertainty.uncertain
          : EffectUncertainty.none,
      summary: 'Just a workspace search',
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    AuthorizedFileDiscovery? discoverFiles,
    AuthorizedContentSearch? searchContent,
    ExternalFileReader? readExternalFile,
  }) {
    expect(readExternalFile, isNull);
    if (discoverFiles != null) operations.add(_discovery);
    if (searchContent != null) operations.add(_content);
    final Stream<Object> Function()? attempt = discoverFiles ?? searchContent;
    attempts.add(attempt);
    return outer ?? _run(attempt);
  }

  Stream<ToolExecutionEvent> _run(Stream<Object> Function()? attempt) async* {
    if (attempt != null) {
      await for (final result in attempt()) {
        results.add(result);
      }
    }
    yield _terminal();
  }
}
