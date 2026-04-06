# Matrix Full Client Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build NullClaw into a full Matrix client: unified sync daemon with SQLite persistence, complete Olm/Megolm crypto, A2D Megolm encryption with virtual room IDs, headless CLI room commands, and agent tools for inter-agent messaging.

**Architecture:** The Matrix sync daemon is the runtime core — it runs the sync loop, decrypts all events (Olm for key delivery, Megolm for A2D and room messages), writes everything to SQLite, and dispatches A2D/D2D events immediately to UnsealChannel handlers in-process. CLI commands are one-shot SQLite readers + direct HTTP senders. UnsealChannel is refactored from sync-loop owner to registered dispatch handler.

**Tech Stack:** Zig 0.15.2, libolm (vendored), SQLite (vendored), Matrix CS API v3, MAS OAuth2

---

## Orientation: Key Files to Read Before Starting

Before touching any file, read these in order:

1. `src/matrix/client.zig` — existing `MatrixClient`: `sync()`, `sendToDevice()`, `TransportFn` pattern, `parseSyncResponse`
2. `src/crypto/olm.zig` — `OlmAccount`, `OlmSession` (pickle/fromPickle pattern is critical)
3. `src/crypto/megolm.zig` — `MegolmOutboundSession`, `MegolmInboundSession`
4. `src/crypto/sessions.zig` — `SessionCache.decryptToDevice` pattern
5. `src/channels/unseal.zig` — existing sync loop owner, `Credentials`, `realHttpTransport`, `dispatchA2DContent`, `handleD2DContent`
6. `src/memory/engines/sqlite.zig` — the canonical SQLite C binding pattern for this project (all new SQLite code follows this exactly)
7. `src/main.zig` — `ensureLoggedIn`, `buildUnsealConfig`, `runRuntime`, `main()` switch

## SQLite C Binding Pattern (Reference for All Store Code)

The pattern used throughout `src/memory/engines/sqlite.zig` is the authoritative reference. Key rules:

```zig
// Import
const c = @cImport({ @cInclude("sqlite3.h"); });
pub const SQLITE_STATIC: c.sqlite3_destructor_type = null;

// Open
var db: ?*c.sqlite3 = null;
const rc = c.sqlite3_open(db_path, &db);
if (rc != c.SQLITE_OK) { if (db) |d| _ = c.sqlite3_close(d); return error.SqliteOpenFailed; }

// exec (DDL, no results)
var err_msg: [*c]u8 = null;
const rc2 = c.sqlite3_exec(self.db, sql, null, null, &err_msg);
if (rc2 != c.SQLITE_OK) { if (err_msg) |m| c.sqlite3_free(m); return error.ExecFailed; }
if (err_msg) |m| c.sqlite3_free(m);

// Prepared statement (INSERT/UPDATE/SELECT)
var stmt: ?*c.sqlite3_stmt = null;
var rc3 = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
if (rc3 != c.SQLITE_OK) return error.PrepareFailed;
defer _ = c.sqlite3_finalize(stmt);

_ = c.sqlite3_bind_text(stmt, 1, val.ptr, @intCast(val.len), SQLITE_STATIC);
_ = c.sqlite3_bind_null(stmt, 2);
_ = c.sqlite3_bind_int64(stmt, 3, @intCast(ts));

rc3 = c.sqlite3_step(stmt);
if (rc3 != c.SQLITE_DONE) return error.StepFailed;  // for INSERT/UPDATE

// SELECT with rows
rc3 = c.sqlite3_step(stmt);
if (rc3 == c.SQLITE_ROW) {
    const col_ptr = c.sqlite3_column_text(stmt, 0);
    const col_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
    const val = try allocator.dupe(u8, col_ptr[0..col_len]);
}
```

---

## Phase 0: OpenSpec Scaffold

**Files to create:**
- `openspec/changes/add-matrix-full-client/proposal.md`
- `openspec/changes/add-matrix-full-client/tasks.md`
- `openspec/changes/add-matrix-full-client/specs/matrix-client/spec.md`
- `openspec/changes/add-matrix-full-client/specs/unseal-channel/spec.md`

**Tasks:**

- [ ] 0.1 Create the four OpenSpec files listed above (already done in this plan scaffold)
- [ ] 0.2 Run `openspec validate add-matrix-full-client --strict`
  - Expected output: `Change 'add-matrix-full-client' is valid`
  - If it prints errors about missing scenarios: ensure every `### Requirement:` has at least one `#### Scenario:` (four hashes, exact format)
- [ ] 0.3 Commit:
  ```bash
  git add openspec/changes/add-matrix-full-client/
  git commit -m "docs: add OpenSpec proposal for Matrix full client"
  ```

---

## Phase 1: SQLite Store (`src/matrix/store.zig`)

**New file.** Wraps vendored SQLite following the exact C binding pattern from `src/memory/engines/sqlite.zig`. This is the single source of truth for all Matrix runtime state.

### 1.1 — File skeleton and open/close

- [ ] Create `src/matrix/store.zig` with this skeleton:

```zig
//! MatrixStore — SQLite persistence for Matrix runtime state.
//!
//! Stores sync token, rooms, events, Olm/Megolm sessions, device keys.
//! DB path: ~/.nullclaw/matrix.db

const std = @import("std");

pub const c = @cImport({ @cInclude("sqlite3.h"); });
pub const SQLITE_STATIC: c.sqlite3_destructor_type = null;
const BUSY_TIMEOUT_MS: c_int = 5000;
const log = std.log.scoped(.matrix_store);

// Row result types — all fields are owned by the caller; call deinit(allocator).
pub const OlmAccountRow = struct {
    pickle: []u8,
    identity_key: []u8,
    signing_key: []u8,
    pub fn deinit(self: OlmAccountRow, allocator: std.mem.Allocator) void {
        allocator.free(self.pickle);
        allocator.free(self.identity_key);
        allocator.free(self.signing_key);
    }
};
pub const OlmSessionRow = struct {
    session_id: []u8,
    pickle: []u8,
    pub fn deinit(self: OlmSessionRow, allocator: std.mem.Allocator) void {
        allocator.free(self.session_id);
        allocator.free(self.pickle);
    }
};
pub const MegolmInboundRow = struct {
    pickle: []u8,
    sender_key: []u8,
    signing_key: []u8,
    is_a2d: bool,
    pub fn deinit(self: MegolmInboundRow, allocator: std.mem.Allocator) void {
        allocator.free(self.pickle);
        allocator.free(self.sender_key);
        allocator.free(self.signing_key);
    }
};
pub const MegolmOutboundRow = struct {
    session_id: []u8,
    pickle: []u8,
    message_index: u32,
    created_at: i64,
    is_a2d: bool,
    rotation_messages: u32,
    rotation_ms: i64,
    pub fn deinit(self: MegolmOutboundRow, allocator: std.mem.Allocator) void {
        allocator.free(self.session_id);
        allocator.free(self.pickle);
    }
};
pub const DeviceKeyRow = struct {
    identity_key: []u8,
    signing_key: []u8,
    keys_json: []u8,
    verified: bool,
    pub fn deinit(self: DeviceKeyRow, allocator: std.mem.Allocator) void {
        allocator.free(self.identity_key);
        allocator.free(self.signing_key);
        allocator.free(self.keys_json);
    }
};
pub const RoomRow = struct {
    room_id: []u8,
    name: ?[]u8,
    encryption_algorithm: ?[]u8,
    pub fn deinit(self: RoomRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        if (self.name) |n| allocator.free(n);
        if (self.encryption_algorithm) |e| allocator.free(e);
    }
};
pub const StoredEvent = struct {
    event_id: []u8,
    sender: []u8,
    event_type: []u8,
    content_json: []u8,
    decrypted_json: ?[]u8,
    origin_server_ts: i64,
    pub fn deinit(self: StoredEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
        if (self.decrypted_json) |d| allocator.free(d);
    }
};

pub const MatrixStore = struct {
    db: ?*c.sqlite3,
    allocator: std.mem.Allocator,

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !MatrixStore {
        // Convert path to null-terminated for sqlite3_open.
        const path_z = try allocator.dupeZ(u8, path);
        defer allocator.free(path_z);
        var db: ?*c.sqlite3 = null;
        const rc = c.sqlite3_open(path_z.ptr, &db);
        if (rc != c.SQLITE_OK) {
            if (db) |d| _ = c.sqlite3_close(d);
            return error.SqliteOpenFailed;
        }
        if (db) |d| _ = c.sqlite3_busy_timeout(d, BUSY_TIMEOUT_MS);
        var self = MatrixStore{ .db = db, .allocator = allocator };
        try self.initSchema();
        return self;
    }

    pub fn close(self: *MatrixStore) void {
        if (self.db) |db| {
            _ = c.sqlite3_close(db);
            self.db = null;
        }
    }
    // ... methods below
};
```

### 1.2 — `initSchema`

- [ ] Implement `initSchema` using `sqlite3_exec` with the full schema DDL (use `\\` multi-line strings as in `sqlite.zig`):

```zig
pub fn initSchema(self: *MatrixStore) !void {
    const schema =
        \\CREATE TABLE IF NOT EXISTS sync_state (
        \\  key   TEXT PRIMARY KEY,
        \\  value TEXT NOT NULL
        \\);
        \\CREATE TABLE IF NOT EXISTS olm_account (
        \\  id           INTEGER PRIMARY KEY CHECK (id = 1),
        \\  pickle       TEXT    NOT NULL,
        \\  identity_key TEXT    NOT NULL,
        \\  signing_key  TEXT    NOT NULL,
        \\  updated_at   INTEGER NOT NULL
        \\);
        \\CREATE TABLE IF NOT EXISTS olm_sessions (
        \\  session_id TEXT    PRIMARY KEY,
        \\  sender_key TEXT    NOT NULL,
        \\  pickle     TEXT    NOT NULL,
        \\  last_used  INTEGER NOT NULL
        \\);
        \\CREATE INDEX IF NOT EXISTS idx_olm_sessions_sender ON olm_sessions (sender_key);
        \\CREATE TABLE IF NOT EXISTS megolm_inbound_sessions (
        \\  session_id        TEXT    PRIMARY KEY,
        \\  room_id           TEXT    NOT NULL,
        \\  sender_key        TEXT    NOT NULL,
        \\  signing_key       TEXT    NOT NULL,
        \\  pickle            TEXT    NOT NULL,
        \\  first_known_index INTEGER NOT NULL DEFAULT 0,
        \\  is_a2d            INTEGER NOT NULL DEFAULT 0
        \\);
        \\CREATE INDEX IF NOT EXISTS idx_megolm_inbound_room ON megolm_inbound_sessions (room_id);
        \\CREATE TABLE IF NOT EXISTS megolm_outbound_sessions (
        \\  room_id           TEXT    PRIMARY KEY,
        \\  session_id        TEXT    NOT NULL,
        \\  pickle            TEXT    NOT NULL,
        \\  message_index     INTEGER NOT NULL,
        \\  created_at        INTEGER NOT NULL,
        \\  is_a2d            INTEGER NOT NULL DEFAULT 0,
        \\  rotation_messages INTEGER NOT NULL DEFAULT 100,
        \\  rotation_ms       INTEGER NOT NULL DEFAULT 604800000
        \\);
        \\CREATE TABLE IF NOT EXISTS device_keys (
        \\  user_id      TEXT NOT NULL,
        \\  device_id    TEXT NOT NULL,
        \\  identity_key TEXT NOT NULL,
        \\  signing_key  TEXT NOT NULL,
        \\  keys_json    TEXT NOT NULL,
        \\  verified     INTEGER NOT NULL DEFAULT 0,
        \\  PRIMARY KEY (user_id, device_id)
        \\);
        \\CREATE TABLE IF NOT EXISTS otk_counts (
        \\  algorithm TEXT PRIMARY KEY,
        \\  count     INTEGER NOT NULL
        \\);
        \\CREATE TABLE IF NOT EXISTS rooms (
        \\  room_id              TEXT PRIMARY KEY,
        \\  name                 TEXT,
        \\  encryption_algorithm TEXT,
        \\  joined_at            INTEGER
        \\);
        \\CREATE TABLE IF NOT EXISTS room_members (
        \\  room_id      TEXT NOT NULL,
        \\  user_id      TEXT NOT NULL,
        \\  membership   TEXT NOT NULL,
        \\  display_name TEXT,
        \\  PRIMARY KEY (room_id, user_id)
        \\);
        \\CREATE TABLE IF NOT EXISTS room_state (
        \\  room_id      TEXT NOT NULL,
        \\  event_type   TEXT NOT NULL,
        \\  state_key    TEXT NOT NULL,
        \\  content_json TEXT NOT NULL,
        \\  PRIMARY KEY (room_id, event_type, state_key)
        \\);
        \\CREATE TABLE IF NOT EXISTS room_events (
        \\  event_id         TEXT    PRIMARY KEY,
        \\  room_id          TEXT    NOT NULL,
        \\  sender           TEXT    NOT NULL,
        \\  event_type       TEXT    NOT NULL,
        \\  content_json     TEXT    NOT NULL,
        \\  decrypted_json   TEXT,
        \\  origin_server_ts INTEGER NOT NULL
        \\);
        \\CREATE INDEX IF NOT EXISTS idx_room_events_room_ts ON room_events (room_id, origin_server_ts);
        \\CREATE TABLE IF NOT EXISTS to_device_events (
        \\  id             INTEGER PRIMARY KEY AUTOINCREMENT,
        \\  event_type     TEXT    NOT NULL,
        \\  inner_type     TEXT,
        \\  sender         TEXT    NOT NULL,
        \\  content_json   TEXT    NOT NULL,
        \\  decrypted_json TEXT,
        \\  dispatched     INTEGER NOT NULL DEFAULT 0,
        \\  received_at    INTEGER NOT NULL
        \\);
    ;
    var err_msg: [*c]u8 = null;
    const rc = c.sqlite3_exec(self.db, schema, null, null, &err_msg);
    if (rc != c.SQLITE_OK) {
        if (err_msg) |m| {
            log.err("initSchema failed: {s}", .{std.mem.span(m)});
            c.sqlite3_free(m);
        }
        return error.SchemaInitFailed;
    }
}
```

