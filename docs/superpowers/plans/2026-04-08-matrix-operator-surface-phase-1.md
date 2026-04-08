# Matrix Operator Surface Phase 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the Phase 1 operator surface for NullClaw's Matrix standard client runtime: device inspection, verification inspection, to-device inspection, room-state inspection, runtime-status enrichment, and first repair commands.

**Architecture:** Extend `MatrixStore` with explicit local query helpers and persisted operator markers, normalize them into `runtime/read.zig` and `runtime/ops_models.zig`, render them through `runtime/ops_render.zig`, and expose them through `unseal ops`. Keep local reads strictly local-only; create a separate `runtime/repair.zig` module for networked repair actions so inspection and mutation stay clearly separated.

**Tech Stack:** Zig 0.15.2, SQLite-backed `MatrixStore`, `MatrixDaemon`, `KeyManager`, `DeviceVerification`, `unseal ops` CLI.

---

## File Structure

- Modify: `src/unseal/matrix/store.zig`
  - Add query helpers for device rows, room-state rows, and filtered to-device inbox rows
  - Add persisted verification/operator marker helpers in `sync_state`
  - Add summary query helpers used by enriched runtime status
- Modify: `src/unseal/crypto/device_verification.zig`
  - Persist local verification markers after successful SAS and recovery-key flows
- Modify: `src/unseal/matrix/daemon.zig`
  - Persist operator-facing markers for key import, room-key withholding, and device-key refresh failures/backlog
- Modify: `src/unseal/runtime/ops_models.zig`
  - Add normalized models for devices, verification status, to-device events, room-state rows, repair result, and enriched runtime status
- Modify: `src/unseal/runtime/read.zig`
  - Add local-only read helpers that transform store rows into normalized operator models
- Create: `src/unseal/runtime/repair.zig`
  - Add bounded repair actions for device-key refresh, pending-A2D retry, room-key request, Olm reset, and outbound Megolm rotation
- Modify: `src/unseal/runtime/ops_render.zig`
  - Render new models in text and JSON
- Modify: `src/unseal/runtime/ops_surface.zig`
  - Keep read-only subset in sync with new local inspection commands
- Modify: `src/unseal/ops.zig`
  - Parse, dispatch, and render new operator and repair commands

## Task 1: Device and Verification Inspection

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/crypto/device_verification.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for `devices` and `verification-status` read models**

```zig
test "Matrix read helpers normalize device summaries from persisted device keys" {
    var store = try openTestStoreForOps();
    defer store.close();

    try store.saveDeviceKey(
        "@alice:hs",
        "ALICEDEV",
        "curve-alice",
        "ed-alice",
        "{\"device_id\":\"ALICEDEV\"}",
        true,
    );
    try store.saveDeviceKey(
        "@alice:hs",
        "BOBDEV",
        "curve-bob",
        "ed-bob",
        "{\"device_id\":\"BOBDEV\"}",
        false,
    );

    const rows = try read_mod.listKnownDevices(&store, std.testing.allocator, "@alice:hs", "ALICEDEV");
    defer freeDeviceSummaries(rows);

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expect(rows[0].is_current_device);
    try std.testing.expect(rows[0].verified);
}

test "Matrix read helpers normalize persisted verification status markers" {
    var store = try openTestStoreForOps();
    defer store.close();

    try store.setVerificationMarkerCrossSigned(true);
    try store.setVerificationMarkerSsssDefaultKeyPresent(true);
    try store.setVerificationMarkerRecoveryKeyAvailable(true);

    const status = try read_mod.readVerificationStatus(&store, std.testing.allocator);
    defer status.deinit(std.testing.allocator);

    try std.testing.expect(status.cross_signed_current_device);
    try std.testing.expect(status.ssss_default_key_present);
    try std.testing.expect(status.recovery_key_available);
}
```

- [ ] **Step 2: Add store helpers and persisted verification markers**

