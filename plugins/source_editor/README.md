# Source Editor

Source Editor is a frontend-only plugin for editing existing text files in the
Session's Environment. It owns the document model and Save/discard policy; the
Environment provider reads and replaces files. There is no autosave, watcher, new-file
operation or restart recovery.

## Ownership

A document is identified by its **captured Environment and provider-normalized
relative path**, not by a pane, Session or absolute filename.
[`SourceDocuments`](packages/frontend/lib/source_documents.dart) keeps the
document's order, saved text and opaque provider revision in
window-local records. The [host](../../app/README.md#source-editor-hosting)
retains those records and the native text and undo owners independently of the
view. Switching Environments or visiting Task Browser hides documents without
closing them. Returning to the same Environment restores their order, text and
undo, including across a pane remount. Retention does not extend to other
windows or guarantee recovery across plugin replacement.

## Open and save

In a Session workspace, choose **Open Source...** or the [Command Palette action](../../tools/stock_frontend_descriptors.dart)
of the same name. Both present the same input; opening the form neither reads a
file nor starts a Run. Submit an existing Environment-relative path. The form
and a request from **Open in Source** in Diff use the same `display` operation
in [`main.dart`](packages/frontend/lib/main.dart). Open and Save are explicit
[finite file operations](../../docs/architecture/contracts-and-capabilities/frontend-backend-access.md#finite-file-operations),
not filesystem access for widgets. Navigation cannot redirect an operation or
focus its result in another workspace.

An exact retained path focuses the buffer without rereading, even if the file
is now unavailable. For any other path, Source reads the complete file, then
checks the normalized path for an existing document. A new document is published
only after native initialization succeeds. If concurrent opens resolve to the
same document, Source releases the losing provisional editor rather than
replacing the winner's text or undo.

**Save** takes one native text snapshot and sends it with the last acknowledged
provider revision to conditionally replace the existing file. Only one Save can
be pending per document. Success advances the baseline to the **submitted** text;
edits made during the write remain unsaved. Failure retains the buffer, prior
baseline and revision; it does not establish rollback. On a revision conflict,
copy local changes you need, **Close**, choose **Discard** if prompted, then
reopen to read the current file. Reopening without closing just focuses the old
buffer. There is no automatic retry, forced overwrite or merge.

## Dirty buffers, close and exit

`Possibly modified` and the title's `*` are conservative: a native notification
revision can change on selection or layout, not just on a text edit. It is
neither a content revision nor the provider revision used for Save.

- **Close a document:** Close refuses while Save is pending. Otherwise Source
  compares actual text with the baseline. Undo back to the baseline needs no
  prompt. For changed text, **Cancel** keeps the buffer; **Discard** releases it
  only if the text still matches what was confirmed.
- **Exit the application:** Source checks *all* retained documents, including
  those in other Environments or hidden while Task Browser is shown. A pending Save
  or Close, or text that cannot be inspected, prevents Source from accepting.
  Changed buffers get one aggregate discard prompt. After confirmation, Source
  checks that the documents and text still match. Its acceptance erases nothing:
  another participant can still refuse [window exit](../../docs/architecture/plugin-system/main-content.md#main-content-exit-preflight).

**Finish input composition before Save, blur, navigation, Close or exit.** A
snapshot need not include uncommitted IME composition, and selected composition
has a known departure limitation. Retention is not a lossless-departure
guarantee; see the [native editor evidence](../../docs/experiments/codeforge-correctness.md#remaining-limitations).

## Settings

To enable folding, set this literal root key in `settings.toml` under the
[configuration root](../../packages/platform_storage/README.md#paths) (normally
`~/.config/adele/config/` on Linux):

```toml
"dev.adele.source-editor.enable-folding" = true
```

[`settings.schema.json`](settings.schema.json) declares the default. Source
reads its installation's validated startup snapshot when constructing an editor;
folding is fixed for that editor's lifetime. Save edits before restarting to
pick up a changed setting.
Reopening a retained path, reordering panes or remounting does not rebuild the
editor with a different policy.

## Validation

Use the [maintained target](../../docs/development/testing.md#maintained-test-targets)
`source_editor_frontend`. Start with the [document policy tests](packages/frontend/test/source_documents_test.dart)
for alias races, conditional saves and discard decisions, or the [prepared
frontend/native tests](packages/frontend/test/source_editor_host_test.dart) for
captured file access, folding, retained undo and hidden exit checks.

For cross-plugin behavior, the [Diff/Git interaction](../../app/plugin_interactions_test/review/prepared_diff_git_integration_test.dart)
checks Open in Source in a nonprimary Environment. The [workbench Source cases](../../app/plugin_interactions_test/workbench/source_workbench_cases.dart)
exercise the palette and hidden dirty buffers when exit is cancelled. Use the
[manual Source workflow](../../docs/development/testing/native.md#manual-source-workflow)
to check real desktop input and conflicts in a disposable Task worktree.
