# Task Browser Frontend

[`createTaskBrowser`](lib/task_browser_frontend.dart) renders the [stock browsing workflow](../../README.md).
The [installed descriptor](../../../../tools/stock_frontend_descriptors.dart)
points to this interpreted entrypoint. Its production imports are Flutter and
the [public Task Browser bridge](../../../../packages/ui/lib/task_browser_bridge.dart), not the application.
For public registration and resolution, see [Task Browser in `adele_ui`](../../../../packages/ui/README.md#task-browser).

## Presentation

Keep search text, the unsubmitted title and form visibility across snapshot
refreshes. Cancel discards only the title. Successful creation closes the form
and shows the selected Task even when filtered out of the list. On a narrow
surface the first successful snapshot can reopen the selected detail; a later
notification must not undo **Back to Tasks**. List and detail use distinct
scroll subtrees.

Actions wait for host settlement. Block duplicate actions and changes of
selection while one is pending. Recheck the guard when a callback *runs*;
opening, cancelling or successfully submitting the form changes its generation
so an old callback cannot submit or cancel its replacement. An exit-retained
view can still be mounted after its authority retires: check
`isTaskBrowserActive()` before acting and after awaiting the result. Dispose
subscriptions and ignore late settlements. For host admission and publication,
see [Task Browser presentation](../../../../docs/architecture/plugin-system/presentation.md#task-browser-presentation).

### Interpreted Flutter constraints

- Keep row callback helpers in separate call frames: the pinned evaluator can
  otherwise dispatch a different row's ID or strategy handle. Keep nested
  snapshot maps dynamic; compute selection before passing a map to a helper
  so indexing a later argument does not unbox the map twice.
- Use a bounded host surface. The [compiler](../../../../app/tool/task_browser_frontend_compiler.dart)
  and [presentation host](../../../../app/lib/frontend/prepared_task_browser_host.dart)
  both register `LayoutBuilderBridge`; supply `Expanded.flex` explicitly.
- A Card with external labels and an `ElevatedButton` avoids unsupported
  `AlertDialog`, `TextField.decoration` and `FilledButton` paths. For disabled
  actions use labels or `ListTile.enabled`, not a nullable `TextButton.onPressed`.

## Compilation

The local harness delegates to the stock compiler. To inspect bytecode after
[bootstrap](../../../../docs/development/toolchain.md), run from this package:

```sh
ADELE_REPOSITORY_ROOT=/path/to/adele \
ADELE_TASK_BROWSER_FRONTEND_OUTPUT=/existing/output/task-browser.evc \
flutter test --no-pub tool/compile_task_browser_frontend.dart
```

## Validation

From the repository root use `dart tools/adele.dart test --target task_browser_frontend`.

| Question | Focused check |
| --- | --- |
| Is dispatch or form state wrong after refresh, resize or retirement? | The [frontend tests](test/task_browser_frontend_test.dart) load actual Browser bytecode with production declarations and a controlled snapshot/action source. |
| Does the installed form wait for canonical creation? | The [hosted suite](test/desktop/prepared_task_browser_creation_test.dart) drives the browser in the app with a controlled Environment provider; [desktop tests](../../../../app/test/task_creation_test.dart) own generic establishment and retirement. |
| Can the workbench reopen Chat without execution or a renderer? | The [workbench interaction](../../../../app/plugin_interactions_test/workbench/normal_product_workbench_interaction_test.dart) uses real plugin installations. The [evidence interaction](../../../../app/plugin_interactions_test/evidence/session_evaluator_interaction_test.dart) checks that Evaluator uses the Session opened in the browser. |
