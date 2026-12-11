@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:adele_desktop/core/prepared_settings.dart';
import 'package:adele_desktop/core/session_feedback_host.dart';
import 'package:adele_desktop/ui/execution/session_execution_controller.dart';
import 'package:adele_orchestration/adele_orchestration.dart';
import 'package:chat_strategy_contract/chat_strategy_contract.dart';
import 'package:diff_viewer_contract/review_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_runtime/plugin_runtime.dart';
import 'package:sqlite3/sqlite3.dart' hide Session;

import '../../test/support/prepared_diff_review.dart';
import '../../test/support/review_chat_inspection.dart';
import '../../test/support/review_execution_fixture.dart';
import '../../test/support/review_project_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prepared = PreparedDiffReview(Directory.current.parent, withChat: true);
  setUpAll(prepared.prepare);
  final start = prepared.start;

  for (final stage in ['prepare', 'accept', 'finalize']) {
    for (final afterCommit in [false, true]) {
      test(
        'G7b2 real AOT $stage ${afterCommit ? 'lost commit acknowledgement' : 'before commit'} reopens authoritative review and Chat state',
        () async {
          final source = await reviewSource();
          final fixture = await start();
          final graph = await fixture.createGraph(
            source,
            strategyId: chatStrategyId,
          );
          final session = graph.session.id.value;
          final comments = await _seedReview(fixture, graph);
          final isolated = await fixture.client.createComment(
            graph.otherSession.id.value,
            reviewAnchor(graph.otherEnvironment.id.value),
            'Other Session must remain pending',
          );
          await fixture.chatClient.setDraftRequest(session, editedReviewText);
          await fixture.chatClient.snapshot(graph.otherSession.id.value);
          final coreBefore = inspectProject(source, coreProductRows);
          final target = CapturedSessionFeedbackTarget.capture(
            lifecycle: fixture.runtime.lifecycle,
            session: graph.session,
          );
          final snapshot = await fixture.client.snapshot(session);
          PreparedReviewSubmission? prepared;
          SessionFeedbackReceipt? receipt;
          if (stage != 'prepare') {
            prepared = (await fixture.client.prepareReview(
              session,
              snapshot.revision,
            )).submission!;
            _expectFrozenBatch(prepared, comments);
            await fixture.client.markDeliveryAttempted(
              session,
              prepared.submissionId,
            );
            if (stage == 'finalize') {
              receipt = await target.accept(
                decodeSessionFeedbackSubmission(prepared.canonicalPayload),
              );
            }
          }
          final owner = stage == 'accept' ? fixture.chat : fixture.diff;
          final gate = fixture.probes[owner]!.holdTransaction(
            afterCommit: afterCommit,
            sqlContains: stage == 'accept'
                ? 'INSERT INTO adele_chat_feedback_submissions'
                : null,
          );
          final Future<Object?> operation = switch (stage) {
            'prepare' => fixture.client.prepareReview(
              session,
              snapshot.revision,
            ),
            'accept' => target.accept(
              decodeSessionFeedbackSubmission(prepared!.canonicalPayload),
            ),
            _ => fixture.client.confirmAcceptance(
              session,
              prepared!.submissionId,
              receipt!.sessionId,
              receipt.occurrenceId,
            ),
          };
          final failed = expectLater(
            operation,
            stage == 'accept'
                ? throwsA(
                    isA<SessionFeedbackFailure>().having(
                      (error) => error.code,
                      'code',
                      'outcome_uncertain',
                    ),
                  )
                : reviewFailure('outcome_uncertain'),
          );
          await gate.entered.future.timeout(reviewBound);
          owner.revokeInfrastructureContext();
          await failed.timeout(reviewBound);
          gate.release();
          await gate.settled.future.timeout(reviewBound);
          final durableRows = inspectProject(source, reviewRows);
          final chatRows = inspectProject(source, _chatRows);
          final accepted =
              stage == 'finalize' || (stage == 'accept' && afterCommit);
          final finalized = stage == 'finalize' && afterCommit;
          expect(chatRows['receipts'], hasLength(accepted ? 1 : 0));
          expect(durableRows['comments'], hasLength(finalized ? 1 : 4));
          expect(inspectProject(source, coreProductRows), coreBefore);
          if (stage != 'accept') {
            final retired = fixture.client;
            await fixture.replaceDiff();
            await expectLater(
              retired.snapshot(session),
              throwsA(isA<PluginConnectionClosed>()),
            );
            final replacement = await fixture.client.readReview(session);
            if (stage == 'prepare' && !afterCommit) {
              expect(replacement, isNull);
            } else {
              _expectFrozenBatch(replacement!, comments);
              expect(
                replacement.status,
                finalized
                    ? ReviewSubmissionStatus.accepted
                    : stage == 'prepare'
                    ? ReviewSubmissionStatus.prepared
                    : ReviewSubmissionStatus.deliveryPending,
              );
            }
            expect(inspectProject(source, reviewRows), durableRows);
          }
          await fixture.close();

          final ids = NoReviewAllocationIds();
          final fresh = await start(ids: ids);
          await fresh.runtime.lifecycle.openProject(
            sourceLocation: source.uri,
            provider: fresh.runtime.lifecycle.resolveProjectProvider(
              reviewProjectProvider,
            ),
          );
          final reopened = fresh.runtime.store.session(graph.session.id)!;
          final restored = await fresh.client.readReview(session);
          final restoredSnapshot = await fresh.client.snapshot(session);
          if (stage == 'prepare' && !afterCommit) {
            expect(restored, isNull);
            expect(restoredSnapshot.currentReview, isNull);
          } else {
            expect(restored, isNotNull);
            _expectFrozenBatch(restored!, comments);
            expect(
              restored.status,
              finalized
                  ? ReviewSubmissionStatus.accepted
                  : stage == 'prepare'
                  ? ReviewSubmissionStatus.prepared
                  : ReviewSubmissionStatus.deliveryPending,
            );
            expect(restored.runId, isNull);
            expect(restored.schedulingAttempt, 0);
            if (prepared != null) {
              expect(restored.canonicalPayload, prepared.canonicalPayload);
              expect(restored.submissionId, prepared.submissionId);
            }
            if (!finalized) {
              await expectLater(
                fresh.client.updateComment(
                  session,
                  comments.first.id,
                  comments.first.version,
                  'Must not alter the frozen batch',
                ),
                reviewFailure('draft_frozen'),
              );
              expect(
                (await fresh.client.readReview(session))!.canonicalPayload,
                restored.canonicalPayload,
              );
            }
          }
          expect(
            restoredSnapshot.comments.map(commentFields),
            finalized ? isEmpty : comments.map(commentFields),
          );
          expect(
            (await fresh.client.snapshot(
              graph.otherSession.id.value,
            )).comments.map(commentFields),
            [commentFields(isolated)],
          );
          final canonical = await fresh.chatClient.snapshot(session);
          expect(canonical.draftRequest, editedReviewText);
          expect(canonical.entries, hasLength(accepted ? 1 : 0));
          if (accepted) {
            final record = (await CapturedSessionFeedbackTarget.capture(
              lifecycle: fresh.runtime.lifecycle,
              session: reopened,
            ).lookup(restored!.submissionId))!;
            expect(record.receipt.occurrenceId, canonical.entries.single.id);
            expect(
              encodeSessionFeedbackSubmission(record.submission),
              restored.canonicalPayload,
            );
            expect(record.runId, isNull);
          }
          expect(
            (await fresh.chatClient.snapshot(
              graph.otherSession.id.value,
            )).entries,
            isEmpty,
          );
          expect(fresh.runtime.store.runsForSession(reopened.id), isEmpty);
          expect(
            fresh.runtime.lifecycle.runActivitiesForSession(reopened.id),
            isEmpty,
          );
          expect(inspectProject(source, reviewRows), durableRows);
          expect(inspectProject(source, _chatRows), chatRows);
          expect(inspectProject(source, coreProductRows), coreBefore);
          expect(ids.calls, 0);
        },
      );
    }
  }

  for (final checkpoint in ['accepted', 'schedulingPending', 'scheduled']) {
    test(
      'G7b2 durable $checkpoint reopen retains one receipt and never repeats scheduling',
      () async {
        final source = await reviewSource();
        final fixture = await start();
        final graph = await fixture.createGraph(
          source,
          strategyId: chatStrategyId,
        );
        final session = graph.session.id.value;
        final comments = await _seedReview(fixture, graph);
        await fixture.chatClient.setDraftRequest(session, editedReviewText);
        final prepared = (await fixture.client.prepareReview(
          session,
          (await fixture.client.snapshot(session)).revision,
        )).submission!;
        _expectFrozenBatch(prepared, comments);
        final target = CapturedSessionFeedbackTarget.capture(
          lifecycle: fixture.runtime.lifecycle,
          session: graph.session,
        );
        await fixture.client.markDeliveryAttempted(
          session,
          prepared.submissionId,
        );
        final receipt = await target.accept(
          decodeSessionFeedbackSubmission(prepared.canonicalPayload),
        );
        await fixture.client.confirmAcceptance(
          session,
          prepared.submissionId,
          session,
          receipt.occurrenceId,
        );
        final next = await fixture.client.createComment(
          session,
          comments.first.anchor,
          'New pending comment after acceptance',
        );
        expect(next.sequence, greaterThan(comments.last.sequence));
        PreparedReviewSubmission? scheduling;
        if (checkpoint != 'accepted') {
          scheduling = await fixture.client.markSchedulingAttempted(
            session,
            prepared.submissionId,
            receipt.occurrenceId,
          );
          expect(scheduling.schedulingAttempt, 1);
        }
        String? runId;
        if (checkpoint == 'scheduled') {
          // The fixture hosts the gated backends outside runtime.plugins.
          fixture.runtime.plugins.configureSettingsLoader(
            (catalog) async => PreparedSettingsSnapshot.resolve(catalog),
          );
          await fixture.runtime.plugins.start(installationRoot: '');
          final model = ReviewExecutionFixture()..register(fixture.runtime);
          final controller = SessionExecutionController(
            runtime: fixture.runtime,
            session: graph.session,
            directModel: RunModelPreference(
              providerId: ReviewExecutionFixture.providerId,
              modelId: ReviewExecutionFixture.model,
            ),
          );
          try {
            runId = (await controller.startRun(
              expectedStrategy: fixture.runtime.lifecycle
                  .resolveSessionStrategy(graph.session.id),
              expectedFeedback: receipt,
            )).value;
            await controller.activeRunFuture!.timeout(reviewBound);
            expect(controller.failure, isNull);
            expect(model.requests, hasLength(2));
            expect(model.executedSessions, [session]);
            final accepted = (await fixture.chatClient.snapshot(
              session,
            )).entries.singleWhere((entry) => entry.id == receipt.occurrenceId);
            expect(accepted.runId, runId);
            expect(reviewModelMessages(model.requests.first), [
              accepted.content,
            ]);
            final gate = fixture.probe.holdTransaction(afterCommit: true);
            final failed = expectLater(
              fixture.client.confirmRunScheduled(
                session,
                prepared.submissionId,
                receipt.occurrenceId,
                scheduling!.schedulingAttempt,
                runId,
              ),
              reviewFailure('outcome_uncertain'),
            );
            await gate.entered.future.timeout(reviewBound);
            fixture.diff.revokeInfrastructureContext();
            await failed.timeout(reviewBound);
            gate.release();
            await gate.settled.future.timeout(reviewBound);
          } finally {
            await controller.close();
            await model.close();
          }
        }
        final before = inspectProject(source, reviewRows);
        final chatBefore = inspectProject(source, _chatRows);
        await fixture.close();
        final fresh = await start(ids: NoReviewAllocationIds());
        await fresh.runtime.lifecycle.openProject(
          sourceLocation: source.uri,
          provider: fresh.runtime.lifecycle.resolveProjectProvider(
            reviewProjectProvider,
          ),
        );
        final review = (await fresh.client.readReview(session))!;
        expect(review.status.name, checkpoint);
        expect(review.canonicalPayload, prepared.canonicalPayload);
        expect(review.submissionId, prepared.submissionId);
        expect(review.occurrenceId, receipt.occurrenceId);
        expect(review.runId, runId);
        expect(
          (await fresh.client.snapshot(session)).comments.map(commentFields),
          [commentFields(next)],
        );
        final canonical = await fresh.chatClient.snapshot(session);
        expect(canonical.draftRequest, editedReviewText);
        expect(
          canonical.entries.where((entry) => entry.role == 'user'),
          hasLength(1),
        );
        expect(
          canonical.entries
              .singleWhere((entry) => entry.id == receipt.occurrenceId)
              .runId,
          runId,
        );
        final record = (await CapturedSessionFeedbackTarget.capture(
          lifecycle: fresh.runtime.lifecycle,
          session: fresh.runtime.store.session(graph.session.id)!,
        ).lookup(prepared.submissionId))!;
        expect(record.runId, runId);
        expect(record.receipt.occurrenceId, receipt.occurrenceId);
        expect(
          fresh.runtime.store.runsForSession(graph.session.id),
          hasLength(runId == null ? 0 : 1),
        );
        expect(inspectProject(source, reviewRows), before);
        expect(inspectProject(source, _chatRows), chatBefore);
      },
    );
  }

  test(
    'G7c2 AOT inspection reads exact durable feedback without typing forged ordinary text',
    () async {
      final source = await reviewSource();
      final fixture = await start();
      final graph = await fixture.createGraph(
        source,
        strategyId: chatStrategyId,
      );
      final session = graph.session.id.value;
      final comments = await _seedReview(fixture, graph);
      await fixture.chatClient.setDraftRequest(session, editedReviewText);
      final accepted = await _acceptReview(fixture, graph);
      final canonical = (await fixture.chatClient.snapshot(
        session,
      )).entries.single;
      expect(canonical.feedback!.kind, ChatFeedbackKind.codeReview);
      expect(canonical.feedback!.submissionId, accepted.submissionId);
      expect(canonical.feedback!.commentCount, comments.length);
      expect(canonical.content, endsWith(accepted.canonicalPayload));
      final forged = await fixture.chatClient.appendUserMessage(
        session,
        canonical.content,
      );
      final other = await fixture.chatClient.appendUserMessage(
        graph.otherSession.id.value,
        canonical.content,
      );
      expect(forged.feedback, isNull);
      expect(other.feedback, isNull);
      expect(
        other.id,
        canonical.id,
        reason: 'Occurrence IDs are Session-local.',
      );
      final rows = inspectProject(source, _chatRows);
      final core = inspectProject(source, coreProductRows);
      final before = fixture.probes[fixture.chat]!.calls.length;
      final result = await fixture.feedbackClient.readAcceptedFeedback(
        session,
        canonical.id,
      );
      _expectAcceptedFeedback(result, accepted, comments);
      for (final (selectedSession, occurrence) in [
        (session, forged.id),
        (graph.otherSession.id.value, canonical.id),
        (session, accepted.submissionId),
        (session, 'entry-missing'),
      ]) {
        await expectLater(
          fixture.feedbackClient.readAcceptedFeedback(
            selectedSession,
            occurrence,
          ),
          inspectionFailure('not_found'),
        );
      }
      await expectLater(
        fixture.feedbackClient.readAcceptedFeedback(' $session', canonical.id),
        inspectionFailure('invalid_request'),
      );
      expectInspectionReadOnly(fixture, before);
      expect(inspectProject(source, _chatRows), rows);
      expect(inspectProject(source, coreProductRows), core);
      final oldClient = fixture.feedbackClient;
      await fixture.close();
      await expectLater(
        oldClient.readAcceptedFeedback(session, canonical.id),
        throwsA(isA<PluginConnectionClosed>()),
      );
      final ids = NoReviewAllocationIds();
      final fresh = await start(ids: ids);
      await fresh.runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: fresh.runtime.lifecycle.resolveProjectProvider(
          reviewProjectProvider,
        ),
      );
      final freshBefore = fresh.probes[fresh.chat]!.calls.length;
      // Inspection is first: it cannot hydrate/create Chat state as a side effect.
      _expectAcceptedFeedback(
        await fresh.feedbackClient.readAcceptedFeedback(session, canonical.id),
        accepted,
        comments,
      );
      expectInspectionReadOnly(fresh, freshBefore);
      expect(inspectProject(source, _chatRows), rows);
      final restored = await fresh.chatClient.snapshot(session);
      expect(restored.entries.map((entry) => entry.content), [
        canonical.content,
        canonical.content,
      ]);
      expect(
        restored.entries.first.feedback!.submissionId,
        accepted.submissionId,
      );
      expect(restored.entries.first.feedback!.commentCount, comments.length);
      expect(restored.entries.last.feedback, isNull);
      expect(restored.draftRequest, editedReviewText);
      expect(ids.calls, 0);
      expect(inspectProject(source, coreProductRows), core);
      expect(inspectProject(source, _chatRows), rows);
      fresh.chat.revokeInfrastructureContext();
      await expectLater(
        fresh.feedbackClient.readAcceptedFeedback(session, canonical.id),
        inspectionFailure('unavailable'),
      );
      expect(inspectProject(source, _chatRows), rows);
    },
  );

  test(
    'G7c2 removed SQL relationship is not inferred from accepted-looking content',
    () async {
      final source = await reviewSource();
      final fixture = await start();
      final graph = await fixture.createGraph(
        source,
        strategyId: chatStrategyId,
      );
      await _seedReview(fixture, graph);
      final accepted = await _acceptReview(fixture, graph);
      final session = graph.session.id.value;
      final content = (await fixture.chatClient.snapshot(
        session,
      )).entries.single.content;
      await fixture.close();
      inspectProject(
        source,
        (database) => database.execute(
          'DELETE FROM adele_chat_feedback_submissions WHERE session_id = ?',
          [session],
        ),
      );
      final rows = inspectProject(source, _chatRows);
      final fresh = await start(ids: NoReviewAllocationIds());
      await fresh.runtime.lifecycle.openProject(
        sourceLocation: source.uri,
        provider: fresh.runtime.lifecycle.resolveProjectProvider(
          reviewProjectProvider,
        ),
      );
      final before = fresh.probes[fresh.chat]!.calls.length;
      await expectLater(
        fresh.feedbackClient.readAcceptedFeedback(
          session,
          accepted.occurrenceId!,
        ),
        inspectionFailure('not_found'),
      );
      expectInspectionReadOnly(fresh, before);
      final entry = (await fresh.chatClient.snapshot(session)).entries.single;
      expect(entry.content, content);
      expect(entry.feedback, isNull);
      expect(inspectProject(source, _chatRows), rows);
      expect(fresh.runtime.store.runsForSession(graph.session.id), isEmpty);
    },
  );

  for (final corruption in ['payload', 'content', 'assistant', 'orphan']) {
    test(
      'G7c2 actual SQL $corruption feedback relationship fails read-only inspection',
      () async {
        final source = await reviewSource();
        final fixture = await start();
        final graph = await fixture.createGraph(
          source,
          strategyId: chatStrategyId,
        );
        await _seedReview(fixture, graph);
        final accepted = await _acceptReview(fixture, graph);
        final session = graph.session.id.value;
        inspectProject(source, (database) {
          database.execute('PRAGMA foreign_keys = OFF');
          database.execute(
            switch (corruption) {
              'payload' =>
                "UPDATE adele_chat_feedback_submissions SET canonical_payload = '{' WHERE session_id = ?",
              'content' =>
                "UPDATE adele_chat_entries SET content = 'Forged content' WHERE session_id = ?",
              'assistant' =>
                "UPDATE adele_chat_entries SET role = 'assistant' WHERE session_id = ?",
              _ =>
                "UPDATE adele_chat_feedback_submissions SET entry_id = 'entry-missing' WHERE session_id = ?",
            },
            [session],
          );
        });
        final rows = inspectProject(source, _chatRows);
        final core = inspectProject(source, coreProductRows);
        final before = fixture.probes[fixture.chat]!.calls.length;
        // The live generation has cached a valid Chat snapshot. Inspection must
        // still query and validate the current durable relationship, not that cache.
        await expectLater(
          fixture.feedbackClient.readAcceptedFeedback(
            session,
            corruption == 'orphan' ? 'entry-missing' : accepted.occurrenceId!,
          ),
          inspectionFailure('corrupt'),
        );
        expectInspectionReadOnly(fixture, before);
        expect(inspectProject(source, _chatRows), rows);
        expect(inspectProject(source, coreProductRows), core);
      },
    );
  }
}

