import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_product/adele_product.dart';

final class RemoteToolContext implements ModelToolHostContext {
  RemoteToolContext(this.files, this.mutations);

  RemoteToolFiles files;
  RemoteToolFiles mutations;
  RemoteToolFiles process = RemoteToolFiles();
  RemoteToolShell shell = RemoteToolShell();
  Type? unavailable;
  final requested = <Type>[];

  @override
  SessionId sessionId = SessionId('tool-session');

  @override
  Future<T> requireHostService<T extends Object>() async {
    requested.add(T);
    if (T != unavailable) {
      if (T == AuthorizedEnvironmentFileReadFacet) return files as T;
      if (T == AuthorizedEnvironmentFileMutationFacet) return mutations as T;
      if (T == AuthorizedEnvironmentProcessFacet) return process as T;
      if (T == AuthorizedEnvironmentShellDescriptionFacet ||
          T == AuthorizedEnvironmentShellFacet) {
        return shell as T;
      }
    }
    throw StateError('No authority granted for $T.');
  }
}

final class RemoteToolShell
    implements
        AuthorizedEnvironmentShellDescriptionFacet,
        AuthorizedEnvironmentShellFacet {
  @override
  SessionId sessionId = SessionId('tool-session');
  @override
  EnvironmentId environmentId = EnvironmentId('tool-environment');
  EnvironmentShellProfile profile = EnvironmentShellProfile(
    profileId: 'profile:one',
    interpreter: '/selected/bash',
    dialect: 'bash',
  );
  Object? discoveryFailure;
  void Function()? beforeObserve;
  bool retired = false;
  int descriptions = 0;
  int starts = 0;
  final requests = <EnvironmentShellCommandRequest>[];
  final observers = <void Function()>{};
  Stream<EnvironmentProcessEvent>? stream;

  @override
  void validateBinding() {
    if (retired) throw const AuthorizedEnvironmentBindingStale('Retired shell');
  }

  @override
  Future<EnvironmentShellProfile> describeShell() async {
    descriptions++;
    if (discoveryFailure case final failure?) throw failure;
    return profile;
  }

  @override
  void Function() onRetire(void Function() observer) {
    beforeObserve?.call();
    validateBinding();
    observers.add(observer);
    return () => observers.remove(observer);
  }

  void retire() {
    retired = true;
    for (final observer in observers.toList()) {
      observer();
    }
  }

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  ) {
    validateBinding();
    requests.add(request);
    if (request.expectedProfileId != profile.profileId) {
      throw const EnvironmentFailure(
        code: environmentShellProfileChangedCode,
        message: 'Profile changed.',
        details: {},
      );
    }
    starts++;
    return stream ??
        Stream.fromIterable([
          for (final output in EnvironmentProcessOutputStream.values)
            EnvironmentProcessEvent(
              kind: EnvironmentProcessEventKind.output,
              completed: null,
              output: EnvironmentProcessOutput(
                stream: output,
                text: output == EnvironmentProcessOutputStream.stdout
                    ? 'out\n'
                    : 'err\n',
              ),
            ),
          EnvironmentProcessEvent(
            kind: EnvironmentProcessEventKind.completed,
            output: null,
            completed: EnvironmentProcessCompleted(
              termination: EnvironmentProcessTermination.exited,
              exitCode: 7,
              stdoutTruncated: false,
              stderrTruncated: false,
            ),
          ),
        ]);
  }
}

final class RemoteToolFiles
    implements
        AuthorizedEnvironmentFileReadFacet,
        AuthorizedEnvironmentFileMutationFacet,
        AuthorizedEnvironmentProcessFacet {
  String text = 'Captured authority';
  Object? bindingFailure;
  final reads = <String>[];
  final mutations = <Map<String, Object?>>[];
  final processRequests = <EnvironmentForegroundProcessRequest>[];
  final observers = <void Function()>{};
  Stream<EnvironmentProcessEvent>? processStream;
  Completer<void> entered = Completer<void>();
  Completer<void>? release;

  @override
  SessionId sessionId = SessionId('tool-session');
  @override
  EnvironmentId environmentId = EnvironmentId('tool-environment');

  @override
  void validateBinding() {
    if (bindingFailure case final Object error) throw error;
  }

  @override
  void Function() onRetire(void Function() observer) {
    validateBinding();
    observers.add(observer);
    return () => observers.remove(observer);
  }

  @override
  Future<EnvironmentTextFile> readFile(String relativePath) async {
    reads.add('file:$relativePath');
    if (!entered.isCompleted) entered.complete();
    await release?.future;
    return EnvironmentTextFile(
      relativePath: relativePath,
      text: text,
      sizeBytes: utf8.encode(text).length,
      revision: 'opaque-revision',
    );
  }

  @override
  Future<EnvironmentDirectoryListing> readDirectory(String relativePath) async {
    reads.add('directory:$relativePath');
    return EnvironmentDirectoryListing(
      relativePath: relativePath,
      entries: const [
        EnvironmentDirectoryEntry(
          name: 'probe.txt',
          relativePath: 'probe.txt',
          kind: EnvironmentDirectoryEntryKind.file,
        ),
      ],
    );
  }

  @override
  Future<EnvironmentTextFileCreation> createTextFile(
    String relativePath,
    String text,
  ) async {
    mutations.add({
      'operation': 'create',
      'relativePath': relativePath,
      'text': text,
    });
    if (!entered.isCompleted) entered.complete();
    await release?.future;
    return EnvironmentTextFileCreation(revision: 'created-revision');
  }

  @override
  Future<EnvironmentTextFileReplacement> replaceExistingTextFile(
    String relativePath,
    String replacementText,
    String expectedRevision,
  ) async {
    mutations.add({
      'operation': 'replace',
      'relativePath': relativePath,
      'text': replacementText,
      'expectedRevision': expectedRevision,
    });
    return const EnvironmentTextFileReplacement(revision: 'replaced-revision');
  }

  @override
  Future<void> deleteExistingTextFile(
    String relativePath,
    String expectedRevision,
  ) async {
    mutations.add({
      'operation': 'delete',
      'relativePath': relativePath,
      'expectedRevision': expectedRevision,
    });
  }

  void unblock() {
    if (release != null && !release!.isCompleted) release!.complete();
  }

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  ) {
    processRequests.add(request);
    return processStream ??
        Stream.fromIterable([
          for (final stream in EnvironmentProcessOutputStream.values)
            EnvironmentProcessEvent(
              kind: EnvironmentProcessEventKind.output,
              output: EnvironmentProcessOutput(
                stream: stream,
                text: stream == EnvironmentProcessOutputStream.stdout
                    ? 'out\n'
                    : 'err\n',
              ),
              completed: null,
            ),
          EnvironmentProcessEvent(
            kind: EnvironmentProcessEventKind.completed,
            output: null,
            completed: EnvironmentProcessCompleted(
              termination: EnvironmentProcessTermination.exited,
              exitCode: 7,
              stdoutTruncated: false,
              stderrTruncated: false,
            ),
          ),
        ]);
  }
}