```zig
pub const VerificationMarkers = struct {
    cross_signed_current_device: bool,
    ssss_default_key_present: bool,
    recovery_key_available: bool,
    last_verification_method: ?[]u8,
    last_verified_at_ms: ?i64,
};

pub fn listUserDeviceKeys(
    self: *MatrixStore,
    allocator: std.mem.Allocator,
    user_id: []const u8,
) ![]UserDeviceKeyRow { ... }

pub fn loadVerificationMarkers(
    self: *MatrixStore,
    allocator: std.mem.Allocator,
) !VerificationMarkers { ... }

pub fn setVerificationMarkerCrossSigned(self: *MatrixStore, value: bool) !void { ... }
pub fn setVerificationMarkerSsssDefaultKeyPresent(self: *MatrixStore, value: bool) !void { ... }
pub fn setVerificationMarkerRecoveryKeyAvailable(self: *MatrixStore, value: bool) !void { ... }
pub fn setVerificationMarkerMethod(self: *MatrixStore, value: []const u8) !void { ... }
pub fn setVerificationMarkerVerifiedAt(self: *MatrixStore, value: i64) !void { ... }
```

- [ ] **Step 3: Persist verification markers from successful verification flows**

```zig
fn markVerificationComplete(
    self: *DeviceVerification,
    store: *matrix_store_mod.MatrixStore,
    method_name: []const u8,
) !void {
    try store.setVerificationMarkerCrossSigned(true);
    try store.setVerificationMarkerMethod(method_name);
    try store.setVerificationMarkerVerifiedAt(std.time.milliTimestamp());
}

fn markRecoveryKeyAvailable(
    self: *DeviceVerification,
    store: *matrix_store_mod.MatrixStore,
) !void {
    try store.setVerificationMarkerSsssDefaultKeyPresent(true);
    try store.setVerificationMarkerRecoveryKeyAvailable(true);
}
```

- [ ] **Step 4: Add normalized models, read helpers, renderers, and CLI commands**

```zig
pub const DeviceSummary = struct {
    user_id: []u8,
    device_id: []u8,
    identity_key: []u8,
    signing_key: []u8,
    verified: bool,
    is_current_device: bool,
};

pub const VerificationStatus = struct {
    cross_signed_current_device: bool,
    ssss_default_key_present: bool,
    recovery_key_available: bool,
    last_verification_method: ?[]u8,
    last_verified_at_ms: ?i64,
};
```

```zig
if (std.mem.eql(u8, cmd, "devices")) { ... }
if (std.mem.eql(u8, cmd, "verification-status")) { ... }
```

- [ ] **Step 5: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/matrix/store.zig src/unseal/crypto/device_verification.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: add matrix device and verification inspection"
```

## Task 2: To-Device Inbox and Room-State Inspection

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/runtime/ops_surface.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for local to-device filtering and room-state output**

```zig
test "Matrix read helpers list filtered durable to-device inbox rows" {
    var store = try openTestStoreForOps();
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.room.encrypted",
        .inner_type = "m.room_key",
        .sender = "@alice:hs",
        .content_json = "{\"ciphertext\":\"abc\"}",
        .decrypted_json = "{\"type\":\"m.room_key\"}",
    });

    const rows = try read_mod.listToDeviceEvents(&store, std.testing.allocator, .{ .inner_type = "m.room_key" });
    defer freeToDeviceSummaries(rows);

    try std.testing.expectEqual(@as(usize, 1), rows.len);
}

test "Matrix read helpers normalize room state rows for operator inspection" {
    var store = try openTestStoreForOps();
    defer store.close();

    try store.upsertRoomState("!ops:hs", "m.room.encryption", "", "{\"algorithm\":\"m.megolm.v1.aes-sha2\"}");

    const rows = try read_mod.readRoomState(&store, std.testing.allocator, "!ops:hs");
    defer freeRoomStateSummaries(rows);

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("m.room.encryption", rows[0].event_type);
}
```

- [ ] **Step 2: Add store query helpers for to-device inbox and room-state**

```zig
pub fn listToDeviceInboxEvents(
    self: *MatrixStore,
    allocator: std.mem.Allocator,
    filter: ToDeviceInboxFilter,
    limit: u32,
) ![]ToDeviceInboxRow { ... }

pub fn getRoomStateRows(
    self: *MatrixStore,
    allocator: std.mem.Allocator,
    room_id: []const u8,
) ![]RoomStateRow { ... }
```

- [ ] **Step 3: Add normalized models and read helpers**

```zig
pub const ToDeviceSummary = struct {
    event_type: []u8,
    inner_type: ?[]u8,
    sender: []u8,
    has_decrypted_payload: bool,
    sync_batch: ?[]u8,
    transaction_id: ?[]u8,
};

