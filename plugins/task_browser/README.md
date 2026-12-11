# Task Browser

The stock Task Browser presents Tasks in the current Project and Sessions in
the selected Task. It has only a frontend. Search, the new-Task form and
list/detail navigation are local; the host supplies product state and admits
actions. Opening the browser does not create anything.

## Browse or create

1. Search by any part of a Task title (case-insensitive), or use **New Task**
   and enter a nonblank title. Selection shows the Task's primary Environment
   identity and Sessions. Narrow views offer **Back to Tasks**; wide views keep
   the list beside the detail.
2. To create a Session, choose an offered strategy. A single choice has a
   direct action (for example, **New Chat Session**); with no executable choices you can still
   open existing Sessions. Creation passes the host-issued choice, not a
   strategy ID assembled from the label.
3. Open a retained Session to inspect its work, even if execution is unavailable.
   A waiting count or status is only an attention signal: approval belongs to
   the exact Session's controls, not to this browser.

The browser waits for canonical publication; no speculative row signals
success. A failed action shows the host's safe error and keeps unsubmitted
input. Check the current view before explicitly trying again. **Retry** on a
refresh error reloads the snapshot; it does not replay the failed action.

For search, creation guards and evaluator tests, go to the [frontend](packages/frontend/README.md).
For missing choices, selection or admission, start with [Task Browser presentation](../../docs/architecture/plugin-system/presentation.md#task-browser-presentation)
and the [host projection](../../app/README.md#task-browser).
