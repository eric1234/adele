@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/application.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/terminal/native_adele_runtime.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:diff_viewer_contract/diff_viewer_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../../../../app/test/support/prepared_frontend_installations.dart';
import '../../../../../../app/test/support/prepared_normal_product.dart'
    show sessionRow, terminalTap;
import '../../../../../../app/test/support/project_provider.dart';
import '../../../../../../app/test/support/selection_sessions.dart';
import '../../../../../../app/test/support/task_creation_fixture.dart'
    show prepareTaskBrowserInstallation;
import '../../../../../../app/tool/diff_viewer_frontend_compiler.dart';

void main() {
  const pluginId = 'dev.adele.diff-viewer';
  late NativeAdeleRuntime runtime;
  late SelectionGraph graph;
  late Directory installations;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('diff-frontend-only-');
    addTearDown(() => root.delete(recursive: true));
    final repository = Directory.current.parent.parent.parent.parent;
    installations = await prepareTaskBrowserInstallation(
      repositoryRoot: repository,
      artifacts: root,
    );
    final artifact = File('${root.path}/diff.evc');
    await compileDiffViewerFrontend(
      repositoryRoot: repository,
      sdkPath: diffViewerDartSdk(),
      artifact: artifact,
    );
    await prepareFrontendInstallations(
      root: installations,
      artifacts: {pluginId: artifact},
    );

    // Establish through the product lifecycle, then retire the establishment
    // provider. Selection is canonical even without a live backend to restore it.
    runtime = NativeAdeleRuntime();
    addTearDown(runtime.close);
    final provider = TestProjectProvider(runtime.registry);
    addTearDown(provider.close);
    final selector = runtime.extensions.register(
      point: projectSelectorContributions,
      id: ExtensionId('test.diff.project'),
      value: ProjectSelectorContribution(
        displayName: 'Open fixture',
        projectProviderId: provider.providerId,
        selectProject: () async => root.uri,
      ),
    );
    addTearDown(selector.close);
    graph = await createSelectionSessions(
      runtime,
      await runtime.lifecycle.openProject(
        sourceLocation: root.uri,
        provider: runtime.lifecycle.resolveProjectProvider(provider.providerId),
      ),
      OrchestrationStrategyId('test.uninstalled-strategy'),
    );
    final environmentRuntime = runtime.lifecycle.environmentRuntime;
    expect(
      CapturedSessionEnvironment(
        session: graph.session,
        environmentRuntime: environmentRuntime,
      ).environment,
      same(graph.environment),
    );
  });

  testWidgets(
    'palette remembers Diff per Session without a backend, strategy or change source',
    (tester) => tester.runAsync(() async {
      tester.view.physicalSize = const Size(1400, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final resolver = CommandResolver(runtime.extensions);
      final id = CommandId('$pluginId.toggle');
      expect(resolver.discover().where((c) => c.id == id), isEmpty);
      try {
        final ready = runtime.extensions.changes.firstWhere(
          (_) => resolver.discover().any((c) => c.id == id),
        );
        await tester.pumpWidget(
          AdeleApplication(
            createRuntime: () => runtime,
            bootstrapPlugins: (plugins) =>
                plugins.start(installationRoot: installations.path),
          ),
        );
        await ready.timeout(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        expect(runtime.plugins.state, ApplicationPluginState.ready);
        expect(runtime.plugins.failure, isNull);
        expect(runtime.plugins.catalog!.issues, isEmpty);
        expect(runtime.plugins.backends, isEmpty);
        expect(
          runtime.extensions.discover(orchestrationStrategyContributions),
          isEmpty,
        );
        expect(
          runtime.registry.providersFor(changeSetSourceCapability),
          isEmpty,
        );

        Future<void> tap(Finder target) => terminalTap(tester, target);

        final palette = find.byTooltip('Show Command Palette');
        final row = find.widgetWithText(ListTile, 'Toggle Diff Viewer');
        await tap(palette);
        expect(row, findsNothing);
        await tap(find.byTooltip('Close Command Palette'));
        await tap(find.text('Open fixture'));
        await tap(find.text('Session selections'));
        Future<void> open(Session session) async {
          await tap(sessionRow(session.id));
          expect(
            tester
                .widget<MainContentHost>(find.byType(MainContentHost))
                .session,
            same(session),
          );
        }

        Future<void> toggle() async {
          await tap(palette);
          expect(tester.widget<ListTile>(row).enabled, isTrue);
          await tap(row);
        }

        await open(graph.session);
        expect(find.text('Diff'), findsNothing);
        await toggle();

        void expectUnavailable(String clean) {
          expect(find.text('Diff'), findsOneWidget);
          expect(
            find.text('Diff unavailable for this Environment.'),
            findsOneWidget,
          );
          expect(find.textContaining(clean), findsNothing);
          expect(runtime.plugins.backends, isEmpty);
        }

        expectUnavailable('No unstaged changes');
        for (final (control, clean) in [
          ('Refresh', 'No unstaged changes'),
          ('Uncommitted changes', 'No uncommitted changes'),
          ('Task / Branch', 'No task changes'),
        ]) {
          final button = find.widgetWithText(TextButton, control);
          expect(tester.widget<TextButton>(button).onPressed, isNotNull);
          await tester.tap(button);
          await tester.pumpAndSettle();
          // All three scopes have the same unavailable message. Check that the
          // active scope actually changed, not just that stale text stayed put.
          final selected = control == 'Refresh' ? 'Unstaged changes' : control;
          expect(
            tester.widget<Text>(find.text(selected)).style?.fontWeight,
            FontWeight.bold,
          );
          expectUnavailable(clean);
        }
        final leave = find.byKey(const ValueKey('task-breadcrumb'));
        await tap(leave);
        await open(graph.otherSession);
        expect(find.text('Diff'), findsNothing);
        await toggle();
        expectUnavailable('No unstaged changes');
        await toggle();
        expect(find.text('Diff'), findsNothing);
        await tap(leave);
        await open(graph.session);
        expectUnavailable('No unstaged changes');
        await tap(leave);
        await open(graph.otherSession);
        expect(find.text('Diff'), findsNothing);
        for (final session in [graph.session, graph.otherSession]) {
          expect(runtime.store.runsForSession(session.id), isEmpty);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await runtime.close();
      }
    }),
  );
}
