import 'dart:convert';
import 'dart:io';

import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/prepared_console_host.dart';
import 'package:adele_desktop/ui/console/console_controller.dart';
import 'package:adele_desktop/ui/console/workbench_console.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:xterm2/xterm.dart';

import '../../../tools/stock_frontend_descriptors.dart';
import '../../tool/tool_inspection_frontend_compiler.dart';
import 'backend_test_sdk.dart';
import 'prepared_console_fixture.dart';

/// Suite-local compiled Command EVC. Each connection starts a fresh fixture
/// process with the real generated service dispatcher, not the stock backend.
final class PreparedCommandOutput {
  PreparedCommandOutput._(this.installation, this.hostScript);

  final Directory installation;
  final File hostScript;

  static Future<PreparedCommandOutput> prepare({
    required Directory repositoryRoot,
    required Directory temporary,
  }) async {
    final commandInstallation = await Directory(
      '${temporary.path}/command-installation',
    ).create();
    final command = await Directory(
      '${commandInstallation.path}/command',
    ).create();
    await compileToolInspectionFrontend(
      repositoryRoot: repositoryRoot,
      artifact: File('${command.path}/frontend.evc'),
      frontend: ToolInspectionFrontend.command,
    );
    await File('${command.path}/backend.aot').writeAsString('fixture');
    await File('${command.path}/adele_plugin.installation.json').writeAsString(
      jsonEncode({
        'manifestVersion': 1,
        'metadata': {
          'id': 'dev.adele.plugin.command-tools',
          'version': 'test',
          'displayName': 'Command Tools',
        },
        'components': {
          'backend': {'artifact': 'backend.aot'},
          'frontend': {
            'artifact': 'frontend.evc',
            'presentations':
                stockFrontendDescriptors['dev.adele.plugin.command-tools'],
          },
        },
      }),
    );
    return PreparedCommandOutput._(
      commandInstallation,
      File.fromUri(
        repositoryRoot.uri.resolve(
          'app/test/fixtures/command_output_host.dart',
        ),
      ),
    );
  }

  Future<ApplicationPluginBootstrap> connect(
    WidgetTester tester,
    PreparedConsoleFixture fixture,
  ) async {
    final backends = ApplicationPluginBootstrap(
      fixture.capabilities,
      fixture.extensions,
    );
    final host = PreparedConsoleHost(
      store: fixture.store,
      terminals: fixture.terminals,
      extensions: fixture.extensions,
      controller: fixture.controller,
      backends: backends,
    );
    final frontends = ApplicationFrontendBootstrap(
      extensions: fixture.extensions,
      consoleHost: host,
      backends: backends,
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await frontends.close();
      await host.close();
      await backends.close();
    });
    await backends.start(
      installationRoot: installation.path,
      dartaotruntimeExecutable: backendTestSdk().dart,
      hostArtifactPath: hostScript.path,
    );
    await frontends.start(backends.catalog!);
    expect(frontends.generations.single.state, InstalledFrontendState.active);
    return backends;
  }

  Future<CommandReaderHost> startReader(
    WidgetTester tester,
    PreparedConsoleFixture fixture, {
    Map<String, ReaderEligibility>? eligibility,
  }) async {
    final backends = await connect(tester, fixture);
    fixture.controller.setSession(fixture.sessionA);
    var owner = fixture.extensions
        .discover(consoleContributions)
        .singleWhere(
          (binding) =>
              binding.id ==
              ExtensionId('dev.adele.plugin.command-tools.output'),
        );
    if (eligibility != null) {
      final original = owner.value;
      fixture.extensions.register(
        point: consoleContributions,
        id: ExtensionId('test.command-eligibility'),
        value: ConsoleContribution(
          actions: original.actions,
          openPrepared: (access, descriptor) => original.openPrepared!(
            _EligibleCreation(access, eligibility[descriptor.key]!),
            descriptor,
          ),
        ),
      );
      owner = fixture.extensions
          .discover(consoleContributions)
          .singleWhere(
            (binding) => binding.id == ExtensionId('test.command-eligibility'),
          );
    }
    return CommandReaderHost(
      tester,
      fixture,
      backends,
      backends.backends.single.connection!,
      owner,
    );
  }
}

String terminalText(Terminal terminal) => [
  for (var i = 0; i < terminal.buffer.lines.length; i++)
    terminal.buffer.lines[i].getText().trimRight(),
].join('\n');

