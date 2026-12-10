# Session Evaluator frontend

[Prepare Evaluation Handoff...](../../README.md#desktop-handoff) is an interpreted
Session Command, not a widget or model tool. Its [entrypoint](lib/session_evaluator_frontend.dart)
receives the captured Session ID and calls the generated client for the **effectful**
handoff service. In the [stock descriptor](../../../../tools/stock_frontend_descriptors.dart)
the Command ID is `dev.adele.session-evaluator.export-session-evidence`, but it
allowlists only `dev.adele.session-evaluation-handoff`, not the read-only
collector. Clipboard write and feedback have separate opt-ins. The frontend
neither reads SQL nor writes the files.

## Completion and feedback

**One valid absolute `README.md` path and successful stream EOF** are both
required before copying. The first item is not success: a second item or a
subsequent error invalidates it. The [local helper](lib/src/read_prepared_handoff.dart)
validates native path shape (including supported Windows drive and UNC forms),
preserves the exact string and uses `Stream.reduce` to reject empty or multiple
items and await completion. Do not replace it with the [native contract helper](../contract/lib/src/read_session_evaluation_handoff.dart):
the pinned EVC compiler lacks `StreamIterator`, and the pin's `Stream.single`
getter is not executable. Decoding still belongs to the generated client.

Only the validated path goes to the [write-only clipboard bridge](../../../../packages/ui/lib/command_bridge.dart).
Success feedback waits for OS acknowledgement. Platform copy failure instead
displays the path in selectable feedback so the user can recover a **prepared**
handoff. Preparation failure gets a fixed message, not a path or exception text.
Retired bridge access is not an ordinary copy failure. The bridge cannot recall
a write already submitted to the OS.

## Operation lifetime

The [Session Command host](../../../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#prepared-session-commands)
captures the exact owning backend and default route before asynchronous work.
Navigation cannot retarget a pending preparation. Retiring just the registration
prevents new calls but does not cancel admitted work. Window shutdown or frontend
or captured-backend generation retirement ends the native wait and fences late
clipboard access and feedback; nothing migrates to a replacement. This says
nothing about rollback of an [admitted filesystem effect](../../handoff.md#publication-and-cleanup).

## Validation

The [compiled frontend tests](test/session_evaluator_frontend_eval_test.dart) use
the [production compiler](../../../../app/tool/session_evaluator_frontend_compiler.dart),
generated decoding and mocked clipboard to exercise malformed or late completions,
acknowledgement and retirement. The [hosted test](test/desktop/session_evaluator_integration_test.dart)
instead checks the prepared Command against the real backend/writer. Both belong
to `session_evaluator_frontend`; see the [plugin validation map](../../README.md#exercise-and-validate)
for producer interactions and durable Project coverage.
