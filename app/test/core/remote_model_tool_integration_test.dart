@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:io';

import 'package:adele_environment/adele_environment.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/remote_search_fixture.dart';
import '../support/remote_tool_fixture.dart';

void main() {
  final remote = RemoteToolFixture([
    RemoteToolBackend.search,
  ], repository: Directory.current.parent);
  setUpAll(remote.prepare);
  late SearchFiles files;
  late SearchContext context;
  setUp(() async {
    await remote.startHost();
    files = SearchFiles();
    context = SearchContext(files);
  });

  Future<MaterializedToolSet> compose() async => (await ModelToolComposer(
    remote.extensions,
  ).materialize(context)).materialize();

  test('materialized Search captures exact Session authority, not later host '
      'resolution or caller Run identity', () async {
    await remote.start(RemoteToolBackend.search);
    final tools = await compose();
    final decoy = SearchFiles(environment: 'forged-environment')
      ..text['src/a.txt'] = 'needle.* forbidden replacement';
    context.files = decoy;
    final invocation = await resolveSearch(tools, context.sessionId, {
      'pattern': 'needle.*',
      'path': 'src/a.txt',
    }, runId: RunId('forged-run'));
    final effects = await invocation.tool.executable.describe(
      invocation.arguments,
      invocation.context,
    );
    expect(
      effects.targets.single.uri.toString(),
      'adele-environment:/${files.environmentId.value}/src/a.txt',
    );
    final result = await collectToolExecution(
      invocation.tool.executable.execute(
        invocation.arguments,
        invocation.context,
      ),
    ).timeout(remoteToolBound);
    expect(result.outcome.hostData['environmentId'], files.environmentId.value);
    expect(result.outcome.modelContent, contains('needle.* first'));
    expect(
      result.outcome.modelContent,
      isNot(contains('forbidden replacement')),
    );
    expect(decoy.calls, isEmpty);
    expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);

    final wrongSession = ToolExecutionContext(
      sessionId: SessionId('forged-session'),
      runId: invocation.context.runId,
      toolInvocationId: invocation.context.toolInvocationId,
    );
    final callsBefore = files.calls.toList();
    await expectLater(
      () => invocation.tool.executable.describe(
        invocation.arguments,
        wrongSession,
      ),
      throwsStateError,
    );
    await expectLater(
      invocation.tool.executable
          .execute(invocation.arguments, wrongSession)
          .toList()
          .timeout(remoteToolBound),
      throwsStateError,
    );
    expect(files.calls, callsBefore);
    expect(decoy.calls, isEmpty);
  });

  test(
    'a read facet from another Session fails materialization before file access',
    () async {
      await remote.start(RemoteToolBackend.search);
      context.files = SearchFiles(session: 'another-session');
      await expectLater(compose(), throwsStateError);
      expect(context.files.calls, isEmpty);
      expect(files.calls, isEmpty);
      expect(context.requested, [AuthorizedEnvironmentFileReadFacet]);
      context.files = files;
      expect(
        (await executeSearch(await compose(), context.sessionId)).disposition,
        ToolOutcomeDisposition.success,
      );
    },
  );

  test(
    'stale Environment fails old tools; only fresh materialization captures replacement',
    () async {
      await remote.start(RemoteToolBackend.search);
      final oldTools = await compose();
      files.stale = true;
      expect(
        oldTools.byAlias('search')!.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      final rejected = await searchResolution(oldTools, context.sessionId, {
        'pattern': 'needle.*',
      });
      expect(
        (rejected as RejectedToolProposal).failure.kind,
        ToolProposalFailureKind.staleBinding,
      );
      final replacement = SearchFiles()
        ..text['src/a.txt'] = 'needle.* replacement';
      context.files = replacement;
      final fresh = await compose();
      final outcome = await executeSearch(
        fresh,
        context.sessionId,
        path: 'src/a.txt',
      );
      expect(outcome.modelContent, contains('needle.* replacement'));
      expect(files.calls, isEmpty);
      expect(
        oldTools.byAlias('search')!.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(context.requested, [
        AuthorizedEnvironmentFileReadFacet,
        AuthorizedEnvironmentFileReadFacet,
      ]);
    },
  );

  test(
    'Environment retirement during a nested read rejects late Search results',
    () async {
      await remote.start(RemoteToolBackend.search);
      final tools = await compose();
      files.blockPath = 'src/nested/b.txt';
      files.release = Completer<void>();
      addTearDown(files.unblock);
      final failed = expectLater(
        executeSearch(tools, context.sessionId),
        throwsA(isA<StaleToolBindingException>()),
      );
      await files.entered.future.timeout(remoteToolBound);
      files.stale = true;
      files.unblock();
      await failed;
      expect(files.calls, [
        'directory:src',
        'file:src/a.txt',
        'directory:src/nested',
        'file:src/nested/b.txt',
      ]);
      expect(
        tools.byAlias('search')!.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
    },
  );

  test(
    'Environment retirement after terminal delivery rejects Search stream completion',
    () async {
      await remote.start(RemoteToolBackend.search);
      final tools = await compose();
      final invocation = await resolveSearch(tools, context.sessionId, {
        'pattern': 'needle.*',
        'path': 'src',
      });
      final received = <ToolExecutionEvent>[];
      final events = invocation.tool.executable
          .execute(invocation.arguments, invocation.context)
          .map((event) {
            received.add(event);
            if (event is ToolExecutionTerminal) {
              // The adapter already validated and delivered this event. Retire
              // before done, without cancelling or validating from the consumer.
              files.stale = true;
            }
            return event;
          });

      await expectLater(
        collectToolExecution(events).timeout(remoteToolBound),
        throwsA(isA<StaleToolBindingException>()),
      );
      expect(received, hasLength(1));
      expect(received.single, isA<ToolExecutionTerminal>());
      final terminal = received.single as ToolExecutionTerminal;
      expect(terminal.outcome.disposition, ToolOutcomeDisposition.success);
      expect(terminal.outcome.hostData['matches'], hasLength(2));
      expect(files.stale, isTrue);
    },
  );

  test('cancelling Search with a pending nested read settles before provider '
      'release and late completion cannot poison the next operation', () async {
    await remote.start(RemoteToolBackend.search);
    final tools = await compose();
    files.blockPath = 'src/nested/b.txt';
    files.release = Completer<void>();
    addTearDown(files.unblock);
    final invocation = await resolveSearch(tools, context.sessionId, {
      'pattern': 'needle.*',
    });
    final events = <ToolExecutionEvent>[];
    final errors = <Object>[];
    final subscription = invocation.tool.executable
        .execute(invocation.arguments, invocation.context)
        .listen(events.add, onError: errors.add);
    addTearDown(subscription.cancel);
    await files.entered.future.timeout(remoteToolBound);
    expect(files.calls.last, 'file:src/nested/b.txt');
    await subscription.cancel().timeout(remoteToolBound);
    expect(files.release!.isCompleted, isFalse);
    expect(events, isEmpty);
    expect(errors, isEmpty);
    files.unblock();
    await files.settled.future.timeout(remoteToolBound);
    final next = await executeSearch(tools, context.sessionId);
    expect(next.disposition, ToolOutcomeDisposition.success);
    expect(next.hostData['matches'], hasLength(2));
    expect(events, isEmpty);
    expect(errors, isEmpty);
    expect(remote.host.isClosed, isFalse);
  });
}
