import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/window_session_context.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/commands/command_palette.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:session_evaluator_backend/src/session_evaluation_summary.dart';

import 'project_provider.dart';
import 'session_evaluator_fixture.dart';

const successFeedback = 'Evaluation handoff README path copied to clipboard.';
const failureFeedback = 'The evaluation handoff could not be prepared.';
final exportSessionEvidenceCommandId = CommandId(
  'dev.adele.session-evaluator.export-session-evidence',
);

/// Real frontend/application harness around the current case's backend fixture.
final class PreparedEvaluationHandoff {
  PreparedEvaluationHandoff(this.fixture);

  final SessionEvaluatorFixture fixture;
  late WindowSessionContextHost window;
  late GlobalKey<NavigatorState> navigatorKey;
  late GlobalKey<ScaffoldMessengerState> messengerKey;
  late ApplicationFrontendBootstrap frontends;
  late CommandResolver commands;
  late AdeleRuntime mountedRuntime;
  late SavePicker picker;
  late Future<void> exporting;
  Object? invocationError;
  late Future<ResolvedCommand?> paletteSelection;
  late List<MethodCall> clipboard;
  var clipboardFails = false;

  Future<void> setUpCase() async {
    window = WindowSessionContextHost();
    addTearDown(window.close);
    navigatorKey = GlobalKey<NavigatorState>();
    messengerKey = GlobalKey<ScaffoldMessengerState>();
    clipboard = [];
    clipboardFails = false;
    invocationError = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard.add(call);
            if (clipboardFails) {
              throw PlatformException(
                code: 'clipboard-unavailable',
                message: 'private clipboard diagnostics',
              );
            }
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final original = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = picker = SavePicker();
    addTearDown(() => FileSelectorPlatform.instance = original);
  }

