# Project Context

## Purpose
NullClaw is a Zig-first autonomous AI assistant runtime designed for extremely small binaries, low memory usage, fast startup, and broad portability. The project goal is to provide feature parity with larger assistant stacks while keeping the runtime lean enough to run on low-cost boards and constrained edge hardware.

## Tech Stack
- Zig 0.15.2 as the primary implementation language
- Zig build system with `zig build`, `zig build -Doptimize=ReleaseSmall`, and `zig build test --summary all`
- Vendored SQLite for local memory and retrieval features
- Optional integrations with external AI providers, messaging channels, sandbox backends, and tunnel providers
- GitHub Actions for CI and tagged release builds

## Project Conventions

### Code Style
- Follow the repository-wide rules in `AGENTS.md`
- Use `camelCase` for functions and methods
- Use `snake_case` for variables, fields, modules, and filenames
- Use `PascalCase` for types, structs, enums, and unions
- Use `SCREAMING_SNAKE_CASE` for numeric limits, URLs, and timeout constants
- Prefer simple, explicit control flow over clever abstractions
- Avoid speculative configuration, feature flags, or new interfaces without a concrete caller
- Keep changes ASCII unless the file already requires Unicode
- Format Zig sources with `zig fmt`; the pre-commit hook runs `zig fmt --check src/`

### Architecture Patterns
- The codebase is built around vtable-driven interfaces with factory registration
- New capabilities should usually be added by implementing an interface and registering the implementation, not by rewriting orchestration code
- Primary extension points include providers, channels, tools, memory backends, observability backends, runtime adapters, tunnel providers, and peripherals
- Subsystem boundaries matter: provider code should not depend on channel internals, tool code should not weaken security policy, and dependency direction should stay inward toward shared contracts
- High-risk areas include `src/security/**`, `src/gateway.zig`, `src/tools/**`, `src/runtime.zig`, and config schema changes

### Testing Strategy
- Every code change must include test coverage unless the change is limited to a log-only path that cannot be meaningfully unit tested; in that case, document why
- Run `zig build test --summary all` before considering code work complete
- Release-sensitive changes should also run `zig build -Doptimize=ReleaseSmall`
- Tests must be deterministic and must not depend on real network access, browser launches, or real hardware side effects
- Use `builtin.is_test` guards for side effects when needed
- The suite uses leak-detecting allocation, so all allocations must be freed and tests must pass with zero leaks

### Git Workflow
- Keep branches focused on one concern
- Read the target module and adjacent tests before editing
- Update docs and tests in the same change when behavior changes
- Enable repository hooks with `git config core.hooksPath .githooks`
- `pre-commit` checks `zig fmt --check src/`
- `pre-push` runs `zig build test --summary all`
- Releases use CalVer tags in the format `vYYYY.M.D` from a release branch as described in `RELEASING.md`

## Domain Context
- NullClaw is an autonomous assistant runtime, not just a single-provider chat client
- The project emphasizes portability across ARM, x86, and RISC-V, including constrained and edge environments
- Security is a first-class concern: pairing, sandboxing, HTTPS-only outbound URLs, allowlists, workspace scoping, and encrypted secrets are core product behavior
- Memory is pluggable and can include SQLite hybrid retrieval, markdown, ClickHouse, PostgreSQL, Redis, LanceDB, Lucid, LRU, API, and none
- The user-visible system is composed from pluggable providers, channels, tools, runtime adapters, tunnel backends, and peripherals

## Important Constraints
- Use Zig 0.15.2 APIs and patterns; do not assume newer Zig APIs are available
- Preserve small-binary and low-memory goals; avoid unnecessary dependencies, large tables, or allocation-heavy designs
- Do not weaken secure-by-default behavior
- Do not return vtable interfaces that point to temporaries
- Keep tests cross-platform and deterministic across macOS and Linux
- Do not add unrelated refactors while implementing a feature
- Do not start implementation of an OpenSpec proposal until the proposal is reviewed and approved

## External Dependencies
- External LLM and embedding providers via provider implementations and OpenAI-compatible endpoints
- Messaging and transport systems such as Telegram, Discord, Slack, Matrix, WhatsApp, Signal, IRC, email, and others
- Sandbox backends such as Landlock, Firejail, Bubblewrap, and Docker
- Tunnel providers such as Cloudflare, Tailscale, ngrok, and custom tunnel binaries
- Vendored SQLite and optional SQLite linkage on systems that require explicit compile-time paths
