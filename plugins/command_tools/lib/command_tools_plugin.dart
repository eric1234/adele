/// Stock foreground command tool for Session-authorized Environments.
library;

import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';

import 'src/command_output_search.dart';
import 'src/command_output_search_tool.dart';
import 'src/command_transcripts.dart';
import 'src/process_outcome.dart';

export 'src/command_output_search.dart';
export 'src/command_output_search_tool.dart';
export 'src/command_transcripts.dart';

final PluginId commandToolsPluginId = PluginId(
  'dev.adele.plugin.command-tools',
);

final ToolId runCommandToolId = ToolId(
  'dev.adele.plugin.command-tools.run-command',
);

final ExtensionId commandToolsExtensionId = ExtensionId(
  'dev.adele.plugin.command-tools.model-tools',
);

/// Shared semantic registration for in-process and remote Command Tools.
ToolRegistration commandToolRegistration(
  AuthorizedEnvironmentProcessFacet process, {
  CommandTranscriptStore? transcripts,
  EnvironmentShellProfile? shellProfile,
  AuthorizedEnvironmentShellFacet? shell,
}) {
  if (shell != null &&
      (shellProfile == null ||
          shell.sessionId != process.sessionId ||
          shell.environmentId != process.environmentId)) {
    throw ArgumentError('Shell and process must describe the same authority.');
  }
  return _RunCommandExecutable(
    process,
    transcripts,
    shellProfile,
    shell,
  ).registration;
}

final class CommandToolsPlugin {
  const CommandToolsPlugin({this.transcripts, this.enableShell = false});

  /// Required for execution; description/validation never allocate capture.
  final CommandTranscriptStore? transcripts;

  /// Opts into contexts supplying both authorized shell facets. Existing
  /// process-only contexts need not implement shell service discovery.
  final bool enableShell;

  ExtensionRegistration activate(ExtensionRegistry extensions) =>
      extensions.register(
        point: modelToolContributions,
        id: commandToolsExtensionId,
        value: _CommandModelTools(transcripts, enableShell),
      );

  /// Independent read-only contribution; does not request a process facet.
  /// Keep its registration alive for the lifetime of search continuations.
  ExtensionRegistration activateSearch(ExtensionRegistry extensions) {
    final store = transcripts;
    if (store == null) {
      throw StateError('Command output search requires transcript storage.');
    }
    return extensions.register(
      point: modelToolContributions,
      id: commandOutputSearchExtensionId,
      value: _CommandOutputSearchTools(CommandOutputSearch(store)),
    );
  }
}

final class _CommandOutputSearchTools implements ModelToolContribution {
  const _CommandOutputSearchTools(this.search);

  final CommandOutputSearch search;

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async => [searchCommandOutputToolRegistration(search)];
}

final class _CommandModelTools implements ModelToolContribution {
  const _CommandModelTools(this.transcripts, this.enableShell);

  final CommandTranscriptStore? transcripts;
  final bool enableShell;

  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async {
    final AuthorizedEnvironmentProcessFacet process = await context
        .requireHostService<AuthorizedEnvironmentProcessFacet>();
    if (process.sessionId != context.sessionId) {
      throw StateError('The process authority belongs to another Session.');
    }
    EnvironmentShellProfile? shellProfile;
    AuthorizedEnvironmentShellFacet? shell;
    if (enableShell) {
      final description = await context
          .requireHostService<AuthorizedEnvironmentShellDescriptionFacet>();
      shell = await context
          .requireHostService<AuthorizedEnvironmentShellFacet>();
      for (final authority in [description, shell]) {
        if (authority.sessionId != process.sessionId ||
            authority.environmentId != process.environmentId) {
          throw StateError(
            'Shell and process must describe the same authority.',
          );
        }
        authority.validateBinding();
      }
      try {
        shellProfile = await description.describeShell();
      } on EnvironmentFailure catch (error) {
        if (error.code != environmentShellUnavailableCode) rethrow;
      }
      // Discovery may have awaited a provider that retired in the meantime.
      description.validateBinding();
      shell.validateBinding();
      process.validateBinding();
      if (shellProfile == null) shell = null;
    }
    return <ToolRegistration>[
      commandToolRegistration(
        process,
        transcripts: transcripts,
        shellProfile: shellProfile,
        shell: shell,
      ),
    ];
  }
}

