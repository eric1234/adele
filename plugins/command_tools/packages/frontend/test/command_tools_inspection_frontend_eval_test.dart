import 'dart:io';

import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/ui/activity/tool_activity_compact_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:adele_ui/inspection_display.dart';
import 'package:command_tools_plugin/command_tools_plugin.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../app/test/support/prepared_frontend_installations.dart';
import '../../../../../app/tool/tool_inspection_frontend_compiler.dart';

void main() {
  late Directory temporary;
  late File commandArtifact;
  late Directory installations;
  late ExtensionRegistry extensions;
  late ApplicationFrontendBootstrap frontends;
  late InstalledFrontendActivation command;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp(
      'command_tools-inspection-',
    );
    commandArtifact = File('${temporary.path}/command.evc');
    await compileToolInspectionFrontend(
      repositoryRoot: Directory.current.parent.parent.parent.parent,
      artifact: commandArtifact,
      frontend: ToolInspectionFrontend.command,
    );
    installations = await prepareFrontendInstallations(
      root: Directory('${temporary.path}/installed'),
      artifacts: {'dev.adele.plugin.command-tools': commandArtifact},
    );
  });
  tearDownAll(() => temporary.delete(recursive: true));

  setUp(() async {
    extensions = ExtensionRegistry();
    final catalog = await PreparedPluginCatalog.discover(installations.path);
    expect(catalog.issues, isEmpty);
    frontends = ApplicationFrontendBootstrap(extensions: extensions);
    await frontends.start(catalog);
    expect(frontends.generations, hasLength(1));
    expect(
      frontends.generations.map((generation) => generation.state),
      everyElement(InstalledFrontendState.active),
    );
    command = frontends.generations.single;
  });
  tearDown(() => frontends.close());

  Widget presentation(_Source source) => ToolActivityInspectionResolver(
    extensions,
  ).resolve(source.value.toolId).value.createPresentation(source);

  Widget compact(_Source source, {String fallback = 'Factual tool fallback'}) =>
      ToolActivityCompactHost(
        extensions: extensions,
        source: source,
        fallback: Text(fallback),
      );

  testWidgets(
    'same command artifact has independent live compact and rich views',
    (tester) async {
      final source = _Source(_activity());
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      expect(find.text('Run Command'), findsOneWidget);
      final title = find.text('Run Command: "dart" ["test", "a b; c"]');
      expect(title, findsOneWidget);
      final element = tester.element(title);
      final compactText = find.descendant(
        of: find.byType(ToolActivityCompactHost),
        matching: find.byType(Text),
      );
      expect(compactText, findsOneWidget);
      expect(source.subscriptions, 2);
      final reads = source.reads;
      source.value = _activity(
        kind: ToolActivityKind.approvalRequested,
        progress: true,
      );
      source.notifyListeners();
      source.notifyListeners();
      await tester.pumpAndSettle();
      // Rich details change; the concise action summary retains its identity.
      expect(find.text('Status: Waiting for approval'), findsOneWidget);
      expect(compactText, findsOneWidget);
      expect(tester.element(title), same(element));
      expect(source.reads, reads + 2);
      expect(source.subscriptions, 2);
      expect(find.byType(TextButton), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.listening, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final retireCompact in [true, false]) {
    testWidgets(
      'command ${retireCompact ? 'compact' : 'rich'} retirement leaves sibling live',
      (tester) async {
        final source = _Source(_activity());
        final compactBinding = ToolActivityCompactPresentationResolver(
          extensions,
        ).resolve(source.value.toolId);
        final richBinding = ToolActivityInspectionResolver(
          extensions,
        ).resolve(source.value.toolId);
        final compactFactory = compactBinding.value.createPresentation;
        final richFactory = richBinding.value.createPresentation;
        await tester.pumpWidget(
          _host(Column(children: [compact(source), presentation(source)])),
        );
        await command.retire(
          retireCompact
              ? toolActivityCompactPresentationContributions
              : toolActivityInspectionContributions,
          retireCompact ? compactBinding.id : richBinding.id,
        );
        source.notifyListeners();
        await tester.pumpAndSettle();
        if (retireCompact) {
          expect(
            compactBinding.validate,
            throwsA(isA<StaleExtensionBinding>()),
          );
          expect(() => compactFactory(source), throwsStateError);
          richBinding.validate();
          expect(find.text('Factual tool fallback'), findsOneWidget);
          expect(find.text('Run Command'), findsOneWidget);
        } else {
          expect(richBinding.validate, throwsA(isA<StaleExtensionBinding>()));
          expect(() => richFactory(source), throwsStateError);
          compactBinding.validate();
          expect(
            find.text('Run Command: "dart" ["test", "a b; c"]'),
            findsOneWidget,
          );
        }
        expect(source.listening, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('actual command EVC retains live lifecycle presentation', (
    tester,
  ) async {
    final _Source source = _Source(_activity());
    await tester.pumpWidget(_host(presentation(source)));
    expect(find.text('Run Command'), findsOneWidget);
    expect(find.text('Status: Prepared'), findsOneWidget);
    expect(find.text('Tool delivery: Pending'), findsOneWidget);
    expect(source.subscriptions, 1);
    final Element retained = tester.element(find.text('Run Command'));

    for (final stage in const [
      (kind: ToolActivityKind.approvalRequested, label: 'Waiting for approval'),
      (kind: ToolActivityKind.approvalResolved, label: 'approvalResolved'),
      (kind: ToolActivityKind.executionStarted, label: 'Running'),
    ]) {
      final int reads = source.reads;
      source.value = _activity(kind: stage.kind, progress: true);
      source.notifyListeners();
      source.notifyListeners();
      expect(source.reads, reads);
      await tester.pump();
      await tester.pump();
      expect(find.text('Status: ${stage.label}'), findsOneWidget);
      expect(find.text('Lifecycle: ${stage.kind.name}'), findsOneWidget);
      expect(source.reads, reads + 1);
      expect(source.subscriptions, 1);
      expect(tester.element(find.text('Run Command')), same(retained));
    }
    source.value = _activity(
      kind: ToolActivityKind.completed,
      disposition: ToolOutcomeDisposition.success,
      data: {
        'termination': 'exited',
        'exitCode': 7,
        'stdout': 'result',
        'stderr': '',
        'stdoutTruncated': false,
        'stderrTruncated': false,
      },
    );
    source.notifyListeners();
    await tester.pump();
    await tester.pump();
    expect(find.text('Status: Completed'), findsOneWidget);
    expect(find.text('Tool delivery: success'), findsOneWidget);

    expect(find.text('Program: "dart"'), findsOneWidget);
    expect(find.text('[0]: "test"'), findsOneWidget);
    expect(find.text('[1]: "a b; c"'), findsOneWidget);
    expect(
      find.text('Working directory: "" (Environment root)'),
      findsOneWidget,
    );
    expect(find.text('Timeout seconds: 120'), findsOneWidget);
    expect(find.text('Process termination: exited'), findsOneWidget);
    expect(find.text('Exit code: 7'), findsOneWidget);

    await tester.pumpWidget(_host(presentation(source)));
    expect(source.subscriptions, 1);
    expect(tester.element(find.text('Run Command')), same(retained));
    expect(find.byType(TextButton), findsNothing);
    expect(find.text('Frontend unavailable.'), findsNothing);
    expect(tester.takeException(), isNull);
    source.notifyListeners();
    final int reads = source.reads;
    await tester.pumpWidget(const SizedBox.shrink());
    source.notifyListeners();
    await tester.pump();
    expect(source.listening, isFalse);
    expect(source.reads, reads);
    expect(tester.takeException(), isNull);
  });

  for (final disposition in [
    ToolOutcomeDisposition.userRejected,
    ToolOutcomeDisposition.policyDenied,
    ToolOutcomeDisposition.failure,
  ]) {
    testWidgets('actual command EVC shows ${disposition.name}', (tester) async {
      final String code = 'spawn_failed';
      final _Source source = _Source(
        _activity(
          kind: ToolActivityKind.completed,
          disposition: disposition,
          data: disposition == ToolOutcomeDisposition.failure
              ? {'code': code}
              : {},
        ),
      );
      await tester.pumpWidget(_host(presentation(source)));
      expect(find.text('Tool delivery: ${disposition.name}'), findsOneWidget);
      expect(
        find.text(
          'Status: ${switch (disposition) {
            ToolOutcomeDisposition.userRejected => 'User rejected',
            ToolOutcomeDisposition.policyDenied => 'Policy denied',
            _ => 'Failed',
          }}',
        ),
        findsOneWidget,
      );
      if (disposition == ToolOutcomeDisposition.failure) {
        expect(find.text('Failure kind: domain'), findsOneWidget);
        expect(find.text('Failure code: $code'), findsOneWidget);

        expect(find.text('Failure detail: Tool outcome.'), findsOneWidget);
      }

      expect(find.text('Process termination: Not reported'), findsOneWidget);
      expect(find.text('Exit code: Not reported'), findsOneWidget);

      expect(find.byType(TextButton), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'compact direct argv keeps boundaries and identity as exit 7 changes to timeout',
    (tester) async {
      final source = _Source(
        _activity(
          arguments: {
            'program': 'p"\\\u202E',
            'arguments': [
              '',
              '  ',
              'a && b',
              '"\\\n',
              'PRIVATE-OMITTED',
              'more',
            ],
            'workingDirectory': '',
            'timeoutSeconds': 20,
          },
          kind: ToolActivityKind.completed,
          disposition: ToolOutcomeDisposition.success,
          data: {
            'termination': 'exited',
            'exitCode': 7,
            'stdout': 'PRIVATE-OUTPUT',
          },
        ),
      );
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_host(compact(source)));
      final summary = find.text(
        r'Run Command: "p\"\\\u202E" ["", "  ", "a && b", "\"\\\n"] (2 more arguments)',
      );
      expect(summary, findsOneWidget);
      final exit = find.text('Exit 7');
      expect(
        tester.getBottomLeft(exit).dy,
        lessThanOrEqualTo(tester.getTopLeft(summary).dy),
      );
      expect(tester.widget<Text>(exit).style!.fontWeight, FontWeight.bold);
      expect(find.byType(Text), findsNWidgets(2));
      final element = tester.element(summary);
      expect(find.textContaining('Status:'), findsNothing);
      expect(find.textContaining('Succeeded'), findsNothing);
      expect(find.textContaining('PRIVATE'), findsNothing);
      final reads = source.reads;
      source.value = _activity(
        arguments: source.value.canonicalArguments,
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.success,
        data: {'termination': 'timedOut', 'exitCode': null},
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      expect(tester.element(summary), same(element));
      expect(source.reads, reads + 1);
      expect(source.subscriptions, 1);
      expect(exit, findsNothing);
      expect(find.text('Timed out'), findsOneWidget);
      expect(find.byType(Text), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact retained outcomes use only disposition and coherent top-level facts',
    (tester) async {
      Future<void> check(
        ToolOutcomeDisposition disposition,
        Map<String, Object?> data,
        String label,
      ) async {
        final source = _Source(
          _activity(
            kind: ToolActivityKind.completed,
            disposition: disposition,
            content: 'PRIVATE failure detail. Exit code: 91',
            data: {
              'stdout': 'Exit code: 92',
              'stderr': 'PRIVATE error',
              'code': 'PRIVATE_failure',
              'details': {'termination': 'exited', 'exitCode': 93},
              ...data,
            },
          ),
        );
        await tester.pumpWidget(_host(compact(source)));
        expect(
          tester.widgetList<Text>(find.byType(Text)).map((text) => text.data),
          [label, 'Run Command: "dart" ["test", "a b; c"]'],
          reason: '${disposition.name} $data',
        );
        expect(find.byType(TextButton), findsNothing);
      }

      const zero = {'termination': 'exited', 'exitCode': 0};
      await check(ToolOutcomeDisposition.success, {
        ...zero,
        'captureState': 'complete',
        'stdoutTruncated': true,
        'stderrTruncated': true,
      }, 'Exit 0');
      await check(ToolOutcomeDisposition.policyDenied, zero, 'Policy denied');
      await check(ToolOutcomeDisposition.userRejected, zero, 'User rejected');
      await check(ToolOutcomeDisposition.failure, {}, 'Tool failed');
      await check(ToolOutcomeDisposition.cancelled, {}, 'Tool cancelled');
      await check(ToolOutcomeDisposition.cancelled, {
        'termination': 'exited',
        'exitCode': -9,
      }, 'Tool cancelled \u00b7 Exit -9');
      await check(
        ToolOutcomeDisposition.indeterminate,
        {'termination': 'timedOut'},
        'Tool outcome indeterminate \u00b7 Timed out',
      );
      await check(ToolOutcomeDisposition.failure, {
        'termination': 'timedOut',
        'exitCode': 0,
      }, 'Tool failed \u00b7 Exit unknown');
      for (final data in const <Map<String, Object?>>[
        {},
        {'exitCode': 0},
        {'termination': 'exited'},
        {'termination': 'exited', 'exitCode': '7'},
        {'termination': 'exited', 'exitCode': 7.0},
        {'termination': 'timedOut', 'exitCode': 7},
        {'termination': 'PRIVATE', 'exitCode': 7},
      ]) {
        await check(ToolOutcomeDisposition.success, data, 'Exit unknown');
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual shell EVC keeps multiline pending evidence and adds only reported profile facts',
    (tester) async {
      const script =
          '  printf "%s\\n" "a && b"\n\n'
          'printf done | wc -c > result.txt\n';
      const arguments = <String, Object?>{
        'shellCommand': script,
        'workingDirectory': 'lib',
        'timeoutSeconds': 75,
      };
      const displayed =
          '  printf "%s\\\\n" "a && b"\n\n'
          'printf done | wc -c > result.txt\n';
      final source = _Source(_activity(arguments: arguments));
      await tester.pumpWidget(
        _host(Column(children: [compact(source), presentation(source)])),
      );
      final summary = find.text(
        'Run Command (shell): ${compactDisplayText(script, maximumCharacters: 240, quoted: true)}',
      );
      expect(summary, findsOneWidget);
      expect(find.text('Shell command (display escapes):'), findsOneWidget);
      expect(find.text(displayed), findsOneWidget);
      expect(find.textContaining('Program:'), findsNothing);
      expect(find.textContaining('Arguments (direct argv)'), findsNothing);
      expect(find.text('Working directory: "lib"'), findsOneWidget);
      expect(find.text('Timeout seconds: 75'), findsOneWidget);
      expect(source.subscriptions, 2);
      final summaryElement = tester.element(summary);
      final scriptElement = tester.element(find.text(displayed));
      final compactText = find.descendant(
        of: find.byType(ToolActivityCompactHost),
        matching: find.byType(Text),
      );
      for (final stage in const [
        (kind: ToolActivityKind.prepared, label: 'Prepared'),
        (
          kind: ToolActivityKind.approvalRequested,
          label: 'Waiting for approval',
        ),
        (kind: ToolActivityKind.executionStarted, label: 'Running'),
      ]) {
        source.value = _activity(arguments: arguments, kind: stage.kind);
        source.notifyListeners();
        await tester.pumpAndSettle();
        expect(find.text('Status: ${stage.label}'), findsOneWidget);
        expect(find.text('Tool delivery: Pending'), findsOneWidget);
        expect(find.text('Process termination: Not reported'), findsOneWidget);
        expect(find.textContaining('Shell profile:'), findsNothing);
        expect(find.textContaining('Interpreter:'), findsNothing);
        expect(find.textContaining('Dialect:'), findsNothing);
        expect(compactText, findsOneWidget);
        expect(tester.element(summary), same(summaryElement));
        expect(tester.element(find.text(displayed)), same(scriptElement));
      }
      source.value = _activity(
        arguments: arguments,
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.success,
        data: {
          'executionForm': 'shell',
          ...arguments,
          'shellProfile': {
            'profileId': 'selected-profile',
            'interpreter': '/usr/bin/bash',
            'dialect': 'posix',
          },
          'termination': 'exited',
          'exitCode': 7,
          'stdout': 'PRIVATE-OUTPUT',
          'stderr': '',
          'stdoutTruncated': false,
          'stderrTruncated': false,
          'captureState': 'complete',
        },
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Status: Completed'), findsOneWidget);
      expect(find.text('Tool delivery: success'), findsOneWidget);
      expect(find.text('Process termination: exited'), findsOneWidget);
      expect(find.text('Exit code: 7'), findsOneWidget);
      expect(find.text('Shell profile: "selected-profile"'), findsOneWidget);
      expect(find.text('Interpreter: "/usr/bin/bash"'), findsOneWidget);
      expect(find.text('Dialect: "posix"'), findsOneWidget);
      expect(find.textContaining('PRIVATE'), findsNothing);
      expect(find.textContaining('Succeeded'), findsNothing);
      expect(find.text('Exit 7'), findsOneWidget);
      expect(tester.element(summary), same(summaryElement));
      expect(tester.element(find.text(displayed)), same(scriptElement));
      expect(source.value.canonicalArguments, arguments);
      expect(source.value.outcome!.hostData['shellCommand'], script);
      expect(source.subscriptions, 2);
      expect(find.byType(TextButton), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(source.listening, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact shell summary is bounded and escaped without requiring program',
    (tester) async {
      final script =
          'printf "a"\\n\n\r\t\u001b[31m\u202E\u200B'
          '${'x' * 1000}PRIVATE-SUFFIX';
      final source = _Source(
        _activity(
          arguments: {
            'shellCommand': script,
            'workingDirectory': '',
            'timeoutSeconds': 120,
          },
        ),
      );
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_host(compact(source)));
      expect(find.byType(Text), findsOneWidget);
      final text = tester.widget<Text>(find.byType(Text)).data!;
      expect(
        text,
        startsWith(
          r'Run Command (shell): "printf \"a\"\\n\n\r\t\u001B[31m\u202E\u200B',
        ),
      );
      expect(text, endsWith('..."'));
      expect(text.length, lessThanOrEqualTo(261));
      expect(text, isNot(contains('PRIVATE-SUFFIX')));
      for (final control in ['\n', '\r', '\t', '\u001b', '\u202E', '\u200B']) {
        expect(text, isNot(contains(control)));
      }
      expect(find.textContaining('Program:'), findsNothing);
      expect(find.text('Factual tool fallback'), findsNothing);
      expect(source.value.canonicalArguments['shellCommand'], script);
      source.value = _activity(
        arguments: source.value.canonicalArguments,
        kind: ToolActivityKind.completed,
        disposition: ToolOutcomeDisposition.failure,
        data: {
          'termination': 'exited',
          'exitCode': 0,
          'captureState': 'failed',
        },
        content: 'PRIVATE capture error',
      );
      source.notifyListeners();
      await tester.pumpAndSettle();
      final label = find.text(
        'Tool failed \u00b7 Exit 0 \u00b7 Capture unconfirmed',
      );
      expect(
        tester.getBottomLeft(label).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text(text)).dy),
      );
      expect(find.textContaining('PRIVATE'), findsNothing);
      expect(find.byType(Text), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rich shell display preserves lines and visibly distinguishes unsafe controls from literals',
    (tester) async {
      const script =
          '  echo "quoted"\n\t\u001b[31m\u202E\u200B\\n\r\n'
          '\nlast \u0004';
      const displayed =
          '  echo "quoted"\n'
          r'\t\u001B[31m\u202E\u200B\\n\r'
          '\n\nlast \\u0004';
      const profile = 'selected\n\u202E';
      final source = _Source(
        _activity(
          arguments: {
            'shellCommand': script,
            'workingDirectory': '',
            'timeoutSeconds': 30,
          },
          kind: ToolActivityKind.completed,
          disposition: ToolOutcomeDisposition.success,
          data: {
            'executionForm': 'shell',
            'shellCommand': script,
            'shellProfile': {
              'profileId': profile,
              'interpreter': '/bin/sh\u001b',
              'dialect': 'posix\r',
            },
            'termination': 'timedOut',
            'exitCode': null,
          },
        ),
      );
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_host(presentation(source)));
      expect(find.text(displayed), findsOneWidget);
      expect(find.text(r'Shell profile: "selected\n\u202E"'), findsOneWidget);
      expect(find.text(r'Interpreter: "/bin/sh\u001B"'), findsOneWidget);
      expect(find.text(r'Dialect: "posix\r"'), findsOneWidget);
      expect(find.text('Process termination: timedOut'), findsOneWidget);
      expect(find.text('Exit code: Not reported'), findsOneWidget);
      for (final Text text in tester.widgetList<Text>(find.byType(Text))) {
        expect(text.data, isNot(contains('\u001b')));
        expect(text.data, isNot(contains('\u202E')));
        expect(text.data, isNot(contains('\u200B')));
        expect(text.data, isNot(contains('\r')));
      }
      expect(source.value.canonicalArguments['shellCommand'], script);
      expect(source.value.outcome!.hostData['shellCommand'], script);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual EVC escapes metadata and omits duplicate plaintext model output',
    (tester) async {
      const String unsafe = 'a\n\r\t\u001b[31m\u202E\u200B\\n';
      final String escaped = inspectionDisplayText(unsafe);
      final _Source source = _Source(
        _activity(
          kind: ToolActivityKind.completed,
          disposition: ToolOutcomeDisposition.success,
          arguments: {
            'program': unsafe,
            'arguments': [unsafe, '', 'x && y'],
            'workingDirectory': unsafe,
            'timeoutSeconds': 30,
          },
          data: {
            'termination': 'timedOut',
            'exitCode': null,
            'stdout': '$unsafe${'x' * 5000}HIDDEN-END',
            'stderr': unsafe,
            'stdoutTruncated': true,
            'stderrTruncated': false,
          },
        ),
      );
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(_host(presentation(source)));
      expect(find.text('Program: "$escaped"'), findsOneWidget);
      expect(find.text('[0]: "$escaped"'), findsOneWidget);
      expect(find.text('[1]: ""'), findsOneWidget);
      expect(find.text('[2]: "x && y"'), findsOneWidget);
      expect(find.text('Working directory: "$escaped"'), findsOneWidget);
      expect(find.text('Process termination: timedOut'), findsOneWidget);
      expect(find.text('Tool delivery: success'), findsOneWidget);
      expect(find.text('Exit code: Not reported'), findsOneWidget);
      expect(find.textContaining('Bounded model result'), findsNothing);
      expect(find.textContaining('stdout'), findsNothing);
      expect(find.textContaining('stderr'), findsNothing);
      expect(find.textContaining('HIDDEN-END'), findsNothing);
      for (final Text text in tester.widgetList<Text>(find.byType(Text))) {
        expect(text.data, isNot(contains('\u001b')));
        expect(text.data, isNot(contains('\u202E')));
        expect(text.data, isNot(contains('\n')));
      }
      expect(source.value.canonicalArguments['program'], unsafe);
      expect(
        source.value.outcome!.hostData['stdout'],
        '$unsafe${'x' * 5000}HIDDEN-END',
      );
      expect(source.value.outcome!.hostData['stderr'], unsafe);
      expect(source.value.outcome!.hostData['stdoutTruncated'], isTrue);
      expect(source.value.outcome!.modelContent, 'Tool outcome.');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'actual EVC preserves empty, whitespace and quoted argument boundaries',
    (tester) async {
      const List<String> argv = [
        '',
        '   ',
        'value ',
        ' value',
        '"',
        r'\"',
        'x && y',
      ];
      final _Source source = _Source(
        _activity(
          arguments: {
            'program': ' program" ',
            'arguments': argv,
            'workingDirectory': r' directory\" ',
            'timeoutSeconds': 30,
          },
        ),
      );
      await tester.pumpWidget(_host(presentation(source)));
      for (final String line in [
        '[0]: ""',
        '[1]: "   "',
        '[2]: "value "',
        '[3]: " value"',
        r'[4]: "\""',
        r'[5]: "\\\""',
        '[6]: "x && y"',
        r'Program: " program\" "',
        r'Working directory: " directory\\\" "',
      ]) {
        expect(find.text(line), findsOneWidget);
      }
      expect(find.textContaining('Arguments (direct argv)'), findsOneWidget);
      expect(source.value.canonicalArguments['arguments'], orderedEquals(argv));
      expect(tester.takeException(), isNull);
    },
  );
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

ToolInvocationActivity _activity({
  int proposalSequence = 1,
  ToolActivityKind kind = ToolActivityKind.prepared,
  bool progress = false,
  ToolOutcomeDisposition? disposition,
  Map<String, Object?>? arguments,
  Map<String, Object?> data = const {},
  String content = 'Tool outcome.',
}) => ToolInvocationActivity(
  id: ToolInvocationId('command-1'),
  preparedSequence: proposalSequence + 10,
  modelInvocationId: ModelInvocationId('model-1'),
  proposalSequence: proposalSequence,
  toolId: runCommandToolId,
  alias: 'run_command',
  providerCallId: 'call-1',
  canonicalArguments:
      arguments ??
      {
        'program': 'dart',
        'arguments': ['test', 'a b; c'],
        'workingDirectory': '',
        'timeoutSeconds': 120,
      },
  changes: [
    ToolActivityChange(sequence: proposalSequence + 10, kind: kind),
    if (progress)
      ToolActivityChange(
        sequence: proposalSequence + 11,
        kind: ToolActivityKind.progress,
      ),
  ],
  outcome: disposition == null
      ? null
      : ToolOutcomeActivity(
          disposition: disposition,
          failureKind: disposition == ToolOutcomeDisposition.failure
              ? ToolFailureKind.domain
              : null,
          effectCertainty: EffectCertainty.uncertain,
          modelContent: content,
          hostData: data,
        ),
);

class _Source extends ChangeNotifier implements ToolActivityInspectionSource {
  _Source(this.value);

  @override
  final SessionId sessionId = SessionId('session');
  @override
  final RunId runId = RunId('run');
  ToolInvocationActivity value;
  int reads = 0;
  int subscriptions = 0;
  bool get listening => hasListeners;

  @override
  ToolInvocationActivity get snapshot {
    reads++;
    return value;
  }

  @override
  void addListener(VoidCallback listener) {
    subscriptions++;
    super.addListener(listener);
  }
}
