@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_desktop/core/model_tool_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fixed_tool_policy.dart';
import '../support/model_tool_host_fixture.dart';
import '../support/remote_search_fixture.dart';
import '../support/remote_tool_authority_fixture.dart';
import '../support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture([
    RemoteToolBackend.search,
    RemoteToolBackend.filesystem,
  ], repository: Directory.current.parent);
  setUpAll(remote.prepare);
  setUp(remote.startHost);

  final lines = EnvironmentContentSearchResult(
    limit: 1,
    context: 1,
    contextIncomplete: false,
    contextLines: [
      EnvironmentContentContextLine(
        matchIndex: 0,
        lineNumber: 1,
        snippet: 'preceding line',
      ),
    ],
    matches: [
      EnvironmentContentMatch(
        path: 'src/a.txt',
        lineNumber: 2,
        snippet: 'needle first',
      ),
    ],
    coverage: EnvironmentContentSearchCoverage.complete,
  );

  test(
    'Search retains exact Session authority, not later host resolution or caller Run identity',
    () async {
      await remote.start(RemoteToolBackend.search);
      final context = await SearchContext.create();
      final other = await SearchContext.create(identity: 2);
      final tools = await context.compose(remote.extensions);
      await other.compose(remote.extensions);
      expect(other.provider.descriptions, [other.fixture.environmentId]);

      final invocation = await resolveSearch(tools, context.sessionId, {
        'pattern': 'needle.*',
        'path': 'src/a.txt',
        'limit': 1,
        'context': 1,
      }, runId: RunId('forged-run'));
      final executable = invocation.tool.executable;
      final wrongSession = ToolExecutionContext(
        sessionId: other.sessionId,
        runId: invocation.context.runId,
        toolInvocationId: invocation.context.toolInvocationId,
      );
      await expectLater(
        () => executable.describe(invocation.arguments, wrongSession),
        throwsStateError,
      );
      for (final direct in [wrongSession, invocation.context]) {
        await expectLater(
          executable
              .execute(invocation.arguments, direct)
              .toList()
              .timeout(remoteToolBound),
          throwsStateError,
        );
      }
      expect(context.provider.requests, isEmpty);
      final environment = context.fixture.environmentId;
      final effects = await executable.describe(
        invocation.arguments,
        invocation.context,
      );
      expect(
        effects.targets.single.uri.toString(),
        'adele-search:/environment:${environment.value}/content/workspace/src/a.txt',
      );
      context.provider.content = Stream.value(lines);
      final outcome = await executeResolvedSearch(invocation);
      expect(outcome.hostData['environmentId'], environment.value);
      expect(outcome.hostData['limit'], 1);
      expect(outcome.hostData['context'], 1);
      expect(outcome.modelContent, contains('preceding line'));
      expect(outcome.modelContent, contains('needle first'));
      expect(
        (context.provider.requests.single as EnvironmentContentSearchRequest)
            .context,
        1,
      );
      expect(context.provider.environments, [environment]);
      expect(context.provider.fileEnvironmentIds, isEmpty);
      expect(other.provider.requests, isEmpty);
    },
  );

  void exercise<T>(
    String alias,
    String pattern,
    T result,
    void Function(SearchContext, Stream<T>) respond,
  ) {
    for (final stop in [
      'cancel',
      'provider retirement',
      'contributor retirement',
    ]) {
      test(
        '$stop reaches an idle $alias producer without another event',
        () async {
          final activation = await remote.start(RemoteToolBackend.search);
          final context = await SearchContext.create();
          final tools = await context.compose(remote.extensions);
          Future<ToolInvocation> resolve() =>
              resolveSearch(tools, context.sessionId, {
                'pattern': pattern,
                'limit': 1,
                if (alias == 'search') 'context': 1,
              }, alias: alias);
          final started = Completer<void>();
          final cancelled = Completer<void>();
          final producer = StreamController<T>(
            onListen: started.complete,
            onCancel: cancelled.complete,
          );
          addTearDown(producer.close);
          respond(context, producer.stream);
          final done = Completer<void>();
          final errors = <Object>[];
          final events = await startResolvedSearch(await resolve());
          expect(context.provider.requests, isEmpty);
          final subscription = events.listen(
            (_) => fail('Unexpected $alias result'),
            onError: errors.add,
            onDone: done.complete,
          );
          addTearDown(subscription.cancel);
          await started.future.timeout(remoteToolBound);
          expect(cancelled.isCompleted, isFalse);
          switch (stop) {
            case 'cancel':
              await subscription.cancel().timeout(remoteToolBound);
            case 'provider retirement':
              await context.fixture.registration.close();
            case 'contributor retirement':
              await activation.retire();
          }
          await cancelled.future.timeout(remoteToolBound);
          producer.add(result);
          expect(context.provider.requests, hasLength(1));
          if (stop == 'cancel') {
            respond(context, Stream.value(result));
            final next = await executeResolvedSearch(await resolve());
            expect(next.disposition, ToolOutcomeDisposition.success);
            expect(next.hostData['matches'], hasLength(1));
            expect(errors, isEmpty);
            expect(remote.host.isClosed, isFalse);
          } else {
            await done.future.timeout(remoteToolBound);
            expect(errors, [isA<StaleToolBindingException>()]);
            final rejected = await searchResolution(tools, context.sessionId, {
              'pattern': pattern,
            }, alias: alias);
            expect(
              (rejected as RejectedToolProposal).failure.kind,
              ToolProposalFailureKind.staleBinding,
            );
            expect(context.provider.requests, hasLength(1));
            expect(context.provider.descriptions, hasLength(1));
          }
        },
      );
    }
  }

  exercise(
    'search',
    'needle',
    lines,
    (context, stream) => context.provider.content = stream,
  );
  exercise(
    'glob',
    '*.txt',
    EnvironmentFileDiscoveryResult(
      limit: 1,
      paths: ['a.txt'],
      coverage: EnvironmentFileDiscoveryCoverage.complete,
    ),
    (context, stream) => context.provider.files = stream,
  );

  // Ordinary reads have no retirement notification: the remote adapter must
  // recheck the captured binding at settlement, including after a terminal item.
  group('read_file', () {
    late RemoteToolFiles files;
    late ModelToolHostFixture fixture;
    late MaterializedToolSet tools;
    Future<MaterializedToolSet> catalog() async =>
        (await buildModelToolCatalogForSession(
          sessionId: fixture.sessionId,
          environmentRuntime: fixture.runtime,
          extensions: remote.extensions,
        )).materialize();

    setUp(() async {
      await remote.start(RemoteToolBackend.filesystem);
      files = RemoteToolFiles();
      fixture = await createModelToolHostFixture(
        selectedProvider: _ReadProvider(files),
      );
      addTearDown(fixture.lifecycle.close);
      tools = await catalog();
    });

    Future<Stream<ToolExecutionEvent>> read(MaterializedToolSet catalog) async {
      final resolved = await const ToolInvocationResolver().resolve(
        invocationId: ToolInvocationId('read-invocation'),
        proposal: ProviderToolProposal(
          providerCallId: 'read-call',
          alias: 'read_file',
          arguments: {'path': 'src/a.txt'},
        ),
        tools: catalog,
        sessionId: fixture.sessionId,
        runId: RunId('read-run'),
      );
      final invocation = (resolved as ResolvedToolProposal).invocation;
      final allowed = await const ToolPolicyGate().evaluate(
        invocation: invocation,
        policy: const FixedToolPolicy(ToolPolicyDecision.allow),
        interruptionId: RunInterruptionId('unused'),
      );
      final run = AgentRun(
        id: invocation.context.runId,
        sessionId: fixture.sessionId,
      )..start();
      return run.startToolExecution(allowed as ToolExecutionAllowed).events();
    }

    test(
      'a held read cannot publish after retirement or retarget a replacement',
      () async {
        files.release = Completer<void>();
        addTearDown(files.unblock);
        final replacement = RemoteToolFiles()..text = 'replacement';
        final failed = expectLater(
          (await read(
            tools,
          )).forEach((_) => fail('Late read')).timeout(remoteToolBound),
          throwsA(isA<StaleToolBindingException>()),
        );
        await files.entered.future.timeout(remoteToolBound);
        await fixture.registration.close();
        addTearDown(
          fixture.registry
              .register(
                provider: fixture.registration.binding.provider,
                endpoint: ModelToolHostEndpoint(_ReadProvider(replacement)),
              )
              .close,
        );
        files.unblock();
        await failed;
        expect(files.reads, ['file:src/a.txt']);
        expect(replacement.reads, isEmpty);
        final fresh = await catalog();
        final next = await collectToolExecution(
          await read(fresh),
        ).timeout(remoteToolBound);
        expect(next.outcome.hostData['text'], 'replacement');
        expect(
          tools.byAlias('read_file')!.executable.validateBinding,
          throwsA(isA<StaleToolBindingException>()),
        );
      },
    );

    test(
      'retirement after terminal delivery rejects stream completion',
      () async {
        final received = <ToolExecutionEvent>[];
        final events = (await read(tools)).map((event) {
          received.add(event);
          if (event is ToolExecutionTerminal) {
            unawaited(fixture.registration.close());
          }
          return event;
        });
        await expectLater(
          collectToolExecution(events).timeout(remoteToolBound),
          throwsA(isA<StaleToolBindingException>()),
        );
        final terminal = received.single as ToolExecutionTerminal;
        expect(terminal.outcome.disposition, ToolOutcomeDisposition.success);
        expect(terminal.outcome.hostData['text'], files.text);
      },
    );

    test(
      'cancellation settles before read release and leaves the next operation usable',
      () async {
        files.release = Completer<void>();
        addTearDown(files.unblock);
        final subscription = (await read(
          tools,
        )).listen((_) => fail('Late read'));
        addTearDown(subscription.cancel);
        await files.entered.future.timeout(remoteToolBound);
        await subscription.cancel().timeout(remoteToolBound);
        expect(files.release!.isCompleted, isFalse);
        files.unblock();
        final next = await collectToolExecution(
          await read(tools),
        ).timeout(remoteToolBound);
        expect(next.outcome.hostData['text'], files.text);
        expect(files.reads, ['file:src/a.txt', 'file:src/a.txt']);
        expect(remote.host.isClosed, isFalse);
      },
    );
  });
}

final class _ReadProvider extends ModelToolHostProvider {
  _ReadProvider(this.files)
    : super(ProviderId('dev.adele.environment.host-test'));

  final RemoteToolFiles files;

  @override
  Future<EnvironmentTextFile> readFile(
    EnvironmentId environmentId,
    String relativePath,
  ) => files.readFile(relativePath);
}
