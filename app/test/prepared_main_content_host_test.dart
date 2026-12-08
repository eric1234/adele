import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/presentation_preference_key.dart';
import 'package:adele_desktop/editor/native_rich_document_editor.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/contribution_bridge.dart';
import 'package:adele_desktop/frontend/environment_capability_access_bridge.dart';
import 'package:adele_desktop/frontend/main_content_bridge.dart';
import 'package:adele_desktop/frontend/prepared_frontend.dart';
import 'package:adele_desktop/frontend/prepared_main_content_host.dart';
import 'package:adele_desktop/frontend/prepared_session_services.dart';
import 'package:adele_desktop/frontend/rich_document_editor_bridge.dart';
import 'package:adele_desktop/frontend/session_feedback_bridge.dart';
import 'package:adele_desktop/frontend/session_presentation_lifecycle_bridge.dart';
import 'package:adele_desktop/frontend/structured_bridge_data.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:adele_ui/main_content_bridge.dart' as public_bridge;
import 'package:contract_codegen/contract_codegen.dart';
import 'package:dart_eval/dart_eval.dart';
import 'package:dart_eval/dart_eval_bridge.dart';
import 'package:dart_eval/stdlib/core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_eval/flutter_eval.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import 'support/project_provider.dart';
import 'support/selection_sessions.dart';

const _library = 'package:prepared_panes/main.dart';
final _extensionId = ExtensionId('test.prepared-panes');
final _commandId = CommandId('test.open-prepared-input');