extension on DiffReviewFixture {
  ChatSessionServiceClient get chatClient => ChatSessionServiceClient(
    chat.channelFor(chat.defaultConfigurationContext, chatSessionServiceId),
  );
}

Future<PreparedReviewSubmission> _acceptReview(
  DiffReviewFixture fixture,
  ReviewProjectGraph graph,
) async {
  final session = graph.session.id.value;
  final prepared = (await fixture.client.prepareReview(
    session,
    (await fixture.client.snapshot(session)).revision,
  )).submission!;
  await fixture.client.markDeliveryAttempted(session, prepared.submissionId);
  final receipt = await CapturedSessionFeedbackTarget.capture(
    lifecycle: fixture.runtime.lifecycle,
    session: graph.session,
  ).accept(decodeSessionFeedbackSubmission(prepared.canonicalPayload));
  return fixture.client.confirmAcceptance(
    session,
    prepared.submissionId,
    receipt.sessionId,
    receipt.occurrenceId,
  );
}

void _expectAcceptedFeedback(
  ChatAcceptedFeedback feedback,
  PreparedReviewSubmission review,
  List<PendingReviewComment> comments,
) {
  expect(feedback.sessionId, review.sessionId);
  expect(feedback.occurrenceId, review.occurrenceId);
  expect(feedback.submissionId, review.submissionId);
  expect(feedback.kind, ChatFeedbackKind.codeReview);
  expect(feedback.runId, review.runId);
  expect(
    feedback.comments.map(
      (comment) => {
        'id': comment.id,
        'version': comment.version,
        'sequence': comment.sequence,
        'text': comment.text,
        'anchor': {
          'environmentId': comment.anchor.environmentId,
          'relativePath': comment.anchor.relativePath,
          'layer': comment.anchor.layer.name,
          'side': comment.anchor.side.name,
          'startLine': comment.anchor.startLine,
          'endLine': comment.anchor.endLine,
          'comparisonIdentity': comment.anchor.comparisonIdentity,
          'sourceExcerpt': comment.anchor.sourceExcerpt,
          'hunkIndex': comment.anchor.hunkIndex,
          'lineIndex': comment.anchor.lineIndex,
        },
      },
    ),
    comments.map(commentFields),
  );
}

