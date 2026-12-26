/// Stock content search and file discovery for Session-authorized Environments.
library;

import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';

final PluginId searchToolsPluginId = PluginId('dev.adele.plugin.search-tools');
final ExtensionId searchToolsExtensionId = ExtensionId(
  'dev.adele.plugin.search-tools.model-tools',
);
final ToolId searchToolId = ToolId('dev.adele.plugin.search-tools.search');
final ToolId globToolId = ToolId('dev.adele.plugin.search-tools.glob');

final class SearchToolsPlugin {
  const SearchToolsPlugin();

  ExtensionRegistration activate(ExtensionRegistry extensions) =>
      extensions.register(
        point: modelToolContributions,
        id: searchToolsExtensionId,
        value: _SearchModelTools(),
      );
}

final class _SearchModelTools implements ModelToolContribution {
  @override
  Future<Iterable<ToolRegistration>> materialize(
    ModelToolHostContext context,
  ) async {
    final authority = await context
        .requireHostService<AuthorizedEnvironmentAuthority>();
    if (authority.sessionId != context.sessionId) {
      throw StateError('Search requires one captured Session Environment.');
    }

    authority.validateBinding();
    final EnvironmentSearchProfile profile;
    try {
      profile = await context.requireHostService<EnvironmentSearchProfile>();
    } on EnvironmentFailure catch (error) {
      if (error.code != environmentSearchUnavailableCode) rethrow;
      return const [];
    } finally {
      // Retirement also invalidates a report of absent support.
      authority.validateBinding();
    }
    return [
      SearchExecutable(authority, profile).registration,
      GlobExecutable(authority, profile).registration,
    ];
  }
}

const _scopeGuidance =
    'Omit path or use empty or dot for workspace root. ~/ and / start at '
    'Environment home and filesystem root; ./~/ is a literal workspace directory.';

const _ignorePolicy =
    'Git applies .gitignore, .ignore and .rgignore from workspace root or the '
    'requested external directory (direct parent for a file); includeIgnored: true '
    'disables them. Hidden paths are eligible; Git metadata stays excluded.';

const _readGuidance =
    'Pass decoded file paths unchanged to read_file.path; provider UTF-8 and size limits apply.';

final class SearchExecutable extends _SearchTool {
  SearchExecutable(
    AuthorizedEnvironmentAuthority super.authority,
    super.profile,
  );
  SearchExecutable.unbound(EnvironmentSearchProfile profile)
    : super(null, profile);

  @override
  ToolSearchOperation get searchOperation => ToolSearchOperation.content;

  @override
  ToolRegistration get registration => ToolRegistration(
    definition: ToolDefinition(
      id: searchToolId,
      description: 'Search text in the current Session Environment.',
    ),
    modelDefinition: ModelToolDefinition(
      alias: 'search',
      description:
          'Search a narrow literal file or directory path by single-line regex '
          '(stock: standard ripgrep regex), case-sensitive and line-oriented by default. '
          'For precision, prefer distinctive names or phrases; adding a common term with | '
          'can crowd out relevant matches. $_scopeGuidance '
          'Returns paths, line numbers and bounded snippets; read relevant '
          'source before editing. $_readGuidance Limit counts matching lines globally. '
          'For examples, pair a small limit with context (0..$environmentSearchContextLimit '
          'lines before and after each match, default 0). N: marks a match; '
          'N- marks a context line; -- separates gaps in a file. '
          '$_limitGuidance $_ignorePolicy',
      argumentsSchema: _schema(_maximum, content: true),
    ),
    executable: this,
  );
}

final class GlobExecutable extends _SearchTool {
  GlobExecutable(AuthorizedEnvironmentAuthority super.authority, super.profile);
  GlobExecutable.unbound(EnvironmentSearchProfile profile)
    : super(null, profile);

  @override
  ToolSearchOperation get searchOperation => ToolSearchOperation.discovery;

