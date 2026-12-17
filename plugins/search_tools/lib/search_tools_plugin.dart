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
    final description = await context
        .requireHostService<AuthorizedEnvironmentSearchDescriptionFacet>();
    final search = await context
        .requireHostService<AuthorizedEnvironmentSearchFacet>();
    if (description.sessionId != context.sessionId ||
        search.sessionId != context.sessionId ||
        description.environmentId != search.environmentId) {
      throw StateError('Search requires one captured Session Environment.');
    }

    void validateCapture() {
      description.validateBinding();
      search.validateBinding();
    }

    validateCapture();
    final EnvironmentSearchProfile profile;
    try {
      profile = await description.describeSearch();
    } on EnvironmentFailure catch (error) {
      if (error.code != environmentSearchUnavailableCode) rethrow;
      return const [];
    } finally {
      // Retirement also invalidates a report of absent support.
      validateCapture();
    }
    return [
      SearchExecutable(search, profile).registration,
      GlobExecutable(search, profile).registration,
    ];
  }
}

const _ignorePolicy =
    'Project .gitignore, .ignore and .rgignore rules apply by default; '
    'includeIgnored: true disables them. Hidden paths are eligible unless '
    'ignored. Git metadata stays excluded. No fixed dependency or build exclusions.';

const _readGuidance =
    'Pass returned file paths unchanged to read_file.path; UTF-8 and size limits still apply.';

// A leading ~/ in a provider path is a literal workspace directory, not home.
String _renderWorkspacePath(String providerPath) => EnvironmentFileAddress(
  origin: EnvironmentFileOrigin.workspace,
  path: providerPath,
).render();

final class SearchExecutable extends _SearchTool {
  SearchExecutable(
    AuthorizedEnvironmentSearchFacet super.search,
    super.profile,
  );
  SearchExecutable.unbound(EnvironmentSearchProfile profile)
    : super(null, profile);

  @override
  ToolRegistration get registration => ToolRegistration(
    definition: ToolDefinition(
      id: searchToolId,
      description: 'Search text in the current Session Environment.',
    ),
    modelDefinition: ModelToolDefinition(
      alias: 'search',
      description:
          'Search by regular expression using the Environment provider '
          '(stock: standard ripgrep regex syntax), case-sensitive and line-oriented by default. '
          'For targeted lookups, prefer distinctive names or phrases. '
          'Even in one file, adding a common term with | can crowd out relevant matches. '
          'Prefer a narrow literal workspace-relative file or directory path. '
          'If the location is unknown, omit path or use empty or dot for root. '
          'Returns paths, line numbers and bounded display snippets; read relevant '
          'source before editing. $_readGuidance Limit counts matching lines globally. '
          '$_limitGuidance $_ignorePolicy',
      argumentsSchema: _schema(_maximum, withScope: true),
    ),
    executable: this,
  );

  EnvironmentContentSearchRequest _request(Map<String, Object?> args) =>
      EnvironmentContentSearchRequest(
        expectedProfileId: _profile.profileId,
        pattern: args['pattern']! as String,
        relativePath: args['path'] as String? ?? '',
        includeIgnored: args['includeIgnored'] as bool? ?? false,
        limit: args['limit'] as int? ?? _maximum,
      );

  @override
  Map<String, Object?> _normalize(Map<String, Object?> args) {
    final request = _request(args);
    return {
      'pattern': request.pattern,
      'path': request.relativePath,
      'includeIgnored': request.includeIgnored,
      if (args.containsKey('limit')) 'limit': request.limit,
    };
  }

  @override
  Stream<ToolOutcome> _run(Map<String, Object?> args) {
    final request = _request(args);
    return _search
        .searchContent(request)
        .map(request.validateResult)
        .map(
          (result) => _success(
            args,
            limit: result.limit,
            coverage: result.coverage.name,
            truncated: result.truncated,
            matchLines: _matchLines(request.relativePath, result.matches),
            matches: [
              for (final match in result.matches)
                {
                  'path': _renderWorkspacePath(match.path),
                  'lineNumber': match.lineNumber,
                  'snippet': match.snippet,
                },
            ],
          ),
        );
  }

