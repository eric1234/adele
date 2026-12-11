# Retained Experiments

Role: Non-normative empirical evidence.

Retain an experiment document only when a technical spike or proof produces
lasting evidence worth preserving because reproducing it may be useful or
expensive. An ordinary implementation milestone or successful PR is not enough.
Experiments are evidence, not architecture, specifications, or phase logs. See
the [documentation policy](../README.md) for placement and authority.

A useful retained experiment should normally capture:

- The question being tested.
- Environment, toolchain, and revision where relevant.
- Approaches tried and the procedure.
- Observed results, including failures, and limitations of the evidence.
- Architectural or product implications, if any, without declaring them accepted.
- Reproducibility pointers such as branches, commits, and tests.

## Current contents

[CodeForge correctness findings](codeforge-correctness.md) explain the retained
compatibility and small correctness patches, supported-SDK defect evidence, and
known limitations. Current regression links are separate from deferred composition
reproduction; the full investigation remains in linked PR history.

[OpenAI SIWC live proofs](openai-siwc-live-proofs.md) record what local sign-in,
streamed text, tool continuation, renewal and catalog discovery demonstrated,
including a credential-size sample and what the live runs did not exercise.

[Portable Git measurements](portable-git-measurements.md) retain local and
independent AOT/EVC inspection timings and whole-layer index review costs, with
current diagnostic fixtures kept separate from historical results.

[Phase I runtime findings](phase-1-runtime-findings.md) retain evidence about
external AOT loading and the shared backend-host approach, with original
experiment branches and revisions. To check today's development runtime, use the
[Linux runtime smoke](../development/testing/native.md#native-build-and-runtime-smoke).
