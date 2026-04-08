## 1. Implementation

- [x] 1.1 Add normalized ops DTOs for rooms, members, history events, runtime status, and send results.
- [x] 1.2 Add shared text and JSON renderers for normalized ops DTOs.
- [x] 1.3 Replace `unseal ops` parsing/help with the new command surface and `--json` mode.
- [x] 1.4 Redesign `history` output to prefer decrypted, parsed message content over raw Matrix payloads.
- [x] 1.5 Replace high-level room send inputs with semantic fields (`message`, `mention`, `reply_to`).
- [x] 1.6 Add DM resolution and `unseal ops chat --user ... --message ...`.
- [x] 1.7 Retain explicit raw/debug commands as advanced escape hatches only.
- [x] 1.8 Add command-level regression tests for real CLI wiring and output formats.
- [x] 1.9 Run `zig build test --summary all`.