  Iterable<String> _matchLines(
    String scope,
    List<EnvironmentContentMatch> matches,
  ) sync* {
    final fileScope = scope.isNotEmpty && matches.every((m) => m.path == scope);
    String? previousPath;
    for (final match in matches) {
      if (!fileScope && match.path != previousPath) {
        yield 'File: ${_resultString(_renderWorkspacePath(match.path))}';
      }
      yield '${match.lineNumber}: ${_resultString(match.snippet)}';
      previousPath = match.path;
    }
  }
}

final class GlobExecutable extends _SearchTool {
  GlobExecutable(AuthorizedEnvironmentSearchFacet super.search, super.profile);
  GlobExecutable.unbound(EnvironmentSearchProfile profile)
    : super(null, profile);

  @override
  ToolRegistration get registration => ToolRegistration(
    definition: ToolDefinition(
      id: globToolId,
      description: 'Discover regular files in the current Session Environment.',
    ),
    modelDefinition: ModelToolDefinition(
      alias: 'glob',
      description:
          'Discover regular files by workspace-relative, case-sensitive POSIX '
          'pathname glob. * matches root files; ** recurses. **/ requires a '
          'directory level: **/*.dart omits root files; use {*.dart,**/*.dart} '
          'for both. Limit counts file paths globally; no contents, directories '
          'or symbolic links. $_readGuidance $_limitGuidance $_ignorePolicy',
      argumentsSchema: _schema(_maximum, withScope: false),
    ),
    executable: this,
  );

  EnvironmentFileDiscoveryRequest _request(Map<String, Object?> args) =>
      EnvironmentFileDiscoveryRequest(
        expectedProfileId: _profile.profileId,
        pattern: args['pattern']! as String,
        includeIgnored: args['includeIgnored'] as bool? ?? false,
        limit: args['limit'] as int? ?? _maximum,
      );

  @override
  Map<String, Object?> _normalize(Map<String, Object?> args) {
    final request = _request(args);
    return {
      'pattern': request.pattern,
      'includeIgnored': request.includeIgnored,
      if (args.containsKey('limit')) 'limit': request.limit,
    };
  }

  @override
  Stream<ToolOutcome> _run(Map<String, Object?> args) {
    final request = _request(args);
    return _search
        .discoverFiles(request)
        .map(request.validateResult)
        .map(
          (result) => _success(
            args,
            limit: result.limit,
            coverage: result.coverage.name,
            truncated: result.truncated,
            matchLines: [
              'Files:',
              for (final path in result.paths)
                _resultString(_renderWorkspacePath(path)),
            ],
            matches: [
              for (final path in result.paths)
                {'path': _renderWorkspacePath(path), 'kind': 'file'},
            ],
          ),
        );
  }
}

Map<String, Object?> _schema(int maximum, {required bool withScope}) => {
  'type': 'object',
  'required': ['pattern'],
  'properties': {
    'pattern': {'type': 'string', 'minLength': 1, 'maxLength': 512},
    if (withScope)
      'path': {
        'type': 'string',
        'maxLength': environmentDiscoveryPathByteLimit,
      },
    'includeIgnored': {'type': 'boolean', 'default': false},
    'limit': {
      'type': 'integer',
      'minimum': 1,
      'maximum': maximum,
      'default': maximum,
    },
  },
  'additionalProperties': false,
};

sealed class _SearchTool implements ToolExecutable {
  _SearchTool(this._bound, this._profile);

  final AuthorizedEnvironmentSearchFacet? _bound;
  final EnvironmentSearchProfile _profile;
  int get _maximum => this is SearchExecutable
      ? environmentContentSearchLimit
      : environmentFileDiscoveryLimit;
  String get _limitGuidance =>
      'Use limit: 1 to check for a hit, a few for examples, or omit it for '
      'broader coverage up to $_maximum.';

  AuthorizedEnvironmentSearchFacet get _search =>
      _bound ?? (throw StateError('Search requires a captured Environment.'));

  ToolRegistration get registration;
  Map<String, Object?> _normalize(Map<String, Object?> args);
  Stream<ToolOutcome> _run(Map<String, Object?> args);