final class _RunCommandExecutable implements ToolExecutable {
  const _RunCommandExecutable(
    this._process,
    this._transcripts,
    this._shellProfile,
    this._shell,
  );

  static const int _defaultTimeoutSeconds = 120;
  static const _previewFields = {'previewHeadLines', 'previewTailLines'};
  static const _maximumPreviewLines = 100;

  final AuthorizedEnvironmentProcessFacet _process;
  final CommandTranscriptStore? _transcripts;
  final EnvironmentShellProfile? _shellProfile;
  final AuthorizedEnvironmentShellFacet? _shell;

  ToolRegistration get registration {
    final shellDescription = _shellProfile == null
        ? 'shell syntax requires explicitly invoking an available shell. '
        : 'Alternatively, provide shellCommand as one raw script for the '
              'Environment-selected interpreter '
              '${_summaryQuote(_shellProfile.interpreter, maximumCodeUnits: 4096)} '
              'with dialect ${_summaryQuote(_shellProfile.dialect)}. '
              'Use this dialect for shellCommand; shell behavior is not necessarily '
              'POSIX. Shell text is passed verbatim to the selected Environment '
              'shell, without implicit script options. A normal shell exit code '
              'is the interpreter process exit code, not inferred success for '
              'every pipeline component. '
              'Use exactly one of program or shellCommand. With shellCommand, '
              'omit arguments entirely, even an empty array. The script '
              'must contain non-whitespace text and is '
              'limited to $maximumShellCommandCodeUnits UTF-16 code units. ';
    return ToolRegistration(
      definition: ToolDefinition(
        id: runCommandToolId,
        description:
            'Run one foreground command in the current Session Environment.',
      ),
      modelDefinition: ModelToolDefinition(
        alias: 'run_command',
        description:
            'Use for builds, tests, Git, and other operations requiring program '
            'execution. Prefer an available dedicated file-reading, content-search, '
            'or file-editing tool when adequate. Use commands when those tools are '
            'absent or unsuitable, including for discovery, generators and formatters. '
            'Run one foreground command in the current Session Environment. '
            'Prefer separate calls for commands whose output or exit status '
            'matters independently, even when they share a purpose. For example, '
            'propose `git status` and `git diff` as separate calls in the same '
            'response so the user can inspect or approve each independently. '
            'Keep setup, pipelines and scripts together when needed for one '
            'operation. Separate committing from publishing: verify the commit '
            'before proposing a push. '
            'Prefer direct arguments and workingDirectory when sufficient. '
            'For direct execution, program is one executable name or path and '
            'arguments are passed verbatim. This form does not implicitly invoke a '
            'shell or interpret pipes, redirects, chaining or variable expansion; '
            '$shellDescription'
            'workingDirectory is Environment-relative; omitted or empty means the '
            'Environment root. Prefer the default $_defaultTimeoutSeconds-second '
            'timeout unless the expected workload or observed duration of '
            'comparable commands warrants more time. Allow reasonable headroom. '
            'Long-running foreground operations can explicitly request '
            'timeoutSeconds up to '
            '$environmentForegroundProcessTimeoutLimitSeconds seconds per invocation. '
            'Do not use nohup, setsid, detached shells, or redirected temporary log '
            'files merely to bypass command timeouts or obtain normal output. '
            'By default, previews show both ends of each stream, with more room '
            'on failure than on success. For builds and tests, prefer this default '
            'unless you need specific lines. Use previewTailLines for the last '
            'lines of each stream (0 for status only) or previewHeadLines for '
            'the first. If you set one count, the other defaults to zero. '
            'Avoid pipes or redirection solely to shorten the reply. '
            'Keep pipelines needed for the task. '
            'Inspect returned termination, exit code, output, and capture '
            'status: tool completion alone does not prove program or validation '
            'success. termination: timedOut means the program did not complete '
            'normally. A nonzero exit code is a process result, not necessarily a '
            'tool-infrastructure failure. Model-preview truncation is distinct '
            'from incomplete capture; full captured output remains available to '
            'the user through Command Output. Use search_command_output with the '
            'returned runId and toolInvocationId to find omitted text without rerunning.',
        argumentsSchema: <String, Object?>{
          'type': 'object',
          if (_shellProfile == null) 'required': <Object?>['program'],
          'properties': <String, Object?>{
            'program': <String, Object?>{'type': 'string', 'minLength': 1},
            if (_shellProfile != null)
              'shellCommand': <String, Object?>{
                'type': 'string',
                'minLength': 1,
                'maxLength': maximumShellCommandCodeUnits,
                'description':
                    'Raw script for shell features such as pipelines, redirection '
                    'or expansion. Prefer program and arguments for ordinary '
                    'commands. Mutually exclusive with program and arguments.',
              },
            'arguments': <String, Object?>{
              'type': 'array',
              'items': <String, Object?>{'type': 'string'},
            },
            'workingDirectory': <String, Object?>{'type': 'string'},
            'timeoutSeconds': <String, Object?>{
              'type': 'integer',
              'minimum': 1,
              'maximum': environmentForegroundProcessTimeoutLimitSeconds,
            },
            for (final field in _previewFields)
              field: {
                'type': 'integer',
                'minimum': 0,
                'maximum': _maximumPreviewLines,
              },
          },
          'additionalProperties': false,
        },
      ),
      executable: this,
    );
  }

