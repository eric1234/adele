import 'dart:async';
import 'dart:convert';

import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:agent_kernel/agent_kernel.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:test/test.dart';

import 'support/command_storage.dart';

void main() {
  void checkSharedDefinition(MaterializedTool tool) {
    final definition = tool.modelDefinition;
    final properties = definition.argumentsSchema['properties']! as Map;
    for (final field in ['previewHeadLines', 'previewTailLines']) {
      expect(properties[field], {
        'type': 'integer',
        'minimum': 0,
        'maximum': 100,
      });
    }
    expect(
      definition.description,
      allOf([
        contains('output or exit status matters independently'),
        contains(
          '`git status` and `git diff` as separate calls in the same response',
        ),
        contains('inspect or approve each independently'),
        contains(
          'Keep setup, pipelines and scripts together when needed for one operation',
        ),
        contains('Separate committing from publishing'),
        contains('verify the commit before proposing a push'),
        contains(
          'Prefer direct arguments and workingDirectory when sufficient',
        ),
        isNot(contains('Chat processes calls')),
        contains('Prefer the default 120-second timeout'),
        contains(
          'expected workload or observed duration of comparable commands',
        ),
        contains('Allow reasonable headroom'),
        contains('timeoutSeconds up to 1800 seconds per invocation'),
        contains('previews show both ends of each stream'),
        contains('more room on failure than on success'),
        contains('For builds and tests, prefer this default'),
        contains('previewTailLines for the last lines of each stream'),
        contains('0 for status only'),
        contains('previewHeadLines for the first'),
        contains('the other defaults to zero'),
        contains('Avoid pipes or redirection solely to shorten the reply'),
        contains('Keep pipelines needed for the task'),
        contains('search_command_output'),
        contains('runId and toolInvocationId'),
        contains('without rerunning'),
      ]),
    );
  }

  group('activation and schema', () {
    test('activates independently with only the process facet', () async {
      final _ProcessFacet process = _ProcessFacet();
      final ExtensionRegistry extensions = ExtensionRegistry();
      final _Context context = _Context(process);

      expect(
        (await ModelToolComposer(
          extensions,
        ).materialize(context)).materialize().tools,
        isEmpty,
      );
      final ExtensionRegistration activation = const CommandToolsPlugin()
          .activate(extensions);
      addTearDown(activation.close);

      final MaterializedToolSet tools = (await ModelToolComposer(
        extensions,
      ).materialize(context)).materialize();

      expect(commandToolsPluginId.value, 'dev.adele.plugin.command-tools');
      expect(tools.tools, hasLength(1));
      expect(tools.tools.single.modelDefinition.alias, 'run_command');
      expect(
        tools.tools.single.definition.id.value,
        'dev.adele.plugin.command-tools.run-command',
      );
      expect(context.requestedServices, <Type>[
        AuthorizedEnvironmentProcessFacet,
      ]);
    });

    test('retirement makes the old exact-generation tool stale', () async {
      final _ProcessFacet process = _ProcessFacet();
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ExtensionRegistration activation = const CommandToolsPlugin()
          .activate(extensions);
      final MaterializedTool tool = await _materializedTool(
        extensions,
        process,
      );
      final Stream<ToolExecutionEvent> deferred = tool.executable.execute(
        await _canonical(tool, const <String, Object?>{'program': 'git'}),
        _executionContext(),
      );

      await activation.close();

      expect(
        tool.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      await expectLater(deferred, emitsError(isA<StaleToolBindingException>()));
      expect(process.executions, 0);
    });

    test('rejects a process facet authorized for another Session', () async {
      final _ProcessFacet process = _ProcessFacet(
        sessionId: SessionId('another-session'),
      );
      final ExtensionRegistry extensions = ExtensionRegistry();
      final ExtensionRegistration activation = const CommandToolsPlugin()
          .activate(extensions);
      addTearDown(activation.close);

      await expectLater(
        ModelToolComposer(extensions).materialize(_Context(process)),
        throwsStateError,
      );
      expect(process.executions, 0);
    });

    test('binding validation delegates to the exact process facet', () async {
      final _ProcessFacet process = _ProcessFacet();
      final MaterializedTool tool = await _tool(process);

      process.bindingFailure = const AuthorizedEnvironmentBindingStale('stale');
      expect(
        tool.executable.validateBinding,
        throwsA(isA<StaleToolBindingException>()),
      );
      process.bindingFailure = const AuthorizedEnvironmentBindingUnavailable(
        'offline',
      );
      expect(
        tool.executable.validateBinding,
        throwsA(isA<ToolBindingUnavailableException>()),
      );
      expect(process.executions, 0);
    });

    test('publishes the narrow direct-execution schema', () async {
      final MaterializedTool tool = await _tool(_ProcessFacet());
      final Map<String, Object?> schema = tool.modelDefinition.argumentsSchema;
      final Map<String, Object?> properties =
          schema['properties']! as Map<String, Object?>;

      expect(schema['type'], 'object');
      expect(schema['required'], <Object?>['program']);
      expect(schema['additionalProperties'], isFalse);
      expect(properties.keys, <String>[
        'program',
        'arguments',
        'workingDirectory',
        'timeoutSeconds',
        'previewHeadLines',
        'previewTailLines',
      ]);
      checkSharedDefinition(tool);
      expect(tool.modelDefinition.description, isNot(contains('shellCommand')));
      expect(properties.keys, isNot(contains('environmentId')));
      expect(properties.keys, isNot(contains('environmentVariables')));
      expect(properties['program'], <String, Object?>{
        'type': 'string',
        'minLength': 1,
      });
      expect(properties['arguments'], <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{'type': 'string'},
      });
      expect(properties['timeoutSeconds'], <String, Object?>{
        'type': 'integer',
        'minimum': 1,
        'maximum': 1800,
      });
      expect(tool.modelDefinition.description, contains('passed verbatim'));
      expect(
        tool.modelDefinition.description,
        contains('does not implicitly invoke a shell'),
      );
      expect(
        tool.modelDefinition.description,
        allOf([
          contains('Prefer an available dedicated'),
          contains('absent or unsuitable'),
          contains('tool completion alone does not prove'),
          contains('Do not use nohup, setsid, detached shells'),
          contains('redirected temporary log files'),
          contains('termination: timedOut'),
          contains('nonzero exit code is a process result'),
          contains(
            'Model-preview truncation is distinct from incomplete capture',
          ),
          contains('the user through Command Output'),
        ]),
      );
    });
  });

  group('argument validation', () {
    for (final command in [
      {'program': 'git'},
      {'shellCommand': 'git status | sort'},
    ]) {
      test(
        '${command.keys.single} validates preview counts before policy',
        () async {
          final process = _ProcessFacet();
          final shell = _ShellFacet();
          final tool = await _tool(process, shell: shell);
          final defaults = (await _canonical(tool, command)).snapshot;
          for (final field in ['previewHeadLines', 'previewTailLines']) {
            for (final count in [0, 5, 100]) {
              expect(
                (await _canonical(tool, {...command, field: count})).snapshot,
                {...defaults, field: count},
              );
            }
            for (final invalid in [null, true, false, '5', 5.0, 0.5, -1, 101]) {
              await expectLater(
                () => _canonical(tool, {...command, field: invalid}),
                throwsA(isA<ToolArgumentValidationException>()),
              );
            }
          }
          expect(process.requests, isEmpty);
          expect(shell.requests, isEmpty);
        },
      );
    }

    test('fills canonical defaults', () async {
      final MaterializedTool tool = await _tool(_ProcessFacet());

      expect(
        (await _canonical(tool, const <String, Object?>{
          'program': 'git',
        })).snapshot,
        <String, Object?>{
          'program': 'git',
          'arguments': <Object?>[],
          'workingDirectory': '',
          'timeoutSeconds': 120,
        },
      );
    });

    for (final timeoutSeconds in [1, 600, 601, 1800]) {
      test(
        'forwards explicit $timeoutSeconds-second foreground timeout',
        () async {
          final process = _ProcessFacet();
          final tool = await _tool(process);
          final observation = await _execute(tool, {
            'program': 'fixture',
            'timeoutSeconds': timeoutSeconds,
          });

          expect(
            observation.outcome.disposition,
            ToolOutcomeDisposition.success,
          );
          expect(
            observation.outcome.hostData['timeoutSeconds'],
            timeoutSeconds,
          );
          expect(process.requests.single.timeoutSeconds, timeoutSeconds);
        },
      );
    }

    test('preserves direct program and argument text exactly', () async {
      final MaterializedTool tool = await _tool(_ProcessFacet());
      const List<String> literalArguments = <String>[
        'two words',
        ';',
        r'$(touch nope)',
        '*',
        '"quoted"',
        "'single'",
        '',
      ];

      final CanonicalToolArguments canonical =
          await _canonical(tool, const <String, Object?>{
            'program': ' sh ',
            'arguments': literalArguments,
            'workingDirectory': 'packages/./foo',
            'timeoutSeconds': 7,
          });

      expect(canonical.snapshot['program'], ' sh ');
      expect(canonical.snapshot['arguments'], literalArguments);
      expect(canonical.snapshot['workingDirectory'], 'packages/foo');
      expect(canonical.snapshot['timeoutSeconds'], 7);
    });

    test(
      'an explicit shell executable remains an ordinary direct program',
      () async {
        final _ProcessFacet process = _ProcessFacet();
        final MaterializedTool tool = await _tool(process);
        const List<String> arguments = <String>[
          '-c',
          r'printf "%s" "$HOME" | cat',
        ];

        await _execute(tool, const <String, Object?>{
          'program': 'sh',
          'arguments': arguments,
        });

        expect(process.requests.single.program, 'sh');
        expect(process.requests.single.arguments, arguments);
      },
    );

    test('canonicalizes logical working directories lexically', () async {
      final MaterializedTool tool = await _tool(_ProcessFacet());

      for (final MapEntry<String, String> fixture in const <String, String>{
        '': '',
        '.': '',
        './packages//foo': 'packages/foo',
        'packages/./foo': 'packages/foo',
      }.entries) {
        expect(
          (await _canonical(tool, <String, Object?>{
            'program': 'git',
            'workingDirectory': fixture.key,
          })).snapshot['workingDirectory'],
          fixture.value,
        );
      }
      for (final String invalid in const <String>[
        '../foo',
        'packages/../foo',
        '/absolute',
      ]) {
        await expectLater(
          () => _canonical(tool, <String, Object?>{
            'program': 'git',
            'workingDirectory': invalid,
          }),
          throwsA(isA<ToolArgumentValidationException>()),
        );
      }
    });

    test('rejects malformed shapes and timeout bounds', () async {
      final process = _ProcessFacet();
      final MaterializedTool tool = await _tool(process);
      for (final Map<String, Object?> invalid in <Map<String, Object?>>[
        <String, Object?>{},
        <String, Object?>{'program': ''},
        <String, Object?>{'program': 4},
        <String, Object?>{'program': 'git', 'extra': true},
        <String, Object?>{'program': 'git', 'arguments': null},
        <String, Object?>{'program': 'git', 'arguments': 'diff'},
        <String, Object?>{
          'program': 'git',
          'arguments': <Object?>['diff', 4],
        },
        <String, Object?>{'program': 'git', 'workingDirectory': 4},
        <String, Object?>{'program': 'git', 'workingDirectory': null},
        <String, Object?>{'program': 'git', 'timeoutSeconds': 1.5},
        <String, Object?>{'program': 'git', 'timeoutSeconds': null},
        <String, Object?>{'program': 'git', 'timeoutSeconds': 0},
        <String, Object?>{'program': 'git', 'timeoutSeconds': 1801},
      ]) {
        await expectLater(
          () => _canonical(tool, invalid),
          throwsA(isA<ToolArgumentValidationException>()),
        );
      }
      expect(process.executions, 0);
    });

    test('rejects NUL and malformed UTF-16 before policy', () async {
      final MaterializedTool tool = await _tool(_ProcessFacet());
      final String malformed = String.fromCharCode(0xd800);
      for (final Map<String, Object?> invalid in <Map<String, Object?>>[
        <String, Object?>{'program': 'bad\u0000program'},
        <String, Object?>{
          'program': 'git',
          'arguments': <Object?>['bad\u0000argument'],
        },
        <String, Object?>{
          'program': 'git',
          'workingDirectory': 'bad\u0000directory',
        },
        <String, Object?>{'program': malformed},
        <String, Object?>{
          'program': 'git',
          'arguments': <Object?>[malformed],
        },
        <String, Object?>{'program': 'git', 'workingDirectory': malformed},
      ]) {
        await expectLater(
          () => _canonical(tool, invalid),
          throwsA(isA<ToolArgumentValidationException>()),
        );
      }
    });
  });

  group('shell semantics', () {
    test(
      'in-process opt-in and shared registration publish identical schemas',
      () async {
        final process = _ProcessFacet();
        final shell = _ShellFacet();
        final tool = await _tool(process, shell: shell);
        final registration = commandToolRegistration(
          process,
          shellProfile: shell.profile,
        );
        final schema = tool.modelDefinition.argumentsSchema;
        expect(tool.definition.id, runCommandToolId);
        expect(tool.modelDefinition.alias, 'run_command');
        expect(schema, registration.modelDefinition.argumentsSchema);
        expect(
          tool.modelDefinition.description,
          registration.modelDefinition.description,
        );
        expect(schema['type'], 'object');
        expect(schema['additionalProperties'], isFalse);
        for (final key in ['oneOf', 'anyOf', 'allOf', 'required']) {
          expect(schema, isNot(contains(key)));
        }
        final properties = schema['properties']! as Map<String, Object?>;
        expect(properties.keys, [
          'program',
          'shellCommand',
          'arguments',
          'workingDirectory',
          'timeoutSeconds',
          'previewHeadLines',
          'previewTailLines',
        ]);
        checkSharedDefinition(tool);
        expect(properties['shellCommand'], containsPair('maxLength', 16384));
        expect(
          (properties['shellCommand']! as Map)['description'],
          allOf([
            contains('shell features such as pipelines'),
            contains('Prefer program and arguments for ordinary commands'),
            contains('Mutually exclusive with program and arguments'),
          ]),
        );
        expect(
          tool.modelDefinition.description,
          allOf([
            contains('"/provider/custom-shell"'),
            contains('"custom-dialect"'),
            contains('Use this dialect for shellCommand'),
            contains('not necessarily POSIX'),
            contains('Shell text is passed verbatim'),
            contains('not inferred success for every pipeline component'),
            contains('exactly one of program or shellCommand'),
            contains('omit arguments entirely'),
            contains('passed verbatim'),
            contains('Prefer an available dedicated'),
            contains('timeoutSeconds up to 1800'),
            contains('search_command_output'),
            contains('Do not use nohup'),
          ]),
        );
        expect(shell.descriptions, 1);
        expect(shell.requests, isEmpty);
        expect(process.requests, isEmpty);
      },
    );

    test(
      'preserves raw shell script and canonical cwd/defaults without execution',
      () async {
        final process = _ProcessFacet();
        final shell = _ShellFacet();
        final tool = await _tool(process, shell: shell);
        const raw = '  printf "two words" | cat > out\n# comment\r\n  ';
        final canonical = await _canonical(tool, {
          'shellCommand': raw,
          'workingDirectory': './lib//./',
        });
        expect(canonical.snapshot, {
          'shellCommand': raw,
          'workingDirectory': 'lib',
          'timeoutSeconds': 120,
        });
        final description = await tool.executable.describe(
          canonical,
          _executionContext(),
        );
        expect(description.effects, {ToolEffect.processExecution});
        expect(description.uncertainty, EffectUncertainty.uncertain);
        expect(description.targets.single.scope, isNull);
        expect(
          description.targets.single.uri.toString(),
          'adele-environment:/environment-command/',
        );
        expect(description.summary, contains(r'\n# comment\r\n'));
        expect(description.summary, contains('profile "shell-profile"'));
        expect(process.executions, 0);
        expect(shell.requests, isEmpty);
      },
    );

    test('rejects shell validity matrix before effects', () async {
      final process = _ProcessFacet();
      final shell = _ShellFacet();
      final tool = await _tool(process, shell: shell);
      for (final invalid in <Map<String, Object?>>[
        {},
        {'shellCommand': null},
        {'shellCommand': 3},
        {'shellCommand': []},
        {'shellCommand': ''},
        {'shellCommand': ' \t\r\n'},
        {'shellCommand': 'x', 'program': 'git'},
        {'shellCommand': 'x', 'program': null},
        {'shellCommand': 'x', 'arguments': []},
        {'shellCommand': 'x', 'arguments': null},
        {
          'shellCommand': 'x',
          'arguments': ['ignored'],
        },
        {'shellCommand': 'x', 'extra': false},
        {'shellCommand': 'x', 'profileId': 'chosen'},
        {'shellCommand': 'x', 'environmentId': 'chosen'},
        {'shellCommand': 'bad\u0000text'},
        {'shellCommand': String.fromCharCode(0xd800)},
        {'shellCommand': String.fromCharCode(0xdc00)},
        {'shellCommand': 'x' * 16385},
        {'shellCommand': '\u{1f600}' * 8193},
        {'shellCommand': 'x', 'timeoutSeconds': 0},
        {'shellCommand': 'x', 'timeoutSeconds': 1801},
        {'shellCommand': 'x', 'timeoutSeconds': 1.0},
        {'shellCommand': 'x', 'timeoutSeconds': null},
        {'shellCommand': 'x', 'workingDirectory': null},
        {'shellCommand': 'x', 'workingDirectory': 1},
        {'shellCommand': 'x', 'workingDirectory': '../lib'},
        {'shellCommand': 'x', 'workingDirectory': '/lib'},
        {'shellCommand': 'x', 'workingDirectory': 'a/../lib'},
        {'shellCommand': 'x', 'workingDirectory': 'bad\u0000path'},
        {'shellCommand': 'x', 'workingDirectory': String.fromCharCode(0xd800)},
      ]) {
        await expectLater(
          () => _canonical(tool, invalid),
          throwsA(isA<ToolArgumentValidationException>()),
          reason: invalid.keys.join(','),
        );
      }
      for (final valid in ['x', 'x' * 16384, '\u{1f600}' * 8192, ' \nx\t ']) {
        expect(
          (await _canonical(tool, {
            'shellCommand': valid,
          })).snapshot['shellCommand'],
          valid,
        );
      }
      final direct = commandToolRegistration(process);
      expect(
        () => direct.executable.validateAndNormalize({'shellCommand': 'x'}),
        throwsA(isA<ToolArgumentValidationException>()),
      );
      expect(shell.requests, isEmpty);
      expect(process.executions, 0);
    });

    test(
      'approval summary is bounded ASCII with exact script only in arguments',
      () async {
        final shell = _ShellFacet(
          profile: EnvironmentShellProfile(
            profileId: 'p' * 256,
            interpreter: '/shell/\u202e${'z' * 4000}',
            dialect: 'custom',
          ),
        );
        final tool = await _tool(_ProcessFacet(), shell: shell);
        final raw = 'first\n\u001b[31m\u202e\u0085\u2028${'a' * 16360}';
        final canonical = await _canonical(tool, {
          'shellCommand': raw,
          'workingDirectory': 'a\u202e${'b' * 1000}',
        });
        final description = await tool.executable.describe(
          canonical,
          _executionContext(),
        );
        expect(canonical.snapshot['shellCommand'], raw);
        expect(description.summary.length, lessThan(3200));
        expect(
          description.summary.codeUnits.every(
            (unit) => unit >= 0x20 && unit <= 0x7e,
          ),
          isTrue,
        );
        expect(
          description.summary,
          allOf(
            contains(r'\n'),
            contains(r'\u001b'),
            contains(r'\u202e'),
            contains('(truncated)'),
            contains('full script'),
          ),
        );
        expect(description.summary, isNot(contains(raw)));
        expect(shell.requests, isEmpty);
      },
    );

    test(
      'only explicit shell_unavailable discovery retains direct-only support',
      () async {
        final shell = _ShellFacet()
          ..descriptionFailure = const EnvironmentFailure(
            code: 'shell_unavailable',
            message: 'No selection.',
            details: {},
          );
        final tool = await _tool(_ProcessFacet(), shell: shell);
        expect(tool.modelDefinition.argumentsSchema['required'], ['program']);
        expect(
          (tool.modelDefinition.argumentsSchema['properties']! as Map),
          isNot(contains('shellCommand')),
        );
        expect(
          (await _execute(tool, {'program': 'fixture'})).outcome.disposition,
          ToolOutcomeDisposition.success,
        );
        expect(shell.requests, isEmpty);
      },
    );

    for (final failure in <Object>[
      const EnvironmentFailure(
        code: 'shell_profile_changed',
        message: 'Changed.',
        details: {},
      ),
      const AuthorizedEnvironmentBindingStale('stale'),
      const AuthorizedEnvironmentBindingUnavailable('offline'),
      StateError('transport failure'),
    ]) {
      test(
        'does not hide ${failure.runtimeType} during shell discovery',
        () async {
          final shell = _ShellFacet()..descriptionFailure = failure;
          await expectLater(
            _tool(_ProcessFacet(), shell: shell),
            throwsA(same(failure)),
          );
          expect(shell.requests, isEmpty);
        },
      );
    }

    test(
      'requires coherent Session and Environment shell identities',
      () async {
        for (final shell in [
          _ShellFacet(sessionId: SessionId('another-session')),
          _ShellFacet(environmentId: EnvironmentId('another-environment')),
        ]) {
          await expectLater(
            _tool(_ProcessFacet(), shell: shell),
            throwsStateError,
          );
          expect(
            () => commandToolRegistration(
              _ProcessFacet(),
              shell: shell,
              shellProfile: shell.profile,
            ),
            throwsArgumentError,
          );
          expect(shell.descriptions, 0);
          expect(shell.requests, isEmpty);
        }
      },
    );

    test(
      'checks binding after discovery and retains exact shell facet',
      () async {
        final shell = _ShellFacet();
        final tool = await _tool(_ProcessFacet(), shell: shell);
        shell.bindingFailure = const AuthorizedEnvironmentBindingStale('stale');
        expect(
          tool.executable.validateBinding,
          throwsA(isA<StaleToolBindingException>()),
        );
        shell.bindingFailure = const AuthorizedEnvironmentBindingUnavailable(
          'offline',
        );
        expect(
          tool.executable.validateBinding,
          throwsA(isA<ToolBindingUnavailableException>()),
        );
        final retiring = _ShellFacet();
        retiring.afterDescribe = () {
          retiring.bindingFailure = const AuthorizedEnvironmentBindingStale(
            'retired during discovery',
          );
        };
        await expectLater(
          _tool(_ProcessFacet(), shell: retiring),
          throwsA(isA<AuthorizedEnvironmentBindingStale>()),
        );
        expect(shell.requests, isEmpty);
      },
    );

    test('opted-in context does not hide missing shell services', () async {
      final extensions = ExtensionRegistry();
      final activation = const CommandToolsPlugin(
        enableShell: true,
      ).activate(extensions);
      addTearDown(activation.close);
      final process = _ProcessFacet();
      await expectLater(
        ModelToolComposer(extensions).materialize(_Context(process)),
        throwsStateError,
      );
      expect(process.executions, 0);
    });

    test(
      'shell support does not change direct argv or host metadata',
      () async {
        final process = _ProcessFacet();
        final shell = _ShellFacet();
        final tool = await _tool(process, shell: shell);
        final outcome = (await _execute(tool, {
          'program': 'sh',
          'arguments': ['-c', 'printf "%s" "\$HOME" | cat'],
        })).outcome;
        expect(process.requests.single.program, 'sh');
        expect(process.requests.single.arguments, [
          '-c',
          'printf "%s" "\$HOME" | cat',
        ]);
        expect(outcome.hostData, isNot(contains('executionForm')));
        expect(outcome.hostData, isNot(contains('shellProfile')));
        expect(outcome.hostData, isNot(contains('shellCommand')));
        expect(shell.requests, isEmpty);
      },
    );
  });

  group('effect description', () {
    test(
      'targets the whole Environment with uncertain process execution',
      () async {
        final _ProcessFacet process = _ProcessFacet();
        final MaterializedTool tool = await _tool(process);
        final CanonicalToolArguments canonical = await _canonical(
          tool,
          const <String, Object?>{
            'program': 'git',
            'arguments': <Object?>['diff', '--check'],
            'workingDirectory': './packages//foo',
            'timeoutSeconds': 30,
          },
        );

        final EffectDescription description = await tool.executable.describe(
          canonical,
          _executionContext(),
        );

        expect(description.effects, <ToolEffect>{ToolEffect.processExecution});
        expect(description.uncertainty, EffectUncertainty.uncertain);
        expect(description.targets.single.scope, isNull);
        expect(
          description.targets.single.uri.toString(),
          'adele-environment:/environment-command/',
        );
        expect(
          description.summary,
          'Run program "git" with arguments ["diff","--check"] from '
          'Environment directory "packages/foo" with a 30-second timeout.',
        );
      },
    );

    test('rejects a Session mismatch without process execution', () async {
      final _ProcessFacet process = _ProcessFacet();
      final MaterializedTool tool = await _tool(process);

      await expectLater(
        tool.executable.describe(
          await _canonical(tool, const <String, Object?>{'program': 'git'}),
          ToolExecutionContext(
            runId: RunId('run-command'),
            sessionId: SessionId('another-session'),
            toolInvocationId: 'tool-command',
          ),
        ),
        throwsA(isA<Exception>()),
      );
      expect(process.executions, 0);
    });
  });

  group('process projection', () {
    test(
      'projects ordered stdout and stderr including whitespace and NUL',
      () async {
        final _ProcessFacet process = _ProcessFacet(
          events: () => Stream<EnvironmentProcessEvent>.fromIterable(
            <EnvironmentProcessEvent>[
              _output(EnvironmentProcessOutputStream.stdout, '\n'),
              _output(EnvironmentProcessOutputStream.stderr, ' '),
              _output(EnvironmentProcessOutputStream.stdout, '\u0000'),
              _output(EnvironmentProcessOutputStream.stderr, 'last'),
              _completed(exitCode: 0),
            ],
          ),
        );
        final MaterializedTool tool = await _tool(process);

        final ToolExecutionObservation observation = await _execute(
          tool,
          const <String, Object?>{'program': 'fixture'},
        );

        expect(observation.progress, isEmpty);
        expect(observation.outcome.hostData['captureState'], 'complete');
        expect(observation.outcome.disposition, ToolOutcomeDisposition.success);
        expect(
          observation.outcome.effectCertainty,
          EffectCertainty.knownOccurred,
        );
        expect(observation.outcome.hostData['stdout'], '\n\u0000');
        expect(observation.outcome.hostData['stderr'], ' last');
      },
    );

    for (final int exitCode in <int>[0, 17]) {
      test('exit code $exitCode is a successful command result', () async {
        final _ProcessFacet process = _ProcessFacet(
          events: () => Stream<EnvironmentProcessEvent>.value(
            _completed(exitCode: exitCode),
          ),
        );
        final MaterializedTool tool = await _tool(process);
        final ToolExecutionObservation observation = await _execute(
          tool,
          const <String, Object?>{
            'program': 'git',
            'arguments': <Object?>['diff', '--check'],
          },
        );

        expect(observation.outcome.disposition, ToolOutcomeDisposition.success);
        expect(
          observation.outcome.effectCertainty,
          EffectCertainty.knownOccurred,
        );
        expect(observation.outcome.hostData['termination'], 'exited');
        expect(observation.outcome.hostData['exitCode'], exitCode);
        expect(
          observation.outcome.modelContent,
          contains('Exit code: $exitCode'),
        );
        expect(
          observation.outcome.modelContent,
          contains('Preview: stdout empty, stderr empty'),
        );
        expect(process.requests.single.timeoutSeconds, 120);
      });
    }

    test('timeout retains partial output as a successful result', () async {
      final _ProcessFacet process = _ProcessFacet(
        events: () => Stream<EnvironmentProcessEvent>.fromIterable(
          <EnvironmentProcessEvent>[
            _output(EnvironmentProcessOutputStream.stdout, 'partial out'),
            _output(EnvironmentProcessOutputStream.stderr, 'partial err'),
            _completed(termination: EnvironmentProcessTermination.timedOut),
          ],
        ),
      );
      final MaterializedTool tool = await _tool(process);

      final ToolOutcome outcome = (await _execute(tool, const <String, Object?>{
        'program': 'slow',
      })).outcome;

      expect(outcome.disposition, ToolOutcomeDisposition.success);
      expect(outcome.effectCertainty, EffectCertainty.knownOccurred);
      expect(outcome.hostData['termination'], 'timedOut');
      expect(outcome.hostData['exitCode'], isNull);
      expect(outcome.hostData['stdout'], 'partial out');
      expect(outcome.hostData['stderr'], 'partial err');
      expect(outcome.hostData['stderrTruncated'], isFalse);
      expect(outcome.hostData['captureState'], 'complete');
      expect(outcome.modelContent, contains('Termination: timedOut'));
      expect(outcome.modelContent, contains('did not complete normally'));
      expect(outcome.modelContent, contains('Capture: complete'));
      expect(outcome.modelContent, contains('Exit code: <not applicable>'));
      expect(outcome.modelContent, contains('partial out'));
    });

    test(
      'terminal output uses deterministic independent head and tail bounds',
      () async {
        final String head = List<String>.filled(4 * 1024, 'H').join();
        final String middle = List<String>.filled(2048, 'M').join();
        final String tail = List<String>.filled(4 * 1024, 'T').join();
        final String stderrText = List<String>.filled(1024, 'E').join();
        final _ProcessFacet process = _ProcessFacet(
          events: () => Stream<EnvironmentProcessEvent>.fromIterable(
            <EnvironmentProcessEvent>[
              _output(EnvironmentProcessOutputStream.stdout, head),
              _output(EnvironmentProcessOutputStream.stdout, middle),
              _output(EnvironmentProcessOutputStream.stdout, tail),
              _output(EnvironmentProcessOutputStream.stderr, stderrText),
              _completed(exitCode: 0),
            ],
          ),
        );
        final storage = CommandTestStorage();
        final transcripts = CommandTranscriptStore(storage);
        addTearDown(() async {
          await transcripts.close();
          storage.close();
        });
        final MaterializedTool tool = await _tool(
          process,
          transcripts: transcripts,
        );

        final observation = await _execute(tool, const <String, Object?>{
          'program': 'verbose',
        });
        final outcome = observation.outcome;

        expect(observation.progress, isEmpty);
        expect(outcome.hostData['captureState'], 'complete');
        expect(maximumRetainedCommandOutputCharacters, 8192);
        expect(outcome.hostData['stdout'], '$head$tail');
        expect((outcome.hostData['stdout']! as String).length, 8192);
        expect(outcome.hostData['stderr'], stderrText);
        expect(outcome.hostData['stdoutTruncated'], isTrue);
        expect(outcome.hostData['stderrTruncated'], isFalse);
        expect(outcome.modelContent, isNot(contains(middle)));
        expect(outcome.modelContent, contains('stdout shortened'));
        expect(outcome.modelContent, contains('stderr full'));
        expect(outcome.modelContent, contains('Capture: complete'));
        expect(
          outcome.modelContent,
          endsWith(
            'STDOUT:\n${'H' * 1024}\n[... 8192 UTF-16 code units omitted ...]\n'
            '${'T' * 1024}\nSTDERR:\n$stderrText',
          ),
        );
        expect(process.executions, 1);
        final page = await transcripts.readAfter(
          'session-command',
          'run-command',
          'tool-command',
          0,
          16,
          65536,
        );
        expect(page.state.state, 'complete');
        expect(
          page.chunks
              .where((chunk) => chunk.stream == 'stdout')
              .map((chunk) => chunk.text)
              .join(),
          '$head$middle$tail',
        );
        expect(
          page.chunks
              .where((chunk) => chunk.stream == 'stderr')
              .map((chunk) => chunk.text)
              .join(),
          stderrText,
        );
      },
    );

    test('retention keeps valid Unicode at the head-tail boundary', () async {
      final String prefix = List<String>.filled(4 * 1024 - 1, 'H').join();
      final String suffix = List<String>.filled(4 * 1024 - 1, 'T').join();
      final String exactLimit = '$prefix\u{1f600}$suffix';
      final _ProcessFacet process = _ProcessFacet(
        events: () => Stream<EnvironmentProcessEvent>.fromIterable(
          <EnvironmentProcessEvent>[
            _output(EnvironmentProcessOutputStream.stdout, prefix),
            _output(EnvironmentProcessOutputStream.stdout, '\u{1f600}'),
            _output(EnvironmentProcessOutputStream.stdout, suffix),
            _completed(exitCode: 0),
          ],
        ),
      );

      final ToolOutcome outcome = (await _execute(
        await _tool(process),
        const <String, Object?>{'program': 'unicode'},
      )).outcome;

      expect(exactLimit.length, maximumRetainedCommandOutputCharacters);
      expect(outcome.hostData['stdout'], exactLimit);
      expect(outcome.hostData['stdoutTruncated'], isFalse);
    });

    for (final (stdoutExtra, stderrExtra) in [(0, 0), (1, 0), (0, 1), (1, 1)]) {
      test(
        'independent preview limits with excess $stdoutExtra/$stderrExtra',
        () async {
          final stdoutHead = 'H' * 4096;
          final stdoutTail = 'T' * 4096;
          final stderrHead = 'E' * 4096;
          final stderrTail = 'R' * 4096;
          final process = _ProcessFacet(
            events: () => Stream.fromIterable([
              _output(
                EnvironmentProcessOutputStream.stdout,
                '$stdoutHead${'M' * stdoutExtra}$stdoutTail',
              ),
              _output(
                EnvironmentProcessOutputStream.stderr,
                '$stderrHead${'M' * stderrExtra}$stderrTail',
              ),
              _completed(),
            ]),
          );
          final outcome = (await _execute(await _tool(process), {
            'program': 'verbose',
          })).outcome;
          expect(outcome.hostData['stdout'], '$stdoutHead$stdoutTail');
          expect(outcome.hostData['stderr'], '$stderrHead$stderrTail');
          expect(outcome.hostData['stdoutTruncated'], stdoutExtra > 0);
          expect(outcome.hostData['stderrTruncated'], stderrExtra > 0);
          expect(outcome.hostData['captureState'], 'complete');
        },
      );
    }

    for (final chunked in [false, true]) {
      test(
        'truncated Unicode boundaries remain safe (chunked: $chunked)',
        () async {
          final head = 'H' * 4095;
          final tail = 'T' * 4096;
          final chunks = [head, '\u{1f600}', 'M' * 16, '\u{1f600}', tail];
          final process = _ProcessFacet(
            events: () => Stream.fromIterable([
              for (final text in chunked ? chunks : [chunks.join()])
                _output(EnvironmentProcessOutputStream.stdout, text),
              _completed(),
            ]),
          );
          final outcome = (await _execute(await _tool(process), {
            'program': 'unicode',
          })).outcome;
          expect(outcome.hostData['stdout'], '$head$tail');
          expect(outcome.hostData['stdoutTruncated'], isTrue);
          expect(outcome.hostData['stderrTruncated'], isFalse);
          expect(outcome.hostData['captureState'], 'complete');
        },
      );
    }

    test('returns complete structured host data', () async {
      final _ProcessFacet process = _ProcessFacet();
      final MaterializedTool tool = await _tool(process);

      final ToolOutcome outcome = (await _execute(tool, const <String, Object?>{
        'program': 'git',
        'arguments': <Object?>['status', '--short'],
        'workingDirectory': './packages//foo',
        'timeoutSeconds': 9,
      })).outcome;

      expect(
        outcome.hostData,
        containsPair('environmentId', 'environment-command'),
      );
      expect(outcome.hostData, containsPair('program', 'git'));
      expect(outcome.hostData['arguments'], <Object?>['status', '--short']);
      expect(
        outcome.hostData,
        containsPair('workingDirectory', 'packages/foo'),
      );
      expect(outcome.hostData, containsPair('timeoutSeconds', 9));
      expect(outcome.hostData, containsPair('termination', 'exited'));
      expect(outcome.hostData, containsPair('exitCode', 0));
      expect(outcome.hostData, containsPair('captureState', 'complete'));
      expect(outcome.hostData, containsPair('runId', 'run-command'));
      expect(
        outcome.hostData,
        containsPair('toolInvocationId', 'tool-command'),
      );
      expect(_modelCaptureReference(outcome), {
        'runId': 'run-command',
        'toolInvocationId': 'tool-command',
      });
      expect(outcome.hostData, containsPair('stdout', ''));
      expect(outcome.hostData, containsPair('stderr', ''));
      expect(process.requests.single.program, 'git');
      expect(process.requests.single.arguments, <String>['status', '--short']);
      expect(process.requests.single.relativeWorkingDirectory, 'packages/foo');
    });
  });

  group('model previews', () {
    const out = EnvironmentProcessOutputStream.stdout;
    const err = EnvironmentProcessOutputStream.stderr;

    Future<ToolOutcome> preview(
      List<EnvironmentProcessEvent> events, {
      int? head,
      int? tail,
    }) async {
      final process = _ProcessFacet(events: () => Stream.fromIterable(events));
      final observation = await _execute(await _tool(process), {
        'program': 'fixture',
        'previewHeadLines': ?head,
        'previewTailLines': ?tail,
      });
      expect(process.executions, 1);
      expect(observation.progress, isEmpty);
      return observation.outcome;
    }

    test(
      'split CRLF, blank lines, progress and final lines are per stream',
      () async {
        final events = [
          _output(out, 'fixture\r'),
          _output(err, 'old\rstep'),
          _output(out, '\n\nother\rlast'),
          _output(err, '\rnow\r'),
          _output(err, '\n'),
          _completed(exitCode: 23),
        ];
        final first = await preview(events, head: 2);
        expect(
          first.modelContent,
          endsWith(
            'stdout shortened: 10 UTF-16 code units omitted, '
            'stderr shortened: 5 UTF-16 code units omitted\n'
            'STDOUT:\nfixture\r\n\n\nSTDERR:\nold\rstep\r',
          ),
        );
        final last = await preview(events, tail: 1);
        expect(
          last.modelContent,
          endsWith(
            'stdout shortened: 16 UTF-16 code units omitted, '
            'stderr shortened: 9 UTF-16 code units omitted\n'
            'STDOUT:\nlast\nSTDERR:\nnow\r\n',
          ),
        );
        final both = await preview(events, head: 1, tail: 1);
        expect(
          both.modelContent,
          endsWith(
            'STDOUT:\nfixture\r\n\n[... 7 UTF-16 code units omitted ...]\nlast\n'
            'STDERR:\nold\r\n[... 5 UTF-16 code units omitted ...]\nnow\r\n',
          ),
        );
        final overlap = await preview(events, head: 2, tail: 2);
        expect(
          overlap.modelContent,
          endsWith(
            'stdout full, stderr full\n'
            'STDOUT:\nfixture\r\n\nother\rlast\nSTDERR:\nold\rstep\rnow\r\n',
          ),
        );
        expect(overlap.hostData, first.hostData);
        expect(last.hostData, first.hostData);
      },
    );

    test('a single omitted line break counts as one code unit', () async {
      final result = await preview(
        [_output(out, 'first\n\nlast'), _completed()],
        head: 1,
        tail: 1,
      );
      expect(
        result.modelContent,
        endsWith(
          'STDOUT:\nfirst\n\n[... 1 UTF-16 code unit omitted ...]\nlast',
        ),
      );
    });

    test(
      'compact exit zero preserves exact fits and scalar boundaries',
      () async {
        final exact = 'a' * 2048;
        final prefix = 'b' * 1023;
        final suffix = 'c' * 1023;
        final text = '$prefix\u{1f600}hidden\u{1f600}$suffix';
        final result = await preview([
          _output(out, exact),
          _output(err, text),
          _completed(),
        ]);
        expect(
          result.modelContent,
          endsWith(
            'STDOUT:\n$exact\nSTDERR:\n$prefix\n[... 10 UTF-16 code units omitted ...]\n$suffix',
          ),
        );
        expect(result.hostData['stderr'], text);
        expect(result.hostData['stderrTruncated'], isFalse);
      },
    );

    test(
      'a single line spanning the retention gap never joins or crosses it',
      () async {
        final prefix = 'a' * 4095;
        final suffix = 'b' * 4096;
        final events = [
          _output(out, '$prefix\u{1f600}hidden\u{1f600}$suffix'),
          _completed(),
        ];
        for (final (head, tail, expected) in [
          (1, 0, prefix),
          (0, 1, suffix),
          (
            100,
            100,
            '$prefix\n[... 10 UTF-16 code units omitted ...]\n$suffix',
          ),
        ]) {
          final result = await preview(events, head: head, tail: tail);
          expect(result.modelContent, contains('clipped'));
          expect(result.modelContent, endsWith('STDOUT:\n$expected'));
          expect(result.hostData['stdout'], '$prefix$suffix');
          expect(result.hostData['stdoutTruncated'], isTrue);
        }
      },
    );

    test('timeout keeps diagnostics unless explicitly reduced', () async {
      final text = '${'wait\n' * 1500}done';
      final events = [
        _output(out, text),
        _completed(termination: EnvironmentProcessTermination.timedOut),
      ];
      final full = await preview(events);
      expect(full.modelContent, endsWith(text));
      final reduced = await preview(events, tail: 1);
      expect(reduced.modelContent, endsWith('STDOUT:\ndone'));
      final status = await preview(events, head: 0);
      expect(
        status.modelContent,
        startsWith(
          'Termination: timedOut\nExit code: <not applicable>\nCapture: complete\n',
        ),
      );
      expect(
        status.modelContent,
        endsWith('Preview: stdout omitted, stderr empty'),
      );
      expect(status.modelContent, isNot(contains('wait')));
      expect(status.hostData, full.hostData);
    });

    for (final code in [0, 23]) {
      test('exit $code: five lines and status reduce only the reply', () async {
        const line = '0123456789\n';
        final events = [
          for (var i = 0; i < 4; i++) ...[
            _output(out, line * 1000),
            _output(err, line * 1000),
          ],
          _completed(exitCode: code),
        ];
        final normal = await preview(events);
        final five = await preview(events, tail: 5);
        final status = await preview(events, tail: 0);
        expect(
          five.modelContent,
          endsWith(
            'stdout shortened: 43945 UTF-16 code units omitted, '
            'stderr shortened: 43945 UTF-16 code units omitted\n'
            'STDOUT:\n${line * 5}\nSTDERR:\n${line * 5}',
          ),
        );
        final reference = jsonEncode(_modelCaptureReference(status));
        expect(
          status.modelContent,
          'Termination: exited\nExit code: $code\nCapture: complete\n'
          'Retained command output: $reference\nPreview: stdout omitted, stderr omitted',
        );
        expect(
          status.modelContent.length,
          lessThanOrEqualTo(256 + reference.length),
        );
        expect(status.modelContent.length, lessThan(five.modelContent.length));
        expect(five.modelContent.length, lessThan(normal.modelContent.length));
        expect(status.hostData, normal.hostData);
        expect(five.hostData, normal.hostData);
      });
    }
  });

  group('stream failures', () {
    test(
      'bounds only the provider excerpt, retaining known facts and diagnostics',
      () async {
        final message = '${'e' * 511}\u{1f600}${'private detail' * 5000}';
        final outcome = await _failureOutcome(
          EnvironmentFailure(
            code: 'failed',
            message: message,
            details: const {'termination': 'exited', 'exitCode': 0},
          ),
        );
        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(
          outcome.modelContent,
          startsWith('Termination: exited\nExit code: 0\nCapture: incomplete'),
        );
        expect(outcome.modelContent, contains('${'e' * 511} [clipped]'));
        expect(outcome.modelContent.length, lessThan(1024));
        expect(outcome.hostDiagnostic, contains(message));
        expect(outcome.hostData['message'], message);
      },
    );

    test(
      'provider truncation is incomplete capture, not a successful preview',
      () async {
        final process = _ProcessFacet(
          events: () => Stream.fromIterable([
            _output(EnvironmentProcessOutputStream.stdout, 'delivered'),
            _completed(exitCode: 17, stdoutTruncated: true),
          ]),
        );
        final observation = await _execute(await _tool(process), {
          'program': 'fixture',
        });
        expect(observation.progress, isEmpty);
        expect(observation.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(observation.outcome.effectCertainty, EffectCertainty.uncertain);
        expect(observation.outcome.failureKind, ToolFailureKind.infrastructure);
        expect(observation.outcome.hostData['captureState'], 'failed');
        expect(observation.outcome.hostData['termination'], 'exited');
        expect(observation.outcome.hostData['exitCode'], 17);
        expect(observation.outcome.hostData['stdoutTruncated'], isTrue);
        expect(observation.outcome.hostData['stderrTruncated'], isFalse);
        expect(
          observation.outcome.modelContent,
          allOf(
            contains('Capture: incomplete'),
            contains('STDOUT:\ndelivered'),
            contains('Exit code: 17'),
            contains('Preview of observed output: stdout full'),
          ),
        );
        expect(
          observation.outcome.modelContent,
          isNot(contains('Capture: complete')),
        );
      },
    );

    test(
      'maps Environment failures with uncertain effects and diagnostics',
      () async {
        const EnvironmentFailure failure = EnvironmentFailure(
          code: 'process_failed',
          message: 'Provider process failed.',
          details: <String, Object?>{'phase': 'stream'},
        );
        final ToolOutcome outcome = await _failureOutcome(failure);

        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.failureKind, ToolFailureKind.domain);
        expect(outcome.effectCertainty, EffectCertainty.uncertain);
        expect(outcome.hostData['stdout'], 'before failure');
        expect(outcome.hostData['code'], 'process_failed');
        expect(outcome.hostData['message'], 'Provider process failed.');
        expect(outcome.hostData['details'], <String, Object?>{
          'phase': 'stream',
        });
        expect(outcome.hostDiagnostic, contains('Provider process failed.'));
      },
    );

    for (final ({Object error, ToolFailureKind kind}) fixture
        in <({Object error, ToolFailureKind kind})>[
          (
            error: const AuthorizedEnvironmentBindingStale('stale'),
            kind: ToolFailureKind.staleBinding,
          ),
          (
            error: const AuthorizedEnvironmentBindingUnavailable('offline'),
            kind: ToolFailureKind.infrastructure,
          ),
          (
            error: StateError('transport'),
            kind: ToolFailureKind.infrastructure,
          ),
        ]) {
      test(
        'maps ${fixture.error.runtimeType} after output conservatively',
        () async {
          final ToolOutcome outcome = await _failureOutcome(fixture.error);

          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.failureKind, fixture.kind);
          expect(outcome.effectCertainty, EffectCertainty.uncertain);
          expect(outcome.hostData['stdout'], 'before failure');
        },
      );
    }

    test(
      'requires completion and does not manufacture a command result',
      () async {
        final _ProcessFacet process = _ProcessFacet(
          events: () => Stream<EnvironmentProcessEvent>.value(
            _output(EnvironmentProcessOutputStream.stdout, 'only output'),
          ),
        );
        final ToolOutcome outcome = (await _execute(
          await _tool(process),
          const <String, Object?>{'program': 'fixture'},
        )).outcome;

        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.failureKind, ToolFailureKind.infrastructure);
        expect(outcome.effectCertainty, EffectCertainty.uncertain);
        expect(outcome.hostData, isNot(contains('termination')));
        expect(outcome.hostData, isNot(contains('exitCode')));
      },
    );

    test(
      'rejects events after completion without projecting later output',
      () async {
        final _ProcessFacet process = _ProcessFacet(
          events: () => Stream<EnvironmentProcessEvent>.fromIterable(
            <EnvironmentProcessEvent>[
              _output(EnvironmentProcessOutputStream.stdout, 'before'),
              _completed(exitCode: 0),
              _output(EnvironmentProcessOutputStream.stderr, 'after'),
            ],
          ),
        );
        final ToolExecutionObservation observation = await _execute(
          await _tool(process),
          const <String, Object?>{'program': 'fixture'},
        );

        expect(observation.progress, isEmpty);
        expect(observation.outcome.hostData['stdout'], 'before');
        expect(observation.outcome.hostData['stderr'], '');
        expect(observation.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(observation.outcome.failureKind, ToolFailureKind.infrastructure);
        expect(observation.outcome.effectCertainty, EffectCertainty.uncertain);
      },
    );

    test('requires exactly one completion event', () async {
      final _ProcessFacet process = _ProcessFacet(
        events: () => Stream<EnvironmentProcessEvent>.fromIterable(
          <EnvironmentProcessEvent>[
            _completed(exitCode: 0),
            _completed(exitCode: 0),
          ],
        ),
      );
      final ToolOutcome outcome = (await _execute(
        await _tool(process),
        const <String, Object?>{'program': 'fixture'},
      )).outcome;

      expect(outcome.disposition, ToolOutcomeDisposition.failure);
      expect(outcome.failureKind, ToolFailureKind.infrastructure);
      expect(outcome.effectCertainty, EffectCertainty.uncertain);
    });
  });

  group('policy gate', () {
    late CommandTestStorage storage;
    late CommandTranscriptStore transcripts;
    setUp(() {
      storage = CommandTestStorage();
      transcripts = CommandTranscriptStore(storage);
    });
    tearDown(() async {
      await transcripts.close();
      storage.close();
    });

    for (final useShell in [false, true]) {
      test(
        'allow preserves request and effects for long ${useShell ? 'script' : 'argv'}',
        () async {
          final text = 'x' * 16384;
          final command = {
            if (useShell)
              'shellCommand': text
            else ...{
              'program': 'fixture',
              'arguments': [text, '|'],
            },
            'workingDirectory': './src',
            'timeoutSeconds': 900,
          };
          Stream<EnvironmentProcessEvent> events() => Stream.fromIterable([
            _output(EnvironmentProcessOutputStream.stdout, text),
            _output(EnvironmentProcessOutputStream.stderr, text),
            _completed(exitCode: 23),
          ]);
          final process = _ProcessFacet(events: events);
          final shell = _ShellFacet(events: events);
          final tool = await _tool(
            process,
            transcripts: transcripts,
            shell: shell,
          );
          final baseline = await tool.executable.describe(
            await _canonical(tool, command),
            _executionContext(),
          );
          final invocation = await _resolveInvocation(tool, {
            ...command,
            'previewHeadLines': 0,
            'previewTailLines': 0,
          });
          final allowed =
              await const ToolPolicyGate().evaluate(
                    invocation: invocation,
                    policy: const _DecisionPolicy(ToolPolicyDecision.allow),
                    interruptionId: RunInterruptionId('unused'),
                  )
                  as ToolExecutionAllowed;
          expect(allowed.effects.summary, baseline.summary);
          expect(allowed.effects.effects, {ToolEffect.processExecution});
          expect(
            allowed.effects.targets.single.uri,
            baseline.targets.single.uri,
          );
          expect(allowed.effects.targets.single.scope, isNull);
          expect(allowed.effects.uncertainty, EffectUncertainty.uncertain);
          expect(storage.schemaChecks, 0);
          expect(process.requests, isEmpty);
          expect(shell.requests, isEmpty);
          final run = AgentRun(
            id: invocation.context.runId,
            sessionId: invocation.context.sessionId,
          )..start();
          final observation = await collectToolExecution(
            run.startToolExecution(allowed).events(),
          );
          final outcome = observation.outcome;
          expect(
            outcome.modelContent.length,
            lessThanOrEqualTo(
              256 + jsonEncode(_modelCaptureReference(outcome)).length,
            ),
          );
          expect(
            outcome.modelContent,
            endsWith('Preview: stdout omitted, stderr omitted'),
          );
          expect(outcome.hostData['stdout'], 'x' * 8192);
          expect(outcome.hostData['stderr'], 'x' * 8192);
          expect(outcome.hostData['timeoutSeconds'], 900);
          expect(outcome.hostData['workingDirectory'], 'src');
          expect(outcome.hostData, isNot(contains('previewHeadLines')));
          expect(outcome.hostData, isNot(contains('previewTailLines')));
          if (useShell) {
            expect(process.requests, isEmpty);
            final request = shell.requests.single;
            expect(request.command, text);
            expect(request.expectedProfileId, shell.profile.profileId);
            expect(request.timeoutSeconds, 900);
            expect(request.relativeWorkingDirectory, 'src');
          } else {
            expect(shell.requests, isEmpty);
            final request = process.requests.single;
            expect(request.program, 'fixture');
            expect(request.arguments, [text, '|']);
            expect(request.timeoutSeconds, 900);
            expect(request.relativeWorkingDirectory, 'src');
          }
        },
      );
    }

    test(
      'ask delays the exact command until approval and executes once',
      () async {
        final _ProcessFacet process = _ProcessFacet();
        final MaterializedTool tool = await _tool(
          process,
          transcripts: transcripts,
        );
        final ToolInvocation invocation = await _resolveInvocation(
          tool,
          const <String, Object?>{'program': 'git', 'previewTailLines': 0},
        );
        final ToolApprovalRequired required =
            await const ToolPolicyGate().evaluate(
                  invocation: invocation,
                  policy: const _DecisionPolicy(ToolPolicyDecision.ask),
                  interruptionId: RunInterruptionId('command-approval'),
                )
                as ToolApprovalRequired;
        final AgentRun run = AgentRun(
          id: RunId('run-command'),
          sessionId: SessionId('session-command'),
        )..start();

        run.interrupt(required.interruption);
        expect(run.state, RunState.waiting);
        expect(process.executions, 0);
        expect(storage.schemaChecks, 0);
        expect(storage.transactions, 0);
        expect(required.invocation, same(invocation));
        expect(required.effects.effects, <ToolEffect>{
          ToolEffect.processExecution,
        });
        expect(required.effects.uncertainty, EffectUncertainty.uncertain);
        final ResolvedRunInterruption resolution = run.resolveInterruption(
          ToolApprovalResolution(
            interruptionId: required.interruption.id,
            toolInvocationId: invocation.id,
            approved: true,
          ),
        );
        final ToolExecutionAllowed allowed = const ToolPolicyGate().approve(
          resolution,
        );
        expect(allowed.invocation, same(invocation));
        final ToolExecutionStart start = run.startToolExecution(allowed);
        expect(process.executions, 0);
        expect(storage.transactions, 0);

        final ToolExecutionObservation observation = await collectToolExecution(
          start.events(),
        );

        expect(process.executions, 1);
        expect(storage.transactionKinds, ['setup', 'complete']);
        expect(observation.outcome.disposition, ToolOutcomeDisposition.success);
        expect(invocation.canonicalArguments, <String, Object?>{
          'program': 'git',
          'arguments': <Object?>[],
          'workingDirectory': '',
          'timeoutSeconds': 120,
          'previewTailLines': 0,
        });
      },
    );

    test('deny performs no Environment process call', () async {
      final _ProcessFacet process = _ProcessFacet();
      final MaterializedTool tool = await _tool(
        process,
        transcripts: transcripts,
      );
      final ToolExecutionDenied denied =
          await const ToolPolicyGate().evaluate(
                invocation: await _resolveInvocation(
                  tool,
                  const <String, Object?>{
                    'program': 'git',
                    'previewHeadLines': 5,
                  },
                ),
                policy: const _DecisionPolicy(ToolPolicyDecision.deny),
                interruptionId: RunInterruptionId('unused-command-approval'),
              )
              as ToolExecutionDenied;

      expect(denied.outcome.disposition, ToolOutcomeDisposition.policyDenied);
      expect(denied.outcome.effectCertainty, EffectCertainty.knownNotOccurred);
      expect(process.executions, 0);
      expect(storage.transactions, 0);
    });
  });

  group('shell capture', () {
    late CommandTestStorage storage;
    late CommandTranscriptStore transcripts;
    setUp(() {
      storage = CommandTestStorage();
      transcripts = CommandTranscriptStore(storage);
    });
    tearDown(() async {
      await transcripts.close();
      storage.close();
    });

    test(
      'captures exact shell metadata without fabricated provider argv',
      () async {
        final process = _ProcessFacet();
        final output = 'H' * 4096 + 'M' * 2048 + 'T' * 4096;
        final shell = _ShellFacet(
          events: () => Stream.fromIterable([
            _output(EnvironmentProcessOutputStream.stdout, output),
            _output(EnvironmentProcessOutputStream.stderr, 'warning\n'),
            _completed(exitCode: 17),
          ]),
        );
        final tool = await _tool(
          process,
          transcripts: transcripts,
          shell: shell,
        );
        const raw = '  printf "two words" | cat\n# preserve me\n  ';
        final observation = await _execute(tool, {
          'shellCommand': raw,
          'workingDirectory': './lib//',
          'timeoutSeconds': 1800,
        });
        final outcome = observation.outcome;
        expect(observation.progress, isEmpty);
        expect(outcome.disposition, ToolOutcomeDisposition.success);
        expect(outcome.effectCertainty, EffectCertainty.knownOccurred);
        expect(outcome.hostData, containsPair('executionForm', 'shell'));
        expect(outcome.hostData['shellCommand'], raw);
        expect(outcome.hostData['shellProfile'], {
          'profileId': 'shell-profile',
          'interpreter': '/provider/custom-shell',
          'dialect': 'custom-dialect',
        });
        expect(outcome.hostData, isNot(contains('program')));
        expect(outcome.hostData, isNot(contains('arguments')));
        expect(outcome.hostData['stdout'], 'H' * 4096 + 'T' * 4096);
        expect(outcome.hostData['stdoutTruncated'], isTrue);
        expect(outcome.hostData['stderr'], 'warning\n');
        expect(outcome.hostData['stderrTruncated'], isFalse);
        expect(outcome.hostData['captureState'], 'complete');
        expect(outcome.hostData['exitCode'], 17);
        expect(_modelCaptureReference(outcome), {
          'runId': 'run-command',
          'toolInvocationId': 'tool-command',
        });
        expect(
          outcome.modelContent,
          allOf(
            isNot(contains('custom-shell')),
            isNot(contains('custom-dialect')),
            isNot(contains('preserve me')),
            contains('Exit code: 17'),
            contains(
              '${'H' * 4096}\n[... 2048 UTF-16 code units omitted ...]\n${'T' * 4096}',
            ),
          ),
        );
        expect(outcome.modelContent, isNot(contains('Arguments:')));
        expect(process.executions, 0);
        final request = shell.requests.single;
        expect(request.command, raw);
        expect(request.expectedProfileId, shell.profile.profileId);
        expect(request.relativeWorkingDirectory, 'lib');
        expect(request.timeoutSeconds, 1800);

        final fresh = CommandTranscriptStore(storage);
        addTearDown(fresh.close);
        final page = await fresh.readAfter(
          'session-command',
          'run-command',
          'tool-command',
          0,
          16,
          65536,
        );
        expect(page.state.state, 'complete');
        expect(page.state.program, shell.profile.interpreter);
        expect(jsonDecode(page.state.argumentsJson!), {
          'executionForm': 'shell',
          'shellCommand': raw,
          'shellProfile': outcome.hostData['shellProfile'],
        });
        expect(
          page.chunks
              .where((chunk) => chunk.stream == 'stdout')
              .map((chunk) => chunk.text)
              .join(),
          output,
        );
        expect(page.chunks.last.stream, 'stderr');
        final search = await CommandOutputSearch(fresh).search(
          CommandOutputSearchRequest(
            sessionId: 'session-command',
            runId: 'run-command',
            toolInvocationId: 'tool-command',
            pattern: 'warning',
          ),
        );
        expect(search.matchCount, 1);
      },
    );

    test(
      'maximum escaped script admits and remains readable under metadata limit',
      () async {
        var encodedBytes = 0;
        storage.beforeTransaction = (statements) {
          if (CommandTestStorage.kindOf(statements) == 'setup') {
            encodedBytes = utf8
                .encode(jsonEncode(statements.single.parameters))
                .length;
          }
        };
        final shell = _ShellFacet();
        final tool = await _tool(
          _ProcessFacet(),
          transcripts: transcripts,
          shell: shell,
        );
        final raw = '\u0001' * maximumShellCommandCodeUnits;
        final outcome = (await _execute(tool, {'shellCommand': raw})).outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.success);
        expect(encodedBytes, greaterThan(7 * 16384));
        expect(encodedBytes, lessThanOrEqualTo(128 * 1024));
        expect(shell.requests.single.command, raw);
        final state = await transcripts.getState(
          'session-command',
          'run-command',
          'tool-command',
        );
        expect((jsonDecode(state.argumentsJson!) as Map)['shellCommand'], raw);
      },
    );

    test('combined oversize shell metadata fails before launch', () async {
      final shell = _ShellFacet(
        profile: EnvironmentShellProfile(
          profileId: 'p' * 256,
          interpreter: '\u0800' * 4096,
          dialect: 'd' * 64,
        ),
      );
      final tool = await _tool(
        _ProcessFacet(),
        transcripts: transcripts,
        shell: shell,
      );
      final outcome = (await _execute(tool, {
        'shellCommand': '\u0001' * 16384,
      })).outcome;
      expect(outcome.disposition, ToolOutcomeDisposition.failure);
      expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
      expect(shell.requests, isEmpty);
      expect(storage.transactions, 0);
      expect(transcripts.activeCaptureCount, 0);
    });

    for (final termination in EnvironmentProcessTermination.values) {
      test(
        '${termination.name} preserves shell output and completion facts',
        () async {
          final shell = _ShellFacet(
            events: () => Stream.fromIterable([
              _output(EnvironmentProcessOutputStream.stdout, 'partial'),
              _completed(termination: termination),
            ]),
          );
          final tool = await _tool(
            _ProcessFacet(),
            transcripts: transcripts,
            shell: shell,
          );
          final outcome = (await _execute(tool, {
            'shellCommand': 'script',
            'timeoutSeconds': 1,
          })).outcome;
          expect(outcome.disposition, ToolOutcomeDisposition.success);
          expect(outcome.hostData['termination'], termination.name);
          expect(
            outcome.hostData['exitCode'],
            termination == EnvironmentProcessTermination.exited ? 0 : null,
          );
          expect(outcome.hostData['stdout'], 'partial');
          expect(outcome.hostData['captureState'], 'complete');
          expect(shell.requests.single.timeoutSeconds, 1);
          if (termination == EnvironmentProcessTermination.timedOut) {
            expect(outcome.modelContent, contains('did not complete normally'));
          }
        },
      );
    }

    for (final failure in <Object>[
      const EnvironmentFailure(
        code: 'shell_profile_changed',
        message: 'Selection changed.',
        details: {},
      ),
      const EnvironmentFailure(
        code: 'shell_unavailable',
        message: 'Unavailable.',
        details: {},
      ),
      const AuthorizedEnvironmentBindingStale('retired'),
      StateError('transport failed'),
    ]) {
      test(
        '${failure.runtimeType} preserves failed capture without direct fallback',
        () async {
          final process = _ProcessFacet();
          final shell = _ShellFacet(events: () => _eventsThenError(failure));
          final tool = await _tool(
            process,
            transcripts: transcripts,
            shell: shell,
          );
          final outcome = (await _execute(tool, {
            'shellCommand': 'script',
          })).outcome;
          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.effectCertainty, EffectCertainty.uncertain);
          expect(outcome.hostData['executionForm'], 'shell');
          expect(outcome.hostData['shellCommand'], 'script');
          expect(outcome.hostData['captureState'], 'failed');
          expect(outcome.modelContent, isNot(contains('"script"')));
          expect(outcome.modelContent, isNot(contains('custom-shell')));
          expect(outcome.modelContent, isNot(contains('custom-dialect')));
          expect(outcome.modelContent, isNot(contains('Working directory:')));
          expect(outcome.modelContent, isNot(contains('Timeout seconds:')));
          expect(outcome.modelContent, contains('before failure'));
          expect(outcome.hostData['stdout'], 'before failure');
          expect(outcome.hostData, isNot(contains('termination')));
          expect(process.executions, 0);
          expect(shell.requests, hasLength(1));
          final state = await transcripts.getState(
            'session-command',
            'run-command',
            'tool-command',
          );
          expect(state.state, 'failed');
          expect(state.highWater, 1);
        },
      );
    }

    for (final phase in ['setup', 'append', 'complete']) {
      test('$phase failure has truthful shell capture and effects', () async {
        storage.beforeTransaction = (statements) {
          if (CommandTestStorage.kindOf(statements) == phase) {
            throw StateError('$phase failed');
          }
        };
        final shell = _ShellFacet(
          events: () => Stream.fromIterable([
            _output(EnvironmentProcessOutputStream.stdout, 'hidden\nvisible'),
            _completed(exitCode: 0),
          ]),
        );
        final tool = await _tool(
          _ProcessFacet(),
          transcripts: transcripts,
          shell: shell,
        );
        final outcome = (await _execute(tool, {
          'shellCommand': 'script',
          'previewTailLines': 1,
        })).outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.failureKind, ToolFailureKind.infrastructure);
        expect(
          outcome.effectCertainty,
          phase == 'setup'
              ? EffectCertainty.knownNotOccurred
              : EffectCertainty.uncertain,
        );
        expect(shell.requests.length, phase == 'setup' ? 0 : 1);
        expect(transcripts.activeCaptureCount, 0);
        if (phase == 'setup') {
          expect(_modelCaptureReference(outcome), isNull);
          expect(outcome.modelContent, contains('process was not launched'));
        } else {
          expect(
            outcome.modelContent,
            contains('search inspects only committed output'),
          );
          expect(outcome.modelContent, endsWith('STDOUT:\nvisible'));
          expect(outcome.modelContent, isNot(contains('hidden')));
          expect(outcome.hostData['stdout'], 'hidden\nvisible');
        }
        if (phase == 'complete') {
          expect(outcome.hostData['exitCode'], 0);
          expect(
            outcome.modelContent,
            startsWith(
              'Termination: exited\nExit code: 0\nCapture: incomplete',
            ),
          );
        }
      });
    }

    test(
      'silent shell cancellation drains shared producer and fails capture',
      () async {
        final listening = Completer<void>();
        final cancelled = Completer<void>();
        final producer = StreamController<EnvironmentProcessEvent>(
          onListen: listening.complete,
          onCancel: cancelled.complete,
        );
        addTearDown(producer.close);
        final shell = _ShellFacet(events: () => producer.stream);
        final tool = await _tool(
          _ProcessFacet(),
          transcripts: transcripts,
          shell: shell,
        );
        final events = <ToolExecutionEvent>[];
        final subscription = tool.executable
            .execute(
              await _canonical(tool, {'shellCommand': 'script'}),
              _executionContext(),
            )
            .listen(events.add);
        await listening.future;
        await subscription.cancel().timeout(const Duration(seconds: 2));
        await cancelled.future.timeout(const Duration(seconds: 2));
        expect(events, isEmpty);
        expect(transcripts.activeCaptureCount, 0);
        expect(
          (await transcripts.getState(
            'session-command',
            'run-command',
            'tool-command',
          )).state,
          'failed',
        );
      },
    );

    test(
      'validation description and rejected approval create no shell capture',
      () async {
        final process = _ProcessFacet();
        final shell = _ShellFacet();
        final tool = await _tool(
          process,
          transcripts: transcripts,
          shell: shell,
        );
        const raw = 'printf "one"\nprintf "two"';
        final invocation = await _resolveInvocation(tool, {
          'shellCommand': raw,
          'previewTailLines': 5,
        });
        final required =
            await const ToolPolicyGate().evaluate(
                  invocation: invocation,
                  policy: const _DecisionPolicy(ToolPolicyDecision.ask),
                  interruptionId: RunInterruptionId('shell-approval'),
                )
                as ToolApprovalRequired;
        expect(required.invocation.canonicalArguments['shellCommand'], raw);
        expect(required.invocation.canonicalArguments['previewTailLines'], 5);
        expect(storage.schemaChecks, 0);
        expect(storage.transactions, 0);
        final denied =
            await const ToolPolicyGate().evaluate(
                  invocation: invocation,
                  policy: const _DecisionPolicy(ToolPolicyDecision.deny),
                  interruptionId: RunInterruptionId('unused'),
                )
                as ToolExecutionDenied;
        expect(denied.outcome.disposition, ToolOutcomeDisposition.policyDenied);
        expect(shell.requests, isEmpty);
        expect(process.executions, 0);
        expect(storage.transactions, 0);
      },
    );

    test(
      'profile-only registration cannot execute without authorized shell facet',
      () async {
        final process = _ProcessFacet();
        final executable = commandToolRegistration(
          process,
          shellProfile: _ShellFacet().profile,
          transcripts: transcripts,
        ).executable;
        final args = await executable.validateAndNormalize({
          'shellCommand': 'script',
        });
        await executable.describe(args, _executionContext());
        final outcome = (await collectToolExecution(
          executable.execute(args, _executionContext()),
        )).outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.failure);
        expect(outcome.effectCertainty, EffectCertainty.knownNotOccurred);
        expect(storage.transactions, 0);
        expect(process.executions, 0);
      },
    );
  });

  group('capture lifecycle', () {
    late CommandTestStorage storage;
    late CommandTranscriptStore transcripts;
    setUp(() {
      storage = CommandTestStorage();
      transcripts = CommandTranscriptStore(storage);
    });
    tearDown(() async {
      await transcripts.close();
      storage.close();
    });

    Future<void> checkFailureFacts({
      required Object? termination,
      required Object? exitCode,
      required (String?, int?) expected,
      EnvironmentProcessEvent? completion,
      bool outputIncomplete = true,
    }) async {
      final failure = EnvironmentFailure(
        code: 'original_provider_failure',
        message: 'Original provider failure.',
        details: {
          'outputIncomplete': outputIncomplete,
          'termination': termination,
          'exitCode': exitCode,
        },
      );
      Stream<EnvironmentProcessEvent> events() async* {
        yield _output(
          EnvironmentProcessOutputStream.stdout,
          'committed prefix',
        );
        if (completion != null) yield completion;
        throw failure;
      }

      final process = _ProcessFacet(events: events);
      final tool = await _tool(process, transcripts: transcripts);
      final result = await tool.executable
          .execute(
            await _canonical(tool, {'program': 'fixture'}),
            _executionContext(),
          )
          .toList()
          .timeout(const Duration(seconds: 2));
      expect(result, hasLength(1));
      final outcome = (result.single as ToolExecutionTerminal).outcome;
      expect(outcome.disposition, ToolOutcomeDisposition.failure);
      expect(outcome.effectCertainty, EffectCertainty.uncertain);
      expect(
        outcome.failureKind,
        outputIncomplete
            ? ToolFailureKind.infrastructure
            : ToolFailureKind.domain,
      );
      expect(outcome.hostData['code'], 'original_provider_failure');
      expect(outcome.hostDiagnostic, contains('original_provider_failure'));
      expect(outcome.cause, same(failure));
      expect(outcome.hostData['details'], {
        'outputIncomplete': outputIncomplete,
      });
      expect(outcome.hostData['stdout'], 'committed prefix');
      expect((
        outcome.hostData['termination'],
        outcome.hostData['exitCode'],
      ), expected);
      expect(process.executions, 1);
      expect(transcripts.activeCaptureCount, 0);
      expect(transcripts.uncertainCaptureCount, 0);
      expect(storage.transactionKinds, ['setup', 'append', 'failed']);

      final fresh = CommandTranscriptStore(storage);
      addTearDown(fresh.close);
      for (final reader in [transcripts, fresh]) {
        final state = await reader.getState(
          'session-command',
          'run-command',
          'tool-command',
        );
        expect(state.state, 'failed');
        expect(state.highWater, 1);
        expect((state.termination, state.exitCode), expected);
        final page = await reader.readAfter(
          'session-command',
          'run-command',
          'tool-command',
          0,
          16,
          65536,
        );
        expect(page.chunks.single.text, 'committed prefix');
        final watched = await reader
            .watch('session-command', 'run-command', 'tool-command')
            .first
            .timeout(const Duration(seconds: 2));
        expect((watched.state, watched.highWater), ('failed', 1));
        expect((watched.termination, watched.exitCode), expected);
      }
    }

    for (final fixture in <(String, Object?, Object?, (String?, int?))>[
      ('non-string termination', 7, 23, (null, null)),
      ('unstructured termination', Object(), 23, (null, null)),
      ('non-integer exitCode', 'exited', '23', (null, null)),
      ('floating-point exitCode', 'exited', 23.0, (null, null)),
      ('unstructured exitCode', 'exited', Object(), (null, null)),
      ('unknown termination', 'cancelled', 23, (null, null)),
      ('exited without exitCode', 'exited', null, (null, null)),
      ('timedOut with exitCode', 'timedOut', 0, (null, null)),
      ('exitCode without termination', null, 23, (null, null)),
      ('absent outcome', null, null, (null, null)),
      ('valid exited zero', 'exited', 0, ('exited', 0)),
      ('valid exited nonzero', 'exited', 23, ('exited', 23)),
      ('valid timedOut', 'timedOut', null, ('timedOut', null)),
    ]) {
      test(
        'provider outcome facts: ${fixture.$1} keep failed capture readable',
        () => checkFailureFacts(
          termination: fixture.$2,
          exitCode: fixture.$3,
          expected: fixture.$4,
        ),
      );
    }

    test(
      'malformed optional facts preserve the original domain failure',
      () => checkFailureFacts(
        termination: false,
        exitCode: 'invalid',
        expected: (null, null),
        outputIncomplete: false,
      ),
    );

    for (final termination in EnvironmentProcessTermination.values) {
      for (final malformedDetails in [false, true]) {
        test(
          'typed ${termination.name} outcome takes precedence over ${malformedDetails ? 'malformed' : 'conflicting'} diagnostics',
          () => checkFailureFacts(
            termination: malformedDetails ? 7 : 'exited',
            exitCode: malformedDetails ? 'wrong' : 99,
            completion: _completed(
              termination: termination,
              exitCode: termination == EnvironmentProcessTermination.exited
                  ? 23
                  : null,
            ),
            expected: (
              termination.name,
              termination == EnvironmentProcessTermination.exited ? 23 : null,
            ),
          ),
        );
      }
    }

    test('missing storage rejects execution before any process call', () async {
      final process = _ProcessFacet();
      final executable = commandToolRegistration(process).executable;
      final arguments = await executable.validateAndNormalize({
        'program': 'fixture',
      });
      await executable.describe(arguments, _executionContext());
      final observation = await collectToolExecution(
        executable.execute(arguments, _executionContext()),
      );
      expect(observation.progress, isEmpty);
      expect(observation.outcome.disposition, ToolOutcomeDisposition.failure);
      expect(observation.outcome.failureKind, ToolFailureKind.infrastructure);
      expect(
        observation.outcome.effectCertainty,
        EffectCertainty.knownNotOccurred,
      );
      expect(process.executions, 0);
      expect(_modelCaptureReference(observation.outcome), isNull);
      expect(observation.outcome.hostData, isNot(contains('runId')));
      expect(observation.outcome.hostData, isNot(contains('toolInvocationId')));
    });

    test(
      'model references preserve exact admitted opaque identifiers',
      () async {
        final process = _ProcessFacet();
        final executable = commandToolRegistration(
          process,
          transcripts: transcripts,
        ).executable;
        const runId = 'run-"quoted"\ninternal';
        const invocationId = 'invocation-\\opaque';
        final outcome = (await collectToolExecution(
          executable.execute(
            await executable.validateAndNormalize({
              'program': 'fixture',
              'previewHeadLines': 0,
            }),
            ToolExecutionContext(
              runId: RunId(runId),
              sessionId: SessionId('session-command'),
              toolInvocationId: invocationId,
            ),
          ),
        )).outcome;
        expect(outcome.disposition, ToolOutcomeDisposition.success);
        expect(_modelCaptureReference(outcome), {
          'runId': runId,
          'toolInvocationId': invocationId,
        });
        expect(outcome.hostData['runId'], runId);
        expect(outcome.hostData['toolInvocationId'], invocationId);
        expect(
          outcome.modelContent.length,
          lessThanOrEqualTo(
            256 + jsonEncode(_modelCaptureReference(outcome)).length,
          ),
        );
        expect(
          (await transcripts.getState(
            'session-command',
            runId,
            invocationId,
          )).state,
          'complete',
        );
      },
    );

    test(
      'reused invocation cannot launch twice or change the original completion',
      () async {
        final process = _ProcessFacet();
        final tool = await _tool(process, transcripts: transcripts);
        final first = await _execute(tool, {'program': 'fixture'});
        final duplicate = await _execute(tool, {
          'program': 'different-program',
        });
        expect(first.outcome.disposition, ToolOutcomeDisposition.success);
        expect(duplicate.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(_modelCaptureReference(duplicate.outcome), isNull);
        expect(duplicate.outcome.hostData, isNot(contains('runId')));
        expect(
          duplicate.outcome.effectCertainty,
          EffectCertainty.knownNotOccurred,
        );
        expect(process.executions, 1);
        final state = await transcripts.getState(
          'session-command',
          'run-command',
          'tool-command',
        );
        expect(state.state, 'complete');
        expect(state.program, 'fixture');
      },
    );

    test(
      'unreadable oversized metadata is rejected before command execution',
      () async {
        final process = _ProcessFacet();
        final tool = await _tool(process, transcripts: transcripts);
        final observation = await _execute(tool, {
          'program': 'fixture',
          'arguments': ['x' * (128 * 1024)],
        });
        expect(observation.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(
          observation.outcome.effectCertainty,
          EffectCertainty.knownNotOccurred,
        );
        expect(process.executions, 0);
        expect(storage.transactions, 0);
        expect(transcripts.activeCaptureCount, 0);
      },
    );

    test(
      'tiny text is readable while process waits and no raw progress escapes',
      () async {
        final committed = Completer<void>();
        storage.afterCommit = (statements) {
          if (CommandTestStorage.kindOf(statements) == 'append') {
            committed.complete();
          }
        };
        final producer = StreamController<EnvironmentProcessEvent>();
        addTearDown(producer.close);
        final process = _ProcessFacet(events: () => producer.stream);
        final tool = await _tool(process, transcripts: transcripts);
        final events = <ToolExecutionEvent>[];
        final done = Completer<void>();
        final subscription = tool.executable
            .execute(
              await _canonical(tool, {
                'program': 'fixture',
                'previewTailLines': 0,
              }),
              _executionContext(),
            )
            .listen(events.add, onDone: done.complete);
        addTearDown(subscription.cancel);
        producer.add(_output(EnvironmentProcessOutputStream.stdout, 'waiting'));
        await committed.future.timeout(const Duration(seconds: 2));
        final page = await transcripts.readAfter(
          'session-command',
          'run-command',
          'tool-command',
          0,
          16,
          65536,
        );
        expect(page.chunks.single.text, 'waiting');
        expect(page.state.state, 'capturing');
        expect(events, isEmpty);
        producer.add(_completed());
        await producer.close();
        await done.future;
        expect(events, hasLength(1));
        expect(
          (events.single as ToolExecutionTerminal).outcome.modelContent,
          isNot(contains('waiting')),
        );
        expect(
          (events.single as ToolExecutionTerminal)
              .outcome
              .hostData['captureState'],
          'complete',
        );
      },
    );

    test(
      'silent producer is cancelled without waiting for another output',
      () async {
        final listening = Completer<void>();
        final cancelled = Completer<void>();
        final producer = StreamController<EnvironmentProcessEvent>(
          onListen: listening.complete,
          onCancel: cancelled.complete,
        );
        addTearDown(producer.close);
        final process = _ProcessFacet(events: () => producer.stream);
        final tool = await _tool(process, transcripts: transcripts);
        final events = <ToolExecutionEvent>[];
        final subscription = tool.executable
            .execute(
              await _canonical(tool, {'program': 'fixture'}),
              _executionContext(),
            )
            .listen(events.add);
        await listening.future;
        await subscription.cancel().timeout(const Duration(seconds: 2));
        await cancelled.future.timeout(const Duration(seconds: 2));
        expect(events, isEmpty);
        expect(process.executions, 1);
        expect(transcripts.activeCaptureCount, 0);
        expect(
          (await transcripts.getState(
            'session-command',
            'run-command',
            'tool-command',
          )).state,
          'failed',
        );
      },
    );

    test('cancelling during capture setup never launches a producer', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      storage.beforeTransaction = (statements) async {
        if (CommandTestStorage.kindOf(statements) == 'setup') {
          entered.complete();
          await release.future;
        }
      };
      final process = _ProcessFacet();
      final tool = await _tool(process, transcripts: transcripts);
      final events = <ToolExecutionEvent>[];
      final subscription = tool.executable
          .execute(
            await _canonical(tool, {'program': 'fixture'}),
            _executionContext(),
          )
          .listen(events.add);
      await entered.future;
      final cancellation = subscription.cancel();
      release.complete();
      await cancellation.timeout(const Duration(seconds: 2));
      expect(process.executions, 0);
      expect(events, isEmpty);
      expect(transcripts.activeCaptureCount, 0);
    });

    test(
      'store close cancels a real silent producer despite paused observation',
      () async {
        final listening = Completer<void>();
        final cancelled = Completer<void>();
        final producer = StreamController<EnvironmentProcessEvent>(
          onListen: listening.complete,
          onCancel: cancelled.complete,
        );
        addTearDown(producer.close);
        final tool = await _tool(
          _ProcessFacet(events: () => producer.stream),
          transcripts: transcripts,
        );
        final execution = _execute(tool, {'program': 'fixture'});
        await listening.future;
        final observer = StreamIterator(
          transcripts.watch('session-command', 'run-command', 'tool-command'),
        );
        expect(await observer.moveNext(), isTrue);
        await transcripts.close().timeout(const Duration(seconds: 2));
        await cancelled.future.timeout(const Duration(seconds: 2));
        final observation = await execution.timeout(const Duration(seconds: 2));
        expect(observation.progress, isEmpty);
        expect(observation.outcome.disposition, ToolOutcomeDisposition.failure);
        expect(observation.outcome.effectCertainty, EffectCertainty.uncertain);
        expect(transcripts.activeCaptureCount, 0);
        expect(transcripts.observerCount, 0);
        expect(await observer.moveNext(), isFalse);
        await observer.cancel();
      },
    );

    for (final appendFailure in [true, false]) {
      test(
        '${appendFailure ? 'append failure' : 'post-completion protocol failure'} survives throwing producer cleanup',
        () async {
          final primary = StateError('primary append failure');
          if (appendFailure) {
            storage.beforeTransaction = (statements) {
              if (CommandTestStorage.kindOf(statements) == 'append') {
                throw primary;
              }
            };
          }
          var cancellations = 0;
          final producer = StreamController<EnvironmentProcessEvent>(
            onCancel: () async {
              cancellations++;
              throw StateError('secondary cancellation failure');
            },
          );
          addTearDown(producer.close);
          producer.add(
            _output(
              EnvironmentProcessOutputStream.stdout,
              'known partial text',
            ),
          );
          if (!appendFailure) {
            producer.add(_completed(exitCode: 23));
            producer.add(
              _output(
                EnvironmentProcessOutputStream.stderr,
                'forbidden after completion',
              ),
            );
          }
          final tool = await _tool(
            _ProcessFacet(events: () => producer.stream),
            transcripts: transcripts,
          );
          final observation = await _execute(tool, {
            'program': 'fixture',
          }).timeout(const Duration(seconds: 2));
          final outcome = observation.outcome;
          expect(observation.progress, isEmpty);
          expect(outcome.disposition, ToolOutcomeDisposition.failure);
          expect(outcome.failureKind, ToolFailureKind.infrastructure);
          expect(outcome.effectCertainty, EffectCertainty.uncertain);
          expect(outcome.hostData['stdout'], 'known partial text');
          expect(outcome.hostData['stderr'], '');
          expect(outcome.hostData['cleanupFailed'], isTrue);
          expect(
            outcome.hostDiagnostic,
            isNot(contains('secondary cancellation failure')),
          );
          expect(cancellations, 1);
          expect(transcripts.activeCaptureCount, 0);
          expect(transcripts.pendingBatchChunks, 0);
          final state = await transcripts.getState(
            'session-command',
            'run-command',
            'tool-command',
          );
          expect(state.state, 'failed');
          if (appendFailure) {
            expect(outcome.cause, same(primary));
            expect(state.highWater, 0);
          } else {
            expect(outcome.hostDiagnostic, contains('after completion'));
            expect(outcome.hostData['termination'], 'exited');
            expect(outcome.hostData['exitCode'], 23);
            expect(
              (state.highWater, state.termination, state.exitCode),
              (1, 'exited', 23),
            );
          }
        },
      );
    }

    for (final phase in ['setup', 'append', 'complete']) {
      for (final lostAck in [false, true]) {
        test(
          '$phase ${lostAck ? 'lost ack' : 'failure'} yields one conservative outcome without execution retry',
          () async {
            var injected = 0;
            void inject(List<RelationalStatement> statements) {
              if (CommandTestStorage.kindOf(statements) == phase) {
                injected++;
                throw StateError('injected $phase');
              }
            }

            if (lostAck) {
              storage.afterCommit = inject;
            } else {
              storage.beforeTransaction = inject;
            }
            var settled = 0;
            Stream<EnvironmentProcessEvent> events() async* {
              try {
                yield _output(
                  EnvironmentProcessOutputStream.stdout,
                  'partial' * 1000,
                );
                yield _completed(exitCode: 23);
              } finally {
                settled++;
              }
            }

            final process = _ProcessFacet(events: events);
            final tool = await _tool(process, transcripts: transcripts);
            final observation = await _execute(tool, {
              'program': 'fixture',
              if (lostAck) 'previewTailLines': 0,
            });
            expect(observation.progress, isEmpty);
            final outcome = observation.outcome;
            expect(outcome.disposition, ToolOutcomeDisposition.failure);
            expect(outcome.failureKind, ToolFailureKind.infrastructure);
            expect(
              outcome.effectCertainty,
              phase == 'setup'
                  ? EffectCertainty.knownNotOccurred
                  : EffectCertainty.uncertain,
            );
            expect(outcome.hostData['captureState'], 'failed');
            if (phase == 'setup') {
              expect(_modelCaptureReference(outcome), isNull);
              expect(outcome.hostData, isNot(contains('runId')));
              expect(outcome.hostData, isNot(contains('toolInvocationId')));
            } else {
              expect(_modelCaptureReference(outcome), {
                'runId': 'run-command',
                'toolInvocationId': 'tool-command',
              });
              expect(outcome.hostData['runId'], 'run-command');
              expect(outcome.hostData['toolInvocationId'], 'tool-command');
              expect(outcome.hostData['stdout'], 'partial' * 1000);
              expect(
                outcome.modelContent,
                contains('Observed output may be uncommitted'),
              );
              if (lostAck) {
                expect(outcome.modelContent, contains('stdout omitted'));
                expect(outcome.modelContent, isNot(contains('partial')));
              } else {
                expect(outcome.modelContent, endsWith('partial' * 1000));
              }
              expect(
                outcome.modelContent,
                contains('Capture: incomplete or unconfirmed'),
              );
              expect(
                outcome.modelContent,
                contains('search inspects only committed output'),
              );
            }
            expect(process.executions, phase == 'setup' ? 0 : 1);
            expect(settled, phase == 'setup' ? 0 : 1);
            expect(injected, 1);
            if (phase == 'complete') {
              expect(outcome.hostData['termination'], 'exited');
              expect(outcome.hostData['exitCode'], 23);
            }
            expect(transcripts.activeCaptureCount, 0);
            expect(transcripts.pendingBatchChunks, 0);
          },
        );
      }
    }

    test(
      'provider incomplete output retains exit facts but cannot report capture complete',
      () async {
        final process = _ProcessFacet(
          events: () => _eventsThenError(
            const EnvironmentFailure(
              code: 'process_output_incomplete',
              message: 'Drain incomplete.',
              details: {
                'outputIncomplete': true,
                'termination': 'exited',
                'exitCode': 23,
              },
            ),
          ),
        );
        final observation = await _execute(
          await _tool(process, transcripts: transcripts),
          {'program': 'fixture'},
        );
        expect(observation.progress, isEmpty);
        expect(observation.outcome.failureKind, ToolFailureKind.infrastructure);
        expect(observation.outcome.effectCertainty, EffectCertainty.uncertain);
        expect(observation.outcome.hostData['captureState'], 'failed');
        expect(observation.outcome.hostData['exitCode'], 23);
        final state = await transcripts.getState(
          'session-command',
          'run-command',
          'tool-command',
        );
        expect(
          (state.state, state.termination, state.exitCode),
          ('failed', 'exited', 23),
        );
      },
    );
  });
}

