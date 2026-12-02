import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_product/adele_product.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:test/test.dart';

import 'remote_tool_fixture.dart';

Future<ToolProposalResolution> searchResolution(
  MaterializedToolSet tools,
  SessionId sessionId,
  Map<String, Object?> arguments, {
  RunId? runId,
}) => const ToolInvocationResolver()
    .resolve(
      invocationId: ToolInvocationId('search-invocation'),
      proposal: ProviderToolProposal(
        providerCallId: 'search-call',
        alias: 'search',
        arguments: arguments,
      ),
      tools: tools,
      sessionId: sessionId,
      runId: runId ?? RunId('search-run'),
    )
    .timeout(remoteToolBound);

Future<ToolInvocation> resolveSearch(
  MaterializedToolSet tools,
  SessionId sessionId,
  Map<String, Object?> arguments, {
  RunId? runId,
}) async {
  final result = await searchResolution(
    tools,
    sessionId,
    arguments,
    runId: runId,
  );
  expect(result, isA<ResolvedToolProposal>());
  return (result as ResolvedToolProposal).invocation;
}

Future<ToolOutcome> executeSearch(
  MaterializedToolSet tools,
  SessionId sessionId, {
  String path = 'src',
}) async {
  final invocation = await resolveSearch(tools, sessionId, {
    'pattern': 'needle.*',
    'path': path,
  });
  final observation = await collectToolExecution(
    invocation.tool.executable.execute(
      invocation.arguments,
      invocation.context,
    ),
  ).timeout(remoteToolBound);
  expect(observation.progress, isEmpty);
  return observation.outcome;
}

final class SearchContext implements ModelToolHostContext {
  SearchContext(this.files);
  SearchFiles files;
  final requested = <Type>[];
  @override
  final sessionId = SessionId('authoritative-session');

  @override
  Future<T> requireHostService<T extends Object>() async {
    requested.add(T);
    if (T == AuthorizedEnvironmentFileReadFacet) return files as T;
    throw StateError('No authority granted for $T.');
  }
}

final class SearchFiles implements AuthorizedEnvironmentFileReadFacet {
  SearchFiles({
    String environment = 'authoritative-environment',
    String session = 'authoritative-session',
  }) : environmentId = EnvironmentId(environment),
       sessionId = SessionId(session);

  @override
  final SessionId sessionId;
  @override
  final EnvironmentId environmentId;
  bool stale = false;
  final calls = <String>[];
  final text = <String, String>{
    'src/a.txt': 'Needle.* is different\nneedle.* first\n',
    'src/nested/b.txt': 'prefix needle.* nested\n',
  };
  final directories = <String, List<EnvironmentDirectoryEntry>>{
    '': [searchEntry('src', directory: true)],
    'src': [
      searchEntry('src/nested', directory: true),
      searchEntry('src/a.txt'),
    ],
    'src/nested': [searchEntry('src/nested/b.txt')],
  };
  String? blockPath;
  Completer<void>? release;
  final entered = Completer<void>();
  final settled = Completer<void>();

  @override
  void validateBinding() {
    if (stale) {
      throw const AuthorizedEnvironmentBindingStale('Provider retired.');
    }
  }

  @override
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) async {
    calls.add('directory:$relativePath');
    final entries = directories[relativePath];
    if (entries == null) {
      throw EnvironmentFailure(
        code: text.containsKey(relativePath) ? 'not_directory' : 'not_found',
        message: 'No directory at this authorized path.',
        details: {'relativePath': relativePath},
      );
    }
    return EnvironmentDirectoryListing(
      relativePath: relativePath,
      entries: entries,
    );
  }

  @override
  Future<EnvironmentTextFile> readFile(String relativePath) async {
    calls.add('file:$relativePath');
    if (relativePath == blockPath) {
      if (!entered.isCompleted) entered.complete();
      await release?.future;
      if (!settled.isCompleted) settled.complete();
    }
    final content = text[relativePath];
    if (content == null) {
      throw EnvironmentFailure(
        code: 'not_found',
        message: 'No file at this authorized path.',
        details: {'relativePath': relativePath},
      );
    }
    return EnvironmentTextFile(
      relativePath: relativePath,
      text: content,
      sizeBytes: utf8.encode(content).length,
      revision: 'opaque-$relativePath',
    );
  }

  void unblock() {
    final barrier = release;
    if (barrier != null && !barrier.isCompleted) barrier.complete();
  }
}

EnvironmentDirectoryEntry searchEntry(String path, {bool directory = false}) =>
    EnvironmentDirectoryEntry(
      name: path.split('/').last,
      relativePath: path,
      kind: directory
          ? EnvironmentDirectoryEntryKind.directory
          : EnvironmentDirectoryEntryKind.file,
    );