  @override
  CanonicalToolArguments validateAndNormalize(
    Map<String, Object?> proposedArguments,
  ) {
    const Set<String> fields = <String>{
      'program',
      'shellCommand',
      'arguments',
      'workingDirectory',
      'timeoutSeconds',
      ..._previewFields,
    };
    final isShell = proposedArguments.containsKey('shellCommand');
    if (proposedArguments.keys.any((String key) => !fields.contains(key)) ||
        isShell == proposedArguments.containsKey('program')) {
      throw const ToolArgumentValidationException(
        'run_command requires exactly one of program or shellCommand and accepts '
        'only arguments, workingDirectory, timeoutSeconds, previewHeadLines and '
        'previewTailLines as optional fields.',
      );
    }
    if (isShell) {
      if (_shellProfile == null) {
        throw const ToolArgumentValidationException(
          'shellCommand is unavailable in this Environment.',
        );
      }
      final command = proposedArguments['shellCommand'];
      if (command is! String ||
          command.length > maximumShellCommandCodeUnits ||
          proposedArguments.containsKey('arguments')) {
        throw const ToolArgumentValidationException(
          'shellCommand must be a string of at most '
          '$maximumShellCommandCodeUnits UTF-16 code units; arguments must be omitted.',
        );
      }
    } else if (proposedArguments['program'] is! String ||
        (proposedArguments['program']! as String).isEmpty) {
      throw const ToolArgumentValidationException(
        'run_command program must be a non-empty string.',
      );
    }
    final Object? proposedArgumentList = proposedArguments['arguments'];
    if (proposedArguments.containsKey('arguments') &&
        (proposedArgumentList is! List<Object?> ||
            proposedArgumentList.any((Object? value) => value is! String))) {
      throw const ToolArgumentValidationException(
        'run_command arguments must be an array of strings.',
      );
    }
    final Object? proposedWorkingDirectory =
        proposedArguments['workingDirectory'];
    if (proposedArguments.containsKey('workingDirectory') &&
        proposedWorkingDirectory is! String) {
      throw const ToolArgumentValidationException(
        'run_command workingDirectory must be a string.',
      );
    }
    final Object? proposedTimeout = proposedArguments['timeoutSeconds'];
    if (proposedArguments.containsKey('timeoutSeconds') &&
        proposedTimeout is! int) {
      throw const ToolArgumentValidationException(
        'run_command timeoutSeconds must be an integer.',
      );
    }

    final preview = <String, int>{};
    for (final field in _previewFields) {
      if (!proposedArguments.containsKey(field)) continue;
      final count = proposedArguments[field];
      if (count is! int || count < 0 || count > _maximumPreviewLines) {
        throw ToolArgumentValidationException(
          'run_command $field must be an integer from 0 to $_maximumPreviewLines.',
        );
      }
      preview[field] = count;
    }

    final List<String> arguments = proposedArgumentList == null
        ? <String>[]
        : List<String>.from(proposedArgumentList as List<Object?>);
    final String workingDirectory = _canonicalWorkingDirectory(
      proposedWorkingDirectory as String? ?? '',
    );
    final int timeoutSeconds =
        proposedTimeout as int? ?? _defaultTimeoutSeconds;
    try {
      if (isShell) {
        final request = EnvironmentShellCommandRequest(
          command: proposedArguments['shellCommand']! as String,
          expectedProfileId: _shellProfile!.profileId,
          relativeWorkingDirectory: workingDirectory,
          timeoutSeconds: timeoutSeconds,
        );
        return CanonicalToolArguments(<String, Object?>{
          'shellCommand': request.command,
          'workingDirectory': request.relativeWorkingDirectory,
          'timeoutSeconds': request.timeoutSeconds,
          ...preview,
        });
      }
      final EnvironmentForegroundProcessRequest request =
          EnvironmentForegroundProcessRequest(
            program: proposedArguments['program']! as String,
            arguments: arguments,
            relativeWorkingDirectory: workingDirectory,
            timeoutSeconds: timeoutSeconds,
          );
      return CanonicalToolArguments(<String, Object?>{
        'program': request.program,
        'arguments': request.arguments,
        'workingDirectory': request.relativeWorkingDirectory,
        'timeoutSeconds': request.timeoutSeconds,
        ...preview,
      });
    } on FormatException catch (error) {
      throw ToolArgumentValidationException(error.message);
    }
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    _requireAuthorizedSession(context);
    final String workingDirectory =
        arguments.snapshot['workingDirectory']! as String;
    final int timeoutSeconds = arguments.snapshot['timeoutSeconds']! as int;
    final String location = workingDirectory.isEmpty
        ? 'Environment root'
        : 'Environment directory ${arguments.snapshot.containsKey('shellCommand') ? _summaryQuote(workingDirectory) : jsonEncode(workingDirectory)}';
    final shellCommand = arguments.snapshot['shellCommand'] as String?;
    return EffectDescription(
      effects: const <ToolEffect>[ToolEffect.processExecution],
      targets: <EffectTarget>[
        EffectTarget(
          uri: Uri(
            scheme: 'adele-environment',
            path: '/${_process.environmentId.value}/',
          ),
          scope: null,
        ),
      ],
      summary: shellCommand == null
          ? 'Run program ${jsonEncode(arguments.snapshot['program'])} with arguments '
                '${jsonEncode(arguments.snapshot['arguments'])} from $location with a '
                '$timeoutSeconds-second timeout.'
          : 'Run shell command ${_summaryQuote(shellCommand, maximumCodeUnits: 160)} '
                'using interpreter ${_summaryQuote(_shellProfile!.interpreter)}, '
                'dialect ${_summaryQuote(_shellProfile.dialect)}, '
                'profile ${_summaryQuote(_shellProfile.profileId, maximumCodeUnits: 256)} from $location '
                'with a $timeoutSeconds-second timeout. '
                'The full script is preserved in the canonical arguments.',
      uncertainty: EffectUncertainty.uncertain,
    );
  }

