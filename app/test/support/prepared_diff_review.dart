import 'dart:io';

import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_product/adele_product.dart';
import 'package:diff_viewer_contract/review_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_builder/plugin_builder.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import '../../../tools/backend_artifacts.dart';
import 'backend_test_sdk.dart';
import 'gated_project_storage.dart';
import 'review_project_fixture.dart';

const diffReviewPlugin = 'dev.adele.diff-viewer';
const _projectPlugin = 'dev.adele.plugin.local-directory-project';
const _chatPlugin = 'dev.adele.plugin.chat-strategy';
const reviewBound = Duration(seconds: 15);
const reviewText =
    "  Review '\u03bb'; keep \u6771\u4eac and \u{1f642}\r\n\tsecond line\n  ";
const editedReviewText = '\tEdited \u00e9 and e\u0301\n\ntrailing spaces  \r\n';

/// One backend-only catalog per suite; the interaction suite includes Chat in
/// that same catalog. Nothing compiled here is shared between suites.
final class PreparedDiffReview {
  PreparedDiffReview(this.repository, {this.withChat = false});

  final Directory repository;
  final bool withChat;
  late final Directory installations;
  late final File hostArtifact;
  late final sdk = backendTestSdk();

  Future<void> prepare() async {
    final artifacts = await Directory.systemTemp.createTemp(
      'adele-review-draft-aot-',
    );
    addTearDown(() => artifacts.delete(recursive: true));
    installations = await Directory('${artifacts.path}/installed').create();
    hostArtifact = File('${artifacts.path}/host.aot');
    await compileAotSnapshot(
      dartExecutable: sdk.dart,
      workingDirectory: repository,
      entrypoint: 'packages/plugin_backend_host/bin/adele_backend_host.dart',
      artifact: hostArtifact,
      stage: 'review-draft-host',
    );
    for (final (id, entrypoint) in [
      (
        _projectPlugin,
        'plugins/local_directory_project/packages/backend/bin/local_directory_project_backend.dart',
      ),
      (
        diffReviewPlugin,
        'plugins/diff_viewer/packages/backend/bin/diff_viewer_backend.dart',
      ),
      if (withChat)
        (
          _chatPlugin,
          'plugins/chat_strategy/packages/backend/bin/chat_strategy_backend.dart',
        ),
    ]) {
      final directory = await Directory('${installations.path}/$id').create();
      await compileAotSnapshot(
        dartExecutable: sdk.dart,
        workingDirectory: repository,
        entrypoint: entrypoint,
        artifact: File('${directory.path}/backend.aot'),
        stage: 'review-draft-$id',
      );
      await publishStockPluginInstallation(
        repositoryRoot: repository,
        installationDirectory: directory,
        pluginId: id,
        displayName: id,
        backend: true,
      );
    }
  }

  Future<DiffReviewFixture> start({ProductIdSource? ids}) async {
    final fixture = DiffReviewFixture(ids: ids);
    await fixture.start(
      installations: installations,
      hostArtifact: hostArtifact,
      aotRuntime: sdk.aotRuntime,
      backendCount: withChat ? 3 : 2,
      strategyCount: withChat ? 1 : 0,
    );
    final installed = fixture.bootstrap.catalog!.installations.singleWhere(
      (installation) => installation.metadata.id.value == diffReviewPlugin,
    );
    expect(installed.frontend, isNull);
    final activation = fixture.bootstrap.backendForInstallation(installed)!;
    fixture.diff = activation.connection!;
    expect(fixture.diff.pluginId, diffReviewPlugin);
    expect(fixture.diff.capabilityExposures, isEmpty);
    expect(fixture.diff.extensionExposures, isEmpty);
    return fixture;
  }
}

final class DiffReviewFixture extends ReviewProjectFixture {
  DiffReviewFixture({super.ids});
  late PluginBackendConnection diff;
  ReviewDraftServiceClient get client => ReviewDraftServiceClient(
    diff.channelFor(diff.defaultConfigurationContext, reviewDraftServiceId),
  );
  GatedProjectStorage get probe => probes[diff]!;

  Future<void> replaceDiff() async {
    final installation = bootstrap.catalog!.installations.singleWhere(
      (entry) => entry.metadata.id.value == diffReviewPlugin,
    );
    await diff.close();
    diff = await bootstrap.host!.startPlugin(
      pluginId: diffReviewPlugin,
      artifactUri: installation.backendArtifactUri!,
      createInfrastructureServices: storageServices,
    );
    expect(diff.capabilityExposures, isEmpty);
    expect(diff.extensionExposures, isEmpty);
  }
}

ReviewCommentAnchor reviewAnchor(
  String environmentId, {
  ReviewComparisonLayer layer = ReviewComparisonLayer.unstaged,
  ReviewComparisonSide side = ReviewComparisonSide.newSide,
  String relativePath = "lib/a + [quoted]; '\u6771\u4eac'.dart",
}) => ReviewCommentAnchor(
  environmentId: environmentId,
  relativePath: relativePath,
  layer: layer,
  side: side,
  startLine: 17,
  endLine: 19,
  comparisonIdentity: 'opaque-comparison: independent of approval revision',
  sourceExcerpt: "  old '\u03bb';\r\n\tnew \u{1f642}\n",
  hunkIndex: 3,
  lineIndex: 5,
);

Map<String, Object?> anchorFields(ReviewCommentAnchor anchor) => {
  'environmentId': anchor.environmentId,
  'relativePath': anchor.relativePath,
  'layer': anchor.layer.name,
  'side': anchor.side.name,
  'startLine': anchor.startLine,
  'endLine': anchor.endLine,
  'comparisonIdentity': anchor.comparisonIdentity,
  'sourceExcerpt': anchor.sourceExcerpt,
  'hunkIndex': anchor.hunkIndex,
  'lineIndex': anchor.lineIndex,
};

Map<String, Object?> commentFields(PendingReviewComment comment) => {
  'id': comment.id,
  'anchor': anchorFields(comment.anchor),
  'text': comment.text,
  'version': comment.version,
  'sequence': comment.sequence,
};

Matcher reviewFailure(String code) => throwsA(
  isA<ReviewDraftFailure>().having((failure) => failure.code, 'code', code),
);

Map<String, Object?> reviewRows(Database database) => {
  'sessions': projectRows(
    database,
    'SELECT * FROM adele_diff_review_sessions ORDER BY 1',
  ),
  'comments': projectRows(
    database,
    'SELECT * FROM adele_diff_review_comments ORDER BY 1, 2',
  ),
  'allocators': projectRows(
    database,
    'SELECT * FROM adele_diff_review_allocators ORDER BY 1',
  ),
  'handoffs': projectRows(
    database,
    'SELECT * FROM adele_diff_review_handoffs ORDER BY 1',
  ),
};

final class NoReviewAllocationIds implements ProductIdSource {
  int calls = 0;
  Never _allocate() {
    calls++;
    throw StateError('Reopening review records must not allocate product IDs.');
  }

  @override
  ProjectId nextProjectId() => _allocate();
  @override
  TaskId nextTaskId() => _allocate();
  @override
  EnvironmentId nextEnvironmentId() => _allocate();
  @override
  SessionId nextSessionId() => _allocate();
}
