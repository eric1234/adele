@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:adele_desktop/core/adele_runtime.dart';
import 'package:adele_desktop/core/product_lifecycle.dart';
import 'package:adele_environment/adele_environment.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:diff_viewer_contract/review_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';

import '../../../../../../app/test/support/prepared_diff_review.dart';
import '../../../../../../app/test/support/review_project_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prepared = PreparedDiffReview(
    Directory.current.parent.parent.parent.parent,
  );
  setUpAll(prepared.prepare);
  final start = prepared.start;

  test(
    'actual Diff CRUD survives replacement and durable Project reopen',
    () async {
      final source = await reviewSource();
      final fixture = await start(
        ids: MonotonicProductIdSource(seed: 'durable-review'),
      );
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      final otherSession = graph.otherSession.id.value;
      final coreBefore = inspectProject(source, coreProductRows);
      final client = fixture.client;
      final initial = await fixture.measure(
        'initial snapshot',
        () => client.snapshot(session),
      );
      expect(initial.sessionId, session);
      expect(initial.comments, isEmpty);
      final anchors = [
        reviewAnchor(graph.environment.id.value),
        reviewAnchor(graph.otherEnvironment.id.value),
        reviewAnchor(
          graph.environment.id.value,
          layer: ReviewComparisonLayer.staged,
        ),
        reviewAnchor(
          graph.environment.id.value,
          layer: ReviewComparisonLayer.committed,
          side: ReviewComparisonSide.oldSide,
        ),
      ];
      final comments = <PendingReviewComment>[];
      for (final anchor in anchors) {
        final comment = await fixture.measure(
          'create ${anchor.environmentId}/${anchor.layer.name}',
          () => client.createComment(session, anchor, reviewText),
        );
        expect(comment.text, reviewText);
        expect(anchorFields(comment.anchor), anchorFields(anchor));
        comments.add(comment);
      }
      expect(comments.map((comment) => comment.id).toSet(), hasLength(4));
      expect((await client.snapshot(otherSession)).comments, isEmpty);
      final isolated = await client.createComment(
        otherSession,
        anchors.first,
        reviewText,
      );
      final updated = await fixture.measure(
        'update',
        () => client.updateComment(
          session,
          comments.first.id,
          comments.first.version,
          editedReviewText,
        ),
      );
      expect(updated.id, comments.first.id);
      expect(updated.sequence, comments.first.sequence);
      expect(updated.version, comments.first.version + 1);
      expect(updated.text, editedReviewText);
      expect(anchorFields(updated.anchor), anchorFields(anchors.first));
      final beforeStale = inspectProject(source, reviewRows);
      await expectLater(
        client.updateComment(
          session,
          comments.first.id,
          comments.first.version,
          'stale',
        ),
        reviewFailure('stale_comment'),
      );
      await expectLater(
        client.deleteComment(
          session,
          comments.first.id,
          comments.first.version,
        ),
        reviewFailure('stale_comment'),
      );
      expect(inspectProject(source, reviewRows), beforeStale);
      await fixture.measure(
        'delete',
        () =>
            client.deleteComment(session, comments[1].id, comments[1].version),
      );
      final recreated = await client.createComment(
        session,
        anchors[1],
        reviewText,
      );
      expect(recreated.id, isNot(comments[1].id));
      expect(recreated.sequence, greaterThan(comments.last.sequence));
      final saved = await fixture.measure(
        'warm snapshot',
        () => client.snapshot(session),
      );
      expect(saved.comments.map(commentFields), [
        commentFields(updated),
        commentFields(comments[2]),
        commentFields(comments[3]),
        commentFields(recreated),
      ]);
      expect(
        (await client.snapshot(otherSession)).comments.map(commentFields),
        [commentFields(isolated)],
      );
      final rows = inspectProject(source, reviewRows);
      for (final comment in saved.comments) {
        _expectStoredComment(source, session, comment);
      }
      _expectStoredComment(source, otherSession, isolated);
      expect(inspectProject(source, coreProductRows), coreBefore);
      _expectOwner(source);
      _expectNoExecution(fixture.runtime, graph);

      final oldConnection = fixture.diff;
      await fixture.replaceDiff();
      expect(oldConnection.isClosed, isTrue);
      expect(fixture.bootstrap.host!.isClosed, isFalse);
      await expectLater(
        client.snapshot(session),
        throwsA(isA<PluginConnectionClosed>()),
      );
      expect(
        _snapshotFields(
          await fixture.measure(
            'replacement snapshot',
            () => fixture.client.snapshot(session),
          ),
        ),
        _snapshotFields(saved),
      );
      expect(inspectProject(source, reviewRows), rows);
      await fixture.close();
      expect(inspectProject(source, reviewRows), rows);

      final ids = NoReviewAllocationIds();
      final fresh = await start(ids: ids);
      final reopened = await fresh.runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: fresh.runtime.lifecycle.resolveProjectProvider(
          reviewProjectProvider,
        ),
      );
      expect(reopened.id, graph.project.id);
      expect(reopened, isNot(same(graph.project)));
      expect(
        fresh.runtime.store.session(graph.session.id),
        isNot(same(graph.session)),
      );
      expect(
        fresh.runtime.store
            .requireSessionAuthority(graph.session.id)
            .environmentId,
        graph.environment.id,
      );
      for (final environment in [graph.environment, graph.otherEnvironment]) {
        expect(
          fresh.runtime.lifecycle.environmentRuntime.currentMaterialization(
            environment.id,
          ),
          isNull,
        );
      }
      expect(
        _snapshotFields(
          await fresh.measure(
            'durable reopen snapshot',
            () => fresh.client.snapshot(session),
          ),
        ),
        _snapshotFields(saved),
      );
      expect(
        (await fresh.client.snapshot(otherSession)).comments.map(commentFields),
        [commentFields(isolated)],
      );
      expect(ids.calls, 0);
      expect(inspectProject(source, coreProductRows), coreBefore);
      expect(inspectProject(source, reviewRows), rows);
      _expectNoExecution(fresh.runtime, graph);
      expect(Directory('${source.path}/.git').existsSync(), isFalse);
    },
  );

  test(
    'volatile Project keeps real SQL across backend replacement, not its lifetime',
    () async {
      final source = await reviewSource();
      final fixture = await start(
        ids: MonotonicProductIdSource(seed: 'volatile-review'),
      );
      final graph = await fixture.createGraph(source, volatile: true);
      expect(
        fixture.runtime.lifecycle.existingDatabaseForProject(graph.project),
        isNull,
      );
      final comment = await fixture.measure(
        'volatile create',
        () => fixture.client.createComment(
          graph.session.id.value,
          reviewAnchor(graph.environment.id.value),
          reviewText,
        ),
      );
      final database = fixture.runtime.lifecycle.existingDatabaseForProject(
        graph.project,
      )!;
      final path = File(database.path);
      expect(path.existsSync(), isTrue);
      expect(path.path, isNot(startsWith(source.path)));
      expect(
        fixture.runtime.lifecycle.databaseForSession(graph.session.id),
        isNull,
      );
      expect(
        database.queryPluginRows(
          'SELECT * FROM adele_diff_review_comments',
          {},
        ),
        hasLength(1),
      );
      await fixture.replaceDiff();
      expect(
        (await fixture.client.snapshot(
          graph.session.id.value,
        )).comments.map(commentFields),
        [commentFields(comment)],
      );
      expect(
        fixture.runtime.lifecycle.existingDatabaseForProject(graph.project),
        same(database),
      );
      await fixture.close();
      expect(path.existsSync(), isFalse);
      expect(path.parent.existsSync(), isFalse);
      expect(File('${source.path}/.adele/data.db').existsSync(), isFalse);

      final fresh = await start(
        ids: MonotonicProductIdSource(seed: 'volatile-review'),
      );
      final recreated = await fresh.createGraph(source, volatile: true);
      expect(recreated.project.id, graph.project.id);
      expect(recreated.session.id, graph.session.id);
      expect(
        (await fresh.measure(
          'new volatile lifetime snapshot',
          () => fresh.client.snapshot(recreated.session.id.value),
        )).comments,
        isEmpty,
      );
      final newDatabase = fresh.runtime.lifecycle.existingDatabaseForProject(
        recreated.project,
      )!;
      expect(newDatabase.path, isNot(path.path));
      _expectNoExecution(fresh.runtime, recreated);
    },
  );

  test(
    'actual SQL failure rolls back comment and counters without fallback',
    () async {
      final source = await reviewSource();
      final fixture = await start();
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      final anchor = reviewAnchor(graph.environment.id.value);
      final first = await fixture.client.createComment(
        session,
        anchor,
        reviewText,
      );
      final before = inspectProject(source, reviewRows);
      inspectProject(
        source,
        (database) => database.execute('''
      CREATE TRIGGER reject_review_comment BEFORE INSERT ON adele_diff_review_comments
      BEGIN SELECT RAISE(ABORT, 'review-comment-failure'); END;
    '''),
      );
      await expectLater(
        fixture.client.createComment(session, anchor, editedReviewText),
        reviewFailure('outcome_uncertain'),
      );
      expect(inspectProject(source, reviewRows), before);
      expect(
        (await fixture.client.snapshot(session)).comments.map(commentFields),
        [commentFields(first)],
      );
      inspectProject(
        source,
        (database) => database.execute('DROP TRIGGER reject_review_comment'),
      );
      final next = await fixture.client.createComment(
        session,
        anchor,
        editedReviewText,
      );
      expect(next.sequence, first.sequence + 1);
      expect(next.id, 'comment-${next.sequence}');
      _expectStoredComment(source, session, next);
      await fixture.replaceDiff();
      expect(
        (await fixture.client.snapshot(session)).comments.map(commentFields),
        [commentFields(first), commentFields(next)],
      );
    },
  );

  test(
    'lost transaction acknowledgement reports uncertainty and replacement reads the commit once',
    () async {
      final source = await reviewSource();
      final fixture = await start();
      final graph = await fixture.createGraph(source);
      final session = graph.session.id.value;
      await fixture.client.snapshot(session);
      final gate = fixture.probe.holdTransaction(afterCommit: true);
      final failed = expectLater(
        fixture.client.createComment(
          session,
          reviewAnchor(graph.environment.id.value),
          reviewText,
        ),
        reviewFailure('outcome_uncertain'),
      );
      await gate.entered.future.timeout(reviewBound);
      final committed = inspectProject(source, reviewRows);
      expect(committed['comments'], hasLength(1));
      // SQL has committed, but its successful reply has not crossed the host grant.
      fixture.diff.revokeInfrastructureContext();
      await failed.timeout(reviewBound);
      gate.release();
      await gate.settled.future.timeout(reviewBound);
      await expectLater(
        fixture.client.snapshot(session),
        reviewFailure('storage_unavailable'),
      );
      await fixture.replaceDiff();
      final recovered = await fixture.measure(
        'lost ack replacement snapshot',
        () => fixture.client.snapshot(session),
      );
      expect(recovered.comments, hasLength(1));
      expect(recovered.comments.single.text, reviewText);
      expect(
        anchorFields(recovered.comments.single.anchor),
        anchorFields(reviewAnchor(graph.environment.id.value)),
      );
      expect(inspectProject(source, reviewRows), committed);
      await fixture.close();
      final fresh = await start(ids: NoReviewAllocationIds());
      await fresh.runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: fresh.runtime.lifecycle.resolveProjectProvider(
          reviewProjectProvider,
        ),
      );
      expect(
        _snapshotFields(await fresh.client.snapshot(session)),
        _snapshotFields(recovered),
      );
      expect(inspectProject(source, reviewRows), committed);
    },
  );

  for (final closeProject in [false, true]) {
    test(
      'queued Diff transaction cannot enter SQL after ${closeProject ? 'Project close' : 'generation retirement'}',
      () async {
        final source = await reviewSource();
        final fixture = await start();
        final graph = await fixture.createGraph(source);
        final session = graph.session.id.value;
        await fixture.client.snapshot(session);
        final before = inspectProject(source, reviewRows);
        final gate = fixture.probe.holdTransaction();
        final failed = expectLater(
          fixture.client.createComment(
            session,
            reviewAnchor(graph.environment.id.value),
            reviewText,
          ),
          reviewFailure('outcome_uncertain'),
        );
        await gate.entered.future.timeout(reviewBound);
        if (closeProject) {
          await fixture.runtime.lifecycle.close().timeout(reviewBound);
        } else {
          fixture.diff.revokeInfrastructureContext();
        }
        gate.release();
        await gate.settled.future.timeout(reviewBound);
        await failed.timeout(reviewBound);
        expect(inspectProject(source, reviewRows), before);
        await expectLater(
          fixture.client.snapshot(session),
          reviewFailure('storage_unavailable'),
        );
        await fixture.close();
        final fresh = await start(ids: NoReviewAllocationIds());
        await fresh.runtime.lifecycle.openProject(
          sourceLocation: source.uri,
          provider: fresh.runtime.lifecycle.resolveProjectProvider(
            reviewProjectProvider,
          ),
        );
        expect((await fresh.client.snapshot(session)).comments, isEmpty);
        expect(inspectProject(source, reviewRows), before);
      },
    );
  }
}