  @override
  void validateBinding() {
    try {
      _process.validateBinding();
      _shell?.validateBinding();
    } on AuthorizedEnvironmentBindingStale catch (error) {
      throw StaleToolBindingException(
        error.message,
        cause: error.cause ?? error,
      );
    } on AuthorizedEnvironmentBindingUnavailable catch (error) {
      throw ToolBindingUnavailableException(
        error.message,
        cause: error.cause ?? error,
      );
    }
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) {
    StreamIterator<EnvironmentProcessEvent>? producer;
    bool cancelled = false;
    Future<void>? work;
    Future<void>? cancellation;
    Future<void> stopProducer() =>
        cancellation ??= producer?.cancel() ?? Future<void>.value();
    late final StreamController<ToolExecutionEvent> controller;
    Future<ToolOutcome> run() async {
      final _BoundedCommandOutput stdout = _BoundedCommandOutput();
      final _BoundedCommandOutput stderr = _BoundedCommandOutput();
      CommandCaptureWriter? capture;
      EnvironmentProcessCompleted? completed;
      bool executionAdmitted = false;
      try {
        _requireAuthorizedSession(context);
        final transcripts = _transcripts;
        if (transcripts == null) {
          throw StateError(
            'Command execution requires a transcript storage service.',
          );
        }
        final shellCommand = arguments.snapshot['shellCommand'] as String?;
        EnvironmentShellCommandRequest? shellRequest;
        EnvironmentForegroundProcessRequest? directRequest;
        if (shellCommand != null) {
          if (_shell == null || _shellProfile == null) {
            throw StateError('Command execution requires a shell authority.');
          }
          shellRequest = EnvironmentShellCommandRequest(
            command: shellCommand,
            expectedProfileId: _shellProfile.profileId,
            relativeWorkingDirectory:
                arguments.snapshot['workingDirectory']! as String,
            timeoutSeconds: arguments.snapshot['timeoutSeconds']! as int,
          );
          capture = await transcripts.beginShell(
            context: context,
            environmentId: _process.environmentId.value,
            profile: _shellProfile,
            request: shellRequest,
          );
        } else {
          directRequest = _requestFromCanonical(arguments);
          capture = await transcripts.begin(
            context: context,
            environmentId: _process.environmentId.value,
            request: directRequest,
          );
        }
        if (cancelled) throw StateError('Command execution was cancelled.');
        // Storage and the unique header commit precede listening to the lazy
        // process stream. Invocation identity does not grant process authority.
        executionAdmitted = true;
        producer = StreamIterator(
          shellRequest == null
              ? _process.runForegroundProcess(directRequest!)
              : _shell!.runShellCommand(shellRequest),
        );
        capture.cancelProducer = stopProducer;
        while (!cancelled && await producer!.moveNext()) {
          final event = producer!.current;
          if (completed != null) {
            throw const _ProcessStreamContractViolation(
              'The Environment process stream emitted an event after completion.',
            );
          }
          switch (event.kind) {
            case EnvironmentProcessEventKind.output:
              final EnvironmentProcessOutput output = event.output!;
              switch (output.stream) {
                case EnvironmentProcessOutputStream.stdout:
                  stdout.add(output.text);
                case EnvironmentProcessOutputStream.stderr:
                  stderr.add(output.text);
              }
              await capture.append(output);
            case EnvironmentProcessEventKind.completed:
              completed = event.completed!;
          }
        }
        if (completed == null) {
          throw const _ProcessStreamContractViolation(
            'The Environment process stream ended without completion.',
          );
        }
        await stopProducer();
        await capture.seal(completed);
        if (completed.stdoutTruncated || completed.stderrTruncated) {
          throw StateError('The Environment did not deliver complete output.');
        }
        return _success(arguments, completed, stdout, stderr, context);
      } on Object catch (error) {
        Object? cleanupFailure;
        try {
          await stopProducer();
        } on Object catch (cleanupError) {
          cleanupFailure = cleanupError;
        }
        final details = error is EnvironmentFailure
            ? error.details
            : const <String, Object?>{};
        // Typed completion is one coherent fact, including a null timeout exit
        // code. Optional diagnostics may supply only a valid complete pair.
        final processOutcome = completed == null
            ? parseCommandProcessOutcome(
                details['termination'],
                details['exitCode'],
              )
            : (
                termination: completed.termination.name,
                exitCode: completed.exitCode,
              );
        final termination = processOutcome?.termination;
        final exitCode = processOutcome?.exitCode;
        await capture?.fail(
          'Command execution or capture failed; effects may have occurred.',
          termination: termination,
          exitCode: exitCode,
        );
        return _failure(
          arguments,
          stdout,
          stderr,
          failure: error is _SessionAuthorityViolation
              ? 'The Run Command tool is not authorized for this Session.'
              : error is EnvironmentFailure
              ? 'Environment command failed: ${_providerExcerpt(error.message)}'
              : 'Command execution or transcript capture failed.',
          kind: error is AuthorizedEnvironmentBindingStale
              ? ToolFailureKind.staleBinding
              : error is EnvironmentFailure &&
                    details['outputIncomplete'] != true
              ? ToolFailureKind.domain
              : ToolFailureKind.infrastructure,
          cause: error,
          captureReference: capture == null ? null : _captureReference(context),
          certainty: executionAdmitted
              ? EffectCertainty.uncertain
              : EffectCertainty.knownNotOccurred,
          diagnostics: {
            'captureState': 'failed',
            'stdoutTruncated':
                stdout.truncated ||
                completed?.stdoutTruncated == true ||
                details['stdoutTruncated'] == true,
            'stderrTruncated':
                stderr.truncated ||
                completed?.stderrTruncated == true ||
                details['stderrTruncated'] == true,
            if (cleanupFailure != null) 'cleanupFailed': true,
            'termination': ?termination,
            'exitCode': ?exitCode,
            if (error is EnvironmentFailure) ...{
              'code': error.code,
              'message': error.message,
              // Outcome facts are exposed only in the validated fields above;
              // malformed optional values must not break structured diagnostics.
              'details': {
                for (final entry in error.details.entries)
                  if (entry.key != 'termination' && entry.key != 'exitCode')
                    entry.key: entry.value,
              },
            },
          },
        );
      } finally {
        try {
          await stopProducer();
        } on Object {
          // The primary outcome already carries the failure. Cleanup cannot
          // replace it or prevent capture from becoming honestly non-complete.
        } finally {
          await capture?.fail(
            'Capture interrupted before acknowledged completion.',
            termination: completed?.termination.name,
            exitCode: completed?.exitCode,
          );
        }
      }
    }

    controller = StreamController<ToolExecutionEvent>(
      onListen: () {
        work = run()
            .then<void>(
              (outcome) {
                if (!cancelled) controller.add(ToolExecutionTerminal(outcome));
              },
              onError: (Object error, StackTrace stack) {
                if (!cancelled) controller.addError(error, stack);
              },
            )
            .whenComplete(() => unawaited(controller.close()));
      },
      onCancel: () async {
        cancelled = true;
        // Unlike an async generator suspended on moveNext, this directly
        // interrupts a silent producer without waiting for another event.
        try {
          await stopProducer();
        } on Object {
          // run() reports cleanup failure without letting it strand its writer.
        }
        await work;
      },
    );
    return controller.stream;
  }

