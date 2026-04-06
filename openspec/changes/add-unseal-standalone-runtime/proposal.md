# Change: Add Unseal Standalone Runtime

## Why

The current `unseal` work needs a new agent runtime capability, but the team
does not want that work to block upstream sync or disturb the existing
`unseal`/`nullclaw` execution paths while parallel refactors continue.

The project therefore needs a runtime path that is:

- additive
- isolated from existing `src/unseal/*.zig` files
- logically aligned with `nullclaw`
- free to evolve independently until cutover

## What Changes

- Add a new standalone runtime capability under `src/unseal/runtime/**`.
- Define a shared execution logic contract based on `RuntimeSpec`,
  `ExecutionRequest`, and `ExecutionPlanner`.
- Keep phase 1 additive: do not modify existing `src/unseal/*.zig` files, do
  not refactor shared runtime assembly, and do not rewire Matrix/channel
  transport.
- Add compatibility fixtures that pin logic semantics so `unseal` and
  `nullclaw` can stay behaviorally aligned even if they do not share the same
  runtime implementation.

## Impact

- Affected specs: `unseal-runtime`
- Affected code: `src/unseal/runtime/**`
- Supporting docs: `docs/superpowers/specs/2026-04-06-unseal-execution-context-design.md`,
  `docs/superpowers/plans/2026-04-06-unseal-entry-separation.md`,
  `docs/harness/unseal-runtime-boundary.md`

## Relationship To Existing Changes

This change does not replace `refactor-unseal-product-layout`.

`refactor-unseal-product-layout` remains the active layout and ownership change.
This change is a child capability that assumes the `src/unseal/**` product tree
is the correct long-term home for Unseal-owned code.

The intended relationship is:

- `refactor-unseal-product-layout` defines the product/layout boundary
- `add-unseal-standalone-runtime` adds a new runtime capability inside that
  boundary

This change should therefore be read as additive runtime work, not as an
alternative to the layout refactor.
