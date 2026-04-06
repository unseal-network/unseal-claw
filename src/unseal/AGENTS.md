# Unseal Agent Guidance

Scope: `src/unseal/**`

Before making runtime-boundary or execution-path changes in this subtree, read:

- `docs/harness/unseal-runtime-boundary.md`

Use that harness document for:

- ownership boundaries between `unseal` and shared `nullclaw`
- rebase-sensitive shared files
- approved seams for runtime integration
- forbidden patterns such as copying runtime bootstrap or adding new ambient
  `unseal_*` shared-runtime overrides

For the current runtime work, prefer adding new files under:

- `src/unseal/runtime/`

Do not modify existing `src/unseal/*.zig` files unless you are doing a later
cutover or an explicitly approved integration step.

If a change needs execution semantics or product behavior, also read the
relevant spec under `docs/superpowers/specs/`.
