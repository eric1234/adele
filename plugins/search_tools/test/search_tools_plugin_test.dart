import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_model_tool/adele_model_tool.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:search_tools_plugin/search_tools_plugin.dart';
import 'package:test/test.dart';

void main() {
  late _Context context;
  late ExtensionBinding<ModelToolContribution> binding;
  late ExtensionRegistration generation;

  setUp(() {
    context = _Context();
    final registry = ExtensionRegistry();
    generation = const SearchToolsPlugin().activate(registry);
    binding = registry.discover(modelToolContributions).single;
    addTearDown(generation.close);
  });

  Future<List<ToolRegistration>> materialize() async =>
      (await binding.value.materialize(context)).toList();

  Future<ToolOutcome> run(
    ToolExecutable tool, {
    String session = 'session',
    String pattern = 'needle',
    String? path,
    int? limit,
    int? radius,
  }) async {
    final args = await tool.validateAndNormalize({
      'pattern': pattern,
      'path': ?path,
      'limit': ?limit,
      'context': ?radius,
    });
    final terminal = await context.execute(tool, args, session: session).single;
    return (terminal as ToolExecutionTerminal).outcome;
  }

  test(
    'materialization needs only identity, liveness and one observation',
    () async {
      expect(context.requests, isEmpty);
      final tools = await materialize();
      expect(context.requests, [
        AuthorizedEnvironmentAuthority,
        EnvironmentSearchProfile,
      ]);
      expect(context.probes, 1);
      expect(context.calls, isEmpty);
      expect(
        tools.map(
          (tool) => (tool.executable as SingleSearchTool).searchOperation,
        ),
        [ToolSearchOperation.content, ToolSearchOperation.discovery],
      );
      expect(tools.map((tool) => tool.definition.id), [
        searchToolId,
        globToolId,
      ]);
      expect(tools.map((tool) => tool.modelDefinition.alias), [
        'search',
        'glob',
      ]);
      for (final tool in tools) {
        final model = tool.modelDefinition;
        expect(model.argumentsSchema, {
          'type': 'object',
          'required': ['pattern'],
          'properties': {
            'pattern': {'type': 'string', 'minLength': 1, 'maxLength': 512},
            'path': {'type': 'string', 'maxLength': 4098},
            'includeIgnored': {'type': 'boolean', 'default': false},
            'limit': {
              'type': 'integer',
              'minimum': 1,
              'maximum': 100,
              'default': 100,
            },
            if (model.alias == 'search')
              'context': {
                'type': 'integer',
                'minimum': 0,
                'maximum': 5,
                'default': 0,
              },
          },
          'additionalProperties': false,
        });
        for (final term in [
          '.gitignore',
          '.ignore',
          '.rgignore',
          'includeIgnored',
          'Git metadata',
          'Hidden paths',
          'limit: 1',
          '100',
          'case-sensitive',
          'read_file.path',
          'literal',
          'Environment home',
          'filesystem root',
          'external directory',
        ]) {
          expect(model.description, contains(term));
        }
      }
      expect(
        tools.first.modelDefinition.description,
        allOf([
          contains('ripgrep regex'),
          contains('read relevant source'),
          contains('line-oriented'),
          contains('prefer distinctive names or phrases'),
          contains('common term with |'),
          contains('crowd out relevant matches'),
          contains('small limit with context'),
          contains('0..5 lines before and after each match, default 0'),
          contains('N: marks a match'),
          contains('N- marks a context line'),
        ]),
      );
      expect(
        tools.last.modelDefinition.description,
        allOf(
          contains('regular files'),
          contains('**/*.dart matches direct and nested files'),
          contains('POSIX'),
        ),
      );
      await generation.close();
      expect(() => binding.value, throwsA(isA<StaleExtensionBinding>()));
    },
  );

  test('only declared absence omits both tools', () async {
    context.discoveryFailure = _domain(environmentSearchUnavailableCode);
    expect(await materialize(), isEmpty);
    for (final error in [
      _domain('search_probe_failed'),
      StateError('lost endpoint'),
      const FormatException('bad transport'),
    ]) {
      context.discoveryFailure = error;
      await expectLater(materialize(), throwsA(same(error)));
    }
    expect(context.calls, isEmpty);
  });

  test('rejects cross-Session or stale authority before discovery', () async {
    context.authority.sessionId = SessionId('other');
    await expectLater(materialize(), throwsStateError);
    context.authority.sessionId = context.sessionId;
    context.authority.bindingFailure = _stale;
    await expectLater(materialize(), throwsA(same(_stale)));
    expect(context.probes, 0);
  });

  test('retirement fences success, absence and discovery failure', () async {
    context.duringProbe = () => context.authority.bindingFailure = _stale;
    for (final error in [
      null,
      _domain(environmentSearchUnavailableCode),
      StateError('lost'),
    ]) {
      context.authority.bindingFailure = null;
      context.discoveryFailure = error;
      await expectLater(materialize(), throwsA(same(_stale)));
    }
    expect(context.probes, 3);
  });

  test(
    'earlier tools retain their exact authority and profile, without re-probing',
    () async {
      final first = await materialize();
      final original = context.authority;
      context.authority = _Authority();
      context.profile = EnvironmentSearchProfile(
        profileId: 'second',
        engine: 'other',
        version: '2',
      );
      final second = await materialize();
      for (final tools in [second, first]) {
        for (final tool in tools) {
          final outcome = await run(tool.executable);
          expect(
            outcome.hostData['engine'],
            tools == first ? 'example' : 'other',
          );
        }
      }
      original.bindingFailure = _stale;
      for (final tool in first) {
        expect(
          tool.executable.validateBinding,
          throwsA(isA<StaleToolBindingException>()),
        );
      }
      for (final tool in second) {
        tool.executable.validateBinding();
      }
      expect(context.probes, 2);
    },
  );

  test(
    '100 lines share one heading unless the canonical scope is the file',
    () async {
      const directory = 'plugins/chat_strategy/packages/frontend/test';
      const path = '$directory/chat_frontend_eval_test.dart';
      final matches = [
        for (var i = 1; i <= 100; i++)
          EnvironmentContentMatch(
            path: path,
            lineNumber: i * 3,
            snippet: '    expect(value, $i);',
          ),
      ];
      context.lines = () => Stream.value(
        EnvironmentContentSearchResult(
          matches: matches,
          coverage: EnvironmentContentSearchCoverage.matchLimit,
          limit: 100,
          context: 0,
          contextLines: [],
          contextIncomplete: false,
        ),
      );
      final tool = (await materialize()).first.executable;
      for (final scope in ['', directory, path]) {
        final outcome = await run(tool, path: './$scope//.');
        expect(outcome.hostData['path'], scope);
        expect(outcome.modelContent.split('\n'), [
          'Search results:',
          'Scope: ${scope.isEmpty ? 'root' : jsonEncode(scope)}',
          'Project ignores: applied.',
          if (scope != path) 'File: "$path"',
          for (var i = 1; i <= 100; i++) '${i * 3}: "    expect(value, $i);"',
          'Results truncated: match limit (100). Narrow the scope or pattern.',
        ]);
      }
    },
  );

  test(
    'file changes reset line numbers and snippets stay inside their records',
    () async {
      const first = 'lib/$_path';
      const second = 'lib/z.dart';
      const controls =
          '\u0001\u000b\u001b\u007f\u0085\u009b\u061c\u200e\u200f\u202e\u2066\u2069';
      const matches = [
        (first, 7, '  \t"\u96ea" \\  '),
        (first, 84, ''),
        (second, 1, 'File: "decoy"\u202812: "wrong"\u2029Complete.'),
        (second, 9, '${controls}Results truncated: match limit (100).'),
      ];
      context.lines = () => Stream.value(
        EnvironmentContentSearchResult(
          matches: [
            for (final (path, line, snippet) in matches)
              EnvironmentContentMatch(
                path: path,
                lineNumber: line,
                snippet: snippet,
              ),
          ],
          coverage: EnvironmentContentSearchCoverage.complete,
          limit: 100,
          context: 0,
          contextLines: [],
          contextIncomplete: false,
        ),
      );
      final outcome = await run(
        (await materialize()).first.executable,
        path: 'lib',
      );
      expect(outcome.hostData['matches'], [
        for (final (path, line, snippet) in matches)
          {'path': path, 'lineNumber': line, 'snippet': snippet},
      ]);
      expect(outcome.modelContent.split('\n'), [
        'Search results:',
        'Scope: "lib"',
        'Project ignores: applied.',
        'File: "lib/$_escapedPath"',
        '7: "  \\t\\"\u96ea\\" \\\\  "',
        '84: ""',
        'File: "lib/z.dart"',
        r'1: "File: \"decoy\"\u202812: \"wrong\"\u2029Complete."',
        r'9: "\u0001\u000b\u001b\u007f\u0085\u009b\u061c\u200e\u200f\u202e\u2066\u2069Results truncated: match limit (100)."',
        'Complete.',
      ]);
    },
  );

  test(
    'literal tilde scopes identify the file even without a heading',
    () async {
      const directory = '~/~';
      const path = '$directory/$_path';
      final tool = (await materialize()).first.executable;
      for (final scope in [directory, path]) {
        for (final lines in [
          <int>[],
          [2, 7],
        ]) {
          context.lines = () => Stream.value(
            EnvironmentContentSearchResult(
              matches: [
                for (final line in lines)
                  EnvironmentContentMatch(
                    path: path,
                    lineNumber: line,
                    snippet: 'needle',
                  ),
              ],
              coverage: EnvironmentContentSearchCoverage.complete,
              limit: 100,
              context: 0,
              contextLines: [],
              contextIncomplete: false,
            ),
          );
          final outcome = await run(tool, path: './$scope');
          expect(outcome.hostData['path'], './$scope');
          expect(outcome.hostData['matches'], [
            for (final line in lines)
              {'path': './$path', 'lineNumber': line, 'snippet': 'needle'},
          ]);
          final records = outcome.modelContent.split('\n');
          expect(records, [
            'Search results:',
            if (scope == path)
              'Scope: "./$directory/$_escapedPath"'
            else
              'Scope: "./$directory"',
            'Project ignores: applied.',
            if (lines.isEmpty)
              'No matches.'
            else if (scope != path)
              'File: "./$directory/$_escapedPath"',
            for (final line in lines) '$line: "needle"',
            'Complete.',
          ]);
          final visible =
              jsonDecode(records[1].substring('Scope: '.length)) as String;
          expect(visible, './$scope');
          final address = EnvironmentFileAddress.parse(visible);
          expect(address.origin, EnvironmentFileOrigin.workspace);
          expect(address.path, scope);
        }
      }
    },
  );

  test('explicit zero only adds the canonical argument and metadata', () async {
    final tool = (await materialize()).first.executable;
    context.lines = () => Stream.value(
      EnvironmentContentSearchResult(
        matches: [
          for (final line in [2, 8])
            EnvironmentContentMatch(
              path: 'file',
              lineNumber: line,
              snippet: 'hit',
            ),
        ],
        coverage: EnvironmentContentSearchCoverage.complete,
        limit: 100,
        context: 0,
        contextLines: [],
        contextIncomplete: false,
      ),
    );
    final omitted = await run(tool, path: 'file');
    final explicit = await run(tool, path: 'file', radius: 0);
    expect(
      omitted.modelContent,
      'Search results:\nScope: "file"\nProject ignores: applied.\n2: "hit"\n8: "hit"\nComplete.',
    );
    expect(explicit.modelContent, omitted.modelContent);
    expect(explicit.hostData, {...omitted.hostData, 'context': 0});
    for (final radius in <int?>[null, 0, 1, 5]) {
      final args = await tool.validateAndNormalize({
        'pattern': 'needle',
        'context': ?radius,
      });
      expect(args.snapshot, {
        'pattern': 'needle',
        'path': '',
        'includeIgnored': false,
        'context': ?radius,
      });
      final description = await tool.describe(args, _execution());
      expect(
        description.summary,
        (radius ?? 0) > 0
            ? 'Search content in workspace root for regex "needle" (context: $radius per side).'
            : 'Search content in workspace root for regex "needle".',
      );
      final denied = await run(tool, session: 'other', radius: radius);
      expect(denied.effectCertainty, EffectCertainty.knownNotOccurred);
      expect(denied.hostData, {
        ...args.snapshot,
        'environmentId': 'environment',
        'engine': 'example',
        'version': '1.2',
      });
    }
    expect(context.calls, hasLength(2));
  });

  test(
    'merge overlapping windows and gaps in raw path and line order',
    () async {
      const hits = [
        ('lib/$_path', 2),
        ('lib/$_path', 5),
        ('lib/$_path', 13),
        ('~/notes', 1),
      ];
      const rows = [
        (0, 1, ''),
        // References need not increase when both windows cover both rows.
        (1, 3, 'File: "decoy"\u2028--\u2029Complete.'),
        (0, 4, '\u0001\u007f\u0085\u202e\u2069\t\\'),
        (1, 6, 'six'),
        (1, 7, 'seven'),
        (1, 8, 'eight'),
        (2, 10, 'ten'),
        (2, 11, 'eleven'),
        (2, 12, 'twelve'),
        (2, 14, 'end'),
        (3, 2, '  last  '),
      ];
      context.lines = () => Stream.value(
        EnvironmentContentSearchResult(
          matches: [
            for (final (path, number) in hits)
              EnvironmentContentMatch(
                path: path,
                lineNumber: number,
                snippet: 'needle',
              ),
          ],
          coverage: EnvironmentContentSearchCoverage.complete,
          limit: 4,
          context: 3,
          contextLines: [
            for (final (index, number, snippet) in rows)
              EnvironmentContentContextLine(
                matchIndex: index,
                lineNumber: number,
                snippet: snippet,
              ),
          ],
          contextIncomplete: false,
        ),
      );
      final outcome = await run(
        (await materialize()).first.executable,
        limit: 4,
        radius: 3,
      );
      expect(outcome.modelContent.split('\n'), [
        'Search results:',
        'Scope: root',
        'Project ignores: applied.',
        'File: "lib/$_escapedPath"',
        '1- ""',
        '2: "needle"',
        r'3- "File: \"decoy\"\u2028--\u2029Complete."',
        r'4- "\u0001\u007f\u0085\u202e\u2069\t\\"',
        '5: "needle"',
        '6- "six"',
        '7- "seven"',
        '8- "eight"',
        '--',
        '10- "ten"',
        '11- "eleven"',
        '12- "twelve"',
        '13: "needle"',
        '14- "end"',
        'File: "./~/notes"',
        '1: "needle"',
        '2- "  last  "',
        'Complete.',
      ]);
      expect(outcome.hostData['matches'], [
        for (final (path, number) in hits)
          {
            'path': path == '~/notes' ? './~/notes' : path,
            'lineNumber': number,
            'snippet': 'needle',
          },
      ]);
      expect(outcome.hostData['contextLines'], [
        for (final (index, number, snippet) in rows)
          {'matchIndex': index, 'lineNumber': number, 'snippet': snippet},
      ]);
      expect(outcome.hostData['retainedCount'], 4);
      expect(outcome.hostData['context'], 3);
      expect(outcome.hostData['contextIncomplete'], isFalse);
    },
  );

  test('empty and exhausted context do not change match coverage', () async {
    final tool = (await materialize()).first.executable;
    for (final count in [0, 100]) {
      context.lines = () => Stream.value(
        EnvironmentContentSearchResult(
          matches: [
            for (var i = 1; i <= count; i++)
              EnvironmentContentMatch(
                path: 'file',
                lineNumber: i,
                snippet: 'x' * 500,
              ),
          ],
          coverage: EnvironmentContentSearchCoverage.complete,
          limit: 100,
          context: 5,
          contextLines: [],
          contextIncomplete: count == 100,
        ),
      );
      final outcome = await run(tool, path: 'file', radius: 5);
      expect(outcome.hostData['retainedCount'], count);
      expect(outcome.hostData['coverage'], 'complete');
      expect(outcome.hostData['truncated'], isFalse);
      expect(outcome.hostData['contextIncomplete'], count == 100);
      expect(outcome.hostData['contextLines'], isEmpty);
      expect(outcome.modelContent, isNot(contains('File:')));
      if (count == 0) {
        expect(outcome.modelContent, endsWith('No matches.\nComplete.'));
      } else {
        expect(
          outcome.modelContent,
          contains('All matches returned.\nContext incomplete.'),
        );
        expect(outcome.modelContent, isNot(contains('Complete.')));
      }
    }
  });

  test('a different echoed radius fails without publishing any rows', () async {
    final tool = (await materialize()).first.executable;
    context.lines = () => Stream.value(
      EnvironmentContentSearchResult(
        matches: [],
        coverage: EnvironmentContentSearchCoverage.complete,
        limit: 100,
        context: 1,
        contextLines: [],
        contextIncomplete: false,
      ),
    );
    for (final radius in <int?>[null, 0, 5]) {
      final outcome = await run(tool, radius: radius);
      expect(outcome.failureKind, ToolFailureKind.infrastructure);
      expect(outcome.effectCertainty, EffectCertainty.uncertain);
      expect(outcome.hostData, {
        'pattern': 'needle',
        'path': '',
        'includeIgnored': false,
        'context': ?radius,
        'environmentId': 'environment',
        'engine': 'example',
        'version': '1.2',
      });
    }
  });

  for (final content in [true, false]) {
    group(content ? 'search' : 'glob', () {
      late SingleSearchTool tool;
      final operation = content
          ? ToolSearchOperation.content
          : ToolSearchOperation.discovery;
      late CanonicalToolArguments arguments;

      setUp(() async {
        final tools = await materialize();
        tool =
            (content ? tools.first : tools.last).executable as SingleSearchTool;
        arguments = await tool.validateAndNormalize({'pattern': 'needle'});
      });

      test(
        'limited results round-trip in provider order, not rendered order',
        () async {
          const paths = {
            'a b/%2F/\u96ea.dart': 'a b/%2F/\u96ea.dart',
            'lib/main.dart': 'lib/main.dart',
            'pkg/~/source.dart': 'pkg/~/source.dart',
            '~': '~',
            '~/notes': './~/notes',
            '~/$_path': './~/$_path',
            '~/~/source.dart': './~/~/source.dart',
          };
          final limit = paths.length;
          context.files = () => Stream.value(
            EnvironmentFileDiscoveryResult(
              paths: paths.keys.toList(),
              coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
              limit: limit,
            ),
          );
          context.lines = () => Stream.value(
            EnvironmentContentSearchResult(
              matches: [
                for (final path in paths.keys)
                  EnvironmentContentMatch(
                    path: path,
                    lineNumber: 2,
                    snippet: 'needle',
                  ),
              ],
              coverage: EnvironmentContentSearchCoverage.matchLimit,
              limit: limit,
              context: 0,
              contextLines: [],
              contextIncomplete: false,
            ),
          );
          final outcome = await run(
            tool,
            pattern: content ? 'needle' : '**',
            limit: limit,
          );
          final records = outcome.modelContent.split('\n');
          expect(records, contains(content ? 'Scope: root' : 'Files:'));
          expect(
            records.last,
            startsWith('Results truncated: match limit ($limit).'),
          );
          final prefix = content ? 'File: ' : '';
          expect(records, contains('$prefix"./~/$_escapedPath"'));
          final decoded = [
            for (final record in records)
              if (record.startsWith('$prefix"'))
                jsonDecode(record.substring(prefix.length)) as String,
          ];
          expect(decoded, paths.values);
          expect(outcome.hostData['matches'], [
            for (final path in decoded)
              if (content)
                {'path': path, 'lineNumber': 2, 'snippet': 'needle'}
              else
                {'path': path, 'kind': 'file'},
          ]);
          for (final (i, path) in decoded.indexed) {
            final address = EnvironmentFileAddress.parse(path);
            expect(address.origin, EnvironmentFileOrigin.workspace);
            expect(address.path, paths.keys.elementAt(i));
          }
        },
      );

      test(
        'validates structure without authority or native syntax evaluation',
        () async {
          final profile = context.profile;
          final ToolExecutable unbound = content
              ? SearchExecutable.unbound(profile)
              : GlobExecutable.unbound(profile);
          expect(unbound.validateBinding, throwsStateError);
          await expectLater(
            unbound.describe(arguments, _execution()),
            throwsStateError,
          );
          await expectLater(
            unbound.execute(arguments, _execution()),
            emitsError(isStateError),
          );
          for (final invalid in <Map<String, Object?>>[
            {},
            for (final pattern in [
              null,
              2,
              '',
              '\u0000',
              '\ud800',
              '\udc00',
              'a' * 513,
              '\u{10000}' * 257,
              if (content) ...[
                'a\nb',
                'a\rb',
              ] else ...[
                '/x',
                '../x',
                'x/../y',
                r'C:\x',
                r'\\server',
              ],
            ])
              {'pattern': pattern},
            for (final value in [null, 'true', 1])
              {'pattern': '*', 'includeIgnored': value},
            for (final limit in [null, '1', true, 1.0, 0, -1, 101])
              {'pattern': 'needle', 'limit': limit},
            for (final radius in [
              null,
              '1',
              true,
              1.0,
              -1,
              6,
              if (!content) ...[0, 1],
            ])
              {'pattern': 'needle', 'context': radius},
            for (final key in [
              'unknown',
              'contextLines',
              'contextIncomplete',
              'sessionId',
              'environmentId',
              'scope',
              'profileId',
              'expectedProfileId',
              'hostInvocationContext',
            ])
              {'pattern': '*', key: 'forged'},
            for (final path in [
              null,
              1,
              '\ud800',
              '\udc00',
              '\u0000',
              '/a/../b',
              '~/..',
              'a/../b',
              'x' * 4097,
              '\u00e9' * 2049,
              '~/${'x' * 4097}',
              '/${'\u00e9' * 2049}',
            ])
              {'pattern': '*', 'path': path},
          ]) {
            await expectLater(
              () => unbound.validateAndNormalize(invalid),
              throwsA(isA<ToolArgumentValidationException>()),
              reason: '$invalid',
            );
          }
          for (final pattern in ['[', ' x ', '\u2028', '\u{10000}' * 256]) {
            expect(
              (await unbound.validateAndNormalize({
                'pattern': pattern,
              })).snapshot,
              {'pattern': pattern, 'path': '', 'includeIgnored': false},
            );
          }
          for (final path in [
            '~/${'x' * 4096}',
            './~/${'x' * 4094}',
            '/${'\u00e9' * 2048}',
          ]) {
            expect(
              (await unbound.validateAndNormalize({
                'pattern': 'x',
                'path': path,
              })).snapshot['path'],
              path,
            );
          }
          expect(context.calls, isEmpty);
        },
      );

      test(
        'root defaults and explicit override describe only certain file reads',
        () async {
          for (final path in [null, '', '.', '././/']) {
            final args = await tool.validateAndNormalize({
              'pattern': 'needle',
              'path': ?path,
            });
            expect(args.snapshot, {
              'pattern': 'needle',
              'path': '',
              'includeIgnored': false,
            });
            final effect = await tool.describe(args, _execution());
            expect(effect.effects, {ToolEffect.fileRead});
            expect(effect.uncertainty, EffectUncertainty.none);
            expect(effect.targets.single.scope, FileSystemScope.workspace);
            expect(
              effect.targets.single.uri.toString(),
              'adele-search:/environment:environment/${operation.name}/workspace/',
            );
          }
          final scoped = await tool.validateAndNormalize({
            'pattern': ' needle ',
            'path': './build//./ $_path/',
            'includeIgnored': true,
          });
          final effect = await tool.describe(scoped, _execution());
          expect(effect.effects, {ToolEffect.fileRead});
          expect(effect.uncertainty, EffectUncertainty.none);
          expect(effect.targets.single.scope, FileSystemScope.workspace);
          expect(effect.targets.single.uri.pathSegments, [
            'environment:environment',
            operation.name,
            'workspace',
            'build',
            ' $_path',
          ]);
          expect(effect.summary, contains('ignores disabled'));
          expect(effect.summary, contains('"build/ $_escapedPath"'));
          expect(effect.summary, contains('" needle "'));
          expect(context.calls, isEmpty);
          final stream = context.execute(tool, scoped);
          expect(context.calls, isEmpty);
          final outcome =
              (await stream.single as ToolExecutionTerminal).outcome;
          expect(context.calls, [operation]);
          expect(outcome.hostData, {
            ...scoped.snapshot,
            'environmentId': 'environment',
            'engine': 'example',
            'version': '1.2',
            'matches': <Object?>[],
            'coverage': 'complete',
            'truncated': false,
            'retainedCount': 0,
          });
          expect(
            outcome.modelContent,
            content
                ? 'Search results:\nScope: "build/ $_escapedPath"\n'
                      'Project ignores: disabled.\nNo matches.\nComplete.'
                : 'Glob results:\nScope: "build/ $_escapedPath"\nPattern: " needle "\n'
                      'Project ignores: disabled.\nNo matches.\nComplete.',
          );
        },
      );

      test('empty results and approvals distinguish each root', () async {
        for (final (path, origin, label) in [
          ('', 'workspace', 'workspace root'),
          ('~/', 'home', 'Environment home "~/"'),
          ('/', 'filesystemRoot', 'Environment filesystem root "/"'),
        ]) {
          const pattern = 'x"\u0085\u202e\u2028';
          final args = await tool.validateAndNormalize({
            'path': path,
            'pattern': pattern,
          });
          final effects = await tool.describe(args, _execution());
          expect(effects.summary, contains(label));
          expect(
            effects.summary,
            contains(content ? 'Search content' : 'Discover files'),
          );
          expect(effects.summary, contains(r'"x\"\u0085\u202e\u2028"'));
          final target = effects.targets.single;
          expect(
            target.scope,
            path.isEmpty ? FileSystemScope.workspace : FileSystemScope.external,
          );
          expect(target.uri.pathSegments, [
            'environment:environment',
            operation.name,
            origin,
            '',
          ]);
          final outcome = await run(tool, path: path, pattern: pattern);
          expect(outcome.hostData['path'], path);
          expect(outcome.hostData['pattern'], pattern);
          expect(
            outcome.modelContent.split('\n')[1],
            'Scope: ${path.isEmpty ? 'root' : jsonEncode(path)}',
          );
          expect(outcome.modelContent, endsWith('No matches.\nComplete.'));
        }
      });

      test(
        'decoded paths preserve external origins and literal components exactly once',
        () async {
          const paths = ['sdk/lib/a b/%2F/\u96ea.dart', 'sdk/lib/~/$_path'];
          context.files = () => Stream.value(
            EnvironmentFileDiscoveryResult(
              paths: paths,
              coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
              limit: 2,
            ),
          );
          context.lines = () => Stream.value(
            EnvironmentContentSearchResult(
              matches: [
                for (final path in paths)
                  EnvironmentContentMatch(
                    path: path,
                    lineNumber: 1,
                    snippet: 'needle',
                  ),
              ],
              coverage: EnvironmentContentSearchCoverage.matchLimit,
              limit: 2,
              context: 0,
              contextLines: [],
              contextIncomplete: false,
            ),
          );
          for (final origin in ['~/', '/']) {
            final outcome = await run(
              tool,
              path: '${origin}sdk//lib/.',
              pattern: content ? 'needle' : '**',
              limit: 2,
            );
            expect(outcome.hostData['path'], '${origin}sdk/lib');
            expect(outcome.hostData['truncated'], isTrue);
            final prefix = content ? 'File: ' : '';
            final decoded = [
              for (final line in outcome.modelContent.split('\n'))
                if (line.startsWith('$prefix"'))
                  jsonDecode(line.substring(prefix.length)),
            ];
            expect(decoded, [for (final path in paths) '$origin$path']);
            expect(
              (outcome.hostData['matches']! as List<Object?>)
                  .cast<Map<String, Object?>>()
                  .map((m) => m['path']),
              decoded,
            );
          }
        },
      );

      test(
        'rejects direct, wrong-operation, excess and noncanonical grants',
        () async {
          for (final events in [
            tool.execute(arguments, _execution()),
            tool.execute(
              arguments,
              _execution(),
              discoverFiles: content ? context.discoverFiles : null,
              searchContent: content ? null : context.searchContent,
            ),
            tool.execute(
              arguments,
              _execution(),
              discoverFiles: context.discoverFiles,
              searchContent: context.searchContent,
            ),
            context.execute(
              tool,
              CanonicalToolArguments({...arguments.snapshot, 'path': '.'}),
            ),
            context.execute(
              tool,
              CanonicalToolArguments({
                ...arguments.snapshot,
                'coverage': 'complete',
                'matches': [],
              }),
            ),
          ]) {
            final outcome =
                (await events.single as ToolExecutionTerminal).outcome;
            expect(outcome.failureKind, ToolFailureKind.infrastructure);
            expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
            expect(outcome.hostData, isNot(contains('coverage')));
            expect(outcome.hostData, isNot(contains('matches')));
          }
          expect(context.calls, isEmpty);
        },
      );

      test(
        'out-of-scope and mixed replies invalidate the whole result',
        () async {
          for (final paths in [
            ['sdk/a', 'sdk2/b'],
            ['sdk', 'sdk/a'],
          ]) {
            context.files = () => Stream.value(
              EnvironmentFileDiscoveryResult(
                paths: paths,
                coverage: EnvironmentFileDiscoveryCoverage.complete,
                limit: 100,
              ),
            );
            context.lines = () => Stream.value(
              EnvironmentContentSearchResult(
                matches: [
                  for (final path in paths)
                    EnvironmentContentMatch(
                      path: path,
                      lineNumber: 1,
                      snippet: 'needle',
                    ),
                ],
                coverage: EnvironmentContentSearchCoverage.complete,
                limit: 100,
                context: 0,
                contextLines: [],
                contextIncomplete: false,
              ),
            );
            final outcome = await run(tool, path: '~/sdk');
            expect(outcome.failureKind, ToolFailureKind.infrastructure);
            expect(outcome.hostData, isNot(contains('coverage')));
            expect(outcome.hostData, isNot(contains('matches')));
          }
        },
      );

      for (final limit in <int?>[null, 100, 1, 3]) {
        final effective = limit ?? 100;
        for (final truncated in [false, true]) {
          final coverage = truncated ? 'matchLimit' : 'complete';
          test('$coverage at limit ${limit ?? 'omitted'}', () async {
            final prefixes = [
              for (var i = 0; i < effective; i++) i.toString().padLeft(2, '0'),
            ];
            final paths = [for (final prefix in prefixes) '$prefix/$_path'];
            context.files = () => Stream.value(
              EnvironmentFileDiscoveryResult(
                paths: paths,
                coverage: truncated
                    ? EnvironmentFileDiscoveryCoverage.matchLimit
                    : EnvironmentFileDiscoveryCoverage.complete,
                limit: effective,
              ),
            );
            context.lines = () => Stream.value(
              EnvironmentContentSearchResult(
                matches: [
                  for (final path in paths)
                    EnvironmentContentMatch(
                      path: path,
                      lineNumber: 7,
                      snippet: '"\\\u2028\u2029',
                    ),
                ],
                coverage: truncated
                    ? EnvironmentContentSearchCoverage.matchLimit
                    : EnvironmentContentSearchCoverage.complete,
                limit: effective,
                context: 0,
                contextLines: [],
                contextIncomplete: false,
              ),
            );
            final pattern = content ? 'needle' : '*/$_path';
            final proposed = {'pattern': pattern, 'limit': ?limit};
            final canonical = {
              ...proposed,
              'path': '',
              'includeIgnored': false,
            };
            final args = await tool.validateAndNormalize(proposed);
            expect(args.snapshot, canonical);
            final terminal = await context.execute(tool, args).single;
            final outcome = (terminal as ToolExecutionTerminal).outcome;
            expect(context.calls, [operation]);
            final matches = [
              for (final path in paths)
                {
                  'path': path,
                  if (content) ...{
                    'lineNumber': 7,
                    'snippet': '"\\\u2028\u2029',
                  } else
                    'kind': 'file',
                },
            ];
            expect(outcome.disposition, ToolOutcomeDisposition.success);
            expect(outcome.effectCertainty, EffectCertainty.knownOccurred);
            expect(outcome.hostData, {
              ...canonical,
              'environmentId': 'environment',
              'engine': 'example',
              'version': '1.2',
              'matches': matches,
              'coverage': coverage,
              'truncated': truncated,
              'retainedCount': effective,
            });
            expect(outcome.modelContent.split('\n'), [
              if (content) ...[
                'Search results:',
                'Scope: root',
              ] else ...[
                'Glob results:',
                'Scope: root',
                'Pattern: "*/$_escapedPath"',
              ],
              'Project ignores: applied.',
              if (!content) 'Files:',
              for (final prefix in prefixes)
                if (content) ...[
                  'File: "$prefix/$_escapedPath"',
                  r'7: "\"\\\u2028\u2029"',
                ] else
                  '"$prefix/$_escapedPath"',
              if (!truncated)
                'Complete.'
              else if (effective < 100)
                'Results truncated: match limit ($effective). '
                    'Raise the limit or narrow the ${content ? 'scope or pattern' : 'pattern'}.'
              else
                content
                    ? 'Results truncated: match limit (100). Narrow the scope or pattern.'
                    : 'Results truncated: match limit (100). Narrow the pattern.',
            ]);
          });
        }
      }

      test('no execution on cross-Session or invalidated captures', () async {
        await expectLater(
          tool.describe(arguments, _execution('other')),
          throwsStateError,
        );
        expect(
          (await run(tool, session: 'other')).effectCertainty,
          EffectCertainty.knownNotOccurred,
        );
        for (final error in [_stale, _unavailable]) {
          context.authority.bindingFailure = error;
          expect(
            tool.validateBinding,
            throwsA(
              error == _stale
                  ? isA<StaleToolBindingException>()
                  : isA<ToolBindingUnavailableException>(),
            ),
          );
          final outcome = await run(tool);
          expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
          expect(
            outcome.failureKind,
            error == _stale
                ? ToolFailureKind.staleBinding
                : ToolFailureKind.infrastructure,
          );
        }
        expect(context.calls, isEmpty);
      });

      test(
        'declared failures remain domain failures with no retry or coverage',
        () async {
          for (final code in [
            'search_invalid_pattern',
            'search_invalid_scope',
            'search_scope_overflow',
            'search_path_overflow',
            'search_traversal_failed',
            environmentSearchProfileChangedCode,
            environmentSearchUnavailableCode,
          ]) {
            context.lines = () => Stream.error(_domain(code));
            context.files = () => Stream.error(_domain(code));
            final count = context.calls.length;
            final outcome = await run(tool, pattern: '[');
            expect(context.calls, hasLength(count + 1));
            expect(context.probes, 1);
            expect(outcome.failureKind, ToolFailureKind.domain);
            expect(outcome.effectCertainty, EffectCertainty.uncertain);
            expect(outcome.hostData['code'], code);
            expect(outcome.hostData['details'], {'reason': 'example'});
            expect(outcome.hostData, isNot(contains('limit')));
            expect(outcome.hostData, isNot(contains('coverage')));
            expect(outcome.modelContent, contains(code));
          }
        },
      );

      test('a valid result for a different limit is not coverage', () async {
        context.lines = () => Stream.value(
          EnvironmentContentSearchResult(
            matches: [],
            coverage: EnvironmentContentSearchCoverage.complete,
            limit: 2,
            context: 0,
            contextLines: [],
            contextIncomplete: false,
          ),
        );
        context.files = () => Stream.value(
          EnvironmentFileDiscoveryResult(
            paths: [],
            coverage: EnvironmentFileDiscoveryCoverage.complete,
            limit: 2,
          ),
        );
        for (final limit in <int?>[null, 100, 1]) {
          final outcome = await run(tool, limit: limit);
          expect(context.calls.last, operation);
          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.failureKind, ToolFailureKind.infrastructure);
          expect(outcome.effectCertainty, EffectCertainty.uncertain);
          expect(outcome.hostData, {
            'pattern': 'needle',
            'path': '',
            'includeIgnored': false,
            'limit': ?limit,
            'environmentId': 'environment',
            'engine': 'example',
            'version': '1.2',
          });
        }
      });

      test(
        'missing, duplicate and lost results cannot publish success',
        () async {
          for (final error in [
            null,
            _stale,
            _unavailable,
            StateError('transport private detail'),
          ]) {
            Stream<T> broken<T>(T result) async* {
              yield result;
              if (error != null) throw error;
              yield result;
            }

            context.lines = () => broken(_emptyLines);
            context.files = () => broken(_emptyFiles);
            final outcome = await run(tool);
            expect(outcome.disposition, ToolOutcomeDisposition.failure);
            expect(
              outcome.failureKind,
              error == _stale
                  ? ToolFailureKind.staleBinding
                  : ToolFailureKind.infrastructure,
            );
            expect(outcome.effectCertainty, EffectCertainty.uncertain);
            expect(outcome.modelContent, isNot(contains('private detail')));
          }
          context.lines = () => const Stream.empty();
          context.files = () => const Stream.empty();
          expect((await run(tool)).failureKind, ToolFailureKind.infrastructure);
        },
      );

      test('pause and resume reach the same callback subscription', () async {
        final listening = Completer<void>();
        final paused = Completer<void>();
        final resumed = Completer<void>();
        Stream<T> idle<T>() => StreamController<T>(
          onListen: listening.complete,
          onPause: paused.complete,
          onResume: resumed.complete,
        ).stream;
        context.lines = idle;
        context.files = idle;
        final subscription = context
            .execute(tool, arguments)
            .listen(expectAsync1((_) {}, count: 0));
        addTearDown(subscription.cancel);
        await listening.future;
        subscription.pause();
        await paused.future;
        subscription.resume();
        await resumed.future;
        expect(context.calls, [operation]);
      });

      for (final paused in [false, true]) {
        test(
          'cancellation reaches an idle stream without another event (paused: $paused)',
          () async {
            final listened = Completer<void>();
            final cancelled = Completer<void>();
            Stream<T> idle<T>() => StreamController<T>(
              onListen: listened.complete,
              onCancel: cancelled.complete,
            ).stream;
            context.lines = idle;
            context.files = idle;
            final subscription = context
                .execute(tool, arguments)
                .listen(expectAsync1((_) {}, count: 0));
            await listened.future;
            if (paused) subscription.pause();
            await Future.wait([
              subscription.cancel(),
              cancelled.future,
            ]).timeout(const Duration(seconds: 2));
            expect(context.calls, [operation]);
          },
        );
      }
    });
  }
}

