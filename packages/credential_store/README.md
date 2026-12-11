# Internal Credential Store

`adele_credential_store` is Flutter-free, internal host infrastructure. Use its
SDK-only **reference** library to name an association and its separate **native
storage** library only in the app adapter that talks to the OS keyring. Neither
is a public plugin vault API. A backend can receive a value through [granted
slot access](../../docs/architecture/contracts-and-capabilities/credential-access.md#which-slots-can-a-backend-use), not by importing native storage.

## Validate a reference without opening the store

```dart
import 'package:adele_credential_store/credential_reference.dart';

CredentialReference parseSavedReference(String text) =>
    CredentialReference.parse(text);
```

`parse` checks the exact spelling and throws a fixed `FormatException` without
the supplied text. `generate()` creates a secure random identity; `.value` is
the nonsecret string that can be persisted. Neither operation touches the OS
store. A valid reference proves neither presence nor permission to read. See
the [declaration](lib/credential_reference.dart) and [identity tests](test/credential_reference_test.dart)
for accepted inputs. This is the **only** library that the [Settings record adapter](../settings_host/lib/src/configuration_records.dart)
may import from this package. That [dependency rule](../../docs/architecture/dependency-rules.md#credential-storage-and-identity)
limits Dart access; it does not disable the package's build hook.

## Native operations

[`NativeCredentialStore`](lib/adele_credential_store.dart) takes a reference
string. Follow the [app adapter](../../app/lib/core/native_credential_storage_adapter.dart):
dispatch each synchronous storage call to an operation isolate, never the UI
isolate. Even a presence check can block on an unlock prompt. There is no
cancellation or unlock deadline.

| Operation | How to interpret the result |
| --- | --- |
| `read` / `contains` | Only a confirmed missing entry yields `null` / `false`. `contains` reads and validates the value internally but returns no bytes. Malformed stored text reports `corruptData` without repair. Locked storage and ambiguous matches are failures, not absence. |
| `write` / `delete` | Write creates or replaces one complete value at the reference; delete of an already absent entry is a no-op. A failed mutation is not proof of rollback. Do not retry it blindly. |

The value is opaque, nonempty, NUL-free text, bounded by `maximumBytes` (**64
KiB of strict UTF-8**, not characters). Invalid text and oversized values are
rejected, not normalized or truncated; even a leading BOM is data on read-back.
This is a logical storage capacity, not a token-size guarantee. The entire
manual secret-text envelope and [manual backend delivery](../plugin_backend_support/lib/adele_backend_credentials.dart)
each have a separate 2,560-byte limit.

The [app credential service](../../app/lib/core/credential_service.dart) owns
admission, serialization, read-back verification, reconciliation of uncertain
mutations and draining before shutdown. The [saved-record coordinator](../../docs/architecture/profiles-and-configuration/credentials.md#record-association-lifecycle),
not native storage, verifies envelope bindings and orders changes to TOML and
the keyring. For other host entrypoints see [Global Settings](../../app/README.md#global-settings).

## Backend and build

**Only Linux x64 enables Secret Service.** `isSupported` checks the platform,
not whether a daemon, collection or unlocked entry is available. Each request
opens its own store and entry: no secret cache, retained handle, cached startup
failure or automatic retry. A later request can recover when the OS service
returns. Lookups match the fixed `dev.adele.credentials` service and exact
reference across collections; new entries use the default collection. Session
transport is encrypted. The daemon controls prompts, persistence and at-rest
protection; there is no ordinary-file or in-memory fallback.

The [build hook](hook/build.dart) bundles an independent [Rust `cdylib`](native/Cargo.toml) as a Dart
`@Native` code asset. Other mapped desktop targets (Linux arm64, macOS and
Windows x64/arm64) build an unavailable stub, not a credential backend. For the
pinned toolchain, linker, inspection tools and target restrictions see
[native credential storage](../../docs/development/toolchain/native-dependencies.md#native-credential-storage).

## Panic confidentiality

A Rust panic hook can print a protected value **before the panic is caught**.
The Linux x64 credential library installs a no-op hook in its **private,
statically linked Rust runtime**. This suppresses panic diagnostics even on
dependency worker threads without replacing the hook in TOML or CodeForge.
This isolation is a property of the audited library, not a general property of
Rust hooks. Before bundling, the [ELF audit](hook/runtime_audit.dart) checks the
actual image for private panic symbols, the sole request export, no shared
Rust symbols and only allowed system libraries. Missing tools or unproven
isolation fail the build. A toolchain, linkage or supported-platform change
requires a new audit, not a bypass.

[`adele_credentials_request` and `guarded`](native/src/lib.rs) contain request-thread
unwinding, including a panic while dropping a caught payload. No unwind may
cross the C ABI. Dart receives a [fixed failure kind](lib/src/failure.dart),
never the native diagnostic, reference, secret or panic payload. A worker panic
need not finish the request or become a request error. Unwind containment does
not recover aborts, double-panic termination, OOM or undefined behavior.

The [Dart bridge](lib/src/native.dart) owns distinct, length-delimited buffers,
clears them and its temporary encoded bytes in `finally`, and frees its own
allocations. Rust retains no caller pointers, clears its owned read bytes with
`Zeroizing`, and publishes bytes only for a successful read. This reduces
transient exposure; it cannot erase immutable Dart strings, runtime copies or
all memory used by dependencies and the OS.

## Validation

From the bootstrapped root, the ordinary checks need **no live keyring**:

```sh
dart tools/adele.dart test --target adele_credential_store
dart tools/adele.dart test --target adele_credential_store_native
```

See the [Dart encoding and response tests](test/credential_store_test.dart),
[Rust buffer and panic-redaction tests](native/src/tests.rs), and [ELF audit rejection cases](test/runtime_audit_test.dart).
For real storage use **only** the [disposable Secret Service procedure](../../docs/development/testing/native.md#disposable-secret-service),
never a login keyring. Its [isolated runner](../../tools/credential_storage_smoke.dart)
checks full-capacity create/replace, oversized rejection without mutation, and
exact reads after daemon and reader restart. That evidence applies to the tested
GNOME Keyring 46.1 fixture, not every Secret Service implementation.
