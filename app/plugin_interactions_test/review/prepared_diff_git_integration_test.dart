@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:adele_capabilities/adele_capabilities.dart';
import 'package:adele_contract/adele_contract.dart';
import 'package:adele_core_extensions/adele_core_extensions.dart';
import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/application_plugin_bootstrap.dart';
import 'package:adele_desktop/core/environment_capability_invocation.dart';
import 'package:adele_desktop/core/environment_capability_selection.dart';
import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/presentation_preference_key.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_desktop/core/project_storage_host.dart';
import 'package:adele_desktop/core/session_feedback_host.dart';
import 'package:adele_desktop/editor/native_rich_document_editor.dart';
import 'package:adele_desktop/frontend/application_frontend_bootstrap.dart';
import 'package:adele_desktop/frontend/prepared_main_content_host.dart';
import 'package:adele_desktop/frontend/prepared_session_services.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_desktop/ui/inspection/activity_inspection_selection.dart';
import 'package:adele_desktop/ui/inspection/inspection_host.dart';
import 'package:adele_desktop/ui/main_content/main_content_host.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:adele_platform_storage/adele_platform_storage.dart';
import 'package:adele_plugin_api/adele_plugin_api.dart';
import 'package:adele_product/adele_product.dart';
import 'package:adele_project_storage/adele_project_storage.dart';
import 'package:adele_ui/adele_ui.dart';
import 'package:adele_ui/inspection_display.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:code_forge/code_forge.dart';
import 'package:crypto/crypto.dart';
import 'package:diff_viewer_contract/diff_viewer_contract.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../tools/backend_artifacts.dart';
import '../../../tools/stock_frontend_descriptors.dart';
import '../../test/support/gated_project_storage.dart';
import '../../test/support/project_provider.dart';
import '../../test/support/review_execution_fixture.dart';
import '../../test/support/stock_diff_visibility.dart';
import '../../tool/chat_frontend_compiler.dart';
import '../../tool/diff_viewer_frontend_compiler.dart';
import '../../tool/source_editor_frontend_compiler.dart';

const _gitPlugin = 'dev.adele.plugin.git';
const _diffPlugin = 'dev.adele.diff-viewer';
const _sourcePlugin = 'dev.adele.source-editor';
const _chatPlugin = 'dev.adele.plugin.chat-strategy';
const _reviewDraft =
    '  Keep this unrelated Chat draft\n\twithout submitting it.  ';
const _punctuatedPath = "b tracked + [file]; 'quoted'\tname.txt";
const _reviewPath = "b review + [file]; 'quoted'.txt";
const _fileReviewPath = "b file review + [file]; 'quoted'.txt";
const _newFileReviewPath = "b new review + [file]; 'quoted'.txt";
const _bound = Duration(seconds: 20);
const _scopes = [
  ('Unstaged changes', 'No unstaged changes'),
  ('Uncommitted changes', 'No uncommitted changes'),
  ('Task / Branch', 'No task changes'),
];
final _changes = CapabilityKey(
  id: CapabilityId('adele.diff.change-set-source'),
  majorVersion: 1,
);