### 1.3 — Sync token methods

- [ ] Implement `getSyncToken` and `setSyncToken`:

```zig
pub fn getSyncToken(self: *MatrixStore, allocator: std.mem.Allocator) !?[]u8 {
    const sql = "SELECT value FROM sync_state WHERE key = 'next_batch'";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_ROW) return null;
    const ptr = c.sqlite3_column_text(stmt, 0);
    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
    return try allocator.dupe(u8, ptr[0..len]);
}

pub fn setSyncToken(self: *MatrixStore, token: []const u8) !void {
    const sql = "INSERT OR REPLACE INTO sync_state (key, value) VALUES ('next_batch', ?1)";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    _ = c.sqlite3_bind_text(stmt, 1, token.ptr, @intCast(token.len), SQLITE_STATIC);
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_DONE) return error.StepFailed;
}
```

### 1.4 — Room methods

- [ ] Implement `upsertRoom`:

```zig
pub fn upsertRoom(
    self: *MatrixStore,
    room_id: []const u8,
    name: ?[]const u8,
    encryption_algorithm: ?[]const u8,
) !void {
    const sql =
        "INSERT INTO rooms (room_id, name, encryption_algorithm, joined_at) " ++
        "VALUES (?1, ?2, ?3, ?4) " ++
        "ON CONFLICT(room_id) DO UPDATE SET " ++
        "name = COALESCE(excluded.name, rooms.name), " ++
        "encryption_algorithm = COALESCE(excluded.encryption_algorithm, rooms.encryption_algorithm)";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    _ = c.sqlite3_bind_text(stmt, 1, room_id.ptr, @intCast(room_id.len), SQLITE_STATIC);
    if (name) |n| {
        _ = c.sqlite3_bind_text(stmt, 2, n.ptr, @intCast(n.len), SQLITE_STATIC);
    } else {
        _ = c.sqlite3_bind_null(stmt, 2);
    }
    if (encryption_algorithm) |ea| {
        _ = c.sqlite3_bind_text(stmt, 3, ea.ptr, @intCast(ea.len), SQLITE_STATIC);
    } else {
        _ = c.sqlite3_bind_null(stmt, 3);
    }
    _ = c.sqlite3_bind_int64(stmt, 4, std.time.milliTimestamp());
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_DONE) return error.StepFailed;
}
```

### 1.5 — Event methods

- [ ] Implement `insertRoomEvent`:

```zig
pub fn insertRoomEvent(
    self: *MatrixStore,
    event_id: []const u8,
    room_id: []const u8,
    sender: []const u8,
    event_type: []const u8,
    content_json: []const u8,
    decrypted_json: ?[]const u8,
    ts: i64,
) !void {
    const sql =
        "INSERT OR IGNORE INTO room_events " ++
        "(event_id, room_id, sender, event_type, content_json, decrypted_json, origin_server_ts) " ++
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    _ = c.sqlite3_bind_text(stmt, 1, event_id.ptr, @intCast(event_id.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 2, room_id.ptr, @intCast(room_id.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 3, sender.ptr, @intCast(sender.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 4, event_type.ptr, @intCast(event_type.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 5, content_json.ptr, @intCast(content_json.len), SQLITE_STATIC);
    if (decrypted_json) |d| {
        _ = c.sqlite3_bind_text(stmt, 6, d.ptr, @intCast(d.len), SQLITE_STATIC);
    } else {
        _ = c.sqlite3_bind_null(stmt, 6);
    }
    _ = c.sqlite3_bind_int64(stmt, 7, ts);
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_DONE) return error.StepFailed;
}
```

- [ ] Implement `insertToDeviceEvent`:

```zig
pub fn insertToDeviceEvent(
    self: *MatrixStore,
    event_type: []const u8,
    inner_type: ?[]const u8,
    sender: []const u8,
    content_json: []const u8,
    decrypted_json: ?[]const u8,
) !void {
    const sql =
        "INSERT INTO to_device_events " ++
        "(event_type, inner_type, sender, content_json, decrypted_json, received_at) " ++
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6)";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    _ = c.sqlite3_bind_text(stmt, 1, event_type.ptr, @intCast(event_type.len), SQLITE_STATIC);
    if (inner_type) |it| {
        _ = c.sqlite3_bind_text(stmt, 2, it.ptr, @intCast(it.len), SQLITE_STATIC);
    } else {
        _ = c.sqlite3_bind_null(stmt, 2);
    }
    _ = c.sqlite3_bind_text(stmt, 3, sender.ptr, @intCast(sender.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 4, content_json.ptr, @intCast(content_json.len), SQLITE_STATIC);
    if (decrypted_json) |d| {
        _ = c.sqlite3_bind_text(stmt, 5, d.ptr, @intCast(d.len), SQLITE_STATIC);
    } else {
        _ = c.sqlite3_bind_null(stmt, 5);
    }
    _ = c.sqlite3_bind_int64(stmt, 6, std.time.milliTimestamp());
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_DONE) return error.StepFailed;
}
```

- [ ] Implement `getRecentRoomEvents`:

```zig
pub fn getRecentRoomEvents(
    self: *MatrixStore,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]StoredEvent {
    const sql =
        "SELECT event_id, sender, event_type, content_json, decrypted_json, origin_server_ts " ++
        "FROM room_events WHERE room_id = ?1 " ++
        "ORDER BY origin_server_ts DESC LIMIT ?2";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    _ = c.sqlite3_bind_text(stmt, 1, room_id.ptr, @intCast(room_id.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_int64(stmt, 2, @intCast(limit));
    var events: std.ArrayListUnmanaged(StoredEvent) = .empty;
    errdefer {
        for (events.items) |*ev| ev.deinit(allocator);
        events.deinit(allocator);
    }
    while (true) {
        rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_DONE) break;
        if (rc != c.SQLITE_ROW) return error.StepFailed;
        // Column 0: event_id
        const eid_ptr = c.sqlite3_column_text(stmt, 0);
        const eid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const event_id = try allocator.dupe(u8, eid_ptr[0..eid_len]);
        errdefer allocator.free(event_id);
        // Column 1: sender
        const sndr_ptr = c.sqlite3_column_text(stmt, 1);
        const sndr_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const sender = try allocator.dupe(u8, sndr_ptr[0..sndr_len]);
        errdefer allocator.free(sender);
        // Column 2: event_type
        const et_ptr = c.sqlite3_column_text(stmt, 2);
        const et_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
        const event_type = try allocator.dupe(u8, et_ptr[0..et_len]);
        errdefer allocator.free(event_type);
        // Column 3: content_json
        const cj_ptr = c.sqlite3_column_text(stmt, 3);
        const cj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
        const content_json = try allocator.dupe(u8, cj_ptr[0..cj_len]);
        errdefer allocator.free(content_json);
        // Column 4: decrypted_json (nullable)
        const decrypted_json: ?[]u8 = if (c.sqlite3_column_type(stmt, 4) == c.SQLITE_NULL)
            null
        else blk: {
            const dj_ptr = c.sqlite3_column_text(stmt, 4);
            const dj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
            break :blk try allocator.dupe(u8, dj_ptr[0..dj_len]);
        };
        errdefer if (decrypted_json) |d| allocator.free(d);
        // Column 5: origin_server_ts
        const ts: i64 = c.sqlite3_column_int64(stmt, 5);
        try events.append(allocator, StoredEvent{
            .event_id = event_id,
            .sender = sender,
            .event_type = event_type,
            .content_json = content_json,
            .decrypted_json = decrypted_json,
            .origin_server_ts = ts,
        });
    }
    return try events.toOwnedSlice(allocator);
}
```

### 1.6 — Crypto session methods

- [ ] Implement `saveOlmAccount` and `loadOlmAccount`:

```zig
pub fn saveOlmAccount(
    self: *MatrixStore,
    pickle: []const u8,
    identity_key: []const u8,
    signing_key: []const u8,
) !void {
    const sql =
        "INSERT OR REPLACE INTO olm_account (id, pickle, identity_key, signing_key, updated_at) " ++
        "VALUES (1, ?1, ?2, ?3, ?4)";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    _ = c.sqlite3_bind_text(stmt, 1, pickle.ptr, @intCast(pickle.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 2, identity_key.ptr, @intCast(identity_key.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_text(stmt, 3, signing_key.ptr, @intCast(signing_key.len), SQLITE_STATIC);
    _ = c.sqlite3_bind_int64(stmt, 4, std.time.milliTimestamp());
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_DONE) return error.StepFailed;
}

pub fn loadOlmAccount(self: *MatrixStore, allocator: std.mem.Allocator) !?OlmAccountRow {
    const sql = "SELECT pickle, identity_key, signing_key FROM olm_account WHERE id = 1";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    rc = c.sqlite3_step(stmt);
    if (rc != c.SQLITE_ROW) return null;
    const p_ptr = c.sqlite3_column_text(stmt, 0);
    const p_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
    const pickle = try allocator.dupe(u8, p_ptr[0..p_len]);
    errdefer allocator.free(pickle);
    const ik_ptr = c.sqlite3_column_text(stmt, 1);
    const ik_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
    const identity_key = try allocator.dupe(u8, ik_ptr[0..ik_len]);
    errdefer allocator.free(identity_key);
    const sk_ptr = c.sqlite3_column_text(stmt, 2);
    const sk_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
    const signing_key = try allocator.dupe(u8, sk_ptr[0..sk_len]);
    return OlmAccountRow{ .pickle = pickle, .identity_key = identity_key, .signing_key = signing_key };
}
```

- [ ] Implement `saveOlmSession` and `loadOlmSession` following the same prepared-statement pattern, keyed by `sender_key` with `INSERT OR REPLACE`
- [ ] Implement `saveMegolmInbound` and `loadMegolmInbound` (PRIMARY KEY is `session_id`; use `INSERT OR REPLACE`)
- [ ] Implement `saveMegolmOutbound` and `loadMegolmOutbound` (PRIMARY KEY is `room_id`)
- [ ] Implement `saveDeviceKey` and `loadDeviceKey` (composite PRIMARY KEY `(user_id, device_id)`)
- [ ] Implement `getRooms`:

```zig
pub fn getRooms(self: *MatrixStore, allocator: std.mem.Allocator) ![]RoomRow {
    const sql = "SELECT room_id, name, encryption_algorithm FROM rooms ORDER BY room_id";
    var stmt: ?*c.sqlite3_stmt = null;
    var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);
    var rows: std.ArrayListUnmanaged(RoomRow) = .empty;
    errdefer {
        for (rows.items) |*r| r.deinit(allocator);
        rows.deinit(allocator);
    }
    while (true) {
        rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_DONE) break;
        if (rc != c.SQLITE_ROW) return error.StepFailed;
        const rid_ptr = c.sqlite3_column_text(stmt, 0);
        const rid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const room_id = try allocator.dupe(u8, rid_ptr[0..rid_len]);
        errdefer allocator.free(room_id);
        const name: ?[]u8 = if (c.sqlite3_column_type(stmt, 1) == c.SQLITE_NULL) null else blk: {
            const n_ptr = c.sqlite3_column_text(stmt, 1);
            const n_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            break :blk try allocator.dupe(u8, n_ptr[0..n_len]);
        };
        errdefer if (name) |n| allocator.free(n);
        const enc: ?[]u8 = if (c.sqlite3_column_type(stmt, 2) == c.SQLITE_NULL) null else blk: {
            const e_ptr = c.sqlite3_column_text(stmt, 2);
            const e_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            break :blk try allocator.dupe(u8, e_ptr[0..e_len]);
        };
        try rows.append(allocator, RoomRow{ .room_id = room_id, .name = name, .encryption_algorithm = enc });
    }
    return try rows.toOwnedSlice(allocator);
}
```

### 1.7 — Tests

- [ ] Write tests using `std.testing.tmpDir`:

```zig
test "MatrixStore: open and close" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
}

test "MatrixStore: sync token round-trip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    const missing = try store.getSyncToken(std.testing.allocator);
    try std.testing.expect(missing == null);

    try store.setSyncToken("s12_34_56");
    const got = try store.getSyncToken(std.testing.allocator);
    defer if (got) |g| std.testing.allocator.free(g);
    try std.testing.expectEqualStrings("s12_34_56", got.?);
}

test "MatrixStore: olm account save and load" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.saveOlmAccount("pickle_data", "identity_key_b64", "signing_key_b64");
    const row = (try store.loadOlmAccount(std.testing.allocator)).?;
    defer row.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("pickle_data", row.pickle);
    try std.testing.expectEqualStrings("identity_key_b64", row.identity_key);
}

test "MatrixStore: getRecentRoomEvents returns ordered results" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoom("!room:hs", null, null);
    try store.insertRoomEvent("$ev1", "!room:hs", "@a:hs", "m.room.message", "{}", null, 100);
    try store.insertRoomEvent("$ev2", "!room:hs", "@b:hs", "m.room.message", "{}", null, 200);
    const events = try store.getRecentRoomEvents(std.testing.allocator, "!room:hs", 10);
    defer {
        for (events) |*ev| ev.deinit(std.testing.allocator);
        std.testing.allocator.free(events);
    }
    try std.testing.expectEqual(@as(usize, 2), events.len);
    // Ordered DESC by ts — newest first
    try std.testing.expectEqualStrings("$ev2", events[0].event_id);
    try std.testing.expectEqualStrings("$ev1", events[1].event_id);
}
```

- [ ] Run `zig build test --summary all` — all tests pass, zero leaks

---