final class CommandReaderHost {
  CommandReaderHost(
    this.tester,
    this.fixture,
    this.backends,
    this.connection,
    this.owner,
  );

  final WidgetTester tester;
  final PreparedConsoleFixture fixture;
  final ApplicationPluginBootstrap backends;
  final PluginBackendConnection connection;
  final ExtensionBinding<ConsoleContribution> owner;
  Map<Object?, Object?> stats = {};

  Future<void> control(
    String method, {
    String? text,
    String? invocation,
  }) async {
    stats =
        (await connection.request(method, {
              'text': ?text,
              'invocation': ?invocation,
            }))!
            as Map;
  }

  int watches(String invocation) =>
      (stats['watches']! as Map)[invocation] as int? ?? 0;
  int activeReads(String invocation) =>
      (stats['activeReads']! as Map)[invocation] as int? ?? 0;
  List<int> cursors(String invocation) =>
      List<int>.from((stats['cursors']! as Map)[invocation] as List? ?? []);

  Future<ConsoleTab> open(String invocation) async {
    await fixture.controller.openOrFocus(
      owner: owner,
      session: fixture.sessionA,
      descriptor: ConsoleContentDescriptor(
        key: invocation,
        metadata: ConsoleMetadata(title: 'Output $invocation'),
        data: {
          'sessionId': 'a',
          'runId': 'run',
          'toolInvocationId': invocation,
          'title': 'Output $invocation',
        },
      ),
    );
    return fixture.controller.selectedTab!;
  }

  Future<void> mount() => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: WorkbenchConsole(controller: fixture.controller)),
    ),
  );

  Future<void> unmount() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await until(
      () => (stats['observers']! as List).isEmpty,
      'all resident watches detached',
    );
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  }

  Finder presentation(ConsoleTab tab) => find.byWidget(
    fixture.controller.residentPresentations
        .singleWhere((resident) => identical(resident.tab, tab))
        .widget,
    skipOffstage: false,
  );

  Finder findView(ConsoleTab tab) => find.descendant(
    of: presentation(tab),
    matching: find.byType(TerminalView, skipOffstage: false),
    skipOffstage: false,
  );

  TerminalView view(ConsoleTab tab) =>
      tester.widget<TerminalView>(findView(tab));

  bool hasText(ConsoleTab tab, String value) => find
      .descendant(
        of: presentation(tab),
        matching: find.text(value, skipOffstage: false),
        skipOffstage: false,
      )
      .evaluate()
      .isNotEmpty;

  bool painted(ConsoleTab tab) =>
      tester
          .widget<Opacity>(
            find.ancestor(
              of: findView(tab),
              matching: find.byType(Opacity, skipOffstage: false),
            ),
          )
          .opacity ==
      1;

  Future<void> until(bool Function() ready, String reason) async {
    for (var turn = 0; turn < 1000; turn++) {
      // Advance real backend I/O and one bounded frame without a sleep or a
      // pumpAndSettle loop over native cursor animation.
      await control('barrier');
      await tester.pump();
      expect(tester.takeException(), isNull, reason: reason);
      expect(find.text('Frontend unavailable.'), findsNothing, reason: reason);
      if (ready()) return;
    }
    fail(
      'Did not reach $reason; stats: $stats; text: ${tester.widgetList<Text>(find.byType(Text, skipOffstage: false)).map((text) => text.data).join(' | ')}',
    );
  }
}

final class ReaderEligibility {
  bool eligible = true;
  bool throwEligibility = false;
  int presentations = 0;
  int releases = 0;
  late ConsoleTabRegistration registration;
}

final class _EligibleCreation implements ConsoleCreationAccess {
  _EligibleCreation(this.original, this.eligibility);

  final ConsoleCreationAccess original;
  final ReaderEligibility eligibility;

  @override
  Session get session => original.session;
  @override
  bool get isActive => original.isActive;

  @override
  ConsoleTabRegistration open(ConsoleContent content) {
    return eligibility.registration = original.open(
      ConsoleContent(
        metadata: content.metadata,
        isEligible: (session) {
          if (eligibility.throwEligibility) {
            throw StateError('Eligibility unavailable.');
          }
          return eligibility.eligible && content.isEligible(session);
        },
        keepAlive: content.keepAlive,
        createPresentation: (access) {
          eligibility.presentations++;
          return content.createPresentation(access);
        },
        closeAdvice: content.closeAdvice,
        release: () {
          eligibility.releases++;
          return content.release();
        },
      ),
    );
  }
}