const _path = 'odd?[]#%\\\n"\u2028\u2029\u0085\u202e ';
const _escapedPath = r'odd?[]#%\\\n\"\u2028\u2029\u0085\u202e ';
const _stale = AuthorizedEnvironmentBindingStale('retired');
const _unavailable = AuthorizedEnvironmentBindingUnavailable('endpoint lost');
final _emptyFiles = EnvironmentFileDiscoveryResult(
  paths: [],
  coverage: EnvironmentFileDiscoveryCoverage.complete,
  limit: 100,
);
final _emptyLines = EnvironmentContentSearchResult(
  matches: [],
  coverage: EnvironmentContentSearchCoverage.complete,
  limit: 100,
  context: 0,
  contextLines: [],
  contextIncomplete: false,
);

EnvironmentFailure _domain(String code) => EnvironmentFailure(
  code: code,
  message: 'Declared failure',
  details: const {'reason': 'example'},
);

ToolExecutionContext _execution([String session = 'session']) =>
    ToolExecutionContext(
      runId: RunId('run'),
      sessionId: SessionId(session),
      toolInvocationId: 'invocation',
    );

final class _Authority implements AuthorizedEnvironmentAuthority {
  @override
  SessionId sessionId = SessionId('session');
  @override
  final environmentId = EnvironmentId('environment');
  Object? bindingFailure;