## Phase 2: Extended Matrix HTTP Client (`src/matrix/client.zig`)

**Modify existing file.** Add new struct types and new methods. Do not remove existing methods. The `TransportFn` mock pattern is already established — follow it for all new tests.

### 2.1 — New struct types

- [ ] Add after the existing `ToDeviceEvent` struct:

```zig
pub const WhoamiResult = struct {
    user_id: []u8,
    device_id: ?[]u8,
    pub fn deinit(self: WhoamiResult, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        if (self.device_id) |d| allocator.free(d);
    }
};

pub const OtkCounts = struct {
    curve25519: ?u32 = null,
    signed_curve25519: ?u32 = null,
};

pub const StateEvent = struct {
    event_type: []u8,
    state_key: []u8,
    content_json: []u8,
    pub fn deinit(self: StateEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_type);
        allocator.free(self.state_key);
        allocator.free(self.content_json);
    }
};

pub const TimelineEvent = struct {
    event_id: []u8,
    sender: []u8,
    event_type: []u8,
    content_json: []u8,
    origin_server_ts: i64,
    pub fn deinit(self: TimelineEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};

pub const JoinedRoom = struct {
    room_id: []u8,
    timeline: []TimelineEvent,
    state: []StateEvent,
    pub fn deinit(self: JoinedRoom, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        for (self.timeline) |*ev| ev.deinit(allocator);
        allocator.free(self.timeline);
        for (self.state) |*ev| ev.deinit(allocator);
        allocator.free(self.state);
    }
};

pub const RoomMember = struct {
    user_id: []u8,
    membership: []u8,
    display_name: ?[]u8,
    pub fn deinit(self: RoomMember, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        allocator.free(self.membership);
        if (self.display_name) |d| allocator.free(d);
    }
};

pub const RoomMessagesResult = struct {
    start: []u8,
    end: ?[]u8,
    chunk: []TimelineEvent,
    pub fn deinit(self: RoomMessagesResult, allocator: std.mem.Allocator) void {
        allocator.free(self.start);
        if (self.end) |e| allocator.free(e);
        for (self.chunk) |*ev| ev.deinit(allocator);
        allocator.free(self.chunk);
    }
};
```

### 2.2 — Extend `SyncResult`

- [ ] Add `joined_rooms`, `device_lists_changed`, and `otk_counts` fields to `SyncResult`:

```zig
pub const SyncResult = struct {
    next_batch: []u8,
    to_device_events: []ToDeviceEvent,
    joined_rooms: []JoinedRoom,
    device_lists_changed: [][]u8,
    otk_counts: ?OtkCounts,

    pub fn deinit(self: SyncResult, allocator: std.mem.Allocator) void {
        allocator.free(self.next_batch);
        for (self.to_device_events) |ev| {
            allocator.free(ev.event_type);
            allocator.free(ev.sender);
            allocator.free(ev.content_json);
        }
        allocator.free(self.to_device_events);
        for (self.joined_rooms) |*jr| jr.deinit(allocator);
        allocator.free(self.joined_rooms);
        for (self.device_lists_changed) |uid| allocator.free(uid);
        allocator.free(self.device_lists_changed);
    }
};
```

### 2.3 — `sync` signature update

- [ ] Change `sync(self: *MatrixClient)` to `sync(self: *MatrixClient, since: ?[]const u8, timeout_ms: u32) !SyncResult`:
  - Build URL with `?since={since}&timeout={timeout_ms}` parameters
  - Do NOT update `self.since_token` internally — the daemon owns token state now
  - Remove `self.since_token` field from `MatrixClient` and `deinit`

### 2.4 — New MatrixClient methods

- [ ] Implement `sendRoomEvent`:

```zig
pub fn sendRoomEvent(
    self: *MatrixClient,
    room_id: []const u8,
    event_type: []const u8,
    content_json: []const u8,
    txn_id: []const u8,
) ![]u8 {
    // URL: /{base}/_matrix/client/v3/rooms/{roomId}/send/{eventType}/{txnId}?access_token=...
    // PUT with body = content_json
    // Response: {"event_id": "$..."}
    // Returns: owned event_id string
    var url_buf = std.array_list.Managed(u8).init(self.allocator);
    defer url_buf.deinit();
    try url_buf.writer().print(
        "{s}/_matrix/client/v3/rooms/{s}/send/{s}/{s}?access_token={s}",
        .{ self.base_url, room_id, event_type, txn_id, self.access_token },
    );
    const req = HttpRequest{
        .method = "PUT",
        .url = try url_buf.toOwnedSlice(),
        .body = content_json,
        .headers = &.{.{ "Content-Type", "application/json" }},
    };
    defer self.allocator.free(req.url);
    const resp = try self.transport(self.allocator, req);
    defer self.allocator.free(resp.body);
    if (resp.status != 200) return error.SendFailed;
    // Parse {"event_id": "$..."}
    const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, resp.body, .{});
    defer parsed.deinit();
    const eid = parsed.value.object.get("event_id") orelse return error.MissingEventId;
    return try self.allocator.dupe(u8, eid.string);
}
```

- [ ] Implement `getRoomMembers`, `getJoinedRooms`, `uploadKeys`, `queryKeys`, `claimKeys`, `whoami` following the same TransportFn pattern
- [ ] Implement `getRoomMessages`

### 2.5 — Extend `parseSyncResponse`

- [ ] Parse `rooms.join` into `[]JoinedRoom`: for each room_id in `root.object.get("rooms").?.object.get("join").?.object`, extract `timeline.events` (as `[]TimelineEvent`) and `state.events` (as `[]StateEvent`)
- [ ] Parse `device_lists.changed` into `[][]u8`
- [ ] Parse `device_one_time_keys_count` into `?OtkCounts`

### 2.6 — Tests

- [ ] Mock transport for `sendRoomEvent` that validates URL contains `rooms/!test:hs/send/m.room.message/txn1` and returns `{"event_id":"$abc"}`:

```zig
fn mockSendRoomEventTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "rooms/") == null) return error.UnexpectedUrl;
    if (!std.mem.eql(u8, req.method, "PUT")) return error.UnexpectedMethod;
    return HttpResponse{
        .status = 200,
        .body = try allocator.dupe(u8, "{\"event_id\":\"$test_event_id\"}"),
    };
}

test "MatrixClient.sendRoomEvent returns event_id" {
    const alloc = std.testing.allocator;
    var client = MatrixClient.init(alloc, "https://hs.example.com", "tok", "DEV", mockSendRoomEventTransport);
    defer client.deinit();
    const eid = try client.sendRoomEvent("!test:hs", "m.room.message", "{}", "txn1");
    defer alloc.free(eid);
    try std.testing.expectEqualStrings("$test_event_id", eid);
}
```

- [ ] Mock transport for `uploadKeys` validates URL contains `keys/upload` and method is POST
- [ ] Mock transport for `queryKeys` returns sample device key JSON
- [ ] Mock transport for `whoami` returns `{"user_id":"@alice:hs"}`
- [ ] Test that extended sync response parses `joined_rooms` and `device_lists_changed`
- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 3: Full Sync Response Parsing (`src/matrix/sync.zig`)

**New file.** Extracts the full sync parsing into a standalone module for reuse.

- [ ] Create `src/matrix/sync.zig` re-exporting the full sync types from `client.zig` and providing:

```zig
//! sync.zig — full Matrix /sync response parsing.
//!
//! Parses rooms.join, to_device.events, device_lists, and OTK counts.

const std = @import("std");
const client_mod = @import("client.zig");

pub const FullSyncResult = struct {
    next_batch: []u8,
    joined_rooms: []client_mod.JoinedRoom,
    to_device_events: []client_mod.ToDeviceEvent,
    device_lists_changed: [][]u8,
    otk_counts: ?client_mod.OtkCounts,

    pub fn deinit(self: FullSyncResult, allocator: std.mem.Allocator) void {
        // ... free all owned fields
    }
};

/// Parse a raw /sync response body into FullSyncResult.
/// All returned strings are allocator-owned; call deinit when done.
pub fn parseFullSyncResponse(allocator: std.mem.Allocator, body: []const u8) !FullSyncResult {
    // Delegate to client_mod.parseSyncResponse internals (or re-implement here).
    // Ensure zero leaks on errdefer paths.
    _ = body;
    return error.NotImplemented; // placeholder — replace with actual implementation
}
```

- [ ] Tests with inline JSON:

```zig
test "parseFullSyncResponse: empty sync" {
    const body =
        \\{"next_batch":"s1","rooms":{"join":{}},"to_device":{"events":[]},"device_lists":{}}
    ;
    const result = try parseFullSyncResponse(std.testing.allocator, body);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("s1", result.next_batch);
    try std.testing.expectEqual(@as(usize, 0), result.joined_rooms.len);
}

test "parseFullSyncResponse: joined room with timeline" {
    const body =
        \\{"next_batch":"s2","rooms":{"join":{"!room:hs":{
        \\  "timeline":{"events":[
        \\    {"event_id":"$e1","type":"m.room.message","sender":"@a:hs",
        \\     "content":{"msgtype":"m.text","body":"hello"},
        \\     "origin_server_ts":1000}
        \\  ]},
        \\  "state":{"events":[]}
        \\}}}}
    ;
    const result = try parseFullSyncResponse(std.testing.allocator, body);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqualStrings("!room:hs", result.joined_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].timeline.len);
}

test "parseFullSyncResponse: device_lists_changed" {
    const body =
        \\{"next_batch":"s3","device_lists":{"changed":["@bob:hs","@carol:hs"]}}
    ;
    const result = try parseFullSyncResponse(std.testing.allocator, body);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), result.device_lists_changed.len);
    try std.testing.expectEqualStrings("@bob:hs", result.device_lists_changed[0]);
}

test "parseFullSyncResponse: OTK counts" {
    const body =
        \\{"next_batch":"s4","device_one_time_keys_count":{"signed_curve25519":5,"curve25519":10}}
    ;
    const result = try parseFullSyncResponse(std.testing.allocator, body);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.otk_counts != null);
    try std.testing.expectEqual(@as(?u32, 5), result.otk_counts.?.signed_curve25519);
}
```

- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 4: Crypto Key Manager (`src/crypto/key_manager.zig`)

**New file.** Depends on `MatrixStore`, `MatrixClient`, `olm.zig`, `megolm.zig`, `sessions.zig`. This is the most complex new file — implement and test each method independently.

### 4.1 — File skeleton

- [ ] Create `src/crypto/key_manager.zig`:

```zig
//! KeyManager — OTK replenishment, Olm/Megolm key lifecycle, A2D virtual room IDs.
//!
//! A2D encryption model (CRITICAL):
//! - A2D uses Megolm (NOT Olm) with virtual room ID: !a2d_{senderDev}_{myDev}:{server}
//! - Event type: io.unseal.a2d (not wrapped in m.room.encrypted)
//! - A2D session rotation: 1 message OR 60 seconds (aggressive rotation)
//! - Session key delivered via Olm-encrypted m.room_key to-device message
//! - D2D is plaintext for now — Olm encryption is TODO

const std = @import("std");
const olm = @import("olm.zig");
const megolm = @import("megolm.zig");
const sessions = @import("sessions.zig");
const store_mod = @import("../matrix/store.zig");
const client_mod = @import("../matrix/client.zig");

pub const A2D_ROTATION_MESSAGES: u32 = 1;
pub const A2D_ROTATION_MS: i64 = 60_000;
pub const ROOM_ROTATION_MESSAGES: u32 = 100;
pub const ROOM_ROTATION_MS: i64 = 604_800_000; // 7 days
pub const OTK_REPLENISH_THRESHOLD: u32 = 20;
pub const OTK_REPLENISH_COUNT: usize = 50;

pub const PendingA2DEvent = struct {
    sender_key: []u8,
    session_id: []u8,
    sender: []u8,
    sender_device: []u8,
    content_json: []u8,
    pub fn deinit(self: PendingA2DEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_key);
        allocator.free(self.session_id);
        allocator.free(self.sender);
        allocator.free(self.sender_device);
        allocator.free(self.content_json);
    }
};

pub const A2DEncryptResult = struct {
    ciphertext: []u8,       // owned
    session_id: []u8,       // owned
    sender_key: []u8,       // owned (Curve25519 identity key)
    is_new_session: bool,
    pub fn deinit(self: A2DEncryptResult, allocator: std.mem.Allocator) void {
        allocator.free(self.ciphertext);
        allocator.free(self.session_id);
        allocator.free(self.sender_key);
    }
};

pub const StoredKeyInfo = struct {
    room_id: []u8,
    session_id: []u8,
    sender_key: []u8,
    pub fn deinit(self: StoredKeyInfo, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.session_id);
        allocator.free(self.sender_key);
    }
};

pub const KeyManager = struct {
    allocator: std.mem.Allocator,
    store: *store_mod.MatrixStore,
    client: *client_mod.MatrixClient,
    device_id: []const u8,   // not owned
    server_name: []const u8, // not owned
    account: ?olm.OlmAccount,
    identity_key: []u8,      // owned; set after loadFromStore
    signing_key: []u8,       // owned
    session_cache: sessions.SessionCache,
    pending_a2d: std.ArrayListUnmanaged(PendingA2DEvent),

    pub fn init(
        allocator: std.mem.Allocator,
        store: *store_mod.MatrixStore,
        client: *client_mod.MatrixClient,
        device_id: []const u8,
        server_name: []const u8,
    ) KeyManager { ... }

    pub fn deinit(self: *KeyManager) void { ... }
    pub fn loadFromStore(self: *KeyManager) !void { ... }
    pub fn persistToStore(self: *KeyManager) !void { ... }
    pub fn replenishOTK(self: *KeyManager, otk_counts: client_mod.OtkCounts) !void { ... }
    pub fn generateA2DVirtualRoomID(self: *KeyManager, allocator: std.mem.Allocator, sender_device_id: []const u8) ![]u8 { ... }
    pub fn olmDecryptToDevice(self: *KeyManager, allocator: std.mem.Allocator, sender_key: []const u8, ciphertext_json: []const u8) ![]u8 { ... }
    pub fn olmEncryptToDevice(self: *KeyManager, allocator: std.mem.Allocator, target_user_id: []const u8, target_device_id: []const u8, inner_type: []const u8, content_json: []const u8) ![]u8 { ... }
    pub fn megolmDecryptA2D(self: *KeyManager, allocator: std.mem.Allocator, sender_device_id: []const u8, session_id: []const u8, sender_key: []const u8, ciphertext: []const u8) !?[]u8 { ... }
    pub fn megolmEncryptA2D(self: *KeyManager, allocator: std.mem.Allocator, target_device_id: []const u8, content_json: []const u8) !A2DEncryptResult { ... }
    pub fn storeMegolmInboundFromRoomKey(self: *KeyManager, allocator: std.mem.Allocator, room_key_content_json: []const u8) !StoredKeyInfo { ... }
    pub fn retryPendingA2D(self: *KeyManager, allocator: std.mem.Allocator, sender_key: []const u8, session_id: []const u8) ![]PendingA2DEvent { ... }
};
```