  EnvironmentForegroundProcessRequest _requestFromCanonical(
    CanonicalToolArguments arguments,
  ) => EnvironmentForegroundProcessRequest(
    program: arguments.snapshot['program']! as String,
    arguments: List<String>.from(
      arguments.snapshot['arguments']! as List<Object?>,
    ),
    relativeWorkingDirectory: arguments.snapshot['workingDirectory']! as String,
    timeoutSeconds: arguments.snapshot['timeoutSeconds']! as int,
  );

  ToolOutcome _success(
    CanonicalToolArguments arguments,
    EnvironmentProcessCompleted completed,
    _BoundedCommandOutput stdout,
    _BoundedCommandOutput stderr,
    ToolExecutionContext context,
  ) {
    final bool stdoutTruncated = completed.stdoutTruncated || stdout.truncated;
    final bool stderrTruncated = completed.stderrTruncated || stderr.truncated;
    return ToolOutcome(
      disposition: ToolOutcomeDisposition.success,
      effectCertainty: EffectCertainty.knownOccurred,
      modelContent: _modelResult(
        arguments,
        termination: completed.termination.name,
        exitCode: completed.exitCode,
        stdout: stdout,
        stderr: stderr,
        captureReference: _captureReference(context),
      ),
      hostData: <String, Object?>{
        ..._baseHostData(arguments, stdout, stderr),
        ..._captureReference(context),
        'termination': completed.termination.name,
        'exitCode': completed.exitCode,
        'captureState': 'complete',
        'stdoutTruncated': stdoutTruncated,
        'stderrTruncated': stderrTruncated,
      },
    );
  }