Future<MaterializedTool> _tool(
  _ProcessFacet process, {
  CommandTranscriptStore? transcripts,
  _ShellFacet? shell,
}) async {
  final ExtensionRegistry extensions = ExtensionRegistry();
  if (transcripts == null) {
    final storage = CommandTestStorage();
    final owned = CommandTranscriptStore(storage);
    transcripts = owned;
    addTearDown(() async {
      await owned.close();
      storage.close();
    });
  }
  final ExtensionRegistration activation = CommandToolsPlugin(
    transcripts: transcripts,
    enableShell: shell != null,
  ).activate(extensions);
  addTearDown(activation.close);
  return _materializedTool(extensions, process, shell: shell);
}

Future<MaterializedTool> _materializedTool(
  ExtensionRegistry extensions,
  _ProcessFacet process, {
  _ShellFacet? shell,
}) async => (await ModelToolComposer(
  extensions,
).materialize(_Context(process, shell: shell))).materialize().tools.single;

FutureOr<CanonicalToolArguments> _canonical(
  MaterializedTool tool,
  Map<String, Object?> arguments,
) => tool.executable.validateAndNormalize(arguments);

Future<ToolExecutionObservation> _execute(
  MaterializedTool tool,
  Map<String, Object?> arguments,
) async => collectToolExecution(
  tool.executable.execute(
    await _canonical(tool, arguments),
    _executionContext(),
  ),
);