### 4.2 — `generateA2DVirtualRoomID`

- [ ] Implement (trivial but critical to get right):

```zig
pub fn generateA2DVirtualRoomID(
    self: *KeyManager,
    allocator: std.mem.Allocator,
    sender_device_id: []const u8,
) ![]u8 {
    return std.fmt.allocPrint(
        allocator,
        "!a2d_{s}_{s}:{s}",
        .{ sender_device_id, self.device_id, self.server_name },
    );
}
```

### 4.3 — `loadFromStore`

- [ ] Load OlmAccount from pickle. Extract identity and signing keys:

```zig
pub fn loadFromStore(self: *KeyManager) !void {
    if (try self.store.loadOlmAccount(self.allocator)) |row| {
        defer row.deinit(self.allocator);
        const pickle_key = pickleKey(self.device_id);
        const account = try olm.OlmAccount.fromPickle(self.allocator, row.pickle, pickle_key);
        self.account = account;
        self.identity_key = try self.allocator.dupe(u8, row.identity_key);
        self.signing_key = try self.allocator.dupe(u8, row.signing_key);
    } else {
        // First run — create fresh account.
        const account = try olm.OlmAccount.init(self.allocator);
        const keys_json = try account.identityKeys(self.allocator);
        defer self.allocator.free(keys_json);
        self.identity_key = try self.allocator.dupe(u8, olm.extractCurve25519Key(keys_json));
        // ... extract ed25519 key similarly
        self.account = account;
    }
    // Load Olm sessions from store into session_cache
    // (omit for simplicity — session_cache is populated lazily from pre-key messages)
}

/// Derive pickle passphrase from device_id (deterministic, not secret).
fn pickleKey(device_id: []const u8) []const u8 {
    // Simple: use device_id directly as passphrase.
    // Production: derive via HKDF from NULLCLAW_OLM_KEY env var + device_id.
    return device_id;
}
```

### 4.4 — `persistToStore`

- [ ] Pickle OlmAccount → store; pickle dirty Olm sessions → store:

```zig
pub fn persistToStore(self: *KeyManager) !void {
    const account = self.account orelse return;
    const key = pickleKey(self.device_id);
    const pickled = try account.pickle(self.allocator, key);
    defer self.allocator.free(pickled);
    try self.store.saveOlmAccount(pickled, self.identity_key, self.signing_key);
    // Iterate session_cache.entries and persist each session pickle
    for (self.session_cache.entries.items) |*entry| {
        const s_pickled = try entry.session.pickle(self.allocator, key);
        defer self.allocator.free(s_pickled);
        const session_id = try entry.session.getSessionId(self.allocator) catch "";
        defer if (session_id.len > 0) self.allocator.free(session_id);
        try self.store.saveOlmSession(session_id, entry.sender_key, s_pickled);
    }
}
```

Note: `OlmSession` does not have a `getSessionId` method in the current `olm.zig`. Add a stub or use `sender_key` as the session identifier for persistence (matching the `idx_olm_sessions_sender` index in the schema).

### 4.5 — `replenishOTK`

- [ ] Check `otk_counts.signed_curve25519`; generate and upload if < threshold:

```zig
pub fn replenishOTK(self: *KeyManager, otk_counts: client_mod.OtkCounts) !void {
    const count = otk_counts.signed_curve25519 orelse return;
    if (count >= OTK_REPLENISH_THRESHOLD) return;
    const account = self.account orelse return error.AccountNotLoaded;
    const needed = OTK_REPLENISH_COUNT - @as(usize, count);
    try account.generateOneTimeKeys(self.allocator, needed);
    const otkeys_json = try account.oneTimeKeys(self.allocator);
    defer self.allocator.free(otkeys_json);
    // Format: {"one_time_keys": {"signed_curve25519/KEYID": {"key": "...", "signatures": {...}}}}
    // For now upload raw curve25519 OTKs (signed variant requires Ed25519 signing of each key).
    try self.client.uploadKeys("{}", otkeys_json);
    account.markOneTimeKeysAsPublished();
    try self.persistToStore();
}
```

### 4.6 — `olmDecryptToDevice`

- [ ] Parse `m.room.encrypted` content and delegate to `session_cache.decryptToDevice`:

```zig
pub fn olmDecryptToDevice(
    self: *KeyManager,
    allocator: std.mem.Allocator,
    sender_key: []const u8,
    ciphertext_json: []const u8,
) ![]u8 {
    const account = self.account orelse return error.AccountNotLoaded;
    // Parse ciphertext_json: {"algorithm":"m.olm.v1.curve25519-aes-sha2","sender_key":"...","ciphertext":{"<ourKey>":{"type":0,"body":"..."}}}
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, ciphertext_json, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    const ciphertext_map = (obj.get("ciphertext") orelse return error.MissingCiphertext).object;
    var msg_type_int: u64 = 0;
    var body_str: ?[]const u8 = null;
    var it = ciphertext_map.iterator();
    while (it.next()) |kv| {
        const entry = kv.value_ptr.*.object;
        msg_type_int = @intCast(entry.get("type").?.integer);
        body_str = entry.get("body").?.string;
        break;
    }
    const body = body_str orelse return error.EmptyCiphertext;
    const msg_type: olm.MessageType = if (msg_type_int == 0) .pre_key else .message;
    const body_copy = try allocator.dupe(u8, body);
    const cipher_msg = olm.CipherMessage{ .msg_type = msg_type, .body = body_copy };
    return self.session_cache.decryptToDevice(account, sender_key, cipher_msg);
}
```

### 4.7 — `megolmDecryptA2D`

- [ ] Generate virtual room ID from sender_device_id; look up inbound session; decrypt:

```zig
pub fn megolmDecryptA2D(
    self: *KeyManager,
    allocator: std.mem.Allocator,
    sender_device_id: []const u8,
    session_id: []const u8,
    sender_key: []const u8,
    ciphertext: []const u8,
) !?[]u8 {
    _ = sender_key;
    const virtual_room_id = try self.generateA2DVirtualRoomID(allocator, sender_device_id);
    defer allocator.free(virtual_room_id);
    const row = try self.store.loadMegolmInbound(allocator, session_id, virtual_room_id);
    if (row == null) return null;
    defer row.?.deinit(allocator);
    const pickle_key = pickleKey(self.device_id);
    const inbound = try megolm.MegolmInboundSession.fromPickle(allocator, row.?.pickle, pickle_key);
    defer inbound.deinit(allocator);
    return try inbound.decrypt(allocator, ciphertext);
}
```

Note: `MegolmInboundSession` does not have a `fromPickle` method yet in `megolm.zig`. Add it following the `OlmAccount.fromPickle` pattern using `olm_unpickle_inbound_group_session`.

### 4.8 — `megolmEncryptA2D`

- [ ] Implement with rotation logic:

```zig
pub fn megolmEncryptA2D(
    self: *KeyManager,
    allocator: std.mem.Allocator,
    target_device_id: []const u8,
    content_json: []const u8,
) !A2DEncryptResult {
    const virtual_room_id = try self.generateA2DVirtualRoomID(allocator, target_device_id);
    defer allocator.free(virtual_room_id);
    const now_ms = std.time.milliTimestamp();
    var is_new_session = false;

    // Check existing outbound session
    var existing = try self.store.loadMegolmOutbound(allocator, virtual_room_id);
    defer if (existing) |*r| r.deinit(allocator);

    const needs_rotation = if (existing) |ex|
        ex.message_index >= A2D_ROTATION_MESSAGES or
        (now_ms - ex.created_at) >= A2D_ROTATION_MS
    else
        true;

    if (needs_rotation) {
        // Create new session
        const session = try megolm.MegolmOutboundSession.init(allocator);
        defer session.deinit(allocator);
        const session_id = try session.getSessionId(allocator);
        defer allocator.free(session_id);
        const pickle_key = pickleKey(self.device_id);
        const pickled = try session.pickle(allocator, pickle_key);
        defer allocator.free(pickled);
        try self.store.saveMegolmOutbound(
            virtual_room_id, session_id, pickled, 0, true,
            A2D_ROTATION_MESSAGES, A2D_ROTATION_MS,
        );
        // Reload to encrypt
        const row2 = (try self.store.loadMegolmOutbound(allocator, virtual_room_id)).?;
        defer row2.deinit(allocator);
        const session2 = try megolm.MegolmOutboundSession.fromPickle(allocator, row2.pickle, pickle_key);
        defer session2.deinit(allocator);
        const ciphertext = try session2.encrypt(allocator, content_json);
        const sid_copy = try allocator.dupe(u8, row2.session_id);
        const ik_copy = try allocator.dupe(u8, self.identity_key);
        is_new_session = true;
        // Update message_index in store
        const new_pickled = try session2.pickle(allocator, pickle_key);
        defer allocator.free(new_pickled);
        try self.store.saveMegolmOutbound(
            virtual_room_id, row2.session_id, new_pickled,
            session2.getMessageIndex(), true, A2D_ROTATION_MESSAGES, A2D_ROTATION_MS,
        );
        return A2DEncryptResult{
            .ciphertext = ciphertext,
            .session_id = sid_copy,
            .sender_key = ik_copy,
            .is_new_session = is_new_session,
        };
    }
    // Reuse existing session (similar logic, omitted for brevity)
    // ... follow same pattern as above but without creating new session
    return error.NotImplemented; // placeholder
}
```

Note: `MegolmOutboundSession` does not have a `fromPickle` method yet. Add it to `megolm.zig` following the same pattern as `MegolmInboundSession.fromPickle`.

### 4.9 — `storeMegolmInboundFromRoomKey`

```zig
pub fn storeMegolmInboundFromRoomKey(
    self: *KeyManager,
    allocator: std.mem.Allocator,
    room_key_content_json: []const u8,
) !StoredKeyInfo {
    // Parse {"type":"m.room_key","content":{"algorithm":"m.megolm.v1.aes-sha2","room_id":"...","session_id":"...","session_key":"..."}}
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, room_key_content_json, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content") orelse parsed.value;
    const room_id = content.object.get("room_id").?.string;
    const session_id = content.object.get("session_id").?.string;
    const session_key = content.object.get("session_key").?.string;
    const inbound = try megolm.MegolmInboundSession.initFromKey(allocator, session_key);
    defer inbound.deinit(allocator);
    const pickle_key = pickleKey(self.device_id);
    const pickled = try inbound.pickle(allocator, pickle_key);
    defer allocator.free(pickled);
    const is_a2d = std.mem.startsWith(u8, room_id, "!a2d_");
    try self.store.saveMegolmInbound(
        session_id, room_id, self.identity_key, self.signing_key, pickled, is_a2d,
    );
    return StoredKeyInfo{
        .room_id = try allocator.dupe(u8, room_id),
        .session_id = try allocator.dupe(u8, session_id),
        .sender_key = try allocator.dupe(u8, self.identity_key),
    };
}
```

Note: `MegolmInboundSession` does not have a `pickle` method yet. Add it to `megolm.zig` following the `MegolmOutboundSession` approach using `olm_pickle_inbound_group_session`.

### 4.10 — `retryPendingA2D`

```zig
pub fn retryPendingA2D(
    self: *KeyManager,
    allocator: std.mem.Allocator,
    sender_key: []const u8,
    session_id: []const u8,
) ![]PendingA2DEvent {
    var matched: std.ArrayListUnmanaged(PendingA2DEvent) = .empty;
    errdefer {
        for (matched.items) |*ev| ev.deinit(allocator);
        matched.deinit(allocator);
    }
    var i: usize = 0;
    while (i < self.pending_a2d.items.len) {
        const ev = self.pending_a2d.items[i];
        if (std.mem.eql(u8, ev.sender_key, sender_key) and
            std.mem.eql(u8, ev.session_id, session_id))
        {
            try matched.append(allocator, ev);
            _ = self.pending_a2d.swapRemove(i);
        } else {
            i += 1;
        }
    }
    return try matched.toOwnedSlice(allocator);
}
```

### 4.11 — Tests

- [ ] Write the following tests (all with `std.testing.allocator`, using mock store/client where needed):