void main() {
  late Directory artifacts;
  late Directory installations;
  late Directory approvalDenied;
  late Directory failedDraftBackend;
  late Directory withDraft;
  late Directory withFeedback;
  late Directory withMountedChat;
  late File host;
  late String aotRuntime;

  setUpAll(() async {
    artifacts = await Directory.systemTemp.createTemp('adele-diff-artifacts-');
    installations = await Directory('${artifacts.path}/installed').create();
    approvalDenied = await Directory(
      '${artifacts.path}/approval-denied',
    ).create();
    final repository = Directory.current.parent;
    final dart = _dartExecutable();
    aotRuntime = File(dart).parent.uri.resolve('dartaotruntime').toFilePath();
    host = File('${artifacts.path}/host.aot');
    final git = await Directory('${installations.path}/git').create();
    for (final target in [
      (
        entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
        artifact: host,
      ),
      (
        entrypoint: 'plugins/git/packages/backend/bin/git_backend.dart',
        artifact: File('${git.path}/backend.aot'),
      ),
    ]) {
      await compileAotSnapshot(
        dartExecutable: dart,
        workingDirectory: repository,
        entrypoint: target.entrypoint,
        artifact: target.artifact,
        stage: 'prepared-diff-git',
      );
    }
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: git,
      pluginId: _gitPlugin,
      displayName: 'Git',
      backend: true,
    );
    final diff = await Directory('${installations.path}/diff').create();
    await _compileDiffFrontend(
      repository.path,
      File(dart).parent.parent.path,
      '${diff.path}/frontend.evc',
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: diff,
      pluginId: _diffPlugin,
      displayName: 'Diff',
      frontend: true,
    );
    final deniedGit = await Directory('${approvalDenied.path}/git').create();
    for (final name in ['backend.aot', 'adele_plugin.installation.json']) {
      await File('${git.path}/$name').copy('${deniedGit.path}/$name');
    }
    final deniedDiff = await Directory('${approvalDenied.path}/diff').create();
    await File(
      '${diff.path}/frontend.evc',
    ).copy('${deniedDiff.path}/frontend.evc');
    await _manifest(deniedDiff, _diffPlugin, {
      'frontend': {
        'artifact': 'frontend.evc',
        'extensions': stockFrontendExtensionDescriptors[_diffPlugin]!,
        'presentations': [
          {
            ...stockFrontendDescriptors[_diffPlugin]!.single,
            'environmentBufferedProcessCapabilities': [
              {'id': _changes.id.value, 'majorVersion': 1},
            ],
          },
        ],
      },
    });
    final source = await Directory('${installations.path}/source').create();
    await File(
      '${source.path}/frontend.evc',
    ).writeAsBytes(await _compileSourceFrontend(repository.path));
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: source,
      pluginId: _sourcePlugin,
      displayName: 'Source',
      frontend: true,
    );
    final deniedSource = await Directory(
      '${approvalDenied.path}/source',
    ).create();
    await File(
      '${source.path}/frontend.evc',
    ).copy('${deniedSource.path}/frontend.evc');
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: deniedSource,
      pluginId: _sourcePlugin,
      displayName: 'Source',
      frontend: true,
    );
    failedDraftBackend = await Directory(
      '${artifacts.path}/failed-draft-backend',
    ).create();
    for (final original in [git, source, diff]) {
      final target = await Directory(
        '${failedDraftBackend.path}/${original.uri.pathSegments.where((part) => part.isNotEmpty).last}',
      ).create();
      for (final file in original.listSync().whereType<File>()) {
        await file.copy('${target.path}/${file.uri.pathSegments.last}');
      }
    }
    final failedDiff = Directory('${failedDraftBackend.path}/diff');
    await File('${failedDiff.path}/backend.aot').writeAsString('invalid AOT');
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: failedDiff,
      pluginId: _diffPlugin,
      displayName: 'Diff',
      backend: true,
      frontend: true,
    );
    withDraft = await Directory('${artifacts.path}/with-draft').create();
    for (final original in [git, source, diff]) {
      final target = await Directory(
        '${withDraft.path}/${original.uri.pathSegments.where((part) => part.isNotEmpty).last}',
      ).create();
      for (final file in original.listSync().whereType<File>()) {
        await file.copy('${target.path}/${file.uri.pathSegments.last}');
      }
    }
    final draft = Directory('${withDraft.path}/diff');
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint:
          'plugins/diff_viewer/packages/backend/bin/diff_viewer_backend.dart',
      artifact: File('${draft.path}/backend.aot'),
      stage: 'prepared-diff-review-draft',
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: draft,
      pluginId: _diffPlugin,
      displayName: 'Diff',
      backend: true,
      frontend: true,
    );
    withFeedback = await Directory('${artifacts.path}/with-feedback').create();
    for (final original in withDraft.listSync().whereType<Directory>()) {
      final copy = await Directory(
        '${withFeedback.path}/${original.uri.pathSegments.where((part) => part.isNotEmpty).last}',
      ).create();
      for (final file in original.listSync().whereType<File>()) {
        await file.copy('${copy.path}/${file.uri.pathSegments.last}');
      }
    }
    final chat = await Directory('${withFeedback.path}/chat').create();
    await compileAotSnapshot(
      dartExecutable: dart,
      workingDirectory: repository,
      entrypoint:
          'plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
      artifact: File('${chat.path}/backend.aot'),
      stage: 'prepared-diff-chat',
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: chat,
      pluginId: _chatPlugin,
      displayName: 'Chat',
      backend: true,
    );
    withMountedChat = await Directory(
      '${artifacts.path}/with-mounted-chat',
    ).create();
    for (final original in withFeedback.listSync().whereType<Directory>()) {
      final copy = await Directory(
        '${withMountedChat.path}/${original.uri.pathSegments.where((part) => part.isNotEmpty).last}',
      ).create();
      for (final file in original.listSync().whereType<File>()) {
        await file.copy('${copy.path}/${file.uri.pathSegments.last}');
      }
    }
    final chatPresentation = Directory('${withMountedChat.path}/chat');
    await _compileChatFrontend(
      repository.path,
      '${chatPresentation.path}/frontend.evc',
    );
    await publishStockPluginInstallation(
      repositoryRoot: repository,
      installationDirectory: chatPresentation,
      pluginId: _chatPlugin,
      displayName: 'Chat',
      backend: true,
      frontend: true,
    );
  });
  tearDownAll(() => artifacts.delete(recursive: true));

  late _Fixture fixture;
  void testWithFixture(
    String description,
    WidgetTesterCallback body, {
    bool feedback = false,
    Future<void> Function(Directory source)? initializeSource,
    bool? skip,
  }) {
    testWidgets(description, (tester) async {
      final initial = await tester.runAsync(
        () => _Fixture.create(
          installations: installations,
          host: host,
          aotRuntime: aotRuntime,
          feedback: feedback,
          initializeSource: initializeSource,
        ),
      );
      if (initial == null) return; // runAsync reported the setup failure.
      fixture = initial;
      // A durable reopen replaces the runtime that teardown must close.
      addTearDown(() => fixture.close());
      await body(tester);
    }, skip: skip);
  }

  Future<void> mount(
    WidgetTester tester, {
    Directory? catalog,
    bool approvalPresent = true,
    bool rememberedVisible = false,
    String? expectedBackendFailure,
    Future<void> Function()? beforeMount,
  }) async {
    tester.view.physicalSize = const Size(1600, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(
      () => fixture.start(
        catalog ?? installations,
        expectedBackendFailure: expectedBackendFailure,
      ),
    );
    if (!approvalPresent) {
      await tester.runAsync(
        () => fixture.backends.backends.single.retireProvider(
          fixture.capabilities.resolve(reviewApprovalCapability),
        ),
      );
    }
    if (beforeMount != null) await tester.runAsync(beforeMount);
    await tester.runAsync(
      () => tester.pumpWidget(fixture.widget(fixture.additionalSession)),
    );
    if (!rememberedVisible) {
      await showHiddenDiff(tester, fixture.extensions);
    }
    await _waitFor(
      tester,
      () => find.text('Unstaged changes').evaluate().isNotEmpty,
    );
  }

  testWithFixture(
    'stock EVC shows real nonprimary Git hunks, additions, deletion and refresh without mutations',
    (tester) async {
      await tester.runAsync(() async {
        await fixture.write(
          'a modified.txt',
          'context before\nAdditional edit\ncontext after\n',
        );
        await fixture.write('b new + [file].txt', 'A new untracked line\n');
        await fixture.file('c deleted.txt').delete();
        await fixture.write(
          'd staged.txt',
          'Staged only, never in this view\n',
        );
        await _git(fixture.additionalRoot, ['add', 'd staged.txt']);
        // A net HEAD comparison would hide this real unstaged reversal.
        await fixture.write('e reversal.txt', 'Index layer\n');
        await _git(fixture.additionalRoot, ['add', 'e reversal.txt']);
        await fixture.write('e reversal.txt', 'Original layer\n');
        await fixture.write('ignored.tmp', 'Ignored addition\n');
        await fixture.file('f binary.dat').writeAsBytes([0, 1, 2, 255]);
        await File(
          '${fixture.additionalWorktree.path}/outside.txt',
        ).writeAsString('Outside source scope\n');
        await File(
          '${fixture.primaryRoot.path}/a modified.txt',
        ).writeAsString('Primary worktree, not the selected Environment\n');
      });
      final before = (await tester.runAsync(fixture.fingerprint))!;
      await mount(tester);
      await _visible(tester, 'Additional edit');
      for (final text in [
        'a modified.txt',
        'Original text',
        'context before',
        'context after',
        'b new + [file].txt',
        'A new untracked line',
        'c deleted.txt',
        'Deleted baseline',
        'Index layer',
        'Original layer',
        'f binary.dat',
        'binary',
      ]) {
        expect(find.textContaining(text), findsWidgets);
      }
      expect(find.textContaining('@@ -'), findsWidgets);
      for (final absent in [
        'd staged.txt',
        'ignored.tmp',
        'outside.txt',
        'Primary worktree',
      ]) {
        expect(find.textContaining(absent), findsNothing);
      }
      expect(find.text('Diff'), findsOneWidget);
      expect(
        fixture.frontends.generations.map((generation) => generation.state),
        everyElement(InstalledFrontendState.active),
      );
      final diff = fixture.backends.catalog!.installations.singleWhere(
        (entry) => entry.metadata.id.value == _diffPlugin,
      );
      expect(diff.backendArtifactUri, isNull);
      expect(fixture.backends.backendForInstallation(diff), isNull);
      final git = fixture.backends.catalog!.installations.singleWhere(
        (entry) => entry.metadata.id.value == _gitPlugin,
      );
      expect(git.metadata.displayName, 'Git');
      expect(git.backendArtifactUri!.path, endsWith('/git/backend.aot'));
      expect(git.frontend, isNull);
      expect(
        fixture.backends.backendForInstallation(git),
        same(fixture.backends.backends.single),
      );
      final descriptor = stockFrontendDescriptors[_diffPlugin]!.single;
      expect(descriptor['order'], 200);
      expect(descriptor['capabilities'], isNull);
      expect(descriptor['backendServices'], isNull);
      expect(descriptor['optionalBackendServices'], [reviewDraftServiceId]);
      expect(descriptor['canRequestSourceDisplay'], isTrue);
      expect(descriptor['environmentReadCapabilities'], isNull);
      expect(descriptor['environmentBufferedProcessCapabilities'], [
        {'id': _changes.id.value, 'majorVersion': _changes.majorVersion},
        {'id': reviewApprovalCapability.id.value, 'majorVersion': 1},
      ]);
      final changeBinding = fixture.capabilities.resolve(_changes);
      final environmentBinding = fixture.capabilities.resolve(
        environmentProviderCapability,
      );
      expect(
        changeBinding.provider.id.value,
        'dev.adele.git.change-set-source',
      );
      expect(
        environmentBinding.provider.id.value,
        'dev.adele.environment.git-worktree',
      );
      final owner = fixture.backends.backends.single;
      expect(owner.associationFor(changeBinding), isNull);
      expect(owner.isEnvironmentBound(changeBinding), isTrue);
      expect(
        owner.allowsEnvironmentHostService(
          changeBinding,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        isTrue,
      );
      expect(
        owner.allowsEnvironmentHostService(
          changeBinding,
          AdeleEnvironmentHostService.read,
        ),
        isFalse,
      );
      final approval = fixture.capabilities.resolve(reviewApprovalCapability);
      expect(approval.provider.id.value, 'dev.adele.git.review-approval');
      expect(approval.provider.serviceId, reviewApprovalHandlerServiceId);
      expect(owner.associationFor(approval), isNull);
      expect(owner.isEnvironmentBound(approval), isTrue);
      expect(
        owner.allowsEnvironmentHostService(
          approval,
          AdeleEnvironmentHostService.bufferedProcess,
        ),
        isTrue,
      );
      expect(
        owner.allowsEnvironmentHostService(
          approval,
          AdeleEnvironmentHostService.read,
        ),
        isFalse,
      );
      expect(await tester.runAsync(fixture.fingerprint), before);

      await tester.runAsync(
        () => fixture.write(
          'a modified.txt',
          'context before\nRefreshed real content\ncontext after\n',
        ),
      );
      _refresh(tester);
      await _visible(tester, 'Refreshed real content');
      expect(find.textContaining('Additional edit'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final draftBackendFails in [false, true]) {
    testWithFixture(
      'stock Approve and Unapprove remain independent with ${draftBackendFails ? 'failed' : 'absent'} draft backend',
      (tester) async {
        await tester.runAsync(() async {
          await fixture.write(
            _reviewPath,
            _reviewContent(first: true, second: true),
          );
          await File(
            '${fixture.primaryRoot.path}/$_reviewPath',
          ).writeAsString('Primary Environment must remain untouched\n');
        });
        final before = (await tester.runAsync(fixture.reviewState))!;
        await mount(
          tester,
          catalog: draftBackendFails ? failedDraftBackend : installations,
          expectedBackendFailure: draftBackendFails ? _diffPlugin : null,
        );
        await _visible(tester, '+Selected first change');
        await _visible(tester, '+Selected second change');
        await _reviewReady(tester, 'Approve', count: 2);
        expect(_reviewAction('Comment'), findsNothing);
        expect(_reviewAction('Save comment'), findsNothing);
        expect(find.textContaining('@@ -'), findsNWidgets(2));
        expect(_reviewAction('Unapprove'), findsNothing);
        final stale = tester
            .widget<TextButton>(_reviewAction('Approve').first)
            .onPressed!;
        await tester.runAsync(() => tester.tap(_reviewAction('Approve').first));
        await _waitFor(
          tester,
          () =>
              find
                  .textContaining('+Selected first change')
                  .evaluate()
                  .isEmpty &&
              _reviewAction('Approve').evaluate().length == 1,
        );
        expect(find.textContaining('+Selected second change'), findsOneWidget);
        await tester.runAsync(
          () => fixture.expectReviewIndex(before, first: true),
        );
        expect(fixture.indexWrites, hasLength(1));
        expect(
          fixture.indexWrites.single['environmentId'],
          fixture.additional.id.value,
        );
        final afterApprove = (await tester.runAsync(fixture.reviewState))!;
        stale();
        await tester.pump();
        expect(await tester.runAsync(fixture.reviewState), afterApprove);
        expect(fixture.indexWrites, hasLength(1));

        await _selectScope(tester, 'Uncommitted changes');
        await _reviewReady(tester, 'Unapprove');
        await _reviewReady(tester, 'Approve');
        final stagedY = tester.getTopLeft(find.text('Staged changes')).dy;
        final unstagedY = tester
            .getTopLeft(find.text('Unstaged changes').last)
            .dy;
        expect(
          tester.getTopLeft(find.textContaining('+Selected first change')).dy,
          greaterThan(stagedY),
        );
        expect(
          tester.getTopLeft(find.textContaining('+Selected first change')).dy,
          lessThan(unstagedY),
        );
        expect(
          tester.getTopLeft(find.textContaining('+Selected second change')).dy,
          greaterThan(unstagedY),
        );
        expect(find.text('$_reviewPath  [modified]'), findsNWidgets(2));
        await tester.runAsync(() => tester.tap(_reviewAction('Unapprove')));
        await _visible(tester, 'No staged changes');
        await _reviewReady(tester, 'Approve', count: 2);
        expect(_reviewAction('Unapprove'), findsNothing);
        expect(find.textContaining('+Selected first change'), findsOneWidget);
        expect(find.textContaining('+Selected second change'), findsOneWidget);
        expect(await tester.runAsync(fixture.reviewState), before);
        await tester.runAsync(() => fixture.expectReviewIndex(before));
        expect(fixture.indexWrites, hasLength(2));
        expect(fixture.reads, isEmpty);
        expect(
          fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
          isNull,
        );
        expect(
          fixture.store.runsForSession(fixture.additionalSession.id),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  for (final mountChat in [false, true]) {
    testWithFixture(
      'G7b2 stock AOT EVC review submits exact multi-layer batch ${mountChat ? 'with mounted Chat notification' : 'without a Chat mount'} and reopens authoritatively',
      (tester) async {
        await tester.runAsync(() async {
          await fixture.write(
            'a modified.txt',
            'context before\nCommitted review target\ncontext after\n',
          );
          await _git(fixture.additionalRoot, ['add', '--', 'a modified.txt']);
          await _git(fixture.additionalRoot, [
            'commit',
            '-m',
            'Review submission layers',
          ]);
          await fixture.write(
            'a modified.txt',
            'context before\nStaged review target\ncontext after\n',
          );
          await _git(fixture.additionalRoot, ['add', '--', 'a modified.txt']);
          await fixture.write(
            'a modified.txt',
            'context before\nWorking review target\ncontext after\n',
          );
          await fixture.write(
            'd staged.txt',
            'Second review file without final newline',
          );
        });
        final gitBefore = (await tester.runAsync(fixture.snapshotState))!;
        final coreBefore = fixture.coreRows();
        await tester.runAsync(() async {
          fixture.executionFixture.modelGate = Completer<void>();
        });
        final catalog = mountChat ? withMountedChat : withFeedback;
        await mount(
          tester,
          catalog: catalog,
          beforeMount: () async {
            for (final session in [
              fixture.additionalSession,
              fixture.primarySession,
              fixture.store.session(SessionId('additional-peer-session'))!,
            ]) {
              await fixture.chatClient.setDraftRequest(
                session.id.value,
                _reviewDraft,
              );
            }
          },
        );
        tester.view.physicalSize = const Size(2400, 6000);
        await tester.pump();
        expect(find.text('Chat'), mountChat ? findsOneWidget : findsNothing);
        expect(fixture.additionalSession.strategyId, chatStrategyId);
        expect(
          fixture.backends.backends.map(
            (backend) => backend.connection!.pluginId,
          ),
          unorderedEquals([_gitPlugin, _diffPlugin, _chatPlugin]),
        );
        expect(
          stockFrontendDescriptors[_diffPlugin]!.single['sessionFeedback'],
          isTrue,
        );

        await _visible(tester, '+Second review file without final newline');
        await tester.runAsync(() => tester.tap(_sourceAction().last));
        await _waitFor(
          tester,
          () => find.byType(CodeForge).evaluate().length == 1,
        );
        final native = _editor(tester);
        final editorElement = tester.element(find.byType(CodeForge));
        const sourceText = 'Second review file without final newline';
        expect(native.controller!.text, sourceText);
        native.focusNode!.requestFocus();
        await tester.pump();
        await _key(tester, LogicalKeyboardKey.home, control: true);
        await _key(tester, LogicalKeyboardKey.delete);
        expect(native.controller!.text, sourceText.substring(1));

        await _selectScope(tester, 'Task / Branch');
        await _visible(tester, '+Committed review target');
        await _visible(tester, 'Pending review comments (0)');
        final snapshot = (await tester.runAsync(fixture.taskSnapshot))!;
        final selections = [
          (
            '+Committed review target',
            snapshot.committed.files.single,
            ReviewComparisonLayer.committed,
            'Committed review target',
            ReviewComparisonSide.newSide,
            "  Keep '\u03bb' and \u6771\u4eac exactly  ",
          ),
          (
            '+Staged review target',
            snapshot.uncommitted.staged.files.single,
            ReviewComparisonLayer.staged,
            'Staged review target',
            ReviewComparisonSide.newSide,
            'Keep staged e\u0301 and \u00e9 separate',
          ),
          (
            '-Staged review target',
            snapshot.uncommitted.unstaged.files.first,
            ReviewComparisonLayer.unstaged,
            'Staged review target',
            ReviewComparisonSide.oldSide,
            'Review the original old side',
          ),
          (
            '+Second review file without final newline',
            snapshot.uncommitted.unstaged.files.last,
            ReviewComparisonLayer.unstaged,
            sourceText,
            ReviewComparisonSide.newSide,
            'Second file exact comment \u{1f642}',
          ),
        ];
        final saved = <PendingReviewComment>[];
        for (final (line, file, layer, original, side, text) in selections) {
          await _beginComment(tester, line);
          await _saveComment(tester, text);
          await _visible(
            tester,
            'Pending review comments (${saved.length + 1})',
          );
          final comment = (await tester.runAsync(
            () => fixture.draftClient.snapshot(
              fixture.additionalSession.id.value,
            ),
          ))!.comments.last;
          expect(comment.text, text);
          expect(
            _anchorFields(comment.anchor),
            _anchorFields(
              _commentAnchor(fixture.additional, file, layer, original, side),
            ),
          );
          saved.add(comment);
        }
        final session = fixture.additionalSession.id.value;
        final peer = fixture.store.session(
          SessionId('additional-peer-session'),
        )!;
        final isolated = (await tester.runAsync(
          () async => [
            await fixture.draftClient.createComment(
              peer.id.value,
              saved.first.anchor,
              'Other Session pending',
            ),
            await fixture.draftClient.createComment(
              fixture.primarySession.id.value,
              _commentAnchor(
                fixture.primary,
                selections.first.$2,
                ReviewComparisonLayer.committed,
                'Committed review target',
                ReviewComparisonSide.newSide,
              ),
              'Other Environment pending',
            ),
          ],
        ))!;
        final isolatedRows = [
          _storedComment(peer.id.value, isolated.first),
          _storedComment(fixture.primarySession.id.value, isolated.last),
        ];
        final originalRows = [
          for (final comment in saved) _storedComment(session, comment),
        ];
        expect(
          fixture.commentRows().where((row) => row['session_id'] == session),
          originalRows,
        );
        await _reviewReady(tester, 'Submit Review');
        final staleSubmit = tester
            .widget<TextButton>(_reviewAction('Submit Review'))
            .onPressed!;
        await tester.ensureVisible(_reviewAction('Submit Review'));
        await tester.runAsync(() => tester.tap(_reviewAction('Submit Review')));
        await tester.runAsync(
          () => fixture.executionFixture.entered.future.timeout(_bound),
        );
        await _visible(tester, 'Review accepted. Run scheduled:');
        await _visible(tester, 'Pending review comments (0)');
        final review = (await tester.runAsync(
          () => fixture.draftClient.readReview(session),
        ))!;
        expect(review, isNotNull);
        final frozen = review;
        expect(frozen.status, ReviewSubmissionStatus.scheduled);
        expect(frozen.schedulingAttempt, 1);
        final submission = decodeSessionFeedbackSubmission(
          frozen.canonicalPayload,
        );
        expect(
          submission.comments.map(_feedbackCommentFields),
          saved.map(
            (comment) => {
              'id': comment.id,
              'version': comment.version,
              'sequence': comment.sequence,
              'text': comment.text,
              'anchor': _anchorFields(comment.anchor),
            },
          ),
        );
        expect(frozen.commentCount, saved.length);
        expect(
          encodeSessionFeedbackSubmission(submission),
          frozen.canonicalPayload,
        );
        final target = CapturedSessionFeedbackTarget.capture(
          lifecycle: fixture.lifecycle,
          session: fixture.additionalSession,
        );
        final record = (await tester.runAsync(
          () => target.lookup(frozen.submissionId),
        ))!;
        expect(record.receipt.sessionId, session);
        expect(record.receipt.submissionId, frozen.submissionId);
        expect(record.receipt.occurrenceId, frozen.occurrenceId);
        expect(record.runId, frozen.runId);
        expect(
          (await tester.runAsync(
            () => target.accept(submission),
          ))!.occurrenceId,
          record.receipt.occurrenceId,
        );
        expect(
          encodeSessionFeedbackSubmission(record.submission),
          frozen.canonicalPayload,
        );
        final chat = (await tester.runAsync(
          () => fixture.chatClient.snapshot(session),
        ))!;
        expect(chat.entries, hasLength(1));
        expect(chat.entries.single.id, frozen.occurrenceId);
        expect(chat.entries.single.role, 'user');
        expect(chat.entries.single.runId, frozen.runId);
        expect(chat.entries.single.feedback!.kind, ChatFeedbackKind.codeReview);
        expect(chat.entries.single.feedback!.submissionId, frozen.submissionId);
        expect(chat.entries.single.feedback!.commentCount, saved.length);
        expect(chat.entries.single.content, endsWith(frozen.canonicalPayload));
        expect(chat.draftRequest, _reviewDraft);
        expect(fixture.feedbackRows(), [
          {
            'session_id': session,
            'submission_id': frozen.submissionId,
            'canonical_payload': frozen.canonicalPayload,
            'entry_id': frozen.occurrenceId,
          },
        ]);
        expect(reviewModelMessages(fixture.executionFixture.requests.single), [
          chat.entries.single.content,
        ]);
        expect(
          fixture.executionFixture.requests.single['instructions'],
          isNot(contains(frozen.canonicalPayload)),
        );
        if (mountChat) {
          await _visible(tester, _compactFeedback(saved.length));
          final descriptor = fixture.frontends.generations
              .singleWhere(
                (value) => value.installation.metadata.id.value == _chatPlugin,
              )
              .installation
              .frontend!
              .presentations
              .whereType<PreparedSessionContentInspection>()
              .single;
          expect(descriptor.contentKind, chatFeedbackInspectionKind);
          expect(descriptor.backendServices, [chatFeedbackInspectionServiceId]);
          expect(find.text(chat.entries.single.content), findsNothing);
          expect(find.textContaining(frozen.canonicalPayload), findsNothing);
          expect(fixture.inspection.cards, isEmpty);
          final composer = tester.widget<NativeRichDocumentEditorView>(
            find.byType(NativeRichDocumentEditorView),
          );
          expect(composer.editor.snapshot()['markdown'], _reviewDraft);
        }
        staleSubmit();
        await tester.pump();
        expect(fixture.feedbackRows(), hasLength(1));
        expect(fixture.commentRows(), unorderedEquals(isolatedRows));
        expect(await tester.runAsync(fixture.snapshotState), gitBefore);

        await _beginComment(
          tester,
          '+Second review file without final newline',
        );
        await _saveComment(tester, 'Next pending batch is independent');
        await _visible(tester, 'Pending review comments (1)');
        final next = (await tester.runAsync(
          () => fixture.draftClient.snapshot(session),
        ))!.comments.single;
        expect(next.sequence, greaterThan(saved.last.sequence));
        expect(next.id, isNot(isIn(saved.map((comment) => comment.id))));
        final controller = fixture.controllers[fixture.additionalSession.id]!;
        await tester.runAsync(() async {
          fixture.executionFixture.release();
          await controller.activeRunFuture?.timeout(_bound);
        });
        expect(controller.failure, isNull);
        expect(fixture.executionFixture.requests, hasLength(2));
        for (final request in fixture.executionFixture.requests) {
          expect(reviewModelMessages(request), [chat.entries.single.content]);
          expect(
            jsonEncode(request),
            isNot(contains('Next pending batch is independent')),
          );
          expect(reviewModelMessages(request), isNot(contains(_reviewDraft)));
        }
        expect(fixture.executionFixture.executedSessions, [session]);
        expect(
          fixture.store
              .runsForSession(fixture.additionalSession.id)
              .single
              .id
              .value,
          frozen.runId,
        );
        expect(
          fixture.store
              .runsForSession(fixture.additionalSession.id)
              .single
              .state,
          RunTerminalState.completed,
        );
        final terminal = (await tester.runAsync(
          () => fixture.chatClient.snapshot(session),
        ))!;
        expect(
          terminal.entries.where((entry) => entry.role == 'user'),
          hasLength(1),
        );
        expect(
          terminal.entries.where(
            (entry) => entry.content == ReviewExecutionFixture.answer,
          ),
          hasLength(1),
        );
        expect(terminal.draftRequest, _reviewDraft);
        if (mountChat) {
          final answer = find.text(
            ReviewExecutionFixture.answer,
            findRichText: true,
          );
          await _waitFor(tester, () => answer.evaluate().isNotEmpty);
          final compact = find.text(_compactFeedback(saved.length));
          final activity = find.text('Tool: review_probe');
          expect(activity, findsOneWidget);
          expect(
            tester.getTopLeft(compact).dy,
            lessThan(tester.getTopLeft(activity).dy),
          );
          expect(
            tester.getTopLeft(activity).dy,
            lessThan(tester.getTopLeft(answer).dy),
          );
          final otherWindow = WindowInspection()
            ..presentSession(fixture.additionalSession);
          final first = await _inspectFeedback(tester, fixture, frozen, saved);
          final second = await _inspectFeedback(tester, fixture, frozen, saved);
          expect(second.id, isNot(same(first.id)));
          expect(fixture.inspection.cards.last.id, same(first.id));
          expect(otherWindow.cards, isEmpty);
          otherWindow.dispose();
          await _inspectionControl(tester, first, 'Collapse Inspection');
          expect(fixture.inspection.cards.last.isCollapsed, isTrue);
          expect(second.content!.isActive, isTrue);
          await _inspectionControl(tester, first, 'Expand Inspection');
          expect(fixture.inspection.cards.last.content, same(first.content));
          await _inspectionControl(tester, second, 'Dismiss Inspection');
          expect(first.content!.isActive, isTrue);
          expect(fixture.inspection.cards, hasLength(1));
          final tool = controller
              .retainedActivityForRun(RunId(frozen.runId!))!
              .tools
              .single;
          // The compact label is inside IgnorePointer; its enclosing button is
          // the actual activity-opening control, not the text render object.
          final activityButton = find.widgetWithText(
            TextButton,
            'Tool: review_probe',
          );
          await tester.ensureVisible(activityButton);
          await tester.pump();
          expect(activityButton.hitTestable(), findsOneWidget);
          await tester.tap(activityButton.hitTestable());
          await tester.pump();
          expect(fixture.inspection.cards, hasLength(2));
          expect(
            fixture.inspection.cards.first.target,
            isA<ModelOutputInspectionTarget>(),
          );
          final inspected =
              fixture.inspection.cards.first.target
                  as ModelOutputInspectionTarget;
          expect(inspected.sessionId, fixture.additionalSession.id);
          expect(inspected.runId.value, frozen.runId);
          expect(inspected.modelInvocationId, tool.modelInvocationId);
          expect(inspected.outputSequence, tool.proposalSequence);
          expect(fixture.inspection.cards.first.content, isNull);
          expect(fixture.inspection.cards.last.id, same(first.id));
          fixture.inspection.clear();
          await tester.pump();
        }
        for (final other in [peer, fixture.primarySession]) {
          final otherChat = (await tester.runAsync(
            () => fixture.chatClient.snapshot(other.id.value),
          ))!;
          expect(otherChat.entries, isEmpty);
          expect(otherChat.draftRequest, _reviewDraft);
          expect(fixture.store.runsForSession(other.id), isEmpty);
          expect(fixture.lifecycle.runActivitiesForSession(other.id), isEmpty);
        }
        expect(
          fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
          isNull,
        );
        expect({
          ...fixture.coreRows(),
          'adele_product_runs': coreBefore['adele_product_runs'],
        }, coreBefore);
        expect(tester.element(find.byType(CodeForge)), same(editorElement));
        expect(_editor(tester).controller, same(native.controller));
        expect(_editor(tester).undoController, same(native.undoController));
        expect(native.controller!.text, sourceText.substring(1));
        native.focusNode!.requestFocus();
        await tester.pump();
        await _key(tester, LogicalKeyboardKey.keyZ, control: true);
        expect(native.controller!.text, sourceText);
        expect(await tester.runAsync(fixture.snapshotState), gitBefore);

        await tester.pumpWidget(const SizedBox.shrink());
        fixture.frontends.unbind(fixture.additionalSession);
        await tester.runAsync(
          () => tester.pumpWidget(fixture.widget(fixture.additionalSession)),
        );
        await _visible(
          tester,
          'Review accepted. Run scheduled: ${frozen.runId}',
        );
        await _visible(tester, 'Next pending batch is independent');
        if (mountChat) {
          await _visible(tester, _compactFeedback(saved.length));
          expect(fixture.inspection.cards, isEmpty);
          await _inspectFeedback(tester, fixture, frozen, saved);
          fixture.inspection.clear();
          await tester.pump();
        }
        expect(fixture.executionFixture.requests, hasLength(2));
        expect(fixture.feedbackRows(), hasLength(1));
        final durableComments = fixture.commentRows();
        await tester.pumpWidget(const SizedBox.shrink());
        final priorSession = fixture.additionalSession;
        fixture = (await tester.runAsync(fixture.reopen))!;
        expect(fixture.additionalSession, isNot(same(priorSession)));
        expect(fixture.additionalSession.id, priorSession.id);
        await mount(tester, catalog: catalog, rememberedVisible: true);
        await _visible(
          tester,
          'Review accepted. Run scheduled: ${frozen.runId}',
        );
        await _visible(tester, 'Next pending batch is independent');
        final restored = (await tester.runAsync(
          () => fixture.draftClient.readReview(session),
        ))!;
        expect(restored.canonicalPayload, frozen.canonicalPayload);
        expect(restored.submissionId, frozen.submissionId);
        expect(restored.occurrenceId, frozen.occurrenceId);
        expect(restored.runId, frozen.runId);
        expect(restored.status, ReviewSubmissionStatus.scheduled);
        expect(fixture.commentRows(), durableComments);
        expect(fixture.feedbackRows(), hasLength(1));
        expect(fixture.executionFixture.requests, isEmpty);
        expect(
          fixture.store.runsForSession(fixture.additionalSession.id),
          hasLength(1),
        );
        expect(
          (await tester.runAsync(
            () => fixture.chatClient.snapshot(session),
          ))!.draftRequest,
          _reviewDraft,
        );
        expect(await tester.runAsync(fixture.snapshotState), gitBefore);
        if (mountChat) {
          await _visible(tester, _compactFeedback(saved.length));
          expect(fixture.inspection.cards, isEmpty);
          final rows = fixture.chatRows();
          await tester.runAsync(() async {
            await fixture.frontends.generations
                .singleWhere(
                  (generation) =>
                      generation.installation.metadata.id.value == _diffPlugin,
                )
                .close();
            await fixture.connectionFor(_diffPlugin).close();
          });
          await tester.pump();
          expect(find.text('Diff'), findsNothing);
          await _inspectFeedback(tester, fixture, frozen, saved);
          expect(fixture.chatRows(), rows);
          expect(fixture.commentRows(), durableComments);
          expect(fixture.executionFixture.requests, isEmpty);
          expect(await tester.runAsync(fixture.snapshotState), gitBefore);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      feedback: true,
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'G7c2 compiled feedback inspects before Run and survives scheduling, retrieval and renderer failures',
    (tester) async {
      await tester.runAsync(
        () => fixture.write('a modified.txt', 'Unscheduled review target\n'),
      );
      final gitBefore = (await tester.runAsync(fixture.snapshotState))!;
      await mount(
        tester,
        catalog: withMountedChat,
        beforeMount: () => fixture.chatClient.setDraftRequest(
          fixture.additionalSession.id.value,
          _reviewDraft,
        ),
      );
      tester.view.physicalSize = const Size(2400, 3000);
      await tester.pump();
      await _visible(tester, '+Unscheduled review target');
      await _beginComment(tester, '+Unscheduled review target');
      await _saveComment(tester, 'Keep this accepted comment without a Run.');
      final session = fixture.additionalSession.id.value;
      final saved = (await tester.runAsync(
        () => fixture.draftClient.snapshot(session),
      ))!.comments;
      // The real dispatcher completes these futures while runAsync is awaiting
      // them, so their completers must not belong to the widget fake-async zone.
      final gate = (await tester.runAsync(
        () async => fixture.storageProbes[_diffPlugin]!.holdTransaction(
          afterCommit: true,
          sqlContains: 'UPDATE adele_diff_review_handoffs',
          parameters: {':status': 'schedulingPending'},
        ),
      ))!;
      await _reviewReady(tester, 'Submit Review');
      await tester.ensureVisible(_reviewAction('Submit Review'));
      await tester.pump();
      expect(_reviewAction('Submit Review').hitTestable(), findsOneWidget);
      await tester.runAsync(
        () => tester.tap(_reviewAction('Submit Review').hitTestable()),
      );
      await tester.runAsync(() => gate.entered.future.timeout(_bound));
      await _visible(tester, _compactFeedback(1));
      final pending = (await tester.runAsync(
        () => fixture.draftClient.readReview(session),
      ))!;
      expect(pending.status, ReviewSubmissionStatus.schedulingPending);
      expect(pending.runId, isNull);
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(fixture.executionFixture.requests, isEmpty);
      final first = await _inspectFeedback(tester, fixture, pending, saved);
      final acceptedRows = fixture.chatRows();
      await tester.runAsync(() async {
        await fixture.executionFixture.retireProvider();
        gate.release();
        await gate.settled.future.timeout(_bound);
      });
      await _visible(tester, 'Review accepted. Run not started.');
      final accepted = (await tester.runAsync(
        () => fixture.draftClient.readReview(session),
      ))!;
      expect(accepted.status, ReviewSubmissionStatus.accepted);
      expect(accepted.schedulingAttempt, 1);
      expect(accepted.runId, isNull);
      expect(fixture.chatRows(), acceptedRows);
      expect(fixture.feedbackRows(), hasLength(1));
      expect(fixture.commentRows(), isEmpty);
      final chat = (await tester.runAsync(
        () => fixture.chatClient.snapshot(session),
      ))!;
      expect(chat.entries, hasLength(1));
      expect(chat.entries.single.feedback!.commentCount, 1);
      expect(chat.entries.single.content, endsWith(accepted.canonicalPayload));
      expect(find.text(chat.entries.single.content), findsNothing);
      expect(chat.draftRequest, _reviewDraft);
      expect(
        tester
            .widget<NativeRichDocumentEditorView>(
              find.byType(NativeRichDocumentEditorView),
            )
            .editor
            .snapshot()['markdown'],
        _reviewDraft,
      );
      expect(fixture.executionFixture.requests, isEmpty);
      expect(
        fixture.lifecycle.runActivitiesForSession(fixture.additionalSession.id),
        isEmpty,
      );

      // A fresh card must fail locally rather than borrowing canonical snapshots
      // or the retained successful card's full payload after storage retirement.
      fixture.connectionFor(_chatPlugin).revokeInfrastructureContext();
      await tester.runAsync(
        () => tester.tap(find.widgetWithText(TextButton, 'Inspect')),
      );
      await _visible(tester, 'Review feedback is unavailable.');
      expect(fixture.inspection.cards, hasLength(2));
      expect(first.content!.isActive, isTrue);
      expect(find.text(_compactFeedback(1)), findsOneWidget);
      expect(fixture.chatRows(), acceptedRows);

      final renderer = first.content!.presenter;
      final generation = fixture.frontends.generations.singleWhere(
        (value) => value.installation.metadata.id.value == _chatPlugin,
      );
      await tester.runAsync(
        () => generation.retire(
          sessionContentInspectionContributions,
          renderer.id,
        ),
      );
      await _visible(tester, 'Content Inspection is unavailable.');
      expect(first.content!.isActive, isFalse);
      expect(renderer.validate, throwsA(isA<StaleExtensionBinding>()));
      final previousCards = fixture.inspection.cards;
      var factories = 0;
      final replacement = fixture.extensions.register(
        point: sessionContentInspectionContributions,
        id: renderer.id,
        value: SessionContentInspectionContribution(
          kind: SessionContentKind(chatFeedbackInspectionKind),
          createPresentation: (_) {
            factories++;
            throw StateError(
              'Injected renderer failure must remain card-local.',
            );
          },
        ),
      );
      await tester.pump();
      expect(factories, 0, reason: 'Old cards cannot retarget a replacement.');
      await tester.runAsync(
        () => tester.tap(find.widgetWithText(TextButton, 'Inspect')),
      );
      await tester.pump();
      expect(factories, 1);
      expect(fixture.inspection.cards, hasLength(previousCards.length + 1));
      expect(fixture.inspection.cards.last.id, same(first.id));
      expect(find.text('Content Inspection is unavailable.'), findsWidgets);
      expect(find.text(_compactFeedback(1)), findsOneWidget);
      expect(find.text(chat.entries.single.content), findsNothing);
      expect(fixture.chatRows(), acceptedRows);
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(fixture.executionFixture.requests, isEmpty);
      expect(await tester.runAsync(fixture.snapshotState), gitBefore);
      await tester.runAsync(replacement.close);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    feedback: true,
    skip: !Platform.isLinux,
  );

  for (final retirement in ['dismissal', 'backend', 'renderer']) {
    testWithFixture(
      'G7c2 actual Chat AOT read after $retirement cannot publish late feedback',
      (tester) async {
        await tester.runAsync(
          () => fixture.write('a modified.txt', 'Late feedback source\n'),
        );
        await mount(
          tester,
          catalog: withMountedChat,
          beforeMount: () => fixture.chatClient.setDraftRequest(
            fixture.additionalSession.id.value,
            _reviewDraft,
          ),
        );
        tester.view.physicalSize = const Size(2400, 3000);
        await tester.pump();
        const body =
            'Accepted feedback must not appear after its card retires.';
        await _visible(tester, '+Late feedback source');
        await _beginComment(tester, '+Late feedback source');
        await _saveComment(tester, body);
        final session = fixture.additionalSession.id.value;
        final saved = (await tester.runAsync(
          () => fixture.draftClient.snapshot(session),
        ))!.comments;
        await _reviewReady(tester, 'Submit Review');
        await tester.ensureVisible(_reviewAction('Submit Review'));
        await tester.pump();
        expect(_reviewAction('Submit Review').hitTestable(), findsOneWidget);
        await tester.runAsync(
          () => tester.tap(_reviewAction('Submit Review').hitTestable()),
        );
        await _visible(tester, 'Review accepted. Run scheduled:');
        await tester.runAsync(() async {
          final controller = fixture.controllers[fixture.additionalSession.id]!;
          await controller.activeRunFuture?.timeout(_bound);
          expect(controller.failure, isNull);
        });
        await _waitFor(
          tester,
          () => find
              .text(ReviewExecutionFixture.answer, findRichText: true)
              .evaluate()
              .isNotEmpty,
        );
        await _visible(tester, _compactFeedback(1));
        final review = (await tester.runAsync(
          () => fixture.draftClient.readReview(session),
        ))!;
        expect(review.status, ReviewSubmissionStatus.scheduled);
        expect(fixture.executionFixture.requests, hasLength(2));
        expect(fixture.inspection.cards, isEmpty);
        final rows = fixture.chatRows();
        final comments = fixture.commentRows();
        final core = fixture.coreRows();
        final modelRequests = jsonEncode(fixture.executionFixture.requests);
        final toolExecutions = [...fixture.executionFixture.executedSessions];
        final git = (await tester.runAsync(fixture.snapshotState))!;
        final probe = fixture.storageProbes[_chatPlugin]!;
        final callsBefore = probe.calls.length;
        final gate = (await tester.runAsync(
          () async => probe.holdQueryResponse(
            sqlContains:
                'SELECT f.session_id, f.submission_id, f.canonical_payload',
            parameters: {':session': session, ':identity': review.occurrenceId},
          ),
        ))!;
        addTearDown(gate.release);
        final inspect = find.widgetWithText(TextButton, 'Inspect');
        await tester.ensureVisible(inspect);
        await tester.pump();
        expect(inspect.hitTestable(), findsOneWidget);
        await tester.runAsync(() => tester.tap(inspect.hitTestable()));
        await _waitFor(tester, () => gate.entered.isCompleted);
        final response = (await tester.runAsync(
          () => gate.entered.future.timeout(_bound),
        ))!;
        // The actual Chat AOT requested its joined durable payload, and real SQL
        // has returned it. Only delivery across the captured grant remains held.
        final row =
            ((response['payload']! as List).single as Map)['values']! as Map;
        expect(row['canonical_payload'], review.canonicalPayload);
        expect(row['entry_id'], review.occurrenceId);
        expect(row['run_id'], review.runId);
        final card = fixture.inspection.cards.single;
        final presenter = card.content!.presenter;
        expect(card.content!.occurrenceId.value, review.occurrenceId);
        expect(find.text('Comment text: $body'), findsNothing);
        if (retirement == 'dismissal') {
          await _inspectionControl(tester, card, 'Dismiss Inspection');
          expect(card.content!.isActive, isFalse);
          expect(fixture.inspection.cards, isEmpty);
        } else if (retirement == 'backend') {
          final connection = fixture.connectionFor(_chatPlugin);
          await tester.runAsync(connection.close);
          expect(connection.isClosed, isTrue);
          await _visible(tester, 'Review feedback is unavailable.');
        } else {
          final generation = fixture.frontends.generations.singleWhere(
            (value) => value.installation.metadata.id.value == _chatPlugin,
          );
          await tester.runAsync(
            () => generation.retire(
              sessionContentInspectionContributions,
              presenter.id,
            ),
          );
          expect(card.content!.isActive, isFalse);
          expect(presenter.validate, throwsA(isA<StaleExtensionBinding>()));
          await _visible(tester, 'Content Inspection is unavailable.');
        }
        expect(gate.settled.isCompleted, isFalse);
        await tester.runAsync(() async {
          gate.release();
          await gate.settled.future.timeout(_bound);
          // Round-trip the surviving AOT owner after releasing the response,
          // rather than checking absence before the child runtime can settle it.
          if (retirement == 'backend') {
            expect(
              (await fixture.draftClient.readReview(session))!.runId,
              review.runId,
            );
          } else {
            final accepted = await fixture.feedbackClient.readAcceptedFeedback(
              session,
              review.occurrenceId!,
            );
            expect(accepted.comments.single.text, body);
          }
        });
        await tester.pump();
        expect(find.text('Comment text: $body'), findsNothing);
        expect(
          find.text(
            'Source excerpt: ${inspectionDisplayText(saved.single.anchor.sourceExcerpt)}',
          ),
          findsNothing,
        );
        expect(find.textContaining(review.canonicalPayload), findsNothing);
        expect(
          fixture.inspection.cards,
          hasLength(retirement == 'dismissal' ? 0 : 1),
        );
        if (retirement != 'dismissal') {
          expect(fixture.inspection.cards.single.id, same(card.id));
          expect(
            fixture.inspection.cards.single.content!.presenter,
            same(presenter),
          );
        }
        if (retirement != 'backend') {
          expect(find.text(_compactFeedback(1)), findsOneWidget);
          expect(
            tester
                .widget<NativeRichDocumentEditorView>(
                  find.byType(NativeRichDocumentEditorView),
                )
                .editor
                .snapshot()['markdown'],
            _reviewDraft,
          );
        }
        expect(
          probe.calls.skip(callsBefore),
          everyElement(
            isIn([
              projectStorageServiceIsDurableSessionId,
              projectStorageServiceQueryForSessionId,
            ]),
          ),
        );
        expect(fixture.chatRows(), rows);
        expect(fixture.commentRows(), comments);
        expect(fixture.coreRows(), core);
        expect(jsonEncode(fixture.executionFixture.requests), modelRequests);
        expect(fixture.executionFixture.executedSessions, toolExecutions);
        expect(await tester.runAsync(fixture.snapshotState), git);
        if (retirement == 'dismissal') {
          final fresh = await _inspectFeedback(tester, fixture, review, saved);
          expect(fresh.id, isNot(same(card.id)));
          expect(fresh.content, isNot(same(card.content)));
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      feedback: true,
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'G7b2 actual waiting Chat Run fences preparation from a retained compiled Submit callback',
    (tester) async {
      await tester.runAsync(
        () => fixture.write('a modified.txt', 'Waiting review target\n'),
      );
      final approval = fixture.extensions.register(
        point: toolAuthorizationPolicies,
        id: ExtensionId('test.review.ask-for-probe'),
        value: ToolAuthorizationPolicyContribution(
          evaluate: (request) => request.toolId == ReviewExecutionFixture.toolId
              ? ToolAuthorizationDecision.ask
              : ToolAuthorizationDecision.abstain,
        ),
      );
      addTearDown(approval.close);
      final gitBefore = (await tester.runAsync(fixture.snapshotState))!;
      await mount(
        tester,
        catalog: withFeedback,
        beforeMount: () => fixture.chatClient.setDraftRequest(
          fixture.additionalSession.id.value,
          _reviewDraft,
        ),
      );
      await _visible(tester, '+Waiting review target');
      await _beginComment(tester, '+Waiting review target');
      await _saveComment(tester, 'Do not merge this into the waiting Run');
      await _reviewReady(tester, 'Submit Review');
      final retainedSubmit = tester
          .widget<TextButton>(_reviewAction('Submit Review'))
          .onPressed!;
      final comments = fixture.commentRows();
      final session = fixture.additionalSession.id.value;
      final ordinary = (await tester.runAsync(
        () => fixture.chatClient.appendUserMessage(
          session,
          'Ordinary request awaiting tool approval',
        ),
      ))!;
      final controller = fixture.controllerFor(fixture.additionalSession, null);
      await tester.runAsync(() async {
        await controller.startRun();
        await controller.activeRunFuture!.timeout(_bound);
      });
      expect(controller.pendingApproval, isNotNull);
      expect(controller.isRunning, isTrue);
      expect(
        fixture.lifecycle.hasSessionExecution(fixture.additionalSession),
        isTrue,
      );
      final pendingApproval = controller.pendingApproval;
      retainedSubmit();
      await tester.pump();
      expect(
        await tester.runAsync(() => fixture.draftClient.readReview(session)),
        isNull,
      );
      expect(fixture.commentRows(), comments);
      expect(fixture.feedbackRows(), isEmpty);
      expect(controller.pendingApproval, same(pendingApproval));
      expect(fixture.executionFixture.requests, hasLength(1));
      expect(fixture.executionFixture.executedSessions, isEmpty);
      final chat = (await tester.runAsync(
        () => fixture.chatClient.snapshot(session),
      ))!;
      expect(chat.entries, hasLength(1));
      expect(chat.entries.single.id, ordinary.id);
      expect(chat.entries.single.runId, controller.latestRunId!.value);
      expect(chat.draftRequest, _reviewDraft);
      expect(await tester.runAsync(fixture.snapshotState), gitBefore);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    feedback: true,
    skip: !Platform.isLinux,
  );

  for (final checkpoint in [
    'afterReceipt',
    'beforeScheduling',
    'afterScheduling',
  ]) {
    testWithFixture(
      'G7b2 compiled retired view $checkpoint preserves durable status without duplicate delivery or scheduling',
      (tester) async {
        await tester.runAsync(
          () => fixture.write('a modified.txt', 'Retirement review target\n'),
        );
        final gitBefore = (await tester.runAsync(fixture.snapshotState))!;
        await mount(
          tester,
          catalog: withFeedback,
          beforeMount: () => fixture.chatClient.setDraftRequest(
            fixture.additionalSession.id.value,
            _reviewDraft,
          ),
        );
        await _visible(tester, '+Retirement review target');
        await _beginComment(tester, '+Retirement review target');
        await _saveComment(
          tester,
          'Retain this exact review across retirement',
        );
        await _visible(tester, 'Pending review comments (1)');
        final session = fixture.additionalSession.id.value;
        final selectedStatus = switch (checkpoint) {
          'afterReceipt' => 'accepted',
          'beforeScheduling' => 'schedulingPending',
          _ => 'scheduled',
        };
        final gate = (await tester.runAsync(
          () async => fixture.storageProbes[_diffPlugin]!.holdTransaction(
            afterCommit: checkpoint != 'afterReceipt',
            parameters: {':status': selectedStatus},
          ),
        ))!;
        await _reviewReady(tester, 'Submit Review');
        await tester.runAsync(() => tester.tap(_reviewAction('Submit Review')));
        await tester.runAsync(() => gate.entered.future.timeout(_bound));
        final beforeAck = (await tester.runAsync(
          () => fixture.draftClient.readReview(session),
        ))!;
        expect(beforeAck, isNotNull);
        expect(fixture.feedbackRows(), hasLength(1));
        final receiptRows = fixture.feedbackRows();
        final acceptedChat = (await tester.runAsync(
          () => fixture.chatClient.snapshot(session),
        ))!;
        expect(
          acceptedChat.entries.where((entry) => entry.role == 'user'),
          hasLength(1),
        );
        expect(acceptedChat.draftRequest, _reviewDraft);
        if (checkpoint == 'afterReceipt') {
          expect(beforeAck.status, ReviewSubmissionStatus.deliveryPending);
          expect(
            (await tester.runAsync(
              () => fixture.draftClient.snapshot(session),
            ))!.comments,
            hasLength(1),
          );
        } else {
          expect(beforeAck.status.name, selectedStatus);
          expect(
            (await tester.runAsync(
              () => fixture.draftClient.snapshot(session),
            ))!.comments,
            isEmpty,
          );
        }
        if (checkpoint != 'afterScheduling') {
          expect(fixture.executionFixture.requests, isEmpty);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        fixture.frontends.unbind(fixture.additionalSession);
        await tester.runAsync(() async {
          gate.release();
          await gate.settled.future.timeout(_bound);
        });
        if (checkpoint == 'afterScheduling') {
          await tester.runAsync(() async {
            await fixture
                .controllers[fixture.additionalSession.id]!
                .activeRunFuture
                ?.timeout(_bound);
          });
        }
        await tester.runAsync(
          () => tester.pumpWidget(fixture.widget(fixture.additionalSession)),
        );
        final expectedText = switch (checkpoint) {
          'afterReceipt' => 'Review accepted. Run scheduling not recorded.',
          'beforeScheduling' => 'Reconcile Run',
          _ => 'Review accepted. Run scheduled:',
        };
        await _visible(tester, expectedText);
        final recovered = (await tester.runAsync(
          () => fixture.draftClient.readReview(session),
        ))!;
        expect(recovered.status.name, selectedStatus);
        expect(recovered.canonicalPayload, beforeAck.canonicalPayload);
        expect(recovered.submissionId, beforeAck.submissionId);
        expect(recovered.occurrenceId, receiptRows.single['entry_id']);
        expect(fixture.feedbackRows(), receiptRows);
        expect(
          fixture.executionFixture.requests,
          hasLength(checkpoint == 'afterScheduling' ? 2 : 0),
        );
        if (checkpoint == 'beforeScheduling') {
          await tester.runAsync(
            () => tester.tap(_reviewAction('Reconcile Run')),
          );
          await tester.pump();
          expect(fixture.executionFixture.requests, isEmpty);
          expect(
            (await tester.runAsync(
              () => fixture.draftClient.readReview(session),
            ))!.status,
            ReviewSubmissionStatus.schedulingPending,
          );
        }
        final oldSession = fixture.additionalSession;
        await tester.pumpWidget(const SizedBox.shrink());
        fixture = (await tester.runAsync(fixture.reopen))!;
        expect(fixture.additionalSession, isNot(same(oldSession)));
        await mount(tester, catalog: withFeedback, rememberedVisible: true);
        await _visible(tester, expectedText);
        expect(fixture.feedbackRows(), receiptRows);
        expect(fixture.executionFixture.requests, isEmpty);
        expect(
          fixture.store.runsForSession(fixture.additionalSession.id),
          hasLength(checkpoint == 'afterScheduling' ? 1 : 0),
        );
        expect(await tester.runAsync(fixture.snapshotState), gitBefore);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      feedback: true,
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'G7a2 compiled comments retain exact multi-file layered anchors and isolate Sessions without Git writes',
    (tester) async {
      const firstText = "  Review '\u03bb'; keep \u6771\u4eac and \u{1f642}  ";
      const editedText = '  Edited e\u0301 and \u00e9; retain spaces  ';
      await tester.runAsync(() async {
        await fixture.write(
          'a modified.txt',
          'context before\nCommitted comment target\ncontext after\n',
        );
        await _git(fixture.additionalRoot, ['add', '--', 'a modified.txt']);
        await _git(fixture.additionalRoot, ['commit', '-m', 'Comment layers']);
        await fixture.write(
          'a modified.txt',
          'context before\nStaged comment target\ncontext after\n',
        );
        await _git(fixture.additionalRoot, ['add', '--', 'a modified.txt']);
        await fixture.write(
          'a modified.txt',
          'context before\nWorking comment target\ncontext after\n',
        );
        await fixture.write('d staged.txt', 'Second file comment target');
        await File(
          '${fixture.primaryRoot.path}/a modified.txt',
        ).writeAsString('Primary comment target\n');
      });
      final before = (await tester.runAsync(fixture.snapshotState))!;
      final coreBefore = fixture.coreRows();
      await mount(tester, catalog: withDraft);
      tester.view.physicalSize = const Size(1600, 5000);
      await tester.pump();
      await _selectScope(tester, 'Task / Branch');
      await _visible(tester, '+Committed comment target');
      await _reviewReady(tester, 'Approve', count: 2);
      await _visible(tester, 'Pending review comments (0)');
      final snapshot = (await tester.runAsync(fixture.taskSnapshot))!;
      final committed = snapshot.committed.files.single;
      final staged = snapshot.uncommitted.staged.files.single;
      final unstaged = snapshot.uncommitted.unstaged.files;
      final selections = [
        (
          '+Committed comment target',
          _commentAnchor(
            fixture.additional,
            committed,
            ReviewComparisonLayer.committed,
            'Committed comment target',
            ReviewComparisonSide.newSide,
          ),
          firstText,
        ),
        (
          '+Staged comment target',
          _commentAnchor(
            fixture.additional,
            staged,
            ReviewComparisonLayer.staged,
            'Staged comment target',
            ReviewComparisonSide.newSide,
          ),
          'Staged comment body',
        ),
        (
          '-Staged comment target',
          _commentAnchor(
            fixture.additional,
            unstaged.singleWhere(
              (file) => file.relativePath == 'a modified.txt',
            ),
            ReviewComparisonLayer.unstaged,
            'Staged comment target',
            ReviewComparisonSide.oldSide,
          ),
          'Old-side comment body',
        ),
        (
          '+Second file comment target',
          _commentAnchor(
            fixture.additional,
            unstaged.singleWhere((file) => file.relativePath == 'd staged.txt'),
            ReviewComparisonLayer.unstaged,
            'Second file comment target',
            ReviewComparisonSide.newSide,
          ),
          'Second file comment body',
        ),
      ];
      expect(committed.reviewRevision, isNull);
      expect(committed.commentComparisonIdentity, isNotNull);
      expect(staged.commentComparisonIdentity, isNot(staged.reviewRevision));
      final processesBefore = fixture.processes.length;
      await _beginComment(tester, selections.first.$1);
      expect(tester.widget<TextField>(find.byType(TextField)).maxLines, 1);
      await tester.enterText(find.byType(TextField), '   ');
      await tester.pump();
      await tester.tap(_reviewAction('Save comment'));
      await _visible(tester, 'Enter a nonblank single-line comment');
      expect(fixture.commentRows(), isEmpty);
      await tester.enterText(find.byType(TextField), 'Canceled comment');
      await tester.tap(_reviewAction('Cancel editing'));
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      expect(fixture.commentRows(), isEmpty);

      final saved = <PendingReviewComment>[];
      for (final (line, anchor, text) in selections) {
        await _beginComment(tester, line);
        await _saveComment(tester, text);
        await _visible(tester, 'Pending review comments (${saved.length + 1})');
        final comments = (await tester.runAsync(
          () =>
              fixture.draftClient.snapshot(fixture.additionalSession.id.value),
        ))!.comments;
        final comment = comments.last;
        expect(comment.text, text);
        expect(comment.version, 1);
        expect(comment.sequence, saved.length + 1);
        expect(_anchorFields(comment.anchor), _anchorFields(anchor));
        saved.add(comment);
        expect(fixture.commentRows(), [
          for (final value in saved)
            _storedComment(fixture.additionalSession.id.value, value),
        ]);
      }
      expect(saved.map((comment) => comment.id).toSet(), hasLength(4));
      expect(find.text('Current location'), findsNWidgets(4));
      expect(fixture.processes, hasLength(processesBefore));

      await tester.tap(_reviewAction('Edit').first);
      await tester.pump();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        firstText,
      );
      await _saveComment(tester, editedText);
      final edited = (await tester.runAsync(
        () => fixture.draftClient.snapshot(fixture.additionalSession.id.value),
      ))!.comments.first;
      expect(edited.id, saved.first.id);
      expect(edited.sequence, saved.first.sequence);
      expect(edited.version, 2);
      expect(edited.text, editedText);
      expect(_anchorFields(edited.anchor), _anchorFields(saved.first.anchor));
      saved[0] = edited;
      expect(fixture.commentRows(), [
        for (final comment in saved)
          _storedComment(fixture.additionalSession.id.value, comment),
      ]);

      await tester.runAsync(() => tester.tap(_reviewAction('Delete').at(1)));
      await _visible(tester, 'Pending review comments (3)');
      saved.removeAt(1);
      expect(find.text('Staged comment body'), findsNothing);
      expect(fixture.commentRows(), [
        for (final comment in saved)
          _storedComment(fixture.additionalSession.id.value, comment),
      ]);
      await tester.runAsync(() => tester.tap(_reviewAction('Reload comments')));
      await _visible(tester, editedText);
      await _reviewReady(tester, 'Edit', count: 3);
      expect(fixture.commentRows(), [
        for (final comment in saved)
          _storedComment(fixture.additionalSession.id.value, comment),
      ]);
      expect(fixture.processes, hasLength(processesBefore));
      expect(fixture.indexWrites, isEmpty);
      expect(await tester.runAsync(fixture.snapshotState), before);
      expect(fixture.coreRows(), coreBefore);
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );

      final sibling = fixture.store.session(
        SessionId('additional-peer-session'),
      )!;
      await fixture.navigate(tester, fixture.additionalSession, sibling);
      await showHiddenDiff(tester, fixture.extensions);
      await _visible(tester, '+Working comment target');
      await _visible(tester, 'Pending review comments (0)');
      expect(find.text(editedText), findsNothing);
      await _beginComment(tester, '+Working comment target');
      await _saveComment(tester, 'Other Session comment');
      await _visible(tester, 'Pending review comments (1)');
      final siblingComment = (await tester.runAsync(
        () => fixture.draftClient.snapshot(sibling.id.value),
      ))!.comments.single;
      expect(siblingComment.anchor.environmentId, fixture.additional.id.value);
      expect(siblingComment.id, saved.first.id);

      await fixture.navigate(tester, sibling, fixture.primarySession);
      await showHiddenDiff(tester, fixture.extensions);
      await _visible(tester, '+Primary comment target');
      await _visible(tester, 'Pending review comments (0)');
      expect(find.text('Other Session comment'), findsNothing);
      expect(find.text(editedText), findsNothing);
      await _beginComment(tester, '+Primary comment target');
      await _saveComment(tester, 'Primary Environment comment');
      await _visible(tester, 'Pending review comments (1)');
      final primaryComment = (await tester.runAsync(
        () => fixture.draftClient.snapshot(fixture.primarySession.id.value),
      ))!.comments.single;
      expect(primaryComment.anchor.environmentId, fixture.primary.id.value);

      await fixture.navigate(
        tester,
        fixture.primarySession,
        fixture.additionalSession,
      );
      await _visible(tester, 'Pending review comments (3)');
      await _visible(tester, editedText);
      expect(find.text('Other Session comment'), findsNothing);
      expect(find.text('Primary Environment comment'), findsNothing);
      expect(
        fixture.commentRows(),
        unorderedEquals([
          for (final comment in saved)
            _storedComment(fixture.additionalSession.id.value, comment),
          _storedComment(sibling.id.value, siblingComment),
          _storedComment(fixture.primarySession.id.value, primaryComment),
        ]),
      );
      expect(fixture.coreRows(), coreBefore);
      expect(await tester.runAsync(fixture.snapshotState), before);
      expect(fixture.indexWrites, isEmpty);
      expect(fixture.reads, isEmpty);
      for (final session in [
        fixture.additionalSession,
        sibling,
        fixture.primarySession,
      ]) {
        expect(fixture.store.runsForSession(session.id), isEmpty);
        expect(fixture.lifecycle.runActivitiesForSession(session.id), isEmpty);
      }
      expect(
        fixture.backends.catalog!.installations.map(
          (entry) => entry.metadata.id.value,
        ),
        isNot(contains('dev.adele.plugin.chat-strategy')),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'hiding Diff protects an unsaved comment; showing again reads current changes',
    (tester) async {
      await tester.runAsync(
        () => fixture.write(_reviewPath, _reviewContent(first: true)),
      );
      await mount(tester, catalog: withDraft);
      await _visible(tester, '+Selected first change');
      await _openFromDiff(tester);
      final neighbor = _editor(tester).controller;
      final session = fixture.additionalSession;
      final core = fixture.coreRows();
      final before = await tester.runAsync(fixture.reviewState);
      final toggle = stockDiffToggle(fixture.extensions);
      bool? stored() => fixture.lifecycle.presentationPreferences.readBool(
        session,
        PresentationPreferenceKey('$_diffPlugin.main-content', 'visible'),
      );
      expect(stored(), isTrue);
      await _beginComment(tester, '+Selected first change');
      const text = 'Not saved yet';
      await tester.enterText(_commentEditor(), text);
      await expectLater(toggle.invoke(), throwsStateError);
      await tester.pump();
      expect(
        find.text(
          'Save or cancel the comment before hiding Diff or leaving this Session.',
        ),
        findsOneWidget,
      );
      expect(find.text('Diff'), findsOneWidget);
      expect(tester.widget<TextField>(_commentEditor()).controller!.text, text);
      expect(stored(), isTrue);

      await tester.tap(_reviewAction('Cancel editing'));
      await tester.pump();
      await toggle.invoke();
      await tester.pump();
      expect(stored(), isFalse);
      expect(find.text('Diff'), findsNothing);
      expect(_editor(tester).controller, same(neighbor));
      expect(fixture.currentSession, same(session));
      expect(fixture.coreRows(), core);
      expect(await tester.runAsync(fixture.reviewState), before);
      await tester.runAsync(
        () => fixture.write(_reviewPath, 'Changed while hidden\n'),
      );
      await showHiddenDiff(tester, fixture.extensions);
      await _visible(tester, '+Changed while hidden');
      expect(find.textContaining('+Selected first change'), findsNothing);
      expect(_editor(tester).controller, same(neighbor));
      expect(fixture.indexWrites, isEmpty);
      expect(fixture.coreRows(), core);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'G7a2 approval refresh preserves original pending anchor through remount and durable compiled UI reopen',
    (tester) async {
      await tester.runAsync(
        () => fixture.write(_reviewPath, _reviewContent(first: true)),
      );
      final before = (await tester.runAsync(fixture.reviewState))!;
      await mount(tester, catalog: withDraft);
      await _reviewReady(tester, 'Approve');
      await _visible(tester, 'Pending review comments (0)');
      await _beginComment(tester, '+Selected first change');
      await _saveComment(tester, 'Keep the original review location');
      await _visible(tester, 'Pending review comments (1)');
      final saved = fixture.commentRows();
      expect(saved.single['relative_path'], _reviewPath);
      expect(saved.single['environment_id'], fixture.additional.id.value);
      expect(saved.single['layer'], ReviewComparisonLayer.unstaged.name);
      expect(saved.single['side'], ReviewComparisonSide.newSide.name);
      expect(saved.single['start_line'], 4);
      expect(saved.single['end_line'], 4);
      expect(saved.single['source_excerpt'], 'Selected first change\n');
      final coreBefore = fixture.coreRows();
      expect(fixture.indexWrites, isEmpty);
      expect(await tester.runAsync(fixture.reviewState), before);

      await tester.runAsync(() => tester.tap(_reviewAction('Approve')));
      await _visible(tester, 'No unstaged changes');
      await _visible(tester, 'Pending review comments (1)');
      await _visible(tester, 'Outdated');
      expect(find.text('Keep the original review location'), findsOneWidget);
      expect(fixture.commentRows(), saved);
      await tester.runAsync(
        () => fixture.expectReviewIndex(before, first: true),
      );
      expect(fixture.indexWrites, hasLength(1));
      await _selectScope(tester, 'Uncommitted changes');
      await _reviewReady(tester, 'Unapprove');
      await _visible(tester, '+Selected first change');
      await _visible(tester, 'Outdated');
      expect(fixture.commentRows(), saved);

      await tester.runAsync(() => tester.tap(_reviewAction('Unapprove')));
      await _reviewReady(tester, 'Approve');
      await _visible(tester, 'No staged changes');
      expect(fixture.commentRows(), saved);
      expect(find.textContaining('Outdated'), findsNothing);
      expect(fixture.indexWrites, hasLength(2));
      expect(await tester.runAsync(fixture.reviewState), before);

      await tester.runAsync(
        () => fixture.frontends.prepareToDeactivate(fixture.additionalSession),
      );
      fixture.frontends.unbind(fixture.additionalSession);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => tester.pumpWidget(fixture.widget(fixture.additionalSession)),
      );
      await _visible(tester, 'Pending review comments (1)');
      await _visible(tester, 'Keep the original review location');
      await _reviewReady(tester, 'Approve');
      expect(fixture.commentRows(), saved);
      expect(fixture.indexWrites, hasLength(2));
      expect(find.textContaining('Outdated'), findsNothing);

      await tester.runAsync(
        () => fixture.write(
          _reviewPath,
          _reviewContent(
            first: true,
          ).replaceFirst('Selected first change', 'Changed after comment'),
        ),
      );
      _refresh(tester);
      await _visible(tester, '+Changed after comment');
      await _visible(tester, 'Outdated');
      expect(fixture.commentRows(), saved);
      final afterChange = (await tester.runAsync(fixture.snapshotState))!;
      await tester.pumpWidget(const SizedBox.shrink());
      final oldSession = fixture.additionalSession;
      fixture = (await tester.runAsync(fixture.reopen))!;
      expect(fixture.additionalSession.id, oldSession.id);
      expect(fixture.additionalSession, isNot(same(oldSession)));
      expect(fixture.coreRows(), coreBefore);
      expect(fixture.commentRows(), saved);
      expect(
        fixture.environmentRuntime.currentMaterialization(
          fixture.additional.id,
        ),
        isNull,
      );
      await mount(tester, catalog: withDraft, rememberedVisible: true);
      await _visible(tester, 'Pending review comments (1)');
      await _visible(tester, 'Keep the original review location');
      await _visible(tester, '+Changed after comment');
      await _visible(tester, 'Outdated');
      expect(fixture.commentRows(), saved);
      expect(fixture.coreRows(), coreBefore);
      expect(await tester.runAsync(fixture.snapshotState), afterChange);
      expect(fixture.indexWrites, isEmpty);
      expect(fixture.reads, isEmpty);
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'G7a2 actual draft version conflict preserves editor text and requires explicit reload and reselection',
    (tester) async {
      await tester.runAsync(
        () => fixture.write('a modified.txt', 'Concurrent comment target\n'),
      );
      final before = (await tester.runAsync(fixture.snapshotState))!;
      await mount(tester, catalog: withDraft);
      await _reviewReady(tester, 'Approve');
      await _visible(tester, 'Pending review comments (0)');
      await _beginComment(tester, '+Concurrent comment target');
      await _saveComment(tester, 'Original comment');
      final session = fixture.additionalSession.id.value;
      final original = (await tester.runAsync(
        () => fixture.draftClient.snapshot(session),
      ))!.comments.single;
      await tester.tap(_reviewAction('Edit'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Retain my local edit');
      final independent = (await tester.runAsync(
        () => fixture.draftClient.updateComment(
          session,
          original.id,
          original.version,
          'Independent confirmed edit',
        ),
      ))!;
      final confirmed = [_storedComment(session, independent)];
      expect(fixture.commentRows(), confirmed);
      expect(find.text('Independent confirmed edit'), findsNothing);
      final processes = fixture.processes.length;

      await tester.runAsync(() => tester.tap(_reviewAction('Save comment')));
      await _visible(
        tester,
        'Comment change not confirmed. Reload comments before trying again.',
      );
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'Retain my local edit',
      );
      expect(_reviewAction('Save comment'), findsNothing);
      expect(fixture.commentRows(), confirmed);
      await tester.runAsync(() => tester.tap(_reviewAction('Reload comments')));
      await _visible(tester, 'Independent confirmed edit');
      await _visible(tester, 'Selection invalidated.');
      expect(_reviewAction('Save comment'), findsNothing);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        'Retain my local edit',
      );
      expect(fixture.commentRows(), confirmed);

      await tester.tap(_reviewAction('Cancel editing'));
      await tester.pump();
      await tester.tap(_reviewAction('Edit'));
      await tester.pump();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        independent.text,
      );
      await _saveComment(tester, 'Explicitly reconciled edit');
      final reconciled = (await tester.runAsync(
        () => fixture.draftClient.snapshot(session),
      ))!.comments.single;
      expect(reconciled.id, original.id);
      expect(reconciled.version, independent.version + 1);
      expect(reconciled.text, 'Explicitly reconciled edit');
      expect(_anchorFields(reconciled.anchor), _anchorFields(original.anchor));
      expect(fixture.commentRows(), [_storedComment(session, reconciled)]);
      expect(fixture.processes, hasLength(processes));
      expect(fixture.indexWrites, isEmpty);
      expect(await tester.runAsync(fixture.snapshotState), before);
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'stock file review changes only the selected nonprimary index and refreshes Uncommitted and Task layers',
    (tester) async {
      final baseline = fixture.baseline(fixture.additional);
      final committed = _fileReviewContent(committed: true);
      final partial = _fileReviewContent(committed: true, staged: true);
      final working = _fileReviewContent(
        committed: true,
        staged: true,
        changed: true,
      );
      await tester.runAsync(() async {
        await fixture.write(_fileReviewPath, committed);
        await _git(fixture.additionalRoot, ['add', '--', _fileReviewPath]);
        await _git(fixture.additionalRoot, [
          'commit',
          '-m',
          'File review HEAD',
        ]);
        await fixture.write(_fileReviewPath, partial);
        await fixture.write('d staged.txt', 'Unrelated staged file\n');
        await File(
          '${fixture.additionalWorktree.path}/outside.txt',
        ).writeAsString('Outside staged entry\n');
        await _git(fixture.additionalWorktree, [
          'add',
          '--',
          'nested source/$_fileReviewPath',
          'nested source/d staged.txt',
          'outside.txt',
        ]);
        await fixture.write(_fileReviewPath, working);
        await fixture.write('a modified.txt', 'Other working file\n');
        final primary = File('${fixture.primaryRoot.path}/$_fileReviewPath');
        await primary.writeAsString('Primary staged file must remain\n');
        await _git(fixture.primaryRoot, ['add', '--', _fileReviewPath]);
        await primary.writeAsString('Primary working file must remain\n');
      });
      final before = (await tester.runAsync(fixture.reviewState))!;
      expect(
        before[fixture.additional.id.value]!['head'],
        isNot('$baseline\n'),
      );
      expect(baseline, isNot(fixture.baseline(fixture.primary)));
      await mount(tester);
      // Keep every lazy row in these layered snapshots mounted.
      tester.view.physicalSize = const Size(1600, 5000);
      await tester.pump();
      await _selectScope(tester, 'Uncommitted changes');
      await _reviewReady(tester, 'Approve File', count: 2);
      await _reviewReady(tester, 'Unapprove File', count: 2);
      expect(find.text('$_fileReviewPath  [modified]'), findsNWidgets(2));
      expect(find.textContaining('@@ -'), findsNWidgets(6));
      for (final line in [
        '+Previously staged file change',
        '+Inserted first file line',
        '+Inserted second file line',
        '-File line 54',
        '-File line 55',
        '+Final file replacement',
      ]) {
        expect(find.textContaining(line), findsOneWidget);
      }
      for (final absent in [
        'Primary staged',
        'Primary working',
        'outside.txt',
      ]) {
        expect(find.textContaining(absent), findsNothing);
      }
      // The first unstaged header is the unrelated file, not the selected target.
      final approve = _reviewAction('Approve File').last;
      final staleApprove = tester.widget<TextButton>(approve).onPressed!;
      await tester.runAsync(() => tester.tap(approve));
      await _reviewReady(tester, 'Approve File');
      await _reviewReady(tester, 'Unapprove', count: 5);
      expect(find.text('$_fileReviewPath  [modified]'), findsOneWidget);
      final unstagedY = tester
          .getTopLeft(find.text('Unstaged changes').last)
          .dy;
      expect(
        tester.getTopLeft(find.text('$_fileReviewPath  [modified]')).dy,
        lessThan(unstagedY),
      );
      expect(find.textContaining('+Other working file'), findsOneWidget);
      expect(find.textContaining('+Unrelated staged file'), findsOneWidget);
      expect(find.textContaining('Committed changes'), findsNothing);
      await tester.runAsync(
        () => fixture.expectReviewIndex(
          before,
          path: _fileReviewPath,
          originalContent: partial,
          expectedContent: working,
        ),
      );
      expect(fixture.indexWrites, hasLength(1));
      final approved = (await tester.runAsync(fixture.reviewState))!;
      staleApprove();
      await tester.pump();
      expect(fixture.indexWrites, hasLength(1));
      expect(await tester.runAsync(fixture.reviewState), approved);

      await _selectScope(tester, 'Task / Branch');
      await _visible(tester, '+Committed file change');
      await _reviewReady(tester, 'Unapprove File', count: 2);
      expect(find.text('$_fileReviewPath  [modified]'), findsNWidgets(2));
      expect(find.textContaining('-File line 3'), findsOneWidget);
      // Committed rows have no file action; reverse only the staged file.
      await tester.runAsync(
        () => tester.tap(_reviewAction('Unapprove File').first),
      );
      await _reviewReady(tester, 'Unapprove File');
      await _reviewReady(tester, 'Approve File', count: 2);
      await _reviewReady(tester, 'Approve', count: 5);
      expect(find.text('Committed changes'), findsOneWidget);
      expect(find.textContaining('+Committed file change'), findsOneWidget);
      expect(find.textContaining('-File line 3'), findsOneWidget);
      expect(find.text('$_fileReviewPath  [modified]'), findsNWidgets(2));
      final stagedY = tester.getTopLeft(find.text('Staged changes')).dy;
      final refreshedUnstagedY = tester
          .getTopLeft(find.text('Unstaged changes').last)
          .dy;
      final headers = find.text('$_fileReviewPath  [modified]');
      expect(tester.getTopLeft(headers.first).dy, lessThan(stagedY));
      expect(
        tester.getTopLeft(headers.last).dy,
        greaterThan(refreshedUnstagedY),
      );
      expect(
        tester
            .getTopLeft(find.textContaining('+Previously staged file change'))
            .dy,
        greaterThan(refreshedUnstagedY),
      );
      expect(find.textContaining('+Unrelated staged file'), findsOneWidget);
      await tester.runAsync(
        () => fixture.expectReviewIndex(
          before,
          path: _fileReviewPath,
          originalContent: partial,
          expectedContent: committed,
        ),
      );
      expect(fixture.indexWrites, hasLength(2));
      final applies = fixture.processes.where(
        (process) => ((process['request']! as Map)['arguments']! as List)
            .contains('apply'),
      );
      expect(
        applies.map(
          (process) => ((process['request']! as Map)['arguments']! as List)
              .contains('--check'),
        ),
        [true, false, true, false],
      );
      for (var i = 0; i < fixture.indexWrites.length; i++) {
        final write = fixture.indexWrites[i];
        expect(write['environmentId'], fixture.additional.id.value);
        final request = write['request']! as Map;
        final patch = utf8.decode(
          base64Decode(request['stdinBase64'] as String),
        );
        expect(
          RegExp(r'^@@ ', multiLine: true).allMatches(patch),
          hasLength(i == 0 ? 3 : 4),
        );
        expect(
          patch,
          contains(
            'index ${_blobOid(i == 0 ? partial : committed)}..${_blobOid(working)} 100644',
          ),
        );
        expect(
          request['arguments'] as List,
          i == 0 ? isNot(contains('--reverse')) : contains('--reverse'),
        );
      }
      expect(fixture.baseline(fixture.additional), baseline);
      debugPrint(
        'Stock file review verified index ${_blobOid(partial)} -> '
        '${_blobOid(working)} -> ${_blobOid(committed)}; '
        'unchanged HEAD=${(before[fixture.additional.id.value]!['head']! as String).trim()} '
        'ref=${(before[fixture.additional.id.value]!['branch']! as String).trim()} '
        'baseline=$baseline; unchanged working bytes, primary and unrelated index entries.',
      );
      expect(fixture.reads, isEmpty);
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'G6c3b stock bulk review applies one mixed nonprimary patch per direction and preserves Source and scoped Git state',
    (tester) async {
      const added = 'New bulk text\nFinal line without newline';
      const deleted = 'Deleted baseline\n';
      final partial = _reviewContent(first: true);
      final working = _reviewContent(first: true, second: true);
      final baseline = fixture.baseline(fixture.additional);
      await tester.runAsync(() async {
        await fixture.write('g baseline.txt', 'Committed bulk sentinel\n');
        await _git(fixture.additionalRoot, ['add', '--', 'g baseline.txt']);
        await _git(fixture.additionalRoot, [
          'commit',
          '-m',
          'Bulk review HEAD',
        ]);
        await fixture.write(_reviewPath, partial);
        await fixture.write(
          'c deleted.txt',
          'Previously staged deletion bytes\n',
        );
        await fixture.write(
          'd staged.txt',
          'Previously staged bulk sentinel\n',
        );
        final outside = File('${fixture.additionalWorktree.path}/outside.txt');
        await outside.writeAsString('Outside staged bulk sentinel\n');
        await _git(fixture.additionalWorktree, [
          'add',
          '--',
          'nested source/$_reviewPath',
          'nested source/c deleted.txt',
          'nested source/d staged.txt',
          'outside.txt',
        ]);
        await outside.writeAsString('Outside working bulk sentinel\n');
        await fixture.write(_reviewPath, working);
        await fixture.write(_newFileReviewPath, added);
        await fixture.file('c deleted.txt').delete();
        final primary = File('${fixture.primaryRoot.path}/$_reviewPath');
        await primary.writeAsString('Primary staged bulk sentinel\n');
        await _git(fixture.primaryRoot, ['add', '--', _reviewPath]);
        await primary.writeAsString('Primary working bulk sentinel\n');
      });
      final before = (await tester.runAsync(fixture.reviewState))!;
      final outsideIndex = await tester.runAsync(
        () => _git(fixture.additionalWorktree, [
          'ls-files',
          '--stage',
          '--debug',
          '-z',
          '--',
          'outside.txt',
        ]),
      );
      expect(
        before[fixture.additional.id.value]!['head'],
        isNot('$baseline\n'),
      );
      expect(baseline, isNot(fixture.baseline(fixture.primary)));
      await mount(tester);
      tester.view.physicalSize = const Size(1600, 5000);
      await tester.pump();
      await _reviewReady(tester, 'Approve All Unstaged');
      await _reviewReady(tester, 'Approve File', count: 3);
      await _reviewReady(tester, 'Approve');
      expect(_reviewAction('Unapprove All Staged'), findsNothing);
      expect(find.text('$_newFileReviewPath  [added]'), findsOneWidget);
      expect(find.text('c deleted.txt  [deleted]'), findsOneWidget);
      expect(find.text('$_reviewPath  [modified]'), findsOneWidget);
      for (final absent in ['outside.txt', 'Primary', 'nested source/']) {
        expect(find.textContaining(absent), findsNothing);
      }

      // The new file sorts before the tracked modification. Keep its real Source
      // buffer dirty across both index-only operations, without saving it.
      await tester.runAsync(() => tester.tap(_sourceAction().first));
      await _waitFor(
        tester,
        () => find.byType(CodeForge).evaluate().length == 1,
      );
      final native = _editor(tester);
      final element = tester.element(find.byType(CodeForge));
      expect(native.controller!.text, added);
      native.focusNode!.requestFocus();
      await tester.pump();
      await _key(tester, LogicalKeyboardKey.home, control: true);
      await _key(tester, LogicalKeyboardKey.delete);
      expect(native.controller!.text, added.substring(1));
      await _visible(tester, 'Possibly modified');

      final staleApprove = tester
          .widget<TextButton>(_reviewAction('Approve All Unstaged'))
          .onPressed!;
      await tester.runAsync(
        () => tester.tap(_reviewAction('Approve All Unstaged')),
      );
      await _visible(tester, 'No unstaged changes');
      expect(_reviewAction('Approve All Unstaged'), findsNothing);
      expect(_reviewAction('Approve File'), findsNothing);
      expect(_reviewAction('Approve'), findsNothing);
      await tester.runAsync(
        () => fixture.expectLayerReviewIndex(before, {
          _reviewPath: working,
          _newFileReviewPath: added,
          'c deleted.txt': null,
        }),
      );
      final approved = (await tester.runAsync(fixture.reviewState))!;
      staleApprove();
      await tester.pump();
      expect(fixture.indexWrites, hasLength(1));
      expect(await tester.runAsync(fixture.reviewState), approved);
      expect(
        await tester.runAsync(
          () => _git(fixture.additionalWorktree, [
            'ls-files',
            '--stage',
            '--debug',
            '-z',
            '--',
            'outside.txt',
          ]),
        ),
        outsideIndex,
      );

      await _selectScope(tester, 'Uncommitted changes');
      await _reviewReady(tester, 'Unapprove All Staged');
      await _reviewReady(tester, 'Unapprove File', count: 4);
      await _reviewReady(tester, 'Unapprove', count: 3);
      expect(_reviewAction('Approve All Unstaged'), findsNothing);
      expect(find.textContaining('Committed bulk sentinel'), findsNothing);
      await _visible(tester, 'No unstaged changes');
      await _selectScope(tester, 'Task / Branch');
      await _visible(tester, '+Committed bulk sentinel');
      await _reviewReady(tester, 'Unapprove All Staged');
      await _reviewReady(tester, 'Unapprove File', count: 4);
      final stagedY = tester.getTopLeft(find.text('Staged changes')).dy;
      final unstagedY = tester
          .getTopLeft(find.text('Unstaged changes').last)
          .dy;
      for (final header in [
        '$_reviewPath  [modified]',
        '$_newFileReviewPath  [added]',
        'c deleted.txt  [deleted]',
        'd staged.txt  [modified]',
      ]) {
        expect(find.text(header), findsOneWidget);
        expect(tester.getTopLeft(find.text(header)).dy, greaterThan(stagedY));
        expect(tester.getTopLeft(find.text(header)).dy, lessThan(unstagedY));
      }
      final staleUnapprove = tester
          .widget<TextButton>(_reviewAction('Unapprove All Staged'))
          .onPressed!;
      await tester.runAsync(
        () => tester.tap(_reviewAction('Unapprove All Staged')),
      );
      await _visible(tester, 'No staged changes');
      await _reviewReady(tester, 'Approve All Unstaged');
      await _reviewReady(tester, 'Approve File', count: 4);
      await _reviewReady(tester, 'Approve', count: 3);
      expect(_reviewAction('Unapprove All Staged'), findsNothing);
      expect(_reviewAction('Unapprove File'), findsNothing);
      expect(_reviewAction('Unapprove'), findsNothing);
      expect(find.textContaining('+Committed bulk sentinel'), findsOneWidget);
      final refreshedY = tester
          .getTopLeft(find.text('Unstaged changes').last)
          .dy;
      for (final header in [
        '$_reviewPath  [modified]',
        '$_newFileReviewPath  [added]',
        'c deleted.txt  [deleted]',
        'd staged.txt  [modified]',
      ]) {
        expect(find.text(header), findsOneWidget);
        expect(
          tester.getTopLeft(find.text(header)).dy,
          greaterThan(refreshedY),
        );
      }
      await tester.runAsync(
        () => fixture.expectLayerReviewIndex(before, {
          _reviewPath: _reviewContent(),
          _newFileReviewPath: null,
          'c deleted.txt': deleted,
          'd staged.txt': 'Staged baseline\n',
        }),
      );
      final unapproved = (await tester.runAsync(fixture.reviewState))!;
      staleApprove();
      staleUnapprove();
      await tester.pump();
      expect(fixture.indexWrites, hasLength(2));
      expect(await tester.runAsync(fixture.reviewState), unapproved);
      final applies = fixture.processes
          .where(
            (process) => ((process['request']! as Map)['arguments']! as List)
                .contains('apply'),
          )
          .toList();
      expect(
        applies.map(
          (process) => ((process['request']! as Map)['arguments']! as List)
              .contains('--check'),
        ),
        [true, false, true, false],
      );
      for (var i = 0; i < fixture.indexWrites.length; i++) {
        final write = fixture.indexWrites[i];
        expect(write['environmentId'], fixture.additional.id.value);
        final request = write['request']! as Map;
        expect(
          request['stdinBase64'],
          (applies[i * 2]['request']! as Map)['stdinBase64'],
        );
        expect(
          request['arguments'] as List,
          i == 0 ? isNot(contains('--reverse')) : contains('--reverse'),
        );
        final patch = utf8.decode(
          base64Decode(request['stdinBase64'] as String),
        );
        expect(
          RegExp(r'^diff --git ', multiLine: true).allMatches(patch),
          hasLength(i == 0 ? 3 : 4),
        );
        for (final path in [_reviewPath, _newFileReviewPath, 'c deleted.txt']) {
          expect(patch, contains('nested source/$path'));
        }
        expect(
          patch,
          i == 0 ? isNot(contains('d staged.txt')) : contains('d staged.txt'),
        );
        expect(patch, isNot(contains('outside.txt')));
      }
      expect(
        await tester.runAsync(
          () => _git(fixture.additionalWorktree, [
            'ls-files',
            '--stage',
            '--debug',
            '-z',
            '--',
            'outside.txt',
          ]),
        ),
        outsideIndex,
      );
      expect(
        await tester.runAsync(() => fixture.file('c deleted.txt').exists()),
        isFalse,
      );
      expect(tester.element(find.byType(CodeForge)), same(element));
      expect(_editor(tester).controller, same(native.controller));
      expect(_editor(tester).undoController, same(native.undoController));
      expect(native.controller!.text, added.substring(1));
      native.focusNode!.requestFocus();
      await tester.pump();
      await _key(tester, LogicalKeyboardKey.keyZ, control: true);
      expect(native.controller!.text, added);
      expect(fixture.reads, [
        (fixture.additional.id.value, _newFileReviewPath),
      ]);
      expect(fixture.baseline(fixture.additional), baseline);
      expect(fixture.additional.role, EnvironmentRole.additional);
      expect(
        fixture.additional.providerState!['sourceRelativePath'],
        'nested source',
      );
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  for (final empty in [false, true]) {
    testWithFixture(
      'G6c2a stock ${empty ? 'empty file' : 'new text file'} approval roundtrip preserves nonprimary Source and unrelated Git state',
      (tester) async {
        const path = _newFileReviewPath;
        final content = empty
            ? ''
            : 'New nonprimary text\nFinal line without newline';
        final baseline = fixture.baseline(fixture.additional);
        await tester.runAsync(() async {
          await fixture.write('g baseline.txt', 'Committed Task sentinel\n');
          await _git(fixture.additionalRoot, ['add', '--', 'g baseline.txt']);
          await _git(fixture.additionalRoot, ['commit', '-m', 'New file HEAD']);
          await fixture.write('d staged.txt', 'Unrelated staged sentinel\n');
          await File(
            '${fixture.additionalWorktree.path}/outside.txt',
          ).writeAsString('Outside staged sentinel\n');
          await _git(fixture.additionalWorktree, [
            'add',
            '--',
            'nested source/d staged.txt',
            'outside.txt',
          ]);
          await fixture.write(path, content);
          final primary = File('${fixture.primaryRoot.path}/$path');
          await primary.writeAsString('Primary staged new file\n');
          await _git(fixture.primaryRoot, ['add', '--', path]);
          await primary.writeAsString('Primary working new file\n');
        });
        final before = (await tester.runAsync(fixture.reviewState))!;
        expect(
          before[fixture.additional.id.value]!['head'],
          isNot('$baseline\n'),
        );
        await tester.runAsync(
          () => fixture.expectNewFileIndex(
            before,
            path,
            content,
            approved: false,
          ),
        );
        await mount(tester);
        await _reviewReady(tester, 'Approve File');
        expect(find.text('$path  [added]'), findsOneWidget);
        expect(_reviewAction('Approve'), findsNothing);
        expect(_reviewAction('Unapprove'), findsNothing);
        expect(
          find.textContaining('@@ -'),
          empty ? findsNothing : findsOneWidget,
        );
        if (!empty) {
          expect(find.textContaining('+New nonprimary text'), findsOneWidget);
          expect(
            find.textContaining('+Final line without newline'),
            findsOneWidget,
          );
        }
        expect(fixture.reads, isEmpty);
        tester.view.physicalSize = const Size(720, 1200);
        await tester.pump();
        await _openFromDiff(tester);
        final native = _editor(tester);
        final element = tester.element(find.byType(CodeForge));
        expect(native.controller!.text, content);
        expect(fixture.reads, [(fixture.additional.id.value, path)]);

        tester.view.physicalSize = const Size(1600, 5000);
        await tester.pump();
        final staleApprove = tester
            .widget<TextButton>(_reviewAction('Approve File'))
            .onPressed!;
        await tester.runAsync(() => tester.tap(_reviewAction('Approve File')));
        await _visible(tester, 'No unstaged changes');
        expect(_reviewAction('Approve File'), findsNothing);
        await tester.runAsync(
          () =>
              fixture.expectNewFileIndex(before, path, content, approved: true),
        );
        expect(fixture.indexWrites, hasLength(1));
        final approved = (await tester.runAsync(fixture.reviewState))!;
        staleApprove();
        await tester.pump();
        expect(fixture.indexWrites, hasLength(1));
        expect(await tester.runAsync(fixture.reviewState), approved);
        expect(_editor(tester).controller, same(native.controller));
        expect(native.controller!.text, content);

        await _selectScope(tester, 'Task / Branch');
        await _reviewReady(tester, 'Unapprove File', count: 2);
        await _visible(tester, '+Committed Task sentinel');
        expect(find.text('$path  [added]'), findsOneWidget);
        expect(_sourceAction(), findsNothing);
        // Only the unrelated tracked sentinel has a hunk-level action.
        expect(_reviewAction('Unapprove'), findsOneWidget);
        final stagedY = tester.getTopLeft(find.text('Staged changes')).dy;
        final unstagedY = tester
            .getTopLeft(find.text('Unstaged changes').last)
            .dy;
        expect(
          tester.getTopLeft(find.text('$path  [added]')).dy,
          greaterThan(stagedY),
        );
        expect(
          tester.getTopLeft(find.text('$path  [added]')).dy,
          lessThan(unstagedY),
        );
        final unapprove = _reviewAction('Unapprove File').first;
        final staleUnapprove = tester.widget<TextButton>(unapprove).onPressed!;
        await tester.runAsync(() => tester.tap(unapprove));
        await _reviewReady(tester, 'Approve File');
        await _reviewReady(tester, 'Unapprove File');
        expect(find.text('$path  [added]'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('$path  [added]')).dy,
          greaterThan(tester.getTopLeft(find.text('Unstaged changes').last).dy),
        );
        expect(find.textContaining('+Committed Task sentinel'), findsOneWidget);
        expect(
          find.textContaining('+Unrelated staged sentinel'),
          findsOneWidget,
        );
        expect(_reviewAction('Approve'), findsNothing);
        await tester.runAsync(
          () => fixture.expectNewFileIndex(
            before,
            path,
            content,
            approved: false,
          ),
        );
        staleUnapprove();
        await tester.pump();
        expect(fixture.indexWrites, hasLength(2));
        expect(await tester.runAsync(fixture.reviewState), before);
        for (final write in fixture.indexWrites) {
          expect(write['environmentId'], fixture.additional.id.value);
        }
        expect(
          (fixture.indexWrites.first['request'] as Map)['arguments'] as List,
          isNot(contains('--reverse')),
        );
        expect(
          (fixture.indexWrites.last['request'] as Map)['arguments'] as List,
          contains('--reverse'),
        );
        expect(fixture.baseline(fixture.additional), baseline);
        final staleTaskApprove = tester
            .widget<TextButton>(_reviewAction('Approve File'))
            .onPressed!;
        await _selectScope(tester, 'Unstaged changes');
        await _reviewReady(tester, 'Approve File');
        staleTaskApprove();
        await tester.pump();
        expect(fixture.indexWrites, hasLength(2));
        expect(await tester.runAsync(fixture.reviewState), before);
        tester.view.physicalSize = const Size(720, 1200);
        await tester.pump();
        await _openFromDiff(tester);
        expect(tester.element(find.byType(CodeForge)), same(element));
        expect(_editor(tester).controller, same(native.controller));
        expect(_editor(tester).undoController, same(native.undoController));
        expect(native.controller!.text, content);
        expect(fixture.reads, [(fixture.additional.id.value, path)]);
        expect(
          fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
          isNull,
        );
        expect(
          fixture.store.runsForSession(fixture.additionalSession.id),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  for (final empty in [false, true]) {
    testWithFixture(
      'G6c2b stock ${empty ? 'empty tracked file' : 'executable text file'} deletion approval roundtrip preserves nonprimary Source and unrelated Git state',
      (tester) async {
        const path = 'c deleted.txt';
        final content = empty
            ? ''
            : 'Selected deletion HEAD\nFinal line without newline';
        final mode = empty ? '100644' : '100755';
        final baseline = fixture.baseline(fixture.additional);
        expect(baseline, isNot(fixture.baseline(fixture.primary)));
        await tester.runAsync(() async {
          await fixture.write(path, content);
          if (!empty) {
            final chmod = await Process.run('/bin/chmod', [
              '755',
              fixture.file(path).path,
            ]);
            expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
          }
          await fixture.write(
            'g baseline.txt',
            'Committed deletion sentinel\n',
          );
          await _git(fixture.additionalRoot, [
            'add',
            '--',
            path,
            'g baseline.txt',
          ]);
          await _git(fixture.additionalRoot, ['commit', '-m', 'Deletion HEAD']);
          await fixture.write(
            'd staged.txt',
            'Unrelated staged deletion sentinel\n',
          );
          final outside = File(
            '${fixture.additionalWorktree.path}/outside.txt',
          );
          await outside.writeAsString('Outside staged deletion sentinel\n');
          await _git(fixture.additionalWorktree, [
            'add',
            '--',
            'nested source/d staged.txt',
            'outside.txt',
          ]);
          await outside.writeAsString('Outside working deletion sentinel\n');
          final primary = File('${fixture.primaryRoot.path}/$path');
          await primary.writeAsString('Primary staged deletion sentinel\n');
          await _git(fixture.primaryRoot, ['add', '--', path]);
          await primary.writeAsString('Primary working deletion sentinel\n');
        });
        await mount(tester);
        await _visible(tester, 'No unstaged changes');
        expect(fixture.reads, isEmpty);

        // Retain a real Source document before its working file disappears.
        await tester.runAsync(
          () => tester.tap(find.widgetWithText(TextButton, 'Open Source...')),
        );
        await _visible(tester, 'Open Source File');
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), path);
        await tester.pump();
        await tester.tap(find.widgetWithText(TextButton, 'Open'));
        await _visible(tester, 'Source Document opened.');
        await tester.tap(find.byTooltip('Close input'));
        await _waitFor(tester, () => find.byType(Dialog).evaluate().isEmpty);
        final native = _editor(tester);
        final element = tester.element(find.byType(CodeForge));
        expect(native.controller!.text, content);
        if (!empty) {
          native.focusNode!.requestFocus();
          await tester.pump();
          await _key(tester, LogicalKeyboardKey.home, control: true);
          await _key(tester, LogicalKeyboardKey.delete);
          expect(native.controller!.text, content.substring(1));
          await _visible(tester, 'Possibly modified');
        }
        await tester.runAsync(() => fixture.file(path).delete());
        final before = (await tester.runAsync(fixture.reviewState))!;
        expect(
          before[fixture.additional.id.value]!['head'],
          isNot('$baseline\n'),
        );
        await tester.runAsync(
          () => fixture.expectDeletedFileIndex(
            before,
            path,
            content,
            mode,
            approved: false,
          ),
        );
        _refresh(tester);
        await _reviewReady(tester, 'Approve File');
        expect(find.text('$path  [deleted]'), findsOneWidget);
        expect(_reviewAction('Approve'), findsNothing);
        expect(_reviewAction('Unapprove'), findsNothing);
        expect(_sourceAction(), findsNothing);
        expect(
          find.textContaining('@@ -'),
          empty ? findsNothing : findsOneWidget,
        );
        if (!empty) {
          expect(
            find.textContaining('-Selected deletion HEAD'),
            findsOneWidget,
          );
          expect(
            find.textContaining('-Final line without newline'),
            findsOneWidget,
          );
        }
        tester.view.physicalSize = const Size(1600, 5000);
        await tester.pump();
        final staleApprove = tester
            .widget<TextButton>(_reviewAction('Approve File'))
            .onPressed!;
        await tester.runAsync(() => tester.tap(_reviewAction('Approve File')));
        await _visible(tester, 'No unstaged changes');
        expect(_reviewAction('Approve File'), findsNothing);
        await tester.runAsync(
          () => fixture.expectDeletedFileIndex(
            before,
            path,
            content,
            mode,
            approved: true,
          ),
        );
        final approved = (await tester.runAsync(fixture.reviewState))!;
        staleApprove();
        await tester.pump();
        expect(fixture.indexWrites, hasLength(1));
        expect(await tester.runAsync(fixture.reviewState), approved);

        await _selectScope(tester, 'Uncommitted changes');
        await _reviewReady(tester, 'Unapprove File', count: 2);
        expect(find.text('$path  [deleted]'), findsOneWidget);
        expect(_reviewAction('Unapprove'), findsOneWidget);
        expect(_sourceAction(), findsNothing);
        expect(
          tester.getTopLeft(find.text('$path  [deleted]')).dy,
          greaterThan(tester.getTopLeft(find.text('Staged changes')).dy),
        );
        expect(
          tester.getTopLeft(find.text('$path  [deleted]')).dy,
          lessThan(tester.getTopLeft(find.text('Unstaged changes').last).dy),
        );

        await _selectScope(tester, 'Task / Branch');
        await _reviewReady(tester, 'Unapprove File', count: 2);
        await _visible(tester, '+Committed deletion sentinel');
        expect(
          find.textContaining('-Additional establishment baseline'),
          findsOneWidget,
        );
        expect(find.text('$path  [deleted]'), findsOneWidget);
        // The other file/hunk action belongs to the unrelated staged sentinel.
        expect(_reviewAction('Unapprove'), findsOneWidget);
        expect(_sourceAction(), findsNothing);
        for (final absent in [
          'Primary',
          'outside.txt',
          'Outside',
          'nested source/',
        ]) {
          expect(find.textContaining(absent), findsNothing);
        }
        final unapprove = _reviewAction('Unapprove File').first;
        final staleUnapprove = tester.widget<TextButton>(unapprove).onPressed!;
        await tester.runAsync(() => tester.tap(unapprove));
        await _reviewReady(tester, 'Approve File');
        await _reviewReady(tester, 'Unapprove File');
        expect(find.text('$path  [deleted]'), findsOneWidget);
        expect(
          tester.getTopLeft(find.text('$path  [deleted]')).dy,
          greaterThan(tester.getTopLeft(find.text('Unstaged changes').last).dy),
        );
        expect(
          find.textContaining('+Committed deletion sentinel'),
          findsOneWidget,
        );
        expect(
          find.textContaining('+Unrelated staged deletion sentinel'),
          findsOneWidget,
        );
        expect(_reviewAction('Approve'), findsNothing);
        expect(_sourceAction(), findsNothing);
        await tester.runAsync(
          () => fixture.expectDeletedFileIndex(
            before,
            path,
            content,
            mode,
            approved: false,
          ),
        );
        staleUnapprove();
        await tester.pump();
        expect(fixture.indexWrites, hasLength(2));
        expect(await tester.runAsync(fixture.reviewState), before);
        final staleTaskApprove = tester
            .widget<TextButton>(_reviewAction('Approve File'))
            .onPressed!;
        await _selectScope(tester, 'Unstaged changes');
        await _reviewReady(tester, 'Approve File');
        staleTaskApprove();
        await tester.pump();
        expect(fixture.indexWrites, hasLength(2));
        expect(await tester.runAsync(fixture.reviewState), before);
        expect(_sourceAction(), findsNothing);
        expect(tester.element(find.byType(CodeForge)), same(element));
        expect(_editor(tester).controller, same(native.controller));
        expect(_editor(tester).undoController, same(native.undoController));
        expect(native.controller!.text, empty ? content : content.substring(1));
        if (!empty) {
          native.focusNode!.requestFocus();
          await tester.pump();
          await _key(tester, LogicalKeyboardKey.keyZ, control: true);
          expect(native.controller!.text, content);
        }
        expect(fixture.reads, [(fixture.additional.id.value, path)]);
        for (final write in fixture.indexWrites) {
          expect(write['environmentId'], fixture.additional.id.value);
        }
        expect(
          (fixture.indexWrites.first['request'] as Map)['arguments'] as List,
          isNot(contains('--reverse')),
        );
        expect(
          (fixture.indexWrites.last['request'] as Map)['arguments'] as List,
          contains('--reverse'),
        );
        expect(fixture.baseline(fixture.additional), baseline);
        expect(
          fixture.store
              .requireSessionAuthority(fixture.additionalSession.id)
              .environmentId,
          fixture.additional.id,
        );
        expect(fixture.additional.role, EnvironmentRole.additional);
        expect(
          fixture.additional.providerState!['sourceRelativePath'],
          'nested source',
        );
        expect(
          fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
          isNull,
        );
        expect(
          fixture.store.runsForSession(fixture.additionalSession.id),
          isEmpty,
        );
        await tester.runAsync(
          () => fixture.expectDeletedFileIndex(
            before,
            path,
            content,
            mode,
            approved: false,
          ),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'stock Uncommitted scope shows staged-only nonprimary changes and confines HEAD inventory',
    (tester) async {
      await tester.runAsync(() async {
        await fixture.write('d staged.txt', 'Staged-only additional content\n');
        await _git(fixture.additionalRoot, ['add', 'd staged.txt']);
        await File(
          '${fixture.additionalWorktree.path}/outside.txt',
        ).writeAsString('Staged outside source scope\n');
        await _git(fixture.additionalWorktree, ['add', 'outside.txt']);
        await File(
          '${fixture.primaryRoot.path}/d staged.txt',
        ).writeAsString('Staged in primary Environment\n');
        await _git(fixture.primaryRoot, ['add', 'd staged.txt']);
      });
      await mount(tester);
      await _visible(tester, 'No unstaged changes');
      expect(find.textContaining('d staged.txt'), findsNothing);

      await _selectScope(tester, 'Uncommitted changes');
      await _visible(tester, 'Staged-only additional content');
      expect(find.text('Staged changes'), findsOneWidget);
      expect(find.text('d staged.txt  [modified]'), findsOneWidget);
      expect(find.textContaining('-Staged baseline'), findsOneWidget);
      expect(
        find.textContaining('+Staged-only additional content'),
        findsOneWidget,
      );
      expect(find.textContaining('@@ -1,1 +1,1 @@'), findsOneWidget);
      expect(find.textContaining('outside.txt'), findsNothing);
      expect(find.textContaining('Staged in primary'), findsNothing);
      expect(_sourceAction(), findsNothing);
      expect(
        fixture.store
            .requireSessionAuthority(fixture.additionalSession.id)
            .environmentId,
        fixture.additional.id,
      );
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );

      await _selectScope(tester, 'Unstaged changes');
      await _visible(tester, 'No unstaged changes');
      expect(find.textContaining('d staged.txt'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'stock Uncommitted scope omits an unchanged 1054288-byte binary image beside a staged text hunk',
    (tester) async {
      const imagePath = 'unchanged.bmp';
      const imageLength = 1054288;
      const pixelOffset = 592;
      // A 24-bit 1024 x 343 BMP, padded before its deterministic pixel data.
      final image = ByteData(imageLength)
        ..setUint16(0, 0x4d42, Endian.little)
        ..setUint32(2, imageLength, Endian.little)
        ..setUint32(10, pixelOffset, Endian.little)
        ..setUint32(14, 40, Endian.little)
        ..setInt32(18, 1024, Endian.little)
        ..setInt32(22, 343, Endian.little)
        ..setUint16(26, 1, Endian.little)
        ..setUint16(28, 24, Endian.little)
        ..setUint32(34, imageLength - pixelOffset, Endian.little);
      final bytes = image.buffer.asUint8List();
      for (var i = pixelOffset; i < bytes.length; i++) {
        bytes[i] = (i * 31 + i ~/ 256) & 255;
      }
      final stagedBefore = await tester.runAsync(() async {
        await fixture.file(imagePath).writeAsBytes(bytes);
        expect(await fixture.file(imagePath).length(), imageLength);
        await _git(fixture.additionalRoot, ['add', imagePath]);
        await _git(fixture.additionalRoot, [
          'commit',
          '-m',
          'Track unchanged large image',
        ]);
        await fixture.write(
          'd staged.txt',
          'Staged text beside unchanged image\n',
        );
        await _git(fixture.additionalRoot, ['add', 'd staged.txt']);
        expect(
          await _git(fixture.additionalRoot, [
            'diff',
            'HEAD',
            '--name-only',
            '--',
            imagePath,
          ]),
          isEmpty,
        );
        return _git(fixture.additionalRoot, ['diff', '--cached', '--binary']);
      });

      await mount(tester);
      await _visible(tester, 'No unstaged changes');
      expect(find.textContaining(imagePath), findsNothing);

      await _selectScope(tester, 'Uncommitted changes');
      await _visible(tester, '+Staged text beside unchanged image');
      expect(find.text('Staged changes'), findsOneWidget);
      expect(find.text('d staged.txt  [modified]'), findsOneWidget);
      expect(find.textContaining('-Staged baseline'), findsOneWidget);
      expect(find.textContaining('@@ -1,1 +1,1 @@'), findsOneWidget);
      expect(find.textContaining('No unstaged changes'), findsOneWidget);
      for (final absent in [
        imagePath,
        'binary',
        'oversized',
        'Unable to load',
      ]) {
        expect(find.textContaining(absent), findsNothing);
      }
      expect(
        fixture.store
            .requireSessionAuthority(fixture.additionalSession.id)
            .environmentId,
        fixture.additional.id,
      );
      expect(fixture.additional.role, EnvironmentRole.additional);
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );
      await tester.runAsync(() async {
        expect(await fixture.file(imagePath).readAsBytes(), bytes);
        expect(
          await _git(fixture.additionalRoot, ['diff', '--cached', '--binary']),
          stagedBefore,
        );
        expect(
          await _git(fixture.additionalRoot, ['diff', '--name-only']),
          isEmpty,
        );
      });
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  Future<ChangeSetSnapshot> budgetSnapshot(String scope) async {
    final selection = await CapturedEnvironmentCapabilities(
      environmentRuntime: fixture.environmentRuntime,
      backends: fixture.backends,
      session: fixture.additionalSession,
    ).resolve(_changes);
    expect(selection.session.id, fixture.additionalSession.id);
    expect(selection.environment.id, fixture.additional.id);
    return invokeEnvironmentCapabilityWithBufferedProcess(
      selection: selection,
      backends: fixture.backends,
      serviceId: changeSetSourceServiceId,
      invoke: (channel) async {
        final client = ChangeSetSourceServiceClient(channel);
        if (scope == 'Unstaged changes') return client.snapshotUnstaged();
        final snapshot = await client.snapshotUncommitted();
        expect(snapshot.staged.files, isEmpty);
        expect(snapshot.conflicts, isEmpty);
        return snapshot.unstaged;
      },
    );
  }

  for (final (scope, clean) in _scopes.take(2)) {
    const fileBytes = 1024 * 1024;
    final paths = List.generate(9, (index) => 'budget-clean-$index.txt');
    testWithFixture(
      'stock snapshot budgets allow $scope over 8 MiB of clean small tracked files and a small edit',
      (tester) async {
        await tester.runAsync(() async {
          expect(paths.length * fileBytes, greaterThan(8 * 1024 * 1024));
          for (final environment in [fixture.additional, fixture.primary]) {
            final root = fixture.sourceRoot(environment);
            expect(
              (await _git(root, [
                'ls-files',
                '-z',
                '--',
                ...paths,
              ])).split('\u0000').where((path) => path.isNotEmpty),
              paths,
            );
            for (final path in paths) {
              expect(await File('${root.path}/$path').length(), fileBytes);
            }
          }
          expect(
            await _git(fixture.additionalRoot, ['status', '--porcelain=v1']),
            isEmpty,
          );
          await File(
            '${fixture.primaryRoot.path}/a modified.txt',
          ).writeAsString(
            'Primary Environment must not supply this snapshot\n',
          );
        });
        final before = (await tester.runAsync(fixture.snapshotState))!;
        await mount(tester);
        // Native generated transport keeps a pre-fix snapshot_too_large failure
        // explicit rather than diagnosing only the frontend's safe error text.
        await tester.runAsync(() async {
          expect((await budgetSnapshot(scope)).files, isEmpty);
        });
        await _visible(tester, 'No unstaged changes');
        if (scope != 'Unstaged changes') await _selectScope(tester, scope);
        await _visible(tester, clean);
        expect(await tester.runAsync(fixture.snapshotState), before);

        await tester.runAsync(
          () => fixture.write(
            'a modified.txt',
            'context before\nSmall nonprimary budget edit\ncontext after\n',
          ),
        );
        final edited = (await tester.runAsync(fixture.snapshotState))!;
        _refresh(tester);
        await _visible(tester, '+Small nonprimary budget edit');
        expect(find.text('a modified.txt  [modified]'), findsOneWidget);
        expect(find.textContaining('-Original text'), findsOneWidget);
        expect(find.textContaining('@@ -1,3 +1,3 @@'), findsOneWidget);
        if (scope == 'Uncommitted changes') {
          expect(find.text('No staged changes.'), findsOneWidget);
        }
        for (final absent in [
          ...paths,
          'Primary Environment',
          'Unable to load',
          'oversized',
          'binary',
        ]) {
          expect(find.textContaining(absent), findsNothing);
        }
        expect(
          fixture.store
              .requireSessionAuthority(fixture.additionalSession.id)
              .environmentId,
          fixture.additional.id,
        );
        expect(fixture.additional.role, EnvironmentRole.additional);
        expect(
          fixture.additional.providerState!['sourceRelativePath'],
          'nested source',
        );
        expect(fixture.processes, isNotEmpty);
        expect(
          fixture.processes.map((process) => process['environmentId']),
          everyElement(fixture.additional.id.value),
        );
        expect(
          fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
          isNull,
        );
        expect(fixture.indexWrites, isEmpty);
        expect(fixture.reads, isEmpty);
        expect(await tester.runAsync(fixture.snapshotState), edited);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      initializeSource: (source) async {
        // Each file fits the rendered-side bound, but together they exceed
        // the transport budget. They exist before either Environment does.
        final bytes = Uint8List(fileBytes)..fillRange(0, fileBytes, 0x61);
        bytes[fileBytes - 1] = 0x0a;
        for (var index = 0; index < paths.length; index++) {
          bytes[0] = 0x30 + index;
          await File('${source.path}/${paths[index]}').writeAsBytes(bytes);
        }
      },
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'stock snapshot budgets reject inventory overflow explicitly instead of reporting clean',
    (tester) async {
      await tester.runAsync(() async {
        final directory = await Directory(
          '${fixture.additionalRoot.path}/inventory',
        ).create();
        // Exceed the unchanged 4,096-entry bound without a content-byte overflow.
        for (var index = 0; index < 4097; index++) {
          await File('${directory.path}/$index.txt').writeAsString('');
        }
      });
      final before = (await tester.runAsync(fixture.snapshotState))!;
      await mount(tester);
      for (final (scope, clean) in _scopes.take(2)) {
        await tester.runAsync(() async {
          await expectLater(
            budgetSnapshot(scope),
            throwsA(
              isA<ChangeSetFailure>().having(
                (failure) => failure.code,
                'code',
                'inventory_too_large',
              ),
            ),
          );
        });
        if (scope != 'Unstaged changes') await _selectScope(tester, scope);
        await _visible(tester, 'Unable to load');
        expect(find.textContaining(clean), findsNothing);
      }
      expect(
        fixture.processes.map((process) => process['environmentId']),
        everyElement(fixture.additional.id.value),
      );
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );
      expect(fixture.indexWrites, isEmpty);
      expect(fixture.reads, isEmpty);
      expect(await tester.runAsync(fixture.snapshotState), before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'stock Uncommitted layers retain partial staging and cancellation and refresh the selected scope',
    (tester) async {
      await tester.runAsync(() async {
        await fixture.write(
          'a modified.txt',
          'context before\nStaged middle\ncontext after\n',
        );
        await fixture.write('e reversal.txt', 'Index layer\n');
        await _git(fixture.additionalRoot, [
          'add',
          'a modified.txt',
          'e reversal.txt',
        ]);
        await fixture.write(
          'a modified.txt',
          'context before\nStaged middle\nUnstaged ending\n',
        );
        await fixture.write('e reversal.txt', 'Original layer\n');
      });
      await mount(tester);
      await _visible(tester, 'Unstaged ending');
      expect(find.text('a modified.txt  [modified]'), findsOneWidget);
      expect(find.textContaining('-Original text'), findsNothing);

      await _selectScope(tester, 'Uncommitted changes');
      await _visible(tester, '-Original text');
      expect(find.text('a modified.txt  [modified]'), findsNWidgets(2));
      expect(find.text('e reversal.txt  [modified]'), findsNWidgets(2));
      expect(find.textContaining('+Staged middle'), findsOneWidget);
      expect(find.textContaining('-context after'), findsOneWidget);
      expect(find.textContaining('+Unstaged ending'), findsOneWidget);
      expect(find.textContaining('-Original layer'), findsOneWidget);
      expect(find.textContaining('+Index layer'), findsOneWidget);
      expect(find.textContaining('-Index layer'), findsOneWidget);
      expect(find.textContaining('+Original layer'), findsOneWidget);
      final stagedY = tester.getTopLeft(find.text('Staged changes')).dy;
      // The first matching label is the scope control, the last is the section.
      final unstagedY = tester
          .getTopLeft(find.text('Unstaged changes').last)
          .dy;
      for (final path in ['a modified.txt', 'e reversal.txt']) {
        final headers = find.text('$path  [modified]');
        expect(tester.getTopLeft(headers.first).dy, greaterThan(stagedY));
        expect(tester.getTopLeft(headers.first).dy, lessThan(unstagedY));
        expect(tester.getTopLeft(headers.last).dy, greaterThan(unstagedY));
      }
      // Only the two current-working-file entries may navigate to Source.
      expect(_sourceAction(), findsNWidgets(2));
      for (final action in _sourceAction().evaluate()) {
        expect(
          tester.getTopLeft(find.byWidget(action.widget)).dy,
          greaterThan(unstagedY),
        );
      }

      await tester.runAsync(
        () => _git(fixture.additionalRoot, [
          'add',
          'a modified.txt',
          'e reversal.txt',
        ]),
      );
      _refresh(tester);
      await _waitFor(
        tester,
        () =>
            find.textContaining('+Unstaged ending').evaluate().isNotEmpty &&
            find.text('a modified.txt  [modified]').evaluate().length == 1,
      );
      expect(find.text('Staged changes'), findsOneWidget);
      expect(find.textContaining('e reversal.txt'), findsNothing);
      expect(_sourceAction(), findsNothing);

      await tester.runAsync(
        () => fixture.write(
          'a modified.txt',
          'context before\nStaged middle\nRefreshed working ending\n',
        ),
      );
      _refresh(tester);
      await _visible(tester, '+Refreshed working ending');
      expect(find.text('a modified.txt  [modified]'), findsNWidgets(2));
      expect(find.textContaining('+Unstaged ending'), findsOneWidget);
      expect(find.textContaining('-Unstaged ending'), findsOneWidget);
      expect(_sourceAction(), findsOneWidget);
      expect(find.textContaining('-Original text'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'stock Task scope shows committed-only managed branch changes and refreshes after a real commit',
    (tester) async {
      await tester.runAsync(() async {
        expect(
          (await _git(fixture.additionalRoot, [
            'branch',
            '--show-current',
          ])).trim(),
          fixture.additional.providerState!['branch'],
        );
        await fixture.write(
          'a modified.txt',
          'context before\nCommitted Task change\ncontext after\n',
        );
        await _git(fixture.additionalRoot, ['add', 'a modified.txt']);
        await _git(fixture.additionalRoot, [
          'commit',
          '-m',
          'First managed branch change',
        ]);
        expect(
          await _git(fixture.additionalRoot, ['status', '--porcelain=v1']),
          isEmpty,
        );
      });
      await mount(tester);
      await _visible(tester, 'No unstaged changes');
      expect(find.textContaining('a modified.txt'), findsNothing);
      await _selectScope(tester, 'Uncommitted changes');
      await _visible(tester, 'No uncommitted changes');
      expect(find.textContaining('a modified.txt'), findsNothing);

      await _selectScope(tester, 'Task / Branch');
      await _visible(tester, '+Committed Task change');
      expect(find.text('Committed changes'), findsOneWidget);
      expect(find.text('a modified.txt  [modified]'), findsOneWidget);
      expect(find.textContaining('-Original text'), findsOneWidget);
      expect(find.textContaining('No staged changes'), findsOneWidget);
      expect(find.textContaining('No unstaged changes'), findsOneWidget);
      expect(find.textContaining('No conflicts'), findsOneWidget);
      expect(find.textContaining('No task changes'), findsNothing);
      expect(_sourceAction(), findsNothing);
      expect(_reviewAction('Approve'), findsNothing);
      expect(_reviewAction('Unapprove'), findsNothing);

      final previousHead = await tester.runAsync(
        () => _git(fixture.additionalRoot, ['rev-parse', 'HEAD']),
      );
      await tester.runAsync(() async {
        await fixture.write(
          'a modified.txt',
          'context before\nRefreshed committed Task change\ncontext after\n',
        );
        await _git(fixture.additionalRoot, ['add', 'a modified.txt']);
        await _git(fixture.additionalRoot, [
          'commit',
          '-m',
          'Second managed branch change',
        ]);
        expect(
          await _git(fixture.additionalRoot, ['rev-parse', 'HEAD']),
          isNot(previousHead),
        );
      });
      _refresh(tester);
      await _visible(tester, '+Refreshed committed Task change');
      expect(find.textContaining('+Committed Task change'), findsNothing);
      // Refresh remains in Task scope and compares against establishment, not
      // the previous observation or the parent of the newest commit.
      expect(find.textContaining('-Original text'), findsOneWidget);
      expect(find.textContaining('-Committed Task change'), findsNothing);
      expect(find.text('a modified.txt  [modified]'), findsOneWidget);
      expect(_sourceAction(), findsNothing);
      for (final (scope, clean) in _scopes.take(2)) {
        await _selectScope(tester, scope);
        await _visible(tester, clean);
        expect(find.textContaining('a modified.txt'), findsNothing);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'stock Task layers use the selected nonprimary baseline and confine committed staged and unstaged paths',
    (tester) async {
      const path = 'g baseline.txt';
      const working = 'Selected Environment working layer\n';
      final selectedBaseline = fixture.baseline(fixture.additional);
      final primaryBaseline = fixture.baseline(fixture.primary);
      expect(selectedBaseline, isNot(primaryBaseline));
      expect(fixture.additional.role, EnvironmentRole.additional);
      expect(fixture.additionalRoot.path, isNot(fixture.primaryRoot.path));
      expect(
        fixture.additional.providerState!['sourceRelativePath'],
        'nested source',
      );
      await tester.runAsync(() async {
        expect(
          (await _git(fixture.additionalRoot, ['rev-parse', 'HEAD'])).trim(),
          selectedBaseline,
        );
        expect(
          (await _git(fixture.primaryRoot, ['rev-parse', 'HEAD'])).trim(),
          primaryBaseline,
        );
        await fixture.write(path, 'Selected Environment committed layer\n');
        final outside = File('${fixture.additionalWorktree.path}/outside.txt');
        await outside.writeAsString('Committed outside source scope\n');
        await _git(fixture.additionalWorktree, [
          'add',
          'nested source/$path',
          'outside.txt',
        ]);
        await _git(fixture.additionalRoot, [
          'commit',
          '-m',
          'Selected Environment committed work',
        ]);
        await fixture.write(path, 'Selected Environment staged layer\n');
        await outside.writeAsString('Staged outside source scope\n');
        await _git(fixture.additionalWorktree, [
          'add',
          'nested source/$path',
          'outside.txt',
        ]);
        await fixture.write(path, working);
        await outside.writeAsString('Unstaged outside source scope\n');

        final primaryFile = File('${fixture.primaryRoot.path}/$path');
        await primaryFile.writeAsString(
          'Primary Environment committed layer\n',
        );
        await _git(fixture.primaryRoot, ['add', path]);
        await _git(fixture.primaryRoot, [
          'commit',
          '-m',
          'Primary Environment committed work',
        ]);
        await primaryFile.writeAsString('Primary Environment staged layer\n');
        await _git(fixture.primaryRoot, ['add', path]);
        await primaryFile.writeAsString('Primary Environment working layer\n');
        await File(
          '${Directory.fromUri(fixture.project.sourceLocation).path}/$path',
        ).writeAsString('Original Project working layer\n');
      });
      await mount(tester);
      await _visible(tester, '+Selected Environment working layer');
      expect(find.text('$path  [modified]'), findsOneWidget);
      await _selectScope(tester, 'Task / Branch');
      await _visible(tester, '-Additional establishment baseline');
      expect(find.text('$path  [modified]'), findsNWidgets(3));
      for (final line in [
        '-Additional establishment baseline',
        '+Selected Environment committed layer',
        '-Selected Environment committed layer',
        '+Selected Environment staged layer',
        '-Selected Environment staged layer',
        '+Selected Environment working layer',
      ]) {
        expect(find.textContaining(line), findsOneWidget);
      }
      for (final absent in [
        'Primary establishment baseline',
        'Primary Environment',
        'Original Project',
        'outside.txt',
        'outside source scope',
        'nested source/',
      ]) {
        expect(find.textContaining(absent), findsNothing);
      }
      final committedY = tester.getTopLeft(find.text('Committed changes')).dy;
      final stagedY = tester.getTopLeft(find.text('Staged changes')).dy;
      final unstagedY = tester
          .getTopLeft(find.text('Unstaged changes').last)
          .dy;
      final headers = find.text('$path  [modified]');
      expect(tester.getTopLeft(headers.at(0)).dy, greaterThan(committedY));
      expect(tester.getTopLeft(headers.at(0)).dy, lessThan(stagedY));
      expect(tester.getTopLeft(headers.at(1)).dy, greaterThan(stagedY));
      expect(tester.getTopLeft(headers.at(1)).dy, lessThan(unstagedY));
      expect(tester.getTopLeft(headers.at(2)).dy, greaterThan(unstagedY));
      expect(_sourceAction(), findsOneWidget);
      expect(tester.getTopLeft(_sourceAction()).dy, greaterThan(unstagedY));
      await _reviewReady(tester, 'Approve');
      await _reviewReady(tester, 'Unapprove');
      expect(
        tester.getTopLeft(_reviewAction('Unapprove')).dy,
        greaterThan(stagedY),
      );
      expect(
        tester.getTopLeft(_reviewAction('Unapprove')).dy,
        lessThan(unstagedY),
      );
      expect(
        tester.getTopLeft(_reviewAction('Approve')).dy,
        greaterThan(unstagedY),
      );
      expect(
        fixture.store
            .requireSessionAuthority(fixture.additionalSession.id)
            .environmentId,
        fixture.additional.id,
      );
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );
      expect(fixture.reads, isEmpty);

      tester.view.physicalSize = const Size(720, 1200);
      await tester.pump();
      await _openFromDiff(tester);
      expect(_editor(tester).controller!.text, working);
      expect(fixture.reads, [(fixture.additional.id.value, path)]);
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'actual Diff opens a tracked punctuated nonprimary path in Source and repeats without another read or pane',
    (tester) async {
      const path = _punctuatedPath;
      const text = 'Additional Environment source content\n';
      await tester.runAsync(() async {
        await fixture.write(path, text);
        await File(
          '${fixture.primaryRoot.path}/$path',
        ).writeAsString('Primary Environment must not be read\n');
        await File(
          '${Directory.fromUri(fixture.project.sourceLocation).path}/$path',
        ).writeAsString('Original Project must not be read\n');
      });
      await mount(tester);
      await _visible(tester, 'Additional Environment source content');
      expect(find.text('$path  [modified]'), findsOneWidget);
      expect(
        fixture.store
            .requireSessionAuthority(fixture.additionalSession.id)
            .environmentId,
        fixture.additional.id,
      );
      expect(fixture.additional.role, EnvironmentRole.additional);
      expect(fixture.additionalRoot.path, isNot(fixture.primaryRoot.path));
      expect(
        fixture.environmentRuntime.currentMaterialization(fixture.primary.id),
        isNull,
      );
      expect(fixture.frontends.generations, hasLength(2));
      expect(
        DisplaySourceFileResolver(fixture.extensions).resolve().id,
        ExtensionId('$_sourcePlugin.main-content'),
      );
      for (final id in [_diffPlugin, _sourcePlugin]) {
        final installation = fixture.backends.catalog!.installations
            .singleWhere((entry) => entry.metadata.id.value == id);
        expect(installation.backendArtifactUri, isNull);
        expect(fixture.backends.backendForInstallation(installation), isNull);
      }
      expect(find.byType(CodeForge), findsNothing);
      expect(fixture.reads, isEmpty);

      // Use ordinary desktop pane widths for Source's existing toolbar. The
      // returned pane must be visible and focused through Main Content.
      tester.view.physicalSize = const Size(720, 1200);
      await tester.pump();
      await _openFromDiff(tester);
      final native = _editor(tester);
      final element = tester.element(find.byType(CodeForge));
      expect(native.controller!.text, text);
      expect(native.readOnly, isFalse);
      expect(fixture.reads, [(fixture.additional.id.value, path)]);
      final bounds = tester.getRect(find.byType(CodeForge));
      final hostBounds = tester.getRect(find.byType(MainContentHost));
      expect(bounds.left, greaterThanOrEqualTo(hostBounds.left));
      expect(bounds.right, lessThanOrEqualTo(hostBounds.right));

      native.focusNode!.unfocus();
      await tester.pump();
      expect(native.focusNode!.hasFocus, isFalse);
      await _openFromDiff(tester);
      expect(find.byType(CodeForge), findsOneWidget);
      expect(tester.element(find.byType(CodeForge)), same(element));
      expect(_editor(tester).controller, same(native.controller));
      expect(_editor(tester).undoController, same(native.undoController));
      expect(native.controller!.text, text);
      expect(fixture.reads, [(fixture.additional.id.value, path)]);
      expect(
        await tester.runAsync(() => fixture.file(path).readAsString()),
        text,
      );
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'actual Diff refuses ambiguous Source providers without reading or choosing one',
    (tester) async {
      const text = 'Actual Source remains explicitly selected\n';
      await tester.runAsync(() => fixture.write('a modified.txt', text));
      await mount(tester);
      await _visible(tester, text.trim());
      final staleOpen = tester.widget<TextButton>(_sourceAction()).onPressed!;
      final competing = fixture.extensions.register(
        point: displaySourceFileContributions,
        id: ExtensionId('test.competing-source'),
        value: DisplaySourceFileContribution(
          display: (_) async =>
              fail('An ambiguous provider must not be invoked.'),
        ),
      );
      addTearDown(competing.close);
      staleOpen();
      await _visible(tester, 'Multiple Source providers are available.');
      expect(_sourceAction(), findsNothing);
      expect(find.byType(CodeForge), findsNothing);
      expect(fixture.reads, isEmpty);
      await competing.close();
      _refresh(tester);
      await _visible(tester, text.trim());
      tester.view.physicalSize = const Size(720, 1200);
      await tester.pump();
      await _openFromDiff(tester);
      expect(_editor(tester).controller!.text, text);
      expect(fixture.reads, [(fixture.additional.id.value, 'a modified.txt')]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'actual Diff Unapprove preserves and focuses an existing dirty Source document without replacing text or undo',
    (tester) async {
      const path = 'a modified.txt';
      const openedText = 'Source buffer opened before the Diff action\n';
      const changedOnDisk =
          'Newer disk text must not replace the dirty buffer\n';
      await tester.runAsync(() => fixture.write(path, openedText));
      await mount(tester);
      await _visible(tester, 'Source buffer opened before the Diff action');

      // Establish the existing document through Source's normal contributed form,
      // not its implementation or the resolver used by the later Diff action.
      await tester.runAsync(
        () => tester.tap(find.widgetWithText(TextButton, 'Open Source...')),
      );
      await _visible(tester, 'Open Source File');
      await tester.pumpAndSettle();
      expect(fixture.reads, isEmpty);
      await tester.enterText(find.byType(TextField), './$path');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, 'Open'));
      await _visible(tester, 'Source Document opened.');
      await tester.tap(find.byTooltip('Close input'));
      await _waitFor(tester, () => find.byType(Dialog).evaluate().isEmpty);
      final native = _editor(tester);
      final element = tester.element(find.byType(CodeForge));
      expect(native.controller!.text, openedText);
      native.focusNode!.requestFocus();
      await tester.pump();
      await _key(tester, LogicalKeyboardKey.home, control: true);
      await _key(tester, LogicalKeyboardKey.delete);
      expect(native.controller!.text, openedText.substring(1));
      await _visible(tester, 'Possibly modified');

      await tester.runAsync(() => fixture.write(path, changedOnDisk));
      _refresh(tester);
      await _visible(
        tester,
        'Newer disk text must not replace the dirty buffer',
      );
      final unstaged = (await tester.runAsync(fixture.reviewState))!;
      await tester.runAsync(() async {
        await _git(fixture.additionalRoot, ['add', '--', path]);
        expect(
          (await _git(fixture.additionalRoot, [
            'rev-parse',
            ':nested source/$path',
          ])).trim(),
          _blobOid(changedOnDisk),
        );
      });
      await _selectScope(tester, 'Uncommitted changes');
      await _reviewReady(tester, 'Unapprove');
      expect(native.controller!.text, openedText.substring(1));
      expect(_sourceAction(), findsNothing);
      await tester.runAsync(() => tester.tap(_reviewAction('Unapprove')));
      await _visible(tester, 'No staged changes');
      await _reviewReady(tester, 'Approve');
      expect(fixture.indexWrites, hasLength(1));
      expect(await tester.runAsync(fixture.reviewState), unstaged);
      await tester.runAsync(() async {
        final original = await _git(fixture.additionalRoot, [
          'rev-parse',
          'HEAD:nested source/$path',
        ]);
        expect(
          await _git(fixture.additionalRoot, [
            'rev-parse',
            ':nested source/$path',
          ]),
          original,
        );
        expect(
          await _git(fixture.additionalRoot, [
            'cat-file',
            'blob',
            original.trim(),
          ]),
          'context before\nOriginal text\ncontext after\n',
        );
        expect(
          await fixture.file(path).readAsBytes(),
          utf8.encode(changedOnDisk),
        );
      });
      expect(find.byType(CodeForge), findsOneWidget);
      expect(tester.element(find.byType(CodeForge)), same(element));
      expect(_editor(tester).controller, same(native.controller));
      expect(_editor(tester).undoController, same(native.undoController));
      expect(native.controller!.text, openedText.substring(1));
      expect(fixture.reads, [(fixture.additional.id.value, './$path')]);
      native.focusNode!.unfocus();
      await tester.pump();
      await _openFromDiff(tester);
      expect(find.byType(CodeForge), findsOneWidget);
      expect(tester.element(find.byType(CodeForge)), same(element));
      expect(_editor(tester).controller, same(native.controller));
      expect(_editor(tester).undoController, same(native.undoController));
      expect(native.controller!.text, openedText.substring(1));
      expect(fixture.reads, [(fixture.additional.id.value, './$path')]);
      // Diff's ordinary Main Content focus must reach the retained native editor;
      // do not manually focus it before proving that its original undo still works.
      await _key(tester, LogicalKeyboardKey.keyZ, control: true);
      expect(native.controller!.text, openedText);
      expect(
        await tester.runAsync(() => fixture.file(path).readAsString()),
        changedOnDisk,
      );
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWithFixture(
    'navigation during a held actual Source read cannot publish or focus in the new Environment',
    (tester) async {
      const path = 'a modified.txt';
      const additionalText = 'Held additional Environment Source content\n';
      const primaryText = 'New Session primary Environment Source content\n';
      await tester.runAsync(() async {
        await fixture.write(path, additionalText);
        await File(
          '${fixture.primaryRoot.path}/$path',
        ).writeAsString(primaryText);
      });
      await mount(tester);
      await _visible(tester, 'Held additional Environment Source content');
      await _waitFor(tester, () => _sourceAction().evaluate().length == 1);
      fixture.holdNextRead = true;
      final staleOpen = tester.widget<TextButton>(_sourceAction()).onPressed!;
      await tester.tap(_sourceAction());
      await _waitFor(tester, () => fixture.readArrived.isCompleted);
      expect(fixture.reads, [(fixture.additional.id.value, path)]);
      expect(find.byType(CodeForge), findsNothing);

      await fixture.navigate(
        tester,
        fixture.additionalSession,
        fixture.primarySession,
      );
      await showHiddenDiff(tester, fixture.extensions);
      await _visible(tester, 'New Session primary Environment Source content');
      staleOpen();
      await _openFromDiff(tester);
      final primary = _editor(tester);
      expect(primary.controller!.text, primaryText);
      expect(fixture.reads, [
        (fixture.additional.id.value, path),
        (fixture.primary.id.value, path),
      ]);

      fixture.readRelease.complete();
      await tester.runAsync(fixture.mainContent.drainOperations);
      await tester.pump();
      expect(find.byType(CodeForge), findsOneWidget);
      expect(_editor(tester).controller, same(primary.controller));
      expect(primary.controller!.text, primaryText);
      expect(primary.focusNode!.hasFocus, isTrue);
      expect(find.textContaining('Held additional Environment'), findsNothing);

      await fixture.navigate(
        tester,
        fixture.primarySession,
        fixture.additionalSession,
      );
      await _waitFor(
        tester,
        () => find.byType(CodeForge).evaluate().length == 1,
      );
      expect(_editor(tester).controller, isNot(same(primary.controller)));
      expect(_editor(tester).controller!.text, additionalText);
      expect(fixture.reads, [
        (fixture.additional.id.value, path),
        (fixture.primary.id.value, path),
      ]);
      expect(
        fixture.store.runsForSession(fixture.additionalSession.id),
        isEmpty,
      );
      expect(fixture.store.runsForSession(fixture.primarySession.id), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final blocker in ['binary', 'unsupported mode', 'conflict']) {
    testWithFixture(
      'G6c3b stock $blocker fails closed for both whole layers while individual review remains available',
      (tester) async {
        await tester.runAsync(() async {
          if (blocker == 'conflict') {
            final branch = (await _git(fixture.additionalRoot, [
              'symbolic-ref',
              '--short',
              'HEAD',
            ])).trim();
            for (final side in ['bulk-conflict-side', branch]) {
              await _git(fixture.additionalRoot, [
                'checkout',
                if (side == 'bulk-conflict-side') '-b',
                side,
              ]);
              await fixture.write('c deleted.txt', '$side conflict\n');
              await _git(fixture.additionalRoot, [
                'add',
                '--',
                'c deleted.txt',
              ]);
              await _git(fixture.additionalRoot, ['commit', '-m', side]);
            }
            await _git(fixture.additionalRoot, [
              'merge',
              '--no-commit',
              'bulk-conflict-side',
            ], exitCode: 1);
          } else if (blocker == 'binary') {
            await fixture.file('c deleted.txt').writeAsBytes([0, 1, 2, 255]);
            await _git(fixture.additionalRoot, ['add', '--', 'c deleted.txt']);
            await fixture.file('c deleted.txt').writeAsBytes([0, 3, 4, 255]);
          } else {
            final path = fixture.file('c deleted.txt').path;
            final executable = await Process.run('/bin/chmod', ['755', path]);
            expect(executable.exitCode, 0, reason: '${executable.stderr}');
            await _git(fixture.additionalRoot, ['add', '--', 'c deleted.txt']);
            final regular = await Process.run('/bin/chmod', ['644', path]);
            expect(regular.exitCode, 0, reason: '${regular.stderr}');
          }
          await fixture.write(_reviewPath, _reviewContent(first: true));
          await _git(fixture.additionalRoot, ['add', '--', _reviewPath]);
          await fixture.write(
            _reviewPath,
            _reviewContent(first: true, second: true),
          );
        });
        final before = (await tester.runAsync(fixture.reviewState))!;
        await mount(tester);
        tester.view.physicalSize = const Size(1600, 5000);
        await tester.pump();
        for (final (scope, _) in _scopes) {
          if (scope != 'Unstaged changes') await _selectScope(tester, scope);
          await _reviewReady(tester, 'Approve File');
          await _reviewReady(tester, 'Approve');
          if (scope != 'Unstaged changes') {
            await _reviewReady(tester, 'Unapprove File');
            await _reviewReady(tester, 'Unapprove');
          }
          expect(_reviewAction('Approve All Unstaged'), findsNothing);
          expect(_reviewAction('Unapprove All Staged'), findsNothing);
          expect(
            find.textContaining('+Selected second change'),
            findsOneWidget,
          );
          if (blocker == 'conflict') {
            expect(find.text('c deleted.txt  [conflicted]'), findsOneWidget);
            expect(find.text('conflicted'), findsOneWidget);
            expect(find.textContaining('<<<<<<<'), findsNothing);
            if (scope != 'Unstaged changes') {
              expect(find.text('Conflicts'), findsOneWidget);
            }
          } else {
            expect(
              find.text(blocker == 'binary' ? 'binary' : 'unsupported'),
              findsWidgets,
            );
          }
          expect(_sourceAction(), findsOneWidget);
          expect(fixture.indexWrites, isEmpty);
          expect(await tester.runAsync(fixture.reviewState), before);
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  for (final absent in [true, false]) {
    testWithFixture(
      'stock review ${absent ? 'missing provider' : 'denied frontend grant'} leaves real snapshots readable',
      (tester) async {
        await tester.runAsync(() async {
          await fixture.write(
            'g baseline.txt',
            'Review unavailable committed layer\n',
          );
          await _git(fixture.additionalRoot, ['add', '--', 'g baseline.txt']);
          await _git(fixture.additionalRoot, [
            'commit',
            '-m',
            'Read-only Task layer',
          ]);
          await fixture.write(
            'd staged.txt',
            'Review unavailable staged layer\n',
          );
          await _git(fixture.additionalRoot, ['add', '--', 'd staged.txt']);
          await fixture.write(
            _reviewPath,
            _reviewContent(first: true, second: true),
          );
        });
        final before = (await tester.runAsync(fixture.reviewState))!;
        await mount(
          tester,
          catalog: absent ? installations : approvalDenied,
          approvalPresent: !absent,
        );
        await _visible(tester, '+Selected first change');
        await _visible(tester, 'Review actions unavailable');
        expect(find.textContaining('+Selected second change'), findsOneWidget);
        expect(_reviewAction('Approve'), findsNothing);
        expect(_reviewAction('Unapprove'), findsNothing);
        expect(_reviewAction('Approve File'), findsNothing);
        expect(_reviewAction('Unapprove File'), findsNothing);
        expect(_reviewAction('Approve All Unstaged'), findsNothing);
        expect(_reviewAction('Unapprove All Staged'), findsNothing);
        _refresh(tester);
        await _visible(tester, '+Selected second change');
        await _visible(tester, 'Review actions unavailable');
        for (final scope in ['Uncommitted changes', 'Task / Branch']) {
          await _selectScope(tester, scope);
          await _visible(tester, '+Review unavailable staged layer');
          await _visible(tester, '+Selected first change');
          await _visible(tester, '+Selected second change');
          await _visible(tester, 'Review actions unavailable');
          expect(find.text('Staged changes'), findsOneWidget);
          expect(find.text('Unstaged changes'), findsNWidgets(2));
          expect(find.text('d staged.txt  [modified]'), findsOneWidget);
          expect(find.text('$_reviewPath  [modified]'), findsOneWidget);
          if (scope == 'Task / Branch') {
            await _visible(tester, '+Review unavailable committed layer');
            expect(find.text('Committed changes'), findsOneWidget);
            expect(find.text('g baseline.txt  [modified]'), findsOneWidget);
          } else {
            expect(
              find.textContaining('Review unavailable committed layer'),
              findsNothing,
            );
          }
          expect(_reviewAction('Approve'), findsNothing);
          expect(_reviewAction('Unapprove'), findsNothing);
          expect(_reviewAction('Approve File'), findsNothing);
          expect(_reviewAction('Unapprove File'), findsNothing);
          expect(_reviewAction('Approve All Unstaged'), findsNothing);
          expect(_reviewAction('Unapprove All Staged'), findsNothing);
          expect(fixture.indexWrites, isEmpty);
          expect(await tester.runAsync(fixture.reviewState), before);
        }
        tester.view.physicalSize = const Size(720, 1200);
        await tester.pump();
        await _openFromDiff(tester);
        expect(
          _editor(tester).controller!.text,
          _reviewContent(first: true, second: true),
        );
        expect(fixture.reads, [(fixture.additional.id.value, _reviewPath)]);
        expect(fixture.indexWrites, isEmpty);
        expect(await tester.runAsync(fixture.reviewState), before);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  for (final failure in ['manual staging', 'index lock']) {
    testWithFixture(
      'stock $failure rejects stale Approve without retry and requires a truthful refresh',
      (tester) async {
        await tester.runAsync(
          () => fixture.write(
            _reviewPath,
            _reviewContent(first: true, second: true),
          ),
        );
        await mount(tester);
        await _reviewReady(tester, 'Approve', count: 2);
        final stale = tester
            .widget<TextButton>(_reviewAction('Approve').first)
            .onPressed!;
        File? lock;
        await tester.runAsync(() async {
          if (failure == 'manual staging') {
            await _git(fixture.additionalRoot, ['add', '--', _reviewPath]);
          } else {
            final path = (await _git(fixture.additionalRoot, [
              'rev-parse',
              '--path-format=absolute',
              '--git-path',
              'index.lock',
            ])).trim();
            lock = await File(path).create(exclusive: true);
          }
        });
        final before = (await tester.runAsync(fixture.reviewState))!;
        await tester.runAsync(() => tester.tap(_reviewAction('Approve').first));
        await _visible(tester, 'Refresh before trying again');
        expect(_reviewAction('Approve'), findsNothing);
        expect(_reviewAction('Unapprove'), findsNothing);
        expect(find.widgetWithText(TextButton, 'Retry'), findsNothing);
        expect(find.textContaining('index.lock'), findsNothing);
        expect(find.textContaining('stale_selection'), findsNothing);
        expect(find.textContaining(fixture.root.path), findsNothing);
        expect(await tester.runAsync(fixture.reviewState), before);
        final writes = fixture.indexWrites.length;
        final processes = fixture.processes.length;
        expect(writes, failure == 'manual staging' ? 0 : 1);
        stale();
        await tester.pump();
        expect(fixture.processes, hasLength(processes));
        expect(fixture.indexWrites, hasLength(writes));
        expect(await tester.runAsync(fixture.reviewState), before);
        if (lock != null) await tester.runAsync(() => lock!.delete());
        _refresh(tester);
        if (failure == 'manual staging') {
          await _visible(tester, 'No unstaged changes');
          await _selectScope(tester, 'Uncommitted changes');
          await _reviewReady(tester, 'Unapprove', count: 2);
          expect(_reviewAction('Approve'), findsNothing);
        } else {
          await _reviewReady(tester, 'Approve', count: 2);
        }
        expect(
          find.textContaining('Refresh before trying again'),
          findsNothing,
        );
        expect(fixture.indexWrites, hasLength(writes));
        expect(await tester.runAsync(fixture.reviewState), before);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'stock review retirement before admission fences the captured button without touching the index',
    (tester) async {
      await tester.runAsync(
        () => fixture.write(
          _reviewPath,
          _reviewContent(first: true, second: true),
        ),
      );
      await mount(tester);
      await _reviewReady(tester, 'Approve', count: 2);
      final stale = tester
          .widget<TextButton>(_reviewAction('Approve').first)
          .onPressed!;
      final before = (await tester.runAsync(fixture.reviewState))!;
      final processes = fixture.processes.length;
      await tester.runAsync(
        () => fixture.backends.backends.single.retireProvider(
          fixture.capabilities.resolve(reviewApprovalCapability),
        ),
      );
      stale();
      await _visible(tester, 'Refresh before trying again');
      expect(fixture.processes, hasLength(processes));
      expect(fixture.indexWrites, isEmpty);
      expect(await tester.runAsync(fixture.reviewState), before);
      _refresh(tester);
      await _visible(tester, '+Selected first change');
      await _visible(tester, 'Review actions unavailable');
      expect(_reviewAction('Approve'), findsNothing);
      expect(await tester.runAsync(fixture.reviewState), before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    skip: !Platform.isLinux,
  );

  for (final wholeLayer in [false, true]) {
    testWithFixture(
      'stock ${wholeLayer ? 'G6c3b bulk' : 'hunk'} review retirement after real index effect suppresses success without rollback or retry',
      (tester) async {
        final action = wholeLayer ? 'Approve All Unstaged' : 'Approve';
        const added = 'New file in held bulk write\n';
        await tester.runAsync(() async {
          await fixture.write(
            _reviewPath,
            _reviewContent(first: true, second: true),
          );
          if (wholeLayer) await fixture.write(_newFileReviewPath, added);
        });
        final before = (await tester.runAsync(fixture.reviewState))!;
        await mount(tester);
        await _reviewReady(tester, action, count: wholeLayer ? 1 : 2);
        final stale = tester
            .widget<TextButton>(_reviewAction(action).first)
            .onPressed!;
        final staleFile = tester
            .widget<TextButton>(_reviewAction('Approve File').first)
            .onPressed!;
        fixture.holdNextIndexWrite = true;
        await tester.runAsync(() => tester.tap(_reviewAction(action).first));
        await _waitFor(tester, () => fixture.processArrived.isCompleted);
        await tester.runAsync(() async {
          if (wholeLayer) {
            await fixture.expectLayerReviewIndex(before, {
              _reviewPath: _reviewContent(first: true, second: true),
              _newFileReviewPath: added,
            });
          } else {
            await fixture.expectReviewIndex(before, first: true);
          }
        });
        final effected = (await tester.runAsync(fixture.reviewState))!;
        final processes = fixture.processes.length;
        expect(fixture.indexWrites, hasLength(1));
        expect(_reviewAction('Approve'), findsNothing);
        expect(_reviewAction('Approve File'), findsNothing);
        expect(_reviewAction('Approve All Unstaged'), findsNothing);
        stale();
        staleFile();
        await tester.pump();
        expect(fixture.processes, hasLength(processes));
        await tester.runAsync(
          () => fixture.backends.backends.single.retireProvider(
            fixture.capabilities.resolve(reviewApprovalCapability),
          ),
        );
        await tester.runAsync(fixture.releaseGate);
        await _visible(tester, 'Refresh before trying again');
        stale();
        staleFile();
        await tester.pump();
        expect(fixture.processes, hasLength(processes));
        expect(fixture.indexWrites, hasLength(1));
        expect(await tester.runAsync(fixture.reviewState), effected);
        expect(find.textContaining('Approved'), findsNothing);
        _refresh(tester);
        if (wholeLayer) {
          await _visible(tester, 'No unstaged changes');
        } else {
          await _visible(tester, '+Selected second change');
          await _visible(tester, 'Review actions unavailable');
        }
        expect(find.textContaining('+Selected first change'), findsNothing);
        await _selectScope(tester, 'Uncommitted changes');
        await _visible(tester, '+Selected first change');
        await _visible(tester, 'Review actions unavailable');
        expect(find.textContaining('+Selected second change'), findsOneWidget);
        if (wholeLayer) {
          expect(find.text('$_newFileReviewPath  [added]'), findsOneWidget);
          expect(find.textContaining('No unstaged changes'), findsOneWidget);
        }
        expect(_reviewAction('Unapprove'), findsNothing);
        expect(_reviewAction('Unapprove File'), findsNothing);
        expect(_reviewAction('Unapprove All Staged'), findsNothing);
        expect(await tester.runAsync(fixture.reviewState), effected);
        expect(fixture.indexWrites, hasLength(1));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  testWithFixture(
    'stock captured Approve control stays retired while fresh same-ID replacement access works',
    (tester) async {
      await tester.runAsync(
        () => fixture.write(
          _reviewPath,
          _reviewContent(first: true, second: true),
        ),
      );
      await mount(tester);
      await _reviewReady(tester, 'Approve', count: 2);
      final stale = tester
          .widget<TextButton>(_reviewAction('Approve').first)
          .onPressed!;
      final old = fixture.capabilities.resolve(reviewApprovalCapability);
      final before = (await tester.runAsync(fixture.reviewState))!;
      final processes = fixture.processes.length;
      await tester.runAsync(fixture.backends.close);
      final replacement = ApplicationPluginBootstrap(
        fixture.capabilities,
        ExtensionRegistry(),
        createInfrastructureServices: (connection) =>
            projectStorageServices(fixture.lifecycle, connection),
      );
      try {
        await tester.runAsync(
          () => replacement.start(
            installationRoot: installations.path,
            dartaotruntimeExecutable: aotRuntime,
            hostArtifactPath: host.path,
            startupArguments: const {},
          ),
        );
        expect(replacement.backends.single.state, InstalledBackendState.active);
        final current = fixture.capabilities.resolve(reviewApprovalCapability);
        expect(current.provider.id, old.provider.id);
        expect(current.isSameRegistration(old), isFalse);
        expect(() => old.requestChannel, throwsA(isA<ProviderUnavailable>()));
        replacement.backends.single.validateProviderOwnership(current);
        stale();
        await _visible(tester, 'Refresh before trying again');
        stale();
        await tester.pump();
        expect(fixture.processes, hasLength(processes));
        expect(fixture.indexWrites, isEmpty);
        expect(await tester.runAsync(fixture.reviewState), before);
        expect(_reviewAction('Approve'), findsNothing);
        // The old pane retains its closed bootstrap. This is real retirement and
        // fresh-access recovery; the isolated compiled frontend suite separately
        // tests live same-ID handle retargeting with an otherwise usable host.
        await tester.runAsync(() async {
          final captured = CapturedEnvironmentCapabilities(
            environmentRuntime: fixture.environmentRuntime,
            backends: replacement,
            session: fixture.additionalSession,
          );
          final source = await captured.resolve(_changes);
          expect(source.environment.id, fixture.additional.id);
          final snapshot = await invokeEnvironmentCapabilityWithBufferedProcess(
            selection: source,
            backends: replacement,
            serviceId: changeSetSourceServiceId,
            invoke: (channel) =>
                ChangeSetSourceServiceClient(channel).snapshotUnstaged(),
          );
          final file = snapshot.files.singleWhere(
            (file) => file.relativePath == _reviewPath,
          );
          expect(file.hunks, hasLength(2));
          expect(file.reviewRevision, isNotNull);
          final approval = await captured.resolve(reviewApprovalCapability);
          expect(approval.binding.isSameRegistration(current), isTrue);
          expect(approval.environment.id, fixture.additional.id);
          await invokeEnvironmentCapabilityWithBufferedProcess(
            selection: approval,
            backends: replacement,
            serviceId: reviewApprovalHandlerServiceId,
            invoke: (channel) =>
                ReviewApprovalHandlerServiceClient(channel).approveHunk(
                  ReviewHunkSelection(
                    relativePath: _reviewPath,
                    hunkIndex: 0,
                    expectedRevision: file.reviewRevision!,
                  ),
                ),
          );
          await fixture.expectReviewIndex(before, first: true);
          expect(fixture.indexWrites, hasLength(1));
          for (final process in fixture.processes.skip(processes)) {
            expect(process['environmentId'], fixture.additional.id.value);
          }
          expect(
            fixture.environmentRuntime.currentMaterialization(
              fixture.primary.id,
            ),
            isNull,
          );
        });
        final effected = (await tester.runAsync(fixture.reviewState))!;
        final replacementProcesses = fixture.processes.length;
        stale();
        await tester.pump();
        expect(fixture.processes, hasLength(replacementProcesses));
        expect(fixture.indexWrites, hasLength(1));
        expect(await tester.runAsync(fixture.reviewState), effected);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        await tester.runAsync(replacement.close);
      }
    },
    skip: !Platform.isLinux,
  );

  testWithFixture(
    'stock generated review client rejects another Session revision on the same Environment',
    (tester) async {
      await tester.runAsync(() async {
        await fixture.write(
          _reviewPath,
          _reviewContent(first: true, second: true),
        );
        await fixture.start(installations);
        final before = await fixture.reviewState();
        final sibling = fixture.store.session(
          SessionId('additional-peer-session'),
        )!;
        Future<EnvironmentCapabilitySelection> select(
          Session session,
          CapabilityKey key,
        ) => CapturedEnvironmentCapabilities(
          environmentRuntime: fixture.environmentRuntime,
          backends: fixture.backends,
          session: session,
        ).resolve(key);
        Future<ChangedFile> snapshot(Session session) async {
          final selection = await select(session, _changes);
          return (await invokeEnvironmentCapabilityWithBufferedProcess(
            selection: selection,
            backends: fixture.backends,
            serviceId: changeSetSourceServiceId,
            invoke: (channel) =>
                ChangeSetSourceServiceClient(channel).snapshotUnstaged(),
          )).files.singleWhere((file) => file.relativePath == _reviewPath);
        }

        final original = await snapshot(fixture.additionalSession);
        final other = await snapshot(sibling);
        expect(original.reviewRevision, isNotNull);
        expect(other.reviewRevision, isNot(original.reviewRevision));
        final approval = await select(sibling, reviewApprovalCapability);
        expect(approval.environment.id, fixture.additional.id);
        await expectLater(
          invokeEnvironmentCapabilityWithBufferedProcess(
            selection: approval,
            backends: fixture.backends,
            serviceId: reviewApprovalHandlerServiceId,
            invoke: (channel) =>
                ReviewApprovalHandlerServiceClient(channel).approveHunk(
                  ReviewHunkSelection(
                    relativePath: _reviewPath,
                    hunkIndex: 0,
                    expectedRevision: original.reviewRevision!,
                  ),
                ),
          ),
          throwsA(
            isA<ReviewApprovalFailure>().having(
              (error) => error.code,
              'code',
              'stale_selection',
            ),
          ),
        );
        expect(fixture.indexWrites, isEmpty);
        expect(await fixture.reviewState(), before);
        await invokeEnvironmentCapabilityWithBufferedProcess(
          selection: approval,
          backends: fixture.backends,
          serviceId: reviewApprovalHandlerServiceId,
          invoke: (channel) =>
              ReviewApprovalHandlerServiceClient(channel).approveHunk(
                ReviewHunkSelection(
                  relativePath: _reviewPath,
                  hunkIndex: 0,
                  expectedRevision: other.reviewRevision!,
                ),
              ),
        );
        await fixture.expectReviewIndex(before, first: true);
        expect(fixture.indexWrites, hasLength(1));
      });
      expect(tester.takeException(), isNull);
    },
    skip: !Platform.isLinux,
  );

  for (final deletion in [false, true]) {
    testWithFixture(
      '${deletion ? 'G6c2b deletion' : 'G6c2a stock new-file'} approval and unapproval reject another Session revision on the same Environment',
      (tester) async {
        await tester.runAsync(() async {
          const path = _newFileReviewPath;
          const content = 'New file belongs to the selected Session revision\n';
          await fixture.write(path, content);
          if (deletion) {
            await _git(fixture.additionalRoot, ['add', '--', path]);
            await _git(fixture.additionalRoot, [
              'commit',
              '-m',
              'Deletion identity fixture',
            ]);
            await fixture.file(path).delete();
          }
          await fixture.start(installations);
          final before = await fixture.reviewState();
          final sibling = fixture.store.session(
            SessionId('additional-peer-session'),
          )!;
          Future<EnvironmentCapabilitySelection> select(
            Session session,
            CapabilityKey key,
          ) => CapturedEnvironmentCapabilities(
            environmentRuntime: fixture.environmentRuntime,
            backends: fixture.backends,
            session: session,
          ).resolve(key);
          final approval = await select(sibling, reviewApprovalCapability);
          expect(approval.environment.id, fixture.additional.id);
          for (final reverse in [false, true]) {
            Future<ChangedFile> snapshot(Session session) async {
              final source = await select(session, _changes);
              final value =
                  await invokeEnvironmentCapabilityWithBufferedProcess(
                    selection: source,
                    backends: fixture.backends,
                    serviceId: changeSetSourceServiceId,
                    invoke: (channel) => ChangeSetSourceServiceClient(
                      channel,
                    ).snapshotUncommitted(),
                  );
              return (reverse ? value.staged : value.unstaged).files
                  .singleWhere((file) => file.relativePath == path);
            }

            final original = await snapshot(fixture.additionalSession);
            final other = await snapshot(sibling);
            expect(original.changeKind, deletion ? 'deleted' : 'added');
            expect(original.reviewRevision, isNull);
            expect(original.fileReviewRevision, isNotNull);
            expect(other.fileReviewRevision, isNotNull);
            expect(
              other.fileReviewRevision,
              isNot(original.fileReviewRevision),
            );
            Future<void> invoke(ChangedFile file) =>
                invokeEnvironmentCapabilityWithBufferedProcess(
                  selection: approval,
                  backends: fixture.backends,
                  serviceId: reviewApprovalHandlerServiceId,
                  invoke: (channel) {
                    final client = ReviewApprovalHandlerServiceClient(channel);
                    final selection = ReviewFileSelection(
                      relativePath: path,
                      expectedRevision: file.fileReviewRevision!,
                    );
                    return reverse
                        ? client.unapproveFile(selection)
                        : client.approveFile(selection);
                  },
                );
            final unchanged = await fixture.reviewState();
            await expectLater(
              invoke(original),
              throwsA(
                isA<ReviewApprovalFailure>().having(
                  (error) => error.code,
                  'code',
                  'stale_selection',
                ),
              ),
            );
            expect(await fixture.reviewState(), unchanged);
            expect(fixture.indexWrites, hasLength(reverse ? 1 : 0));
            await invoke(other);
            if (deletion) {
              await fixture.expectDeletedFileIndex(
                before,
                path,
                content,
                '100644',
                approved: !reverse,
              );
            } else {
              await fixture.expectNewFileIndex(
                before,
                path,
                content,
                approved: !reverse,
              );
            }
            expect(fixture.indexWrites, hasLength(reverse ? 2 : 1));
          }
        });
        expect(tester.takeException(), isNull);
      },
      skip: !Platform.isLinux,
    );
  }

  for (final (scope, clean) in _scopes) {
    testWithFixture(
      '$scope clean Environment is distinct from unavailable and Git failure',
      (tester) async {
        await mount(tester);
        await _visible(tester, 'No unstaged changes');
        if (scope != 'Unstaged changes') {
          await _selectScope(tester, scope);
        }
        await _visible(tester, clean);
        final marker = File('${fixture.additionalWorktree.path}/.git');
        final markerText = (await tester.runAsync(marker.readAsString))!;
        for (final damage in [
          'corrupt marker',
          'missing marker',
          'foreign marker',
          'nested repository',
        ]) {
          await tester.runAsync(() async {
            switch (damage) {
              case 'corrupt marker':
                await marker.writeAsString('invalid gitfile\n');
              case 'missing marker':
                // The linked checkout is under the original source repository.
                // Its ancestor must not become replacement inspection authority.
                await marker.delete();
              case 'foreign marker':
                await marker.writeAsString(
                  await File(
                    '${fixture.worktree(fixture.primary).path}/.git',
                  ).readAsString(),
                );
              case 'nested repository':
                await _git(fixture.additionalRoot, ['init']);
            }
          });
          _refresh(tester);
          await _visible(tester, 'Unable to load');
          expect(find.textContaining(clean), findsNothing, reason: damage);
          await tester.runAsync(() async {
            if (damage == 'nested repository') {
              await Directory(
                '${fixture.additionalRoot.path}/.git',
              ).delete(recursive: true);
            } else {
              await marker.writeAsString(markerText);
            }
          });
          await tester.runAsync(
            () => tester.tap(find.widgetWithText(TextButton, 'Retry')),
          );
          await _visible(tester, clean);
        }
        await tester.runAsync(
          () => fixture.backends.backends.single.retireProvider(
            fixture.capabilities.resolve(_changes),
          ),
        );
        _refresh(tester);
        await _visible(tester, 'Diff unavailable for this Environment.');
        expect(find.textContaining(clean), findsNothing);
        expect(
          fixture.capabilities.providersFor(environmentProviderCapability),
          hasLength(1),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      skip: !Platform.isLinux,
    );
  }

  for (final (scope, clean) in _scopes) {
    for (final departure in ['navigation', 'provider retirement']) {
      testWithFixture(
        '$departure fences a pending actual Git $scope snapshot',
        (tester) async {
          await mount(tester);
          await _visible(tester, 'No unstaged changes');
          if (scope != 'Unstaged changes') {
            await _selectScope(tester, scope);
            await _visible(tester, clean);
          }
          expect(
            fixture.environmentRuntime.currentMaterialization(
              fixture.additional.id,
            ),
            isNotNull,
          );
          await tester.runAsync(() async {
            await fixture.write(
              'a modified.txt',
              'Old Session pending content\n',
            );
            if (scope == 'Task / Branch') {
              await _git(fixture.additionalRoot, ['add', 'a modified.txt']);
              await _git(fixture.additionalRoot, [
                'commit',
                '-m',
                'Pending Task snapshot commit',
              ]);
            }
            fixture.holdNextProcess = true;
          });
          final staleRefresh = _refreshCallback(tester);
          _refresh(tester);
          // This checkpoint is reached inside Git's actual snapshot operation, after
          // canonical materialization, contextual admission, and authority lookup.
          await _waitFor(tester, () => fixture.processArrived.isCompleted);
          final admitted = fixture.processes
              .where(
                (request) =>
                    request['environmentId'] == fixture.additional.id.value,
              )
              .length;
          if (departure == 'navigation') {
            await fixture.navigate(
              tester,
              fixture.additionalSession,
              fixture.primarySession,
            );
            await showHiddenDiff(tester, fixture.extensions);
          } else {
            await tester.runAsync(
              () => fixture.backends.backends.single.retireProvider(
                fixture.capabilities.resolve(_changes),
              ),
            );
          }
          await tester.runAsync(fixture.releaseGate);
          if (departure == 'navigation') {
            await _visible(tester, 'No unstaged changes');
            staleRefresh();
          } else {
            await _visible(tester, 'Unable to load');
            _refresh(tester);
            await _visible(tester, 'unavailable');
            final materialized = fixture.environmentRuntime
                .currentMaterialization(fixture.additional.id)!;
            final read = await tester.runAsync(
              () => materialized.provider.readFile(
                fixture.additional.id,
                'a modified.txt',
              ),
            );
            expect(read!.text, 'Old Session pending content\n');
          }
          await tester.pumpAndSettle();
          expect(
            find.textContaining('Old Session pending content'),
            findsNothing,
          );
          expect(
            fixture.processes.where(
              (request) =>
                  request['environmentId'] == fixture.additional.id.value,
            ),
            hasLength(admitted),
            reason:
                'Departure cannot admit another command for the old snapshot.',
          );
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
        skip: !Platform.isLinux,
      );
    }
  }
}

String _compactFeedback(int count) =>
    'Review feedback \u00b7 $count ${count == 1 ? 'comment' : 'comments'}';

Finder _inspectionCard(InspectionCard card) => find.byWidgetPredicate(
  (widget) => widget is InspectionHost && identical(widget.card.id, card.id),
);

Future<void> _inspectionControl(
  WidgetTester tester,
  InspectionCard card,
  String tooltip,
) async {
  final control = find.descendant(
    of: _inspectionCard(card),
    matching: find.byTooltip(tooltip),
  );
  await tester.ensureVisible(control);
  await tester.tap(control);
  await tester.pump();
}

Future<InspectionCard> _inspectFeedback(
  WidgetTester tester,
  _Fixture fixture,
  PreparedReviewSubmission review,
  List<PendingReviewComment> comments,
) async {
  final rows = fixture.chatRows();
  final probe = fixture.storageProbes[_chatPlugin]!;
  final callsBefore = probe.calls.length;
  final feedback = (await tester.runAsync(
    () => fixture.feedbackClient.readAcceptedFeedback(
      fixture.additionalSession.id.value,
      review.occurrenceId!,
    ),
  ))!;
  expect(feedback.sessionId, fixture.additionalSession.id.value);
  expect(feedback.occurrenceId, review.occurrenceId);
  expect(feedback.submissionId, review.submissionId);
  expect(feedback.kind, ChatFeedbackKind.codeReview);
  expect(feedback.runId, review.runId);
  expect(feedback.comments, hasLength(comments.length));
  final beforeOpen = probe.calls.length;
  final inspect = find.widgetWithText(TextButton, 'Inspect');
  await tester.ensureVisible(inspect);
  await tester.runAsync(() => tester.tap(inspect));
  await tester.pump();
  final card = fixture.inspection.cards.first;
  final target = card.target as SessionContentInspectionTarget;
  expect(target.sessionId, fixture.additionalSession.id);
  expect(target.kind.value, chatFeedbackInspectionKind);
  expect(target.occurrenceId.value, review.occurrenceId);
  expect(card.content!.session, same(fixture.additionalSession));
  expect(card.content!.isActive, isTrue);
  final host = _inspectionCard(card);
  Finder text(String value) =>
      find.descendant(of: host, matching: find.text(value));
  await _waitFor(tester, () => text('Review feedback').evaluate().isNotEmpty);
  for (final value in [
    'Session: ${feedback.sessionId}',
    'Occurrence: ${feedback.occurrenceId}',
    'Submission: ${feedback.submissionId}',
    'Kind: codeReview',
    'Run: ${feedback.runId ?? 'Not associated'}',
    'Historical locations and excerpts captured when this feedback was '
        'accepted. They may no longer match the current source.',
  ]) {
    expect(text(value), findsOneWidget);
  }
  double? previousY;
  for (var index = 0; index < comments.length; index++) {
    final expected = comments[index];
    final actual = feedback.comments[index];
    final anchor = expected.anchor;
    expect(
      [
        actual.id,
        actual.version,
        actual.sequence,
        actual.text,
        actual.anchor.environmentId,
        actual.anchor.relativePath,
        actual.anchor.layer.name,
        actual.anchor.side.name,
        actual.anchor.startLine,
        actual.anchor.endLine,
        actual.anchor.comparisonIdentity,
        actual.anchor.sourceExcerpt,
        actual.anchor.hunkIndex,
        actual.anchor.lineIndex,
      ],
      [
        expected.id,
        expected.version,
        expected.sequence,
        expected.text,
        anchor.environmentId,
        anchor.relativePath,
        anchor.layer.name,
        anchor.side.name,
        anchor.startLine,
        anchor.endLine,
        anchor.comparisonIdentity,
        anchor.sourceExcerpt,
        anchor.hunkIndex,
        anchor.lineIndex,
      ],
    );
    for (final value in [
      'Comment: ${expected.id}',
      'Version: ${expected.version}; sequence: ${expected.sequence}',
      'Comment text: ${inspectionDisplayText(expected.text)}',
      'Environment: ${anchor.environmentId}',
      'Path: ${inspectionDisplayText(anchor.relativePath)}',
      'Layer: ${anchor.layer.name}; side: ${anchor.side.name}',
      'Lines: ${anchor.startLine}-${anchor.endLine} (inclusive)',
      'Comparison: ${inspectionDisplayText(anchor.comparisonIdentity)}',
      'Hunk index: ${anchor.hunkIndex}; line index: ${anchor.lineIndex} (zero-based)',
      'Source excerpt: ${inspectionDisplayText(anchor.sourceExcerpt)}',
    ]) {
      expect(text(value), findsWidgets);
    }
    final y = tester.getTopLeft(text('Comment: ${expected.id}')).dy;
    if (previousY != null) expect(y, greaterThan(previousY));
    previousY = y;
  }
  expect(
    find.descendant(of: host, matching: find.byType(TextField)),
    findsNothing,
  );
  expect(
    find.descendant(of: host, matching: find.byType(TextButton)),
    findsNothing,
  );
  expect(
    tester.widget<InspectionHost>(host).activity,
    isNull,
    reason: 'Accepted feedback is Session content, not Run activity.',
  );
  expect(
    probe.calls.skip(callsBefore),
    isNot(contains(projectStorageServiceTransactionForSessionId)),
  );
  expect(
    probe.calls.skip(callsBefore),
    isNot(contains(projectStorageServiceEnsureSchemaForSessionId)),
  );
  expect(
    probe.calls.skip(beforeOpen),
    contains(projectStorageServiceQueryForSessionId),
    reason: 'The compiled renderer retrieves through its dedicated service.',
  );
  expect(fixture.chatRows(), rows);
  return card;
}

final class _Fixture {
  _Fixture(
    this.root,
    this.launcher,
    this.host,
    this.project,
    this.task,
    this.primary,
    this.additional, {
    this.feedback = false,
  }) {
    runtime = feedback ? AdeleRuntime() : null;
    capabilities = runtime?.registry ?? CapabilityRegistry();
    extensions = runtime?.extensions ?? ExtensionRegistry();
    store = runtime?.store ?? InMemoryProductStore();
    lifecycle =
        runtime?.lifecycle ??
        ProductLifecycleCoordinator(
          store: store,
          registry: capabilities,
          extensions: extensions,
          ids: MonotonicProductIdSource(),
          providerForBinding: (binding) => GeneratedEnvironmentProvider(
            providerId: binding.provider.id,
            service: EnvironmentProviderServiceClient(
              _EnvironmentChannel(binding.requestChannel, this),
            ),
          ),
        );
    environmentRuntime = lifecycle.environmentRuntime;
    backends = ApplicationPluginBootstrap(
      capabilities,
      extensions,
      createInfrastructureServices: (connection) {
        final services = projectStorageServices(lifecycle, connection);
        final probe = GatedProjectStorage(services[projectStorageServiceId]!);
        storageProbes[connection.pluginId] = probe;
        return {projectStorageServiceId: probe};
      },
    );
    backends.configureSettingsLoader(
      (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
    );
    if (runtime != null) executionFixture.register(runtime!);
    mainContent = PreparedMainContentHost(
      environmentRuntime: environmentRuntime,
      inspectSessionContent: (session, kind, occurrenceId) =>
          inspection.inspectContent(
            session: session,
            kind: kind,
            occurrenceId: occurrenceId,
            extensions: extensions,
          ),
    );
    frontends = ApplicationFrontendBootstrap(
      extensions: extensions,
      backends: backends,
      sessionServices: PreparedSessionServices(
        extensions: extensions,
        backends: backends,
        lifecycle: lifecycle,
        controllerForSession: controllerFor,
        lookupControllerForSession: (session) => controllers[session.id],
        inspectActivity: inspectActivity,
        isCurrent: (session) =>
            identical(currentSession, session) &&
            identical(store.session(session.id), session),
      ),
      mainContentHost: mainContent,
      loadSettings: (catalog) => PreparedSettingsSnapshot.load(
        catalog,
        roots: PlatformStorageRoots(
          operatingSystem: Platform.operatingSystem,
          configurationRoot: '${root.path}/config',
          localStateRoot: '${root.path}/state',
          localDataRoot: '${root.path}/data',
          cacheRoot: '${root.path}/cache',
        ),
      ),
    );
  }

  static Future<_Fixture> create({
    required Directory installations,
    required File host,
    required String aotRuntime,
    Future<void> Function(Directory source)? initializeSource,
    bool feedback = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('adele-diff-case-');
    final repository = await Directory('${root.path}/repository').create();
    final source = await Directory('${repository.path}/nested source').create();
    for (final entry in {
      'a modified.txt': 'context before\nOriginal text\ncontext after\n',
      _reviewPath: _reviewContent(),
      _fileReviewPath: _fileReviewContent(),
      if (Platform.isLinux) _punctuatedPath: 'Tracked source baseline\n',
      'c deleted.txt': 'Deleted baseline\n',
      'd staged.txt': 'Staged baseline\n',
      'e reversal.txt': 'Original layer\n',
      'g baseline.txt': 'Primary establishment baseline\n',
      '.gitignore': '*.tmp\n',
    }.entries) {
      await File('${source.path}/${entry.key}').writeAsString(entry.value);
    }
    await File(
      '${repository.path}/outside.txt',
    ).writeAsString('Outside baseline\n');
    await initializeSource?.call(source);
    await _git(repository, [
      'init',
      '--object-format=sha1',
      '--initial-branch=main',
    ]);
    await _git(repository, ['add', '.']);
    await _git(repository, ['commit', '-m', 'Diff integration baseline']);
    final capabilities = CapabilityRegistry();
    final extensions = ExtensionRegistry();
    late ApplicationPluginBootstrap backends;
    final lifecycle = ProductLifecycleCoordinator.generated(
      store: InMemoryProductStore(),
      registry: capabilities,
      extensions: extensions,
      captureEstablishmentOwner: (binding) {
        final owner = backends.backendForProvider(binding)!;
        return EnvironmentEstablishmentOwner(
          pluginId: PluginId(owner.connection!.pluginId),
          validate: () => owner.validateProviderOwnership(binding),
        );
      },
    );
    backends = ApplicationPluginBootstrap(
      capabilities,
      extensions,
      createInfrastructureServices: (connection) =>
          projectStorageServices(lifecycle, connection),
    );
    final projectProvider = _projectProvider(capabilities);
    late Project project;
    late TaskCreationResult created;
    late Environment additional;
    try {
      await backends.start(
        installationRoot: installations.path,
        dartaotruntimeExecutable: aotRuntime,
        hostArtifactPath: host.path,
        startupArguments: const {},
      );
      expect(
        backends.backends.single.state,
        InstalledBackendState.active,
        reason: '${backends.backends.single.failure}',
      );
      project = await lifecycle.openProject(
        sourceLocation: source.uri,
        provider: lifecycle.resolveProjectProvider(projectProvider.providerId),
      );
      created = await lifecycle.createTask(
        projectId: project.id,
        title: 'Real Diff Task',
      );
      // Establish the nonprimary Environment from a genuinely newer source
      // commit. Both the lifecycle state and actual returned SQL plan are retained.
      await File(
        '${source.path}/g baseline.txt',
      ).writeAsString('Additional establishment baseline\n');
      await _git(source, ['add', 'g baseline.txt']);
      await _git(source, ['commit', '-m', 'Additional Environment baseline']);
      final binding = capabilities.resolve(environmentProviderCapability);
      final owner = backends.backendForProvider(binding)!;
      owner.validateProviderOwnership(binding);
      final provider = GeneratedEnvironmentProvider(
        providerId: binding.provider.id,
        service: EnvironmentProviderServiceClient(binding.requestChannel),
      );
      final value = Environment(
        id: EnvironmentId('additional-diff'),
        taskId: created.task.id,
        role: EnvironmentRole.additional,
        providerId: binding.provider.id,
        providerState: null,
      );
      final established = await provider.establish(
        LocalEnvironment(project: project, task: created.task, value: value),
      );
      additional = Environment(
        id: value.id,
        taskId: value.taskId,
        role: value.role,
        providerId: value.providerId,
        providerState: established.providerState,
      );
      final database = lifecycle.databaseForEnvironment(
        created.environment.id,
      )!;
      final initial = established.initialState!;
      owner.validateProviderOwnership(binding);
      if (initial.schema case final schema?) {
        database.ensurePluginSchema(owner.connection!.pluginId, [
          schema,
        ], definitionsOnly: true);
      }
      // Additional creation has no public lifecycle API. Trusted fixture setup
      // retains its core row and the provider's required inserts in one commit.
      database.executePluginTransaction([
        RelationalStatement(
          sql:
              'INSERT INTO adele_product_environments '
              '(id, task_id, role, provider_id, provider_state_json) '
              'VALUES (:id, :task, :role, :provider, :state)',
          parameters: {
            ':id': additional.id.value,
            ':task': additional.taskId.value,
            ':role': additional.role.name,
            ':provider': additional.providerId.value,
            ':state': jsonEncode(additional.providerState),
          },
          expectedRows: 1,
        ),
        for (final insert in initial.inserts) insert.toRelationalStatement(),
      ]);
      expect(database.loadProductGraph().sessions, isEmpty);
      expect(
        database.queryPluginRows(
          'SELECT environment_id FROM adele_git_task_anchors',
          const {},
        ),
        hasLength(2),
      );
      for (final (id, environment) in [
        ('additional-session', additional),
        ('additional-peer-session', additional),
        ('primary-session', created.environment),
      ]) {
        expect(environment.providerState!['schemaVersion'], 2);
        expect(environment.providerState, isNot(contains('baselineCommit')));
        database.insertSessionWithAuthority(
          Session(
            id: SessionId(id),
            taskId: created.task.id,
            strategyId: feedback
                ? chatStrategyId
                : OrchestrationStrategyId('test.uninstalled-strategy'),
          ),
          environment.id,
        );
      }
    } finally {
      await backends.close();
      await lifecycle.close();
      await projectProvider.close();
    }
    final fixture = _Fixture(
      root,
      aotRuntime,
      host,
      project,
      created.task,
      created.environment,
      additional,
      feedback: feedback,
    );
    // The gated storage fixture hosts Chat separately. No installations are
    // expected from the Session controller's own application bootstrap.
    if (feedback) {
      final plugins = fixture.runtime!.plugins;
      plugins.configureSettingsLoader(
        (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
      );
      await plugins.start(installationRoot: '');
    }
    await fixture._restoreProject();
    return fixture;
  }

  Future<void> _restoreProject() async {
    final reopenedProvider = _projectProvider(capabilities);
    try {
      final reopened = await lifecycle.openProject(
        sourceLocation: project.sourceLocation,
        provider: lifecycle.resolveProjectProvider(reopenedProvider.providerId),
      );
      expect(reopened.id, project.id);
      additionalSession = store.session(SessionId('additional-session'))!;
      primarySession = store.session(SessionId('primary-session'))!;
      expect(baseline(additional), isNot(baseline(primary)));
      for (final environment in [primary, additional]) {
        expect(
          environmentRuntime.currentMaterialization(environment.id),
          isNull,
        );
      }
    } finally {
      await reopenedProvider.close();
    }
  }

  final Directory root;
  final String launcher;
  final File host;
  final Project project;
  final Task task;
  final Environment primary;
  final Environment additional;
  final bool feedback;
  late final AdeleRuntime? runtime;
  late final CapabilityRegistry capabilities;
  late final ExtensionRegistry extensions;
  late final InMemoryProductStore store;
  final executionFixture = ReviewExecutionFixture();
  final controllers = <SessionId, SessionExecutionController>{};
  final inspection = WindowInspection();
  final storageProbes = <String, GatedProjectStorage>{};
  late final ProductLifecycleCoordinator lifecycle;
  late final Session additionalSession;
  late final Session primarySession;
  Session? currentSession;
  late final EnvironmentRuntime environmentRuntime;
  late final ApplicationPluginBootstrap backends;
  late final PreparedMainContentHost mainContent;
  late final ApplicationFrontendBootstrap frontends;
  final reads = <(String, String)>[];
  bool holdNextRead = false;
  final readArrived = Completer<void>();
  final readRelease = Completer<void>();
  bool holdNextProcess = false;
  bool holdNextIndexWrite = false;
  final processArrived = Completer<void>();
  final processRelease = Completer<void>();
  final processes = <Map<String, Object?>>[];

  List<Map<String, Object?>> get indexWrites =>
      processes.where(_isIndexWrite).toList();

  SessionExecutionController controllerFor(
    Session session,
    ResolvedOrchestrationStrategy? strategy,
  ) {
    if (runtime == null) {
      throw StateError('Diff comments must not acquire execution.');
    }
    return controllers.putIfAbsent(
      session.id,
      () => SessionExecutionController(
        runtime: runtime!,
        session: session,
        strategy: strategy,
        directModel: RunModelPreference(
          providerId: ReviewExecutionFixture.providerId,
          modelId: ReviewExecutionFixture.model,
        ),
      ),
    );
  }

  PluginBackendConnection connectionFor(String pluginId) => backends.backends
      .singleWhere(
        (backend) => backend.installation.metadata.id.value == pluginId,
      )
      .connection!;

  ChatSessionServiceClient get chatClient {
    final connection = connectionFor(_chatPlugin);
    return ChatSessionServiceClient(
      connection.channelFor(
        connection.defaultConfigurationContext,
        chatSessionServiceId,
      ),
    );
  }

  ChatFeedbackInspectionServiceClient get feedbackClient {
    final connection = connectionFor(_chatPlugin);
    return ChatFeedbackInspectionServiceClient(
      connection.channelFor(
        connection.defaultConfigurationContext,
        chatFeedbackInspectionServiceId,
      ),
    );
  }

  Map<String, Object?> chatRows() => {
    for (final table in [
      'adele_chat_sessions',
      'adele_chat_entries',
      'adele_chat_feedback_submissions',
    ])
      table: [
        for (final row
            in lifecycle
                .databaseForSession(additionalSession.id)!
                .queryPluginRows(
                  'SELECT * FROM $table ORDER BY 1, 2',
                  const {},
                ))
          row.values,
      ],
  };

  List<Map<String, Object?>> feedbackRows() => [
    for (final row
        in lifecycle
            .databaseForSession(additionalSession.id)!
            .queryPluginRows(
              'SELECT * FROM adele_chat_feedback_submissions ORDER BY session_id, submission_id',
              const {},
            ))
      row.values,
  ];

  ReviewDraftServiceClient get draftClient {
    final connection = backends.backends
        .singleWhere(
          (backend) => backend.installation.metadata.id.value == _diffPlugin,
        )
        .connection!;
    return ReviewDraftServiceClient(
      connection.channelFor(
        connection.defaultConfigurationContext,
        reviewDraftServiceId,
      ),
    );
  }

  List<Map<String, Object?>> commentRows() => [
    for (final row
        in lifecycle
            .databaseForSession(additionalSession.id)!
            .queryPluginRows(
              'SELECT * FROM adele_diff_review_comments ORDER BY session_id, sequence',
              const {},
            ))
      row.values,
  ];

  Map<String, Object?> coreRows() => {
    for (final table in [
      'adele_product_projects',
      'adele_product_tasks',
      'adele_product_environments',
      'adele_product_sessions',
      'adele_product_session_environment_authority',
      'adele_product_runs',
    ])
      table: [
        for (final row
            in lifecycle
                .databaseForSession(additionalSession.id)!
                .queryPluginRows('SELECT * FROM $table ORDER BY 1', const {}))
          row.values,
      ],
  };

  Future<TaskChangeSetSnapshot> taskSnapshot() async {
    final selection = await CapturedEnvironmentCapabilities(
      environmentRuntime: environmentRuntime,
      backends: backends,
      session: additionalSession,
    ).resolve(_changes);
    return invokeEnvironmentCapabilityWithBufferedProcess(
      selection: selection,
      backends: backends,
      serviceId: changeSetSourceServiceId,
      invoke: (channel) =>
          ChangeSetSourceServiceClient(channel).snapshotTaskChanges(),
    );
  }

  Future<_Fixture> reopen() async {
    inspection.dispose();
    await frontends.close();
    await _closeExecution();
    await backends.close();
    await lifecycle.close();
    final fresh = _Fixture(
      root,
      launcher,
      host,
      project,
      task,
      primary,
      additional,
      feedback: feedback,
    );
    await fresh._restoreProject();
    return fresh;
  }

  Future<Map<String, String>> snapshotState() async {
    final result = <String, String>{};
    for (final environment in [additional, primary]) {
      final root = worktree(environment);
      final prefix = environment.id.value;
      result['$prefix/head'] = await _git(root, ['rev-parse', 'HEAD']);
      result['$prefix/refs'] = await _git(root, ['show-ref']);
      result['$prefix/baseline'] = baseline(environment);
      final index = File(
        (await _git(root, [
          'rev-parse',
          '--path-format=absolute',
          '--git-path',
          'index',
        ])).trim(),
      );
      result['$prefix/index'] = (await sha256.bind(index.openRead()).single)
          .toString();
      await for (final entry in root.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entry is! File) continue;
        final path = entry.path.substring(root.path.length + 1);
        result['$prefix/working/$path'] =
            (await sha256.bind(entry.openRead()).single).toString();
      }
    }
    return result;
  }

  Future<Map<String, Map<String, Object?>>> reviewState() async {
    final result = <String, Map<String, Object?>>{};
    for (final environment in [additional, primary]) {
      final root = worktree(environment);
      final workingBytes = <String, String>{};
      final workingHashes = <String, String>{};
      await for (final entry in root.list(
        recursive: true,
        followLinks: false,
      )) {
        final path = entry.path.substring(root.path.length + 1);
        if (path == '.git' || path.startsWith('.git/') || entry is! File) {
          continue;
        }
        final bytes = await entry.readAsBytes();
        workingBytes[path] = base64Encode(bytes);
        workingHashes[path] = sha256.convert(bytes).toString();
      }
      result[environment.id.value] = {
        'head': await _git(root, ['rev-parse', 'HEAD']),
        'branch': await _git(root, ['symbolic-ref', 'HEAD']),
        'refs': await _git(root, ['show-ref']),
        'baseline': baseline(environment),
        'providerState': environment.providerState,
        'index': await _git(root, ['ls-files', '--stage', '-z']),
        'workingBytes': workingBytes,
        'workingHashes': workingHashes,
      };
    }
    return result;
  }

  Future<void> expectReviewIndex(
    Map<String, Map<String, Object?>> before, {
    bool first = false,
    String path = _reviewPath,
    String? originalContent,
    String? expectedContent,
  }) async {
    final content = expectedContent ?? _reviewContent(first: first);
    final original = _blobOid(originalContent ?? _reviewContent());
    final expected = _blobOid(content);
    expect(expected, matches(RegExp(r'^[0-9a-f]{40}$')));
    final suffix = ' 0\tnested source/$path\u0000';
    final index = before[additional.id.value]!['index']! as String;
    expect(index, contains('$original$suffix'));
    expect(await reviewState(), {
      ...before,
      additional.id.value: {
        ...before[additional.id.value]!,
        'index': index.replaceFirst('$original$suffix', '$expected$suffix'),
      },
    });
    expect(await _git(additionalRoot, ['cat-file', 'blob', expected]), content);
    expect(
      (await _git(additionalRoot, [
        'rev-parse',
        ':nested source/$path',
      ])).trim(),
      expected,
    );
  }

  Future<void> expectLayerReviewIndex(
    Map<String, Map<String, Object?>> before,
    Map<String, String?> contents,
  ) async {
    final index = before[additional.id.value]!['index']! as String;
    final entries = index
        .split('\u0000')
        .where((entry) => entry.isNotEmpty)
        .toList();
    for (final entry in contents.entries) {
      final suffix = '\tnested source/${entry.key}';
      entries.removeWhere((record) => record.endsWith(suffix));
      if (entry.value case final content?) {
        final oid = _blobOid(content);
        entries.add('100644 $oid 0$suffix');
        expect(
          await _git(additionalRoot, ['show', ':nested source/${entry.key}']),
          content,
        );
        expect(await _git(additionalRoot, ['cat-file', 'blob', oid]), content);
      }
    }
    final current = await reviewState();
    expect(
      (current[additional.id.value]!['index']! as String)
          .split('\u0000')
          .where((entry) => entry.isNotEmpty),
      unorderedEquals(entries),
    );
    expect({
      ...current,
      additional.id.value: {...current[additional.id.value]!, 'index': index},
    }, before);
  }

  Future<void> expectNewFileIndex(
    Map<String, Map<String, Object?>> before,
    String path,
    String content, {
    required bool approved,
  }) async {
    final repositoryPath = 'nested source/$path';
    final suffix = '\t$repositoryPath';
    final originalIndex = before[additional.id.value]!['index']! as String;
    expect(
      originalIndex.split('\u0000').where((entry) => entry.endsWith(suffix)),
      isEmpty,
    );
    final current = await reviewState();
    final entries = (current[additional.id.value]!['index']! as String)
        .split('\u0000')
        .where((entry) => entry.isNotEmpty)
        .toList();
    final selected = entries.where((entry) => entry.endsWith(suffix));
    final oid = _blobOid(content);
    expect(selected, approved ? ['100644 $oid 0$suffix'] : isEmpty);
    // Removing exactly the selected membership must recover every original entry,
    // including unrelated paths outside the selected source and the primary index.
    expect({
      ...current,
      additional.id.value: {
        ...current[additional.id.value]!,
        'index': entries
            .where((entry) => !entry.endsWith(suffix))
            .map((entry) => '$entry\u0000')
            .join(),
      },
    }, before);
    expect(
      await _git(additionalRoot, [
        'status',
        '--porcelain=v1',
        '-z',
        '--',
        path,
      ]),
      '${approved ? 'A ' : '??'} $repositoryPath\u0000',
    );
    expect(await file(path).readAsBytes(), utf8.encode(content));
    if (approved) {
      expect(await _git(additionalRoot, ['cat-file', 'blob', oid]), content);
    }
  }

  Future<void> expectDeletedFileIndex(
    Map<String, Map<String, Object?>> before,
    String path,
    String content,
    String mode, {
    required bool approved,
  }) async {
    final repositoryPath = 'nested source/$path';
    final oid = _blobOid(content);
    final entry = '$mode $oid 0\t$repositoryPath\u0000';
    final originalIndex = before[additional.id.value]!['index']! as String;
    expect(
      originalIndex.split('\u0000'),
      contains(entry.substring(0, entry.length - 1)),
    );
    expect(await reviewState(), {
      ...before,
      additional.id.value: {
        ...before[additional.id.value]!,
        'index': approved
            ? originalIndex.replaceFirst(entry, '')
            : originalIndex,
      },
    });
    expect(
      await _git(additionalWorktree, [
        'ls-tree',
        '-z',
        'HEAD',
        '--',
        repositoryPath,
      ]),
      '$mode blob $oid\t$repositoryPath\u0000',
    );
    expect(
      await _git(additionalWorktree, [
        'ls-files',
        '--stage',
        '-z',
        '--',
        repositoryPath,
      ]),
      approved ? '' : entry,
    );
    expect(
      await _git(additionalRoot, [
        'status',
        '--porcelain=v1',
        '-z',
        '--',
        path,
      ]),
      '${approved ? 'D ' : ' D'} $repositoryPath\u0000',
    );
    expect(await _git(additionalRoot, ['cat-file', 'blob', oid]), content);
    if (!approved) {
      expect(await _git(additionalRoot, ['show', ':$repositoryPath']), content);
    }
    expect(
      await FileSystemEntity.type(file(path).path, followLinks: false),
      FileSystemEntityType.notFound,
    );
  }

  String baseline(Environment environment) =>
      lifecycle
              .databaseForEnvironment(environment.id)!
              .queryPluginRows(
                'SELECT baseline_commit FROM adele_git_task_anchors WHERE environment_id=:id',
                {':id': environment.id.value},
              )
              .single
              .values['baseline_commit']!
          as String;

  Directory worktree(Environment environment) => Directory.fromUri(
    project.sourceLocation.resolve(
      '${environment.providerState!['worktreeRelativePath']}/',
    ),
  );
  Directory sourceRoot(Environment environment) => Directory(
    '${worktree(environment).path}/${environment.providerState!['sourceRelativePath']}',
  );
  Directory get additionalWorktree => worktree(additional);
  Directory get additionalRoot => sourceRoot(additional);
  Directory get primaryRoot => sourceRoot(primary);
  File file(String path) => File('${additionalRoot.path}/$path');
  Future<void> write(String path, String text) async =>
      file(path).writeAsString(text);
  Future<List<String>> fingerprint() async => [
    await _git(additionalWorktree, ['status', '--porcelain=v1', '-z']),
    await _git(additionalWorktree, ['diff', '--cached', '--binary']),
    await _git(additionalWorktree, ['diff', '--binary']),
    await _git(additionalWorktree, ['rev-parse', 'HEAD']),
    await file('b new + [file].txt').readAsString(),
  ];

  Future<void> start(
    Directory catalog, {
    String? expectedBackendFailure,
  }) async {
    await backends.start(
      installationRoot: catalog.path,
      dartaotruntimeExecutable: launcher,
      hostArtifactPath: host.path,
      startupArguments: const {},
    );
    expect(backends.state, ApplicationPluginState.ready);
    expect(backends.failure, isNull);
    expect(backends.catalog!.issues, isEmpty);
    if (expectedBackendFailure != null) {
      expect(
        backends.backends.where(
          (backend) =>
              backend.installation.metadata.id.value == expectedBackendFailure,
        ),
        hasLength(1),
      );
    }
    for (final backend in backends.backends) {
      expect(
        backend.state,
        backend.installation.metadata.id.value == expectedBackendFailure
            ? InstalledBackendState.failed
            : InstalledBackendState.active,
        reason: '${backend.failure}',
      );
    }
    await frontends.start(backends.catalog!);
    for (final generation in frontends.generations) {
      expect(
        generation.state,
        InstalledFrontendState.active,
        reason: '${generation.failure}',
      );
    }
  }

  Widget widget(Session session) {
    expect(store.session(session.id), same(session));
    currentSession = session;
    inspection.presentSession(session);
    final content = MainContentHost(
      session: session,
      extensions: extensions,
      actionCoordinator: mainContent.actionCoordinator,
    );
    return MaterialApp(
      home: Scaffold(
        body: !feedback
            ? content
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: content),
                  Expanded(
                    child: SingleChildScrollView(
                      child: ListenableBuilder(
                        listenable: inspection,
                        builder: (_, _) => InspectionStackHost(
                          cards: inspection.cards,
                          cardBuilder: (_, card) => InspectionHost(
                            card: card,
                            activity: card.target is ActivityInspectionTarget
                                ? activityFor(
                                    card.target as ActivityInspectionTarget,
                                  )
                                : null,
                            heading: 'Review execution activity',
                            extensions: extensions,
                            onCollapse: () => inspection.collapse(card.id),
                            onExpand: () => inspection.expand(card.id),
                            onDismiss: () => inspection.dismiss(card.id),
                            onInspectOutput: (target) =>
                                inspectActivity(session, target),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  RunActivitySnapshot? activityFor(ActivityInspectionTarget target) =>
      controllers[target.sessionId]?.retainedActivityForRun(target.runId) ??
      lifecycle.runActivity(target.runId);

  bool inspectActivity(Session session, ActivityInspectionTarget target) {
    final activity = activityFor(target);
    if (activity == null) return false;
    return target is ModelOutputInspectionTarget
        ? inspection.inspectOutput(
            session: session,
            activity: activity,
            modelInvocationId: target.modelInvocationId,
            outputSequence: target.outputSequence,
          )
        : inspection.inspectActivity(
            session: session,
            activity: activity,
            modelInvocationId: target.modelInvocationId,
          );
  }

  Future<void> navigate(
    WidgetTester tester,
    Session previous,
    Session next,
  ) async {
    await tester.runAsync(() => frontends.prepareToDeactivate(previous));
    frontends.unbind(previous);
    await tester.runAsync(() => tester.pumpWidget(widget(next)));
    await tester.pump();
  }

  Future<void> releaseGate() async {
    if (!processRelease.isCompleted) processRelease.complete();
  }

  Future<void> close() async {
    if (!readRelease.isCompleted) readRelease.complete();
    await releaseGate();
    inspection.dispose();
    await frontends.close();
    await _closeExecution();
    await backends.close();
    await lifecycle.close();
    await root.delete(recursive: true);
  }

  Future<void> _closeExecution() async {
    if (!feedback) return;
    executionFixture.release();
    for (final controller in controllers.values) {
      await controller.close();
    }
    await executionFixture.close();
    await runtime!.plugins.close();
  }
}

final class _EnvironmentChannel implements AdeleRequestChannel {
  const _EnvironmentChannel(this.delegate, this.fixture);

  final AdeleRequestChannel delegate;
  final _Fixture fixture;

  @override
  Future<Object?> request(String method, Map<String, Object?> payload) async {
    if (method == environmentProviderServiceRunBufferedProcessId) {
      fixture.processes.add(Map.of(payload));
      final indexWrite = fixture.holdNextIndexWrite && _isIndexWrite(payload);
      final held = fixture.holdNextProcess || indexWrite;
      fixture.holdNextProcess = false;
      if (indexWrite) fixture.holdNextIndexWrite = false;
      final result = await delegate.request(method, payload);
      if (held) {
        // Real stock Git executed the command. Gate only its unchanged response.
        fixture.processArrived.complete();
        await fixture.processRelease.future;
      }
      return result;
    }
    if (method != environmentProviderServiceReadFileId) {
      return delegate.request(method, payload);
    }
    fixture.reads.add((
      payload['environmentId']! as String,
      payload['relativePath']! as String,
    ));
    final held = fixture.holdNextRead;
    fixture.holdNextRead = false;
    final result = await delegate.request(method, payload);
    if (held) {
      // The real Git AOT read has completed. Hold only delivery of its unchanged
      // response to Source, not a fabricated provider result or a timed delay.
      fixture.readArrived.complete();
      await fixture.readRelease.future;
    }
    return result;
  }
}

// The pinned compiler caches TypeRefs by numeric library ID across Compiler
// instances. Match the portable-Git harness: each actual stock EVC is prepared
// in its own isolate, without changing its maintained sources or host bindings.
Future<void> _compileDiffFrontend(String root, String sdk, String output) =>
    Isolate.run(
      () => compileDiffViewerFrontend(
        repositoryRoot: Directory(root),
        sdkPath: sdk,
        artifact: File(output),
      ),
    );

Future<Uint8List> _compileSourceFrontend(String root) => Isolate.run(
  () => compileSourceEditorFrontend(repositoryRoot: Directory(root)),
);

Future<void> _compileChatFrontend(String root, String output) => Isolate.run(
  () => compileChatFrontend(
    repositoryRoot: Directory(root),
    artifact: File(output),
  ),
);

Future<void> _manifest(
  Directory directory,
  String id,
  Map<String, Object?> components,
) async {
  await File('${directory.path}/adele_plugin.installation.json').writeAsString(
    jsonEncode({
      'manifestVersion': 1,
      'metadata': {'id': id, 'version': '1.0.0', 'displayName': id},
      'components': components,
    }),
  );
}

Future<String> _git(
  Directory directory,
  List<String> arguments, {
  int exitCode = 0,
}) async {
  final result = await Process.run(
    'git',
    arguments,
    workingDirectory: directory.path,
    environment: {
      for (final entry in Platform.environment.entries)
        if (!entry.key.toUpperCase().startsWith('GIT_')) entry.key: entry.value,
      'GIT_CONFIG_NOSYSTEM': '1',
      'GIT_CONFIG_GLOBAL': '/dev/null',
      'GIT_AUTHOR_NAME': 'ADELE Test',
      'GIT_AUTHOR_EMAIL': 'test@example.invalid',
      'GIT_COMMITTER_NAME': 'ADELE Test',
      'GIT_COMMITTER_EMAIL': 'test@example.invalid',
      'GIT_TERMINAL_PROMPT': '0',
      'GIT_OPTIONAL_LOCKS': '0',
    },
    includeParentEnvironment: false,
  );
  expect(result.exitCode, exitCode, reason: '${result.stderr}');
  return result.stdout as String;
}

VoidCallback _refreshCallback(WidgetTester tester) => tester
    .widget<TextButton>(find.widgetWithText(TextButton, 'Refresh'))
    .onPressed!;
void _refresh(WidgetTester tester) => _refreshCallback(tester)();

String _reviewContent({bool first = false, bool second = false}) =>
    '${List.generate(30, (index) {
      if (index == 3 && first) return 'Selected first change';
      if (index == 24 && second) return 'Selected second change';
      return 'Selected line $index';
    }).join('\n')}\n';

String _fileReviewContent({
  bool committed = false,
  bool staged = false,
  bool changed = false,
}) => [
  for (var index = 0; index < 90; index++) ...[
    if (index == 32 && changed) ...[
      'Inserted first file line',
      'Inserted second file line',
    ],
    if (!changed || (index != 54 && index != 55))
      if (index == 3 && committed)
        'Committed file change'
      else if (index == 16 && staged)
        'Previously staged file change'
      else if (index == 76 && changed)
        'Final file replacement'
      else
        'File line $index',
  ],
  '',
].join('\n');

String _blobOid(String content) {
  final bytes = utf8.encode(content);
  return sha1.convert([
    ...utf8.encode('blob ${bytes.length}\u0000'),
    ...bytes,
  ]).toString();
}

bool _isIndexWrite(Map<String, Object?> payload) {
  final arguments = (payload['request']! as Map)['arguments']! as List;
  return arguments.contains('apply') &&
      arguments.contains('--cached') &&
      !arguments.contains('--check');
}

Finder _reviewAction(String label) => find.widgetWithText(TextButton, label);

Finder _commentEditor() => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.onSubmitted == null,
);

Future<void> _beginComment(WidgetTester tester, String line) async {
  final row = find
      .ancestor(of: find.textContaining(line), matching: find.byType(Row))
      .first;
  final action = find.descendant(of: row, matching: _reviewAction('Comment'));
  await _waitFor(
    tester,
    () =>
        action.evaluate().length == 1 &&
        tester.widget<TextButton>(action).onPressed != null,
  );
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await tester.pump();
  expect(_commentEditor(), findsOneWidget);
}

Future<void> _saveComment(WidgetTester tester, String text) async {
  await tester.enterText(_commentEditor(), text);
  await tester.pump();
  final save = _reviewAction('Save comment');
  expect(tester.widget<TextButton>(save).onPressed, isNotNull);
  await tester.ensureVisible(save);
  await tester.runAsync(() => tester.tap(save));
  await _waitFor(tester, () => _commentEditor().evaluate().isEmpty);
  await _visible(tester, text);
}

ReviewCommentAnchor _commentAnchor(
  Environment environment,
  ChangedFile file,
  ReviewComparisonLayer layer,
  String text,
  ReviewComparisonSide side,
) {
  for (var hunkIndex = 0; hunkIndex < file.hunks.length; hunkIndex++) {
    final hunk = file.hunks[hunkIndex];
    var oldLine = hunk.oldStart;
    var newLine = hunk.newStart;
    for (var lineIndex = 0; lineIndex < hunk.lines.length; lineIndex++) {
      final line = hunk.lines[lineIndex];
      if (line.text == text) {
        final number = side == ReviewComparisonSide.oldSide ? oldLine : newLine;
        return ReviewCommentAnchor(
          environmentId: environment.id.value,
          relativePath: file.relativePath,
          layer: layer,
          side: side,
          startLine: number,
          endLine: number,
          comparisonIdentity: file.commentComparisonIdentity!,
          sourceExcerpt: '${line.text}${line.noNewline ? '' : '\n'}',
          hunkIndex: hunkIndex,
          lineIndex: lineIndex,
        );
      }
      if (line.kind != 'addition') oldLine++;
      if (line.kind != 'deletion') newLine++;
    }
  }
  throw StateError('Missing captured source line: $text');
}

Map<String, Object?> _anchorFields(ReviewCommentAnchor anchor) => {
  'environment_id': anchor.environmentId,
  'relative_path': anchor.relativePath,
  'layer': anchor.layer.name,
  'side': anchor.side.name,
  'start_line': anchor.startLine,
  'end_line': anchor.endLine,
  'comparison_identity': anchor.comparisonIdentity,
  'source_excerpt': anchor.sourceExcerpt,
  'hunk_index': anchor.hunkIndex,
  'line_index': anchor.lineIndex,
};

Map<String, Object?> _feedbackCommentFields(SessionFeedbackComment comment) => {
  'id': comment.id,
  'version': comment.version,
  'sequence': comment.sequence,
  'text': comment.text,
  'anchor': {
    'environment_id': comment.anchor.environmentId,
    'relative_path': comment.anchor.relativePath,
    'layer': comment.anchor.layer.name,
    'side': comment.anchor.side.name,
    'start_line': comment.anchor.startLine,
    'end_line': comment.anchor.endLine,
    'comparison_identity': comment.anchor.comparisonIdentity,
    'source_excerpt': comment.anchor.sourceExcerpt,
    'hunk_index': comment.anchor.hunkIndex,
    'line_index': comment.anchor.lineIndex,
  },
};

// Same full retained-row boundary as durable_review_draft_integration_test.dart,
// here populated only by actual compiled UI actions over the stock Diff AOT.
Map<String, Object?> _storedComment(
  String sessionId,
  PendingReviewComment comment,
) => {
  'session_id': sessionId,
  'comment_id': comment.id,
  'sequence': comment.sequence,
  'version': comment.version,
  ..._anchorFields(comment.anchor),
  'text': comment.text,
  'charge': reviewCommentCharge(comment),
};

Future<void> _reviewReady(WidgetTester tester, String label, {int count = 1}) =>
    _waitFor(tester, () => _reviewAction(label).evaluate().length == count);

Future<void> _selectScope(WidgetTester tester, String scope) async {
  await tester.runAsync(
    () => tester.tap(find.widgetWithText(TextButton, scope)),
  );
  await tester.pump();
}

Finder _sourceAction() => find.widgetWithText(TextButton, 'Open in Source');

CodeForge _editor(WidgetTester tester) =>
    tester.widget<CodeForge>(find.byType(CodeForge));

Future<void> _openFromDiff(WidgetTester tester) async {
  bool enabled() =>
      _sourceAction().evaluate().length == 1 &&
      tester.widget<TextButton>(_sourceAction()).onPressed != null;
  await _waitFor(tester, enabled);
  await tester.ensureVisible(_sourceAction());
  await tester.pump();
  await tester.runAsync(() => tester.tap(_sourceAction()));
  await _waitFor(
    tester,
    () =>
        find.byType(CodeForge).evaluate().length == 1 &&
        _editor(tester).focusNode!.hasFocus,
  );
  await _waitFor(tester, enabled);
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool control = false,
}) async {
  if (control) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  try {
    await tester.sendKeyEvent(key);
  } finally {
    if (control) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  }
  await tester.pump();
}

Future<void> _visible(WidgetTester tester, String text) async {
  await _waitFor(tester, () => find.textContaining(text).evaluate().isNotEmpty);
  expect(find.textContaining(text), findsWidgets);
}

Future<void> _waitFor(WidgetTester tester, bool Function() complete) async {
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(_bound);
    while (!complete() && DateTime.now().isBefore(deadline)) {
      await Future<void>(() {});
      await tester.pump();
    }
  });
  expect(
    complete(),
    isTrue,
    reason:
        'Timed out waiting for actual AOT/EVC checkpoint. '
        'Visible text: ${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data ?? text.textSpan?.toPlainText()).toList()}',
  );
}

TestProjectProvider _projectProvider(CapabilityRegistry registry) =>
    TestProjectProvider(
      registry,
      prepare: (source) async => ProjectBacking(
        sourceLocation: source,
        databaseRelativePath: '.adele/data.db',
      ),
    );

String _dartExecutable() {
  var directory = File(Platform.resolvedExecutable).parent;
  while (directory.parent.path != directory.path) {
    final executable = File('${directory.path}/dart-sdk/bin/dart');
    if (executable.existsSync()) return executable.path;
    directory = directory.parent;
  }
  throw StateError('Cannot locate the running Flutter toolchain Dart SDK.');
}