ToolExecutionContext _executionContext() => ToolExecutionContext(
  runId: RunId('run-command'),
  sessionId: SessionId('session-command'),
  toolInvocationId: 'tool-command',
);

Map<String, Object?>? _modelCaptureReference(ToolOutcome outcome) {
  const prefix = 'Retained command output: ';
  final lines = outcome.modelContent
      .split('\n')
      .where((line) => line.startsWith(prefix));
  if (lines.isEmpty) return null;
  return jsonDecode(lines.single.substring(prefix.length))
      as Map<String, Object?>;
}

Future<ToolInvocation> _resolveInvocation(
  MaterializedTool tool,
  Map<String, Object?> arguments,
) async =>
    (await const ToolInvocationResolver().resolve(
              invocationId: ToolInvocationId('tool-command'),
              proposal: ProviderToolProposal(
                providerCallId: 'provider-command',
                alias: 'run_command',
                arguments: arguments,
              ),
              tools: MaterializedToolSet(<MaterializedTool>[tool]),
              runId: RunId('run-command'),
              sessionId: SessionId('session-command'),
            )
            as ResolvedToolProposal)
        .invocation;

Future<ToolOutcome> _failureOutcome(Object error) async {
  final _ProcessFacet process = _ProcessFacet(
    events: () => _eventsThenError(error),
  );
  return (await _execute(await _tool(process), const <String, Object?>{
    'program': 'fixture',
  })).outcome;
}