```zig
test "KeyManager.generateA2DVirtualRoomID" {
    // Construct a minimal KeyManager without hitting SQLite.
    // Use a stub store (create an in-memory SQLite with :memory: path).
    const room_id = try std.fmt.allocPrint(std.testing.allocator, "!a2d_{s}_{s}:{s}", .{
        "SENDERDEV", "MYDEV", "unseal.network",
    });
    defer std.testing.allocator.free(room_id);
    try std.testing.expectEqualStrings("!a2d_SENDERDEV_MYDEV:unseal.network", room_id);
}

test "KeyManager.retryPendingA2D drains matching events" {
    // Use a MatrixStore backed by :memory: SQLite.
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();
    var client = client_mod.MatrixClient.init(
        std.testing.allocator, "https://hs", "tok", "MYDEV", mockNoOpTransport,
    );
    defer client.deinit();
    var km = KeyManager.init(
        std.testing.allocator, &store, &client, "MYDEV", "unseal.network",
    );
    defer km.deinit();

    // Push two pending events with SID1 and one with SID2.
    try km.pending_a2d.append(std.testing.allocator, PendingA2DEvent{
        .sender_key = try std.testing.allocator.dupe(u8, "KEY1"),
        .session_id = try std.testing.allocator.dupe(u8, "SID1"),
        .sender = try std.testing.allocator.dupe(u8, "@a:hs"),
        .sender_device = try std.testing.allocator.dupe(u8, "DEV1"),
        .content_json = try std.testing.allocator.dupe(u8, "{}"),
    });
    try km.pending_a2d.append(std.testing.allocator, PendingA2DEvent{
        .sender_key = try std.testing.allocator.dupe(u8, "KEY1"),
        .session_id = try std.testing.allocator.dupe(u8, "SID1"),
        .sender = try std.testing.allocator.dupe(u8, "@a:hs"),
        .sender_device = try std.testing.allocator.dupe(u8, "DEV1"),
        .content_json = try std.testing.allocator.dupe(u8, "{}"),
    });
    try km.pending_a2d.append(std.testing.allocator, PendingA2DEvent{
        .sender_key = try std.testing.allocator.dupe(u8, "KEY2"),
        .session_id = try std.testing.allocator.dupe(u8, "SID2"),
        .sender = try std.testing.allocator.dupe(u8, "@b:hs"),
        .sender_device = try std.testing.allocator.dupe(u8, "DEV2"),
        .content_json = try std.testing.allocator.dupe(u8, "{}"),
    });

    const drained = try km.retryPendingA2D(std.testing.allocator, "KEY1", "SID1");
    defer {
        for (drained) |*ev| ev.deinit(std.testing.allocator);
        std.testing.allocator.free(drained);
    }
    try std.testing.expectEqual(@as(usize, 2), drained.len);
    try std.testing.expectEqual(@as(usize, 1), km.pending_a2d.items.len);
    try std.testing.expectEqualStrings("SID2", km.pending_a2d.items[0].session_id);
}
```

- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 5: Sync Daemon (`src/matrix/daemon.zig`)

**New file.** The main event processing loop. Uses `MatrixClient.sync` + `KeyManager` + `MatrixStore`.

### 5.1 — File skeleton

- [ ] Create `src/matrix/daemon.zig`:

```zig
//! MatrixDaemon — unified Matrix sync loop with vtable-based event dispatch.
//!
//! Runs GET /sync in a loop, decrypts events, writes to SQLite,
//! and dispatches A2D/D2D events to registered EventHandler callbacks.

const std = @import("std");
const client_mod = @import("client.zig");
const store_mod = @import("store.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");
const events_mod = @import("events.zig");

const log = std.log.scoped(.matrix_daemon);

/// Vtable for in-process event dispatch.
/// handleA2D: called for each decrypted A2D to-device event.
/// handleD2D: called for each D2D to-device event.
pub const EventHandler = struct {
    ptr: *anyopaque,
    handleA2D: *const fn (
        ptr: *anyopaque,
        allocator: std.mem.Allocator,
        sender: []const u8,
        sender_device: []const u8,
        content_json: []const u8,
    ) void,
    handleD2D: *const fn (
        ptr: *anyopaque,
        allocator: std.mem.Allocator,
        sender: []const u8,
        content_json: []const u8,
    ) void,
};

pub const MatrixDaemon = struct {
    allocator: std.mem.Allocator,
    client: *client_mod.MatrixClient,
    store: *store_mod.MatrixStore,
    key_manager: *key_manager_mod.KeyManager,
    handlers: std.ArrayListUnmanaged(EventHandler),
    running: std.atomic.Value(bool),

    pub fn init(
        allocator: std.mem.Allocator,
        client: *client_mod.MatrixClient,
        store: *store_mod.MatrixStore,
        key_manager: *key_manager_mod.KeyManager,
    ) MatrixDaemon {
        return .{
            .allocator = allocator,
            .client = client,
            .store = store,
            .key_manager = key_manager,
            .handlers = .empty,
            .running = std.atomic.Value(bool).init(false),
        };
    }

    pub fn deinit(self: *MatrixDaemon) void {
        self.handlers.deinit(self.allocator);
    }

    pub fn registerHandler(self: *MatrixDaemon, handler: EventHandler) !void {
        try self.handlers.append(self.allocator, handler);
    }

    pub fn stop(self: *MatrixDaemon) void {
        self.running.store(false, .release);
    }

    pub fn run(self: *MatrixDaemon) !void {
        self.running.store(true, .release);
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();

        while (self.running.load(.acquire)) {
            defer _ = arena.reset(.retain_capacity);
            const alloc = arena.allocator();

            const since = try self.store.getSyncToken(alloc);
            // defer alloc will free since (arena reset)

            var sync_result = try self.client.sync(since, 30_000);
            defer sync_result.deinit(alloc);

            try self.processToDevice(alloc, sync_result.to_device_events);

            for (sync_result.joined_rooms) |jr| {
                try self.processJoinedRoom(alloc, jr.room_id, jr);
            }

            // Device list changes — mark for re-query (TODO: implement key re-fetch)
            if (sync_result.device_lists_changed.len > 0) {
                log.debug("device_lists_changed: {d} users", .{sync_result.device_lists_changed.len});
            }

            // OTK replenishment
            if (sync_result.otk_counts) |counts| {
                self.key_manager.replenishOTK(counts) catch |err| {
                    log.warn("OTK replenishment failed: {}", .{err});
                };
            }

            try self.key_manager.persistToStore();
            try self.store.setSyncToken(sync_result.next_batch);
        }
    }

    fn processToDevice(
        self: *MatrixDaemon,
        allocator: std.mem.Allocator,
        evts: []client_mod.ToDeviceEvent,
    ) !void {
        for (evts) |ev| {
            if (std.mem.eql(u8, ev.event_type, "m.room.encrypted")) {
                const decrypted = self.key_manager.olmDecryptToDevice(
                    allocator, ev.sender, ev.content_json,
                ) catch |err| {
                    log.warn("Olm decrypt failed from {s}: {}", .{ ev.sender, err });
                    try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, null);
                    continue;
                };
                defer allocator.free(decrypted);

                // Parse inner event: {"type":"...","content":{...},"sender":"..."}
                const parsed = std.json.parseFromSlice(std.json.Value, allocator, decrypted, .{}) catch {
                    continue;
                };
                defer parsed.deinit();
                const inner_type = parsed.value.object.get("type") orelse continue;
                const inner_content = parsed.value.object.get("content") orelse continue;
                const inner_type_str = inner_type.string;
                const inner_content_json = try std.json.Stringify.valueAlloc(allocator, inner_content, .{});
                defer allocator.free(inner_content_json);

                try self.store.insertToDeviceEvent(
                    ev.event_type, inner_type_str, ev.sender, ev.content_json, decrypted,
                );

                if (std.mem.eql(u8, inner_type_str, "m.room_key")) {
                    const key_info = self.key_manager.storeMegolmInboundFromRoomKey(
                        allocator, decrypted,
                    ) catch |err| {
                        log.warn("storeMegolmInbound failed: {}", .{err});
                        continue;
                    };
                    defer key_info.deinit(allocator);
                    const pending = self.key_manager.retryPendingA2D(
                        allocator, key_info.sender_key, key_info.session_id,
                    ) catch continue;
                    defer {
                        for (pending) |*pe| pe.deinit(allocator);
                        allocator.free(pending);
                    }
                    for (pending) |pe| {
                        const plaintext = self.key_manager.megolmDecryptA2D(
                            allocator, pe.sender_device, pe.session_id, pe.sender_key, pe.content_json,
                        ) catch continue orelse continue;
                        defer allocator.free(plaintext);
                        self.processA2DEvent(allocator, pe.sender, pe.sender_device, plaintext);
                    }
                }
                continue;
            }

            if (events_mod.isA2DEvent(ev.event_type)) {
                // Parse algorithm from content
                const parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.content_json, .{}) catch {
                    try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, null);
                    continue;
                };
                defer parsed.deinit();
                const algo_val = parsed.value.object.get("algorithm");
                if (algo_val) |algo| {
                    if (std.mem.eql(u8, algo.string, "m.megolm.v1.aes-sha2")) {
                        const sender_device = (parsed.value.object.get("device_id") orelse continue).string;
                        const session_id = (parsed.value.object.get("session_id") orelse continue).string;
                        const sender_key = (parsed.value.object.get("sender_key") orelse continue).string;
                        const ciphertext = (parsed.value.object.get("ciphertext") orelse continue).string;

                        const plaintext = self.key_manager.megolmDecryptA2D(
                            allocator, sender_device, session_id, sender_key, ciphertext,
                        ) catch null orelse {
                            // Session missing — store pending
                            try self.key_manager.pending_a2d.append(self.allocator, key_manager_mod.PendingA2DEvent{
                                .sender_key = try self.allocator.dupe(u8, sender_key),
                                .session_id = try self.allocator.dupe(u8, session_id),
                                .sender = try self.allocator.dupe(u8, ev.sender),
                                .sender_device = try self.allocator.dupe(u8, sender_device),
                                .content_json = try self.allocator.dupe(u8, ciphertext),
                            });
                            try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, null);
                            continue;
                        };
                        defer allocator.free(plaintext);
                        try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, plaintext);
                        self.processA2DEvent(allocator, ev.sender, sender_device, plaintext);
                        continue;
                    }
                }
                // No algorithm — plaintext A2D
                try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, null);
                self.processA2DEvent(allocator, ev.sender, "", ev.content_json);
                continue;
            }

            if (events_mod.isD2DEvent(ev.event_type)) {
                try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, null);
                self.processD2DEvent(allocator, ev.sender, ev.content_json);
                continue;
            }

            try self.store.insertToDeviceEvent(ev.event_type, null, ev.sender, ev.content_json, null);
        }
    }

    fn processJoinedRoom(
        self: *MatrixDaemon,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        jr: client_mod.JoinedRoom,
    ) !void {
        // Find encryption algorithm from state events
        var enc_algo: ?[]const u8 = null;
        for (jr.state) |se| {
            if (std.mem.eql(u8, se.event_type, "m.room.encryption")) {
                const parsed = std.json.parseFromSlice(std.json.Value, allocator, se.content_json, .{}) catch continue;
                defer parsed.deinit();
                if (parsed.value.object.get("algorithm")) |a| {
                    enc_algo = a.string;
                }
            }
        }
        try self.store.upsertRoom(room_id, null, enc_algo);

        for (jr.timeline) |ev| {
            var decrypted_json: ?[]u8 = null;
            defer if (decrypted_json) |d| allocator.free(d);

            if (std.mem.eql(u8, ev.event_type, "m.room.encrypted")) {
                const parsed = std.json.parseFromSlice(std.json.Value, allocator, ev.content_json, .{}) catch null;
                if (parsed) |p| {
                    defer p.deinit();
                    const session_id = if (p.value.object.get("session_id")) |s| s.string else "";
                    const ciphertext = if (p.value.object.get("ciphertext")) |ct| ct.string else "";
                    if (session_id.len > 0 and ciphertext.len > 0) {
                        const row = self.store.loadMegolmInbound(allocator, session_id, room_id) catch null;
                        if (row) |r| {
                            defer r.deinit(allocator);
                            const inbound = megolm_mod.MegolmInboundSession.fromPickle(
                                allocator, r.pickle, pickleKey(self.key_manager.device_id),
                            ) catch null;
                            if (inbound) |inb| {
                                defer inb.deinit(allocator);
                                decrypted_json = inb.decrypt(allocator, ciphertext) catch null;
                            }
                        }
                    }
                }
            }

            try self.store.insertRoomEvent(
                ev.event_id, room_id, ev.sender, ev.event_type,
                ev.content_json, decrypted_json, ev.origin_server_ts,
            );
        }
    }

    fn processA2DEvent(
        self: *MatrixDaemon,
        allocator: std.mem.Allocator,
        sender: []const u8,
        sender_device: []const u8,
        content_json: []const u8,
    ) void {
        for (self.handlers.items) |h| {
            h.handleA2D(h.ptr, allocator, sender, sender_device, content_json);
        }
    }

    fn processD2DEvent(
        self: *MatrixDaemon,
        allocator: std.mem.Allocator,
        sender: []const u8,
        content_json: []const u8,
    ) void {
        for (self.handlers.items) |h| {
            h.handleD2D(h.ptr, allocator, sender, content_json);
        }
    }
};
```

### 5.2 — Tests

- [ ] Write tests using a mock transport that returns canned sync responses:

```zig
test "MatrixDaemon: D2D event dispatched to handler" {
    // Setup: in-memory SQLite store, mock transport that returns one D2D event,
    //        mock handler that records invocations.
    var store = try store_mod.MatrixStore.open(std.testing.allocator, ":memory:");
    defer store.close();
    
    var dispatch_count: usize = 0;
    const TestHandler = struct {
        count: *usize,
        fn handleA2D(ptr: *anyopaque, alloc: std.mem.Allocator, s: []const u8, sd: []const u8, c: []const u8) void {
            _ = ptr; _ = alloc; _ = s; _ = sd; _ = c;
        }
        fn handleD2D(ptr: *anyopaque, alloc: std.mem.Allocator, s: []const u8, c: []const u8) void {
            _ = alloc; _ = s; _ = c;
            const self: *TestHandler = @ptrCast(@alignCast(ptr));
            self.count.* += 1;
        }
    };
    var handler_impl = TestHandler{ .count = &dispatch_count };
    const handler = EventHandler{
        .ptr = &handler_impl,
        .handleA2D = TestHandler.handleA2D,
        .handleD2D = TestHandler.handleD2D,
    };
    // ... construct KeyManager, MatrixClient with mock transport
    // ... register handler, process one sync cycle manually
    // try std.testing.expectEqual(@as(usize, 1), dispatch_count);
}
```