  Future<void> mount(
    WidgetTester tester, {
    AdeleRuntime? owner,
    WindowSessionContext? sessionContext,
  }) async {
    final host = mountedRuntime = owner ?? fixture.runtime;
    // Bind AOT stream cleanup timers to real async, not animation fake time.
    await tester.runAsync(() async {
      frontends = ApplicationFrontendBootstrap(
        extensions: host.extensions,
        backends: host.plugins,
        sessionContext: sessionContext ?? window.context,
        loadSettings: host.plugins.settingsForCatalog,
        showCommandFeedback: (message) {
          messengerKey.currentState!.showSnackBar(
            SnackBar(content: SelectableText(message)),
          );
        },
      );
      await frontends.start(host.plugins.catalog!);
      for (final generation in frontends.generations) {
        expect(
          generation.state,
          InstalledFrontendState.active,
          reason: '${generation.failure}',
        );
      }
    });
    commands = CommandResolver(host.extensions);
    addTearDown(frontends.close);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigatorKey,
        scaffoldMessengerKey: messengerKey,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );
  }

  Future<AdeleRuntime> reopenRuntime(WidgetTester tester) async {
    final fresh = AdeleRuntime(localStateRoot: () => fixture.localState.path);
    addTearDown(fresh.close);
    final provider = TestProjectProvider(fresh.registry);
    addTearDown(provider.close);
    await tester.runAsync(() async {
      await fresh.lifecycle.openProject(
        sourceLocation: fixture.source.uri,
        provider: fresh.lifecycle.resolveProjectProvider(testProjectProviderId),
      );
    });
    window.presentSession(fresh.store.session(fixture.session.id)!);
    return fresh;
  }

  Future<AdeleRuntime> startGatedBackend(WidgetTester tester) async {
    await tester.runAsync(fixture.runtime.plugins.close);
    final fresh = await reopenRuntime(tester);
    await tester.runAsync(
      () => fixture.start(fresh.plugins, fixture.gatedEvaluator),
    );
    return fresh;
  }

  Future<void> openPalette(WidgetTester tester) async {
    await tester.runAsync(() async {
      paletteSelection = showDialog<ResolvedCommand>(
        context: navigatorKey.currentContext!,
        builder: (_) => CommandPalette(
          extensions: mountedRuntime.extensions,
          isInteractive: () => true,
        ),
      );
    });
    await tester.pumpAndSettle();
  }

  Future<void> invoke(WidgetTester tester) async {
    // AOT I/O and its continuations use real async; only UI animation is fake.
    await tester.runAsync(() async {
      final command = commands.resolve(exportSessionEvidenceCommandId);
      invocationError = null;
      exporting = command.invoke().then<void>(
        (_) {},
        onError: (Object error) {
          invocationError = error;
        },
      );
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Continue'), findsNothing);
    expect(find.text('Copy README path'), findsNothing);
  }

  Future<void> finish(WidgetTester tester, {bool retired = false}) async {
    await tester.runAsync(() => exporting.timeout(const Duration(seconds: 20)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(picker.calls, 0);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Copy README path'), findsNothing);
    if (!retired) expect(invocationError, isNull);
  }

  void expectNoFeedback() {
    expect(find.text(successFeedback), findsNothing);
    expect(find.text(failureFeedback), findsNothing);
  }

  File evidence(Directory handoff) => File('${handoff.path}/evidence.json');

  Map<String, Object?> summary(Directory handoff) => jsonMap(
    jsonDecode(File('${handoff.path}/summary.json').readAsStringSync()),
  );

  String readme(Directory handoff) =>
      File('${handoff.path}/README.md').readAsStringSync();

  List<Directory> handoffs() {
    if (!fixture.outputRoot.existsSync()) return [];
    final entries = fixture.outputRoot.listSync();
    expect(entries, everyElement(isA<Directory>()));
    for (final entry in entries) {
      expect(
        entry.uri.pathSegments.where((part) => part.isNotEmpty).last,
        matches(r'^session-[A-Za-z0-9_-]+$'),
      );
      final directory = entry as Directory;
      final files = directory.listSync();
      expect(files, everyElement(isA<File>()));
      expect(
        files.map((file) => file.uri.pathSegments.last),
        unorderedEquals(['README.md', 'summary.json', 'evidence.json']),
      );
      final document = jsonMap(
        jsonDecode(evidence(directory).readAsStringSync()),
      );
      expect(summary(directory), summarizeSessionEvidence(document));
    }
    return entries.cast<Directory>();
  }

  void expectReady(Directory handoff) {
    expect(find.text(successFeedback), findsOneWidget);
    expect(find.byType(SnackBarAction), findsNothing);
    expect(clipboard.last.arguments, {
      'text': '${handoff.absolute.path}/README.md',
    });
    expect(find.text(failureFeedback), findsNothing);
  }

  void expectClipboardFailure(Directory handoff) {
    final path = '${handoff.absolute.path}/README.md';
    expect(clipboard.single.arguments, {'text': path});
    expect(find.textContaining('could not be copied'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data!.contains(path),
      ),
      findsOneWidget,
    );
    expect(find.text(successFeedback), findsNothing);
    expect(find.textContaining('private clipboard diagnostics'), findsNothing);
    expect(find.textContaining('PlatformException'), findsNothing);
    expect(find.byType(SnackBarAction), findsNothing);
  }

  Future<NativeAdeleRuntime> mountApplication(
    WidgetTester tester,
    Directory root, {
    required bool evaluatorInstalled,
  }) async {
    await tester.runAsync(fixture.runtime.close);
    final native = NativeAdeleRuntime(
      localStateRoot: () => fixture.localState.path,
    );
    addTearDown(native.close);
    final provider = TestProjectProvider(native.registry);
    addTearDown(provider.close);
    // Only Project selection is a native fixture. The evaluator and browser
    // are ordinary installed EVC components owned by AdeleApplication.
    final selector = native.extensions.register(
      point: projectSelectorContributions,
      id: ExtensionId('dev.adele.test.evidence-selector'),
      value: ProjectSelectorContribution(
        displayName: 'Open evidence Project',
        projectProviderId: provider.providerId,
        selectProject: () async => fixture.source.uri,
      ),
    );
    addTearDown(selector.close);
    commands = CommandResolver(native.extensions);
    await tester.runAsync(() async {
      final activated = native.extensions.changes.firstWhere(
        (_) =>
            native.extensions.discover(taskBrowserContributions).isNotEmpty &&
            (!evaluatorInstalled ||
                commands.discover().any(
                  (command) => command.id == exportSessionEvidenceCommandId,
                )),
      );
      late Future<void> starting;
      await tester.pumpWidget(
        AdeleApplication(
          createRuntime: () => native,
          readChatGptConfiguration: () => null,
          configurationRoots: PlatformStorageRoots(
            operatingSystem: Platform.operatingSystem,
            configurationRoot: '${fixture.localState.path}/config',
            localStateRoot: fixture.localState.path,
            localDataRoot: '${fixture.localState.path}/data',
            cacheRoot: '${fixture.localState.path}/cache',
          ),
          bootstrapPlugins: (plugins) => starting = plugins.start(
            installationRoot: root.path,
            dartaotruntimeExecutable: fixture.aotRuntime,
            hostArtifactPath: fixture.hostArtifact.path,
          ),
        ),
      );
      await starting.timeout(const Duration(seconds: 20));
      await activated.timeout(const Duration(seconds: 20));
    });
    await tester.pumpAndSettle();
    expect(native.plugins.failure, isNull);
    expect(native.plugins.catalog!.issues, isEmpty);
    expect(find.text('No Project is open'), findsOneWidget);
    if (evaluatorInstalled) {
      expect(
        commands.resolve(exportSessionEvidenceCommandId).availability,
        CommandAvailability.hidden,
      );
    }
    await tester.tap(find.byKey(const ValueKey('command-palette-button')));
    await tester.pumpAndSettle();
    expect(find.text('Prepare Evaluation Handoff...'), findsNothing);
    await tester.tap(find.byTooltip('Close Command Palette'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open evidence Project'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(fixture.task.task.title));
    await tester.pumpAndSettle();
    await tester.tap(
      find.ancestor(
        of: find.textContaining('Session: ${fixture.session.id.value}\n'),
        matching: find.byType(ListTile),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<MainContentHost>(find.byType(MainContentHost)).session,
      same(native.store.session(fixture.session.id)),
    );
    return native;
  }

  Future<void> unmountApplication(WidgetTester tester) async {
    await tester.runAsync(tester.binding.handleRequestAppExit);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

final class SavePicker extends FileSelectorPlatform {
  int calls = 0;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) {
    calls++;
    throw StateError('Evaluation handoffs must not open a native Save dialog.');
  }
}

final class BackendWriteGate {
  BackendWriteGate._(this.server, this.control) {
    _connections = server.listen((socket) async {
      _socket = socket;
      final lines = _lines = StreamIterator(
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );
      expect(await lines.moveNext(), isTrue);
      final event = jsonMap(jsonDecode(lines.current));
      expect(event['pid'], isNot(pid), reason: 'The gate must run in AOT.');
      entered.complete(event['path']! as String);
    });
  }

  static Future<BackendWriteGate> open(
    Directory localState, {
    String file = 'evidence.json',
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final control = File('${localState.path}/.evaluator-write-gate.json');
    await control.writeAsString(
      jsonEncode({'port': server.port, 'file': file}),
    );
    return BackendWriteGate._(server, control);
  }

  final ServerSocket server;
  final File control;
  final entered = Completer<String>();
  late final StreamSubscription<Socket> _connections;
  Socket? _socket;
  StreamIterator<String>? _lines;
  bool released = false;

  Future<void> release({bool fail = false}) async {
    released = true;
    _socket!.writeln(fail ? 'fail' : 'release');
    await _socket!.flush();
  }

  Future<void> close() async {
    if (await control.exists()) await control.delete();
    _socket?.destroy();
    await _lines?.cancel();
    await _connections.cancel();
    await server.close();
  }
}
