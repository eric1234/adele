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

  test(
    'materialization captures only search, with both original identities',
    () async {
      expect(context.requests, isEmpty);
      final tools = await materialize();
      expect(context.requests, [
        AuthorizedEnvironmentSearchDescriptionFacet,
        AuthorizedEnvironmentSearchFacet,
      ]);
      expect(context.description.probes, 1);
      expect(context.search.calls, isEmpty);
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
            if (model.alias == 'search')
              'path': {'type': 'string', 'maxLength': 4096},
            'includeIgnored': {'type': 'boolean', 'default': false},
            'limit': {
              'type': 'integer',
              'minimum': 1,
              'maximum': 100,
              'default': 100,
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
        ]) {
          expect(model.description, contains(term));
        }
      }
      expect(
        tools.first.modelDefinition.description,
        allOf(
          contains('ripgrep regex'),
          contains('read relevant source'),
          contains('line-oriented'),
          contains('prefer distinctive names or phrases'),
          contains('common term with |'),
          contains('crowd out relevant matches'),
        ),
      );
      expect(
        tools.last.modelDefinition.description,
        allOf(
          contains('regular files'),
          contains('**/ requires'),
          contains('POSIX'),
        ),
      );
      await generation.close();
      expect(() => binding.value, throwsA(isA<StaleExtensionBinding>()));
    },
  );

  test('only declared absence omits both tools', () async {
    context.description.discoveryFailure = _domain(
      environmentSearchUnavailableCode,
    );
    expect(await materialize(), isEmpty);
    for (final error in [
      _domain('search_probe_failed'),
      StateError('lost endpoint'),
      const FormatException('bad transport'),
    ]) {
      context.description.discoveryFailure = error;
      await expectLater(materialize(), throwsA(same(error)));
    }
    expect(context.search.calls, isEmpty);
  });

  for (final description in [true, false]) {
    test(
      'rejects incoherent ${description ? 'description' : 'execution'} before discovery',
      () async {
        final facet = description ? context.description : context.search;
        facet.sessionId = SessionId('other');
        await expectLater(materialize(), throwsStateError);
        facet.sessionId = context.sessionId;
        facet.environmentId = EnvironmentId('other');
        await expectLater(materialize(), throwsStateError);
        facet.environmentId = EnvironmentId('environment');
        facet.bindingFailure = _stale;
        await expectLater(materialize(), throwsA(same(_stale)));
        expect(context.description.probes, 0);
      },
    );

    test(
      'retirement fences both supported and unsupported discoveries ($description)',
      () async {
        final facet = description ? context.description : context.search;
        context.description.duringProbe = () => facet.bindingFailure = _stale;
        for (final error in [null, _domain(environmentSearchUnavailableCode)]) {
          facet.bindingFailure = null;
          context.description.discoveryFailure = error;
          await expectLater(materialize(), throwsA(same(_stale)));
        }
        expect(context.description.probes, 2);
      },
    );
  }

  test(
    'earlier tools retain their exact facet and profile, without re-probing',
    () async {
      final first = await materialize();
      final original = context.search;
      context.search = _Facet();
      context.description.profile = EnvironmentSearchProfile(
        profileId: 'second',
        engine: 'other',
        version: '2',
      );
      final second = await materialize();
      for (final tools in [second, first]) {
        for (final tool in tools) {
          final outcome = await _run(tool.executable);
          expect(
            outcome.hostData['engine'],
            tools == first ? 'example' : 'other',
          );
        }
      }
      expect(original.calls, [
        ('first', 'needle', '', false, 100),
        ('first', 'needle', null, false, 100),
      ]);
      expect(context.search.calls, [
        ('second', 'needle', '', false, 100),
        ('second', 'needle', null, false, 100),
      ]);
      expect(context.description.probes, 2);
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
      context.search.lines = () => Stream.value(
        EnvironmentContentSearchResult(
          matches: matches,
          coverage: EnvironmentContentSearchCoverage.matchLimit,
          limit: 100,
        ),
      );
      final tool = (await materialize()).first.executable;
      for (final scope in ['', directory, path]) {
        final outcome = await _run(tool, path: './$scope//.');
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
      context.search.lines = () => Stream.value(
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
        ),
      );
      final outcome = await _run(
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
          context.search.lines = () => Stream.value(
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
            ),
          );
          final outcome = await _run(tool, path: './$scope');
          expect(context.search.calls.last, (
            'first',
            'needle',
            scope,
            false,
            100,
          ));
          expect(outcome.hostData['path'], scope);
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

  for (final content in [true, false]) {
    group(content ? 'search' : 'glob', () {
      late ToolExecutable tool;
      late _Facet facet;
      late CanonicalToolArguments arguments;

      setUp(() async {
        final tools = await materialize();
        tool = (content ? tools.first : tools.last).executable;
        facet = context.search;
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
          facet.files = () => Stream.value(
            EnvironmentFileDiscoveryResult(
              paths: paths.keys.toList(),
              coverage: EnvironmentFileDiscoveryCoverage.matchLimit,
              limit: limit,
            ),
          );
          facet.lines = () => Stream.value(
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
            ),
          );
          final outcome = await _run(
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
          final profile = context.description.profile;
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
            for (final key in [
              'unknown',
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
              '/absolute',
              'a/../b',
              'x' * 4097,
              '\u00e9' * 2049,
              if (!content) 'file',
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
              {
                'pattern': pattern,
                if (content) 'path': '',
                'includeIgnored': false,
              },
            );
          }
          expect(facet.calls, isEmpty);
        },
      );

      test(
        'root defaults and explicit override describe only certain file reads',
        () async {
          for (final path in [
            null,
            if (content) ...['', '.', '././/'],
          ]) {
            final args = await tool.validateAndNormalize({
              'pattern': 'needle',
              'path': ?path,
            });
            expect(args.snapshot, {
              'pattern': 'needle',
              if (content) 'path': '',
              'includeIgnored': false,
            });
            final effect = await tool.describe(args, _execution());
            expect(effect.effects, {ToolEffect.fileRead});
            expect(effect.uncertainty, EffectUncertainty.none);
            expect(effect.targets.single.scope, FileSystemScope.workspace);
            expect(
              effect.targets.single.uri.toString(),
              'adele-environment:/environment${content ? '/' : ''}',
            );
          }
          final scoped = await tool.validateAndNormalize({
            'pattern': ' needle ',
            if (content) 'path': './build//./ $_path/',
            'includeIgnored': true,
          });
          final effect = await tool.describe(scoped, _execution());
          expect(effect.effects, {ToolEffect.fileRead});
          expect(effect.uncertainty, EffectUncertainty.none);
          expect(effect.targets.single.scope, FileSystemScope.workspace);
          expect(effect.targets.single.uri.pathSegments, [
            'environment',
            if (content) ...['build', ' $_path'],
          ]);
          expect(effect.summary, contains('ignores disabled'));
          expect(facet.calls, isEmpty);
          final stream = tool.execute(scoped, _execution());
          expect(facet.calls, isEmpty);
          final outcome =
              (await stream.single as ToolExecutionTerminal).outcome;
          expect(facet.calls, [
            ('first', ' needle ', content ? 'build/ $_path' : null, true, 100),
          ]);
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
                : 'Glob results:\nPattern: " needle "\n'
                      'Project ignores: disabled.\nNo matches.\nComplete.',
          );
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
            facet.files = () => Stream.value(
              EnvironmentFileDiscoveryResult(
                paths: paths,
                coverage: truncated
                    ? EnvironmentFileDiscoveryCoverage.matchLimit
                    : EnvironmentFileDiscoveryCoverage.complete,
                limit: effective,
              ),
            );
            facet.lines = () => Stream.value(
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
              ),
            );
            final pattern = content ? 'needle' : '*/$_path';
            final proposed = {'pattern': pattern, 'limit': ?limit};
            final canonical = {
              ...proposed,
              if (content) 'path': '',
              'includeIgnored': false,
            };
            final args = await tool.validateAndNormalize(proposed);
            expect(args.snapshot, canonical);
            final terminal = await tool.execute(args, _execution()).single;
            final outcome = (terminal as ToolExecutionTerminal).outcome;
            expect(facet.calls, [
              ('first', pattern, content ? '' : null, false, effective),
            ]);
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
          (await _run(tool, session: 'other')).effectCertainty,
          EffectCertainty.knownNotOccurred,
        );
        for (final error in [_stale, _unavailable]) {
          facet.bindingFailure = error;
          expect(
            tool.validateBinding,
            throwsA(
              error == _stale
                  ? isA<StaleToolBindingException>()
                  : isA<ToolBindingUnavailableException>(),
            ),
          );
          final outcome = await _run(tool);
          expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
          expect(
            outcome.failureKind,
            error == _stale
                ? ToolFailureKind.staleBinding
                : ToolFailureKind.infrastructure,
          );
        }
        expect(facet.calls, isEmpty);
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
            facet.lines = () => Stream.error(_domain(code));
            facet.files = () => Stream.error(_domain(code));
            final count = facet.calls.length;
            final outcome = await _run(tool, pattern: '[');
            expect(facet.calls, hasLength(count + 1));
            expect(context.description.probes, 1);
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
        facet.lines = () => Stream.value(
          EnvironmentContentSearchResult(
            matches: [],
            coverage: EnvironmentContentSearchCoverage.complete,
            limit: 2,
          ),
        );
        facet.files = () => Stream.value(
          EnvironmentFileDiscoveryResult(
            paths: [],
            coverage: EnvironmentFileDiscoveryCoverage.complete,
            limit: 2,
          ),
        );
        for (final limit in <int?>[null, 100, 1]) {
          final outcome = await _run(tool, limit: limit);
          expect(facet.calls.last, (
            'first',
            'needle',
            content ? '' : null,
            false,
            limit ?? 100,
          ));
          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.failureKind, ToolFailureKind.infrastructure);
          expect(outcome.effectCertainty, EffectCertainty.uncertain);
          expect(outcome.hostData, {
            'pattern': 'needle',
            if (content) 'path': '',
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

            facet.lines = () => broken(_emptyLines);
            facet.files = () => broken(_emptyFiles);
            final outcome = await _run(tool);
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
          facet.lines = () => const Stream.empty();
          facet.files = () => const Stream.empty();
          expect(
            (await _run(tool)).failureKind,
            ToolFailureKind.infrastructure,
          );
        },
      );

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
            facet.lines = idle;
            facet.files = idle;
            final subscription = tool
                .execute(arguments, _execution())
                .listen(expectAsync1((_) {}, count: 0));
            await listened.future;
            if (paused) subscription.pause();
            await Future.wait([
              subscription.cancel(),
              cancelled.future,
            ]).timeout(const Duration(seconds: 2));
            expect(facet.calls, hasLength(1));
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

Future<ToolOutcome> _run(
  ToolExecutable tool, {
  String session = 'session',
  String pattern = 'needle',
  String? path,
  int? limit,
}) async {
  final args = await tool.validateAndNormalize({
    'pattern': pattern,
    'path': ?path,
    'limit': ?limit,
  });
  return (await tool.execute(args, _execution(session)).single
          as ToolExecutionTerminal)
      .outcome;
}

final class _Context implements ModelToolHostContext {
  @override
  final sessionId = SessionId('session');
  final requests = <Type>[];
  final description = _Facet();
  var search = _Facet();

  @override
  Future<T> requireHostService<T extends Object>() async {
    requests.add(T);
    if (T == AuthorizedEnvironmentSearchDescriptionFacet) {
      return description as T;
    }
    if (T == AuthorizedEnvironmentSearchFacet) return search as T;
    throw StateError('Unexpected authority $T.');
  }
}

final class _Facet
    implements
        AuthorizedEnvironmentSearchDescriptionFacet,
        AuthorizedEnvironmentSearchFacet {
  @override
  SessionId sessionId = SessionId('session');
  @override
  EnvironmentId environmentId = EnvironmentId('environment');
  var profile = EnvironmentSearchProfile(
    profileId: 'first',
    engine: 'example',
    version: '1.2',
  );
  final calls = <(String, String, String?, bool, int)>[];
  var probes = 0;
  Object? discoveryFailure;
  Object? bindingFailure;
  void Function()? duringProbe;
  Stream<EnvironmentFileDiscoveryResult> Function() files = () =>
      Stream.value(_emptyFiles);
  Stream<EnvironmentContentSearchResult> Function() lines = () =>
      Stream.value(_emptyLines);

  @override
  void validateBinding() {
    if (bindingFailure != null) throw bindingFailure!;
  }

  @override
  Future<EnvironmentSearchProfile> describeSearch() async {
    probes++;
    duringProbe?.call();
    if (discoveryFailure != null) throw discoveryFailure!;
    return profile;
  }

  @override
  Stream<EnvironmentFileDiscoveryResult> discoverFiles(
    EnvironmentFileDiscoveryRequest request,
  ) {
    calls.add((
      request.expectedProfileId,
      request.pattern,
      null,
      request.includeIgnored,
      request.limit,
    ));
    return files();
  }

  @override
  Stream<EnvironmentContentSearchResult> searchContent(
    EnvironmentContentSearchRequest request,
  ) {
    calls.add((
      request.expectedProfileId,
      request.pattern,
      request.relativePath,
      request.includeIgnored,
      request.limit,
    ));
    return lines();
  }

  @override
  void Function() onRetire(void Function() observer) =>
      throw UnsupportedError('Provider retirement belongs to the host.');
}