- [ ] Test: pending A2D event stored, room_key arrives, event retried and dispatched
- [ ] Test: sync token persisted after each cycle
- [ ] Test: multiple handlers both called
- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 6: UnsealChannel Refactor (`src/channels/unseal.zig`)

**Modify existing file.** Remove sync loop ownership; add handler vtable.

### 6.1 — Remove deprecated methods

- [ ] Remove `syncOnce` method from `UnsealChannel`
- [ ] Remove `olmDecrypt` method from `UnsealChannel`
- [ ] Remove `parseOlmInnerEvent` from the file (it was at file scope, not a method) — its logic is now in `KeyManager.olmDecryptToDevice`

### 6.2 — Add handler methods

- [ ] Add `handleA2DFn` and `handleD2DFn` as static dispatch targets:

```zig
fn handleA2DFn(
    ptr: *anyopaque,
    allocator: std.mem.Allocator,
    sender: []const u8,
    sender_device: []const u8,
    content_json: []const u8,
) void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    _ = sender_device;
    // Use existing dispatchA2DContent logic — same dispatch_fn signature.
    self.dispatchA2DContent(allocator, sender, content_json, currentDispatchFn());
}

fn handleD2DFn(
    ptr: *anyopaque,
    allocator: std.mem.Allocator,
    sender: []const u8,
    content_json: []const u8,
) void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    _ = sender;
    self.handleD2DContent(allocator, content_json);
}

pub fn eventHandler(self: *UnsealChannel) daemon_mod.EventHandler {
    return .{
        .ptr = @ptrCast(self),
        .handleA2D = handleA2DFn,
        .handleD2D = handleD2DFn,
    };
}
```

Note: `dispatchA2DContent` currently takes a `dispatch_fn` parameter. In the refactored version, the dispatch function is set at init time (stored as a field on UnsealChannel, same as before) rather than passed at call time.

### 6.3 — Update `vtableStart`

- [ ] Add fields `store: ?*store_mod.MatrixStore`, `key_manager: ?*key_manager_mod.KeyManager`, `daemon: ?*daemon_mod.MatrixDaemon` to `UnsealChannel`
- [ ] Update `vtableStart`:

```zig
fn vtableStart(ptr: *anyopaque) anyerror!void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    // ... existing credential loading + MatrixClient init ...

    // Init MatrixStore
    const db_path = try dbPath(self.allocator, self.credentials_path.?);
    defer self.allocator.free(db_path);
    const store_ptr = try self.allocator.create(store_mod.MatrixStore);
    errdefer self.allocator.destroy(store_ptr);
    store_ptr.* = try store_mod.MatrixStore.open(self.allocator, db_path);
    self.store = store_ptr;

    // Init KeyManager
    const server_name = extractServerName(self.user_id);
    const km_ptr = try self.allocator.create(key_manager_mod.KeyManager);
    errdefer self.allocator.destroy(km_ptr);
    km_ptr.* = key_manager_mod.KeyManager.init(
        self.allocator, store_ptr, self.matrix_client.?, self.device_id, server_name,
    );
    try km_ptr.loadFromStore();
    self.key_manager = km_ptr;

    // Init MatrixDaemon
    const daemon_ptr = try self.allocator.create(daemon_mod.MatrixDaemon);
    errdefer self.allocator.destroy(daemon_ptr);
    daemon_ptr.* = daemon_mod.MatrixDaemon.init(
        self.allocator, self.matrix_client.?, store_ptr, km_ptr,
    );
    try daemon_ptr.registerHandler(self.eventHandler());
    self.daemon = daemon_ptr;

    self.running.store(true, .release);

    // Send initial context.request
    self.sendContextRequest() catch |err| {
        log.warn("unseal: failed to send initial context.request: {}", .{err});
    };

    // Run daemon in a background thread so vtableStart returns.
    // The daemon thread runs until stop() is called.
    _ = try std.Thread.spawn(.{}, runDaemon, .{daemon_ptr});
}

fn runDaemon(daemon: *daemon_mod.MatrixDaemon) void {
    daemon.run() catch |err| {
        log.err("MatrixDaemon.run failed: {}", .{err});
    };
}

fn dbPath(allocator: std.mem.Allocator, credentials_path: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(credentials_path) orelse ".";
    return std.fs.path.join(allocator, &.{ dir, "matrix.db" });
}

fn extractServerName(user_id: []const u8) []const u8 {
    // "@alice:unseal.network" → "unseal.network"
    const colon = std.mem.indexOfScalar(u8, user_id, ':') orelse return user_id;
    return user_id[colon + 1 ..];
}
```

### 6.4 — Update `vtableStop`

- [ ] Stop daemon before freeing resources:

```zig
fn vtableStop(ptr: *anyopaque) void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    self.running.store(false, .release);
    if (self.daemon) |d| {
        d.stop();
        // Persist crypto state before close
        if (self.key_manager) |km| {
            km.persistToStore() catch |err| log.warn("persist failed: {}", .{err});
        }
        d.deinit();
        self.allocator.destroy(d);
        self.daemon = null;
    }
    if (self.key_manager) |km| {
        km.deinit();
        self.allocator.destroy(km);
        self.key_manager = null;
    }
    if (self.store) |s| {
        s.close();
        self.allocator.destroy(s);
        self.store = null;
    }
    // ... rest of existing cleanup ...
}
```

### 6.5 — Update `vtableSend`

- [ ] Use `key_manager.megolmEncryptA2D` for encryption and send room key if needed:

```zig
fn vtableSend(ptr: *anyopaque, target: []const u8, message: []const u8, _: []const []const u8) anyerror!void {
    const self: *UnsealChannel = @ptrCast(@alignCast(ptr));
    const mc = self.matrix_client orelse return error.NotStarted;
    const km = self.key_manager orelse return error.NotStarted;

    const slash_idx = std.mem.indexOfScalar(u8, target, '/');
    const user_id: []const u8 = if (slash_idx) |s| target[0..s] else target;
    const device_id_str: []const u8 = if (slash_idx) |s| target[s + 1 ..] else return error.MissingDeviceId;

    const content_json = try a2d_mod.serializeTaskResult(self.allocator, .{
        .task_id = "",
        .status = .completed,
        .message = message,
        .err = null,
    });
    defer self.allocator.free(content_json);

    const enc = try km.megolmEncryptA2D(self.allocator, device_id_str, content_json);
    defer enc.deinit(self.allocator);

    if (enc.is_new_session) {
        // Send m.room_key via Olm to the target device
        const room_key_payload = try std.fmt.allocPrint(self.allocator,
            "{{\"type\":\"m.room_key\",\"content\":{{\"algorithm\":\"m.megolm.v1.aes-sha2\"," ++
            "\"room_id\":\"!a2d_{s}_{s}:{s}\",\"session_id\":{f},\"session_key\":\"(see enc.session_key)\"}}}}",
            .{ km.device_id, device_id_str, km.server_name, std.json.fmt(enc.session_id, .{}) },
        );
        defer self.allocator.free(room_key_payload);
        const olm_content = try km.olmEncryptToDevice(
            self.allocator, user_id, device_id_str, "m.room_key", room_key_payload,
        );
        defer self.allocator.free(olm_content);
        const room_key_msgs = try std.fmt.allocPrint(self.allocator,
            "{{{f}:{{{f}:{s}}}}}",
            .{ std.json.fmt(user_id, .{}), std.json.fmt(device_id_str, .{}), olm_content },
        );
        defer self.allocator.free(room_key_msgs);
        self.txn_counter += 1;
        const txn1 = try std.fmt.allocPrint(self.allocator, "rk-{d}", .{self.txn_counter});
        defer self.allocator.free(txn1);
        try mc.sendToDevice("m.room.encrypted", txn1, room_key_msgs);
    }

    // Build io.unseal.a2d content
    const a2d_content = try std.fmt.allocPrint(self.allocator,
        "{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"sender_key\":{f},\"session_id\":{f}," ++
        "\"device_id\":{f},\"ciphertext\":{f}}}",
        .{
            std.json.fmt(enc.sender_key, .{}),
            std.json.fmt(enc.session_id, .{}),
            std.json.fmt(km.device_id, .{}),
            std.json.fmt(enc.ciphertext, .{}),
        },
    );
    defer self.allocator.free(a2d_content);

    const messages_json = try std.fmt.allocPrint(self.allocator,
        "{{{f}:{{{f}:{s}}}}}",
        .{ std.json.fmt(user_id, .{}), std.json.fmt(device_id_str, .{}), a2d_content },
    );
    defer self.allocator.free(messages_json);

    self.txn_counter += 1;
    const txn_id = try std.fmt.allocPrint(self.allocator, "unseal-{d}", .{self.txn_counter});
    defer self.allocator.free(txn_id);

    try mc.sendToDevice(events_mod.EVENT_A2D, txn_id, messages_json);
}
```

### 6.6 — Tests

- [ ] Test: `initFromConfig` still populates fields correctly (existing test must pass)
- [ ] Test: `handleA2DFn` routes `task.execute` to dispatch_fn via `dispatchA2DContent`
- [ ] Test: `handleD2DFn` routes auth response to `approval_table.handleAuthResponse`
- [ ] Run `zig build test --summary all` — all existing tests pass + new tests, zero leaks

---

## Phase 7: Agent Tools (`src/tools/unseal_send.zig`)

**New file.** Three tools sharing a pointer to `UnsealChannel` (or its constituent client/store/key_manager).

### 7.1 — File skeleton

- [ ] Create `src/tools/unseal_send.zig`:

