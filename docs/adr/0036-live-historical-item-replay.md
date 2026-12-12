# ADR 0036: Bind historical item replay to live provenance

## Status

Accepted. Amends the current-Run restriction in [ADR 0025](0025-ordered-provider-native-model-items.md)
for explicitly selected completed exchanges only. Native items remain distinct
from Session meaning and invocation-level continuation.

## Context and decision

Reconstructing text and tool calls alone loses independent provider items and
output metadata. Exposing raw evidence to strategies would let them copy opaque
material across routes. A matching format says nothing about the submitting
account, and credentials can change without changing a provider's public ID.

Keep the portable exchange and allow the strategy to select it without seeing
native additions. Core ties the original output to its exact published snapshot
and live route. The provider separately establishes continuity of the submission
owner. Both checks are necessary: the provider cannot establish the canonical
Session, and core cannot infer credential continuity from registration identity.

This avoids a second transcript or a persistent account identity. It deliberately
loses native eligibility on restore or registration replacement. A durable design
would need new evidence of ownership across those boundaries. No item restores
an invocation, routing state, tool authority, approval or model allowance. See
[historical item replay](../architecture/execution-model/inference.md#historical-item-replay)
for the current boundary.