void main() {
  late Directory temporary;
  late File artifact;
  late Program program;
  var sequence = 0;

  setUpAll(() async {
    temporary = await Directory.systemTemp.createTemp('prepared-main-content-');
    program =
        (Compiler()
              ..addPlugin(flutterEvalPlugin)
              ..addPlugin(const MainContentDeclarations())
              ..addPlugin(const ContributionDeclarations())
              ..addPlugin(const EnvironmentCapabilityAccessDeclarations())
              ..addPlugin(const RichDocumentEditorDeclarations())
              ..addPlugin(const SessionFeedbackDeclarations())
              ..addPlugin(const SessionPresentationLifecycleDeclarations())
              ..entrypoints.add(_library))
            .compile({
              'prepared_panes': {'main.dart': _source},
              'adele_contract': {
                'adele_contract.dart': evalContractSupportSource,
              },
              'adele_ui': {
                for (final library in [
                  'main_content_bridge',
                  'contribution_bridge',
                  'environment_capability_bridge',
                  'rich_document_editor_bridge',
                  'session_feedback_bridge',
                  'session_presentation_lifecycle_bridge',
                ])
                  '$library.dart': await File(
                    '../packages/ui/lib/$library.dart',
                  ).readAsString(),
              },
            });
    artifact = await File(
      '${temporary.path}/panes.evc',
    ).writeAsBytes(program.write());
  });
  tearDownAll(() => temporary.delete(recursive: true));

  late ExtensionRegistry extensions;
  late Session session;
  setUp(() {
    extensions = ExtensionRegistry();
    session = Session(
      id: SessionId('session'),
      taskId: TaskId('task'),
      strategyId: OrchestrationStrategyId('test.strategy'),
    );
    extensions.register(
      point: mainContentContributions,
      id: ExtensionId('test.independent'),
      value: MainContentContribution(
        order: 100,
        attach: (access) => access.open(
          MainContentPane(
            id: 'independent',
            title: 'Independent',
            createPresentation: () => const Text('Independent content'),
          ),
        ),
      ),
    );
  });

  Future<ApplicationFrontendBootstrap> activate({
    PreparedMainContentHost? host,
    String initialize = 'initializePanes',
    String entrypoint = 'buildPane',
    bool actionCommand = false,
    bool? defaultVisible,
    String? visibilityTarget,
    bool duplicateTarget = false,
    AdeleRuntime? runtime,
    String actionEntrypoint = 'buildInput',
    bool capabilityProbe = false,
    bool sessionFeedback = false,
    bool? richDocumentEditor,
    bool richOperation = false,
  }) async {
    final root = await Directory(
      '${temporary.path}/case-${sequence++}',
    ).create();
    final installation = await Directory('${root.path}/plugin').create();
    await artifact.copy('${installation.path}/frontend.evc');
    await File(
      '${installation.path}/adele_plugin.installation.json',
    ).writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': 'test.prepared',
          'version': '1',
          'displayName': 'Panes',
        },
        'components': {
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations': [
              {
                'role': 'mainContent',
                'extensionId': _extensionId.value,
                'order': 200,
                'library': _library,
                if (defaultVisible == null)
                  'initialize': initialize
                else
                  'rememberedVisibility': {
                    'paneId': 'review',
                    'title': 'Review',
                    'defaultVisible': defaultVisible,
                  },
                'entrypoint': entrypoint,
                'sessionFeedback': sessionFeedback,
                'richDocumentEditor': ?richDocumentEditor,
                if (richOperation)
                  'operations': {'rich': 'richEditorOperation'},
                if (capabilityProbe) ...{
                  for (final field in [
                    'capabilities',
                    'environmentReadCapabilities',
                    'environmentBufferedProcessCapabilities',
                  ])
                    field: [
                      {'id': 'test.contextual', 'majorVersion': 1},
                    ],
                  'operations': {
                    'read': 'readCapabilityOperation',
                    'process': 'processCapabilityOperation',
                  },
                },
                if (actionCommand)
                  'actions': [
                    {
                      'id': 'open',
                      'label': 'Open prepared input',
                      'entrypoint': actionEntrypoint,
                    },
                  ],
              },
              if (duplicateTarget)
                {
                  'role': 'mainContent',
                  'extensionId': _extensionId.value,
                  'order': 201,
                  'library': _library,
                  'initialize': initialize,
                  'entrypoint': entrypoint,
                },
            ],
            if (actionCommand ||
                visibilityTarget != null ||
                defaultVisible != null)
              'extensions': [
                if (defaultVisible != null || visibilityTarget != null)
                  PreparedMainContentVisibilityCommandExtension(
                    extensionId: ExtensionId('test.toggle-review-command'),
                    commandId: _commandId,
                    label: 'Toggle Review',
                    mainContentExtensionId: ExtensionId(
                      visibilityTarget ?? _extensionId.value,
                    ),
                  ).toJson(),
                if (actionCommand)
                  PreparedMainContentActionCommandExtension(
                    extensionId: ExtensionId('test.prepared-input-command'),
                    commandId: _commandId,
                    mainContentExtensionId: _extensionId,
                    actionId: 'open',
                  ).toJson(),
              ],
          },
        },
      }),
    );
    final catalog = await PreparedPluginCatalog.discover(root.path);
    expect(catalog.issues, isEmpty);
    final bootstrap = ApplicationFrontendBootstrap(
      extensions: extensions,
      mainContentHost: host,
      sessionServices: runtime == null
          ? null
          : PreparedSessionServices(
              extensions: extensions,
              backends: runtime.plugins,
              lifecycle: runtime.lifecycle,
              controllerForSession: (_, _) =>
                  throw StateError('Unexpected execution grant'),
              inspectActivity: (_, _) => false,
              isCurrent: (_) => true,
            ),
    );
    addTearDown(bootstrap.close);
    await bootstrap.start(catalog);
    return bootstrap;
  }

  Widget host({
    Session? current,
    bool Function()? isCurrent,
    ExtensionRegistry? registry,
    MainContentActionCoordinator? actionCoordinator,
  }) => MaterialApp(
    home: Scaffold(
      body: MainContentHost(
        session: current ?? session,
        extensions: registry ?? extensions,
        isCurrent: isCurrent,
        actionCoordinator: actionCoordinator,
      ),
    ),
  );

  test('public stubs and declarations do not provide native access', () {
    expect(public_bridge.readMainContentPanes, throwsUnsupportedError);
    expect(public_bridge.readMainContentContext, throwsUnsupportedError);
    expect(public_bridge.readMainContentPaneId, throwsUnsupportedError);
    expect(
      () => public_bridge.openMainContentPane('a', 'A', true),
      throwsUnsupportedError,
    );
    expect(
      () => public_bridge.setMainContentPaneTitle('a', 'A'),
      throwsUnsupportedError,
    );
    expect(
      () => public_bridge.setMainContentPaneOrder(['a']),
      throwsUnsupportedError,
    );
    expect(
      () => public_bridge.removeMainContentPane('a'),
      throwsUnsupportedError,
    );
    expect(
      () => public_bridge.focusMainContentPane('a', true),
      throwsUnsupportedError,
    );
    expect(
      () => const MainContentDeclarations().configureForRuntime(
        Runtime.ofProgram(program),
      ),
      throwsUnsupportedError,
    );
  });

  for (final scenario in ['missing', 'dynamic', 'ambiguous']) {
    test(
      'visibility adapter rejects $scenario sibling before registration',
      () async {
        final bootstrap = await activate(
          defaultVisible: scenario == 'dynamic' ? null : false,
          visibilityTarget: scenario == 'missing'
              ? 'test.missing'
              : _extensionId.value,
          duplicateTarget: scenario == 'ambiguous',
        );
        expect(
          bootstrap.generations.single.state,
          InstalledFrontendState.failed,
        );
        expect(extensions.discover(commandContributions), isEmpty);
        expect(extensions.discover(mainContentContributions), hasLength(1));
      },
    );
  }

  group('remembered singleton', () {
    late AdeleRuntime runtime;
    late SelectionGraph graph;
    late Directory source;
    late Database inspection;
    late PreparedMainContentHost prepared;
    late List<_Binding> records;
    final key = PresentationPreferenceKey(_extensionId.value, 'visible');
    const table = 'adele_presentation_preferences';
    Future<Project> open() async {
      runtime = AdeleRuntime();
      addTearDown(runtime.close);
      final provider = TestProjectProvider(runtime.registry);
      addTearDown(provider.close);
      return runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: runtime.lifecycle.resolveProjectProvider(provider.providerId),
      );
    }

    setUp(() async {
      source = await Directory(
        '${temporary.path}/project-${sequence++}',
      ).create();
      final project = await open();
      graph = await createSelectionSessions(
        runtime,
        project,
        session.strategyId,
      );
      session = graph.session;
      inspection = sqlite3.open(
        runtime.lifecycle.databaseForSession(session.id)!.path,
      );
      addTearDown(inspection.close);
      records = [];
      prepared = _recordingHost(records);
    });
    Future<ApplicationFrontendBootstrap> start(
      WidgetTester tester, {
      bool visible = false,
      bool hook = false,
    }) async => (await tester.runAsync(
      () => activate(
        host: prepared,
        defaultVisible: visible,
        entrypoint: hook ? 'buildHookPane' : 'buildPane',
        runtime: runtime,
      ),
    ))!;
    Future<void> mount(WidgetTester tester, [Session? current]) async {
      await tester.pumpWidget(
        host(current: current, actionCoordinator: prepared.actionCoordinator),
      );
      await tester.pumpAndSettle();
    }

    ResolvedCommand command() =>
        CommandResolver(extensions).resolve(_commandId);
    ExtensionBinding<MainContentContribution> target() => extensions
        .discover(mainContentContributions)
        .singleWhere((e) => e.id == _extensionId);
    bool? stored() =>
        runtime.lifecycle.presentationPreferences.readBool(session, key);
    testWidgets(
      'lazily opens one fresh pane and restores independent Session choices after reopen',
      (tester) async {
        final first = await start(tester);
        final toggle = command();
        expect(toggle.availability, CommandAvailability.hidden);
        await mount(tester);
        final capture = prepared.visibilityFor(target())!;
        expect(toggle.availability, CommandAvailability.enabled);
        await capture.setVisible(false);
        expect(inspection.select('SELECT * FROM $table'), isEmpty);
        expect(records, isEmpty);
        final neighbor = tester.element(find.text('Independent content'));
        await toggle.invoke();
        await tester.pumpAndSettle();
        expect(stored(), isTrue);
        expect(find.text('body review'), findsOneWidget);
        final original = records.single;
        expect(
          original.call('open', [$String('b'), $String('B'), $bool(true)]),
          isFalse,
        );
        expect(original.call('remove', [$String('review')]), isFalse);
        await capture.setVisible(true);
        expect(records.single, same(original));
        await toggle.invoke();
        await tester.pumpAndSettle();
        expect(find.text('Review'), findsNothing);
        expect(
          tester.element(find.text('Independent content')),
          same(neighbor),
        );
        expect(original.releases, 1);
        expect(original.active!(), isFalse);
        expect(original.call('context'), isEmpty);
        await toggle.invoke();
        await tester.pumpAndSettle();
        expect(
          records.last.runtimes.single,
          isNot(same(original.runtimes.single)),
        );
        expect(original.call('context'), isEmpty);
        expect(records.last.call('paneId'), 'review');
        await mount(tester, graph.otherSession);
        expect(find.text('Review'), findsNothing);
        await expectLater(capture.setVisible(false), throwsStateError);
        await mount(tester);
        expect(find.text('Review'), findsOneWidget);
        expect(inspection.select('SELECT * FROM $table'), hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          await first.close();
          await runtime.close();
          await open();
        });
        session = runtime.store.session(session.id)!;
        prepared = _recordingHost(records);
        await start(tester);
        await mount(tester);
        expect(find.text('body review'), findsOneWidget);
        expect(stored(), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'live windows do not follow writes, including an unchanged database write',
      (tester) async {
        final other = _recordingHost([]);
        await start(tester);
        final firstRegistry = extensions;
        final first = command();
        extensions = ExtensionRegistry();
        await tester.runAsync(
          () => activate(host: other, defaultVisible: false, runtime: runtime),
        );
        final second = command();
        await tester.pumpWidget(
          MaterialApp(
            home: Column(
              children: [
                for (final (registry, window) in [
                  (firstRegistry, prepared),
                  (extensions, other),
                ])
                  Expanded(
                    child: MainContentHost(
                      session: session,
                      extensions: registry,
                      actionCoordinator: window.actionCoordinator,
                    ),
                  ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        await first.invoke();
        await tester.pumpAndSettle();
        expect(find.text('Review'), findsOneWidget);
        await second.invoke();
        await tester.pumpAndSettle();
        expect(find.text('Review'), findsNWidgets(2));
        expect(stored(), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'construction failure preserves the committed choice and neighbors',
      (tester) async {
        final duringBinding = <CommandAvailability>[];
        prepared = PreparedMainContentHost(
          createBinding:
              ({
                required installation,
                required descriptor,
                required session,
                required paneId,
              }) {
                duringBinding.add(command().availability);
                if (duringBinding.length == 2) {
                  throw StateError('private factory failure');
                }
                return null;
              },
        );
        await start(tester, visible: true);
        await mount(tester);
        // The first binding was constructed before this attachment settled.
        expect(duringBinding, [CommandAvailability.disabled]);
        expect(stored(), isNull);
        final toggle = command();
        final neighbor = tester.element(find.text('Independent content'));
        await toggle.invoke();
        await tester.pumpAndSettle();
        await toggle.invoke();
        await tester.pumpAndSettle();
        expect(stored(), isTrue);
        expect(prepared.visibilityFor(target())!.visible, isTrue);
        expect(
          find.text('Main Content presentation is unavailable.'),
          findsOneWidget,
        );
        expect(find.text('body review'), findsNothing);
        expect(
          tester.element(find.text('Independent content')),
          same(neighbor),
        );
        await toggle.invoke();
        await tester.pumpAndSettle();
        expect(stored(), isFalse);
        await toggle.invoke();
        await tester.pumpAndSettle();
        expect(find.text('body review'), findsOneWidget);
        expect(duringBinding, everyElement(CommandAvailability.disabled));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'a retained hidden frontend cannot acquire a pane or remember a change',
      (tester) async {
        final bootstrap = await start(tester);
        await mount(tester);
        final capture = prepared.visibilityFor(target())!;
        bootstrap.retainPresentations();
        expect(command().availability, CommandAvailability.disabled);
        await expectLater(capture.setVisible(true), throwsStateError);
        expect(records, isEmpty);
        expect(stored(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'read failure is not a default; passive availability does not reread storage',
      (tester) async {
        await start(tester, visible: true);
        await mount(tester);
        expect(find.text('body review'), findsOneWidget);
        expect(stored(), isNull);
        inspection.execute('ALTER TABLE $table RENAME TO missing_preferences');
        expect(command().availability, CommandAvailability.enabled);
        await mount(tester, graph.otherSession);
        expect(
          find.text('Remembered Main Content visibility is unavailable.'),
          findsOneWidget,
        );
        expect(command().availability, CommandAvailability.disabled);
        expect(find.text('Review'), findsNothing);
        expect(find.text('Independent content'), findsOneWidget);
        expect(records, hasLength(1));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'targeted settlement gates input, recovers from refusal, hook and storage failures',
      (tester) async {
        await start(tester, visible: true, hook: true);
        await mount(tester);
        final record = records.single;
        final body = tester.element(find.text('body review'));
        await tester.enterText(find.byType(TextField), 'unsaved local input');
        final input = tester.widget<EditableText>(find.byType(EditableText));
        final toggle = command();
        expect(stored(), isNull);
        for (final reason in ['refuse', 'fail', 'storage', 'accept']) {
          record.call('decision', [$String(reason)]);
          if (reason == 'storage') {
            inspection.execute(
              "CREATE TRIGGER rejecting BEFORE INSERT ON $table BEGIN SELECT RAISE(ABORT, 'refused'); END",
            );
          }
          final hide = toggle.invoke();
          final checked = reason == 'accept'
              ? hide
              : expectLater(
                  hide,
                  throwsA(
                    reason == 'storage'
                        ? isA<SqliteException>()
                        : isA<StateError>(),
                  ),
                );
          expect(toggle.availability, CommandAvailability.disabled);
          await expectLater(
            toggle.invoke(),
            throwsA(isA<CommandUnavailable>()),
          );
          await expectLater(
            prepared.prepareToDeactivate(session),
            throwsStateError,
          );
          await tester.pump();
          expect(
            tester
                .widgetList<IgnorePointer>(
                  find.ancestor(
                    of: find.text('body review'),
                    matching: find.byType(IgnorePointer),
                  ),
                )
                .any((widget) => widget.ignoring),
            isTrue,
          );
          await tester.tap(find.byType(TextField), warnIfMissed: false);
          await tester.pump();
          expect(input.focusNode.hasFocus, isFalse);
          expect(stored(), isNull);
          await tester.pump(const Duration(milliseconds: 50));
          await checked;
          await tester.pumpAndSettle();
          if (reason == 'storage') inspection.execute('DROP TRIGGER rejecting');
          if (reason != 'accept') {
            expect(tester.element(find.text('body review')), same(body));
            expect(input.controller.text, 'unsaved local input');
            expect(record.releases, 0);
            expect(stored(), isNull);
          }
          expect(toggle.availability, CommandAvailability.enabled);
        }
        expect(stored(), isFalse);
        expect(record.releases, 1);
        expect(find.text('Review'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    for (final fence in ['reattach', 'raw retirement', 'exit', 'shutdown']) {
      testWidgets('pending hide cannot publish after $fence', (tester) async {
        final bootstrap = await start(tester, visible: true, hook: true);
        await mount(tester);
        final toggle = command();
        final callback = toggle.binding.value.invoke;
        final binding = target();
        final old = prepared.visibilityFor(binding)!;
        final failed = expectLater(toggle.invoke(), throwsStateError);
        Future<bool>? exit;
        switch (fence) {
          case 'reattach':
            await tester.pumpWidget(const SizedBox.shrink());
            await mount(tester);
            expect(prepared.visibilityFor(target()), isNot(same(old)));
          case 'raw retirement':
            final registration = bootstrap.generations.single.registrations
                .singleWhere((r) => r.owns(binding));
            final retirement = registration.close();
            expect(CommandResolver(extensions).discover(), isEmpty);
            await retirement;
            final replacement = await start(tester, visible: true);
            expect(
              replacement.generations.single.state,
              InstalledFrontendState.active,
            );
            await tester.pump();
            expect(target().isSameRegistration(binding), isFalse);
            expect(
              command().binding.isSameRegistration(toggle.binding),
              isFalse,
            );
            await expectLater(
              Future<void>.sync(callback),
              throwsA(isA<CommandUnavailable>()),
            );
            await expectLater(old.setVisible(false), throwsStateError);
          case 'exit':
            exit = prepared.prepareToExit(confirmActiveWork: () async => false);
          case 'shutdown':
            await prepared.stopOperations();
        }
        await tester.pump(const Duration(milliseconds: 50));
        await failed;
        if (exit != null) expect(await exit, isFalse);
        expect(stored(), isNull);
        if (fence != 'shutdown') {
          expect(prepared.visibilityFor(target())!.visible, isTrue);
          expect(command().availability, CommandAvailability.enabled);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
    testWidgets(
      'Command retirement preserves pane and explicit captured setter',
      (tester) async {
        final bootstrap = await start(tester, visible: true, hook: true);
        await mount(tester);
        final toggle = command();
        final capture = prepared.visibilityFor(target())!;
        final pending = expectLater(toggle.invoke(), throwsStateError);
        await bootstrap.generations.single.retire(
          commandContributions,
          toggle.binding.id,
        );
        expect(toggle.binding.validate, throwsA(isA<StaleExtensionBinding>()));
        await tester.pump(const Duration(milliseconds: 50));
        await pending;
        expect(records.single.active!(), isTrue);
        expect(stored(), isNull);
        final hide = capture.setVisible(false);
        await tester.pump(const Duration(milliseconds: 50));
        await hide;
        expect(stored(), isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  for (final missing in ['initialize', 'entrypoint']) {
    test(
      'activation validates $missing without invoking initialization',
      () async {
        var acquisitions = 0;
        final bootstrap = await activate(
          initialize: missing == 'initialize' ? 'missing' : 'initializePanes',
          entrypoint: missing == 'entrypoint' ? 'missing' : 'buildPane',
          host: PreparedMainContentHost(
            createBinding:
                ({
                  required installation,
                  required descriptor,
                  required session,
                  required paneId,
                }) {
                  acquisitions++;
                  return null;
                },
          ),
        );
        expect(
          bootstrap.generations.single.state,
          InstalledFrontendState.failed,
        );
        expect(extensions.discover(mainContentContributions), hasLength(1));
        expect(acquisitions, 0);
      },
    );
  }

  testWidgets(
    'default host mounts pure Flutter panes and preserves existing content',
    (tester) async {
      final bootstrap = await tester.runAsync(activate);
      expect(
        bootstrap!.generations.single.state,
        InstalledFrontendState.active,
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      final element = tester.element(find.text('body a'));
      _press(tester, 'Open from a');
      await tester.pumpAndSettle();
      expect(find.text('body b'), findsOneWidget);
      _press(tester, 'Rename a');
      await tester.pumpAndSettle();
      expect(find.text('Renamed a'), findsOneWidget);
      expect(tester.element(find.text('body a')), same(element));
      expect(find.text('Independent content'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'context-only prepared panes receive canonical Environment identity without materialization',
    (tester) async {
      final runtime = AdeleRuntime();
      addTearDown(runtime.close);
      final project = Project(
        id: ProjectId('project'),
        sourceLocation: Uri.parse('file:///context-only'),
      );
      final task = Task(
        id: session.taskId,
        projectId: project.id,
        title: 'Task',
      );
      Environment environment(String id, EnvironmentRole role) => Environment(
        id: EnvironmentId(id),
        taskId: task.id,
        role: role,
        providerId: ProviderId('test.unavailable-provider'),
        providerState: const {},
      );
      final primary = environment('primary', EnvironmentRole.primary);
      final additional = environment(
        'canonical-additional',
        EnvironmentRole.additional,
      );
      runtime.store.publishRestoredProject(
        project: project,
        tasks: [task],
        environments: [primary, additional],
        sessions: [session],
        authorities: [(session.id, additional.id)],
        runRecords: [],
      );
      await tester.runAsync(
        () => activate(
          host: PreparedMainContentHost(
            environmentRuntime: runtime.lifecycle.environmentRuntime,
          ),
          initialize: 'initializeContextPane',
          entrypoint: 'buildContextPane',
        ),
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.text('Captured canonical-additional'), findsOneWidget);
      expect(
        find.text('Environment canonical-additional; pane context'),
        findsOneWidget,
      );
      expect(find.text('Independent content'), findsOneWidget);
      expect(
        runtime.registry.providersFor(environmentProviderCapability),
        isEmpty,
      );
      for (final environment in [primary, additional]) {
        expect(
          runtime.lifecycle.environmentRuntime.currentMaterialization(
            environment.id,
          ),
          isNull,
        );
      }
      expect(runtime.store.runsForSession(session.id), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  for (final granted in [null, false, true]) {
    testWidgets(
      'rich-document editor pane admission requires opt-in $granted',
      (tester) async {
        final records = <_Binding>[];
        await tester.runAsync(
          () => activate(
            richDocumentEditor: granted,
            entrypoint: 'buildRichPane',
            host: _recordingHost(records),
          ),
        );
        expect(records, isEmpty);
        await tester.pumpWidget(host());
        await _frames(tester);
        expect(find.text('Independent content'), findsOneWidget);
        if (granted == true) {
          final editor = tester
              .widget<NativeRichDocumentEditorView>(
                find.byType(NativeRichDocumentEditorView),
              )
              .editor;
          final handle = records.single.call('currentRichHandle') as String;
          expect(editor.snapshot()['markdown'], 'draft a');
          expect(
            (records.single.call('snapshotRich', [$String(handle)])
                as Map)['markdown'],
            'draft a',
          );
          records.single.call('releaseRich', [$String(handle)]);
          expect(editor.isDisposed, isTrue);
          expect(
            () => records.single.call('snapshotRich', [$String(handle)]),
            throwsA(anything),
          );
        } else {
          expect(find.byType(NativeRichDocumentEditorView), findsNothing);
          expect(find.text('Frontend unavailable.'), findsOneWidget);
          expect(
            () => records.single.call('createRich', [$String('denied')]),
            throwsA(anything),
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await _frames(tester);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'initializer has no rich-document editor authority despite opt-in',
    (tester) async {
      final records = <_Binding>[];
      final bootstrap = await tester.runAsync(
        () => activate(
          richDocumentEditor: true,
          initialize: 'initializeRichEditor',
          entrypoint: 'buildRichPane',
          host: _recordingHost(records),
        ),
      );
      expect(
        bootstrap!.generations.single.state,
        InstalledFrontendState.active,
      );
      await tester.pumpWidget(host());
      await _frames(tester);
      expect(records, isEmpty);
      expect(find.byType(NativeRichDocumentEditorView), findsNothing);
      expect(find.text('Independent content'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'input actions and finite operations cannot inherit rich editors',
    (tester) async {
      final records = <_Binding>[];
      final prepared = _recordingHost(records);
      await tester.runAsync(
        () => activate(
          host: prepared,
          richDocumentEditor: true,
          richOperation: true,
          actionCommand: true,
          actionEntrypoint: 'buildRichInput',
          entrypoint: 'buildRichPane',
        ),
      );
      await tester.pumpWidget(
        host(actionCoordinator: prepared.actionCoordinator),
      );
      await _frames(tester);
      final editor = tester
          .widget<NativeRichDocumentEditorView>(
            find.byType(NativeRichDocumentEditorView),
          )
          .editor;
      final result = copyStructuredBridgeData(
        await records.single.runtimes.single.executeLib(
          _library,
          'invokeCapabilityOperation',
          [$String('rich')],
        ),
      );
      expect(result, {
        'ok': false,
        'message': 'Contribution operation is unavailable.',
      });
      await CommandResolver(extensions).resolve(_commandId).invoke();
      await _frames(tester);
      expect(find.text('Unexpected rich input'), findsNothing);
      expect(find.text('Frontend unavailable.'), findsOneWidget);
      expect(find.byType(NativeRichDocumentEditorView), findsOneWidget);
      expect(editor.isDisposed, isFalse);
      expect(editor.snapshot()['markdown'], 'draft a');
      await tester.pumpWidget(const SizedBox.shrink());
      await _frames(tester);
      expect(editor.isDisposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('rich editor handles stay in their exact pane runtime', (
    tester,
  ) async {
    final records = <_Binding>[];
    await tester.runAsync(
      () => activate(
        host: _recordingHost(records),
        richDocumentEditor: true,
        entrypoint: 'buildRichPane',
      ),
    );
    await tester.pumpWidget(host());
    await _frames(tester);
    final first = records.single;
    final firstHandle = first.call('currentRichHandle') as String;
    final firstEditor = tester
        .widget<NativeRichDocumentEditorView>(
          find.byType(NativeRichDocumentEditorView),
        )
        .editor;
    expect(
      first.call('open', [$String('b'), $String('B'), $bool(true)]),
      isTrue,
    );
    await _frames(tester);
    final second = records.last;
    final secondHandle = second.call('currentRichHandle') as String;
    expect(secondHandle, isNot(firstHandle));
    expect(
      () => second.call('snapshotRich', [$String(firstHandle)]),
      throwsA(anything),
    );
    expect(second.call('remove', [$String('a')]), isTrue);
    expect(firstEditor.isDisposed, isTrue);
    expect(
      second.call('open', [$String('a'), $String('A'), $bool(true)]),
      isTrue,
    );
    await _frames(tester);
    final replacement = records.last;
    expect(replacement.runtimes.single, isNot(same(first.runtimes.single)));
    expect(
      () => first.call('snapshotRich', [$String(firstHandle)]),
      throwsA(anything),
    );
    expect(
      () => replacement.call('snapshotRich', [$String(firstHandle)]),
      throwsA(anything),
    );
    expect(
      (second.call('snapshotRich', [$String(secondHandle)]) as Map)['markdown'],
      'draft b',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await _frames(tester);
    expect(tester.takeException(), isNull);
  });

  for (final retirement in [
    'raw registration',
    'frontend',
    'host',
    'departure',
    'unmount',
    'failure',
    'exit retention',
  ]) {
    testWidgets('rich editor $retirement disposes its exact owner', (
      tester,
    ) async {
      final records = <_Binding>[];
      final prepared = _recordingHost(records);
      final bootstrap = (await tester.runAsync(
        () => activate(
          host: prepared,
          richDocumentEditor: true,
          entrypoint: 'buildRichPane',
        ),
      ))!;
      await tester.pumpWidget(host());
      await _frames(tester);
      final captured = records.single;
      final handle = captured.call('currentRichHandle') as String;
      final editor = tester
          .widget<NativeRichDocumentEditorView>(
            find.byType(NativeRichDocumentEditorView),
          )
          .editor;
      final activation = bootstrap.generations.single;
      switch (retirement) {
        case 'raw registration':
          final binding = extensions
              .discover(mainContentContributions)
              .singleWhere((entry) => entry.id == _extensionId);
          final registration = activation.registrations.singleWhere(
            (entry) => entry.owns(binding),
          );
          final closing = registration.close();
          expect(editor.isDisposed, isTrue);
          await closing;
        case 'frontend':
          await tester.runAsync(() {
            final closing = activation.close();
            expect(editor.isDisposed, isTrue);
            return closing;
          });
        case 'host':
          await tester.runAsync(() {
            final closing = prepared.close();
            expect(editor.isDisposed, isTrue);
            return closing;
          });
        case 'departure':
          prepared.unbind(session);
        case 'unmount':
          await tester.pumpWidget(const SizedBox.shrink());
        case 'failure':
          _press(tester, 'Fail rich pane');
          await _frames(tester);
          expect(find.text('Frontend unavailable.'), findsOneWidget);
        case 'exit retention':
          bootstrap.retainPresentations();
      }
      expect(editor.isDisposed, isTrue);
      expect(
        () => captured.call('snapshotRich', [$String(handle)]),
        throwsA(anything),
      );
      expect(
        () => captured.call('createRich', [$String('retired')]),
        throwsA(anything),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await _frames(tester);
      if (retirement == 'raw registration' || retirement == 'frontend') {
        final replacement = (await tester.runAsync(
          () => activate(
            host: prepared,
            richDocumentEditor: true,
            entrypoint: 'buildRichPane',
          ),
        ))!;
        expect(
          replacement.generations.single.state,
          InstalledFrontendState.active,
        );
        await tester.pumpWidget(host());
        await _frames(tester);
        final fresh = tester
            .widget<NativeRichDocumentEditorView>(
              find.byType(NativeRichDocumentEditorView),
            )
            .editor;
        expect(fresh, isNot(same(editor)));
        expect(fresh.isDisposed, isFalse);
        expect(
          () => records.last.call('snapshotRich', [$String(handle)]),
          throwsA(anything),
        );
        await tester.runAsync(activation.close);
        expect(fresh.isDisposed, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
        await _frames(tester);
        expect(fresh.isDisposed, isTrue);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final kind in ['Read', 'Process']) {
    testWidgets('initializer cannot acquire $kind access declared for panes', (
      tester,
    ) async {
      final records = <_Binding>[];
      await tester.runAsync(
        () => activate(
          initialize: 'initialize${kind}Capability',
          capabilityProbe: true,
          host: PreparedMainContentHost(
            createBinding:
                ({
                  required installation,
                  required descriptor,
                  required session,
                  required paneId,
                }) {
                  final record = _Binding(session, paneId);
                  records.add(record);
                  return record.binding;
                },
          ),
        ),
      );
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(records, isEmpty);
      expect(find.text('body a'), findsNothing);
      expect(find.text('Independent content'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'actions and finite operations cannot inherit pane $kind access',
      (tester) async {
        final records = <_Binding>[];
        final prepared = PreparedMainContentHost(
          createBinding:
              ({
                required installation,
                required descriptor,
                required session,
                required paneId,
              }) {
                final record = _Binding(session, paneId);
                records.add(record);
                return record.binding;
              },
        );
        await tester.runAsync(
          () => activate(
            host: prepared,
            capabilityProbe: true,
            actionCommand: true,
            actionEntrypoint: 'build${kind}CapabilityInput',
          ),
        );
        await tester.pumpWidget(
          host(actionCoordinator: prepared.actionCoordinator),
        );
        await tester.pumpAndSettle();
        final eval = records.single.runtimes.single;
        final operation = kind.toLowerCase();
        // A pane has the actual ABI, but declarations alone grant no host owner.
        expect(
          copyStructuredBridgeData(
            await eval.executeLib(_library, '${operation}Capability'),
          ),
          isNull,
        );
        final result =
            copyStructuredBridgeData(
                  await eval.executeLib(_library, 'invokeCapabilityOperation', [
                    $String(operation),
                  ]),
                )
                as Map;
        expect(result, {
          'ok': false,
          'message': 'Contribution operation is unavailable.',
        });
        await tester.pumpAndSettle();
        await CommandResolver(extensions).resolve(_commandId).invoke();
        await tester.pumpAndSettle();
        expect(find.text('Unexpected capability input'), findsNothing);
        expect(find.text('Frontend unavailable.'), findsOneWidget);
        expect(find.text('body a'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final granted in [false, true]) {
    testWidgets(
      'feedback pane is default denied and gracefully unbound (opt-in=$granted)',
      (tester) async {
        await tester.runAsync(
          () => activate(
            entrypoint: 'buildFeedbackPane',
            sessionFeedback: granted,
          ),
        );
        await tester.pumpWidget(host());
        await tester.pumpAndSettle();
        expect(
          find.text('Feedback unavailable a'),
          granted ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Frontend unavailable.'),
          granted ? findsNothing : findsOneWidget,
        );
        expect(find.text('Independent content'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('initializer does not receive a declared pane feedback bridge', (
    tester,
  ) async {
    final bindings = <_Binding>[];
    await tester.runAsync(
      () => activate(
        initialize: 'initializeFeedback',
        sessionFeedback: true,
        host: PreparedMainContentHost(
          createBinding:
              ({
                required installation,
                required descriptor,
                required session,
                required paneId,
              }) {
                final binding = _Binding(session, paneId);
                bindings.add(binding);
                return binding.binding;
              },
        ),
      ),
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(bindings, isEmpty);
    expect(find.text('body a'), findsNothing);
    expect(find.text('Independent content'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'input actions cannot inherit feedback declared for mounted panes',
    (tester) async {
      final prepared = PreparedMainContentHost();
      await tester.runAsync(
        () => activate(
          host: prepared,
          sessionFeedback: true,
          actionCommand: true,
          actionEntrypoint: 'buildFeedbackInput',
        ),
      );
      await tester.pumpWidget(
        host(actionCoordinator: prepared.actionCoordinator),
      );
      await tester.pumpAndSettle();
      final pane = tester.element(find.text('body a'));
      await CommandResolver(extensions).resolve(_commandId).invoke();
      await tester.pumpAndSettle();
      expect(find.text('Unexpected feedback input'), findsNothing);
      expect(find.text('Frontend unavailable.'), findsOneWidget);
      expect(tester.element(find.text('body a')), same(pane));
      expect(find.text('Independent content'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Main Content Command availability follows its exact mounted input host',
    (tester) async {
      final prepared = PreparedMainContentHost();
      final bootstrap = await tester.runAsync(
        () => activate(host: prepared, actionCommand: true),
      );
      expect(
        bootstrap!.generations.single.state,
        InstalledFrontendState.active,
      );
      final command = CommandResolver(extensions).resolve(_commandId);
      final availability = command.binding.value.availability;
      final callback = command.binding.value.invoke;
      expect(command.label, 'Open prepared input');
      expect(prepared.actionCoordinator.hasSession, isFalse);
      expect(command.availability, CommandAvailability.hidden);
      expect(availability(), CommandAvailability.hidden);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      await expectLater(
        Future<void>.sync(callback),
        throwsA(isA<CommandUnavailable>()),
      );

      await tester.pumpWidget(
        host(
          registry: ExtensionRegistry(),
          actionCoordinator: prepared.actionCoordinator,
        ),
      );
      await tester.pumpAndSettle();
      expect(prepared.actionCoordinator.hasSession, isTrue);
      expect(command.availability, CommandAvailability.disabled);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      expect(find.text('Prepared input session'), findsNothing);

      await tester.pumpWidget(
        host(actionCoordinator: prepared.actionCoordinator),
      );
      await tester.pumpAndSettle();
      final pane = tester.element(find.text('body a'));
      for (var i = 0; i < 3; i++) {
        expect(command.availability, CommandAvailability.enabled);
        expect(availability(), CommandAvailability.enabled);
      }
      expect(find.text('Prepared input session'), findsNothing);
      await command.invoke();
      expect(command.availability, CommandAvailability.disabled);
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      await expectLater(
        Future<void>.sync(callback),
        throwsA(isA<CommandUnavailable>()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Prepared input session'), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);
      expect(tester.element(find.text('body a')), same(pane));

      await tester.tap(find.byTooltip('Close input'));
      await tester.pumpAndSettle();
      expect(command.availability, CommandAvailability.enabled);
      _press(tester, 'Open prepared input');
      await tester.pumpAndSettle();
      expect(find.text('Prepared input session'), findsOneWidget);
      expect(command.availability, CommandAvailability.disabled);
      await tester.tap(find.byTooltip('Close input'));
      await tester.pumpAndSettle();
      expect(command.availability, CommandAvailability.enabled);
      expect(tester.element(find.text('body a')), same(pane));
      expect(find.text('Independent content'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(prepared.actionCoordinator.hasSession, isFalse);
      expect(command.availability, CommandAvailability.hidden);
      await expectLater(
        Future<void>.sync(callback),
        throwsA(isA<CommandUnavailable>()),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'failed prepared attachment disables its Command without failing activation',
    (tester) async {
      final coordinator = MainContentActionCoordinator();
      final prepared = PreparedMainContentHost(actionCoordinator: coordinator);
      expect(prepared.actionCoordinator, same(coordinator));
      final bootstrap = await tester.runAsync(
        () => activate(
          host: prepared,
          initialize: 'initializeFailure',
          actionCommand: true,
        ),
      );
      final command = CommandResolver(extensions).resolve(_commandId);
      await tester.pumpWidget(host(actionCoordinator: coordinator));
      await tester.pumpAndSettle();
      expect(
        bootstrap!.generations.single.state,
        InstalledFrontendState.active,
      );
      expect(bootstrap.generations.single.failure, isNull);
      expect(command.binding.validate, returnsNormally);
      expect(coordinator.hasSession, isTrue);
      expect(command.availability, CommandAvailability.disabled);
      expect(
        command.binding.value.availability(),
        CommandAvailability.disabled,
      );
      await expectLater(command.invoke(), throwsA(isA<CommandUnavailable>()));
      await expectLater(
        Future<void>.sync(command.binding.value.invoke),
        throwsA(isA<CommandUnavailable>()),
      );
      expect(find.text('Open prepared input'), findsNothing);
      expect(find.text('Prepared input session'), findsNothing);
      expect(find.text('Independent content'), findsOneWidget);
      await tester.pumpWidget(host(actionCoordinator: coordinator));
      await tester.pumpAndSettle();
      expect(command.availability, CommandAvailability.disabled);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  for (final retirement in ['command', 'target', 'raw target', 'frontend']) {
    testWidgets(
      'Main Content $retirement retirement fences Commands without retargeting',
      (tester) async {
        final prepared = PreparedMainContentHost();
        final bootstrap = (await tester.runAsync(
          () => activate(host: prepared, actionCommand: true),
        ))!;
        await tester.pumpWidget(
          host(actionCoordinator: prepared.actionCoordinator),
        );
        await tester.pumpAndSettle();
        final commands = CommandResolver(extensions);
        final captured = commands.resolve(_commandId);
        final callback = captured.binding.value.invoke;
        final availability = captured.binding.value.availability;
        final target = extensions
            .discover(mainContentContributions)
            .singleWhere((entry) => entry.id == _extensionId);
        final activation = bootstrap.generations.single;
        final targetRegistration = activation.registrations.singleWhere(
          (registration) => registration.owns(target),
        );
        final pane = tester.element(find.text('body a'));
        await captured.invoke();
        await tester.pumpAndSettle();
        expect(find.text('Prepared input session'), findsOneWidget);

        switch (retirement) {
          case 'command':
            await activation.retire(commandContributions, captured.binding.id);
            await tester.pumpAndSettle();
            expect(target.validate, returnsNormally);
            expect(find.text('Prepared input session'), findsOneWidget);
            expect(tester.element(find.text('body a')), same(pane));
            await tester.tap(find.byTooltip('Close input'));
            await tester.pumpAndSettle();
            _press(tester, 'Open prepared input');
            await tester.pumpAndSettle();
            expect(find.text('Prepared input session'), findsOneWidget);
            expect(tester.element(find.text('body a')), same(pane));
          case 'target':
            await activation.retire(mainContentContributions, target.id);
          case 'raw target':
            final retiring = targetRegistration.close();
            // Closure fences callbacks before registry listeners can reconcile.
            var replacementCalls = 0;
            final nativeReplacement = extensions.register(
              point: mainContentContributions,
              id: target.id,
              value: MainContentContribution(
                order: 200,
                attach: (_) {},
                actions: [
                  MainContentAction(
                    id: 'open',
                    label: 'Native replacement',
                    createPresentation: (_) {
                      replacementCalls++;
                      return const Text('Foreign input');
                    },
                  ),
                ],
              ),
            );
            addTearDown(nativeReplacement.close);
            expect(availability(), CommandAvailability.hidden);
            await expectLater(
              Future<void>.sync(callback),
              throwsA(isA<CommandUnavailable>()),
            );
            expect(replacementCalls, 0);
            await retiring;
            await tester.pumpAndSettle();
            expect(commands.discover(), isEmpty);
            await activation.retire(mainContentContributions, target.id);
            expect(nativeReplacement.isClosed, isFalse);
            await nativeReplacement.close();
          case 'frontend':
            await tester.runAsync(activation.close);
        }
        await tester.pumpAndSettle();
        expect(commands.discover(), isEmpty);
        expect(
          captured.binding.validate,
          throwsA(isA<StaleExtensionBinding>()),
        );
        expect(captured.availability, CommandAvailability.disabled);
        expect(availability(), CommandAvailability.hidden);
        await expectLater(
          captured.invoke(),
          throwsA(isA<StaleExtensionBinding>()),
        );
        await expectLater(
          Future<void>.sync(callback),
          throwsA(isA<CommandUnavailable>()),
        );
        if (retirement == 'command') {
          await activation.retire(mainContentContributions, target.id);
          await tester.pumpAndSettle();
        }
        expect(target.validate, throwsA(isA<StaleExtensionBinding>()));
        expect(find.text('body a'), findsNothing);
        expect(find.text('Prepared input session'), findsNothing);
        expect(find.text('Open prepared input'), findsNothing);
        expect(find.text('Independent content'), findsOneWidget);

        final replacement = await tester.runAsync(
          () => activate(
            host: prepared,
            actionCommand: true,
            actionEntrypoint: 'buildReplacementInput',
          ),
        );
        expect(
          replacement!.generations.single.state,
          InstalledFrontendState.active,
        );
        await tester.pumpAndSettle();
        final fresh = commands.resolve(captured.id);
        expect(fresh.binding.id, captured.binding.id);
        expect(fresh.binding.isSameRegistration(captured.binding), isFalse);
        final freshTarget = extensions
            .discover(mainContentContributions)
            .singleWhere((entry) => entry.id == target.id);
        expect(freshTarget.isSameRegistration(target), isFalse);
        expect(identical(tester.element(find.text('body a')), pane), isFalse);
        await tester.runAsync(activation.close);
        expect(fresh.binding.validate, returnsNormally);
        expect(freshTarget.validate, returnsNormally);
        expect(availability(), CommandAvailability.hidden);
        await expectLater(
          captured.invoke(),
          throwsA(isA<StaleExtensionBinding>()),
        );
        await expectLater(
          Future<void>.sync(callback),
          throwsA(isA<CommandUnavailable>()),
        );
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        expect(fresh.availability, CommandAvailability.enabled);
        await fresh.invoke();
        await tester.pumpAndSettle();
        expect(find.text('Replacement input session'), findsOneWidget);
        expect(find.text('Prepared input session'), findsNothing);
        expect(find.text('Independent content'), findsOneWidget);
        await tester.tap(find.byTooltip('Close input'));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'prepared requests validate data and fence removed same-ID panes immediately',
    (tester) async {
      final records = <_Binding>[];
      final prepared = PreparedMainContentHost(
        createBinding:
            ({
              required installation,
              required descriptor,
              required session,
              required paneId,
            }) {
              final record = _Binding(session, paneId);
              records.add(record);
              return record.binding;
            },
      );
      final bootstrap = await tester.runAsync(() => activate(host: prepared));
      expect(records, isEmpty);
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      final a = records.single;
      expect(a.session, same(session));
      expect(a.call('context'), {
        'sessionId': session.id.value,
        'strategyId': session.strategyId.value,
        'taskId': session.taskId.value,
      });
      expect(a.call('paneId'), 'a');
      expect(a.call('panes'), [
        {'id': 'a', 'title': 'A', 'canClose': true},
      ]);
      expect(
        a.call('open', [$String('a'), $String('Duplicate'), $bool(false)]),
        isFalse,
      );
      expect(records, hasLength(1));
      expect(a.releases, 0);
      expect(a.focuses, 0);
      expect(a.call('panes'), [
        {'id': 'a', 'title': 'A', 'canClose': true},
      ]);
      expect(a.call('open', [$String('b'), $String('B'), $bool(true)]), isTrue);
      await tester.pumpAndSettle();
      final b = records.last;
      for (final (id, title) in [
        ('missing', 'New'),
        ('a', ''),
        ('a', 'bad\nline'),
      ]) {
        expect(a.call('rename', [$String(id), $String(title)]), isFalse);
      }
      expect(
        a.call('open', [$String('../bad'), $String('Bad'), $bool(true)]),
        isFalse,
      );
      expect(records, hasLength(2));
      expect(
        a.call('order', [
          wrapStructuredBridgeData(['a', 'a']),
        ]),
        isFalse,
      );
      expect(
        a.call('order', [
          wrapStructuredBridgeData(['b', 'a']),
        ]),
        isTrue,
      );
      expect((a.call('panes') as List).map((value) => (value as Map)['id']), [
        'b',
        'a',
      ]);
      expect(a.call('focus', [$String('missing'), $bool(true)]), isFalse);
      expect(a.call('focus', [$String('a'), $bool(false)]), isTrue);
      await tester.pump();
      expect(a.focuses, 0);
      expect(a.call('focus', [$String('a'), $bool(true)]), isTrue);
      await tester.pump();
      expect(a.focuses, 1);
      final staleRename = tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Rename a'))
          .onPressed!;
      expect(b.call('remove', [$String('a')]), isTrue);
      expect(a.releases, 1);
      expect(a.active!(), isFalse);
      expect(
        b.call('open', [$String('a'), $String('Replacement'), $bool(true)]),
        isTrue,
      );
      staleRename();
      expect(a.call('rename', [$String('a'), $String('Stale')]), isFalse);
      expect(a.call('panes'), isEmpty);
      expect(a.call('paneId'), '');
      expect(a.active!(), isFalse);
      await tester.pumpAndSettle();
      expect(a.releases, 1);
      expect(find.text('Replacement'), findsOneWidget);
      expect(find.text('Renamed a'), findsNothing);
      expect(records, hasLength(3));
      expect(records.last.runtimes.single, isNot(same(a.runtimes.single)));
      await bootstrap!.generations.single.retire(
        mainContentContributions,
        _extensionId,
      );
      expect(
        b.call('open', [$String('late'), $String('Late'), $bool(true)]),
        isFalse,
      );
      await tester.pumpAndSettle();
      expect(records.map((record) => record.releases), everyElement(1));
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'native readiness is captured once and pending removal cannot mount it later',
    (tester) async {
      final records = <_Binding>[];
      final ready = Completer<void>();
      final prepared = PreparedMainContentHost(
        createBinding:
            ({
              required installation,
              required descriptor,
              required session,
              required paneId,
            }) {
              final record = _Binding(session, paneId, ready: ready.future);
              records.add(record);
              return record.binding;
            },
      );
      await tester.runAsync(() => activate(host: prepared));
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.text('A'), findsOneWidget);
      expect(find.text('body a'), findsNothing);
      expect(records.single.runtimes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(records.single.releases, 1);
      ready.complete();
      await tester.pumpAndSettle();
      expect(records.single.runtimes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('ready failure remains local and is observed before mounting', (
    tester,
  ) async {
    final ready = Completer<void>();
    final records = <_Binding>[];
    await tester.runAsync(
      () => activate(
        host: PreparedMainContentHost(
          createBinding:
              ({
                required installation,
                required descriptor,
                required session,
                required paneId,
              }) {
                final record = _Binding(session, paneId, ready: ready.future);
                records.add(record);
                return record.binding;
              },
        ),
      ),
    );
    await tester.pumpWidget(host());
    ready.completeError(StateError('private native diagnostic'));
    await tester.pumpAndSettle();
    expect(find.text('Frontend unavailable.'), findsOneWidget);
    expect(find.text('Independent content'), findsOneWidget);
    expect(records.single.runtimes, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(records.single.releases, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('failed native bridge construction revokes its captured access', (
    tester,
  ) async {
    bool Function()? active;
    var releases = 0;
    await tester.runAsync(
      () => activate(
        host: PreparedMainContentHost(
          createBinding:
              ({
                required installation,
                required descriptor,
                required session,
                required paneId,
              }) => PreparedMainContentPaneBinding(
                createBridge: (isActive) {
                  active = isActive;
                  throw StateError('private native diagnostic');
                },
                release: () => releases++,
              ),
        ),
      ),
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(active, isNotNull);
    expect(active!(), isFalse);
    expect(find.text('Frontend unavailable.'), findsOneWidget);
    expect(find.text('Independent content'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(releases, 1);
    expect(tester.takeException(), isNull);
  });

  for (final bridgeFailure in [true, false]) {
    testWidgets('Session cleanup attempts every pane once with '
        '${bridgeFailure ? 'bridge' : 'native release'} failure', (
      tester,
    ) async {
      final firstError = StateError('first cleanup failure');
      final firstStack = StackTrace.fromString('first cleanup stack');
      final laterError = StateError('later cleanup failure');
      final laterStack = StackTrace.fromString('later cleanup stack');
      final otherSession = Session(
        id: SessionId('other-session'),
        taskId: session.taskId,
        strategyId: session.strategyId,
      );
      final records = <_Binding>[];
      final prepared = PreparedMainContentHost(
        createBinding:
            ({
              required installation,
              required descriptor,
              required session,
              required paneId,
            }) {
              final record = _Binding(
                session,
                paneId,
                invalidateFailure: bridgeFailure && paneId == 'a'
                    ? (firstError, firstStack)
                    : null,
                releaseFailure: !bridgeFailure && paneId == 'a'
                    ? (firstError, firstStack)
                    : (laterError, laterStack),
              );
              records.add(record);
              return record.binding;
            },
      );
      final generation = (await tester.runAsync(
        () => PreparedFrontend.load(artifact),
      ))!;
      final descriptor = PreparedMainContentPresentation(
        extensionId: _extensionId,
        order: 200,
        library: _library,
        initialize: 'initializePanes',
        entrypoint: 'buildPane',
      );
      final registration = extensions.register(
        point: mainContentContributions,
        id: _extensionId,
        value: prepared.createContribution(
          extensions: extensions,
          installation: PreparedPluginInstallation(
            metadata: PluginMetadata(
              id: PluginId('test.prepared'),
              version: '1',
              displayName: 'Panes',
            ),
            installationDirectory: temporary,
            backendArtifactUri: null,
          ),
          generation: generation,
          descriptor: descriptor,
          isActive: () => true,
        ),
      );
      addTearDown(registration.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                for (final current in [session, otherSession])
                  Expanded(
                    child: MainContentHost(
                      session: current,
                      extensions: extensions,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final record in records.toList()) {
        expect(
          record.call('open', [$String('b'), $String('B'), $bool(true)]),
          isTrue,
        );
      }
      await tester.pumpAndSettle();
      final departing = records.where((r) => identical(r.session, session));
      final other = records.where((r) => identical(r.session, otherSession));
      expect(departing.map((r) => r.paneId), ['a', 'b']);
      expect(other.map((r) => r.paneId), ['a', 'b']);
      Object? caught;
      StackTrace? caughtStack;
      try {
        prepared.unbind(session);
      } on Object catch (error, stack) {
        caught = error;
        caughtStack = stack;
      }
      expect(caught, same(firstError));
      expect(caughtStack.toString(), firstStack.toString());
      expect(departing.map((r) => r.releases), everyElement(1));
      expect(departing.map((r) => r.invalidations), everyElement(1));
      expect(departing.map((r) => r.siblingInvalidations), everyElement(1));
      for (final record in departing) {
        expect(record.active!(), isFalse);
        expect(record.call('context'), isEmpty);
        expect(record.call('rename', [$String('a'), $String('Late')]), isFalse);
      }
      expect(other.map((r) => r.releases), everyElement(0));
      expect(other.map((r) => r.invalidations), everyElement(0));
      expect(other.map((r) => r.active!()), everyElement(isTrue));
      expect(
        other.first.call('rename', [$String('b'), $String('Still live')]),
        isTrue,
      );
      prepared.unbind(session);

      final closing = prepared.close();
      expect(prepared.close(), same(closing));
      caught = null;
      caughtStack = null;
      try {
        await closing;
      } on Object catch (error, stack) {
        caught = error;
        caughtStack = stack;
      }
      expect(caught, same(firstError));
      expect(caughtStack.toString(), firstStack.toString());
      await expectLater(prepared.close(), throwsA(same(firstError)));
      prepared.unbind(otherSession);
      expect(records.map((r) => r.active!()), everyElement(isFalse));
      // Ordinary removal and generation retirement revisit the same lifetimes.
      generation.retainPresentations();
      generation.releasePresentations();
      await tester.pumpWidget(const SizedBox.shrink());
      generation.invalidate();
      expect(records.map((r) => r.releases), everyElement(1));
      expect(records.map((r) => r.invalidations), everyElement(1));
      expect(records.map((r) => r.siblingInvalidations), everyElement(1));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Session departure fences old runtimes and reattach initializes fresh panes',
    (tester) async {
      final records = <_Binding>[];
      var current = true;
      await tester.runAsync(
        () => activate(
          host: PreparedMainContentHost(
            createBinding:
                ({
                  required installation,
                  required descriptor,
                  required session,
                  required paneId,
                }) {
                  final record = _Binding(session, paneId);
                  records.add(record);
                  return record.binding;
                },
          ),
        ),
      );
      await tester.pumpWidget(host(isCurrent: () => current));
      await tester.pumpAndSettle();
      final old = records.single;
      current = false;
      expect(old.call('context'), isEmpty);
      expect(old.call('remove', [$String('a')]), isFalse);
      current = true;
      expect(old.call('remove', [$String('a')]), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(old.releases, 1);
      expect(records, hasLength(2));
      expect(records.last.call('paneId'), 'a');
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}

void _press(WidgetTester tester, String label) => tester
    .widget<TextButton>(find.widgetWithText(TextButton, label))
    .onPressed!();

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 25));
  }
}

PreparedMainContentHost _recordingHost(List<_Binding> records) =>
    PreparedMainContentHost(
      createBinding:
          ({
            required installation,
            required descriptor,
            required session,
            required paneId,
          }) {
            final record = _Binding(session, paneId);
            records.add(record);
            return record.binding;
          },
    );

final class _Binding {
  _Binding(
    this.session,
    this.paneId, {
    this.ready,
    this.invalidateFailure,
    this.releaseFailure,
  });
  final Session session;
  final String paneId;
  final Future<void>? ready;
  final (Object, StackTrace)? invalidateFailure;
  final (Object, StackTrace)? releaseFailure;
  final List<Runtime> runtimes = [];
  bool Function()? active;
  var releases = 0;
  var focuses = 0;
  var invalidations = 0;
  var siblingInvalidations = 0;

  PreparedMainContentPaneBinding get binding => PreparedMainContentPaneBinding(
    ready: ready,
    createBridge: (isActive) {
      active = isActive;
      return PreparedFrontendBridges([
        _RecordingBridge(
          runtimes.add,
          onInvalidate: () {
            invalidations++;
            if (invalidateFailure case final failure?) {
              Error.throwWithStackTrace(failure.$1, failure.$2);
            }
          },
        ),
        _RecordingBridge((_) {}, onInvalidate: () => siblingInvalidations++),
      ]);
    },
    requestFocus: () => focuses++,
    release: () {
      releases++;
      if (releaseFailure case final failure?) {
        Error.throwWithStackTrace(failure.$1, failure.$2);
      }
    },
  );

  Object? call(String name, [List<$Value> arguments = const []]) {
    final value = runtimes.single.executeLib(_library, name, [
      for (final argument in arguments)
        argument is $bool ? argument.$value : argument,
    ]);
    return copyStructuredBridgeData(value);
  }
}

final class _RecordingBridge implements PreparedFrontendBridge {
  _RecordingBridge(this.record, {this.onInvalidate});
  final void Function(Runtime) record;
  final VoidCallback? onInvalidate;

  @override
  String get identifier => 'test.main-content-binding';
  @override
  void configureForCompile(BridgeDeclarationRegistry registry) {}
  @override
  void configureForRuntime(Runtime runtime) => record(runtime);
  @override
  void invalidate() => onInvalidate?.call();
}

const _source = r'''
import 'package:flutter/material.dart';
import 'package:adele_ui/main_content_bridge.dart';
import 'package:adele_ui/contribution_bridge.dart';
import 'package:adele_ui/environment_capability_bridge.dart';
import 'package:adele_ui/rich_document_editor_bridge.dart';
import 'package:adele_ui/session_feedback_bridge.dart';

import 'package:adele_ui/session_presentation_lifecycle_bridge.dart';

String outcome = 'accept';
bool decision(String value) { outcome = value; return true; }
Future<bool> prepare() async {
  await Future<void>.delayed(Duration(milliseconds: 30));
  if (outcome == 'fail') throw StateError('private failure');
  return outcome != 'refuse';
}
Widget buildHookPane() {
  registerSessionPrepareToDeactivate(prepare);
  return Column(children: [TextField(), buildPane()]);
}

String richHandle = '';
String currentRichHandle() => richHandle;
String createRich(String markdown) => createRichDocumentEditor(markdown, false);
Map<String, dynamic> snapshotRich(String handle) => snapshotRichDocumentEditor(handle);
void releaseRich(String handle) => releaseRichDocumentEditor(handle);
void initializeRichEditor() {
  createRich('initializer');
  initializePanes();
}
Widget buildRichInput() {
  createRich('input');
  return Text('Unexpected rich input');
}
Map<String, dynamic> richEditorOperation() =>
  <String, dynamic>{'handle': createRich('operation')};
Widget buildRichPane() => RichPane();
class RichPane extends StatefulWidget {
  @override
  State<RichPane> createState() => RichPaneState();
}
class RichPaneState extends State<RichPane> {
  late Widget editor;
  bool failed = false;
  @override
  void initState() {
    super.initState();
    richHandle = createRich('draft ' + readMainContentPaneId());
    editor = buildRichDocumentEditor(richHandle);
  }
  @override
  Widget build(BuildContext context) {
    if (failed) throw StateError('private rich pane failure');
    return Column(children: <Widget>[
      TextButton(onPressed: () { setState(() { failed = true; }); }, child: Text('Fail rich pane')),
      SizedBox(height: 240, child: editor),
    ]);
  }
}

void initializePanes() { openMainContentPane('a', 'A', true); }
void initializeFeedback() {
  readSessionFeedbackAvailability();
  initializePanes();
}
Widget buildFeedbackInput() {
  readSessionFeedbackAvailability();
  return Text('Unexpected feedback input');
}
Widget buildFeedbackPane() {
  final available = readSessionFeedbackAvailability()['available'];
  final id = readMainContentPaneId();
  return Text(available == true ? 'Feedback available $id' : 'Feedback unavailable $id');
}
Future<String?> readCapability() =>
  resolveEnvironmentCapabilityProvider('test.contextual', 1, 'test.contextual', null);
Future<String?> processCapability() =>
  resolveEnvironmentBufferedProcessCapabilityProvider('test.contextual', 1, 'test.contextual', null);
void initializeReadCapability() {
  readCapability();
  initializePanes();
}
void initializeProcessCapability() {
  processCapability();
  initializePanes();
}
Widget buildReadCapabilityInput() {
  readCapability();
  return Text('Unexpected capability input');
}
Widget buildProcessCapabilityInput() {
  processCapability();
  return Text('Unexpected capability input');
}
Future<Map<String, dynamic>> readCapabilityOperation() async =>
  <String, dynamic>{'handle': await readCapability()};
Future<Map<String, dynamic>> processCapabilityOperation() async =>
  <String, dynamic>{'handle': await processCapability()};
Future<Map<String, dynamic>> invokeCapabilityOperation(String operation) =>
  invokeContributionOperation(operation, <String, dynamic>{});
void initializeFailure() { throw StateError('private attachment failure'); }
Widget buildInput() => Text('Prepared input ' + readMainContentContext()['sessionId']);
Widget buildReplacementInput() => Text('Replacement input ' + readMainContentContext()['sessionId']);
void initializeContextPane() {
  final context = readMainContentContext();
  final environment = context['environmentKey'];
  if (readMainContentPaneId() != '') return;
  openMainContentPane('context', 'Captured ' + environment, false);
}
Widget buildContextPane() {
  final context = readMainContentContext();
  final environment = context['environmentKey'];
  final pane = readMainContentPaneId();
  return Text('Environment $environment; pane $pane');
}
List<Map<String, dynamic>> panes() => readMainContentPanes();
Map<String, dynamic> context() => readMainContentContext();
String paneId() => readMainContentPaneId();
bool open(String id, String title, bool close) => openMainContentPane(id, title, close);
bool rename(String id, String title) => setMainContentPaneTitle(id, title);
bool order(List<String> ids) => setMainContentPaneOrder(ids);
bool remove(String id) => removeMainContentPane(id);
bool focus(String id, bool keyboard) => focusMainContentPane(id, keyboard);

Widget buildPane() {
  final id = readMainContentPaneId();
  return Column(children: [
    Text('body ' + id),
    TextButton(onPressed: () { openMainContentPane('b', 'B', true); }, child: Text('Open from ' + id)),
    TextButton(onPressed: () { setMainContentPaneTitle(id, 'Renamed ' + id); }, child: Text('Rename ' + id)),
  ]);
}
''';
