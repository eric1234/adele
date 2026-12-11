# Local Directory Project

Choose **Open Local Directory...** and pick the directory you want as the Project
source, not a database file. The frontend returns the source URI; the backend
describes where to keep the database relative to it. Neither opens storage or
allocates canonical identities. An existing directory need not be a Git repository
to be selected as a Project.

## Selection

The host owns the native dialog. The interpreted [`selectProject()`](packages/frontend/lib/local_directory_project_frontend.dart)
receives a path or cancellation. Null means cancellation and creates nothing;
picker errors and empty or relative paths are failures, not requests to use the
current directory. The frontend normalizes POSIX, Windows drive and UNC paths
lexically into escaped, absolute `file:` directory URIs. It does not resolve
symlinks or check existence. Recognizing Windows/UNC syntax is not a promise
that the provider or current host accepts it for SQLite backing.

## Backing

The [backend provider](packages/backend/README.md#ownership) describes
`.adele/data.db` under the selected source. That is its policy, not a universal
core path. UI opening requires the [exact ready backend of the selector's installation](../../docs/architecture/plugin-system/presentation.md#project-selector-ownership);
a replacement with matching IDs cannot take over. A headless caller with a known
source can bind the exact provider without loading the picker frontend.

The [host](../../app/README.md#project-opening) independently validates the
source and confines the backing path before opening SQLite and publishing the
Project. For an invalid path or failed publication, see the [Project storage
model](../../docs/architecture/product-model/project-storage.md). The Git
Environment provider, not this plugin, checks repository suitability when
establishing a Task worktree.

**Reopen or relocate:** After shutdown, select the same directory to reopen. To
move a Project, move the whole source directory with its hidden `.adele/` data
and select the directory at its new location. The database preserves the
Project ID; the host updates the stored source URI. Opening the Project does not
restore or repair a Task checkout. If Git Tasks use a nested source, move the
enclosing repository and keep the same subdirectory within it; moving only the
database and selected directory is not enough to restore those Tasks' checkouts.
See [Git restoration and moves](../git/README.md#restoration-and-moves).

## Validation

Use the [maintained target](../../docs/development/testing.md#maintained-test-targets)
`local_directory_project_frontend` for the [selection cases](packages/frontend/test/local_directory_project_frontend_test.dart)
and [prepared selector/backend reopen test](packages/frontend/test/desktop/prepared_local_directory_project_test.dart).
These use a controlled picker, not a live desktop dialog. For URI rejection or
placement alone use the [backend tests](packages/backend/README.md#validation).
For relocation with retained Task work, use the [Local Directory + Git interaction](../../app/plugin_interactions_test/project/durable_project_git_interaction_test.dart).