  ToolOutcome _failure(
    CanonicalToolArguments arguments,
    _BoundedCommandOutput stdout,
    _BoundedCommandOutput stderr, {
    required String failure,
    required ToolFailureKind kind,
    required Object cause,
    Map<String, Object?>? captureReference,
    Map<String, Object?> diagnostics = const <String, Object?>{},
    EffectCertainty certainty = EffectCertainty.uncertain,
  }) => ToolOutcome(
    disposition: ToolOutcomeDisposition.failure,
    failureKind: kind,
    effectCertainty: certainty,
    modelContent: _modelResult(
      arguments,
      termination: diagnostics['termination'] as String?,
      exitCode: diagnostics['exitCode'] as int?,
      stdout: stdout,
      stderr: stderr,
      captureReference: captureReference,
      failure: failure,
    ),
    hostData: <String, Object?>{
      ..._baseHostData(arguments, stdout, stderr),
      ...?captureReference,
      'stdoutTruncated': stdout.truncated,
      'stderrTruncated': stderr.truncated,
      ...diagnostics,
    },
    hostDiagnostic: cause.toString(),
    cause: cause,
  );

  Map<String, Object?> _baseHostData(
    CanonicalToolArguments arguments,
    _BoundedCommandOutput stdout,
    _BoundedCommandOutput stderr,
  ) => <String, Object?>{
    'environmentId': _process.environmentId.value,
    if (arguments.snapshot.containsKey('shellCommand')) ...{
      'executionForm': 'shell',
      'shellCommand': arguments.snapshot['shellCommand'],
      'shellProfile': {
        'profileId': _shellProfile!.profileId,
        'interpreter': _shellProfile.interpreter,
        'dialect': _shellProfile.dialect,
      },
    } else ...{
      'program': arguments.snapshot['program'],
      'arguments': arguments.snapshot['arguments'],
    },
    'workingDirectory': arguments.snapshot['workingDirectory'],
    'timeoutSeconds': arguments.snapshot['timeoutSeconds'],
    'stdout': stdout.value,
    'stderr': stderr.value,
  };