Stream<EnvironmentProcessEvent> _eventsThenError(Object error) async* {
  yield _output(EnvironmentProcessOutputStream.stdout, 'before failure');
  throw error;
}

EnvironmentProcessEvent _output(
  EnvironmentProcessOutputStream stream,
  String text,
) => EnvironmentProcessEvent(
  kind: EnvironmentProcessEventKind.output,
  output: EnvironmentProcessOutput(stream: stream, text: text),
  completed: null,
);

EnvironmentProcessEvent _completed({
  EnvironmentProcessTermination termination =
      EnvironmentProcessTermination.exited,
  int? exitCode,
  bool stdoutTruncated = false,
  bool stderrTruncated = false,
}) => EnvironmentProcessEvent(
  kind: EnvironmentProcessEventKind.completed,
  output: null,
  completed: EnvironmentProcessCompleted(
    termination: termination,
    exitCode:
        exitCode ??
        (termination == EnvironmentProcessTermination.exited ? 0 : null),
    stdoutTruncated: stdoutTruncated,
    stderrTruncated: stderrTruncated,
  ),
);

final class _Context implements ModelToolHostContext {
  _Context(this.process, {this.shell});

  final _ProcessFacet process;
  final _ShellFacet? shell;
  final List<Type> requestedServices = <Type>[];