  @override
  void validateBinding() {
    if (bindingFailure != null) throw bindingFailure!;
  }
}

final class _Context implements ModelToolHostContext {
  @override
  final sessionId = SessionId('session');
  final requests = <Type>[];
  var authority = _Authority();

  @override
  Future<T> requireHostService<T extends Object>() async {
    requests.add(T);
    if (T == AuthorizedEnvironmentAuthority) return authority as T;
    if (T == EnvironmentSearchProfile) {
      probes++;
      duringProbe?.call();
      if (discoveryFailure != null) throw discoveryFailure!;
      return profile as T;
    }
    throw StateError('Unexpected authority $T.');
  }

  var profile = EnvironmentSearchProfile(
    profileId: 'first',
    engine: 'example',
    version: '1.2',
  );
  final calls = <ToolSearchOperation>[];
  var probes = 0;
  Object? discoveryFailure;
  void Function()? duringProbe;
  Stream<EnvironmentFileDiscoveryResult> Function() files = () =>
      Stream.value(_emptyFiles);
  Stream<EnvironmentContentSearchResult> Function() lines = () =>
      Stream.value(_emptyLines);

  Stream<EnvironmentFileDiscoveryResult> discoverFiles() {
    calls.add(ToolSearchOperation.discovery);
    return files();
  }

  Stream<EnvironmentContentSearchResult> searchContent() {
    calls.add(ToolSearchOperation.content);
    return lines();
  }

  Stream<ToolExecutionEvent> execute(
    ToolExecutable executable,
    CanonicalToolArguments arguments, {
    String session = 'session',
  }) {
    final tool = executable as SingleSearchTool;
    return tool.execute(
      arguments,
      _execution(session),
      discoverFiles: tool.searchOperation == ToolSearchOperation.discovery
          ? discoverFiles
          : null,
      searchContent: tool.searchOperation == ToolSearchOperation.content
          ? searchContent
          : null,
    );
  }
}