  void _requireAuthorizedSession(ToolExecutionContext context) {
    if (context.sessionId != _process.sessionId) {
      throw _SessionAuthorityViolation(context.sessionId.toString());
    }
  }
}

/// Host preview and maximum model text per stream, not a capture limit.
const int maximumRetainedCommandOutputCharacters = 8 * 1024;

const int _retainedCommandOutputHeadCharacters =
    maximumRetainedCommandOutputCharacters ~/ 2;

final class _BoundedCommandOutput {
  final StringBuffer _head = StringBuffer();
  int _headRemaining = _retainedCommandOutputHeadCharacters;
  int _observed = 0;
  String _tail = '';

  bool get truncated => _observed > maximumRetainedCommandOutputCharacters;
  String get value => '${_head.toString()}$_tail';
  int get _tailCapacity =>
      maximumRetainedCommandOutputCharacters - _head.length;

  void add(String text) {
    _observed += text.length;
    int offset = 0;
    if (_headRemaining > 0) {
      final int requestedEnd = text.length < _headRemaining
          ? text.length
          : _headRemaining;
      int end = requestedEnd;
      if (end < text.length && _isHighSurrogate(text.codeUnitAt(end - 1))) {
        end--;
      }
      _head.write(text.substring(0, end));
      offset = end;
      _headRemaining = end < requestedEnd ? 0 : _headRemaining - end;
    }
    if (offset < text.length) _retainTail(text.substring(offset));
  }

  void _retainTail(String text) {
    if (text.length >= _tailCapacity) {
      int start = text.length - _tailCapacity;
      if (_isLowSurrogate(text.codeUnitAt(start))) start++;
      _tail = text.substring(start);
      return;
    }
    final String combined = '$_tail$text';
    if (combined.length <= _tailCapacity) {
      _tail = combined;
      return;
    }
    int start = combined.length - _tailCapacity;
    if (_isLowSurrogate(combined.codeUnitAt(start))) start++;
    _tail = combined.substring(start);
  }

  // Only at settlement. Once a middle is missing, never count lines across
  // the join in the host preview: even a CR and LF could be unrelated.
  _StreamPreview preview({
    required int? headLines,
    required int? tailLines,
    required bool compact,
  }) {
    if (_observed == 0) return (status: 'empty', body: '');
    final prefix = truncated ? _head.toString() : value;
    final suffix = truncated ? _tail : prefix;
    if (headLines == null && tailLines == null) {
      if (!compact) {
        if (!truncated) return (status: 'full', body: prefix);
        return _shortened(prefix, suffix, clipped: true);
      }
      const half = 1024;
      if (_observed <= 2 * half) return (status: 'full', body: prefix);
      var start = suffix.length - half;
      if (_isLowSurrogate(suffix.codeUnitAt(start))) start++;
      return _shortened(
        _prefixWithin(prefix, half),
        suffix.substring(start),
        clipped: true,
      );
    }

    final first = headLines ?? 0;
    final last = tailLines ?? 0;
    if (first + last == 0) return (status: 'omitted', body: '');
    final head = _lineOffsets(prefix);
    final tail = truncated ? _lineOffsets(suffix) : head;
    final end = head[first.clamp(0, head.length - 1)];
    final start = tail[(tail.length - 1 - last).clamp(0, tail.length - 1)];
    if (!truncated && end >= start) return (status: 'full', body: prefix);
    return _shortened(
      prefix.substring(0, end),
      suffix.substring(start),
      clipped: truncated && (end == prefix.length || start == 0),
    );
  }