  @override
  CanonicalToolArguments validateAndNormalize(Map<String, Object?> args) {
    if (args['pattern'] is! String ||
        args.entries.any(
          (entry) => switch (entry.key) {
            'pattern' => false,
            'path' => this is! SearchExecutable || entry.value is! String,
            'includeIgnored' => entry.value is! bool,
            'limit' => entry.value is! int,
            _ => true,
          },
        )) {
      throw ToolArgumentValidationException(
        this is SearchExecutable
            ? 'search requires string pattern and accepts optional string path, boolean includeIgnored and integer limit.'
            : 'glob requires string pattern and accepts optional boolean includeIgnored and integer limit.',
      );
    }
    try {
      return CanonicalToolArguments(_normalize(args));
    } on FormatException catch (error) {
      throw ToolArgumentValidationException(error.message);
    }
  }

  @override
  void validateBinding() {
    try {
      _search.validateBinding();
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
    if (context.sessionId != _search.sessionId) {
      throw StateError('Search authority belongs to another Session.');
    }
  }

  @override
  Future<EffectDescription> describe(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async {
    _requireSession(context);
    final args = arguments.snapshot;
    final path = _scope(args);
    final summary = switch (path) {
      null => 'Discover Environment files matching ${_json(args['pattern'])}',
      '' => 'Search the Environment root',
      _ => 'Search the Environment scope ${_json(path)}',
    };
    return EffectDescription(
      effects: const [ToolEffect.fileRead],
      targets: [
        EffectTarget(
          uri: Uri(
            scheme: 'adele-environment',
            pathSegments: [
              '',
              _search.environmentId.value,
              ...?path?.split('/'),
            ],
          ),
          scope: FileSystemScope.workspace,
        ),
      ],
      summary: args['includeIgnored'] == true
          ? '$summary with project ignores disabled.'
          : '$summary.',
    );
  }

  @override
  Stream<ToolExecutionEvent> execute(
    CanonicalToolArguments arguments,
    ToolExecutionContext context,
  ) async* {
    // Metadata-only executables have no binding, even for outcome diagnostics.
    final search = _search;
    final args = arguments.snapshot;
    try {
      _requireSession(context);
      search.validateBinding();
    } on Object catch (error) {
      yield _failure(args, error, certainty: EffectCertainty.knownNotOccurred);
      return;
    }

    // The facet settles provider EOF. Wait for the adapter stream (including
    // reverse transport) to close too, without detaching cancellation via .single.
    ToolOutcome? result;
    try {
      final source = _run(args);
      search.validateBinding();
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
              search.validateBinding();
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

  String? _scope(Map<String, Object?> args) =>
      this is SearchExecutable ? args['path']! as String : null;

  Map<String, Object?> _metadata(Map<String, Object?> args) => {
    'pattern': args['pattern'],
    'path': ?_scope(args),
    'includeIgnored': args['includeIgnored'],
    'limit': ?args['limit'],
    'environmentId': _search.environmentId.value,
    'engine': _profile.engine,
    'version': _profile.version,
  };

  ToolOutcome _success(
    Map<String, Object?> args, {
    required int limit,
    required String coverage,
    required bool truncated,
    required Iterable<String> matchLines,
    required List<Map<String, Object?>> matches,
  }) {
    final path = _scope(args);
    return ToolOutcome(
      disposition: ToolOutcomeDisposition.success,
      effectCertainty: EffectCertainty.knownOccurred,
      modelContent: [
        if (path == null) ...[
          'Glob results:',
          'Pattern: ${_resultString(args['pattern'])}',
        ] else ...[
          'Search results:',
          'Scope: ${path.isEmpty ? 'root' : _resultString(_renderWorkspacePath(path))}',
        ],
        'Project ignores: ${args['includeIgnored'] == true ? 'disabled' : 'applied'}.',
        if (matches.isEmpty) 'No matches.' else ...matchLines,
        if (truncated)
          'Results truncated: match limit ($limit). '
              '${limit < _maximum ? 'Raise the limit or narrow' : 'Narrow'} the ${path == null ? 'pattern' : 'scope or pattern'}.'
        else
          'Complete.',
      ].join('\n'),
      hostData: {
        ..._metadata(args),
        'matches': matches,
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