  @override
  SessionId get sessionId => SessionId('session-command');

  @override
  Future<T> requireHostService<T extends Object>() async {
    requestedServices.add(T);
    if (T == AuthorizedEnvironmentProcessFacet) return process as T;
    if (shell != null &&
        (T == AuthorizedEnvironmentShellDescriptionFacet ||
            T == AuthorizedEnvironmentShellFacet)) {
      return shell as T;
    }
    throw StateError('Unexpected host service request: $T.');
  }
}

final class _ShellFacet
    implements
        AuthorizedEnvironmentShellDescriptionFacet,
        AuthorizedEnvironmentShellFacet {
  _ShellFacet({
    this.events,
    EnvironmentShellProfile? profile,
    SessionId? sessionId,
    EnvironmentId? environmentId,
  }) : profile =
           profile ??
           EnvironmentShellProfile(
             profileId: 'shell-profile',
             interpreter: '/provider/custom-shell',
             dialect: 'custom-dialect',
           ),
       sessionId = sessionId ?? SessionId('session-command'),
       environmentId = environmentId ?? EnvironmentId('environment-command');

  final EnvironmentShellProfile profile;
  final Stream<EnvironmentProcessEvent> Function()? events;
  final requests = <EnvironmentShellCommandRequest>[];
  Object? bindingFailure;
  Object? descriptionFailure;
  void Function()? afterDescribe;
  int descriptions = 0;

  @override
  final SessionId sessionId;
  @override
  final EnvironmentId environmentId;

  @override
  void validateBinding() {
    final failure = bindingFailure;
    if (failure != null) throw failure;
  }

  @override
  Future<EnvironmentShellProfile> describeShell() async {
    descriptions++;
    final failure = descriptionFailure;
    if (failure != null) throw failure;
    afterDescribe?.call();
    return profile;
  }

  @override
  void Function() onRetire(void Function() observer) {
    validateBinding();
    return () {};
  }

  @override
  Stream<EnvironmentProcessEvent> runShellCommand(
    EnvironmentShellCommandRequest request,
  ) {
    requests.add(request);
    return events?.call() ?? Stream.value(_completed());
  }
}

