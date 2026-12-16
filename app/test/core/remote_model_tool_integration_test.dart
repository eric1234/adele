@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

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

  Future<MaterializedToolSet> compose(ModelToolHostContext context) async =>
      (await ModelToolComposer(
        remote.extensions,
      ).materialize(context)).materialize();

  final lines = EnvironmentContentSearchResult(
    limit: 1,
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
      final tools = await compose(context);
      context.authority = other.authority;
      await expectLater(compose(context), throwsStateError);
      expect(other.provider.descriptions, isEmpty);

      final invocation = await resolveSearch(tools, context.sessionId, {
        'pattern': 'needle.*',
        'path': 'src/a.txt',
        'limit': 1,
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
      await expectLater(
        executable
            .execute(invocation.arguments, wrongSession)
            .toList()
            .timeout(remoteToolBound),
        throwsStateError,
      );
      expect(context.provider.requests, isEmpty);
      final environment = context.fixture.environmentId;
      final effects = await executable.describe(
        invocation.arguments,
        invocation.context,
      );
      expect(
        effects.targets.single.uri.toString(),
        'adele-environment:/${environment.value}/src/a.txt',
      );
      context.provider.content = Stream.value(lines);
      final outcome = await executeResolvedSearch(invocation);
      expect(outcome.hostData['environmentId'], environment.value);
      expect(outcome.hostData['limit'], 1);
      expect(outcome.modelContent, contains('needle first'));
      expect(context.provider.environments, [environment]);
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
          final tools = await compose(context);
          final invocation = await resolveSearch(tools, context.sessionId, {
            'pattern': pattern,
            'limit': 1,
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
          final events = invocation.tool.executable.execute(
            invocation.arguments,
            invocation.context,
          );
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
            final next = await executeResolvedSearch(invocation);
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
    late RemoteToolContext context;
    late MaterializedToolSet tools;
    setUp(() async {
      await remote.start(RemoteToolBackend.filesystem);
      files = RemoteToolFiles();
      context = RemoteToolContext(files, RemoteToolFiles());
      tools = await compose(context);
    });

    Future<Stream<ToolExecutionEvent>> read(MaterializedToolSet catalog) async {
      final resolved = await const ToolInvocationResolver().resolve(
        invocationId: ToolInvocationId('read-invocation'),
        proposal: ProviderToolProposal(
          providerCallId: 'read-call',
          alias: 'read_file',
          arguments: {'relativePath': 'src/a.txt'},
        ),
        tools: catalog,
        sessionId: context.sessionId,
        runId: RunId('read-run'),
      );
      final invocation = (resolved as ResolvedToolProposal).invocation;
      return invocation.tool.executable.execute(
        invocation.arguments,
        invocation.context,
      );
    }

    test(
      'a held read cannot publish after retirement or retarget a replacement',
      () async {
        files.release = Completer<void>();
        addTearDown(files.unblock);
        final replacement = RemoteToolFiles()..text = 'replacement';
        context.files = replacement;
        final failed = expectLater(
          (await read(
            tools,
          )).forEach((_) => fail('Late read')).timeout(remoteToolBound),
          throwsA(isA<StaleToolBindingException>()),
        );
        await files.entered.future.timeout(remoteToolBound);
        files.bindingFailure = const AuthorizedEnvironmentBindingStale(
          'Provider retired.',
        );
        files.unblock();
        await failed;
        expect(files.reads, ['file:src/a.txt']);
        expect(replacement.reads, isEmpty);
        final fresh = await compose(context);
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
            files.bindingFailure = const AuthorizedEnvironmentBindingStale(
              'Retired before done.',
            );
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
