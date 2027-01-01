import 'dart:convert';

import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:command_tools_contract/command_tools_contract.dart';

import 'command_output_search.dart';

final ToolId searchCommandOutputToolId = ToolId(
  'dev.adele.plugin.command-tools.search-command-output',
);

final ExtensionId commandOutputSearchExtensionId = ExtensionId(
  'dev.adele.plugin.command-tools.output-search',
);

/// A model-context bound, not the backend transport's whole-frame limit.
const int maximumCommandOutputSearchModelBytes = 256 * 1024;
const int maximumCommandOutputSearchModelCursorCodeUnits = 16 * 1024;

/// Shared read-only semantics. Retain [search] for the contribution generation so
/// authenticated cursors remain usable across distinct tool invocations.
ToolRegistration searchCommandOutputToolRegistration(
  CommandOutputSearch search,
) => _SearchCommandOutputExecutable(search).registration;

final class _SearchCommandOutputExecutable implements ToolExecutable {
  const _SearchCommandOutputExecutable(this.search);

  final CommandOutputSearch search;

  ToolRegistration get registration => ToolRegistration(
    definition: ToolDefinition(
      id: searchCommandOutputToolId,
      description: 'Search retained command output in the current Session.',
    ),
    modelDefinition: ModelToolDefinition(
      alias: 'search_command_output',
      description:
          'Search retained stdout then stderr without rerunning a command. Use '
          'the exact runId and toolInvocationId from run_command in this Session '
          '(including earlier Runs). Pattern: case-sensitive Dart RegExp, '
          '1..256 UTF-16 units, no literal line breaks. Match per line, '
          'excluding LF, CR or CRLF. '
          'before/after default to 3/5 (0..10); maxMatches to 10 (1..10). '
          'For samples lower maxMatches and context (0/0 for hits only). '
          'Read lines.stdout and lines.stderr by lineFields (1-based per stream). '
          'Count only hit rows; context may repeat or become a later hit. '
          'Optional details: matchStart/matchEnd on hits, excerptOffset, '
          'length and truncation flags if clipped, terminated:false for '
          'unterminated final text. Offsets and lengths are UTF-16 units '
          'in the original line. Clipping is not a search gap. '
          'Check captureState, termination and exitCode: exhaustive covers only '
          'retained output (committed prefix for failed/interrupted captures), '
          'not command success. Even at reachedEnd, unsearchedLongLines or '
          'regexTimeouts leave gaps. Check stop and pass cursor unchanged with '
          'the same IDs, pattern and options even after zero hits. Cursors expire '
          'on backend replacement.',
      argumentsSchema: const {
        'type': 'object',
        'required': ['runId', 'toolInvocationId', 'pattern'],
        'properties': {
          'runId': {
            'type': 'string',
            'minLength': 1,
            'maxLength': CommandOutputSearch.maximumIdentityCodeUnits,
          },
          'toolInvocationId': {
            'type': 'string',
            'minLength': 1,
            'maxLength': CommandOutputSearch.maximumIdentityCodeUnits,
          },
          'pattern': {
            'type': 'string',
            'minLength': 1,
            'maxLength': CommandOutputSearch.maximumPatternCodeUnits,
          },
          'before': {
            'type': 'integer',
            'minimum': 0,
            'maximum': CommandOutputSearch.maximumContextLines,
            'default': CommandOutputSearch.defaultBefore,
          },
          'after': {
            'type': 'integer',
            'minimum': 0,
            'maximum': CommandOutputSearch.maximumContextLines,
            'default': CommandOutputSearch.defaultAfter,
          },
          'maxMatches': {
            'type': 'integer',
            'minimum': 1,
            'maximum': CommandOutputSearch.maximumMatches,
            'default': CommandOutputSearch.maximumMatches,
          },
          'cursor': {
            'type': 'string',
            'maxLength': CommandOutputSearch.maximumCursorCodeUnits,
          },
        },
        'additionalProperties': false,
      },
    ),
    executable: this,
  );

  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> proposed) {
    const fields = {
      'runId',
      'toolInvocationId',
      'pattern',
      'before',
      'after',
      'maxMatches',
      'cursor',
    };
    if (proposed.keys.any((key) => !fields.contains(key)) ||
        [
          'runId',
          'toolInvocationId',
          'pattern',
        ].any((key) => proposed[key] is! String) ||
        [
          'before',
          'after',
          'maxMatches',
        ].any((key) => proposed.containsKey(key) && proposed[key] is! int) ||
        (proposed.containsKey('cursor') && proposed['cursor'] is! String)) {
      throw const ToolArgumentValidationException(
        'search_command_output requires string runId, toolInvocationId, and '
        'pattern; only integer before/after/maxMatches and string cursor '
        'are optional.',
      );
    }
    // Validation has no execution context. This placeholder cannot reach reads;
    // execution always supplies the host's authoritative Session identity.
    final request = _request(proposed, 'validation');
    try {
      CommandOutputSearch.validateRequest(request);
      if ((request.cursor?.length ?? 0) >
          CommandOutputSearch.maximumCursorCodeUnits) {
        throw const ToolArgumentValidationException(
          'Search cursor is too large.',
        );
      }
    } on CommandOutputFailure catch (error) {
      throw ToolArgumentValidationException(error.message);
    }
    return CanonicalToolArguments({
      'runId': request.runId,
      'toolInvocationId': request.toolInvocationId,
      'pattern': request.pattern,
      'before': request.before,
      'after': request.after,
      'maxMatches': request.maxMatches,
      if (request.cursor != null) 'cursor': request.cursor,
    });
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    final request = _request(arguments.snapshot, context.sessionId.value);
    return EffectDescription(
      effects: const [ToolEffect.resourceInspection],
      targets: [
        EffectTarget(
          uri: Uri(
            scheme: 'adele-command-output',
            pathSegments: [
              context.sessionId.value,
              request.runId,
              request.toolInvocationId,
            ],
          ),
          scope: null,
        ),
      ],
      summary:
          'Read retained command output for Run ${jsonEncode(request.runId)}, '
          'invocation ${jsonEncode(request.toolInvocationId)} in the current '
          'Session. No command execution or output mutation.',
    );
  }

  @override
  void validateBinding() {}

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    try {
      final request = _request(arguments.snapshot, context.sessionId.value);
      final result = await search.search(request);
      yield ToolExecutionTerminal(_outcome(request, result));
    } on Object catch (error) {
      final code = error is CommandOutputFailure
          ? error.code
          : 'search_unavailable';
      final invalidRequest =
          code == 'invalid_search' || code == 'invalid_search_cursor';
      final inspected =
          code == 'association_mismatch' || code == 'stale_search_cursor';
      final cursorFailure =
          code == 'invalid_search_cursor' || code == 'stale_search_cursor';
      yield ToolExecutionTerminal(
        ToolOutcome(
          disposition: ToolOutcomeDisposition.failure,
          failureKind: invalidRequest || inspected
              ? ToolFailureKind.domain
              : ToolFailureKind.infrastructure,
          effectCertainty: invalidRequest
              ? EffectCertainty.knownNotOccurred
              : inspected
              ? EffectCertainty.knownOccurred
              : EffectCertainty.uncertain,
          modelContent: _encode({
            'runId': arguments.snapshot['runId'],
            'toolInvocationId': arguments.snapshot['toolInvocationId'],
            'pattern': arguments.snapshot['pattern'],
            'error': code,
            'message':
                'Retained command output search failed. This is not a '
                'no-match result; no command was launched or output modified.',
            if (cursorFailure)
              'recovery':
                  'The cursor is invalid, stale, or from '
                  'another backend generation. Start a fresh search without cursor '
                  'using the exact capture IDs and desired query; do not rerun '
                  'the command.',
          }),
          hostData: {'code': code},
          cause: error,
        ),
      );
    }
  }

  CommandOutputSearchRequest _request(
    Map<String, Object?> args,
    String session,
  ) => CommandOutputSearchRequest(
    sessionId: session,
    runId: args['runId']! as String,
    toolInvocationId: args['toolInvocationId']! as String,
    pattern: args['pattern']! as String,
    before: args['before'] as int? ?? CommandOutputSearch.defaultBefore,
    after: args['after'] as int? ?? CommandOutputSearch.defaultAfter,
    maxMatches:
        args['maxMatches'] as int? ?? CommandOutputSearch.maximumMatches,
    cursor: args['cursor'] as String?,
  );
}