  @override
  ToolRegistration get registration => ToolRegistration(
    definition: ToolDefinition(
      id: globToolId,
      description: 'Discover regular files in the current Session Environment.',
    ),
    modelDefinition: ModelToolDefinition(
      alias: 'glob',
      description:
          'Discover regular files under a narrow literal directory path. '
          'Use a separate case-sensitive POSIX glob pattern relative to that directory; '
          'only path selects the origin. $_scopeGuidance '
          '* matches direct files; ** recurses. **/ requires a '
          'directory level: **/*.dart omits root files; use {*.dart,**/*.dart} '
          'for both. Limit counts file paths globally; no contents, directories '
          'or symbolic links. $_readGuidance $_limitGuidance $_ignorePolicy',
      argumentsSchema: _schema(_maximum),
    ),
    executable: this,
  );
}

Map<String, Object?> _schema(int maximum, {bool content = false}) => {
  'type': 'object',
  'required': ['pattern'],
  'properties': {
    'pattern': {'type': 'string', 'minLength': 1, 'maxLength': 512},
    // The byte bound applies to canonical components, excluding ~/ or ./.
    'path': {
      'type': 'string',
      'maxLength': environmentDiscoveryPathByteLimit + 2,
    },
    'includeIgnored': {'type': 'boolean', 'default': false},
    'limit': {
      'type': 'integer',
      'minimum': 1,
      'maximum': maximum,
      'default': maximum,
    },
    if (content)
      'context': {
        'type': 'integer',
        'minimum': 0,
        'maximum': environmentSearchContextLimit,
        'default': 0,
      },
  },
  'additionalProperties': false,
};

sealed class _SearchTool implements SingleSearchTool {
  _SearchTool(this._bound, this._profile);

  final AuthorizedEnvironmentAuthority? _bound;
  final EnvironmentSearchProfile _profile;
  int get _maximum => searchOperation == ToolSearchOperation.content
      ? environmentContentSearchLimit
      : environmentFileDiscoveryLimit;
  String get _limitGuidance =>
      'Use limit: 1 to check for a hit, a few for examples, or omit it for '
      'broader coverage up to $_maximum.';

  AuthorizedEnvironmentAuthority get _authority =>
      _bound ?? (throw StateError('Search requires a captured Environment.'));

