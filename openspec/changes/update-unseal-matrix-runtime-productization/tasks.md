## 1. Roadmap And Boundaries

- [ ] 1.1 Validate that the Matrix runtime roadmap is sourced from current code,
      not from legacy Matrix proposals
- [ ] 1.2 Publish the `sync daemon`, `send command`, and `read command` runtime
      boundary in OpenSpec and harness docs
- [ ] 1.3 Record upper-layer `unseal` business compatibility as a hard
      acceptance constraint
- [ ] 1.4 Record that a usable Matrix session must enter the formal sync-daemon
      lifecycle after MAS setup issues credentials
- [ ] 1.5 Run `openspec validate update-unseal-matrix-runtime-productization --strict`

## 2. V1 Session And Storage Kernel

- [ ] 2.1 Define the runtime profile key as `homeserver + user_id + device_id`
- [ ] 2.2 Isolate Matrix store ownership, sync token ownership, and crypto
      state by runtime profile
- [ ] 2.3 Define restart-recovery behavior for each persisted state class
- [ ] 2.4 Add validation coverage for account switching without state bleed
- [ ] 2.5 Add validation coverage for restart recovery with persisted sync
      tokens and persisted crypto state

## 3. V2 Sync Daemon And Projection Correctness

- [ ] 3.1 Make the long-running sync daemon the authoritative source of local
      Matrix state
- [ ] 3.2 Standardize room, member, state, event, and to-device projection
      semantics into the local store
- [ ] 3.3 Replace temporary post-login verification sync with the formal
      session-owned sync lifecycle
- [ ] 3.4 Define replay, duplicate, retry, and reconnect handling rules
- [ ] 3.5 Add validation coverage for incremental resume and repeated sync
      batches
- [ ] 3.6 Add validation coverage for projection correctness after restart

## 4. V3 Crypto Reliability And Immediate Send Commands

- [ ] 4.1 Harden Olm session persistence, recovery, and sender-key validation
- [ ] 4.2 Harden Megolm room-key import, pending retry, and room/session
      constraint checks
- [ ] 4.3 Add immediate to-device send commands that do not route through the
      sync loop
- [ ] 4.4 Add immediate room and DM message send commands that do not route
      through the sync loop
- [ ] 4.5 Define outbound transaction-id, retry, and error-shaping behavior
- [ ] 4.6 Add validation coverage for outbound send behavior against persisted
      runtime state

## 5. V4 Local Read Operations And Production Default

- [ ] 5.1 Add local read/query operations backed only by the persisted Matrix
      store
- [ ] 5.2 Define minimum richer messaging semantics required for production
      headless usage
- [ ] 5.3 Add operational guardrails, observability, and rollout criteria for
      production-default enablement, including a local-only readiness command
      derived from persisted sync health and freshness and mirrored into the
      shared daemon health registry
- [ ] 5.4 Add validation coverage for local read freshness expectations relative
      to sync
- [ ] 5.5 Record any deferred post-V4 capabilities explicitly instead of
      leaving them implicit

## 6. Upper-Layer Compatibility

- [ ] 6.1 Audit current `unseal` business entry points that depend on Matrix
      runtime behavior
- [ ] 6.2 Define compatibility adapters where runtime internals change but
      upper-layer call patterns stay stable
- [ ] 6.3 Require explicit migration notes before any upper-layer breaking
      change

## 7. Documentation And Sign-Off

- [ ] 7.1 Synchronize the latest runtime boundaries into
      `docs/harness/unseal-runtime-boundary.md`
- [ ] 7.2 Add a detailed implementation plan for the versioned roadmap
- [ ] 7.3 Re-run `openspec validate update-unseal-matrix-runtime-productization --strict`
- [ ] 7.4 Record the four-version roadmap as the active Matrix runtime
      productization source of truth
