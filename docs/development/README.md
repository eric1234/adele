# Repository Development

Role: Current repository working procedures.

This category covers the toolchain, build/bootstrap/generation, testing, local
development workflows, and desktop evaluation.
It should track operational reality. Repository commands ultimately come from
[`tools/adele.dart`](../../tools/adele.dart) and current source, not stale prose.
See the [documentation policy](../README.md) for maintenance rules.

## Current contents

- [Development toolchain](toolchain.md): select the SDK, bootstrap a checkout, generate contracts, or build and launch the desktop app.
- [Native dependencies](toolchain/native-dependencies.md): replace prepared editor sources, build the CodeForge test library, or find TOML, credential and Git PTY prerequisites.
- [Desktop artifacts](toolchain/desktop-artifacts.md): diagnose plugin compilation, cache reuse and publication failures in Linux checkout builds.
- [Testing and validation](testing.md): choose a proportionate check, discover a maintained target, or run a single package test.
- [Test ownership](testing/ownership.md): distinguish generic host, hosted single-plugin, and multi-plugin assertions.
- [CI and runner](testing/ci.md): reproduce a matrix job with its shard, concurrency, and native prerequisites.
- [Native and manual validation](testing/native.md): Linux builds and smokes, editor and workspace checks, and isolated Secret Service validation.
- [Live-provider tests](testing/live-providers.md): opt into a real account only for the intended test; calls may incur costs.
- [Session Evaluator](../../plugins/session_evaluator/README.md#desktop-handoff): desktop evaluation handoffs and retained-evidence limits.

New repository developer-workflow documents belong in `docs/development/`.