pub const RoomStateSummary = struct {
    room_id: []u8,
    event_type: []u8,
    state_key: []u8,
    content_json: []u8,
};
```

```zig
pub fn listToDeviceEvents(...) ![]ops_models_mod.ToDeviceSummary { ... }
pub fn readRoomState(...) ![]ops_models_mod.RoomStateSummary { ... }
```

- [ ] **Step 4: Add `to-device` and `room-state` renderers plus CLI commands**

```zig
if (std.mem.eql(u8, cmd, "to-device")) { ... }
if (std.mem.eql(u8, cmd, "room-state")) { ... }
```

```zig
pub fn renderToDeviceSummaries(writer: anytype, rows: []const ToDeviceSummary, mode: OutputMode) !void { ... }
pub fn renderRoomStateSummaries(writer: anytype, rows: []const RoomStateSummary, mode: OutputMode) !void { ... }
```

- [ ] **Step 5: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/matrix/store.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_render.zig src/unseal/runtime/ops_surface.zig src/unseal/ops.zig
git commit -m "feat: add matrix to-device and room-state inspection"
```

## Task 3: Enriched Runtime Status and Operator Markers

**Files:**
- Modify: `src/unseal/matrix/store.zig`
- Modify: `src/unseal/matrix/daemon.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/read.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for enriched runtime status**

```zig
test "Matrix runtime status reports undecryptable backlog and recent key events" {
    var store = try openTestStoreForOps();
    defer store.close();

    try store.recordSyncSuccess();
    try store.setOperatorMarkerUndecryptableRoomEvents(3);
    try store.setOperatorMarkerPendingDeviceKeyRefreshUsers(2);
    try store.setOperatorMarkerLastRoomKeyImportAt(1234);

    const status = try read_mod.readRuntimeStatus(&store, std.testing.allocator, 2000);
    defer status.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u32, 3), status.operator_summary.undecryptable_room_events);
    try std.testing.expectEqual(@as(u32, 2), status.operator_summary.pending_device_key_refresh_users);
}
```

- [ ] **Step 2: Persist operator-facing markers in store and daemon**

```zig
pub const OperatorSummary = struct {
    undecryptable_room_events: u32,
    pending_device_key_refresh_users: u32,
    last_room_key_import_at_ms: ?i64,
    last_room_key_withheld_at_ms: ?i64,
    last_room_key_request_at_ms: ?i64,
    last_device_key_refresh_failure_at_ms: ?i64,
};
```

```zig
try self.store.setOperatorMarkerPendingDeviceKeyRefreshUsers(@intCast(self.pending_device_key_refresh_users.items.len));
try self.store.setOperatorMarkerLastRoomKeyImportAt(std.time.milliTimestamp());
try self.store.setOperatorMarkerLastRoomKeyWithheldAt(std.time.milliTimestamp());
try self.store.setOperatorMarkerLastDeviceKeyRefreshFailureAt(std.time.milliTimestamp());
```

- [ ] **Step 3: Extend runtime status models and rendering**

```zig
pub const RuntimeStatus = struct {
    sync_status: SyncStatus,
    readiness: MatrixRuntimeReadiness,
    operator_summary: OperatorSummary,
};
```

```zig
try writer.writeAll(",\"operator_summary\":");
try renderOperatorSummaryJson(writer, status.operator_summary);
```

- [ ] **Step 4: Expose enriched `runtime-status` in CLI output**

```zig
try ops_render_mod.renderRuntimeStatus(writer, status, mode);
```

- [ ] **Step 5: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/matrix/store.zig src/unseal/matrix/daemon.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/read.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: enrich matrix runtime status for operators"
```

## Task 4: Repair Command Surface

**Files:**
- Create: `src/unseal/runtime/repair.zig`
- Modify: `src/unseal/matrix/client.zig`
- Modify: `src/unseal/crypto/key_manager.zig`
- Modify: `src/unseal/runtime/ops_models.zig`
- Modify: `src/unseal/runtime/ops_render.zig`
- Modify: `src/unseal/ops.zig`

- [ ] **Step 1: Add failing tests for repair command dispatch and result rendering**