final class _ProcessFacet implements AuthorizedEnvironmentProcessFacet {
  _ProcessFacet({this.events, SessionId? sessionId})
    : _sessionId = sessionId ?? SessionId('session-command');

  final Stream<EnvironmentProcessEvent> Function()? events;
  final SessionId _sessionId;
  final List<EnvironmentForegroundProcessRequest> requests =
      <EnvironmentForegroundProcessRequest>[];
  int executions = 0;
  Object? bindingFailure;

  @override
  SessionId get sessionId => _sessionId;

  @override
  EnvironmentId get environmentId => EnvironmentId('environment-command');

  @override
  void validateBinding() {
    final Object? failure = bindingFailure;
    if (failure is AuthorizedEnvironmentBindingStale) throw failure;
    if (failure is AuthorizedEnvironmentBindingUnavailable) throw failure;
  }

  @override
  void Function() onRetire(void Function() observer) {
    validateBinding();
    return () {};
  }

  @override
  Stream<EnvironmentProcessEvent> runForegroundProcess(
    EnvironmentForegroundProcessRequest request,
  ) {
    executions++;
    requests.add(request);
    return events?.call() ??
        Stream<EnvironmentProcessEvent>.value(_completed(exitCode: 0));
  }
}

final class _DecisionPolicy implements ToolPolicy {
  const _DecisionPolicy(this.decision);

  final ToolPolicyDecision decision;

  @override
  ToolPolicyDecision evaluate(ToolPolicyInput input) => decision;
}