  ToolRegistration get registration;

  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> args) {
    try {
      return ToolSearchQuery.normalize(
        searchOperation,
        _profile,
        args,
      ).arguments;
    } on FormatException catch (error) {
      throw ToolArgumentValidationException(error.message);
    }
  }

  @override
  void validateBinding() {
    try {
      _authority.validateBinding();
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

  void _requireSession(ToolExecutionContext context) {
    if (context.sessionId != _authority.sessionId) {
      throw StateError('Search authority belongs to another Session.');
    }
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    _requireSession(context);
    final query = ToolSearchQuery.canonical(
      searchOperation,
      _profile,
      arguments,
    );
    final scope = query.scope;
    final location = switch (scope.origin) {
      EnvironmentFileOrigin.workspace =>
        scope.path.isEmpty ? 'workspace root' : 'workspace',
      EnvironmentFileOrigin.home => 'Environment home',
      EnvironmentFileOrigin.filesystemRoot => 'Environment filesystem root',
    };
    final path = scope.render();
    final target = path.isEmpty ? location : '$location ${_resultString(path)}';
    final args = query.arguments.snapshot;
    final pattern = _resultString(args['pattern']);
    final radius = args['context'] as int? ?? 0;
    final surrounding = radius > 0 ? ' (context: $radius per side)' : '';
    final summary = switch (searchOperation) {
      ToolSearchOperation.discovery =>
        'Discover files in $target matching glob $pattern',
      ToolSearchOperation.content =>
        'Search content in $target for regex $pattern$surrounding',
    };
    return EffectDescription(
      effects: const [ToolEffect.fileRead],
      targets: [query.target(_authority.environmentId)],
      summary: args['includeIgnored'] == true
          ? '$summary with ignores disabled.'
          : '$summary.',
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context, {
    AuthorizedFileDiscovery? discoverFiles,
    AuthorizedContentSearch? searchContent,
  }) async* {
    // Metadata-only executables have no binding, even for outcome diagnostics.
    final authority = _authority;
    final args = arguments.snapshot;
    final ToolSearchQuery query;
    try {
      _requireSession(context);
      authority.validateBinding();
      query = ToolSearchQuery.canonical(searchOperation, _profile, arguments);
      if ((query is ToolFileDiscovery) != (discoverFiles != null) ||
          (query is ToolContentSearch) != (searchContent != null)) {
        throw StateError('Expected only the authorized search operation.');
      }
    } on Object catch (error) {
      yield _failure(args, error, certainty: EffectCertainty.knownNotOccurred);
      return;
    }

    // The host settles provider EOF. Wait for the callback stream (including
    // reverse transport) to close too, without detaching cancellation via .single.
    ToolOutcome? result;
    try {
      final source = switch (query) {
        final ToolFileDiscovery discovery => discoverFiles!().map(
          (files) => _files(discovery, files),
        ),
        final ToolContentSearch search => searchContent!().map(
          (content) => _content(search, content),
        ),
      };
      authority.validateBinding();
      yield* source.transform(
        StreamTransformer<ToolOutcome, ToolExecutionEvent>.fromHandlers(
          handleData: (value, sink) {
            if (result != null) {
              sink.add(_failure(args, StateError('Duplicate search result.')));
              sink.close();
            } else {
              result = value;
            }
          },
          handleError: (error, stack, sink) {
            sink.add(_failure(args, error));
            sink.close();
          },
          handleDone: (sink) {
            try {
              authority.validateBinding();
              sink.add(
                ToolExecutionTerminal(
                  result ?? (throw StateError('Missing search result.')),
                ),
              );
            } on Object catch (error) {
              sink.add(_failure(args, error));
            }
            sink.close();
          },
        ),
      );
    } on Object catch (error) {
      yield _failure(args, error);
    }
  }

  ToolOutcome _files(
    ToolFileDiscovery query,
    EnvironmentFileDiscoveryResult result,
  ) {
    final paths = <String>[];
    for (final path in result.paths) {
      if (path == query.scope.path) {
        throw const FormatException('Discovery returned its directory.');
      }
      paths.add(query.scope.fileAddress(path).render());
    }
    return _success(
      query,
      limit: result.limit,
      coverage: result.coverage.name,
      truncated: result.truncated,
      matchLines: ['Files:', ...paths.map(_resultString)],
      matches: [
        for (final path in paths) {'path': path, 'kind': 'file'},
      ],
    );
  }

  ToolOutcome _content(
    ToolContentSearch query,
    EnvironmentContentSearchResult result,
  ) {
    if (result.context != (query.arguments.snapshot['context'] ?? 0)) {
      throw const FormatException('Search result context mismatch.');
    }
    final lines = <String>[];
    final matches = <Map<String, Object?>>[];
    final scope = query.scope;
    final exact =
        result.matches.isNotEmpty && result.matches.first.path == scope.path;
    int? previousLine;
    void writeLine(int number, String marker, String snippet) {
      final previous = previousLine;
      if (result.context > 0 && previous != null && number > previous + 1) {
        lines.add('--');
      }
      lines.add('$number$marker ${_resultString(snippet)}');
      previousLine = number;
    }

    // Merge in provider order, not rendered path or matchIndex order: a row
    // in overlapping windows can refer to either nearby match.
    var next = 0;
    void writeContext(String path, {int? before}) {
      while (next < result.contextLines.length) {
        final row = result.contextLines[next];
        if (result.matches[row.matchIndex].path != path ||
            (before != null && row.lineNumber >= before)) {
          break;
        }
        writeLine(row.lineNumber, '-', row.snippet);
        next++;
      }
    }

    String? previousPath;
    for (final match in result.matches) {
      if (exact != (match.path == scope.path)) {
        throw const FormatException('Mixed file and directory results.');
      }
      final path = scope.fileAddress(match.path).render();
      if (previousPath != match.path) {
        if (previousPath != null) writeContext(previousPath);
        if (!exact) lines.add('File: ${_resultString(path)}');
        previousPath = match.path;
        previousLine = null;
      }
      writeContext(match.path, before: match.lineNumber);
      writeLine(match.lineNumber, ':', match.snippet);
      matches.add({
        'path': path,
        'lineNumber': match.lineNumber,
        'snippet': match.snippet,
      });
    }
    if (previousPath != null) writeContext(previousPath);
    return _success(
      query,
      limit: result.limit,
      coverage: result.coverage.name,
      truncated: result.truncated,
      matchLines: lines,
      matches: matches,
      contextLines: result.context > 0 ? result.contextLines : null,
      contextIncomplete: result.contextIncomplete,
    );
  }

  Map<String, Object?> _metadata(Map<String, Object?> args) => {
    'pattern': args['pattern'],
    'path': args['path'],
    'includeIgnored': args['includeIgnored'],
    'limit': ?args['limit'],
    if (searchOperation == ToolSearchOperation.content)
      'context': ?args['context'],
    'environmentId': _authority.environmentId.value,
    'engine': _profile.engine,
    'version': _profile.version,
  };

  ToolOutcome _success(
    ToolSearchQuery query, {
    required int limit,
    required String coverage,
    required bool truncated,
    required Iterable<String> matchLines,
    required List<Map<String, Object?>> matches,
    List<EnvironmentContentContextLine>? contextLines,
    bool contextIncomplete = false,
  }) {
    final args = query.arguments.snapshot;
    if (limit != (args['limit'] ?? _maximum)) {
      throw const FormatException('Search result limit mismatch.');
    }
    final path = query.scope.render();
    final glob = searchOperation == ToolSearchOperation.discovery;
    final ignoreLabel = query.scope.origin == EnvironmentFileOrigin.workspace
        ? 'Project ignores'
        : 'Local ignores';
    return ToolOutcome(
      disposition: ToolOutcomeDisposition.success,
      effectCertainty: EffectCertainty.knownOccurred,
      modelContent: [
        glob ? 'Glob results:' : 'Search results:',
        'Scope: ${path.isEmpty ? 'root' : _resultString(path)}',
        if (glob) 'Pattern: ${_resultString(args['pattern'])}',
        '$ignoreLabel: ${args['includeIgnored'] == true ? 'disabled' : 'applied'}.',
        if (matches.isEmpty) 'No matches.' else ...matchLines,
        if (truncated)
          'Results truncated: match limit ($limit). '
              '${limit < _maximum ? 'Raise the limit or narrow' : 'Narrow'} the ${glob ? 'pattern' : 'scope or pattern'}.'
        else if (contextIncomplete)
          'All matches returned.'
        else
          'Complete.',
        if (contextIncomplete)
          'Context incomplete. Some surrounding lines were omitted.',
      ].join('\n'),
      hostData: {
        ..._metadata(args),
        'matches': matches,
        if (contextLines != null) ...{
          'contextLines': [
            for (final row in contextLines)
              {
                'matchIndex': row.matchIndex,
                'lineNumber': row.lineNumber,
                'snippet': row.snippet,
              },
          ],
          'contextIncomplete': contextIncomplete,
        },
        'coverage': coverage,
        'truncated': truncated,
        'retainedCount': matches.length,
      },
    );
  }

  ToolExecutionTerminal _failure(
    Map<String, Object?> args,
    Object error, {
    EffectCertainty certainty = EffectCertainty.uncertain,
  }) {
    final (kind, message) = switch (error) {
      EnvironmentFailure() => (
        ToolFailureKind.domain,
        'Environment search failed (${error.code}): ${error.message}',
      ),
      AuthorizedEnvironmentBindingStale() => (
        ToolFailureKind.staleBinding,
        'The authorized Environment binding is stale.',
      ),
      AuthorizedEnvironmentBindingUnavailable() => (
        ToolFailureKind.infrastructure,
        'The authorized Environment provider is unavailable.',
      ),
      _ => (ToolFailureKind.infrastructure, 'Environment search failed.'),
    };
    return ToolExecutionTerminal(
      ToolOutcome(
        disposition: ToolOutcomeDisposition.failure,
        failureKind: kind,
        effectCertainty: certainty,
        modelContent: message,
        hostData: {
          ..._metadata(args),
          if (error is EnvironmentFailure) ...{
            'code': error.code,
            'details': error.details,
          },
        },
        hostDiagnostic: message,
        cause: error,
      ),
    );
  }
}

String _json(Object? value) => jsonEncode(
  value,
).replaceAll('\u2028', r'\u2028').replaceAll('\u2029', r'\u2029');

// JSON leaves DEL, C1 (including next line) and bidi controls literal. Keep
// them inside their records without changing the decoded strings.
final _resultControls = RegExp(
  r'[\u007f-\u009f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]',
);

String _resultString(Object? value) => _json(value).replaceAllMapped(
  _resultControls,
  (match) => '\\u${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
);
