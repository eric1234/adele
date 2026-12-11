# Local Directory Project Backend

`local_directory_project_backend` is the pure-Dart AOT backing provider.
For picker behavior or reopening a moved Project, see the [plugin guide](../../README.md).

## Ownership

[`LocalDirectoryProjectProviderService`](lib/local_directory_project_backend.dart)
implements public `ProjectProviderService.prepareSource`. It validates local source
URI semantics and returns `ProjectBacking` with the unchanged source and relative
path `.adele/data.db`. That path is this implementation's policy, not a core
constant. It rejects non-file sources, network authorities/UNC backing,
query/fragment components, malformed segments, and unsupported Windows drive paths.

Preparation is descriptive: it creates no directories, opens no SQLite connection,
and allocates no Project identity. A successful description is not proof the
directory exists or is writable. The [host](../../../../app/README.md#project-opening)
independently checks the backing and owns database lifetime and publication;
each schema owner defines its own migrations. See [Project storage](../../../../docs/architecture/product-model/project-storage.md#provider-selected-backing-and-confinement)
for confinement, including backing parents and SQLite sidecars.

The [backend entrypoint](bin/local_directory_project_backend.dart) advertises
`dev.adele.project.local-directory` on readiness and dispatches the public
[Project provider service](../../../../packages/core_extensions/lib/project_provider.dart)
in the supplied configuration context. A headless caller can open a known source
through an exact provider binding without Flutter or the selector frontend.

## Validation

In target `local_directory_project_backend`, the [provider tests](test/local_directory_project_provider_test.dart)
cover URI rejection and placement without filesystem effects; the [transport
tests](test/backend_transport_test.dart) exercise readiness and dispatch. For
the prepared selector, real SQLite reopen or a whole-Project move with Git, see
[plugin validation](../../README.md#validation).