  _StreamPreview _shortened(String head, String tail, {required bool clipped}) {
    final omitted = _observed - head.length - tail.length;
    final gap =
        '$omitted UTF-16 code ${omitted == 1 ? 'unit' : 'units'} omitted';
    final status = clipped ? 'shortened (lines may be clipped)' : 'shortened';
    if (head.isEmpty || tail.isEmpty) {
      return (status: '$status: $gap', body: '$head$tail');
    }
    return (status: status, body: '$head\n[... $gap ...]\n$tail');
  }
}

typedef _StreamPreview = ({String status, String body});

// Offsets include both endpoints, with no extra line after a final delimiter.
List<int> _lineOffsets(String text) => [
  0,
  for (final match in RegExp(r'\r\n?|\n').allMatches(text)) match.end,
  if (!text.endsWith('\n') && !text.endsWith('\r')) text.length,
];

String _prefixWithin(String text, int limit) {
  final end = _isHighSurrogate(text.codeUnitAt(limit - 1)) ? limit - 1 : limit;
  return text.substring(0, end);
}

String _providerExcerpt(String message) => message.length <= 512
    ? message
    : '${_prefixWithin(message, 512)} [clipped]';

String _canonicalWorkingDirectory(String workingDirectory) {
  if (workingDirectory.startsWith('/')) {
    throw const ToolArgumentValidationException(
      'workingDirectory must be Environment-relative.',
    );
  }
  final List<String> segments = <String>[];
  for (final String segment in workingDirectory.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      throw const ToolArgumentValidationException(
        'workingDirectory must not contain parent traversal.',
      );
    }
    segments.add(segment);
  }
  return segments.join('/');
}

String _modelResult(
  CanonicalToolArguments arguments, {
  required String? termination,
  required int? exitCode,
  required _BoundedCommandOutput stdout,
  required _BoundedCommandOutput stderr,
  required Map<String, Object?>? captureReference,
  String? failure,
}) {
  _StreamPreview select(_BoundedCommandOutput output) => output.preview(
    headLines: arguments.snapshot['previewHeadLines'] as int?,
    tailLines: arguments.snapshot['previewTailLines'] as int?,
    compact: failure == null && exitCode == 0,
  );
  final out = select(stdout);
  final err = select(stderr);
  return [
    if (termination != null) ...[
      'Termination: $termination',
      'Exit code: ${exitCode ?? '<not applicable>'}',
    ],
    if (failure == null)
      'Capture: complete'
    else if (captureReference == null)
      'Capture: not admitted. The process was not launched.'
    else ...[
      'Capture: incomplete or unconfirmed; search inspects only committed output.',
      'External effects may have occurred. Observed output may be uncommitted.',
    ],
    if (captureReference != null)
      'Retained command output: ${jsonEncode(captureReference)}',
    if (termination == 'timedOut') 'The program did not complete normally.',
    ?failure,
    '${failure == null ? 'Preview' : 'Preview of observed output'}: '
        'stdout ${out.status}, stderr ${err.status}',
    if (out.body.isNotEmpty) 'STDOUT:\n${out.body}',
    if (err.body.isNotEmpty) 'STDERR:\n${err.body}',
  ].join('\n');
}

Map<String, Object?> _captureReference(ToolExecutionContext context) => {
  'runId': context.runId.value,
  'toolInvocationId': context.toolInvocationId,
};

bool _isHighSurrogate(int codeUnit) => codeUnit >= 0xd800 && codeUnit <= 0xdbff;
bool _isLowSurrogate(int codeUnit) => codeUnit >= 0xdc00 && codeUnit <= 0xdfff;

// Approval summaries are bounded single-line ASCII, including provider labels.
// Canonical arguments and capture metadata retain the exact original text.
String _summaryQuote(String value, {int maximumCodeUnits = 80}) {
  var end = value.length < maximumCodeUnits ? value.length : maximumCodeUnits;
  if (end < value.length &&
      end > 0 &&
      _isHighSurrogate(value.codeUnitAt(end - 1))) {
    end--;
  }
  final quoted = jsonEncode(value.substring(0, end)).replaceAllMapped(
    RegExp(r'[^\x20-\x7e]'),
    (match) =>
        '\\u${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
  );
  return end < value.length ? '$quoted (truncated)' : quoted;
}

final class _SessionAuthorityViolation implements Exception {
  const _SessionAuthorityViolation(this.message);

  final String message;
}

final class _ProcessStreamContractViolation implements Exception {
  const _ProcessStreamContractViolation(this.message);

  final String message;

  @override
  String toString() => 'ProcessStreamContractViolation: $message';
}
