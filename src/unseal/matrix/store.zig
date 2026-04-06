//! MatrixStore — SQLite persistence for Matrix runtime state.
//!
//! Stores sync token, rooms, events, Olm/Megolm sessions, device keys.
//! DB path: ~/.nullclaw/matrix.db

const std = @import("std");

pub const c = @cImport({
    @cInclude("sqlite3.h");
});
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
    sender_key: []u8,
    pickle: []u8,
    pub fn deinit(self: OlmSessionRow, allocator: std.mem.Allocator) void {
        allocator.free(self.session_id);
        allocator.free(self.sender_key);
        allocator.free(self.pickle);
    }
};
pub const MegolmInboundRow = struct {
    room_id: []u8,
    pickle: []u8,
    sender_key: []u8,
    signing_key: []u8,
    is_a2d: bool,
    pub fn deinit(self: MegolmInboundRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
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
pub const RoomMemberRow = struct {
    user_id: []u8,
    membership: []u8,
    display_name: ?[]u8,
    pub fn deinit(self: RoomMemberRow, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        allocator.free(self.membership);
        if (self.display_name) |d| allocator.free(d);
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

fn bindText(stmt: ?*c.sqlite3_stmt, idx: c_int, val: []const u8) !void {
    const rc = c.sqlite3_bind_text(stmt, idx, val.ptr, @intCast(val.len), SQLITE_STATIC);
    if (rc != c.SQLITE_OK) return error.BindFailed;
}

fn bindTextOrNull(stmt: ?*c.sqlite3_stmt, idx: c_int, val: ?[]const u8) !void {
    if (val) |v| {
        const rc = c.sqlite3_bind_text(stmt, idx, v.ptr, @intCast(v.len), SQLITE_STATIC);
        if (rc != c.SQLITE_OK) return error.BindFailed;
    } else {
        const rc = c.sqlite3_bind_null(stmt, idx);
        if (rc != c.SQLITE_OK) return error.BindFailed;
    }
}

fn bindInt64(stmt: ?*c.sqlite3_stmt, idx: c_int, val: i64) !void {
    const rc = c.sqlite3_bind_int64(stmt, idx, val);
    if (rc != c.SQLITE_OK) return error.BindFailed;
}

fn execSql(db: ?*c.sqlite3, sql: [*:0]const u8) !void {
    var err_msg: [*c]u8 = null;
    defer if (err_msg) |msg| c.sqlite3_free(msg);
    const rc = c.sqlite3_exec(db, sql, null, null, &err_msg);
    if (rc != c.SQLITE_OK) return error.StepFailed;
}

pub const MatrixStore = struct {
    db: ?*c.sqlite3,
    allocator: std.mem.Allocator,

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !MatrixStore {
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
        try bindText(stmt, 1, token);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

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
        try bindText(stmt, 1, room_id);
        try bindTextOrNull(stmt, 2, name);
        try bindTextOrNull(stmt, 3, encryption_algorithm);
        try bindInt64(stmt, 4, std.time.milliTimestamp());
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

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
        try bindText(stmt, 1, event_id);
        try bindText(stmt, 2, room_id);
        try bindText(stmt, 3, sender);
        try bindText(stmt, 4, event_type);
        try bindText(stmt, 5, content_json);
        try bindTextOrNull(stmt, 6, decrypted_json);
        try bindInt64(stmt, 7, ts);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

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
        try bindText(stmt, 1, event_type);
        try bindTextOrNull(stmt, 2, inner_type);
        try bindText(stmt, 3, sender);
        try bindText(stmt, 4, content_json);
        try bindTextOrNull(stmt, 5, decrypted_json);
        try bindInt64(stmt, 6, std.time.milliTimestamp());
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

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
        try bindText(stmt, 1, room_id);
        try bindInt64(stmt, 2, @as(i64, @intCast(limit)));
        var events: std.ArrayListUnmanaged(StoredEvent) = .empty;
        errdefer {
            for (events.items) |*ev| ev.deinit(allocator);
            events.deinit(allocator);
        }
        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;
            const eid_ptr = c.sqlite3_column_text(stmt, 0);
            const eid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const event_id = try allocator.dupe(u8, eid_ptr[0..eid_len]);
            errdefer allocator.free(event_id);
            const sndr_ptr = c.sqlite3_column_text(stmt, 1);
            const sndr_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const sender = try allocator.dupe(u8, sndr_ptr[0..sndr_len]);
            errdefer allocator.free(sender);
            const et_ptr = c.sqlite3_column_text(stmt, 2);
            const et_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const event_type = try allocator.dupe(u8, et_ptr[0..et_len]);
            errdefer allocator.free(event_type);
            const cj_ptr = c.sqlite3_column_text(stmt, 3);
            const cj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const content_json = try allocator.dupe(u8, cj_ptr[0..cj_len]);
            errdefer allocator.free(content_json);
            const decrypted_json: ?[]u8 = if (c.sqlite3_column_type(stmt, 4) == c.SQLITE_NULL)
                null
            else blk: {
                const dj_ptr = c.sqlite3_column_text(stmt, 4);
                const dj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
                break :blk try allocator.dupe(u8, dj_ptr[0..dj_len]);
            };
            errdefer if (decrypted_json) |d| allocator.free(d);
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
        try bindText(stmt, 1, pickle);
        try bindText(stmt, 2, identity_key);
        try bindText(stmt, 3, signing_key);
        try bindInt64(stmt, 4, std.time.milliTimestamp());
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
        errdefer allocator.free(signing_key);
        return OlmAccountRow{ .pickle = pickle, .identity_key = identity_key, .signing_key = signing_key };
    }

    pub fn saveOlmSession(
        self: *MatrixStore,
        session_id: []const u8,
        sender_key: []const u8,
        pickle: []const u8,
    ) !void {
        const sql =
            "INSERT OR REPLACE INTO olm_sessions (session_id, sender_key, pickle, last_used) " ++
            "VALUES (?1, ?2, ?3, ?4)";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, session_id);
        try bindText(stmt, 2, sender_key);
        try bindText(stmt, 3, pickle);
        try bindInt64(stmt, 4, std.time.milliTimestamp());
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn replaceOlmSession(
        self: *MatrixStore,
        session_id: []const u8,
        sender_key: []const u8,
        pickle: []const u8,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var needs_rollback = true;
        defer if (needs_rollback) execSql(self.db, "ROLLBACK") catch {};

        const delete_sql = "DELETE FROM olm_sessions WHERE sender_key = ?1 AND session_id != ?2";
        var delete_stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, delete_sql, -1, &delete_stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(delete_stmt);
        try bindText(delete_stmt, 1, sender_key);
        try bindText(delete_stmt, 2, session_id);
        rc = c.sqlite3_step(delete_stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;

        try self.saveOlmSession(session_id, sender_key, pickle);
        try execSql(self.db, "COMMIT");
        needs_rollback = false;
    }

    pub fn loadOlmSession(self: *MatrixStore, allocator: std.mem.Allocator, session_id: []const u8) !?OlmSessionRow {
        const sql = "SELECT session_id, sender_key, pickle FROM olm_sessions WHERE session_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, session_id);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        const sid_ptr = c.sqlite3_column_text(stmt, 0);
        const sid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const sid = try allocator.dupe(u8, sid_ptr[0..sid_len]);
        errdefer allocator.free(sid);
        const sender_ptr = c.sqlite3_column_text(stmt, 1);
        const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const sender = try allocator.dupe(u8, sender_ptr[0..sender_len]);
        errdefer allocator.free(sender);
        const p_ptr = c.sqlite3_column_text(stmt, 2);
        const p_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
        const pickle = try allocator.dupe(u8, p_ptr[0..p_len]);
        errdefer allocator.free(pickle);
        return OlmSessionRow{ .session_id = sid, .sender_key = sender, .pickle = pickle };
    }

    pub fn listOlmSessions(self: *MatrixStore, allocator: std.mem.Allocator) ![]OlmSessionRow {
        const sql =
            "SELECT session_id, sender_key, pickle FROM olm_sessions " ++
            "ORDER BY last_used ASC, session_id ASC";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        var rows: std.ArrayListUnmanaged(OlmSessionRow) = .empty;
        errdefer {
            for (rows.items) |row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const sid_ptr = c.sqlite3_column_text(stmt, 0);
            const sid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const sid = try allocator.dupe(u8, sid_ptr[0..sid_len]);
            errdefer allocator.free(sid);

            const sender_ptr = c.sqlite3_column_text(stmt, 1);
            const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const sender = try allocator.dupe(u8, sender_ptr[0..sender_len]);
            errdefer allocator.free(sender);

            const pickle_ptr = c.sqlite3_column_text(stmt, 2);
            const pickle_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const pickle = try allocator.dupe(u8, pickle_ptr[0..pickle_len]);
            errdefer allocator.free(pickle);

            try rows.append(allocator, .{
                .session_id = sid,
                .sender_key = sender,
                .pickle = pickle,
            });
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn saveMegolmInbound(
        self: *MatrixStore,
        session_id: []const u8,
        room_id: []const u8,
        sender_key: []const u8,
        signing_key: []const u8,
        pickle: []const u8,
        first_known_index: u32,
        is_a2d: bool,
    ) !void {
        const sql =
            "INSERT OR REPLACE INTO megolm_inbound_sessions " ++
            "(session_id, room_id, sender_key, signing_key, pickle, first_known_index, is_a2d) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, session_id);
        try bindText(stmt, 2, room_id);
        try bindText(stmt, 3, sender_key);
        try bindText(stmt, 4, signing_key);
        try bindText(stmt, 5, pickle);
        try bindInt64(stmt, 6, @as(i64, @intCast(first_known_index)));
        try bindInt64(stmt, 7, if (is_a2d) 1 else 0);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn loadMegolmInbound(self: *MatrixStore, allocator: std.mem.Allocator, session_id: []const u8) !?MegolmInboundRow {
        const sql = "SELECT room_id, pickle, sender_key, signing_key, is_a2d FROM megolm_inbound_sessions WHERE session_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, session_id);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        const room_ptr = c.sqlite3_column_text(stmt, 0);
        const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const room_id = try allocator.dupe(u8, room_ptr[0..room_len]);
        errdefer allocator.free(room_id);
        const p_ptr = c.sqlite3_column_text(stmt, 1);
        const p_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const pickle = try allocator.dupe(u8, p_ptr[0..p_len]);
        errdefer allocator.free(pickle);
        const sndr_ptr = c.sqlite3_column_text(stmt, 2);
        const sndr_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
        const sender_key = try allocator.dupe(u8, sndr_ptr[0..sndr_len]);
        errdefer allocator.free(sender_key);
        const sig_ptr = c.sqlite3_column_text(stmt, 3);
        const sig_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
        const signing_key = try allocator.dupe(u8, sig_ptr[0..sig_len]);
        errdefer allocator.free(signing_key);
        const is_a2d = c.sqlite3_column_int64(stmt, 4) != 0;
        return MegolmInboundRow{
            .room_id = room_id,
            .pickle = pickle,
            .sender_key = sender_key,
            .signing_key = signing_key,
            .is_a2d = is_a2d,
        };
    }

    pub fn saveMegolmOutbound(
        self: *MatrixStore,
        room_id: []const u8,
        session_id: []const u8,
        pickle: []const u8,
        message_index: u32,
        created_at: i64,
        is_a2d: bool,
        rotation_messages: u32,
        rotation_ms: i64,
    ) !void {
        const sql =
            "INSERT OR REPLACE INTO megolm_outbound_sessions " ++
            "(room_id, session_id, pickle, message_index, created_at, is_a2d, rotation_messages, rotation_ms) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, session_id);
        try bindText(stmt, 3, pickle);
        try bindInt64(stmt, 4, @as(i64, @intCast(message_index)));
        try bindInt64(stmt, 5, created_at);
        try bindInt64(stmt, 6, if (is_a2d) 1 else 0);
        try bindInt64(stmt, 7, @as(i64, @intCast(rotation_messages)));
        try bindInt64(stmt, 8, rotation_ms);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn loadMegolmOutbound(self: *MatrixStore, allocator: std.mem.Allocator, room_id: []const u8) !?MegolmOutboundRow {
        const sql =
            "SELECT session_id, pickle, message_index, created_at, is_a2d, rotation_messages, rotation_ms " ++
            "FROM megolm_outbound_sessions WHERE room_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        const sid_ptr = c.sqlite3_column_text(stmt, 0);
        const sid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const session_id = try allocator.dupe(u8, sid_ptr[0..sid_len]);
        errdefer allocator.free(session_id);
        const p_ptr = c.sqlite3_column_text(stmt, 1);
        const p_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const pickle = try allocator.dupe(u8, p_ptr[0..p_len]);
        errdefer allocator.free(pickle);
        const message_index: u32 = @intCast(c.sqlite3_column_int64(stmt, 2));
        const created_at: i64 = c.sqlite3_column_int64(stmt, 3);
        const is_a2d = c.sqlite3_column_int64(stmt, 4) != 0;
        const rotation_messages: u32 = @intCast(c.sqlite3_column_int64(stmt, 5));
        const rotation_ms: i64 = c.sqlite3_column_int64(stmt, 6);
        return MegolmOutboundRow{
            .session_id = session_id,
            .pickle = pickle,
            .message_index = message_index,
            .created_at = created_at,
            .is_a2d = is_a2d,
            .rotation_messages = rotation_messages,
            .rotation_ms = rotation_ms,
        };
    }

    pub fn saveDeviceKey(
        self: *MatrixStore,
        user_id: []const u8,
        device_id: []const u8,
        identity_key: []const u8,
        signing_key: []const u8,
        keys_json: []const u8,
        verified: bool,
    ) !void {
        const sql =
            "INSERT OR REPLACE INTO device_keys (user_id, device_id, identity_key, signing_key, keys_json, verified) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6)";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, user_id);
        try bindText(stmt, 2, device_id);
        try bindText(stmt, 3, identity_key);
        try bindText(stmt, 4, signing_key);
        try bindText(stmt, 5, keys_json);
        try bindInt64(stmt, 6, if (verified) 1 else 0);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn loadDeviceKey(self: *MatrixStore, allocator: std.mem.Allocator, user_id: []const u8, device_id: []const u8) !?DeviceKeyRow {
        const sql =
            "SELECT identity_key, signing_key, keys_json, verified FROM device_keys WHERE user_id = ?1 AND device_id = ?2";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, user_id);
        try bindText(stmt, 2, device_id);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        const ik_ptr = c.sqlite3_column_text(stmt, 0);
        const ik_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const identity_key = try allocator.dupe(u8, ik_ptr[0..ik_len]);
        errdefer allocator.free(identity_key);
        const sk_ptr = c.sqlite3_column_text(stmt, 1);
        const sk_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const signing_key = try allocator.dupe(u8, sk_ptr[0..sk_len]);
        errdefer allocator.free(signing_key);
        const kj_ptr = c.sqlite3_column_text(stmt, 2);
        const kj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
        const keys_json = try allocator.dupe(u8, kj_ptr[0..kj_len]);
        errdefer allocator.free(keys_json);
        const verified = c.sqlite3_column_int64(stmt, 3) != 0;
        return DeviceKeyRow{ .identity_key = identity_key, .signing_key = signing_key, .keys_json = keys_json, .verified = verified };
    }

    pub fn upsertRoomMember(
        self: *MatrixStore,
        room_id: []const u8,
        user_id: []const u8,
        membership: []const u8,
        display_name: ?[]const u8,
    ) !void {
        const sql =
            "INSERT INTO room_members (room_id, user_id, membership, display_name) VALUES (?1, ?2, ?3, ?4) " ++
            "ON CONFLICT(room_id, user_id) DO UPDATE SET membership = excluded.membership, display_name = excluded.display_name";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, user_id);
        try bindText(stmt, 3, membership);
        try bindTextOrNull(stmt, 4, display_name);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn getRoomMembers(self: *MatrixStore, allocator: std.mem.Allocator, room_id: []const u8) ![]RoomMemberRow {
        const sql =
            "SELECT user_id, membership, display_name FROM room_members WHERE room_id = ?1 ORDER BY user_id";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);

        var rows: std.ArrayListUnmanaged(RoomMemberRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const user_ptr = c.sqlite3_column_text(stmt, 0);
            const user_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const user_id_owned = try allocator.dupe(u8, user_ptr[0..user_len]);
            errdefer allocator.free(user_id_owned);

            const membership_ptr = c.sqlite3_column_text(stmt, 1);
            const membership_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const membership_owned = try allocator.dupe(u8, membership_ptr[0..membership_len]);
            errdefer allocator.free(membership_owned);

            const display_name: ?[]u8 = if (c.sqlite3_column_type(stmt, 2) == c.SQLITE_NULL) null else blk: {
                const display_ptr = c.sqlite3_column_text(stmt, 2);
                const display_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                break :blk try allocator.dupe(u8, display_ptr[0..display_len]);
            };
            errdefer if (display_name) |value| allocator.free(value);

            try rows.append(allocator, .{
                .user_id = user_id_owned,
                .membership = membership_owned,
                .display_name = display_name,
            });
        }

        return try rows.toOwnedSlice(allocator);
    }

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
            errdefer if (enc) |e| allocator.free(e);
            try rows.append(allocator, RoomRow{ .room_id = room_id, .name = name, .encryption_algorithm = enc });
        }
        return try rows.toOwnedSlice(allocator);
    }
};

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

test "MatrixStore: replaceOlmSession keeps one row per sender" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.replaceOlmSession("SID1", "SENDER_A", "pickle_one");
    try store.replaceOlmSession("SID2", "SENDER_A", "pickle_two");

    try std.testing.expect((try store.loadOlmSession(std.testing.allocator, "SID1")) == null);

    const latest = (try store.loadOlmSession(std.testing.allocator, "SID2")).?;
    defer latest.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("SID2", latest.session_id);
    try std.testing.expectEqualStrings("SENDER_A", latest.sender_key);

    const rows = try store.listOlmSessions(std.testing.allocator);
    defer {
        for (rows) |row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }
    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("SID2", rows[0].session_id);
    try std.testing.expectEqualStrings("SENDER_A", rows[0].sender_key);
}

test "MatrixStore: room members round-trip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomMember("!room:hs", "@alice:hs", "join", "Alice");
    try store.upsertRoomMember("!room:hs", "@bob:hs", "invite", null);
    try store.upsertRoomMember("!room:hs", "@alice:hs", "join", "Alice A.");

    const members = try store.getRoomMembers(std.testing.allocator, "!room:hs");
    defer {
        for (members) |*member| member.deinit(std.testing.allocator);
        std.testing.allocator.free(members);
    }

    try std.testing.expectEqual(@as(usize, 2), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice A.", members[0].display_name.?);
    try std.testing.expectEqualStrings("@bob:hs", members[1].user_id);
    try std.testing.expectEqualStrings("invite", members[1].membership);
    try std.testing.expect(members[1].display_name == null);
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
    try std.testing.expectEqualStrings("$ev2", events[0].event_id);
    try std.testing.expectEqualStrings("$ev1", events[1].event_id);
}