```zig
test "ops repair refresh-device-keys renders structured success" {
    const result = try repair_mod.refreshDeviceKeys(
        std.testing.allocator,
        &key_manager,
        "@alice:hs",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("refresh-device-keys", result.action);
    try std.testing.expect(result.changed_state);
}

test "ops repair rotate-outbound-session clears current outbound Megolm state" {
    try repair_mod.rotateOutboundSession(std.testing.allocator, &key_manager, "!ops:hs");
}
```

- [ ] **Step 2: Create bounded repair helpers**

```zig
pub fn refreshDeviceKeys(...) !ops_models_mod.RepairResult { ... }
pub fn retryPendingA2D(...) !ops_models_mod.RepairResult { ... }
pub fn requestRoomKey(...) !ops_models_mod.RepairResult { ... }
pub fn resetOlmSession(...) !ops_models_mod.RepairResult { ... }
pub fn rotateOutboundSession(...) !ops_models_mod.RepairResult { ... }
```

- [ ] **Step 3: Add any missing client and key-manager entry points**

```zig
pub fn sendRoomKeyRequest(
    self: *MatrixClient,
    txn_id: []const u8,
    messages_json: []const u8,
) !void {
    try self.sendToDevice("m.room_key_request", txn_id, messages_json);
}
```

```zig
pub fn clearOutboundMegolmForRoom(self: *KeyManager, room_id: []const u8) !void { ... }
pub fn dropOlmSessionForSenderKey(self: *KeyManager, sender_key: []const u8) !void { ... }
```

- [ ] **Step 4: Add `repair` CLI parsing, rendering, and usage**

```zig
pub const Command = union(enum) {
    ...
    repair: struct {
        action: []const u8,
        arg1: ?[]const u8,
        arg2: ?[]const u8,
    },
};
```

```zig
\\  unseal ops repair refresh-device-keys <user-id>
\\  unseal ops repair retry-pending-a2d <sender-key> <session-id>
\\  unseal ops repair request-room-key <room-id> <session-id>
\\  unseal ops repair reset-olm-session <sender-key>
\\  unseal ops repair rotate-outbound-session <room-id>
```

- [ ] **Step 5: Run tests and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/runtime/repair.zig src/unseal/matrix/client.zig src/unseal/crypto/key_manager.zig src/unseal/runtime/ops_models.zig src/unseal/runtime/ops_render.zig src/unseal/ops.zig
git commit -m "feat: add matrix operator repair commands"
```

## Task 5: Final Integration Pass for Phase 1

**Files:**
- Modify: `src/unseal/ops.zig`
- Modify: `src/unseal/runtime/ops_surface.zig`
- Modify: `docs/superpowers/specs/2026-04-08-headless-matrix-runtime-roadmap-design.md`

- [ ] **Step 1: Add integration tests covering the full Phase 1 operator flow**

```zig
test "ops phase 1 surfaces operate on profile-scoped store without remote reads" { ... }
test "ops phase 1 repair commands remain explicit side-effecting actions" { ... }
test "ops phase 1 text output does not leak ciphertext for undecryptable events" { ... }
```

- [ ] **Step 2: Tighten CLI help text and read-only surface alignment**

```zig
pub fn printUsage(writer: anytype) !void {
    try writer.writeAll(
        \\Read commands:
        \\  unseal ops rooms [--json]
        \\  unseal ops members <room-id> [--json]
        \\  unseal ops history <room-id> [limit] [--json]
        \\  unseal ops room-state <room-id> [--json]
        \\  unseal ops devices [--json]
        \\  unseal ops verification-status [--json]
        \\  unseal ops to-device [filters...] [--json]
        \\  unseal ops runtime-status [--json]
        \\
        \\Repair commands:
        \\  unseal ops repair ...
    );
}
```

- [ ] **Step 3: Update the roadmap spec with Phase 1 completion notes**

```markdown
## Phase 1 completion notes

- local operator inspection is now available for devices, verification, to-device inbox, room state, and enriched runtime status
- repair commands are explicit and separated from read-only inspection
```

- [ ] **Step 4: Run full verification and commit**

Run:

```bash
zig build test --summary all
```

Expected:

```text
All tests pass with 0 failures and 0 leaks.
```

Commit:

```bash
git add src/unseal/ops.zig src/unseal/runtime/ops_surface.zig docs/superpowers/specs/2026-04-08-headless-matrix-runtime-roadmap-design.md
git commit -m "docs: close phase 1 matrix operator surface roadmap"
```
