Upstream: `https://github.com/nullclaw/websocket`

Pinned commit: `6a62e67405d883206a526cb25d667cf2e6fc4b2c`

Why vendored:
- `nullclaw` treats `websocket` as a build-time dependency for the web channel.
- Pulling it from GitHub during `zig build` made builds non-deterministic when remote discovery failed.
- The project now follows Zig's path-dependency workflow for stable local builds and explicit dependency upgrades.

Update workflow:
1. Clone or fetch `nullclaw/websocket`.
2. Check out the target upstream commit.
3. Replace the contents of `vendor/websocket/` with that checkout, excluding `.git/`.
4. Run `zig build test --summary all`.
5. Commit the vendor update together with any compatibility fixes in `nullclaw`.
