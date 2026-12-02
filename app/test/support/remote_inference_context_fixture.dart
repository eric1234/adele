import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_product/adele_product.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:test/test.dart';

StrategyInferenceMaterial inferenceTestStrategy() => StrategyInferenceMaterial(
  instructions: 'Exact strategy instructions.\n',
  input: [
    SemanticMessageInput(
      role: SemanticMessageRole.user,
      content: 'An explicit user request.',
    ),
  ],
);

Matcher requiredRemoteSourceFailure(String sourceId) =>
    isA<InferenceContextSourceFailed>()
        .having((error) => error.sourceId.value, 'sourceId', sourceId)
        .having((error) => error.cause, 'cause', isA<PluginRemoteFailure>());

final class InferenceTestContext implements InferenceContextSourceContext {
  InferenceTestContext(this.files, {RunId? runId})
    : runId = runId ?? RunId('authoritative-run');

  InferenceTestFiles files;
  bool available = true;
  final requested = <Type>[];
  final acquisitionEntered = Completer<void>();
  Completer<void>? releaseAcquisition;
  @override
  final session = Session(
    id: SessionId('authoritative-session'),
    taskId: TaskId('authoritative-task'),
    strategyId: OrchestrationStrategyId('dev.adele.test.strategy'),
  );
  @override
  final RunId runId;

  @override
  Future<T> requireHostService<T extends Object>() async {
    requested.add(T);
    if (available && T == AuthorizedEnvironmentFileReadFacet) {
      final captured = files;
      if (!acquisitionEntered.isCompleted) acquisitionEntered.complete();
      await releaseAcquisition?.future;
      return captured as T;
    }
    throw StateError('No authority granted for $T.');
  }
}

final class InferenceTestFiles implements AuthorizedEnvironmentFileReadFacet {
  String? text = 'Root guidance.\n';
  String revision = 'opaque-revision-1';
  Object? failure;
  bool stale = false;
  int validations = 0;
  final paths = <String>[];
  final directoryPaths = <String>[];
  final entered = Completer<void>();
  final settled = Completer<void>();
  Completer<void>? release;

  @override
  SessionId sessionId = SessionId('authoritative-session');
  @override
  final environmentId = EnvironmentId('authoritative-environment');

  @override
  void validateBinding() {
    validations++;
    if (stale) {
      throw const AuthorizedEnvironmentBindingStale('Provider retired.');
    }
  }

  @override
  Future<EnvironmentTextFile> readFile(String relativePath) async {
    paths.add(relativePath);
    if (!entered.isCompleted) entered.complete();
    try {
      await release?.future;
      if (failure case final Object error) throw error;
      if (text == null) {
        throw EnvironmentFailure(
          code: 'not_found',
          message: 'No file in the authorized Environment.',
          details: {'relativePath': relativePath},
        );
      }
      return EnvironmentTextFile(
        relativePath: relativePath,
        text: text!,
        sizeBytes: utf8.encode(text!).length,
        revision: revision,
      );
    } finally {
      if (!settled.isCompleted) settled.complete();
    }
  }

  void unblock() {
    final barrier = release;
    if (barrier != null && !barrier.isCompleted) barrier.complete();
  }

  @override
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) async {
    directoryPaths.add(relativePath);
    if (!entered.isCompleted) entered.complete();
    await release?.future;
    if (failure case final Object error) throw error;
    return EnvironmentDirectoryListing(
      relativePath: relativePath,
      entries: [
        EnvironmentDirectoryEntry(
          name: 'main.dart',
          relativePath: '$relativePath/main.dart',
          kind: EnvironmentDirectoryEntryKind.file,
        ),
      ],
    );
  }
}
