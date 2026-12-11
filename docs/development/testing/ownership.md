# Test ownership

Role: Repository guide for placing tests that cross package boundaries.

## Choose the owner

Choose by **the behavior the assertion protects**, not the number of plugins
installed. These three suites all use the same
[Local Directory and Git fixture](../../../app/test/support/prepared_durable_git.dart):

| What must hold? | Where it belongs |
| --- | --- |
| A failed database commit publishes no Task, even if Git already created the worktree. | [`adele_desktop` (`app/test/`)](../../../app/test/): [host publication](../../../app/test/core/durable_task_git_integration_test.dart). The app owns authority, lifecycle and native bridges; a real plugin can make a host failure observable. |
| Git refuses a Task comparison when its saved anchor is missing. | [`git_desktop_tests`](../../../plugins/git/packages/desktop_tests/test/durable_task_git_comparison_test.dart). Using Diff's generated client does not exercise the Diff frontend. |
| Moving a Local Directory Project preserves its database and lets Git restore its dirty worktree at the new location. | [`adele_plugin_interactions` (`app/plugin_interactions_test/`)](../../../app/plugin_interactions_test/): [Project move and reopen](../../../app/plugin_interactions_test/project/durable_project_git_interaction_test.dart). Both implementations must work together. |

The process boundary isn't the ownership boundary either: [two compiled test
backends](../../../app/test/core/backend_capability_publication_integration_test.dart)
can test the host, while [real tools registered in one process](../../../app/plugin_interactions_test/execution/native_model_tool_composition_interaction_test.dart)
can test plugin cooperation.

## Hosted plugin tests

Keep a single plugin's policy in its own target, even when exercising it through
the desktop. [Chat's batch sequencing](../../../plugins/chat_strategy/packages/backend/test/hosted_chat_batch_test.dart)
uses host adapters but needs no Flutter engine, so it stays in the Dart backend
suite. When Flutter is needed, use the plugin's existing frontend test host:
[Diff draft persistence](../../../plugins/diff_viewer/packages/frontend/test/desktop/durable_review_draft_integration_test.dart)
tests the installed backend without rendering a frontend. In contrast, [Diff
submitting feedback that Chat accepts](../../../app/plugin_interactions_test/review/durable_review_feedback_interaction_test.dart)
tests the handoff, not either plugin's storage in isolation.

For a backend-only plugin with no suitable Flutter target, follow
[Git's private `desktop_tests` package](../../../plugins/git/packages/desktop_tests/pubspec.yaml).
Keep its app, Flutter and plugin dependencies development-only; register it in
the [plugin workspace](../../../plugins/git/pubspec.yaml) and the
[analysis and test registries](../../../tools/adele.dart). Do not add a production
entrypoint or make the backend depend on Flutter to host its tests.

## Shared boundaries

- **Open catalog versus closed fixture.** In a stock catalog test, check the required identities, uniqueness and lifecycle without rejecting unrelated contributions. Use exact counts when the fixture's declared set is itself the contract. Do not relax explicit opt-ins for sensitive capabilities.
- **Public contract versus host permission.** For Open in Source, [public UI tests](../../../packages/ui/test/display_source_file_test.dart) own provider resolution, [`plugin_runtime`](../../../packages/plugin_runtime/test/prepared_plugin_catalog_test.dart) owns valid installation declarations, and the [app bridge](../../../app/test/main_content_source_display_test.dart) owns whether a particular pane may invoke the operation. Only the [Diff/Git/Source interaction](../../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart) checks the actual Diff action opening a Git-backed document in Source.
- **Writer versus reader.** [Session Evaluator's hosted test](../../../plugins/session_evaluator/packages/frontend/test/desktop/session_evaluator_integration_test.dart) owns writing the handoff and copying its README path. Whether the export matches what Chat actually wrote belongs to the [evidence interaction](../../../app/plugin_interactions_test/evidence/session_evaluator_interaction_test.dart).
- **Repository wiring.** Workspace discovery and the [production app/plugin dependency boundary](../../../test/tools/app_plugin_boundary_test.dart) belong in [`adele_tools`](../../../test/tools/), not a desktop widget test. Sharing [app test fixtures](../../../app/test/support/) does not grant production code access to a concrete plugin.