Future<List<PendingReviewComment>> _seedReview(
  DiffReviewFixture fixture,
  ReviewProjectGraph graph,
) async {
  final comments = <PendingReviewComment>[];
  for (final layer in ReviewComparisonLayer.values) {
    comments.add(
      await fixture.client.createComment(
        graph.session.id.value,
        reviewAnchor(
          graph.environment.id.value,
          layer: layer,
          relativePath: layer == ReviewComparisonLayer.staged
              ? 'lib/second.dart'
              : 'lib/first.dart',
          side: layer == ReviewComparisonLayer.committed
              ? ReviewComparisonSide.oldSide
              : ReviewComparisonSide.newSide,
        ),
        '$reviewText ${layer.name}',
      ),
    );
  }
  return comments;
}

void _expectFrozenBatch(
  PreparedReviewSubmission review,
  List<PendingReviewComment> comments,
) {
  final submission = decodeSessionFeedbackSubmission(review.canonicalPayload);
  expect(submission.submissionId, review.submissionId);
  expect(submission.kind, SessionFeedbackKind.codeReview);
  expect(review.commentCount, comments.length);
  expect(
    submission.comments.map(
      (comment) => {
        'id': comment.id,
        'version': comment.version,
        'sequence': comment.sequence,
        'text': comment.text,
        'anchor': {
          'environmentId': comment.anchor.environmentId,
          'relativePath': comment.anchor.relativePath,
          'layer': comment.anchor.layer.name,
          'side': comment.anchor.side.name,
          'startLine': comment.anchor.startLine,
          'endLine': comment.anchor.endLine,
          'comparisonIdentity': comment.anchor.comparisonIdentity,
          'sourceExcerpt': comment.anchor.sourceExcerpt,
          'hunkIndex': comment.anchor.hunkIndex,
          'lineIndex': comment.anchor.lineIndex,
        },
      },
    ),
    comments.map(commentFields),
  );
  expect(encodeSessionFeedbackSubmission(submission), review.canonicalPayload);
}

Map<String, Object?> _chatRows(Database database) => {
  'sessions': projectRows(
    database,
    'SELECT * FROM adele_chat_sessions ORDER BY session_id',
  ),
  'entries': projectRows(
    database,
    'SELECT * FROM adele_chat_entries ORDER BY session_id, sequence',
  ),
  'receipts': projectRows(
    database,
    'SELECT * FROM adele_chat_feedback_submissions ORDER BY session_id, submission_id',
  ),
};