extension on DiffReviewFixture {
  Future<T> measure<T>(String operation, Future<T> Function() call) async {
    final before = probe.calls.length;
    final watch = Stopwatch()..start();
    try {
      return await call();
    } finally {
      watch.stop();
      // Diagnostics, not machine-dependent performance acceptance thresholds.
      print(
        'Diff AOT $operation: ${watch.elapsedMicroseconds} us; '
        '${probe.calls.length - before} host storage calls',
      );
    }
  }
}

Map<String, Object?> _snapshotFields(ReviewDraftSnapshot snapshot) => {
  'sessionId': snapshot.sessionId,
  'revision': snapshot.revision,
  'currentReview': snapshot.currentReview == null
      ? null
      : {
          'submissionId': snapshot.currentReview!.submissionId,
          'status': snapshot.currentReview!.status.name,
          'commentCount': snapshot.currentReview!.commentCount,
          'occurrenceId': snapshot.currentReview!.occurrenceId,
          'runId': snapshot.currentReview!.runId,
          'schedulingAttempt': snapshot.currentReview!.schedulingAttempt,
        },
  'comments': snapshot.comments.map(commentFields).toList(),
};

void _expectNoExecution(AdeleRuntime runtime, ReviewProjectGraph graph) {
  for (final session in [graph.session, graph.otherSession]) {
    expect(runtime.store.runsForSession(session.id), isEmpty);
    expect(runtime.lifecycle.runActivitiesForSession(session.id), isEmpty);
    expect(
      () => runtime.lifecycle.resolveSessionStrategy(session.id),
      throwsA(isA<OrchestrationStrategyUnavailable>()),
    );
  }
  expect(runtime.registry.providersFor(environmentProviderCapability), isEmpty);
}

void _expectStoredComment(
  Directory source,
  String sessionId,
  PendingReviewComment comment,
) {
  expect(
    inspectProject(
      source,
      (database) => database
          .select(
            'SELECT * FROM adele_diff_review_comments WHERE session_id = ? AND comment_id = ?',
            [sessionId, comment.id],
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList(),
    ),
    [
      {
        'session_id': sessionId,
        'comment_id': comment.id,
        'sequence': comment.sequence,
        'version': comment.version,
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
        'text': comment.text,
        'charge': reviewCommentCharge(comment),
      },
    ],
  );
}

void _expectOwner(Directory source) {
  expect(
    inspectProject(
      source,
      (database) => projectRows(
        database,
        'SELECT owner_id, version FROM adele_schema_versions ORDER BY owner_id',
      ),
    ),
    [
      {'owner_id': diffReviewPlugin, 'version': 2},
      {'owner_id': 'dev.adele.execution', 'version': 1},
      {'owner_id': 'dev.adele.presentation-preferences', 'version': 1},
      {'owner_id': 'dev.adele.product', 'version': 1},
    ],
  );
}
