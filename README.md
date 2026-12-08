# ADELE

ADELE is an extensible, cross-platform desktop environment for building,
running, inspecting, and extending agent systems. The long-term goal is for
ADELE to become capable of developing ADELE itself.

ADELE is unreleased and experimental. The maintained practical development path
is currently primarily Linux x64; important product capabilities remain
incomplete, and public/plugin-facing APIs remain experimental.

## Read next

The normal orientation path is:

1. [Documentation map and authority policy](docs/README.md)
2. [System architecture overview](docs/architecture/overview.md)
3. Task-relevant architecture, local READMEs, and source/tests

Read [AGENTS.md](AGENTS.md) for repository working guidance before making changes.

## Repository map

```text
app/       Flutter desktop application and composition root
packages/  public/plugin-facing contracts and internal runtime packages
plugins/   stock and reference plugin implementations
docs/      architecture, product/direction, decisions, evidence, development docs
tools/     repository development/build tooling
```

## Getting started

Use the repository's [pinned toolchain](docs/development/toolchain.md), with its
Flutter and bundled Dart available on `PATH`. From the repository root:

```sh
dart tools/adele.dart bootstrap
dart tools/adele.dart run linux
```

Bootstrap prepares the pinned CodeForge and AppFlowy editor sources before
workspace resolution;
run it before direct IDE/Flutter consumers. Source preparation needs `curl`, Git,
GNU `tar`, and `sha256sum` on the maintained Linux path, but not Rust. App native
builds/tests additionally need the [pinned Rust toolchain](docs/development/toolchain.md#native-editor-preparation).

The maintained entrypoint is [`tools/adele.dart`](tools/adele.dart).
See [toolchain and generation](docs/development/toolchain.md),
[testing and validation](docs/development/testing.md), and
[desktop evaluation handoffs](plugins/session_evaluator/README.md#desktop-handoff)
for repository workflows, and the
[application README](app/README.md) for local launch configuration and limitations.
To run stock Chat, [configure a provider and select a Session Model Preset](app/README.md#model-selection-for-a-session).