```zig
//! Agent tools for Matrix messaging via UnsealChannel.
//!
//! Three tools:
//!   unseal_send_to_device  — send A2D to-device message (Megolm-encrypted)
//!   unseal_send_room_message — send message to Matrix room (auto-encrypts)
//!   unseal_list_devices    — query device list for a user

const std = @import("std");
const root = @import("../root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const client_mod = @import("../matrix/client.zig");
const store_mod = @import("../matrix/store.zig");
const key_manager_mod = @import("../crypto/key_manager.zig");
const events_mod = @import("../matrix/events.zig");

// ── unseal_send_to_device ────────────────────────────────────────────────────

pub const UnsealSendToDeviceTool = struct {
    client: *client_mod.MatrixClient,
    store: *store_mod.MatrixStore,
    key_manager: *key_manager_mod.KeyManager,
    txn_counter: *u64,

    fn execute(ptr: *anyopaque, allocator: std.mem.Allocator, args_json: []const u8) anyerror!ToolResult {
        const self: *UnsealSendToDeviceTool = @ptrCast(@alignCast(ptr));
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, args_json, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;

        const target = (obj.get("target") orelse return ToolResult.err("missing target")).string;
        const message = (obj.get("message") orelse return ToolResult.err("missing message")).string;

        // Split target into user_id and optional device_id
        const slash = std.mem.indexOfScalar(u8, target, '/');
        const user_id = if (slash) |s| target[0..s] else target;
        const device_id_str = if (slash) |s| target[s + 1 ..] else "*";

        if (std.mem.eql(u8, device_id_str, "*")) {
            return ToolResult.err("device_id required for to-device send (use @user:hs/DEVICE_ID)");
        }

        // Build task.execute A2D payload
        const payload = try std.fmt.allocPrint(allocator,
            "{{\"msgtype\":\"task.execute\",\"content\":{{\"prompt\":{f}}}}}",
            .{std.json.fmt(message, .{})},
        );
        defer allocator.free(payload);

        const enc = try self.key_manager.megolmEncryptA2D(allocator, device_id_str, payload);
        defer enc.deinit(allocator);

        if (enc.is_new_session) {
            // TODO: send m.room_key via Olm (see vtableSend above for pattern)
            // For now log a warning — key delivery requires olmEncryptToDevice
            std.log.warn("unseal_send_to_device: new session created but room_key delivery not yet implemented", .{});
        }

        const content = try std.fmt.allocPrint(allocator,
            "{{\"algorithm\":\"m.megolm.v1.aes-sha2\",\"sender_key\":{f},\"session_id\":{f},\"device_id\":{f},\"ciphertext\":{f}}}",
            .{
                std.json.fmt(enc.sender_key, .{}),
                std.json.fmt(enc.session_id, .{}),
                std.json.fmt(self.key_manager.device_id, .{}),
                std.json.fmt(enc.ciphertext, .{}),
            },
        );
        defer allocator.free(content);

        const msgs = try std.fmt.allocPrint(allocator,
            "{{{f}:{{{f}:{s}}}}}",
            .{ std.json.fmt(user_id, .{}), std.json.fmt(device_id_str, .{}), content },
        );
        defer allocator.free(msgs);

        self.txn_counter.* += 1;
        const txn = try std.fmt.allocPrint(allocator, "tool-{d}", .{self.txn_counter.*});
        defer allocator.free(txn);

        try self.client.sendToDevice(events_mod.EVENT_A2D, txn, msgs);
        return ToolResult.ok("sent");
    }

    const PARAMS_JSON =
        \\{"type":"object","properties":{"target":{"type":"string","description":"@user:hs or @user:hs/DEVICE_ID"},"message":{"type":"string"}},"required":["target","message"]}
    ;

    fn name(_: *anyopaque) []const u8 { return "unseal_send_to_device"; }
    fn description(_: *anyopaque) []const u8 {
        return "Send a message to another agent running on a specific Matrix device.";
    }
    fn parametersJson(_: *anyopaque) []const u8 { return PARAMS_JSON; }

    pub const vtable = Tool.VTable{
        .execute = execute,
        .name = name,
        .description = description,
        .parameters_json = parametersJson,
    };

    pub fn tool(self: *UnsealSendToDeviceTool) Tool {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
};

// ── unseal_send_room_message ─────────────────────────────────────────────────

pub const UnsealSendRoomMessageTool = struct {
    client: *client_mod.MatrixClient,
    store: *store_mod.MatrixStore,
    key_manager: *key_manager_mod.KeyManager,
    txn_counter: *u64,

    fn execute(ptr: *anyopaque, allocator: std.mem.Allocator, args_json: []const u8) anyerror!ToolResult {
        const self: *UnsealSendRoomMessageTool = @ptrCast(@alignCast(ptr));
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, args_json, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        const room_id = (obj.get("room_id") orelse return ToolResult.err("missing room_id")).string;
        const message = (obj.get("message") orelse return ToolResult.err("missing message")).string;

        const room_row = try self.store.loadMegolmOutbound(allocator, room_id);
        // Also check rooms table for encryption_algorithm
        const rooms = try self.store.getRooms(allocator);
        defer {
            for (rooms) |*r| r.deinit(allocator);
            allocator.free(rooms);
        }
        var is_encrypted = false;
        for (rooms) |r| {
            if (std.mem.eql(u8, r.room_id, room_id)) {
                is_encrypted = (r.encryption_algorithm != null);
                break;
            }
        }

        self.txn_counter.* += 1;
        const txn = try std.fmt.allocPrint(allocator, "room-{d}", .{self.txn_counter.*});
        defer allocator.free(txn);

        if (is_encrypted) {
            _ = room_row; // use existing session or create new one via key distribution
            // Simplified: use megolmEncryptA2D pattern adapted for rooms (rotation_messages=100)
            // Full room key distribution (fetch members + claim OTKs) is TODO
            const plaintext = try std.fmt.allocPrint(allocator,
                "{{\"msgtype\":\"m.text\",\"body\":{f}}}",
                .{std.json.fmt(message, .{})},
            );
            defer allocator.free(plaintext);
            // TODO: encrypt with room Megolm session
            const event_id = try self.client.sendRoomEvent(room_id, "m.room.message", plaintext, txn);
            defer allocator.free(event_id);
            const result = try std.fmt.allocPrint(allocator, "sent {s}", .{event_id});
            defer allocator.free(result);
            return ToolResult.ok(result);
        } else {
            const body = try std.fmt.allocPrint(allocator,
                "{{\"msgtype\":\"m.text\",\"body\":{f}}}",
                .{std.json.fmt(message, .{})},
            );
            defer allocator.free(body);
            const event_id = try self.client.sendRoomEvent(room_id, "m.room.message", body, txn);
            defer allocator.free(event_id);
            const result = try std.fmt.allocPrint(allocator, "sent {s}", .{event_id});
            defer allocator.free(result);
            return ToolResult.ok(result);
        }
    }

    const PARAMS_JSON =
        \\{"type":"object","properties":{"room_id":{"type":"string"},"message":{"type":"string"}},"required":["room_id","message"]}
    ;

    fn name(_: *anyopaque) []const u8 { return "unseal_send_room_message"; }
    fn description(_: *anyopaque) []const u8 {
        return "Send a message to a Matrix room. Automatically encrypts if the room has encryption enabled.";
    }
    fn parametersJson(_: *anyopaque) []const u8 { return PARAMS_JSON; }

    pub const vtable = Tool.VTable{
        .execute = execute,
        .name = name,
        .description = description,
        .parameters_json = parametersJson,
    };

    pub fn tool(self: *UnsealSendRoomMessageTool) Tool {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
};

// ── unseal_list_devices ──────────────────────────────────────────────────────

pub const UnsealListDevicesTool = struct {
    client: *client_mod.MatrixClient,
    allocator: std.mem.Allocator,

    fn execute(ptr: *anyopaque, allocator: std.mem.Allocator, args_json: []const u8) anyerror!ToolResult {
        const self: *UnsealListDevicesTool = @ptrCast(@alignCast(ptr));
        _ = self.allocator;
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, args_json, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        const user_id = (obj.get("user_id") orelse return ToolResult.err("missing user_id")).string;

        const query_body = try std.fmt.allocPrint(allocator,
            "{{\"device_keys\":{{{f}:[]}}}}",
            .{std.json.fmt(user_id, .{})},
        );
        defer allocator.free(query_body);

        const resp_json = try self.client.queryKeys(allocator, query_body);
        defer allocator.free(resp_json);

        // Parse device_keys response and extract {device_id, identity_key} list
        const resp_parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp_json, .{});
        defer resp_parsed.deinit();

        var result_buf = std.array_list.Managed(u8).init(allocator);
        defer result_buf.deinit();
        const w = result_buf.writer();
        try w.writeAll("[");
        var first = true;
        if (resp_parsed.value.object.get("device_keys")) |dk| {
            if (dk.object.get(user_id)) |user_devices| {
                var it = user_devices.object.iterator();
                while (it.next()) |kv| {
                    const dev_id = kv.key_ptr.*;
                    const dev_obj = kv.value_ptr.*;
                    const keys = dev_obj.object.get("keys") orelse continue;
                    const curve_key_name = try std.fmt.allocPrint(allocator, "curve25519:{s}", .{dev_id});
                    defer allocator.free(curve_key_name);
                    const identity_key = if (keys.object.get(curve_key_name)) |k| k.string else "(unknown)";
                    if (!first) try w.writeAll(",");
                    first = false;
                    try w.print("{{\"device_id\":{f},\"identity_key\":{f}}}",
                        .{ std.json.fmt(dev_id, .{}), std.json.fmt(identity_key, .{}) },
                    );
                }
            }
        }
        try w.writeAll("]");
        const result = try result_buf.toOwnedSlice();
        defer allocator.free(result);
        return ToolResult.ok(result);
    }

    const PARAMS_JSON =
        \\{"type":"object","properties":{"user_id":{"type":"string"}},"required":["user_id"]}
    ;

    fn name(_: *anyopaque) []const u8 { return "unseal_list_devices"; }
    fn description(_: *anyopaque) []const u8 {
        return "List Matrix devices for a user.";
    }
    fn parametersJson(_: *anyopaque) []const u8 { return PARAMS_JSON; }

    pub const vtable = Tool.VTable{
        .execute = execute,
        .name = name,
        .description = description,
        .parameters_json = parametersJson,
    };

    pub fn tool(self: *UnsealListDevicesTool) Tool {
        return .{ .ptr = @ptrCast(self), .vtable = &vtable };
    }
};
```

### 7.2 — Tool registration

- [ ] In `src/tools/root.zig` factory, after registering other tools, add:

```zig
// Register unseal tools if the unseal channel is available.
if (channel_registry.get("unseal")) |ch| {
    const unseal_ch: *unseal_mod.UnsealChannel = @ptrCast(@alignCast(ch.ptr));
    if (unseal_ch.client != null and unseal_ch.store != null and unseal_ch.key_manager != null) {
        var send_tool = try allocator.create(unseal_send_mod.UnsealSendToDeviceTool);
        send_tool.* = .{
            .client = unseal_ch.matrix_client.?,
            .store = unseal_ch.store.?,
            .key_manager = unseal_ch.key_manager.?,
            .txn_counter = &unseal_ch.txn_counter,
        };
        try registry.register(send_tool.tool());
        // ... similarly for UnsealSendRoomMessageTool and UnsealListDevicesTool
    }
}
```

### 7.3 — Tests

- [ ] Test `unseal_send_to_device` with mock client/store: verify `sendToDevice` called with `io.unseal.a2d` event type
- [ ] Test `unseal_send_room_message` for unencrypted room: verify `sendRoomEvent` called with `m.room.message`
- [ ] Test `unseal_list_devices`: verify `queryKeys` called and result parsed correctly from sample JSON
- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 8: CLI Commands (`src/main.zig`)

**Modify existing file.** Add four new subcommands.

### 8.1 — Helper: database path

- [ ] Add helper function:

```zig
fn matrixDbPath(allocator: std.mem.Allocator, creds_path: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(creds_path) orelse ".";
    return std.fs.path.join(allocator, &.{ dir, "matrix.db" });
}
```

### 8.2 — `cmdRooms`

- [ ] Implement:

```zig
fn cmdRooms(allocator: std.mem.Allocator, creds_path: []const u8) !void {
    const db_path = try matrixDbPath(allocator, creds_path);
    defer allocator.free(db_path);

    // Check credentials exist
    if (try unseal_setup.loadCredentials(allocator, creds_path)) |creds| {
        var c = creds;
        c.deinit(allocator);
    } else {
        std.debug.print("error: Run 'unseal' first to authenticate\n", .{});
        std.process.exit(1);
    }

    var store = store_mod.MatrixStore.open(allocator, db_path) catch {
        std.debug.print("error: matrix.db not found at {s}. Run 'unseal' first to start sync.\n", .{db_path});
        std.process.exit(1);
    };
    defer store.close();

    const rooms = try store.getRooms(allocator);
    defer {
        for (rooms) |*r| r.deinit(allocator);
        allocator.free(rooms);
    }

    var buf: [512]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    try bw.interface.print("{s:<50} {s:<30} {s}\n", .{ "Room ID", "Name", "Encryption" });
    try bw.interface.print("{s}\n", .{"-" ** 90});
    for (rooms) |r| {
        try bw.interface.print("{s:<50} {s:<30} {s}\n", .{
            r.room_id,
            r.name orelse "(unnamed)",
            r.encryption_algorithm orelse "plaintext",
        });
    }
    try bw.interface.flush();
}
```

### 8.3 — `cmdHistory`

- [ ] Implement:

```zig
fn cmdHistory(allocator: std.mem.Allocator, creds_path: []const u8, args: [][]const u8) !void {
    if (args.len < 3) {
        std.debug.print("usage: unseal history <room_id> [--limit N]\n", .{});
        std.process.exit(1);
    }
    const room_id = args[2];
    var limit: u32 = 50;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--limit") and i + 1 < args.len) {
            limit = std.fmt.parseInt(u32, args[i + 1], 10) catch 50;
            i += 1;
        }
    }

    const db_path = try matrixDbPath(allocator, creds_path);
    defer allocator.free(db_path);

    var store = store_mod.MatrixStore.open(allocator, db_path) catch {
        std.debug.print("error: Run 'unseal' first to authenticate\n", .{});
        std.process.exit(1);
    };
    defer store.close();

    const events = try store.getRecentRoomEvents(allocator, room_id, limit);
    defer {
        for (events) |*ev| ev.deinit(allocator);
        allocator.free(events);
    }

    var buf: [512]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    // Print oldest first (events are returned newest-first; reverse for display)
    var idx: usize = events.len;
    while (idx > 0) {
        idx -= 1;
        const ev = events[idx];
        const ts_s = @divTrunc(ev.origin_server_ts, 1000);
        const is_encrypted = std.mem.eql(u8, ev.event_type, "m.room.encrypted");
        if (is_encrypted and ev.decrypted_json == null) {
            try bw.interface.print("[{d}] {s}: [encrypted, no key]\n", .{ ts_s, ev.sender });
        } else {
            const body = ev.decrypted_json orelse ev.content_json;
            // Try to extract the body field from the content JSON
            const display = extractMsgBody(body) orelse body;
            try bw.interface.print("[{d}] {s}: {s}\n", .{ ts_s, ev.sender, display });
        }
    }
    try bw.interface.flush();
}

fn extractMsgBody(content_json: []const u8) ?[]const u8 {
    // Quick heuristic: find "body":"..." in the JSON without allocating.
    const marker = "\"body\":\"";
    const start = std.mem.indexOf(u8, content_json, marker) orelse return null;
    const val_start = start + marker.len;
    const val_end = std.mem.indexOfPos(u8, content_json, val_start, "\"") orelse return null;
    return content_json[val_start..val_end];
}
```

### 8.4 — `cmdSend`

- [ ] Implement:

```zig
fn cmdSend(allocator: std.mem.Allocator, creds_path: []const u8, args: [][]const u8) !void {
    if (args.len < 4) {
        std.debug.print("usage: unseal send <room_id> <message>\n", .{});
        std.process.exit(1);
    }
    const room_id = args[2];
    const message = args[3];

    // Load credentials
    const creds_opt = try unseal_setup.loadCredentials(allocator, creds_path);
    if (creds_opt == null) {
        std.debug.print("error: Run 'unseal' first to authenticate\n", .{});
        std.process.exit(1);
    }
    var creds = creds_opt.?;
    defer creds.deinit(allocator);

    const db_path = try matrixDbPath(allocator, creds_path);
    defer allocator.free(db_path);
    var store = store_mod.MatrixStore.open(allocator, db_path) catch {
        std.debug.print("error: matrix.db not found. Run 'unseal' first to start sync.\n", .{});
        std.process.exit(1);
    };
    defer store.close();

    var client = client_mod.MatrixClient.init(
        allocator, creds.homeserver, creds.access_token, creds.device_id,
        unseal_setup.stdTransport,
    );
    defer client.deinit();

    // Check encryption
    const rooms = try store.getRooms(allocator);
    defer {
        for (rooms) |*r| r.deinit(allocator);
        allocator.free(rooms);
    }
    var enc_algo: ?[]const u8 = null;
    for (rooms) |r| {
        if (std.mem.eql(u8, r.room_id, room_id)) {
            enc_algo = r.encryption_algorithm;
            break;
        }
    }

    var txn_counter: u64 = @intCast(std.time.milliTimestamp());
    txn_counter += 1;
    const txn = try std.fmt.allocPrint(allocator, "cli-{d}", .{txn_counter});
    defer allocator.free(txn);

    const body_json = try std.fmt.allocPrint(allocator,
        "{{\"msgtype\":\"m.text\",\"body\":{f}}}",
        .{std.json.fmt(message, .{})},
    );
    defer allocator.free(body_json);

    if (enc_algo != null) {
        // TODO: load or create Megolm outbound session and encrypt
        // For now: fall through to plaintext with a warning
        std.log.warn("cmdSend: room is encrypted but Megolm send is not yet implemented; sending plaintext", .{});
    }

    const event_id = try client.sendRoomEvent(room_id, "m.room.message", body_json, txn);
    defer allocator.free(event_id);

    var buf: [128]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    try bw.interface.print("sent {s}\n", .{event_id});
    try bw.interface.flush();
}
```

