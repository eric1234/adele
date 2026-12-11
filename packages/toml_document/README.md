# ADELE TOML Documents

`adele_toml_document` is the host's Flutter-free, in-memory TOML editor, not
a public plugin API. [`TomlDocument`](lib/adele_toml_document.dart) holds a
validated Dart string; Rust `toml_edit` parses and edits it. The
[Settings host](../settings_host/README.md) interprets settings and records;
the [configuration store](../configuration_store/README.md) reads bytes and
conditionally saves files. This package does neither.

## Edit a scalar

```dart
import 'package:adele_toml_document/adele_toml_document.dart';

final original = TomlDocument.parse(
  '[tools]\n"output.limit" = 5000 # keep\nlabels = ["local"]\n',
);
const limit = ['tools', 'output.limit']; // The dot is part of the leaf key.
final updated = original.setScalar(limit, 8000);
final value = updated.readScalar(limit); // int: 8000
final removed = updated.removeScalar(limit); // Keeps the unrelated labels array.
```

Continue editing the returned snapshot or take its `.source` as text;
`original` stays unchanged. Paths are nonempty lists of **literal keys**:
`['a.b']` is not `['a', 'b']`, and `''` is a valid segment. Parents must be regular tables
(including implicit dotted-key tables), not inline tables or arrays. A scalar
read returns a string, signed 64-bit integer or boolean. A missing key or an
unsupported value throws `TomlException` rather than returning `null` or a
default. A write may insert a missing leaf, but cannot change an existing
value's type or create missing parents.

When the shape is unknown, `requireTable` checks for a regular table and
`tableKeys` lists its direct keys without interpreting the values. `ensureTable`
can create one missing table under existing parents; it will not repair a
conflicting value. Each operation parses the whole snapshot synchronously. A
changed result is serialized and reparsed before return; a failed edit never
publishes a partial document. See the [Dart integration tests](test/toml_document_test.dart)
for literal paths, unsupported types and parse diagnostics.

## Preservation limits

An equal-value write, removal of an absent **leaf**, or `ensureTable` on an
existing regular table returns the same snapshot, preserving the exact input
text. Removing through a missing parent is an error, not a no-op.

On a real edit, `toml_edit` keeps surrounding decoration on a replacement;
unrelated values, order, spacing and comments survive in the tested cases.
This is **best effort**, not a byte-for-byte guarantee: CRLF becomes LF with
the [pinned library](native/Cargo.toml), a replacement may use different quotes or integer radix,
and removing a key can remove its attached comments. Explicit empty tables
remain, but removing the last dotted key can remove its implicit parent.

The input is text, not raw file bytes. The [file store](../configuration_store/lib/adele_configuration_store.dart)
does strict UTF-8 decoding and retains the original bytes for conflict checks.
A no-op save does not rewrite them; a changed save re-encodes the text and
does not restore a BOM consumed during decoding. See [reading and preserving TOML](../../docs/architecture/profiles-and-configuration/persistence.md#reading-and-preserving-toml)
for how the adapters preserve unknown configuration.

## Native boundary

The [build hook](hook/build.dart) bundles a dynamic `@Native` code asset; no
library-path lookup, CodeForge dependency or fallback parser is involved.
Linux x64 is the maintained path; a host target mapped by the hook is not
necessarily validated. See [native TOML documents](../../docs/development/toolchain/native-dependencies.md#native-toml-documents)
for pinned compiler prerequisites, supported build modes and backend AOT limits.

There is no retained native document handle. The [Dart bridge](lib/src/native.dart)
owns the request; each Rust-owned response is released exactly once through
the matching Rust function, including on Dart conversion failure. The UTF-8
JSON bridge is private, not a configuration format. The [Rust request boundary](native/src/lib.rs)
catches unwinding panics during a document operation; invalid external pointers,
aborts and allocation failure are not recoverable document errors.

Distributions containing the native library **must include the [Cargo dependency notices](third_party_notices.txt)**.
Flutter's Dart license collection does not pick them up. Review actual release
artifacts and refresh notices when dependencies, features or targets change.

## Validation

From the bootstrapped root, `dart tools/adele.dart test --target adele_toml_document`
exercises the real native asset through the [Dart tests](test/toml_document_test.dart).
For the Rust ABI checks, run `cargo test --locked` from this package's `native/`
directory so its toolchain pin applies. See `ffi_reports_malformed_requests_and_releases_responses`
in the [native tests](native/src/lib.rs) for error responses and matching releases.