ToolOutcome _outcome(
  CommandOutputSearchRequest request,
  CommandOutputSearchResult result,
) {
  final unavailable = switch (result.stop) {
    CommandOutputSearchStop.absent => 'capture_absent',
    CommandOutputSearchStop.capturing => 'capture_live',
    _ => null,
  };
  // A cursor is atomic. Never clip it or drop lines it has advanced past.
  final cursorTooLarge =
      (result.cursor?.length ?? 0) >
      maximumCommandOutputSearchModelCursorCodeUnits;
  final metadata = <String, Object?>{
    'runId': request.runId,
    'toolInvocationId': request.toolInvocationId,
    'pattern': request.pattern,
    'before': request.before,
    'after': request.after,
    'maxMatches': request.maxMatches,
    'code': ?unavailable,
    'captureState': result.captureState,
    'termination': result.termination,
    'exitCode': result.exitCode,
    'committedOutputOnly': result.committedOutputOnly,
    'matchCount': result.matchCount,
    'stop': result.stop.name,
    'reachedEnd': result.reachedEnd,
    'exhaustive': result.exhaustive,
    'contextIncomplete': result.contextIncomplete,
    'unsearchedLongLines': result.unsearchedLongLines,
    'regexTimeouts': result.regexTimeouts,
    'continuation': cursorTooLarge
        ? 'unavailableModelResultLimit'
        : result.cursor == null
        ? 'none'
        : 'available',
    'cursorTooLarge': cursorTooLarge,
  };
  final lines = <String, List<List<Object?>>>{};
  for (final line in result.lines) {
    (lines[line.stream] ??= []).add(_line(line));
  }
  final content = _encode({
    ...metadata,
    if (unavailable != null)
      'notice':
          'No search was performed: the capture is '
          '${result.captureState}. This is not an exhaustive no-match result. '
          'Check the exact capture IDs or wait for capture completion; '
          'do not rerun the command merely to search output.'
    else if (cursorTooLarge)
      'notice':
          'Cursor omitted because it exceeds the model-output cursor budget. '
          'Continuation is unavailable; this is not an exhaustive result. '
          'Start a fresh search with narrower context or a more selective '
          'pattern, not a command rerun.',
    if (lines.isNotEmpty)
      'lineFields': const ['lineNumber', 'kind', 'text', 'details?'],
    'lines': lines,
    'cursor': cursorTooLarge ? null : result.cursor,
  });
  if (utf8.encode(content).length > maximumCommandOutputSearchModelBytes) {
    throw StateError('Search metadata exceeds the model-result size budget.');
  }
  return ToolOutcome(
    disposition: unavailable == null
        ? ToolOutcomeDisposition.success
        : ToolOutcomeDisposition.failure,
    failureKind: unavailable == null ? null : ToolFailureKind.domain,
    effectCertainty: EffectCertainty.knownOccurred,
    modelContent: content,
    hostData: {
      ...metadata,
      'scannedCodeUnits': result.scannedCodeUnits,
      'storagePages': result.storagePages,
    },
  );
}

List<Object?> _line(CommandOutputSearchLine line) {
  final details = {
    if (line.isMatch) ...{
      'matchStart': line.matchStart,
      'matchEnd': line.matchEnd,
    },
    if (line.truncatedBefore || line.truncatedAfter) ...{
      'excerptOffset': line.excerptOffset,
      'length': line.length,
      'truncatedBefore': line.truncatedBefore,
      'truncatedAfter': line.truncatedAfter,
    },
    if (!line.terminated) 'terminated': false,
  };
  return [
    line.lineNumber,
    line.isMatch ? 'hit' : 'context',
    line.text,
    if (details.isNotEmpty) details,
  ];
}

// ASCII JSON preserves decoded text without rendering Unicode display controls.
String _encode(Map<String, Object?> value) =>
    jsonEncode(value).replaceAllMapped(
      RegExp('[\x7f-\uffff]'),
      (match) =>
          '\\u${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
    );