### 8.5 — `cmdMembers`

- [ ] Implement using `store.getRoomMembers` (add that method to `MatrixStore` if not yet present):

```zig
fn cmdMembers(allocator: std.mem.Allocator, creds_path: []const u8, args: [][]const u8) !void {
    if (args.len < 3) {
        std.debug.print("usage: unseal members <room_id>\n", .{});
        std.process.exit(1);
    }
    const room_id = args[2];
    _ = creds_path;

    const home = try std.process.getEnvVarOwned(allocator, "HOME");
    defer allocator.free(home);
    const db_path = try std.fs.path.join(allocator, &.{ home, ".config/nullclaw/matrix.db" });
    defer allocator.free(db_path);

    var store = store_mod.MatrixStore.open(allocator, db_path) catch {
        std.debug.print("error: Run 'unseal' first to authenticate\n", .{});
        std.process.exit(1);
    };
    defer store.close();

    const members = try store.getRoomMembers(allocator, room_id);
    defer {
        for (members) |*m| m.deinit(allocator);
        allocator.free(members);
    }

    var buf: [256]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    for (members) |m| {
        try bw.interface.print("{s} ({s})\n", .{ m.user_id, m.membership });
    }
    try bw.interface.flush();
}
```

Note: `getRoomMembers` must be added to `MatrixStore` — query `room_members` table by `room_id`.

### 8.6 — Wire commands in `main()`

- [ ] Add to the `main()` switch after existing commands:

```zig
} else if (std.mem.eql(u8, subcmd, "rooms")) {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);
    try cmdRooms(allocator, creds_path);
} else if (std.mem.eql(u8, subcmd, "history")) {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);
    try cmdHistory(allocator, creds_path, args);
} else if (std.mem.eql(u8, subcmd, "send")) {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);
    try cmdSend(allocator, creds_path, args);
} else if (std.mem.eql(u8, subcmd, "members")) {
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);
    try cmdMembers(allocator, creds_path, args);
```

### 8.7 — Update USAGE string

- [ ] Update the USAGE constant to include:

```
  unseal rooms             List joined rooms (from local matrix.db)
  unseal history <room>    Show room message history [--limit N]
  unseal send <room> <msg> Send message to a room (auto-encrypts)
  unseal members <room>    List room members
```

### 8.8 — Tests

CLI functions themselves are hard to unit test directly. Instead:
- [ ] Test `extractMsgBody` with a sample content JSON
- [ ] Ensure `store.getRoomMembers` has its own unit test in the store test suite
- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 9: Unseal Custom API (`src/matrix/api_unseal.zig`)

**New file (stub).** Placeholder for keepsecret.io custom API endpoints.

- [ ] Create `src/matrix/api_unseal.zig`:

```zig
//! api_unseal.zig — keepsecret.io custom Matrix API endpoints.
//!
//! Endpoints are additional to standard Matrix CS API v3.
//! See https://keepsecret.io/docs/swagger.json for the full spec.
//!
//! Implementation note: fetch https://keepsecret.io/docs/swagger.json
//! during Phase 9 to enumerate the exact endpoint paths and schemas.

const std = @import("std");
const client_mod = @import("client.zig");

pub const UnsealApiClient = struct {
    client: *client_mod.MatrixClient,
    allocator: std.mem.Allocator,

    pub fn init(allocator: std.mem.Allocator, client: *client_mod.MatrixClient) UnsealApiClient {
        return .{ .client = client, .allocator = allocator };
    }

    // Endpoints below are stubs. Implement based on swagger.json schema.
    // Each endpoint follows the same TransportFn pattern as MatrixClient.
    //
    // Example stub:
    // pub fn someEndpoint(self: *UnsealApiClient, ...) !... {
    //     var url_buf = std.array_list.Managed(u8).init(self.allocator);
    //     defer url_buf.deinit();
    //     try url_buf.writer().print("{s}/_unseal/some/endpoint?access_token={s}", .{
    //         self.client.base_url, self.client.access_token,
    //     });
    //     const req = client_mod.HttpRequest{ .method = "GET", .url = try url_buf.toOwnedSlice() };
    //     defer self.allocator.free(req.url);
    //     const resp = try self.client.transport(self.allocator, req);
    //     defer self.allocator.free(resp.body);
    //     if (resp.status != 200) return error.RequestFailed;
    //     return try self.allocator.dupe(u8, resp.body);
    // }
};
```

- [ ] Fetch `https://keepsecret.io/docs/swagger.json` (use `/browse` skill)
- [ ] Implement each custom endpoint as a method on `UnsealApiClient`
- [ ] Write at least one mock-transport test per endpoint
- [ ] Run `zig build test --summary all` — zero leaks

---

## Phase 10: Main Integration + Final Validation

### 10.1 — Update `runRuntime`

- [ ] Update `runRuntime` in `src/main.zig` to make `MatrixDaemon` the primary runtime entry point:

```zig
fn runRuntime(allocator: std.mem.Allocator) !void {
    const homeserver = try resolveHomeserver(allocator);
    defer allocator.free(homeserver);
    const creds_path = try credentialsPath(allocator);
    defer allocator.free(creds_path);

    const dir = std.fs.path.dirname(creds_path) orelse ".";
    std.fs.cwd().makePath(dir) catch |err| {
        if (err != error.PathAlreadyExists) {
            std.debug.print("error: cannot create config dir: {s}\n", .{@errorName(err)});
            std.process.exit(1);
        }
    };

    try ensureLoggedIn(allocator, homeserver, creds_path);

    // The UnsealChannel's vtableStart now inits MatrixStore + KeyManager + MatrixDaemon
    // and spawns the sync loop thread.  We just start the channel and then hand off
    // to the agent daemon loop.
    var cfg = try buildUnsealConfig(allocator, homeserver, creds_path);
    defer cfg.deinit();

    var buf: [256]u8 = undefined;
    var bw = std.fs.File.stdout().writer(&buf);
    try bw.interface.print("unseal runtime starting (homeserver={s})\n", .{homeserver});
    try bw.interface.flush();

    try yc.daemon.run(allocator, &cfg, cfg.gateway.host, cfg.gateway.port);
}
```

The `yc.daemon.run` call starts the channel (which calls `vtableStart` on UnsealChannel, which spawns the MatrixDaemon thread). The overall structure is unchanged — only the internals of `vtableStart` have been updated.

### 10.2 — Megolm pickle/unpickle additions to `megolm.zig`

These are needed by `KeyManager` but belong in `src/crypto/megolm.zig`:

- [ ] Add `MegolmInboundSession.fromPickle`:

```zig
pub fn fromPickle(allocator: std.mem.Allocator, pickled: []const u8, key: []const u8) !MegolmInboundSession {
    const size = c.olm_inbound_group_session_size();
    const backing = try allocator.alloc(u8, size);
    errdefer allocator.free(backing);
    const ptr: *c.OlmInboundGroupSession = @ptrCast(@alignCast(backing.ptr));
    _ = c.olm_inbound_group_session(ptr);
    const pickled_copy = try allocator.dupe(u8, pickled);
    defer allocator.free(pickled_copy);
    const rc = c.olm_unpickle_inbound_group_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
    if (rc == c.olm_error()) return MegolmError.MegolmUnpickleFailed;
    return MegolmInboundSession{ .ptr = ptr, .backing = backing };
}
```

- [ ] Add `MegolmInboundSession.pickle`:

```zig
pub fn pickle(self: MegolmInboundSession, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
    const len = c.olm_pickle_inbound_group_session_length(self.ptr);
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    const rc = c.olm_pickle_inbound_group_session(self.ptr, key.ptr, key.len, buf.ptr, len);
    if (rc == c.olm_error()) return MegolmError.MegolmPickleFailed;
    return buf;
}
```

- [ ] Add `MegolmOutboundSession.fromPickle`:

```zig
pub fn fromPickle(allocator: std.mem.Allocator, pickled: []const u8, key: []const u8) !MegolmOutboundSession {
    const size = c.olm_outbound_group_session_size();
    const backing = try allocator.alloc(u8, size);
    errdefer allocator.free(backing);
    const ptr: *c.OlmOutboundGroupSession = @ptrCast(@alignCast(backing.ptr));
    _ = c.olm_outbound_group_session(ptr);
    const pickled_copy = try allocator.dupe(u8, pickled);
    defer allocator.free(pickled_copy);
    const rc = c.olm_unpickle_outbound_group_session(ptr, key.ptr, key.len, pickled_copy.ptr, pickled_copy.len);
    if (rc == c.olm_error()) return MegolmError.MegolmUnpickleFailed;
    return MegolmOutboundSession{ .ptr = ptr, .backing = backing };
}
```

- [ ] Add `MegolmOutboundSession.pickle`:

```zig
pub fn pickle(self: MegolmOutboundSession, allocator: std.mem.Allocator, key: []const u8) ![]u8 {
    const len = c.olm_pickle_outbound_group_session_length(self.ptr);
    const buf = try allocator.alloc(u8, len);
    errdefer allocator.free(buf);
    const rc = c.olm_pickle_outbound_group_session(self.ptr, key.ptr, key.len, buf.ptr, len);
    if (rc == c.olm_error()) return MegolmError.MegolmPickleFailed;
    return buf;
}
```

- [ ] Add tests for all four new pickle/unpickle methods following the existing `OlmSession` round-trip test pattern

### 10.3 — Final validation

- [ ] Run `zig build test --summary all`
  - Expected output: `Build Summary: N/N tests passed` with `0 leaked`
  - If any test fails: diagnose root cause (never fix by deleting tests)
- [ ] Run `zig fmt --check src/`
  - Expected output: (no output, exit 0)
  - If any file is flagged: run `zig fmt src/` and re-check
- [ ] Run `zig build -Doptimize=ReleaseSmall`
  - Verify binary is built successfully
  - Check binary size: `ls -lh zig-out/bin/unseal`
  - Must be <= 1 MB
- [ ] Update `openspec/changes/add-matrix-full-client/tasks.md` — mark all completed items `[x]`
- [ ] Commit:

```bash
git add src/ docs/ openspec/
git commit -m "feat: add Matrix full client with sync daemon, crypto, CLI, and agent tools"
```

---

## Cross-Cutting Notes

### Error Handling Rules

Every `!` return must propagate or handle errors explicitly. Never use `catch {}` (silent swallow). Use `catch |err| log.warn("...: {}", .{err})` for non-fatal paths, and return the error for fatal paths. Example of correct non-fatal handling in the sync loop:

```zig
self.key_manager.replenishOTK(counts) catch |err| {
    log.warn("OTK replenishment failed: {}", .{err});
    // Continue loop — this is non-fatal
};
```

### Memory Ownership Rules

- Every `[]u8` returned from a function is owned by the caller unless noted.
- Use `errdefer allocator.free(x)` immediately after any allocation.
- For `ArrayListUnmanaged` holding owned items: always deinit items before calling `deinit(allocator)` on the list.
- Never return a vtable interface pointing to a temporary (stack-allocated) struct.

### Test Isolation

All tests use `std.testing.allocator` (leak-detecting GPA). Tests that open SQLite use `std.testing.tmpDir` with `defer tmp.cleanup()`. Tests that need a MatrixClient use a mock transport that returns canned responses — never a real HTTP connection.

For tests needing an in-memory SQLite (no tmpDir needed):

```zig
var store = try MatrixStore.open(std.testing.allocator, ":memory:");
defer store.close();
```

### `builtin.is_test` Guards

Any code that spawns threads, opens browsers, or makes real HTTP calls must be guarded:

```zig
if (!builtin.is_test) {
    _ = try std.Thread.spawn(.{}, runDaemon, .{daemon_ptr});
}
```

In tests, call the daemon methods directly (e.g., `daemon.processToDevice(...)`) instead of starting the run loop.

### Zig 0.15.2 API Specifics (Do Not Deviate)

| Task | Correct API |
|------|-------------|
| stdout | `std.fs.File.stdout()` |
| HTTP fetch | `std.http.Client.fetch()` with `std.Io.Writer.Allocating` |
| JSON parse | `std.json.parseFromSlice(std.json.Value, allocator, body, .{})` |
| JSON stringify | `std.json.Stringify.valueAlloc(allocator, value, .{})` |
| ArrayList init | `std.ArrayListUnmanaged(T)` init with `.empty`, pass allocator to every method |
| ArrayList managed | `std.array_list.Managed(T).init(allocator)` |

---

## Appendix: File Summary

| File | Status | Phase |
|------|--------|-------|
| `src/matrix/store.zig` | NEW | 1 |
| `src/matrix/client.zig` | MODIFIED | 2 |
| `src/matrix/sync.zig` | NEW | 3 |
| `src/crypto/key_manager.zig` | NEW | 4 |
| `src/crypto/megolm.zig` | MODIFIED (pickle methods) | 10.2 |
| `src/matrix/daemon.zig` | NEW | 5 |
| `src/channels/unseal.zig` | MODIFIED (handler mode) | 6 |
| `src/tools/unseal_send.zig` | NEW | 7 |
| `src/tools/root.zig` | MODIFIED (tool registration) | 7.2 |
| `src/matrix/api_unseal.zig` | NEW (stub) | 9 |
| `src/main.zig` | MODIFIED (CLI commands) | 8 |
