---
name: doc-audit
description: >
  Audit all docs/ documentation against actual source code and trim inaccurate
  content. Use when docs may have drifted from implementation — after a
  significant refactor, after a sprint, or any time a doc feels stale.
  Core rule: every claim in a doc must have code as evidence. No speculation.
---

# Doc Audit

Systematically verify every documentation file in `docs/` against actual source
code. Remove or rewrite anything that does not match the code. Never add content —
only remove or correct.

---

## Core Rule

**The only source of truth is the source code on disk.**

- Never rely on memory of previously read code. Always re-read.
- A claim in a doc is correct only if you have opened the relevant `.zig` file
  and confirmed it within this session.
- If you cannot confirm a claim, mark it as unverified and flag it — do not
  silently leave it.
- Never invent or speculate. Evidence first.

---

## What to Audit

### Docs that describe implemented code (verify accuracy)

These docs must match what is currently in `src/`:

| File | Primary source files to cross-check |
|------|--------------------------------------|
| `docs/unseal/a2d-protocol.md` | `src/protocol/a2d.zig`, `src/channels/unseal.zig`, `src/matrix/events.zig` |
| `docs/unseal/approver-spec.md` | `src/channels/unseal_approval.zig` (ApprovalTable, handleAuthResponse, needsApproval) |
| `docs/unseal/mas-setup.md` | `src/channels/unseal_setup.zig` |

### Docs that describe future/planned design (verify banner accuracy)

These docs are intentionally forward-looking. Do NOT remove the content — but
verify the banner at the top accurately reflects what is and is not implemented:

| File | What to check |
|------|---------------|
| Any doc with a "Future design" or "Phase N" banner | Banner correctly describes what is and is not implemented? Are any sections now implemented (cross-check `src/channels/unseal.zig` phase comments)? |

### Harness rule files (verify rule descriptions match code patterns)

These files describe invariants and constraints. Check that the rules still
reflect actual code patterns — not whether the rules are "implemented" in CI,
but whether the *described pattern* is what the code actually does:

| File | What to check |
|------|---------------|
| `docs/harness/golden-principles.md` | Do the counter-examples still compile and match actual struct/function names? (e.g. `ApprovalTable`, `ProviderConfigQueue`, `UnsealChannel`, `getPersonalDevices()`) |
| `docs/harness/architecture-constraints.md` | Is the module dependency graph accurate? Is the file size status table correct? Are security invariant descriptions accurate? |
| `docs/harness/future-ci-rules.md` | Do the `rg` hints and function/file references still match actual code? |
| `docs/harness/unseal-runtime-boundary.md` | Do the ownership rules, approved seams, and forbidden-pattern examples still match current runtime composition and shared-file usage? |

---

## Procedure

Work through each file one at a time. For each file:

### Step 1 — Read the doc

Read the full document and list every factual claim that could be verified
against code. Examples of verifiable claims:

- "UnsealChannel owns `approval_table` and `provider_queue`"
- "`unseal_approval.zig` contains `ApprovalTable.needsApproval()`"
- "all source files are under 600 lines"
- "`handleContextAssign` uses `parseContextAssignContent`"

### Step 2 — Re-read the source

Open the relevant source files fresh. Do not rely on any earlier reading in
this session. Confirm or refute each claim directly from the file content.

### Step 3 — Edit

For each claim that does not match the code:

- **Wrong fact**: Replace with the correct fact, citing file and line if
  the location is non-obvious.
- **Stale reference** (function/struct renamed or removed): Update name or
  remove the reference.
- **Describes unimplemented feature as implemented**: Add a note or rewrite
  to reflect actual status.
- **Describes implemented feature as "not yet done"**: Remove the "not yet"
  qualifier.
- **Entire section describes something that does not exist and is not
  forward-looking design**: Remove the section.

Do not rewrite prose style, reorganize sections, or add new content.
Surgical edits only.

### Step 4 — Record

After finishing each file, output a brief summary:

```
### docs/unseal/a2d-protocol.md
- [FIXED] §3: parseA2DContent removed — now uses parseMsgtype + extractInnerContent
- [OK] §1 envelope format description matches a2d.zig extractInnerContent
- [OK] §2 context.assign nested agent sub-object matches parseContextAssignContent
```

---

## What NOT to Do

- Do not add sections, examples, or explanations not already in the doc.
- Do not change docs that are labeled "Future design" — only update their
  banner/status if something changed.
- Do not edit `docs/harness/golden-principles.md` principle numbering or
  prose rationale — only fix names and code examples that are stale.
- Do not modify `openspec/` files — those are proposals, not docs.
- Do not run `zig build` or tests as part of this audit — source reading only.

---

## When You Are Done

Output a summary table:

```
| File | Claims checked | Fixed | OK | Skipped |
|------|---------------|-------|----|---------|
| docs/unseal/a2d-protocol.md      | N | N | N | 0 |
| docs/unseal/approver-spec.md     | N | N | N | 0 |
| docs/unseal/mas-setup.md         | N | N | N | 0 |
| docs/harness/golden-principles.md        | N | N | N | 0 |
| docs/harness/architecture-constraints.md | N | N | N | 0 |
| docs/harness/future-ci-rules.md          | N | N | N | 0 |
| docs/harness/unseal-runtime-boundary.md  | N | N | N | 0 |
```

"Skipped" = claim you could not verify (source file did not exist, or claim
was ambiguous). List skipped items explicitly.
