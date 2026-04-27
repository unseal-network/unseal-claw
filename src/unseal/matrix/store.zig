//! MatrixStore — SQLite persistence for Matrix runtime state.
//!
//! Stores sync token, sync health markers, rooms, events, Olm/Megolm sessions, device keys.
//! DB path: ~/.nullclaw/matrix.db

const builtin = @import("builtin");
const std = @import("std");
const std_compat = @import("compat");

pub const c = @cImport({
    @cInclude("sqlite3.h");
});
pub const SQLITE_STATIC: c.sqlite3_destructor_type = null;
const BUSY_TIMEOUT_MS: c_int = 5000;
const log = std.log.scoped(.matrix_store);
const MAX_SYNC_FAILURE_ERROR_NAME_BYTES = 64;
const MAX_SYNC_FAILURE_ERROR_MESSAGE_BYTES = 256;
const MAX_RECOVERY_REASON_BYTES = 128;
const SYNC_TOKEN_KEY = "next_batch";
const LAST_SYNC_SUCCESS_AT_KEY = "last_sync_success_at";
const LAST_SYNC_FAILURE_AT_KEY = "last_sync_failure_at";
const LAST_SYNC_FAILURE_ERROR_NAME_KEY = "last_sync_failure_error_name";
const LAST_SYNC_FAILURE_ERROR_MESSAGE_KEY = "last_sync_failure_error_message";
const SYNC_FAILURE_COUNT_KEY = "sync_failure_count";
const SYNC_TOKEN_PERSISTED_AT_KEY = "next_batch_persisted_at_ms";
const RUNTIME_LAST_RECOVERY_AT_MS_KEY = "runtime_last_recovery_at_ms";
const RUNTIME_RECOVERY_NEEDED_KEY = "runtime_recovery_needed";
const RUNTIME_RECOVERY_REASON_KEY = "runtime_recovery_reason";
const RUNTIME_STARTUP_AT_MS_KEY = "runtime_startup_at_ms";
const RUNTIME_CONTINUITY_GENERATION_KEY = "runtime_continuity_generation";
const PROFILE_HOMESERVER_KEY = "profile_homeserver";
const PROFILE_USER_ID_KEY = "profile_user_id";
const PROFILE_DEVICE_ID_KEY = "profile_device_id";
const VERIFICATION_LAST_METHOD_KEY = "verification_last_method";
const VERIFICATION_LAST_VERIFIED_AT_MS_KEY = "verification_last_verified_at_ms";
const VERIFICATION_SSSS_DEFAULT_KEY_PRESENT_KEY = "verification_ssss_default_key_present";
const VERIFICATION_RECOVERY_KEY_PATH_AVAILABLE_KEY = "verification_recovery_key_path_available";
const RECOVERY_BUNDLE_FORMAT = "nullclaw.matrix.recovery-keys";
const RECOVERY_BUNDLE_VERSION: u32 = 1;
const DEVICE_KEY_REFRESH_FAILURE_AT_MS_KEY = "device_key_refresh_failure_at_ms";
const DEVICE_KEY_REFRESH_FAILURE_USER_ID_KEY = "device_key_refresh_failure_user_id";
const DEVICE_KEY_REFRESH_FAILURE_ERROR_NAME_KEY = "device_key_refresh_failure_error_name";
const DEVICE_KEY_REFRESH_FAILURE_ERROR_MESSAGE_KEY = "device_key_refresh_failure_error_message";
const ROOM_KEY_LAST_IMPORT_AT_MS_KEY = "room_key_last_import_at_ms";
const ROOM_KEY_LAST_REQUEST_AT_MS_KEY = "room_key_last_request_at_ms";
const ROOM_KEY_LAST_WITHHELD_AT_MS_KEY = "room_key_last_withheld_at_ms";
const ROOM_KEY_BACKUP_VERSION_KEY = "room_key_backup_version";
const ROOM_KEY_BACKUP_PUBLIC_KEY_KEY = "room_key_backup_public_key";
const ROOM_KEY_BACKUP_TRUSTED_KEY = "room_key_backup_trusted";
const ROOM_KEY_BACKUP_ENABLED_KEY = "room_key_backup_enabled";
const ROOM_KEY_BACKUP_LAST_ERROR_KEY = "room_key_backup_last_error";
const ROOM_KEY_REPAIR_RETENTION_MS: i64 = 7 * 24 * 60 * 60 * 1000;
const ROOM_KEY_REPAIR_REQUEST_RETRY_MS: i64 = 15 * 60 * 1000;
const TO_DEVICE_REPLAY_KEY_CONTEXT = "nullclaw.matrix.to_device_replay_key.v1";
const TO_DEVICE_SYNTHETIC_TXN_PREFIX = "__txn__:";
const TO_DEVICE_SYNTHETIC_NOSYNC_PREFIX = "__nosync__:";
const DIRECT_MESSAGE_ROUTE_EXISTING = "existing";
const DIRECT_MESSAGE_ROUTE_CREATED = "created";
const ROOM_LIFECYCLE_JOIN = "join";
const ROOM_LIFECYCLE_INVITE = "invite";
const ROOM_LIFECYCLE_LEAVE = "leave";
const ROOM_LIFECYCLE_UNKNOWN = "unknown";

fn normalizeDirectMessageRouteResolution(resolution: []const u8) []const u8 {
    return if (std.mem.eql(u8, resolution, DIRECT_MESSAGE_ROUTE_CREATED))
        DIRECT_MESSAGE_ROUTE_CREATED
    else
        DIRECT_MESSAGE_ROUTE_EXISTING;
}

fn normalizeRoomLifecycleState(lifecycle_state: []const u8) []const u8 {
    if (std.mem.eql(u8, lifecycle_state, ROOM_LIFECYCLE_JOIN)) return ROOM_LIFECYCLE_JOIN;
    if (std.mem.eql(u8, lifecycle_state, ROOM_LIFECYCLE_INVITE)) return ROOM_LIFECYCLE_INVITE;
    if (std.mem.eql(u8, lifecycle_state, ROOM_LIFECYCLE_LEAVE)) return ROOM_LIFECYCLE_LEAVE;
    return ROOM_LIFECYCLE_UNKNOWN;
}

fn parseSyncStateBoolText(value: []const u8) !bool {
    if (std.mem.eql(u8, value, "1")) return true;
    if (std.mem.eql(u8, value, "0")) return false;
    if (std.ascii.eqlIgnoreCase(value, "true") or std.ascii.eqlIgnoreCase(value, "yes") or std.ascii.eqlIgnoreCase(value, "on")) return true;
    if (std.ascii.eqlIgnoreCase(value, "false") or std.ascii.eqlIgnoreCase(value, "no") or std.ascii.eqlIgnoreCase(value, "off")) return false;
    const parsed = std.fmt.parseInt(i64, value, 10) catch return error.InvalidSyncStateValue;
    return parsed != 0;
}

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
pub const RecoveryKeyBundleSummary = struct {
    format_version: u32,
    has_olm_account: bool,
    olm_session_count: u32,
    pending_olm_session_count: u32,
    megolm_inbound_count: u32,
    megolm_outbound_count: u32,
    device_key_count: u32,
    trust_payloads_present: bool,
};
pub const UserDeviceKeyRow = struct {
    device_id: []u8,
    identity_key: []u8,
    signing_key: []u8,
    keys_json: []u8,
    verified: bool,

    pub fn deinit(self: UserDeviceKeyRow, allocator: std.mem.Allocator) void {
        allocator.free(self.device_id);
        allocator.free(self.identity_key);
        allocator.free(self.signing_key);
        allocator.free(self.keys_json);
    }
};
pub const VerificationMarkers = struct {
    last_verified_method: ?[]u8,
    last_verified_at_ms: ?i64,
    ssss_default_key_present: bool,
    recovery_key_path_available: bool,

    pub fn deinit(self: VerificationMarkers, allocator: std.mem.Allocator) void {
        if (self.last_verified_method) |value| allocator.free(value);
    }
};
pub const RecoveryModeMarkers = struct {
    recovery_needed: bool,
    recovery_reason: ?[]u8,

    pub fn deinit(self: RecoveryModeMarkers, allocator: std.mem.Allocator) void {
        if (self.recovery_reason) |value| allocator.free(value);
    }
};
pub const DeviceKeyRefreshFailureMarkers = struct {
    last_failed_at_ms: ?i64,
    user_id: ?[]u8,
    error_name: ?[]u8,
    error_message: ?[]u8,

    pub fn deinit(self: DeviceKeyRefreshFailureMarkers, allocator: std.mem.Allocator) void {
        if (self.user_id) |value| allocator.free(value);
        if (self.error_name) |value| allocator.free(value);
        if (self.error_message) |value| allocator.free(value);
    }
};
pub const RoomKeyActivityMarkers = struct {
    last_import_at_ms: ?i64,
    last_request_at_ms: ?i64,
    last_withheld_at_ms: ?i64,
};
// Loaded string fields are owned by the caller; call deinit(allocator).
pub const RoomKeyBackupStatus = struct {
    version: ?[]u8,
    public_key: ?[]u8,
    trusted: bool,
    enabled: bool,
    last_error: ?[]u8,

    pub fn deinit(self: RoomKeyBackupStatus, allocator: std.mem.Allocator) void {
        if (self.version) |value| allocator.free(value);
        if (self.public_key) |value| allocator.free(value);
        if (self.last_error) |value| allocator.free(value);
    }
};
pub const RoomKeyBackupStatusInput = struct {
    version: ?[]const u8,
    public_key: ?[]const u8,
    trusted: bool,
    enabled: bool,
    last_error: ?[]const u8,
};
const RecoveryKeyOlmAccountJson = struct {
    pickle: []const u8,
    identity_key: []const u8,
    signing_key: []const u8,
};
const RecoveryKeyOlmSessionJson = struct {
    session_id: []const u8,
    sender_key: []const u8,
    pickle: []const u8,
};
const RecoveryKeyMegolmInboundJson = struct {
    session_id: []const u8,
    room_id: []const u8,
    sender_key: []const u8,
    signing_key: []const u8,
    pickle: []const u8,
    first_known_index: u32 = 0,
    is_a2d: bool,
};
const RecoveryKeyMegolmOutboundJson = struct {
    room_id: []const u8,
    session_id: []const u8,
    pickle: []const u8,
    message_index: u32,
    created_at: i64,
    is_a2d: bool,
    rotation_messages: u32,
    rotation_ms: i64,
};
const RecoveryKeyDeviceJson = struct {
    user_id: []const u8,
    device_id: []const u8,
    identity_key: []const u8,
    signing_key: []const u8,
    keys_json: []const u8,
    verified: bool,
};
const RecoveryKeyVerificationJson = struct {
    last_verified_method: ?[]const u8,
    last_verified_at_ms: ?i64,
    ssss_default_key_present: bool,
    recovery_key_path_available: bool,
};
const RecoveryKeyOlmJson = struct {
    account: RecoveryKeyOlmAccountJson,
    sessions: []RecoveryKeyOlmSessionJson,
    pending_sessions: []RecoveryKeyOlmSessionJson,
};
const RecoveryKeyMegolmJson = struct {
    inbound_sessions: []RecoveryKeyMegolmInboundJson,
    outbound_sessions: []RecoveryKeyMegolmOutboundJson,
};
const RecoveryKeyTrustJson = struct {
    device_keys: []RecoveryKeyDeviceJson,
    verification: RecoveryKeyVerificationJson,
};
const RecoveryKeyBundleJson = struct {
    format: []const u8,
    version: u32,
    olm: RecoveryKeyOlmJson,
    megolm: RecoveryKeyMegolmJson,
    trust: RecoveryKeyTrustJson,
};
pub const RoomEventRepairRow = struct {
    event_id: []u8,
    room_id: []u8,
    sender: []u8,
    sender_key: []u8,
    session_id: []u8,

    pub fn deinit(self: RoomEventRepairRow, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.room_id);
        allocator.free(self.sender);
        allocator.free(self.sender_key);
        allocator.free(self.session_id);
    }
};
pub const RoomEventRepairRetryRow = struct {
    event_id: []u8,
    room_id: []u8,
    sender: []u8,
    content_json: []u8,

    pub fn deinit(self: RoomEventRepairRetryRow, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.room_id);
        allocator.free(self.sender);
        allocator.free(self.content_json);
    }
};
pub const DirectMessageRouteRow = struct {
    room_id: []u8,
    resolution: []u8,
    last_confirmed_at_ms: i64,

    pub fn deinit(self: DirectMessageRouteRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.resolution);
    }
};
pub const VerificationSuccess = struct {
    last_verified_method: []const u8,
    last_verified_at_ms: i64,
    ssss_default_key_present: bool = false,
    recovery_key_path_available: bool = false,
};
pub const RoomRow = struct {
    room_id: []u8,
    lifecycle_state: []u8,
    name: ?[]u8,
    encryption_algorithm: ?[]u8,
    pub fn deinit(self: RoomRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.lifecycle_state);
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
pub const RoomStateRow = struct {
    room_id: []u8,
    event_type: []u8,
    state_key: []u8,
    content_json: []u8,
    pub fn deinit(self: RoomStateRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_type);
        allocator.free(self.state_key);
        allocator.free(self.content_json);
    }
};
pub const RoomReceiptRow = struct {
    room_id: []u8,
    event_id: []u8,
    user_id: []u8,
    receipt_type: []u8,
    receipt_ts: i64,
    received_at_ms: i64,

    pub fn deinit(self: RoomReceiptRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_id);
        allocator.free(self.user_id);
        allocator.free(self.receipt_type);
    }
};
pub const AccountDataRow = struct {
    room_id: []u8,
    event_type: []u8,
    content_json: []u8,

    pub fn deinit(self: AccountDataRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};
pub const StoredEvent = struct {
    event_order: i64 = 0,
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
pub const ToDeviceInboxRow = struct {
    journal_id: i64,
    event_type: []u8,
    inner_type: ?[]u8,
    sender: []u8,
    content_json: []u8,
    decrypted_json: ?[]u8,
    sync_batch: ?[]u8,
    sync_batch_index: ?i64,
    received_at: i64,
    transaction_id: ?[]u8,

    pub fn deinit(self: ToDeviceInboxRow, allocator: std.mem.Allocator) void {
        allocator.free(self.event_type);
        if (self.inner_type) |value| allocator.free(value);
        allocator.free(self.sender);
        allocator.free(self.content_json);
        if (self.decrypted_json) |value| allocator.free(value);
        if (self.sync_batch) |value| allocator.free(value);
        if (self.transaction_id) |value| allocator.free(value);
    }
};
pub const ToDeviceInboxFilter = struct {
    event_type: ?[]const u8 = null,
    transaction_id: ?[]const u8 = null,
    sender: ?[]const u8 = null,
    inner_type: ?[]const u8 = null,
};

pub const ToDeviceInboxEvent = struct {
    event_type: []const u8,
    inner_type: ?[]const u8 = null,
    sender: []const u8,
    content_json: []const u8,
    decrypted_json: ?[]const u8 = null,
    sync_batch: ?[]const u8 = null,
    sync_batch_index: ?i64 = null,
    transaction_id: ?[]const u8 = null,
};

pub const SyncStatusRow = struct {
    sync_token: ?[]u8,
    last_successful_sync_at_ms: ?i64,

    pub fn deinit(self: SyncStatusRow, allocator: std.mem.Allocator) void {
        if (self.sync_token) |token| allocator.free(token);
    }
};

pub const RuntimeConfidenceSnapshot = struct {
    sync_token_snapshot: ?[]u8,
    last_successful_sync_at_ms: ?i64,
    last_sync_failure_at_ms: ?i64,
    last_sync_failure_error_name: ?[]u8,
    last_sync_failure_error_message: ?[]u8,
    consecutive_sync_failures: u32,
    last_recovery_at_ms: ?i64,
    daemon_start_at_ms: ?i64,
    continuity_generation: ?i64,

    pub fn deinit(self: RuntimeConfidenceSnapshot, allocator: std.mem.Allocator) void {
        if (self.sync_token_snapshot) |value| allocator.free(value);
        if (self.last_sync_failure_error_name) |value| allocator.free(value);
        if (self.last_sync_failure_error_message) |value| allocator.free(value);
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

fn bindInt64OrNull(stmt: ?*c.sqlite3_stmt, idx: c_int, val: ?i64) !void {
    if (val) |v| {
        try bindInt64(stmt, idx, v);
    } else {
        const rc = c.sqlite3_bind_null(stmt, idx);
        if (rc != c.SQLITE_OK) return error.BindFailed;
    }
}

fn writeJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn writeJsonOptionalString(writer: anytype, value: ?[]const u8) !void {
    if (value) |string| {
        try writeJsonString(writer, string);
    } else {
        try writer.writeAll("null");
    }
}

fn writeJsonOptionalI64(writer: anytype, value: ?i64) !void {
    if (value) |number| {
        try writer.print("{d}", .{number});
    } else {
        try writer.writeAll("null");
    }
}

fn isImportantToDeviceInboxEvent(event_type: []const u8) bool {
    return std.mem.startsWith(u8, event_type, "m.key.verification.") or
        std.mem.eql(u8, event_type, "m.room_key") or
        std.mem.eql(u8, event_type, "m.forwarded_room_key") or
        std.mem.eql(u8, event_type, "m.room_key_request") or
        std.mem.eql(u8, event_type, "m.room_key.withheld") or
        std.mem.eql(u8, event_type, "m.d2d") or
        std.mem.eql(u8, event_type, "io.unseal.d2d");
}

pub fn isSyntheticToDeviceReplayBatch(sync_batch: []const u8) bool {
    return sync_batch.len == 0 or
        std.mem.startsWith(u8, sync_batch, TO_DEVICE_SYNTHETIC_TXN_PREFIX) or
        std.mem.startsWith(u8, sync_batch, TO_DEVICE_SYNTHETIC_NOSYNC_PREFIX);
}

const ToDeviceReplayKey = struct {
    sync_batch: []const u8,
    sync_batch_index: i64,
};

fn buildToDeviceReplayKey(
    buffer: []u8,
    event_type: []const u8,
    inner_type: ?[]const u8,
    sender: []const u8,
    content_json: []const u8,
    decrypted_json: ?[]const u8,
    transaction_id: ?[]const u8,
    sync_batch: ?[]const u8,
    sync_batch_index: ?i64,
) !ToDeviceReplayKey {
    if (sync_batch) |batch| {
        if (sync_batch_index) |index| {
            return .{
                .sync_batch = batch,
                .sync_batch_index = index,
            };
        }
    }

    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(TO_DEVICE_REPLAY_KEY_CONTEXT);
    hasher.update("\x00event_type\x00");
    hasher.update(event_type);
    hasher.update("\x00inner_type\x00");
    if (inner_type) |value| hasher.update(value);
    hasher.update("\x00sender\x00");
    hasher.update(sender);
    hasher.update("\x00content_json\x00");
    hasher.update(content_json);
    hasher.update("\x00decrypted_json\x00");
    if (decrypted_json) |value| hasher.update(value);
    hasher.update("\x00transaction_id\x00");
    if (transaction_id) |value| {
        if (value.len != 0) hasher.update(value);
    }
    hasher.update("\x00sync_batch\x00");
    if (sync_batch) |value| hasher.update(value);
    hasher.update("\x00sync_batch_index\x00");
    if (sync_batch_index) |value| {
        var index_buf: [32]u8 = undefined;
        const index_text = try std.fmt.bufPrint(&index_buf, "{d}", .{value});
        hasher.update(index_text);
    }

    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    hasher.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    const prefix = if (transaction_id) |value|
        if (value.len != 0)
            TO_DEVICE_SYNTHETIC_TXN_PREFIX
        else
            TO_DEVICE_SYNTHETIC_NOSYNC_PREFIX
    else
        TO_DEVICE_SYNTHETIC_NOSYNC_PREFIX;
    const key = try std.fmt.bufPrint(buffer, "{s}{s}", .{ prefix, hex[0..] });
    return .{
        .sync_batch = key,
        .sync_batch_index = 0,
    };
}

fn execSql(db: ?*c.sqlite3, sql: [*:0]const u8) !void {
    var err_msg: [*c]u8 = null;
    defer if (err_msg) |msg| c.sqlite3_free(msg);
    const rc = c.sqlite3_exec(db, sql, null, null, &err_msg);
    if (rc != c.SQLITE_OK) return error.StepFailed;
}

fn getSyncStateValue(self: *MatrixStore, allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
    const sql = "SELECT value FROM sync_state WHERE key = ?1";
    var stmt: ?*c.sqlite3_stmt = null;
    const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);

    try bindText(stmt, 1, key);
    const step_rc = c.sqlite3_step(stmt);
    if (step_rc == c.SQLITE_DONE) return null;
    if (step_rc != c.SQLITE_ROW) return error.StepFailed;

    const ptr = c.sqlite3_column_text(stmt, 0);
    const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
    return try allocator.dupe(u8, ptr[0..len]);
}

fn setSyncStateValue(self: *MatrixStore, key: []const u8, value: []const u8) !void {
    const sql = "INSERT OR REPLACE INTO sync_state (key, value) VALUES (?1, ?2)";
    var stmt: ?*c.sqlite3_stmt = null;
    const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
    if (rc != c.SQLITE_OK) return error.PrepareFailed;
    defer _ = c.sqlite3_finalize(stmt);

    try bindText(stmt, 1, key);
    try bindText(stmt, 2, value);
    const step_rc = c.sqlite3_step(stmt);
    if (step_rc != c.SQLITE_DONE) return error.StepFailed;
}

const TestHooks = if (builtin.is_test) struct {
    fail_after_stage_pending_olm_session: bool = false,
    fail_next_set_sync_token: bool = false,
} else struct {};

pub const SyncHealthSnapshot = struct {
    last_success_at: ?i64,
    last_failure_at: ?i64,
    failure_error_name: ?[]u8,
    failure_error_message: ?[]u8,
    consecutive_failures: u32,

    pub fn deinit(self: SyncHealthSnapshot, allocator: std.mem.Allocator) void {
        if (self.failure_error_name) |value| allocator.free(value);
        if (self.failure_error_message) |value| allocator.free(value);
    }
};

pub const ProfileScope = struct {
    homeserver: []u8,
    user_id: []u8,
    device_id: []u8,

    pub fn deinit(self: ProfileScope, allocator: std.mem.Allocator) void {
        allocator.free(self.homeserver);
        allocator.free(self.user_id);
        allocator.free(self.device_id);
    }
};

pub const MatrixStore = struct {
    db: ?*c.sqlite3,
    allocator: std.mem.Allocator,
    test_hooks: TestHooks = .{},

    pub fn open(allocator: std.mem.Allocator, path: []const u8) !MatrixStore {
        const path_z = try allocator.dupeZ(u8, path);
        defer allocator.free(path_z);
        var db: ?*c.sqlite3 = null;
        const flags = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE | c.SQLITE_OPEN_FULLMUTEX;
        const rc = c.sqlite3_open_v2(path_z.ptr, &db, flags, null);
        if (rc != c.SQLITE_OK) {
            if (db) |d| _ = c.sqlite3_close(d);
            return error.SqliteOpenFailed;
        }
        if (db) |d| _ = c.sqlite3_busy_timeout(d, BUSY_TIMEOUT_MS);
        var self = MatrixStore{ .db = db, .allocator = allocator };
        try self.initSchema();
        try self.ensureSchemaColumns();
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
            \\CREATE TABLE IF NOT EXISTS pending_olm_sessions (
            \\  sender_key TEXT    PRIMARY KEY,
            \\  session_id TEXT    NOT NULL,
            \\  pickle     TEXT    NOT NULL,
            \\  staged_at  INTEGER NOT NULL
            \\);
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
            \\  lifecycle_state      TEXT    NOT NULL DEFAULT 'join',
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
            \\CREATE TABLE IF NOT EXISTS direct_message_routes (
            \\  sender_user_id       TEXT NOT NULL,
            \\  target_user_id       TEXT NOT NULL,
            \\  room_id              TEXT NOT NULL,
            \\  resolution           TEXT NOT NULL,
            \\  last_confirmed_at_ms INTEGER NOT NULL,
            \\  PRIMARY KEY (sender_user_id, target_user_id)
            \\);
            \\CREATE TABLE IF NOT EXISTS room_state (
            \\  room_id      TEXT NOT NULL,
            \\  event_type   TEXT NOT NULL,
            \\  state_key    TEXT NOT NULL,
            \\  content_json TEXT NOT NULL,
            \\  PRIMARY KEY (room_id, event_type, state_key)
            \\);
            \\CREATE TABLE IF NOT EXISTS account_data (
            \\  room_id      TEXT NOT NULL DEFAULT '',
            \\  event_type   TEXT NOT NULL,
            \\  content_json TEXT NOT NULL,
            \\  PRIMARY KEY (room_id, event_type)
            \\);
            \\-- room_events is the user-visible room history, including state events.
            \\-- room_state, account_data and room_members store the authoritative current projections.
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
            \\CREATE TABLE IF NOT EXISTS room_receipts (
            \\  room_id          TEXT    NOT NULL,
            \\  user_id          TEXT    NOT NULL,
            \\  receipt_type     TEXT    NOT NULL,
            \\  event_id         TEXT    NOT NULL,
            \\  receipt_ts       INTEGER NOT NULL,
            \\  received_at_ms   INTEGER NOT NULL,
            \\  PRIMARY KEY (room_id, user_id, receipt_type)
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_room_receipts_room_event ON room_receipts (room_id, event_id);
            \\CREATE INDEX IF NOT EXISTS idx_room_receipts_latest ON room_receipts (receipt_ts DESC, received_at_ms DESC);
            \\CREATE TABLE IF NOT EXISTS room_key_repairs (
            \\  event_id                   TEXT PRIMARY KEY,
            \\  room_id                    TEXT    NOT NULL,
            \\  sender                     TEXT    NOT NULL,
            \\  sender_key                 TEXT    NOT NULL,
            \\  session_id                 TEXT    NOT NULL,
            \\  repair_state               TEXT    NOT NULL,
            \\  staged_at_ms               INTEGER NOT NULL,
            \\  requested_at_ms            INTEGER,
            \\  key_material_received_at_ms INTEGER
            \\);
            \\CREATE INDEX IF NOT EXISTS idx_room_key_repairs_state_staged ON room_key_repairs (repair_state, staged_at_ms);
            \\CREATE INDEX IF NOT EXISTS idx_room_key_repairs_session ON room_key_repairs (sender_key, session_id, repair_state);
            \\CREATE TABLE IF NOT EXISTS room_key_backup_uploads (
            \\  room_id TEXT NOT NULL,
            \\  session_id TEXT NOT NULL,
            \\  version TEXT NOT NULL,
            \\  uploaded_at_ms INTEGER NOT NULL,
            \\  PRIMARY KEY (room_id, session_id, version)
            \\);
            \\-- to_device_events is a sync-batch-scoped dispatch journal for replay suppression.
            \\CREATE TABLE IF NOT EXISTS to_device_events (
            \\  id             INTEGER PRIMARY KEY AUTOINCREMENT,
            \\  event_type     TEXT    NOT NULL,
            \\  inner_type     TEXT,
            \\  sender         TEXT    NOT NULL,
            \\  content_json   TEXT    NOT NULL,
            \\  decrypted_json TEXT,
            \\  sync_batch     TEXT,
            \\  sync_batch_index INTEGER,
            \\  transaction_id TEXT,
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

    fn ensureSchemaColumns(self: *MatrixStore) !void {
        if (!try self.tableHasColumn("to_device_events", "sync_batch")) {
            try execSql(self.db, "ALTER TABLE to_device_events ADD COLUMN sync_batch TEXT");
        }
        if (!try self.tableHasColumn("to_device_events", "sync_batch_index")) {
            try execSql(self.db, "ALTER TABLE to_device_events ADD COLUMN sync_batch_index INTEGER");
        }
        if (!try self.tableHasColumn("to_device_events", "transaction_id")) {
            try execSql(self.db, "ALTER TABLE to_device_events ADD COLUMN transaction_id TEXT");
        }
        if (!try self.tableHasColumn("rooms", "lifecycle_state")) {
            try execSql(self.db, "ALTER TABLE rooms ADD COLUMN lifecycle_state TEXT NOT NULL DEFAULT 'join'");
        }
        const has_unique_index = try self.tableHasIndex("idx_to_device_events_sync_batch_index");
        if (try self.toDeviceEventsNeedsMigration()) {
            try self.migrateToDeviceEvents();
        }
        if (!has_unique_index) {
            try execSql(self.db, "CREATE UNIQUE INDEX IF NOT EXISTS idx_to_device_events_sync_batch_index ON to_device_events (sync_batch, sync_batch_index)");
        }
    }

    fn tableHasIndex(self: *MatrixStore, index_name: []const u8) !bool {
        const sql = "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = ?1 LIMIT 1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        try bindText(stmt, 1, index_name);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc == c.SQLITE_ROW) return true;
        if (step_rc == c.SQLITE_DONE) return false;
        return error.StepFailed;
    }

    fn queryHasRow(self: *MatrixStore, sql: [*:0]const u8) !bool {
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        const step_rc = c.sqlite3_step(stmt);
        if (step_rc == c.SQLITE_ROW) return true;
        if (step_rc == c.SQLITE_DONE) return false;
        return error.StepFailed;
    }

    fn queryCount(self: *MatrixStore, sql: [*:0]const u8) !u32 {
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_ROW) return error.StepFailed;
        return @as(u32, @intCast(c.sqlite3_column_int64(stmt, 0)));
    }

    fn toDeviceEventsNeedsMigration(self: *MatrixStore) !bool {
        const missing_sync_sql =
            "SELECT 1 FROM to_device_events " ++
            "WHERE sync_batch IS NULL OR sync_batch_index IS NULL " ++
            "LIMIT 1";
        if (try self.queryHasRow(missing_sync_sql)) return true;

        const duplicate_sync_sql =
            "SELECT 1 FROM to_device_events " ++
            "GROUP BY sync_batch, sync_batch_index " ++
            "HAVING COUNT(*) > 1 " ++
            "LIMIT 1";
        return try self.queryHasRow(duplicate_sync_sql);
    }

    fn migrateToDeviceEvents(self: *MatrixStore) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const select_sql =
            "SELECT id, event_type, inner_type, sender, content_json, decrypted_json, transaction_id, sync_batch, sync_batch_index " ++
            "FROM to_device_events " ++
            "WHERE sync_batch IS NULL OR sync_batch_index IS NULL";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, select_sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const id = c.sqlite3_column_int64(stmt, 0);

            const event_type_ptr = c.sqlite3_column_text(stmt, 1);
            const event_type_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const event_type = event_type_ptr[0..event_type_len];

            const inner_type: ?[]const u8 = if (c.sqlite3_column_type(stmt, 2) == c.SQLITE_NULL) null else blk: {
                const ptr = c.sqlite3_column_text(stmt, 2);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                break :blk ptr[0..len];
            };

            const sender_ptr = c.sqlite3_column_text(stmt, 3);
            const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const sender = sender_ptr[0..sender_len];

            const content_ptr = c.sqlite3_column_text(stmt, 4);
            const content_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
            const content_json = content_ptr[0..content_len];

            const decrypted_json: ?[]const u8 = if (c.sqlite3_column_type(stmt, 5) == c.SQLITE_NULL) null else blk: {
                const ptr = c.sqlite3_column_text(stmt, 5);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 5));
                break :blk ptr[0..len];
            };

            const transaction_id: ?[]const u8 = if (c.sqlite3_column_type(stmt, 6) == c.SQLITE_NULL) null else blk: {
                const ptr = c.sqlite3_column_text(stmt, 6);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 6));
                break :blk ptr[0..len];
            };

            const current_sync_batch = if (c.sqlite3_column_type(stmt, 7) == c.SQLITE_NULL) null else blk: {
                const ptr = c.sqlite3_column_text(stmt, 7);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 7));
                break :blk ptr[0..len];
            };
            const current_sync_batch_index = if (c.sqlite3_column_type(stmt, 8) == c.SQLITE_NULL) null else c.sqlite3_column_int64(stmt, 8);

            if (current_sync_batch != null and current_sync_batch_index != null) continue;

            var key_buf: [96]u8 = undefined;
            const replay_key = try buildToDeviceReplayKey(
                &key_buf,
                event_type,
                inner_type,
                sender,
                content_json,
                decrypted_json,
                transaction_id,
                current_sync_batch,
                current_sync_batch_index,
            );

            const update_sql = "UPDATE to_device_events SET sync_batch = ?2, sync_batch_index = ?3 WHERE id = ?1";
            var update_stmt: ?*c.sqlite3_stmt = null;
            rc = c.sqlite3_prepare_v2(self.db, update_sql, -1, &update_stmt, null);
            if (rc != c.SQLITE_OK) return error.PrepareFailed;
            defer _ = c.sqlite3_finalize(update_stmt);
            try bindInt64(update_stmt, 1, id);
            try bindText(update_stmt, 2, replay_key.sync_batch);
            try bindInt64(update_stmt, 3, replay_key.sync_batch_index);
            rc = c.sqlite3_step(update_stmt);
            if (rc != c.SQLITE_DONE) return error.StepFailed;
        }

        const dedupe_sql =
            "DELETE FROM to_device_events " ++
            "WHERE id NOT IN (SELECT MIN(id) FROM to_device_events GROUP BY sync_batch, sync_batch_index)";
        try execSql(self.db, dedupe_sql);

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    fn tableHasColumn(self: *MatrixStore, table_name: []const u8, column_name: []const u8) !bool {
        var sql_buf: [64]u8 = undefined;
        const sql = try std.fmt.bufPrintZ(&sql_buf, "PRAGMA table_info({s})", .{table_name});

        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql.ptr, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;
            const name_ptr = c.sqlite3_column_text(stmt, 1);
            const name_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const name = name_ptr[0..name_len];
            if (std.mem.eql(u8, name, column_name)) return true;
        }

        return false;
    }

    pub fn getSyncToken(self: *MatrixStore, allocator: std.mem.Allocator) !?[]u8 {
        return try self.getSyncStateText(allocator, SYNC_TOKEN_KEY);
    }

    pub fn getSyncStatus(self: *MatrixStore, allocator: std.mem.Allocator) !SyncStatusRow {
        const sql =
            "SELECT " ++
            "  (SELECT value FROM sync_state WHERE key = 'next_batch'), " ++
            "  (SELECT value FROM sync_state WHERE key = 'next_batch_persisted_at_ms')";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_ROW) return error.StepFailed;

        const sync_token: ?[]u8 = if (c.sqlite3_column_type(stmt, 0) == c.SQLITE_NULL) null else blk: {
            const ptr = c.sqlite3_column_text(stmt, 0);
            const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            break :blk try allocator.dupe(u8, ptr[0..len]);
        };
        errdefer if (sync_token) |token| allocator.free(token);

        const last_successful_sync_at_ms = if (c.sqlite3_column_type(stmt, 1) == c.SQLITE_NULL) null else blk: {
            const ptr = c.sqlite3_column_text(stmt, 1);
            const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const value = try allocator.dupe(u8, ptr[0..len]);
            defer allocator.free(value);
            break :blk try std.fmt.parseInt(i64, value, 10);
        };
        return .{
            .sync_token = sync_token,
            .last_successful_sync_at_ms = last_successful_sync_at_ms,
        };
    }

    fn getSyncStateText(self: *MatrixStore, allocator: std.mem.Allocator, key: []const u8) !?[]u8 {
        const sql = "SELECT value FROM sync_state WHERE key = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, key);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        const ptr = c.sqlite3_column_text(stmt, 0);
        const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        return try allocator.dupe(u8, ptr[0..len]);
    }

    fn setSyncStateText(self: *MatrixStore, key: []const u8, value: []const u8) !void {
        const sql = "INSERT OR REPLACE INTO sync_state (key, value) VALUES (?1, ?2)";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, key);
        try bindText(stmt, 2, value);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    fn setSyncStateInt(self: *MatrixStore, key: []const u8, value: i64) !void {
        const sql = "INSERT OR REPLACE INTO sync_state (key, value) VALUES (?1, ?2)";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, key);
        try bindInt64(stmt, 2, value);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    fn getSyncStateInt(self: *MatrixStore, key: []const u8) !?i64 {
        const sql = "SELECT value FROM sync_state WHERE key = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, key);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        return c.sqlite3_column_int64(stmt, 0);
    }

    fn getSyncStateBool(self: *MatrixStore, allocator: std.mem.Allocator, key: []const u8) !?bool {
        const value = try self.getSyncStateText(allocator, key);
        if (value == null) return null;
        defer allocator.free(value.?);
        return try parseSyncStateBoolText(value.?);
    }

    fn deleteSyncStateKey(self: *MatrixStore, key: []const u8) !void {
        const sql = "DELETE FROM sync_state WHERE key = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, key);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn setSyncToken(self: *MatrixStore, token: []const u8) !void {
        try self.setSyncTokenAt(token, std_compat.time.milliTimestamp());
    }

    pub fn setSyncTokenAt(self: *MatrixStore, token: []const u8, persisted_at_ms: i64) !void {
        if (builtin.is_test and self.test_hooks.fail_next_set_sync_token) {
            self.test_hooks.fail_next_set_sync_token = false;
            return error.TestInjectedSyncTokenPersistFailure;
        }
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        var timestamp_buf: [32]u8 = undefined;
        const persisted_at = try std.fmt.bufPrint(&timestamp_buf, "{d}", .{persisted_at_ms});
        try setSyncStateValue(self, SYNC_TOKEN_KEY, token);
        try setSyncStateValue(self, SYNC_TOKEN_PERSISTED_AT_KEY, persisted_at);
        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn loadSyncHealth(self: *MatrixStore, allocator: std.mem.Allocator) !SyncHealthSnapshot {
        return .{
            .last_success_at = try self.getSyncStateInt(LAST_SYNC_SUCCESS_AT_KEY),
            .last_failure_at = try self.getSyncStateInt(LAST_SYNC_FAILURE_AT_KEY),
            .failure_error_name = try self.getSyncStateText(allocator, LAST_SYNC_FAILURE_ERROR_NAME_KEY),
            .failure_error_message = try self.getSyncStateText(allocator, LAST_SYNC_FAILURE_ERROR_MESSAGE_KEY),
            .consecutive_failures = @as(u32, @intCast((try self.getSyncStateInt(SYNC_FAILURE_COUNT_KEY)) orelse 0)),
        };
    }

    pub fn loadRuntimeConfidenceMarkers(self: *MatrixStore, allocator: std.mem.Allocator) !RuntimeConfidenceSnapshot {
        var sync_status = try self.getSyncStatus(allocator);
        errdefer sync_status.deinit(allocator);

        var sync_health = try self.loadSyncHealth(allocator);
        errdefer sync_health.deinit(allocator);

        const snapshot = RuntimeConfidenceSnapshot{
            .sync_token_snapshot = sync_status.sync_token,
            .last_successful_sync_at_ms = sync_health.last_success_at,
            .last_sync_failure_at_ms = sync_health.last_failure_at,
            .last_sync_failure_error_name = sync_health.failure_error_name,
            .last_sync_failure_error_message = sync_health.failure_error_message,
            .consecutive_sync_failures = sync_health.consecutive_failures,
            .last_recovery_at_ms = try self.getSyncStateInt(RUNTIME_LAST_RECOVERY_AT_MS_KEY),
            .daemon_start_at_ms = try self.getSyncStateInt(RUNTIME_STARTUP_AT_MS_KEY),
            .continuity_generation = try self.getSyncStateInt(RUNTIME_CONTINUITY_GENERATION_KEY),
        };
        sync_status.sync_token = null;
        sync_health.failure_error_name = null;
        sync_health.failure_error_message = null;
        return snapshot;
    }

    pub fn loadProfileScope(self: *MatrixStore, allocator: std.mem.Allocator) !?ProfileScope {
        const homeserver = try self.getSyncStateText(allocator, PROFILE_HOMESERVER_KEY);
        errdefer if (homeserver) |value| allocator.free(value);
        const user_id = try self.getSyncStateText(allocator, PROFILE_USER_ID_KEY);
        errdefer if (user_id) |value| allocator.free(value);
        const device_id = try self.getSyncStateText(allocator, PROFILE_DEVICE_ID_KEY);
        errdefer if (device_id) |value| allocator.free(value);

        if (homeserver == null and user_id == null and device_id == null) return null;
        if (homeserver == null or user_id == null or device_id == null) {
            if (homeserver) |value| allocator.free(value);
            if (user_id) |value| allocator.free(value);
            if (device_id) |value| allocator.free(value);
            return error.InvalidProfileScope;
        }

        return .{
            .homeserver = homeserver.?,
            .user_id = user_id.?,
            .device_id = device_id.?,
        };
    }

    pub fn recordProfileScope(
        self: *MatrixStore,
        homeserver: []const u8,
        user_id: []const u8,
        device_id: []const u8,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        try self.setSyncStateText(PROFILE_HOMESERVER_KEY, homeserver);
        try self.setSyncStateText(PROFILE_USER_ID_KEY, user_id);
        try self.setSyncStateText(PROFILE_DEVICE_ID_KEY, device_id);

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn recordRuntimeStartup(self: *MatrixStore) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const current_generation = (try self.getSyncStateInt(RUNTIME_CONTINUITY_GENERATION_KEY)) orelse 0;
        const next_generation = current_generation + 1;

        try self.setSyncStateInt(RUNTIME_CONTINUITY_GENERATION_KEY, next_generation);
        try self.setSyncStateInt(RUNTIME_STARTUP_AT_MS_KEY, std_compat.time.milliTimestamp());

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    fn ensureRuntimeConfidenceContextAt(self: *MatrixStore, marker_at_ms: i64) !void {
        // One-shot sync paths seed startup/continuity the first time sync confidence is recorded.
        if ((try self.getSyncStateInt(RUNTIME_STARTUP_AT_MS_KEY)) == null) {
            try self.setSyncStateInt(RUNTIME_STARTUP_AT_MS_KEY, marker_at_ms);
        }
        if ((try self.getSyncStateInt(RUNTIME_CONTINUITY_GENERATION_KEY)) == null) {
            try self.setSyncStateInt(RUNTIME_CONTINUITY_GENERATION_KEY, 1);
        }
    }

    pub fn recordSuccessfulSyncAt(
        self: *MatrixStore,
        token: []const u8,
        sync_at_ms: i64,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var needs_rollback = true;
        defer if (needs_rollback) execSql(self.db, "ROLLBACK") catch {};

        try self.ensureRuntimeConfidenceContextAt(sync_at_ms);

        var timestamp_buf: [32]u8 = undefined;
        const persisted_at = try std.fmt.bufPrint(&timestamp_buf, "{d}", .{sync_at_ms});
        const current_failures = (try self.getSyncStateInt(SYNC_FAILURE_COUNT_KEY)) orelse 0;
        const had_failure = current_failures > 0 or (try self.getSyncStateInt(LAST_SYNC_FAILURE_AT_KEY)) != null;
        try setSyncStateValue(self, SYNC_TOKEN_KEY, token);
        try setSyncStateValue(self, SYNC_TOKEN_PERSISTED_AT_KEY, persisted_at);
        try self.setSyncStateInt(LAST_SYNC_SUCCESS_AT_KEY, sync_at_ms);
        if (had_failure) {
            try self.setSyncStateInt(RUNTIME_LAST_RECOVERY_AT_MS_KEY, sync_at_ms);
        }
        try self.deleteSyncStateKey(LAST_SYNC_FAILURE_AT_KEY);
        try self.deleteSyncStateKey(LAST_SYNC_FAILURE_ERROR_NAME_KEY);
        try self.deleteSyncStateKey(LAST_SYNC_FAILURE_ERROR_MESSAGE_KEY);
        try self.setSyncStateInt(SYNC_FAILURE_COUNT_KEY, 0);

        try execSql(self.db, "COMMIT");
        needs_rollback = false;
    }

    fn recordSyncSuccessMarkersAt(self: *MatrixStore, sync_at_ms: i64) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var needs_rollback = true;
        defer if (needs_rollback) execSql(self.db, "ROLLBACK") catch {};

        try self.ensureRuntimeConfidenceContextAt(sync_at_ms);

        const current_failures = (try self.getSyncStateInt(SYNC_FAILURE_COUNT_KEY)) orelse 0;
        const had_failure = current_failures > 0 or (try self.getSyncStateInt(LAST_SYNC_FAILURE_AT_KEY)) != null;
        if (had_failure) {
            try self.setSyncStateInt(RUNTIME_LAST_RECOVERY_AT_MS_KEY, sync_at_ms);
        }

        try self.setSyncStateInt(LAST_SYNC_SUCCESS_AT_KEY, sync_at_ms);
        try self.deleteSyncStateKey(LAST_SYNC_FAILURE_AT_KEY);
        try self.deleteSyncStateKey(LAST_SYNC_FAILURE_ERROR_NAME_KEY);
        try self.deleteSyncStateKey(LAST_SYNC_FAILURE_ERROR_MESSAGE_KEY);
        try self.setSyncStateInt(SYNC_FAILURE_COUNT_KEY, 0);

        try execSql(self.db, "COMMIT");
        needs_rollback = false;
    }

    pub fn recordSyncSuccess(self: *MatrixStore) !void {
        const now_ms = std_compat.time.milliTimestamp();
        const current_token = try self.getSyncToken(self.allocator);
        if (current_token) |token| {
            defer self.allocator.free(token);
            try self.recordSuccessfulSyncAt(token, now_ms);
            return;
        }
        try self.recordSyncSuccessMarkersAt(now_ms);
    }

    pub fn recordSyncFailure(
        self: *MatrixStore,
        error_name: []const u8,
        error_message: []const u8,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var needs_rollback = true;
        defer if (needs_rollback) execSql(self.db, "ROLLBACK") catch {};

        const now_ms = std_compat.time.milliTimestamp();
        try self.ensureRuntimeConfidenceContextAt(now_ms);
        const current_failures = (try self.getSyncStateInt(SYNC_FAILURE_COUNT_KEY)) orelse 0;
        const next_failures = current_failures + 1;
        const stored_error_name = error_name[0..@min(error_name.len, MAX_SYNC_FAILURE_ERROR_NAME_BYTES)];
        const stored_error_message = error_message[0..@min(error_message.len, MAX_SYNC_FAILURE_ERROR_MESSAGE_BYTES)];

        try self.setSyncStateInt(LAST_SYNC_FAILURE_AT_KEY, now_ms);
        try self.setSyncStateText(LAST_SYNC_FAILURE_ERROR_NAME_KEY, stored_error_name);
        try self.setSyncStateText(LAST_SYNC_FAILURE_ERROR_MESSAGE_KEY, stored_error_message);
        try self.setSyncStateInt(SYNC_FAILURE_COUNT_KEY, @as(i64, @intCast(next_failures)));

        try execSql(self.db, "COMMIT");
        needs_rollback = false;
    }

    pub fn upsertRoom(
        self: *MatrixStore,
        room_id: []const u8,
        name: ?[]const u8,
        encryption_algorithm: ?[]const u8,
    ) !void {
        try self.upsertRoomLifecycle(room_id, ROOM_LIFECYCLE_JOIN, name, encryption_algorithm);
    }

    pub fn upsertRoomLifecycle(
        self: *MatrixStore,
        room_id: []const u8,
        lifecycle_state: []const u8,
        name: ?[]const u8,
        encryption_algorithm: ?[]const u8,
    ) !void {
        const normalized_lifecycle_state = normalizeRoomLifecycleState(lifecycle_state);
        const joined_at: ?i64 = if (std.mem.eql(u8, normalized_lifecycle_state, ROOM_LIFECYCLE_JOIN))
            std_compat.time.milliTimestamp()
        else
            null;
        const sql =
            "INSERT INTO rooms (room_id, lifecycle_state, name, encryption_algorithm, joined_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5) " ++
            "ON CONFLICT(room_id) DO UPDATE SET " ++
            "lifecycle_state = excluded.lifecycle_state, " ++
            "name = COALESCE(excluded.name, rooms.name), " ++
            "encryption_algorithm = COALESCE(excluded.encryption_algorithm, rooms.encryption_algorithm), " ++
            "joined_at = CASE " ++
            "WHEN excluded.lifecycle_state = 'join' AND (rooms.lifecycle_state != 'join' OR rooms.joined_at IS NULL) THEN excluded.joined_at " ++
            "ELSE rooms.joined_at " ++
            "END";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, normalized_lifecycle_state);
        try bindTextOrNull(stmt, 3, name);
        try bindTextOrNull(stmt, 4, encryption_algorithm);
        try bindInt64OrNull(stmt, 5, joined_at);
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

    pub fn insertRoomReceipt(
        self: *MatrixStore,
        room_id: []const u8,
        event_id: []const u8,
        user_id: []const u8,
        receipt_type: []const u8,
        receipt_ts: ?i64,
        received_at_ms: i64,
    ) !void {
        const effective_receipt_ts = receipt_ts orelse received_at_ms;
        const sql =
            "INSERT INTO room_receipts (room_id, user_id, receipt_type, event_id, receipt_ts, received_at_ms) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6) " ++
            "ON CONFLICT(room_id, user_id, receipt_type) DO UPDATE SET " ++
            "event_id = excluded.event_id, " ++
            "receipt_ts = excluded.receipt_ts, " ++
            "received_at_ms = excluded.received_at_ms " ++
            "WHERE excluded.receipt_ts >= room_receipts.receipt_ts";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, user_id);
        try bindText(stmt, 3, receipt_type);
        try bindText(stmt, 4, event_id);
        try bindInt64(stmt, 5, effective_receipt_ts);
        try bindInt64(stmt, 6, received_at_ms);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn recordRoomEventRepairCandidate(
        self: *MatrixStore,
        event_id: []const u8,
        room_id: []const u8,
        sender: []const u8,
        sender_key: []const u8,
        session_id: []const u8,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const now_ms = std_compat.time.milliTimestamp();
        const cutoff_ms = if (now_ms > ROOM_KEY_REPAIR_RETENTION_MS) now_ms - ROOM_KEY_REPAIR_RETENTION_MS else 0;
        try self.pruneStaleRoomEventRepairs(cutoff_ms);

        const sql =
            "INSERT OR IGNORE INTO room_key_repairs " ++
            "(event_id, room_id, sender, sender_key, session_id, repair_state, staged_at_ms) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, 'pending', ?6)";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, event_id);
        try bindText(stmt, 2, room_id);
        try bindText(stmt, 3, sender);
        try bindText(stmt, 4, sender_key);
        try bindText(stmt, 5, session_id);
        try bindInt64(stmt, 6, now_ms);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    fn pruneStaleRoomEventRepairs(self: *MatrixStore, cutoff_ms: i64) !void {
        const sql = "DELETE FROM room_key_repairs WHERE staged_at_ms < ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindInt64(stmt, 1, cutoff_ms);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn reserveNextRoomEventRepairRequest(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
    ) !?RoomEventRepairRow {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const now_ms = std_compat.time.milliTimestamp();
        const retry_cutoff_ms = if (now_ms > ROOM_KEY_REPAIR_REQUEST_RETRY_MS) now_ms - ROOM_KEY_REPAIR_REQUEST_RETRY_MS else 0;

        const select_sql =
            "SELECT event_id, room_id, sender, sender_key, session_id " ++
            "FROM room_key_repairs " ++
            "WHERE repair_state = 'pending' OR (repair_state = 'requested' AND (requested_at_ms IS NULL OR requested_at_ms <= ?1)) " ++
            "ORDER BY CASE repair_state WHEN 'pending' THEN 0 ELSE 1 END, staged_at_ms ASC, event_id ASC " ++
            "LIMIT 1";
        var select_stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, select_sql, -1, &select_stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(select_stmt);
        try bindInt64(select_stmt, 1, retry_cutoff_ms);

        rc = c.sqlite3_step(select_stmt);
        if (rc == c.SQLITE_DONE) {
            try execSql(self.db, "COMMIT");
            committed = true;
            return null;
        }
        if (rc != c.SQLITE_ROW) return error.StepFailed;

        const event_id_ptr = c.sqlite3_column_text(select_stmt, 0);
        const event_id_len: usize = @intCast(c.sqlite3_column_bytes(select_stmt, 0));
        const event_id = try allocator.dupe(u8, event_id_ptr[0..event_id_len]);
        errdefer allocator.free(event_id);
        const room_id_ptr = c.sqlite3_column_text(select_stmt, 1);
        const room_id_len: usize = @intCast(c.sqlite3_column_bytes(select_stmt, 1));
        const room_id = try allocator.dupe(u8, room_id_ptr[0..room_id_len]);
        errdefer allocator.free(room_id);
        const sender_ptr = c.sqlite3_column_text(select_stmt, 2);
        const sender_len: usize = @intCast(c.sqlite3_column_bytes(select_stmt, 2));
        const sender = try allocator.dupe(u8, sender_ptr[0..sender_len]);
        errdefer allocator.free(sender);
        const sender_key_ptr = c.sqlite3_column_text(select_stmt, 3);
        const sender_key_len: usize = @intCast(c.sqlite3_column_bytes(select_stmt, 3));
        const sender_key = try allocator.dupe(u8, sender_key_ptr[0..sender_key_len]);
        errdefer allocator.free(sender_key);
        const session_id_ptr = c.sqlite3_column_text(select_stmt, 4);
        const session_id_len: usize = @intCast(c.sqlite3_column_bytes(select_stmt, 4));
        const session_id = try allocator.dupe(u8, session_id_ptr[0..session_id_len]);
        errdefer allocator.free(session_id);

        const update_sql =
            "UPDATE room_key_repairs SET repair_state = 'requested', requested_at_ms = ?2 " ++
            "WHERE event_id = ?1";
        var update_stmt: ?*c.sqlite3_stmt = null;
        rc = c.sqlite3_prepare_v2(self.db, update_sql, -1, &update_stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(update_stmt);
        try bindText(update_stmt, 1, event_id);
        try bindInt64(update_stmt, 2, now_ms);
        rc = c.sqlite3_step(update_stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;

        try execSql(self.db, "COMMIT");
        committed = true;

        return .{
            .event_id = event_id,
            .room_id = room_id,
            .sender = sender,
            .sender_key = sender_key,
            .session_id = session_id,
        };
    }

    pub fn requeueRoomEventRepairRequest(self: *MatrixStore, event_id: []const u8) !void {
        const sql = "UPDATE room_key_repairs SET repair_state = 'pending', requested_at_ms = NULL, key_material_received_at_ms = NULL WHERE event_id = ?1 AND repair_state = 'requested'";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, event_id);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn markRoomKeyMaterialAvailable(self: *MatrixStore, sender_key: []const u8, session_id: []const u8) !void {
        const sql =
            "UPDATE room_key_repairs SET repair_state = 'ready', key_material_received_at_ms = ?3 " ++
            "WHERE sender_key = ?1 AND session_id = ?2 AND repair_state != 'ready'";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, sender_key);
        try bindText(stmt, 2, session_id);
        try bindInt64(stmt, 3, std_compat.time.milliTimestamp());
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn listRoomEventRepairRetries(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        sender_key: []const u8,
        session_id: []const u8,
    ) ![]RoomEventRepairRetryRow {
        const sql =
            "SELECT r.event_id, r.room_id, r.sender, r.content_json " ++
            "FROM room_events r " ++
            "INNER JOIN room_key_repairs q ON q.event_id = r.event_id " ++
            "WHERE q.sender_key = ?1 AND q.session_id = ?2 AND q.repair_state = 'ready' " ++
            "ORDER BY q.staged_at_ms ASC, r.origin_server_ts ASC, r.rowid ASC";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, sender_key);
        try bindText(stmt, 2, session_id);

        var rows: std.ArrayListUnmanaged(RoomEventRepairRetryRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            const step_rc = c.sqlite3_step(stmt);
            if (step_rc == c.SQLITE_DONE) break;
            if (step_rc != c.SQLITE_ROW) return error.StepFailed;

            const event_id_ptr = c.sqlite3_column_text(stmt, 0);
            const event_id_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const event_id = try allocator.dupe(u8, event_id_ptr[0..event_id_len]);
            errdefer allocator.free(event_id);

            const room_id_ptr = c.sqlite3_column_text(stmt, 1);
            const room_id_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const room_id = try allocator.dupe(u8, room_id_ptr[0..room_id_len]);
            errdefer allocator.free(room_id);

            const sender_ptr = c.sqlite3_column_text(stmt, 2);
            const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const sender = try allocator.dupe(u8, sender_ptr[0..sender_len]);
            errdefer allocator.free(sender);

            const content_ptr = c.sqlite3_column_text(stmt, 3);
            const content_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const content_json = try allocator.dupe(u8, content_ptr[0..content_len]);
            errdefer allocator.free(content_json);

            try rows.append(allocator, .{
                .event_id = event_id,
                .room_id = room_id,
                .sender = sender,
                .content_json = content_json,
            });
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn markRoomEventRepaired(self: *MatrixStore, event_id: []const u8, decrypted_json: []const u8) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const update_room_sql = "UPDATE room_events SET decrypted_json = ?2 WHERE event_id = ?1";
        var room_stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, update_room_sql, -1, &room_stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(room_stmt);
        try bindText(room_stmt, 1, event_id);
        try bindText(room_stmt, 2, decrypted_json);
        rc = c.sqlite3_step(room_stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;

        const delete_repair_sql = "DELETE FROM room_key_repairs WHERE event_id = ?1";
        var repair_stmt: ?*c.sqlite3_stmt = null;
        rc = c.sqlite3_prepare_v2(self.db, delete_repair_sql, -1, &repair_stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(repair_stmt);
        try bindText(repair_stmt, 1, event_id);
        rc = c.sqlite3_step(repair_stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn insertToDeviceEvent(
        self: *MatrixStore,
        event_type: []const u8,
        inner_type: ?[]const u8,
        sender: []const u8,
        content_json: []const u8,
        decrypted_json: ?[]const u8,
        sync_batch: ?[]const u8,
        sync_batch_index: ?i64,
    ) !void {
        var key_buf: [96]u8 = undefined;
        const replay_key = try buildToDeviceReplayKey(
            &key_buf,
            event_type,
            inner_type,
            sender,
            content_json,
            decrypted_json,
            null,
            sync_batch,
            sync_batch_index,
        );
        const sql =
            "INSERT INTO to_device_events " ++
            "(event_type, inner_type, sender, content_json, decrypted_json, sync_batch, sync_batch_index, received_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8) " ++
            "ON CONFLICT(sync_batch, sync_batch_index) DO NOTHING";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, event_type);
        try bindTextOrNull(stmt, 2, inner_type);
        try bindText(stmt, 3, sender);
        try bindText(stmt, 4, content_json);
        try bindTextOrNull(stmt, 5, decrypted_json);
        try bindText(stmt, 6, replay_key.sync_batch);
        try bindInt64(stmt, 7, replay_key.sync_batch_index);
        try bindInt64(stmt, 8, std_compat.time.milliTimestamp());
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn insertToDeviceInboxEvent(self: *MatrixStore, event: ToDeviceInboxEvent) !void {
        if (!isImportantToDeviceInboxEvent(event.event_type)) return;
        var key_buf: [96]u8 = undefined;
        const replay_key = try buildToDeviceReplayKey(
            &key_buf,
            event.event_type,
            event.inner_type,
            event.sender,
            event.content_json,
            event.decrypted_json,
            event.transaction_id,
            event.sync_batch,
            event.sync_batch_index,
        );
        const sql =
            "INSERT INTO to_device_events " ++
            "(event_type, inner_type, sender, content_json, decrypted_json, sync_batch, sync_batch_index, transaction_id, received_at) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9) " ++
            "ON CONFLICT(sync_batch, sync_batch_index) DO NOTHING";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, event.event_type);
        try bindTextOrNull(stmt, 2, event.inner_type);
        try bindText(stmt, 3, event.sender);
        try bindText(stmt, 4, event.content_json);
        try bindTextOrNull(stmt, 5, event.decrypted_json);
        try bindText(stmt, 6, replay_key.sync_batch);
        try bindInt64(stmt, 7, replay_key.sync_batch_index);
        try bindTextOrNull(stmt, 8, event.transaction_id);
        try bindInt64(stmt, 9, std_compat.time.milliTimestamp());
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn insertInboxToDeviceEvent(
        self: *MatrixStore,
        event_type: []const u8,
        inner_type: ?[]const u8,
        sender: []const u8,
        content_json: []const u8,
        decrypted_json: ?[]const u8,
        sync_batch: ?[]const u8,
        sync_batch_index: ?i64,
        transaction_id: []const u8,
    ) !void {
        try self.insertToDeviceInboxEvent(.{
            .event_type = event_type,
            .inner_type = inner_type,
            .sender = sender,
            .content_json = content_json,
            .decrypted_json = decrypted_json,
            .sync_batch = sync_batch,
            .sync_batch_index = sync_batch_index,
            .transaction_id = transaction_id,
        });
    }

    pub fn listInboxToDeviceEventsAfter(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        after_journal_id: ?i64,
        filter: ToDeviceInboxFilter,
    ) ![]ToDeviceInboxRow {
        const sql =
            "SELECT id, event_type, inner_type, sender, content_json, decrypted_json, sync_batch, sync_batch_index, received_at, transaction_id " ++
            "FROM to_device_events " ++
            "WHERE (?1 IS NULL OR id > ?1) " ++
            "AND (?2 IS NULL OR event_type = ?2) " ++
            "AND (?3 IS NULL OR inner_type = ?3) " ++
            "AND (?4 IS NULL OR sender = ?4) " ++
            "AND (?5 IS NULL OR transaction_id = ?5) " ++
            "ORDER BY id ASC";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindInt64OrNull(stmt, 1, after_journal_id);
        try bindTextOrNull(stmt, 2, filter.event_type);
        try bindTextOrNull(stmt, 3, filter.inner_type);
        try bindTextOrNull(stmt, 4, filter.sender);
        try bindTextOrNull(stmt, 5, filter.transaction_id);

        var rows: std.ArrayListUnmanaged(ToDeviceInboxRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const journal_id = c.sqlite3_column_int64(stmt, 0);

            const event_type_ptr = c.sqlite3_column_text(stmt, 1);
            const event_type_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const event_type = try allocator.dupe(u8, event_type_ptr[0..event_type_len]);
            errdefer allocator.free(event_type);

            const inner_type: ?[]u8 = if (c.sqlite3_column_type(stmt, 2) == c.SQLITE_NULL)
                null
            else blk: {
                const ptr = c.sqlite3_column_text(stmt, 2);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                break :blk try allocator.dupe(u8, ptr[0..len]);
            };
            errdefer if (inner_type) |value| allocator.free(value);

            const sender_ptr = c.sqlite3_column_text(stmt, 3);
            const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const sender = try allocator.dupe(u8, sender_ptr[0..sender_len]);
            errdefer allocator.free(sender);

            const content_ptr = c.sqlite3_column_text(stmt, 4);
            const content_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
            const content_json = try allocator.dupe(u8, content_ptr[0..content_len]);
            errdefer allocator.free(content_json);

            const decrypted_json: ?[]u8 = if (c.sqlite3_column_type(stmt, 5) == c.SQLITE_NULL)
                null
            else blk: {
                const ptr = c.sqlite3_column_text(stmt, 5);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 5));
                break :blk try allocator.dupe(u8, ptr[0..len]);
            };
            errdefer if (decrypted_json) |value| allocator.free(value);

            const sync_batch: ?[]u8 = if (c.sqlite3_column_type(stmt, 6) == c.SQLITE_NULL)
                null
            else blk: {
                const ptr = c.sqlite3_column_text(stmt, 6);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 6));
                break :blk try allocator.dupe(u8, ptr[0..len]);
            };
            errdefer if (sync_batch) |value| allocator.free(value);

            const sync_batch_index: ?i64 = if (c.sqlite3_column_type(stmt, 7) == c.SQLITE_NULL)
                null
            else
                c.sqlite3_column_int64(stmt, 7);

            const received_at = c.sqlite3_column_int64(stmt, 8);

            const transaction_id: ?[]u8 = if (c.sqlite3_column_type(stmt, 9) == c.SQLITE_NULL)
                null
            else blk: {
                const ptr = c.sqlite3_column_text(stmt, 9);
                const len: usize = @intCast(c.sqlite3_column_bytes(stmt, 9));
                break :blk try allocator.dupe(u8, ptr[0..len]);
            };
            errdefer if (transaction_id) |value| allocator.free(value);

            try rows.append(allocator, .{
                .journal_id = journal_id,
                .event_type = event_type,
                .inner_type = inner_type,
                .sender = sender,
                .content_json = content_json,
                .decrypted_json = decrypted_json,
                .sync_batch = sync_batch,
                .sync_batch_index = sync_batch_index,
                .received_at = received_at,
                .transaction_id = transaction_id,
            });
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn listToDeviceInboxEvents(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        filter: ToDeviceInboxFilter,
    ) ![]ToDeviceInboxRow {
        return try self.listInboxToDeviceEventsAfter(allocator, null, filter);
    }

    pub fn getRecentRoomEvents(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        limit: u32,
    ) ![]StoredEvent {
        const sql =
            "SELECT rowid, event_id, sender, event_type, content_json, decrypted_json, origin_server_ts " ++
            "FROM room_events WHERE room_id = ?1 " ++
            "ORDER BY origin_server_ts DESC, rowid ASC LIMIT ?2";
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
            const event_order: i64 = c.sqlite3_column_int64(stmt, 0);
            const eid_ptr = c.sqlite3_column_text(stmt, 1);
            const eid_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const event_id = try allocator.dupe(u8, eid_ptr[0..eid_len]);
            errdefer allocator.free(event_id);
            const sndr_ptr = c.sqlite3_column_text(stmt, 2);
            const sndr_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const sender = try allocator.dupe(u8, sndr_ptr[0..sndr_len]);
            errdefer allocator.free(sender);
            const et_ptr = c.sqlite3_column_text(stmt, 3);
            const et_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const event_type = try allocator.dupe(u8, et_ptr[0..et_len]);
            errdefer allocator.free(event_type);
            const cj_ptr = c.sqlite3_column_text(stmt, 4);
            const cj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
            const content_json = try allocator.dupe(u8, cj_ptr[0..cj_len]);
            errdefer allocator.free(content_json);
            const decrypted_json: ?[]u8 = if (c.sqlite3_column_type(stmt, 5) == c.SQLITE_NULL)
                null
            else blk: {
                const dj_ptr = c.sqlite3_column_text(stmt, 5);
                const dj_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 5));
                break :blk try allocator.dupe(u8, dj_ptr[0..dj_len]);
            };
            errdefer if (decrypted_json) |d| allocator.free(d);
            const ts: i64 = c.sqlite3_column_int64(stmt, 6);
            try events.append(allocator, StoredEvent{
                .event_order = event_order,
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

    pub fn getRoomReceiptRowsForEvent(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        event_id: []const u8,
    ) ![]RoomReceiptRow {
        const sql =
            "SELECT room_id, event_id, user_id, receipt_type, receipt_ts, received_at_ms FROM room_receipts " ++
            "WHERE room_id = ?1 AND event_id = ?2 " ++
            "ORDER BY receipt_ts DESC, received_at_ms DESC, user_id ASC, receipt_type ASC";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, event_id);

        var rows: std.ArrayListUnmanaged(RoomReceiptRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const room_ptr = c.sqlite3_column_text(stmt, 0);
            const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const owned_room_id = try allocator.dupe(u8, room_ptr[0..room_len]);
            errdefer allocator.free(owned_room_id);

            const event_ptr = c.sqlite3_column_text(stmt, 1);
            const event_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const owned_event_id = try allocator.dupe(u8, event_ptr[0..event_len]);
            errdefer allocator.free(owned_event_id);

            const user_ptr = c.sqlite3_column_text(stmt, 2);
            const user_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const owned_user_id = try allocator.dupe(u8, user_ptr[0..user_len]);
            errdefer allocator.free(owned_user_id);

            const type_ptr = c.sqlite3_column_text(stmt, 3);
            const type_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const owned_receipt_type = try allocator.dupe(u8, type_ptr[0..type_len]);
            errdefer allocator.free(owned_receipt_type);

            try rows.append(allocator, .{
                .room_id = owned_room_id,
                .event_id = owned_event_id,
                .user_id = owned_user_id,
                .receipt_type = owned_receipt_type,
                .receipt_ts = c.sqlite3_column_int64(stmt, 4),
                .received_at_ms = c.sqlite3_column_int64(stmt, 5),
            });
        }

        return try rows.toOwnedSlice(allocator);
    }

    pub fn getRoomReceiptRowsForRoom(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) ![]RoomReceiptRow {
        const sql =
            "SELECT room_id, event_id, user_id, receipt_type, receipt_ts, received_at_ms FROM room_receipts " ++
            "WHERE room_id = ?1 " ++
            "ORDER BY event_id ASC, receipt_ts DESC, received_at_ms DESC, user_id ASC, receipt_type ASC";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);

        var rows: std.ArrayListUnmanaged(RoomReceiptRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const room_ptr = c.sqlite3_column_text(stmt, 0);
            const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const owned_room_id = try allocator.dupe(u8, room_ptr[0..room_len]);
            errdefer allocator.free(owned_room_id);

            const event_ptr = c.sqlite3_column_text(stmt, 1);
            const event_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const owned_event_id = try allocator.dupe(u8, event_ptr[0..event_len]);
            errdefer allocator.free(owned_event_id);

            const user_ptr = c.sqlite3_column_text(stmt, 2);
            const user_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const owned_user_id = try allocator.dupe(u8, user_ptr[0..user_len]);
            errdefer allocator.free(owned_user_id);

            const type_ptr = c.sqlite3_column_text(stmt, 3);
            const type_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const owned_receipt_type = try allocator.dupe(u8, type_ptr[0..type_len]);
            errdefer allocator.free(owned_receipt_type);

            try rows.append(allocator, .{
                .room_id = owned_room_id,
                .event_id = owned_event_id,
                .user_id = owned_user_id,
                .receipt_type = owned_receipt_type,
                .receipt_ts = c.sqlite3_column_int64(stmt, 4),
                .received_at_ms = c.sqlite3_column_int64(stmt, 5),
            });
        }

        return try rows.toOwnedSlice(allocator);
    }

    pub fn loadLatestRoomReceipt(self: *MatrixStore, allocator: std.mem.Allocator) !?RoomReceiptRow {
        const sql =
            "SELECT room_id, event_id, user_id, receipt_type, receipt_ts, received_at_ms FROM room_receipts " ++
            "ORDER BY receipt_ts DESC, received_at_ms DESC, room_id ASC, event_id ASC, user_id ASC, receipt_type ASC LIMIT 1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        const step_rc = c.sqlite3_step(stmt);
        if (step_rc == c.SQLITE_DONE) return null;
        if (step_rc != c.SQLITE_ROW) return error.StepFailed;

        const room_ptr = c.sqlite3_column_text(stmt, 0);
        const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const room_id = try allocator.dupe(u8, room_ptr[0..room_len]);
        errdefer allocator.free(room_id);

        const event_ptr = c.sqlite3_column_text(stmt, 1);
        const event_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const event_id = try allocator.dupe(u8, event_ptr[0..event_len]);
        errdefer allocator.free(event_id);

        const user_ptr = c.sqlite3_column_text(stmt, 2);
        const user_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
        const user_id = try allocator.dupe(u8, user_ptr[0..user_len]);
        errdefer allocator.free(user_id);

        const type_ptr = c.sqlite3_column_text(stmt, 3);
        const type_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
        const receipt_type = try allocator.dupe(u8, type_ptr[0..type_len]);
        errdefer allocator.free(receipt_type);

        return .{
            .room_id = room_id,
            .event_id = event_id,
            .user_id = user_id,
            .receipt_type = receipt_type,
            .receipt_ts = c.sqlite3_column_int64(stmt, 4),
            .received_at_ms = c.sqlite3_column_int64(stmt, 5),
        };
    }

    pub fn countRoomReceipts(self: *MatrixStore) !u32 {
        const sql = "SELECT COUNT(*) FROM room_receipts";
        return try self.queryCount(sql);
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
        try bindInt64(stmt, 4, std_compat.time.milliTimestamp());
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
        try bindInt64(stmt, 4, std_compat.time.milliTimestamp());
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

    pub fn stagePendingOlmSession(
        self: *MatrixStore,
        session_id: []const u8,
        sender_key: []const u8,
        pickle: []const u8,
    ) !void {
        const sql =
            "INSERT OR REPLACE INTO pending_olm_sessions (sender_key, session_id, pickle, staged_at) " ++
            "VALUES (?1, ?2, ?3, ?4)";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, sender_key);
        try bindText(stmt, 2, session_id);
        try bindText(stmt, 3, pickle);
        try bindInt64(stmt, 4, std_compat.time.milliTimestamp());
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn clearPendingOlmSession(self: *MatrixStore, sender_key: []const u8) !void {
        const sql = "DELETE FROM pending_olm_sessions WHERE sender_key = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, sender_key);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn resetOlmSessionsForSenderKey(self: *MatrixStore, sender_key: []const u8) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const delete_olm_sql = "DELETE FROM olm_sessions WHERE sender_key = ?1";
        var delete_olm_stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, delete_olm_sql, -1, &delete_olm_stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(delete_olm_stmt);
        try bindText(delete_olm_stmt, 1, sender_key);
        rc = c.sqlite3_step(delete_olm_stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;

        try self.clearPendingOlmSession(sender_key);
        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn persistOlmSessionDurably(
        self: *MatrixStore,
        session_id: []const u8,
        sender_key: []const u8,
        pickle: []const u8,
    ) !void {
        try self.stagePendingOlmSession(session_id, sender_key, pickle);
        if (builtin.is_test and self.test_hooks.fail_after_stage_pending_olm_session) {
            return error.TestInjectedPendingOlmPersistFailure;
        }
        try self.replaceOlmSession(session_id, sender_key, pickle);
        try self.clearPendingOlmSession(sender_key);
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

    pub fn listPendingOlmSessions(self: *MatrixStore, allocator: std.mem.Allocator) ![]OlmSessionRow {
        const sql =
            "SELECT session_id, sender_key, pickle FROM pending_olm_sessions " ++
            "ORDER BY staged_at ASC, sender_key ASC";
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

    pub fn deleteMegolmOutbound(self: *MatrixStore, room_id: []const u8) !void {
        const sql = "DELETE FROM megolm_outbound_sessions WHERE room_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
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

    pub fn listDeviceKeysForUser(self: *MatrixStore, allocator: std.mem.Allocator, user_id: []const u8) ![]UserDeviceKeyRow {
        const sql =
            "SELECT device_id, identity_key, signing_key, keys_json, verified FROM device_keys " ++
            "WHERE user_id = ?1 ORDER BY device_id";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, user_id);

        var rows: std.ArrayListUnmanaged(UserDeviceKeyRow) = .empty;
        errdefer {
            for (rows.items) |row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const device_ptr = c.sqlite3_column_text(stmt, 0);
            const device_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const owned_device_id = try allocator.dupe(u8, device_ptr[0..device_len]);
            errdefer allocator.free(owned_device_id);

            const identity_ptr = c.sqlite3_column_text(stmt, 1);
            const identity_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const owned_identity_key = try allocator.dupe(u8, identity_ptr[0..identity_len]);
            errdefer allocator.free(owned_identity_key);

            const signing_ptr = c.sqlite3_column_text(stmt, 2);
            const signing_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const owned_signing_key = try allocator.dupe(u8, signing_ptr[0..signing_len]);
            errdefer allocator.free(owned_signing_key);

            const keys_ptr = c.sqlite3_column_text(stmt, 3);
            const keys_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const owned_keys_json = try allocator.dupe(u8, keys_ptr[0..keys_len]);
            errdefer allocator.free(owned_keys_json);

            try rows.append(allocator, .{
                .device_id = owned_device_id,
                .identity_key = owned_identity_key,
                .signing_key = owned_signing_key,
                .keys_json = owned_keys_json,
                .verified = c.sqlite3_column_int64(stmt, 4) != 0,
            });
        }

        return try rows.toOwnedSlice(allocator);
    }

    pub fn deleteDeviceKeysForUser(self: *MatrixStore, user_id: []const u8) !void {
        const sql = "DELETE FROM device_keys WHERE user_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, user_id);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    // Best-effort update: some tests exercise verification success without
    // seeding a device_keys row first. In those cases, leave the store unchanged.
    fn setDeviceKeyVerified(self: *MatrixStore, user_id: []const u8, device_id: []const u8, verified: bool) !void {
        const sql = "UPDATE device_keys SET verified = ?3 WHERE user_id = ?1 AND device_id = ?2";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, user_id);
        try bindText(stmt, 2, device_id);
        try bindInt64(stmt, 3, if (verified) 1 else 0);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn loadVerificationMarkers(self: *MatrixStore, allocator: std.mem.Allocator) !VerificationMarkers {
        const last_verified_method = try self.getSyncStateText(allocator, VERIFICATION_LAST_METHOD_KEY);
        errdefer if (last_verified_method) |value| allocator.free(value);

        return .{
            .last_verified_method = last_verified_method,
            .last_verified_at_ms = try self.getSyncStateInt(VERIFICATION_LAST_VERIFIED_AT_MS_KEY),
            .ssss_default_key_present = ((try self.getSyncStateInt(VERIFICATION_SSSS_DEFAULT_KEY_PRESENT_KEY)) orelse 0) != 0,
            .recovery_key_path_available = ((try self.getSyncStateInt(VERIFICATION_RECOVERY_KEY_PATH_AVAILABLE_KEY)) orelse 0) != 0,
        };
    }

    pub fn loadRecoveryModeMarkers(self: *MatrixStore, allocator: std.mem.Allocator) !RecoveryModeMarkers {
        const recovery_reason = try self.getSyncStateText(allocator, RUNTIME_RECOVERY_REASON_KEY);
        errdefer if (recovery_reason) |value| allocator.free(value);

        return .{
            .recovery_needed = ((try self.getSyncStateInt(RUNTIME_RECOVERY_NEEDED_KEY)) orelse 0) != 0,
            .recovery_reason = recovery_reason,
        };
    }

    pub fn reconcileRecoveryModeState(self: *MatrixStore) !void {
        if (try self.loadOlmAccount(self.allocator)) |row| {
            row.deinit(self.allocator);
            return;
        }

        const markers = try self.loadRecoveryModeMarkers(self.allocator);
        defer markers.deinit(self.allocator);
        if (!markers.recovery_needed or markers.recovery_reason == null) {
            try self.recordRecoveryNeeded("missing olm account");
        }
    }

    fn persistRecoveryNeededState(self: *MatrixStore, reason: []const u8) !void {
        const stored_reason = reason[0..@min(reason.len, MAX_RECOVERY_REASON_BYTES)];
        try self.setSyncStateInt(RUNTIME_RECOVERY_NEEDED_KEY, 1);
        try self.setSyncStateText(RUNTIME_RECOVERY_REASON_KEY, stored_reason);
    }

    fn clearRecoveryNeededState(self: *MatrixStore) !void {
        try self.deleteSyncStateKey(RUNTIME_RECOVERY_NEEDED_KEY);
        try self.deleteSyncStateKey(RUNTIME_RECOVERY_REASON_KEY);
    }

    pub fn recordRecoveryNeeded(self: *MatrixStore, reason: []const u8) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        try self.persistRecoveryNeededState(reason);

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn recordRecoveryRestore(self: *MatrixStore) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        try self.clearRecoveryNeededState();
        try self.setSyncStateInt(RUNTIME_LAST_RECOVERY_AT_MS_KEY, std_compat.time.milliTimestamp());

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn loadDeviceKeyRefreshFailure(self: *MatrixStore, allocator: std.mem.Allocator) !DeviceKeyRefreshFailureMarkers {
        const user_id = try self.getSyncStateText(allocator, DEVICE_KEY_REFRESH_FAILURE_USER_ID_KEY);
        errdefer if (user_id) |value| allocator.free(value);
        const error_name = try self.getSyncStateText(allocator, DEVICE_KEY_REFRESH_FAILURE_ERROR_NAME_KEY);
        errdefer if (error_name) |value| allocator.free(value);
        const error_message = try self.getSyncStateText(allocator, DEVICE_KEY_REFRESH_FAILURE_ERROR_MESSAGE_KEY);
        errdefer if (error_message) |value| allocator.free(value);

        return .{
            .last_failed_at_ms = try self.getSyncStateInt(DEVICE_KEY_REFRESH_FAILURE_AT_MS_KEY),
            .user_id = user_id,
            .error_name = error_name,
            .error_message = error_message,
        };
    }

    pub fn loadRoomKeyActivityMarkers(self: *MatrixStore) !RoomKeyActivityMarkers {
        return .{
            .last_import_at_ms = try self.getSyncStateInt(ROOM_KEY_LAST_IMPORT_AT_MS_KEY),
            .last_request_at_ms = try self.getSyncStateInt(ROOM_KEY_LAST_REQUEST_AT_MS_KEY),
            .last_withheld_at_ms = try self.getSyncStateInt(ROOM_KEY_LAST_WITHHELD_AT_MS_KEY),
        };
    }

    pub fn loadRoomKeyBackupStatus(self: *MatrixStore, allocator: std.mem.Allocator) !RoomKeyBackupStatus {
        const version = try self.getSyncStateText(allocator, ROOM_KEY_BACKUP_VERSION_KEY);
        errdefer if (version) |value| allocator.free(value);
        const public_key = try self.getSyncStateText(allocator, ROOM_KEY_BACKUP_PUBLIC_KEY_KEY);
        errdefer if (public_key) |value| allocator.free(value);
        const last_error = try self.getSyncStateText(allocator, ROOM_KEY_BACKUP_LAST_ERROR_KEY);
        errdefer if (last_error) |value| allocator.free(value);

        return .{
            .version = version,
            .public_key = public_key,
            .trusted = (try self.getSyncStateBool(allocator, ROOM_KEY_BACKUP_TRUSTED_KEY)) orelse false,
            .enabled = (try self.getSyncStateBool(allocator, ROOM_KEY_BACKUP_ENABLED_KEY)) orelse false,
            .last_error = last_error,
        };
    }

    pub fn countPendingUndecryptableRoomEvents(self: *MatrixStore) !u32 {
        const sql = "SELECT COUNT(*) FROM room_events WHERE event_type = 'm.room.encrypted' AND decrypted_json IS NULL";
        return try self.queryCount(sql);
    }

    pub fn countToDeviceKeyMaterialEvents(self: *MatrixStore) !u32 {
        const sql =
            "SELECT COUNT(*) FROM to_device_events " ++
            "WHERE decrypted_json IS NULL " ++
            "AND (event_type IN ('m.room_key', 'm.forwarded_room_key') " ++
            "OR inner_type IN ('m.room_key', 'm.forwarded_room_key'))";
        return try self.queryCount(sql);
    }

    pub fn recordDeviceKeyRefreshFailure(
        self: *MatrixStore,
        user_id: []const u8,
        error_name: []const u8,
        error_message: []const u8,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const stored_error_name = error_name[0..@min(error_name.len, MAX_SYNC_FAILURE_ERROR_NAME_BYTES)];
        const stored_error_message = error_message[0..@min(error_message.len, MAX_SYNC_FAILURE_ERROR_MESSAGE_BYTES)];

        try self.setSyncStateInt(DEVICE_KEY_REFRESH_FAILURE_AT_MS_KEY, std_compat.time.milliTimestamp());
        try self.setSyncStateText(DEVICE_KEY_REFRESH_FAILURE_USER_ID_KEY, user_id);
        try self.setSyncStateText(DEVICE_KEY_REFRESH_FAILURE_ERROR_NAME_KEY, stored_error_name);
        try self.setSyncStateText(DEVICE_KEY_REFRESH_FAILURE_ERROR_MESSAGE_KEY, stored_error_message);

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn clearDeviceKeyRefreshFailure(self: *MatrixStore) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        try self.deleteSyncStateKey(DEVICE_KEY_REFRESH_FAILURE_AT_MS_KEY);
        try self.deleteSyncStateKey(DEVICE_KEY_REFRESH_FAILURE_USER_ID_KEY);
        try self.deleteSyncStateKey(DEVICE_KEY_REFRESH_FAILURE_ERROR_NAME_KEY);
        try self.deleteSyncStateKey(DEVICE_KEY_REFRESH_FAILURE_ERROR_MESSAGE_KEY);

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn recordRoomKeyImport(self: *MatrixStore) !void {
        try self.setSyncStateInt(ROOM_KEY_LAST_IMPORT_AT_MS_KEY, std_compat.time.milliTimestamp());
    }

    pub fn recordRoomKeyRequest(self: *MatrixStore) !void {
        try self.setSyncStateInt(ROOM_KEY_LAST_REQUEST_AT_MS_KEY, std_compat.time.milliTimestamp());
    }

    pub fn recordRoomKeyWithheld(self: *MatrixStore) !void {
        try self.setSyncStateInt(ROOM_KEY_LAST_WITHHELD_AT_MS_KEY, std_compat.time.milliTimestamp());
    }

    pub fn recordRoomKeyBackupStatus(self: *MatrixStore, status: RoomKeyBackupStatusInput) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        if (status.version) |value| {
            try self.setSyncStateText(ROOM_KEY_BACKUP_VERSION_KEY, value);
        } else {
            try self.deleteSyncStateKey(ROOM_KEY_BACKUP_VERSION_KEY);
        }
        if (status.public_key) |value| {
            try self.setSyncStateText(ROOM_KEY_BACKUP_PUBLIC_KEY_KEY, value);
        } else {
            try self.deleteSyncStateKey(ROOM_KEY_BACKUP_PUBLIC_KEY_KEY);
        }
        try self.setSyncStateInt(ROOM_KEY_BACKUP_TRUSTED_KEY, if (status.trusted) 1 else 0);
        try self.setSyncStateInt(ROOM_KEY_BACKUP_ENABLED_KEY, if (status.enabled) 1 else 0);
        if (status.last_error) |value| {
            try self.setSyncStateText(ROOM_KEY_BACKUP_LAST_ERROR_KEY, value);
        } else {
            try self.deleteSyncStateKey(ROOM_KEY_BACKUP_LAST_ERROR_KEY);
        }

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn recordRoomKeyBackupUpload(
        self: *MatrixStore,
        room_id: []const u8,
        session_id: []const u8,
        version: []const u8,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        const sql =
            "INSERT OR REPLACE INTO room_key_backup_uploads " ++
            "(room_id, session_id, version, uploaded_at_ms) VALUES (?1, ?2, ?3, ?4)";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, session_id);
        try bindText(stmt, 3, version);
        try bindInt64(stmt, 4, std_compat.time.milliTimestamp());
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    pub fn hasRoomKeyBackupUpload(
        self: *MatrixStore,
        room_id: []const u8,
        session_id: []const u8,
        version: []const u8,
    ) !bool {
        const sql =
            "SELECT 1 FROM room_key_backup_uploads " ++
            "WHERE room_id = ?1 AND session_id = ?2 AND version = ?3 LIMIT 1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, session_id);
        try bindText(stmt, 3, version);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc == c.SQLITE_ROW) return true;
        if (step_rc == c.SQLITE_DONE) return false;
        return error.StepFailed;
    }

    pub fn recordVerificationSuccess(
        self: *MatrixStore,
        user_id: []const u8,
        device_id: []const u8,
        success: VerificationSuccess,
    ) !void {
        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        try self.setDeviceKeyVerified(user_id, device_id, true);
        try self.setSyncStateText(VERIFICATION_LAST_METHOD_KEY, success.last_verified_method);
        try self.setSyncStateInt(VERIFICATION_LAST_VERIFIED_AT_MS_KEY, success.last_verified_at_ms);
        try self.setSyncStateInt(VERIFICATION_SSSS_DEFAULT_KEY_PRESENT_KEY, if (success.ssss_default_key_present) 1 else 0);
        try self.setSyncStateInt(VERIFICATION_RECOVERY_KEY_PATH_AVAILABLE_KEY, if (success.recovery_key_path_available) 1 else 0);

        try execSql(self.db, "COMMIT");
        committed = true;
    }

    fn clearRecoveryKeyBundleState(self: *MatrixStore) !void {
        try execSql(self.db, "DELETE FROM olm_account");
        try execSql(self.db, "DELETE FROM olm_sessions");
        try execSql(self.db, "DELETE FROM pending_olm_sessions");
        try execSql(self.db, "DELETE FROM megolm_inbound_sessions");
        try execSql(self.db, "DELETE FROM megolm_outbound_sessions");
        try execSql(self.db, "DELETE FROM device_keys");
        try self.deleteSyncStateKey(VERIFICATION_LAST_METHOD_KEY);
        try self.deleteSyncStateKey(VERIFICATION_LAST_VERIFIED_AT_MS_KEY);
        try self.deleteSyncStateKey(VERIFICATION_SSSS_DEFAULT_KEY_PRESENT_KEY);
        try self.deleteSyncStateKey(VERIFICATION_RECOVERY_KEY_PATH_AVAILABLE_KEY);
        try self.clearRecoveryNeededState();
    }

    pub fn writeRecoveryKeyBundleJson(
        self: *MatrixStore,
        writer: anytype,
        allocator: std.mem.Allocator,
    ) !RecoveryKeyBundleSummary {
        const account = try self.loadOlmAccount(allocator) orelse return error.MissingRecoveryAccount;
        defer account.deinit(allocator);
        const verification = try self.loadVerificationMarkers(allocator);
        defer verification.deinit(allocator);

        var summary: RecoveryKeyBundleSummary = .{
            .format_version = RECOVERY_BUNDLE_VERSION,
            .has_olm_account = true,
            .olm_session_count = 0,
            .pending_olm_session_count = 0,
            .megolm_inbound_count = 0,
            .megolm_outbound_count = 0,
            .device_key_count = 0,
            .trust_payloads_present = true,
        };

        try writer.writeByte('{');
        try writer.writeAll("\"format\":");
        try writeJsonString(writer, RECOVERY_BUNDLE_FORMAT);
        try writer.writeAll(",\"version\":");
        try writer.print("{d}", .{RECOVERY_BUNDLE_VERSION});
        try writer.writeAll(",\"olm\":{");
        try writer.writeAll("\"account\":{");
        try writer.writeAll("\"pickle\":");
        try writeJsonString(writer, account.pickle);
        try writer.writeAll(",\"identity_key\":");
        try writeJsonString(writer, account.identity_key);
        try writer.writeAll(",\"signing_key\":");
        try writeJsonString(writer, account.signing_key);
        try writer.writeByte('}');
        try writer.writeAll(",\"sessions\":[");

        var first_row = true;
        {
            const sql =
                "SELECT session_id, sender_key, pickle FROM olm_sessions " ++
                "ORDER BY sender_key ASC, session_id ASC";
            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) return error.PrepareFailed;
            defer _ = c.sqlite3_finalize(stmt);

            while (true) {
                const step_rc = c.sqlite3_step(stmt);
                if (step_rc == c.SQLITE_DONE) break;
                if (step_rc != c.SQLITE_ROW) return error.StepFailed;

                if (!first_row) try writer.writeByte(',');
                first_row = false;

                const session_ptr = c.sqlite3_column_text(stmt, 0);
                const session_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
                const sender_ptr = c.sqlite3_column_text(stmt, 1);
                const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
                const pickle_ptr = c.sqlite3_column_text(stmt, 2);
                const pickle_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));

                try writer.writeByte('{');
                try writer.writeAll("\"session_id\":");
                try writeJsonString(writer, session_ptr[0..session_len]);
                try writer.writeAll(",\"sender_key\":");
                try writeJsonString(writer, sender_ptr[0..sender_len]);
                try writer.writeAll(",\"pickle\":");
                try writeJsonString(writer, pickle_ptr[0..pickle_len]);
                try writer.writeByte('}');
                summary.olm_session_count += 1;
            }
        }
        try writer.writeByte(']');
        try writer.writeAll(",\"pending_sessions\":[");

        first_row = true;
        {
            const sql =
                "SELECT session_id, sender_key, pickle FROM pending_olm_sessions " ++
                "ORDER BY sender_key ASC, session_id ASC";
            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) return error.PrepareFailed;
            defer _ = c.sqlite3_finalize(stmt);

            while (true) {
                const step_rc = c.sqlite3_step(stmt);
                if (step_rc == c.SQLITE_DONE) break;
                if (step_rc != c.SQLITE_ROW) return error.StepFailed;

                if (!first_row) try writer.writeByte(',');
                first_row = false;

                const session_ptr = c.sqlite3_column_text(stmt, 0);
                const session_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
                const sender_ptr = c.sqlite3_column_text(stmt, 1);
                const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
                const pickle_ptr = c.sqlite3_column_text(stmt, 2);
                const pickle_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));

                try writer.writeByte('{');
                try writer.writeAll("\"session_id\":");
                try writeJsonString(writer, session_ptr[0..session_len]);
                try writer.writeAll(",\"sender_key\":");
                try writeJsonString(writer, sender_ptr[0..sender_len]);
                try writer.writeAll(",\"pickle\":");
                try writeJsonString(writer, pickle_ptr[0..pickle_len]);
                try writer.writeByte('}');
                summary.pending_olm_session_count += 1;
            }
        }
        try writer.writeByte(']');
        try writer.writeByte('}');
        try writer.writeAll(",\"megolm\":{");
        try writer.writeAll("\"inbound_sessions\":[");

        first_row = true;
        {
            const sql =
                "SELECT session_id, room_id, sender_key, signing_key, pickle, first_known_index, is_a2d FROM megolm_inbound_sessions " ++
                "ORDER BY session_id ASC";
            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) return error.PrepareFailed;
            defer _ = c.sqlite3_finalize(stmt);

            while (true) {
                const step_rc = c.sqlite3_step(stmt);
                if (step_rc == c.SQLITE_DONE) break;
                if (step_rc != c.SQLITE_ROW) return error.StepFailed;

                if (!first_row) try writer.writeByte(',');
                first_row = false;

                const session_ptr = c.sqlite3_column_text(stmt, 0);
                const session_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
                const room_ptr = c.sqlite3_column_text(stmt, 1);
                const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
                const sender_ptr = c.sqlite3_column_text(stmt, 2);
                const sender_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                const signing_ptr = c.sqlite3_column_text(stmt, 3);
                const signing_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
                const pickle_ptr = c.sqlite3_column_text(stmt, 4);
                const pickle_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
                const first_known_index = c.sqlite3_column_int64(stmt, 5);
                const is_a2d = c.sqlite3_column_int64(stmt, 6) != 0;

                try writer.writeByte('{');
                try writer.writeAll("\"session_id\":");
                try writeJsonString(writer, session_ptr[0..session_len]);
                try writer.writeAll(",\"room_id\":");
                try writeJsonString(writer, room_ptr[0..room_len]);
                try writer.writeAll(",\"sender_key\":");
                try writeJsonString(writer, sender_ptr[0..sender_len]);
                try writer.writeAll(",\"signing_key\":");
                try writeJsonString(writer, signing_ptr[0..signing_len]);
                try writer.writeAll(",\"pickle\":");
                try writeJsonString(writer, pickle_ptr[0..pickle_len]);
                try writer.writeAll(",\"first_known_index\":");
                try writer.print("{d}", .{first_known_index});
                try writer.writeAll(",\"is_a2d\":");
                try writer.print("{}", .{is_a2d});
                try writer.writeByte('}');
                summary.megolm_inbound_count += 1;
            }
        }
        try writer.writeByte(']');
        try writer.writeAll(",\"outbound_sessions\":[");

        first_row = true;
        {
            const sql =
                "SELECT room_id, session_id, pickle, message_index, created_at, is_a2d, rotation_messages, rotation_ms FROM megolm_outbound_sessions " ++
                "ORDER BY room_id ASC";
            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) return error.PrepareFailed;
            defer _ = c.sqlite3_finalize(stmt);

            while (true) {
                const step_rc = c.sqlite3_step(stmt);
                if (step_rc == c.SQLITE_DONE) break;
                if (step_rc != c.SQLITE_ROW) return error.StepFailed;

                if (!first_row) try writer.writeByte(',');
                first_row = false;

                const room_ptr = c.sqlite3_column_text(stmt, 0);
                const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
                const session_ptr = c.sqlite3_column_text(stmt, 1);
                const session_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
                const pickle_ptr = c.sqlite3_column_text(stmt, 2);
                const pickle_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                const message_index = c.sqlite3_column_int64(stmt, 3);
                const created_at = c.sqlite3_column_int64(stmt, 4);
                const is_a2d = c.sqlite3_column_int64(stmt, 5) != 0;
                const rotation_messages = c.sqlite3_column_int64(stmt, 6);
                const rotation_ms = c.sqlite3_column_int64(stmt, 7);

                try writer.writeByte('{');
                try writer.writeAll("\"room_id\":");
                try writeJsonString(writer, room_ptr[0..room_len]);
                try writer.writeAll(",\"session_id\":");
                try writeJsonString(writer, session_ptr[0..session_len]);
                try writer.writeAll(",\"pickle\":");
                try writeJsonString(writer, pickle_ptr[0..pickle_len]);
                try writer.writeAll(",\"message_index\":");
                try writer.print("{d}", .{message_index});
                try writer.writeAll(",\"created_at\":");
                try writer.print("{d}", .{created_at});
                try writer.writeAll(",\"is_a2d\":");
                try writer.print("{}", .{is_a2d});
                try writer.writeAll(",\"rotation_messages\":");
                try writer.print("{d}", .{rotation_messages});
                try writer.writeAll(",\"rotation_ms\":");
                try writer.print("{d}", .{rotation_ms});
                try writer.writeByte('}');
                summary.megolm_outbound_count += 1;
            }
        }
        try writer.writeByte(']');
        try writer.writeByte('}');
        try writer.writeAll(",\"trust\":{");
        try writer.writeAll("\"device_keys\":[");

        first_row = true;
        {
            const sql =
                "SELECT user_id, device_id, identity_key, signing_key, keys_json, verified FROM device_keys " ++
                "ORDER BY user_id ASC, device_id ASC";
            var stmt: ?*c.sqlite3_stmt = null;
            const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
            if (rc != c.SQLITE_OK) return error.PrepareFailed;
            defer _ = c.sqlite3_finalize(stmt);

            while (true) {
                const step_rc = c.sqlite3_step(stmt);
                if (step_rc == c.SQLITE_DONE) break;
                if (step_rc != c.SQLITE_ROW) return error.StepFailed;

                if (!first_row) try writer.writeByte(',');
                first_row = false;

                const user_ptr = c.sqlite3_column_text(stmt, 0);
                const user_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
                const device_ptr = c.sqlite3_column_text(stmt, 1);
                const device_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
                const identity_ptr = c.sqlite3_column_text(stmt, 2);
                const identity_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                const signing_ptr = c.sqlite3_column_text(stmt, 3);
                const signing_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
                const keys_ptr = c.sqlite3_column_text(stmt, 4);
                const keys_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 4));
                const verified = c.sqlite3_column_int64(stmt, 5) != 0;

                try writer.writeByte('{');
                try writer.writeAll("\"user_id\":");
                try writeJsonString(writer, user_ptr[0..user_len]);
                try writer.writeAll(",\"device_id\":");
                try writeJsonString(writer, device_ptr[0..device_len]);
                try writer.writeAll(",\"identity_key\":");
                try writeJsonString(writer, identity_ptr[0..identity_len]);
                try writer.writeAll(",\"signing_key\":");
                try writeJsonString(writer, signing_ptr[0..signing_len]);
                try writer.writeAll(",\"keys_json\":");
                try writeJsonString(writer, keys_ptr[0..keys_len]);
                try writer.writeAll(",\"verified\":");
                try writer.print("{}", .{verified});
                try writer.writeByte('}');
                summary.device_key_count += 1;
            }
        }
        try writer.writeByte(']');
        try writer.writeAll(",\"verification\":{");
        try writer.writeAll("\"last_verified_method\":");
        try writeJsonOptionalString(writer, verification.last_verified_method);
        try writer.writeAll(",\"last_verified_at_ms\":");
        try writeJsonOptionalI64(writer, verification.last_verified_at_ms);
        try writer.writeAll(",\"ssss_default_key_present\":");
        try writer.print("{}", .{verification.ssss_default_key_present});
        try writer.writeAll(",\"recovery_key_path_available\":");
        try writer.print("{}", .{verification.recovery_key_path_available});
        try writer.writeByte('}');
        try writer.writeByte('}');
        try writer.writeByte('}');
        try writer.writeByte('\n');

        return summary;
    }

    pub fn importRecoveryKeyBundleJson(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        json: []const u8,
    ) !RecoveryKeyBundleSummary {
        const parsed = std.json.parseFromSlice(RecoveryKeyBundleJson, allocator, json, .{ .allocate = .alloc_always }) catch return error.InvalidRecoveryBundle;
        defer parsed.deinit();

        const bundle = parsed.value;
        if (!std.mem.eql(u8, bundle.format, RECOVERY_BUNDLE_FORMAT)) return error.InvalidRecoveryBundle;
        if (bundle.version != RECOVERY_BUNDLE_VERSION) return error.UnsupportedRecoveryBundleVersion;

        try execSql(self.db, "BEGIN IMMEDIATE");
        var committed = false;
        errdefer {
            if (!committed) {
                _ = c.sqlite3_exec(self.db, "ROLLBACK", null, null, null);
            }
        }

        try self.clearRecoveryKeyBundleState();
        try self.saveOlmAccount(bundle.olm.account.pickle, bundle.olm.account.identity_key, bundle.olm.account.signing_key);
        for (bundle.olm.sessions) |session| {
            try self.saveOlmSession(session.session_id, session.sender_key, session.pickle);
        }
        for (bundle.olm.pending_sessions) |session| {
            try self.stagePendingOlmSession(session.session_id, session.sender_key, session.pickle);
        }
        for (bundle.megolm.inbound_sessions) |session| {
            try self.saveMegolmInbound(
                session.session_id,
                session.room_id,
                session.sender_key,
                session.signing_key,
                session.pickle,
                session.first_known_index,
                session.is_a2d,
            );
        }
        for (bundle.megolm.outbound_sessions) |session| {
            try self.saveMegolmOutbound(
                session.room_id,
                session.session_id,
                session.pickle,
                session.message_index,
                session.created_at,
                session.is_a2d,
                session.rotation_messages,
                session.rotation_ms,
            );
        }
        for (bundle.trust.device_keys) |device| {
            try self.saveDeviceKey(
                device.user_id,
                device.device_id,
                device.identity_key,
                device.signing_key,
                device.keys_json,
                device.verified,
            );
        }

        if (bundle.trust.verification.last_verified_method) |method| {
            try self.setSyncStateText(VERIFICATION_LAST_METHOD_KEY, method);
        }
        if (bundle.trust.verification.last_verified_at_ms) |verified_at_ms| {
            try self.setSyncStateInt(VERIFICATION_LAST_VERIFIED_AT_MS_KEY, verified_at_ms);
        }
        try self.setSyncStateInt(VERIFICATION_SSSS_DEFAULT_KEY_PRESENT_KEY, if (bundle.trust.verification.ssss_default_key_present) 1 else 0);
        try self.setSyncStateInt(VERIFICATION_RECOVERY_KEY_PATH_AVAILABLE_KEY, if (bundle.trust.verification.recovery_key_path_available) 1 else 0);
        try self.setSyncStateInt(RUNTIME_LAST_RECOVERY_AT_MS_KEY, std_compat.time.milliTimestamp());

        try execSql(self.db, "COMMIT");
        committed = true;

        return .{
            .format_version = bundle.version,
            .has_olm_account = true,
            .olm_session_count = @intCast(bundle.olm.sessions.len),
            .pending_olm_session_count = @intCast(bundle.olm.pending_sessions.len),
            .megolm_inbound_count = @intCast(bundle.megolm.inbound_sessions.len),
            .megolm_outbound_count = @intCast(bundle.megolm.outbound_sessions.len),
            .device_key_count = @intCast(bundle.trust.device_keys.len),
            .trust_payloads_present = true,
        };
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

    pub fn upsertRoomState(
        self: *MatrixStore,
        room_id: []const u8,
        event_type: []const u8,
        state_key: []const u8,
        content_json: []const u8,
    ) !void {
        const sql =
            "INSERT INTO room_state (room_id, event_type, state_key, content_json) VALUES (?1, ?2, ?3, ?4) " ++
            "ON CONFLICT(room_id, event_type, state_key) DO UPDATE SET content_json = excluded.content_json";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, event_type);
        try bindText(stmt, 3, state_key);
        try bindText(stmt, 4, content_json);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn upsertAccountData(
        self: *MatrixStore,
        room_id: []const u8,
        event_type: []const u8,
        content_json: []const u8,
    ) !void {
        const sql =
            "INSERT INTO account_data (room_id, event_type, content_json) VALUES (?1, ?2, ?3) " ++
            "ON CONFLICT(room_id, event_type) DO UPDATE SET content_json = excluded.content_json";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, event_type);
        try bindText(stmt, 3, content_json);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn upsertDirectMessageRoute(
        self: *MatrixStore,
        sender_user_id: []const u8,
        target_user_id: []const u8,
        room_id: []const u8,
        resolution: []const u8,
        last_confirmed_at_ms: i64,
    ) !void {
        const sql =
            "INSERT INTO direct_message_routes " ++
            "(sender_user_id, target_user_id, room_id, resolution, last_confirmed_at_ms) " ++
            "VALUES (?1, ?2, ?3, ?4, ?5) " ++
            "ON CONFLICT(sender_user_id, target_user_id) DO UPDATE SET " ++
            "room_id = excluded.room_id, " ++
            "resolution = excluded.resolution, " ++
            "last_confirmed_at_ms = excluded.last_confirmed_at_ms";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, sender_user_id);
        try bindText(stmt, 2, target_user_id);
        try bindText(stmt, 3, room_id);
        try bindText(stmt, 4, resolution);
        try bindInt64(stmt, 5, last_confirmed_at_ms);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn loadDirectMessageRoute(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        target_user_id: []const u8,
    ) !?DirectMessageRouteRow {
        const sql =
            "SELECT room_id, resolution, last_confirmed_at_ms FROM direct_message_routes " ++
            "WHERE sender_user_id = ?1 AND target_user_id = ?2";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, sender_user_id);
        try bindText(stmt, 2, target_user_id);
        rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_DONE) return null;
        if (rc != c.SQLITE_ROW) return error.StepFailed;

        const room_ptr = c.sqlite3_column_text(stmt, 0);
        const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const room_id = try allocator.dupe(u8, room_ptr[0..room_len]);
        errdefer allocator.free(room_id);

        const resolution_ptr = c.sqlite3_column_text(stmt, 1);
        const resolution_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const resolution_raw = resolution_ptr[0..resolution_len];
        const resolution = try allocator.dupe(u8, normalizeDirectMessageRouteResolution(resolution_raw));
        errdefer allocator.free(resolution);

        const last_confirmed_at_ms = c.sqlite3_column_int64(stmt, 2);
        return .{
            .room_id = room_id,
            .resolution = resolution,
            .last_confirmed_at_ms = last_confirmed_at_ms,
        };
    }

    pub fn loadRoomState(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        event_type: []const u8,
        state_key: []const u8,
    ) !?RoomStateRow {
        const sql =
            "SELECT room_id, event_type, state_key, content_json FROM room_state " ++
            "WHERE room_id = ?1 AND event_type = ?2 AND state_key = ?3";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);
        try bindText(stmt, 2, event_type);
        try bindText(stmt, 3, state_key);
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;

        const room_ptr = c.sqlite3_column_text(stmt, 0);
        const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        const room_id_owned = try allocator.dupe(u8, room_ptr[0..room_len]);
        errdefer allocator.free(room_id_owned);

        const event_ptr = c.sqlite3_column_text(stmt, 1);
        const event_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
        const event_type_owned = try allocator.dupe(u8, event_ptr[0..event_len]);
        errdefer allocator.free(event_type_owned);

        const state_ptr = c.sqlite3_column_text(stmt, 2);
        const state_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
        const state_key_owned = try allocator.dupe(u8, state_ptr[0..state_len]);
        errdefer allocator.free(state_key_owned);

        const content_ptr = c.sqlite3_column_text(stmt, 3);
        const content_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
        const content_json_owned = try allocator.dupe(u8, content_ptr[0..content_len]);
        errdefer allocator.free(content_json_owned);

        return .{
            .room_id = room_id_owned,
            .event_type = event_type_owned,
            .state_key = state_key_owned,
            .content_json = content_json_owned,
        };
    }

    pub fn loadRoomEncryptionAlgorithm(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) !?[]u8 {
        const sql = "SELECT encryption_algorithm FROM rooms WHERE room_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        try bindText(stmt, 1, room_id);
        rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_DONE) return null;
        if (rc != c.SQLITE_ROW) return error.StepFailed;
        if (c.sqlite3_column_type(stmt, 0) == c.SQLITE_NULL) return null;

        const algorithm_ptr = c.sqlite3_column_text(stmt, 0);
        const algorithm_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        return try allocator.dupe(u8, algorithm_ptr[0..algorithm_len]);
    }

    pub fn getRoomStateRows(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) ![]RoomStateRow {
        const sql =
            "SELECT room_id, event_type, state_key, content_json FROM room_state " ++
            "WHERE room_id = ?1 ORDER BY event_type, state_key";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, room_id);

        var rows: std.ArrayListUnmanaged(RoomStateRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const room_ptr = c.sqlite3_column_text(stmt, 0);
            const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const room_id_owned = try allocator.dupe(u8, room_ptr[0..room_len]);
            errdefer allocator.free(room_id_owned);

            const event_ptr = c.sqlite3_column_text(stmt, 1);
            const event_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const event_type_owned = try allocator.dupe(u8, event_ptr[0..event_len]);
            errdefer allocator.free(event_type_owned);

            const state_ptr = c.sqlite3_column_text(stmt, 2);
            const state_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const state_key_owned = try allocator.dupe(u8, state_ptr[0..state_len]);
            errdefer allocator.free(state_key_owned);

            const content_ptr = c.sqlite3_column_text(stmt, 3);
            const content_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
            const content_json_owned = try allocator.dupe(u8, content_ptr[0..content_len]);
            errdefer allocator.free(content_json_owned);

            try rows.append(allocator, .{
                .room_id = room_id_owned,
                .event_type = event_type_owned,
                .state_key = state_key_owned,
                .content_json = content_json_owned,
            });
        }

        return try rows.toOwnedSlice(allocator);
    }

    pub fn upsertOtkCount(self: *MatrixStore, algorithm: []const u8, count: u32) !void {
        const sql =
            "INSERT INTO otk_counts (algorithm, count) VALUES (?1, ?2) " ++
            "ON CONFLICT(algorithm) DO UPDATE SET count = excluded.count";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, algorithm);
        try bindInt64(stmt, 2, @as(i64, @intCast(count)));
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_DONE) return error.StepFailed;
    }

    pub fn loadOtkCount(self: *MatrixStore, allocator: std.mem.Allocator, algorithm: []const u8) !?u32 {
        const sql = "SELECT count FROM otk_counts WHERE algorithm = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, algorithm);
        _ = allocator;
        rc = c.sqlite3_step(stmt);
        if (rc != c.SQLITE_ROW) return null;
        return @as(u32, @intCast(c.sqlite3_column_int64(stmt, 0)));
    }

    pub fn getAccountDataRows(self: *MatrixStore, allocator: std.mem.Allocator) ![]AccountDataRow {
        const sql =
            "SELECT room_id, event_type, content_json FROM account_data " ++
            "ORDER BY room_id, event_type";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        var rows: std.ArrayListUnmanaged(AccountDataRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        while (true) {
            rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) return error.StepFailed;

            const room_ptr = c.sqlite3_column_text(stmt, 0);
            const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
            const room_id_owned = try allocator.dupe(u8, room_ptr[0..room_len]);
            errdefer allocator.free(room_id_owned);

            const event_ptr = c.sqlite3_column_text(stmt, 1);
            const event_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const event_type_owned = try allocator.dupe(u8, event_ptr[0..event_len]);
            errdefer allocator.free(event_type_owned);

            const content_ptr = c.sqlite3_column_text(stmt, 2);
            const content_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
            const content_json_owned = try allocator.dupe(u8, content_ptr[0..content_len]);
            errdefer allocator.free(content_json_owned);

            try rows.append(allocator, .{
                .room_id = room_id_owned,
                .event_type = event_type_owned,
                .content_json = content_json_owned,
            });
        }

        return try rows.toOwnedSlice(allocator);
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

    fn queryRooms(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        lifecycle_state: ?[]const u8,
    ) ![]RoomRow {
        const sql =
            "SELECT room_id, lifecycle_state, name, encryption_algorithm FROM rooms " ++
            "WHERE (?1 IS NULL OR lifecycle_state = ?1) " ++
            "ORDER BY CASE lifecycle_state WHEN 'join' THEN 0 WHEN 'invite' THEN 1 WHEN 'leave' THEN 2 WHEN 'unknown' THEN 3 ELSE 4 END, room_id";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindTextOrNull(stmt, 1, lifecycle_state);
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
            const lifecycle_ptr = c.sqlite3_column_text(stmt, 1);
            const lifecycle_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 1));
            const lifecycle_state_owned = try allocator.dupe(u8, normalizeRoomLifecycleState(lifecycle_ptr[0..lifecycle_len]));
            errdefer allocator.free(lifecycle_state_owned);
            const name: ?[]u8 = if (c.sqlite3_column_type(stmt, 2) == c.SQLITE_NULL) null else blk: {
                const n_ptr = c.sqlite3_column_text(stmt, 2);
                const n_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 2));
                break :blk try allocator.dupe(u8, n_ptr[0..n_len]);
            };
            errdefer if (name) |n| allocator.free(n);
            const enc: ?[]u8 = if (c.sqlite3_column_type(stmt, 3) == c.SQLITE_NULL) null else blk: {
                const e_ptr = c.sqlite3_column_text(stmt, 3);
                const e_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 3));
                break :blk try allocator.dupe(u8, e_ptr[0..e_len]);
            };
            errdefer if (enc) |e| allocator.free(e);
            try rows.append(allocator, RoomRow{
                .room_id = room_id,
                .lifecycle_state = lifecycle_state_owned,
                .name = name,
                .encryption_algorithm = enc,
            });
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn getRooms(self: *MatrixStore, allocator: std.mem.Allocator) ![]RoomRow {
        return try self.queryRooms(allocator, null);
    }

    pub fn getRoomsByLifecycleState(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        lifecycle_state: []const u8,
    ) ![]RoomRow {
        return try self.queryRooms(allocator, lifecycle_state);
    }

    fn loadRoomJoinedAt(
        self: *MatrixStore,
        room_id: []const u8,
    ) !?i64 {
        const sql = "SELECT joined_at FROM rooms WHERE room_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);

        try bindText(stmt, 1, room_id);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc == c.SQLITE_DONE) return null;
        if (step_rc != c.SQLITE_ROW) return error.StepFailed;
        if (c.sqlite3_column_type(stmt, 0) == c.SQLITE_NULL) return null;
        return c.sqlite3_column_int64(stmt, 0);
    }

    pub fn findDirectMessageRoom(
        self: *MatrixStore,
        allocator: std.mem.Allocator,
        local_user_id: []const u8,
        target_user_id: []const u8,
    ) !?[]u8 {
        const sql =
            "SELECT room_members.room_id FROM room_members " ++
            "LEFT JOIN rooms ON rooms.room_id = room_members.room_id " ++
            "GROUP BY room_members.room_id " ++
            "HAVING SUM(CASE WHEN user_id = ?1 AND membership = 'join' THEN 1 ELSE 0 END) = 1 " ++
            "AND SUM(CASE WHEN user_id = ?2 AND membership = 'join' THEN 1 ELSE 0 END) = 1 " ++
            "AND SUM(CASE WHEN membership = 'join' THEN 1 ELSE 0 END) = 2 " ++
            "ORDER BY " ++
            "MAX(CASE WHEN user_id = ?2 AND membership = 'join' THEN 1 ELSE 0 END) DESC, " ++
            "COALESCE(MAX(rooms.joined_at), 0) DESC " ++
            "LIMIT 1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, local_user_id);
        try bindText(stmt, 2, target_user_id);

        rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_DONE) return null;
        if (rc != c.SQLITE_ROW) return error.StepFailed;

        const room_ptr = c.sqlite3_column_text(stmt, 0);
        const room_len: usize = @intCast(c.sqlite3_column_bytes(stmt, 0));
        return try allocator.dupe(u8, room_ptr[0..room_len]);
    }

    pub fn isDirectMessageRoomValid(
        self: *MatrixStore,
        room_id: []const u8,
        local_user_id: []const u8,
        target_user_id: []const u8,
    ) !bool {
        const sql =
            "SELECT 1 FROM room_members " ++
            "WHERE room_id = ?3 " ++
            "GROUP BY room_id " ++
            "HAVING SUM(CASE WHEN user_id = ?1 AND membership = 'join' THEN 1 ELSE 0 END) = 1 " ++
            "AND SUM(CASE WHEN user_id = ?2 AND membership = 'join' THEN 1 ELSE 0 END) = 1 " ++
            "AND SUM(CASE WHEN membership = 'join' THEN 1 ELSE 0 END) = 2 " ++
            "LIMIT 1";
        var stmt: ?*c.sqlite3_stmt = null;
        var rc = c.sqlite3_prepare_v2(self.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, local_user_id);
        try bindText(stmt, 2, target_user_id);
        try bindText(stmt, 3, room_id);

        rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_ROW) return true;
        if (rc == c.SQLITE_DONE) return false;
        return error.StepFailed;
    }
};

test "MatrixStore: open and close" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();
}

test "MatrixStore: sync token round-trip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    const missing = try store.getSyncToken(std.testing.allocator);
    try std.testing.expect(missing == null);

    try store.setSyncTokenAt("s12_34_56", 1_234);
    store.close();

    var reopened = try MatrixStore.open(std.testing.allocator, db_path);
    defer reopened.close();

    const got = try reopened.getSyncToken(std.testing.allocator);
    defer if (got) |g| std.testing.allocator.free(g);
    try std.testing.expectEqualStrings("s12_34_56", got.?);

    const status = try reopened.getSyncStatus(std.testing.allocator);
    defer status.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("s12_34_56", status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 1_234), status.last_successful_sync_at_ms.?);
}

test "MatrixStore: sync health failure persists and clears across reopen" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordSyncFailure("TestTransientSyncFailure", "syncOnce: TestTransientSyncFailure");

        const snapshot = try store.loadSyncHealth(std.testing.allocator);
        defer snapshot.deinit(std.testing.allocator);
        try std.testing.expectEqual(@as(?i64, null), snapshot.last_success_at);
        try std.testing.expect(snapshot.last_failure_at != null);
        try std.testing.expectEqual(@as(u32, 1), snapshot.consecutive_failures);
        try std.testing.expectEqualStrings("TestTransientSyncFailure", snapshot.failure_error_name.?);
        try std.testing.expectEqualStrings("syncOnce: TestTransientSyncFailure", snapshot.failure_error_message.?);
    }

    {
        var reopened = try MatrixStore.open(std.testing.allocator, db_path);
        defer reopened.close();

        const snapshot = try reopened.loadSyncHealth(std.testing.allocator);
        defer snapshot.deinit(std.testing.allocator);
        try std.testing.expectEqual(@as(u32, 1), snapshot.consecutive_failures);
        try std.testing.expectEqualStrings("TestTransientSyncFailure", snapshot.failure_error_name.?);
        try std.testing.expectEqualStrings("syncOnce: TestTransientSyncFailure", snapshot.failure_error_message.?);

        try reopened.recordSyncSuccess();
    }

    {
        var reopened = try MatrixStore.open(std.testing.allocator, db_path);
        defer reopened.close();

        const snapshot = try reopened.loadSyncHealth(std.testing.allocator);
        defer snapshot.deinit(std.testing.allocator);
        try std.testing.expect(snapshot.failure_error_name == null);
        try std.testing.expect(snapshot.failure_error_message == null);
        try std.testing.expectEqual(@as(u32, 0), snapshot.consecutive_failures);
        try std.testing.expect(snapshot.last_success_at != null);
        try std.testing.expect(snapshot.last_failure_at == null);
    }
}

test "MatrixStore: legacy sync success refreshes persisted token snapshot when present" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();

        try store.setSyncTokenAt("s12_34_56", 1_234);
        try store.recordSyncFailure("TestTransientSyncFailure", "syncOnce: TestTransientSyncFailure");
        try store.recordSyncSuccess();
    }

    {
        var reopened = try MatrixStore.open(std.testing.allocator, db_path);
        defer reopened.close();

        const status = try reopened.getSyncStatus(std.testing.allocator);
        defer status.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("s12_34_56", status.sync_token.?);
        try std.testing.expect(status.last_successful_sync_at_ms.? != 1_234);

        const confidence = try reopened.loadRuntimeConfidenceMarkers(std.testing.allocator);
        defer confidence.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("s12_34_56", confidence.sync_token_snapshot.?);
        try std.testing.expect(confidence.last_successful_sync_at_ms.? != 1_234);
        try std.testing.expectEqual(@as(u32, 0), confidence.consecutive_sync_failures);
    }
}

test "MatrixStore: runtime confidence markers capture startup, failure, and recovery transitions" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();

        try store.recordRuntimeStartup();
        try store.recordSyncFailure("TestTransientSyncFailure", "syncOnce: TestTransientSyncFailure");

        const before = try store.loadRuntimeConfidenceMarkers(std.testing.allocator);
        defer before.deinit(std.testing.allocator);
        try std.testing.expect(before.sync_token_snapshot == null);
        try std.testing.expect(before.last_successful_sync_at_ms == null);
        try std.testing.expect(before.daemon_start_at_ms != null);
        try std.testing.expectEqual(@as(i64, 1), before.continuity_generation.?);
        try std.testing.expect(before.last_sync_failure_at_ms != null);
        try std.testing.expectEqualStrings("TestTransientSyncFailure", before.last_sync_failure_error_name.?);
        try std.testing.expectEqualStrings("syncOnce: TestTransientSyncFailure", before.last_sync_failure_error_message.?);
        try std.testing.expectEqual(@as(u32, 1), before.consecutive_sync_failures);
        try std.testing.expect(before.last_recovery_at_ms == null);

        try store.recordSuccessfulSyncAt("s-runtime-confidence", 1_234);

        const recovered = try store.loadRuntimeConfidenceMarkers(std.testing.allocator);
        defer recovered.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("s-runtime-confidence", recovered.sync_token_snapshot.?);
        try std.testing.expectEqual(@as(i64, 1_234), recovered.last_successful_sync_at_ms.?);
        try std.testing.expect(recovered.last_sync_failure_at_ms == null);
        try std.testing.expect(recovered.last_sync_failure_error_name == null);
        try std.testing.expect(recovered.last_sync_failure_error_message == null);
        try std.testing.expectEqual(@as(u32, 0), recovered.consecutive_sync_failures);
        try std.testing.expectEqual(@as(i64, 1_234), recovered.last_recovery_at_ms.?);
        try std.testing.expectEqual(@as(i64, 1), recovered.continuity_generation.?);
    }

    {
        var reopened = try MatrixStore.open(std.testing.allocator, db_path);
        defer reopened.close();

        try reopened.recordRuntimeStartup();

        const markers = try reopened.loadRuntimeConfidenceMarkers(std.testing.allocator);
        defer markers.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("s-runtime-confidence", markers.sync_token_snapshot.?);
        try std.testing.expectEqual(@as(i64, 1_234), markers.last_successful_sync_at_ms.?);
        try std.testing.expect(markers.last_sync_failure_at_ms == null);
        try std.testing.expect(markers.last_sync_failure_error_name == null);
        try std.testing.expect(markers.last_sync_failure_error_message == null);
        try std.testing.expectEqual(@as(u32, 0), markers.consecutive_sync_failures);
        try std.testing.expectEqual(@as(i64, 1_234), markers.last_recovery_at_ms.?);
        try std.testing.expect(markers.daemon_start_at_ms != null);
        try std.testing.expectEqual(@as(i64, 2), markers.continuity_generation.?);
    }
}

test "MatrixStore: profile scope persists across reopen" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
        try store.recordProfileScope("https://example.com", "@alice:example.com", "DEV1");
    }

    {
        var reopened = try MatrixStore.open(std.testing.allocator, db_path);
        defer reopened.close();

        const scope = (try reopened.loadProfileScope(std.testing.allocator)) orelse return error.ExpectedProfileScope;
        defer scope.deinit(std.testing.allocator);
        try std.testing.expectEqualStrings("https://example.com", scope.homeserver);
        try std.testing.expectEqualStrings("@alice:example.com", scope.user_id);
        try std.testing.expectEqualStrings("DEV1", scope.device_id);
    }
}

test "MatrixStore: olm account save and load" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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

test "MatrixStore: resetOlmSessionsForSenderKey clears active and pending sessions" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.replaceOlmSession("SID1", "SENDER_A", "pickle_one");
    try store.stagePendingOlmSession("SID2", "SENDER_A", "pickle_two");
    try store.stagePendingOlmSession("SID3", "SENDER_B", "pickle_three");

    try store.resetOlmSessionsForSenderKey("SENDER_A");

    try std.testing.expect((try store.loadOlmSession(std.testing.allocator, "SID1")) == null);
    try std.testing.expect((try store.loadOlmSession(std.testing.allocator, "SID2")) == null);

    const pending = try store.listPendingOlmSessions(std.testing.allocator);
    defer {
        for (pending) |row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(pending);
    }
    try std.testing.expectEqual(@as(usize, 1), pending.len);
    try std.testing.expectEqualStrings("SID3", pending[0].session_id);
}

test "MatrixStore: deleteMegolmOutbound removes room session" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.saveMegolmOutbound("!room:hs", "SID1", "pickle", 12, 34, false, 100, 200);
    const existing = (try store.loadMegolmOutbound(std.testing.allocator, "!room:hs")).?;
    defer existing.deinit(std.testing.allocator);

    try store.deleteMegolmOutbound("!room:hs");
    try std.testing.expect((try store.loadMegolmOutbound(std.testing.allocator, "!room:hs")) == null);
}

test "MatrixStore: room members round-trip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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

test "MatrixStore: room lifecycle queries round-trip joined invite and leave rows" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomLifecycle("!join:hs", "join", "Join", null);
    try store.upsertRoomLifecycle("!invite:hs", "invite", "Invite", null);
    try store.upsertRoomLifecycle("!leave:hs", "leave", null, null);

    const rooms = try store.getRooms(std.testing.allocator);
    defer {
        for (rooms) |*room| room.deinit(std.testing.allocator);
        std.testing.allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 3), rooms.len);
    try std.testing.expectEqualStrings("!join:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("join", rooms[0].lifecycle_state);
    try std.testing.expectEqualStrings("!invite:hs", rooms[1].room_id);
    try std.testing.expectEqualStrings("invite", rooms[1].lifecycle_state);
    try std.testing.expectEqualStrings("!leave:hs", rooms[2].room_id);
    try std.testing.expectEqualStrings("leave", rooms[2].lifecycle_state);

    const invited = try store.getRoomsByLifecycleState(std.testing.allocator, "invite");
    defer {
        for (invited) |*room| room.deinit(std.testing.allocator);
        std.testing.allocator.free(invited);
    }
    try std.testing.expectEqual(@as(usize, 1), invited.len);
    try std.testing.expectEqualStrings("!invite:hs", invited[0].room_id);

    const left = try store.getRoomsByLifecycleState(std.testing.allocator, "leave");
    defer {
        for (left) |*room| room.deinit(std.testing.allocator);
        std.testing.allocator.free(left);
    }
    try std.testing.expectEqual(@as(usize, 1), left.len);
    try std.testing.expectEqualStrings("!leave:hs", left[0].room_id);
}

test "MatrixStore: unknown room lifecycle values stay unknown instead of join" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomLifecycle("!room:hs", "corrupt-lifecycle", null, null);

    const rooms = try store.getRooms(std.testing.allocator);
    defer {
        for (rooms) |*room| room.deinit(std.testing.allocator);
        std.testing.allocator.free(rooms);
    }

    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!room:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("unknown", rooms[0].lifecycle_state);
}

test "MatrixStore: rejoining refreshes joined_at while repeated joins keep it stable" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomLifecycle("!room:hs", "join", null, null);
    const first_joined_at = (try store.loadRoomJoinedAt("!room:hs")).?;
    try store.upsertRoomLifecycle("!room:hs", "join", null, null);
    const repeated_joined_at = (try store.loadRoomJoinedAt("!room:hs")).?;
    try std.testing.expectEqual(first_joined_at, repeated_joined_at);

    try execSql(store.db, "UPDATE rooms SET lifecycle_state = 'leave', joined_at = 1000 WHERE room_id = '!room:hs'");
    try store.upsertRoomLifecycle("!room:hs", "join", null, null);
    const rejoined_joined_at = (try store.loadRoomJoinedAt("!room:hs")).?;
    try std.testing.expect(rejoined_joined_at != 1000);
    try std.testing.expect(rejoined_joined_at > 1000);
}

test "MatrixStore: findDirectMessageRoom prefers joined current room over invite-only candidate" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomMember("!dm-z:hs", "@local:hs", "join", null);
    try store.upsertRoomMember("!dm-z:hs", "@target:hs", "join", null);
    try store.upsertRoomMember("!dm-a:hs", "@local:hs", "join", null);
    try store.upsertRoomMember("!dm-a:hs", "@target:hs", "invite", null);
    try store.upsertRoomMember("!group:hs", "@local:hs", "join", null);
    try store.upsertRoomMember("!group:hs", "@target:hs", "join", null);
    try store.upsertRoomMember("!group:hs", "@extra:hs", "join", null);

    const room_id = (try store.findDirectMessageRoom(std.testing.allocator, "@local:hs", "@target:hs")) orelse return error.ExpectedRoomId;
    defer std.testing.allocator.free(room_id);

    try std.testing.expectEqualStrings("!dm-z:hs", room_id);
}

test "MatrixStore: findDirectMessageRoom does not reuse sender invited-only room" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomMember("!invited-local:hs", "@local:hs", "invite", null);
    try store.upsertRoomMember("!invited-local:hs", "@target:hs", "join", null);

    const room_id = try store.findDirectMessageRoom(std.testing.allocator, "@local:hs", "@target:hs");
    defer if (room_id) |value| std.testing.allocator.free(value);

    try std.testing.expect(room_id == null);
}

test "MatrixStore: direct message route record round-trips" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertDirectMessageRoute("@local:hs", "@target:hs", "!dm:hs", DIRECT_MESSAGE_ROUTE_CREATED, 12345);
    const route = (try store.loadDirectMessageRoute(std.testing.allocator, "@local:hs", "@target:hs")) orelse return error.ExpectedRoute;
    defer route.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("!dm:hs", route.room_id);
    try std.testing.expectEqualStrings(DIRECT_MESSAGE_ROUTE_CREATED, route.resolution);
    try std.testing.expectEqual(@as(i64, 12345), route.last_confirmed_at_ms);
}

// Regression: persisted DM route metadata must survive reopen without falling back to defaults.
test "MatrixStore: direct message route record survives restart without default drift" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();

        try store.upsertDirectMessageRoute("@local:hs", "@target:hs", "!dm:hs", DIRECT_MESSAGE_ROUTE_EXISTING, 12345);
    }

    {
        var reopened = try MatrixStore.open(std.testing.allocator, db_path);
        defer reopened.close();

        const route = (try reopened.loadDirectMessageRoute(std.testing.allocator, "@local:hs", "@target:hs")) orelse return error.ExpectedRoute;
        defer route.deinit(std.testing.allocator);

        try std.testing.expectEqualStrings("!dm:hs", route.room_id);
        try std.testing.expectEqualStrings(DIRECT_MESSAGE_ROUTE_EXISTING, route.resolution);
        try std.testing.expectEqual(@as(i64, 12345), route.last_confirmed_at_ms);
    }
}

// Regression: legacy stored DM route values must normalize to the canonical public resolution on read.
test "MatrixStore: direct message route load normalizes legacy repaired resolution" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertDirectMessageRoute("@local:hs", "@target:hs", "!dm:hs", "repaired", 12345);

    const route = (try store.loadDirectMessageRoute(std.testing.allocator, "@local:hs", "@target:hs")) orelse return error.ExpectedRoute;
    defer route.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("!dm:hs", route.room_id);
    try std.testing.expectEqualStrings(DIRECT_MESSAGE_ROUTE_EXISTING, route.resolution);
    try std.testing.expectEqual(@as(i64, 12345), route.last_confirmed_at_ms);
}

test "MatrixStore: direct message route validation requires joined target membership" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomMember("!dm:hs", "@local:hs", "join", null);
    try store.upsertRoomMember("!dm:hs", "@target:hs", "invite", null);

    const invited_only = try store.isDirectMessageRoomValid("!dm:hs", "@local:hs", "@target:hs");
    try std.testing.expect(!invited_only);

    try store.upsertRoomMember("!dm:hs", "@target:hs", "join", null);
    const valid = try store.isDirectMessageRoomValid("!dm:hs", "@local:hs", "@target:hs");
    try std.testing.expect(valid);

    try store.upsertRoomMember("!dm:hs", "@extra:hs", "join", null);
    const invalid = try store.isDirectMessageRoomValid("!dm:hs", "@local:hs", "@target:hs");
    try std.testing.expect(!invalid);
}

test "MatrixStore: room state round-trip and upsert" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomState("!room:hs", "m.room.name", "", "{\"name\":\"Ops\"}");
    const first = (try store.loadRoomState(std.testing.allocator, "!room:hs", "m.room.name", "")).?;
    defer first.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("!room:hs", first.room_id);
    try std.testing.expectEqualStrings("m.room.name", first.event_type);
    try std.testing.expectEqualStrings("", first.state_key);
    try std.testing.expectEqualStrings("{\"name\":\"Ops\"}", first.content_json);

    try store.upsertRoomState("!room:hs", "m.room.name", "", "{\"name\":\"Ops v2\"}");
    const second = (try store.loadRoomState(std.testing.allocator, "!room:hs", "m.room.name", "")).?;
    defer second.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("{\"name\":\"Ops v2\"}", second.content_json);
}

test "MatrixStore: otk count round-trip and upsert" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertOtkCount("signed_curve25519", 3);
    try std.testing.expectEqual(@as(?u32, 3), try store.loadOtkCount(std.testing.allocator, "signed_curve25519"));

    try store.upsertOtkCount("signed_curve25519", 7);
    try std.testing.expectEqual(@as(?u32, 7), try store.loadOtkCount(std.testing.allocator, "signed_curve25519"));
}

test "MatrixStore: device key list and delete round-trip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.saveDeviceKey("@bot:hs", "B", "curve-b", "sign-b", "{\"device_id\":\"B\"}", false);
    try store.saveDeviceKey("@bot:hs", "A", "curve-a", "sign-a", "{\"device_id\":\"A\"}", true);

    const rows = try store.listDeviceKeysForUser(std.testing.allocator, "@bot:hs");
    defer {
        for (rows) |row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("A", rows[0].device_id);
    try std.testing.expect(rows[0].verified);
    try std.testing.expectEqualStrings("B", rows[1].device_id);
    try std.testing.expect(!rows[1].verified);

    try store.deleteDeviceKeysForUser("@bot:hs");
    const empty = try store.listDeviceKeysForUser(std.testing.allocator, "@bot:hs");
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
}

test "MatrixStore: verification success markers round-trip" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.saveDeviceKey("@bot:hs", "CURRENT", "curve-current", "sign-current", "{\"device_id\":\"CURRENT\"}", false);
    try store.recordVerificationSuccess("@bot:hs", "CURRENT", .{
        .last_verified_method = "recovery_key",
        .last_verified_at_ms = 123456789,
        .ssss_default_key_present = true,
        .recovery_key_path_available = true,
    });

    const row = try store.loadDeviceKey(std.testing.allocator, "@bot:hs", "CURRENT") orelse return error.MissingDeviceKeyEntry;
    defer row.deinit(std.testing.allocator);
    try std.testing.expect(row.verified);

    const markers = try store.loadVerificationMarkers(std.testing.allocator);
    defer markers.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("recovery_key", markers.last_verified_method.?);
    try std.testing.expectEqual(@as(i64, 123456789), markers.last_verified_at_ms.?);
    try std.testing.expect(markers.ssss_default_key_present);
    try std.testing.expect(markers.recovery_key_path_available);

    try store.recordVerificationSuccess("@bot:hs", "CURRENT", .{
        .last_verified_method = "emoji",
        .last_verified_at_ms = 123456999,
        .ssss_default_key_present = false,
        .recovery_key_path_available = false,
    });

    const overwritten = try store.loadVerificationMarkers(std.testing.allocator);
    defer overwritten.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("emoji", overwritten.last_verified_method.?);
    try std.testing.expectEqual(@as(i64, 123456999), overwritten.last_verified_at_ms.?);
    try std.testing.expect(!overwritten.ssss_default_key_present);
    try std.testing.expect(!overwritten.recovery_key_path_available);
}

test "MatrixStore: recovery key bundle export includes olm megolm and trust payloads" {
    // Regression: export must carry the bounded local state needed for recovery.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "export.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.saveOlmAccount("olm-pickle", "curve-account", "sign-account");
    try store.saveOlmSession("SID1", "curve-alice", "olm-session-pickle");
    try store.stagePendingOlmSession("PSID1", "curve-pending", "pending-pickle");
    try store.saveMegolmInbound("INBOUND1", "!room:hs", "curve-inbound", "sign-inbound", "megolm-inbound-pickle", 7, true);
    try store.saveMegolmOutbound("!room:hs", "OUTBOUND1", "megolm-outbound-pickle", 9, 1_234, false, 100, 604_800_000);
    try store.saveDeviceKey("@alice:hs", "ALICEDEV", "curve-alice-dev", "sign-alice-dev", "{\"device_id\":\"ALICEDEV\"}", false);
    try store.saveDeviceKey("@bob:hs", "BOBDEV", "curve-bob-dev", "sign-bob-dev", "{\"device_id\":\"BOBDEV\"}", false);
    try store.recordVerificationSuccess("@alice:hs", "ALICEDEV", .{
        .last_verified_method = "recovery_key",
        .last_verified_at_ms = 55_000,
        .ssss_default_key_present = true,
        .recovery_key_path_available = true,
    });

    var bundle_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer bundle_buf.deinit(std.testing.allocator);
    const summary = try store.writeRecoveryKeyBundleJson(bundle_buf.writer(std.testing.allocator), std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 1), summary.format_version);
    try std.testing.expect(summary.has_olm_account);
    try std.testing.expectEqual(@as(u32, 1), summary.olm_session_count);
    try std.testing.expectEqual(@as(u32, 1), summary.pending_olm_session_count);
    try std.testing.expectEqual(@as(u32, 1), summary.megolm_inbound_count);
    try std.testing.expectEqual(@as(u32, 1), summary.megolm_outbound_count);
    try std.testing.expectEqual(@as(u32, 2), summary.device_key_count);
    try std.testing.expect(summary.trust_payloads_present);

    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, bundle_buf.items, .{});
    defer parsed.deinit();
    const root = parsed.value.object;
    try std.testing.expectEqualStrings(RECOVERY_BUNDLE_FORMAT, root.get("format").?.string);
    try std.testing.expectEqual(@as(i64, RECOVERY_BUNDLE_VERSION), root.get("version").?.integer);

    const olm = root.get("olm").?.object;
    const account = olm.get("account").?.object;
    try std.testing.expectEqualStrings("olm-pickle", account.get("pickle").?.string);
    try std.testing.expectEqualStrings("curve-account", account.get("identity_key").?.string);
    try std.testing.expectEqualStrings("sign-account", account.get("signing_key").?.string);
    try std.testing.expectEqual(@as(usize, 1), olm.get("sessions").?.array.items.len);
    try std.testing.expectEqual(@as(usize, 1), olm.get("pending_sessions").?.array.items.len);

    const megolm = root.get("megolm").?.object;
    try std.testing.expectEqual(@as(usize, 1), megolm.get("inbound_sessions").?.array.items.len);
    try std.testing.expectEqual(@as(usize, 1), megolm.get("outbound_sessions").?.array.items.len);
    const inbound = megolm.get("inbound_sessions").?.array.items[0].object;
    try std.testing.expectEqualStrings("INBOUND1", inbound.get("session_id").?.string);
    try std.testing.expectEqual(@as(i64, 7), inbound.get("first_known_index").?.integer);

    const trust = root.get("trust").?.object;
    try std.testing.expectEqual(@as(usize, 2), trust.get("device_keys").?.array.items.len);
    const verification = trust.get("verification").?.object;
    try std.testing.expectEqualStrings("recovery_key", verification.get("last_verified_method").?.string);
    try std.testing.expectEqual(@as(i64, 55_000), verification.get("last_verified_at_ms").?.integer);
    try std.testing.expect(verification.get("ssss_default_key_present").?.bool);
    try std.testing.expect(verification.get("recovery_key_path_available").?.bool);
}

test "MatrixStore: recovery key bundle import restores usable local state" {
    // Regression: imported recovery bundles must reload into the same bounded state
    // that KeyManager.loadFromStore expects on startup.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const source_db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "source.db" });
    defer std.testing.allocator.free(source_db_path);
    const dest_db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "dest.db" });
    defer std.testing.allocator.free(dest_db_path);

    var bundle_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer bundle_buf.deinit(std.testing.allocator);

    {
        var source = try MatrixStore.open(std.testing.allocator, source_db_path);
        defer source.close();

        try source.saveOlmAccount("olm-pickle", "curve-account", "sign-account");
        try source.saveOlmSession("SID1", "curve-alice", "olm-session-pickle");
        try source.stagePendingOlmSession("PSID1", "curve-pending", "pending-pickle");
        try source.saveMegolmInbound("INBOUND1", "!room:hs", "curve-inbound", "sign-inbound", "megolm-inbound-pickle", 7, true);
        try source.saveMegolmOutbound("!room:hs", "OUTBOUND1", "megolm-outbound-pickle", 9, 1_234, false, 100, 604_800_000);
        try source.saveDeviceKey("@alice:hs", "ALICEDEV", "curve-alice-dev", "sign-alice-dev", "{\"device_id\":\"ALICEDEV\"}", false);
        try source.saveDeviceKey("@bob:hs", "BOBDEV", "curve-bob-dev", "sign-bob-dev", "{\"device_id\":\"BOBDEV\"}", false);
        try source.recordVerificationSuccess("@alice:hs", "ALICEDEV", .{
            .last_verified_method = "recovery_key",
            .last_verified_at_ms = 55_000,
            .ssss_default_key_present = true,
            .recovery_key_path_available = true,
        });

        _ = try source.writeRecoveryKeyBundleJson(bundle_buf.writer(std.testing.allocator), std.testing.allocator);
    }

    var dest = try MatrixStore.open(std.testing.allocator, dest_db_path);
    defer dest.close();
    try dest.upsertRoomState("!unrelated:hs", "m.room.name", "", "{\"name\":\"Keep me\"}");

    const imported_summary = try dest.importRecoveryKeyBundleJson(std.testing.allocator, bundle_buf.items);
    try std.testing.expectEqual(@as(u32, 1), imported_summary.format_version);
    try std.testing.expectEqual(@as(u32, 1), imported_summary.olm_session_count);
    try std.testing.expectEqual(@as(u32, 1), imported_summary.pending_olm_session_count);
    try std.testing.expectEqual(@as(u32, 1), imported_summary.megolm_inbound_count);
    try std.testing.expectEqual(@as(u32, 1), imported_summary.megolm_outbound_count);
    try std.testing.expectEqual(@as(u32, 2), imported_summary.device_key_count);
    try std.testing.expect(imported_summary.trust_payloads_present);

    const account = (try dest.loadOlmAccount(std.testing.allocator)).?;
    defer account.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("olm-pickle", account.pickle);
    try std.testing.expectEqualStrings("curve-account", account.identity_key);
    try std.testing.expectEqualStrings("sign-account", account.signing_key);

    const session = (try dest.loadOlmSession(std.testing.allocator, "SID1")).?;
    defer session.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("curve-alice", session.sender_key);

    const pending = try dest.listPendingOlmSessions(std.testing.allocator);
    defer {
        for (pending) |row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(pending);
    }
    try std.testing.expectEqual(@as(usize, 1), pending.len);

    const inbound = (try dest.loadMegolmInbound(std.testing.allocator, "INBOUND1")).?;
    defer inbound.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("!room:hs", inbound.room_id);
    try std.testing.expectEqualStrings("curve-inbound", inbound.sender_key);
    try std.testing.expect(inbound.is_a2d);

    const outbound = (try dest.loadMegolmOutbound(std.testing.allocator, "!room:hs")).?;
    defer outbound.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("OUTBOUND1", outbound.session_id);
    try std.testing.expectEqual(@as(u32, 9), outbound.message_index);

    const alice_device = (try dest.loadDeviceKey(std.testing.allocator, "@alice:hs", "ALICEDEV")).?;
    defer alice_device.deinit(std.testing.allocator);
    try std.testing.expect(alice_device.verified);
    try std.testing.expectEqualStrings("curve-alice-dev", alice_device.identity_key);

    const bob_device = (try dest.loadDeviceKey(std.testing.allocator, "@bob:hs", "BOBDEV")).?;
    defer bob_device.deinit(std.testing.allocator);
    try std.testing.expect(!bob_device.verified);

    const verification = try dest.loadVerificationMarkers(std.testing.allocator);
    defer verification.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("recovery_key", verification.last_verified_method.?);
    try std.testing.expectEqual(@as(i64, 55_000), verification.last_verified_at_ms.?);
    try std.testing.expect(verification.ssss_default_key_present);
    try std.testing.expect(verification.recovery_key_path_available);

    const unrelated_state = (try dest.loadRoomState(std.testing.allocator, "!unrelated:hs", "m.room.name", "")).?;
    defer unrelated_state.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("{\"name\":\"Keep me\"}", unrelated_state.content_json);
}

test "MatrixStore: malformed recovery key imports are rejected explicitly" {
    // Regression: malformed bundles must fail before any key-table mutation.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "malformed.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.saveOlmAccount("baseline-pickle", "baseline-curve", "baseline-sign");
    try std.testing.expectError(error.InvalidRecoveryBundle, store.importRecoveryKeyBundleJson(std.testing.allocator, "{not-json"));
    try std.testing.expectError(error.InvalidRecoveryBundle, store.importRecoveryKeyBundleJson(std.testing.allocator, "{\"format\":\"wrong\",\"version\":1,\"olm\":{\"account\":{\"pickle\":\"p\",\"identity_key\":\"i\",\"signing_key\":\"s\"},\"sessions\":[],\"pending_sessions\":[]},\"megolm\":{\"inbound_sessions\":[],\"outbound_sessions\":[]},\"trust\":{\"device_keys\":[],\"verification\":{\"last_verified_method\":null,\"last_verified_at_ms\":null,\"ssss_default_key_present\":false,\"recovery_key_path_available\":false}}}"));
    try std.testing.expectError(error.UnsupportedRecoveryBundleVersion, store.importRecoveryKeyBundleJson(std.testing.allocator, "{\"format\":\"nullclaw.matrix.recovery-keys\",\"version\":2,\"olm\":{\"account\":{\"pickle\":\"p\",\"identity_key\":\"i\",\"signing_key\":\"s\"},\"sessions\":[],\"pending_sessions\":[]},\"megolm\":{\"inbound_sessions\":[],\"outbound_sessions\":[]},\"trust\":{\"device_keys\":[],\"verification\":{\"last_verified_method\":null,\"last_verified_at_ms\":null,\"ssss_default_key_present\":false,\"recovery_key_path_available\":false}}}"));

    const baseline = (try store.loadOlmAccount(std.testing.allocator)).?;
    defer baseline.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("baseline-pickle", baseline.pickle);
}

test "MatrixStore: runtime operator markers round-trip and counts reflect local state" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.recordDeviceKeyRefreshFailure(
        "@bob:hs",
        "TestRefreshFailure",
        "refreshDeviceKeysForUser failed",
    );
    try store.recordRoomKeyImport();
    try store.recordRoomKeyRequest();
    try store.recordRoomKeyWithheld();

    try store.insertRoomEvent(
        "$encrypted",
        "!room:hs",
        "@alice:hs",
        "m.room.encrypted",
        "{\"ciphertext\":\"secret\"}",
        null,
        123,
    );
    try store.insertInboxToDeviceEvent(
        "m.key.verification.key",
        "m.room_key",
        "@alice:hs",
        "{\"type\":\"m.room_key\"}",
        null,
        "sync-1",
        1,
        "txn-1",
    );
    try store.insertInboxToDeviceEvent(
        "m.room_key",
        null,
        "@alice:hs",
        "{\"type\":\"m.room_key\"}",
        "{\"type\":\"m.room_key\"}",
        "sync-1",
        2,
        "txn-2",
    );

    const failure = try store.loadDeviceKeyRefreshFailure(std.testing.allocator);
    defer failure.deinit(std.testing.allocator);
    try std.testing.expect(failure.last_failed_at_ms != null);
    try std.testing.expectEqualStrings("@bob:hs", failure.user_id.?);
    try std.testing.expectEqualStrings("TestRefreshFailure", failure.error_name.?);
    try std.testing.expectEqualStrings("refreshDeviceKeysForUser failed", failure.error_message.?);

    try store.clearDeviceKeyRefreshFailure();
    const cleared_failure = try store.loadDeviceKeyRefreshFailure(std.testing.allocator);
    defer cleared_failure.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(?i64, null), cleared_failure.last_failed_at_ms);
    try std.testing.expect(cleared_failure.user_id == null);
    try std.testing.expect(cleared_failure.error_name == null);
    try std.testing.expect(cleared_failure.error_message == null);

    const activity = try store.loadRoomKeyActivityMarkers();
    try std.testing.expect(activity.last_import_at_ms != null);
    try std.testing.expect(activity.last_request_at_ms != null);
    try std.testing.expect(activity.last_withheld_at_ms != null);

    // Regression: pending_to_device_key_events must stay a backlog signal, not a historical total.
    try std.testing.expectEqual(@as(u32, 1), try store.countPendingUndecryptableRoomEvents());
    try std.testing.expectEqual(@as(u32, 1), try store.countToDeviceKeyMaterialEvents());
}

test "MatrixStore: room key backup status persists across reopen" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();

        try store.recordRoomKeyBackupStatus(.{
            .version = "7",
            .public_key = "pub",
            .trusted = true,
            .enabled = true,
            .last_error = null,
        });
        try store.recordRoomKeyBackupUpload("!room:hs", "SID1", "7");
    }

    var reopened = try MatrixStore.open(std.testing.allocator, db_path);
    defer reopened.close();

    const status = try reopened.loadRoomKeyBackupStatus(std.testing.allocator);
    defer status.deinit(std.testing.allocator);
    try std.testing.expect(status.trusted);
    try std.testing.expect(status.enabled);
    try std.testing.expectEqualStrings("7", status.version.?);
    try std.testing.expectEqualStrings("pub", status.public_key.?);
    try std.testing.expect(status.last_error == null);
    try std.testing.expect(try reopened.hasRoomKeyBackupUpload("!room:hs", "SID1", "7"));
}

test "MatrixStore: prunes stale room key repair rows when recording candidates" {
    // Regression: room_key_repairs must be pruned locally so stale repair metadata cannot grow forever.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.recordRoomEventRepairCandidate("$repair-old", "!room:hs", "@alice:hs", "curve-old", "SID-OLD");
    try execSql(store.db, "UPDATE room_key_repairs SET staged_at_ms = 0 WHERE event_id = '$repair-old'");
    try store.recordRoomEventRepairCandidate("$repair-new", "!room:hs", "@alice:hs", "curve-new", "SID-NEW");

    try std.testing.expectEqual(@as(u32, 0), try store.queryCount("SELECT COUNT(*) FROM room_key_repairs WHERE event_id = '$repair-old'"));
    try std.testing.expectEqual(@as(u32, 1), try store.queryCount("SELECT COUNT(*) FROM room_key_repairs"));
}

test "MatrixStore: stale requested room key repairs become eligible again after retry window" {
    // Regression: requested rows must not remain terminal forever after a transport-level send.
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.recordRoomEventRepairCandidate("$repair-retry", "!room:hs", "@alice:hs", "curve-alice", "SID-RETRY");

    const first = try store.reserveNextRoomEventRepairRequest(std.testing.allocator) orelse return error.ExpectedRepairRow;
    defer first.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("$repair-retry", first.event_id);

    try std.testing.expect(try store.reserveNextRoomEventRepairRequest(std.testing.allocator) == null);

    {
        const sql = "UPDATE room_key_repairs SET requested_at_ms = NULL WHERE event_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(store.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, "$repair-retry");
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }
    const null_retry = try store.reserveNextRoomEventRepairRequest(std.testing.allocator) orelse return error.ExpectedRepairRow;
    defer null_retry.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("$repair-retry", null_retry.event_id);

    {
        const sql = "UPDATE room_key_repairs SET requested_at_ms = ?2 WHERE event_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(store.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, "$repair-retry");
        // Regression: avoid a 1ms boundary race with reserveNextRoomEventRepairRequest's
        // internal std_compat.time.milliTimestamp() call by pinning this row as freshly requested.
        try bindInt64(stmt, 2, std_compat.time.milliTimestamp());
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }
    const not_ready = try store.reserveNextRoomEventRepairRequest(std.testing.allocator);
    defer if (not_ready) |row| row.deinit(std.testing.allocator);
    try std.testing.expect(not_ready == null);

    {
        const sql = "UPDATE room_key_repairs SET requested_at_ms = ?2 WHERE event_id = ?1";
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(store.db, sql, -1, &stmt, null);
        if (rc != c.SQLITE_OK) return error.PrepareFailed;
        defer _ = c.sqlite3_finalize(stmt);
        try bindText(stmt, 1, "$repair-retry");
        try bindInt64(stmt, 2, std_compat.time.milliTimestamp() - ROOM_KEY_REPAIR_REQUEST_RETRY_MS - 1);
        const step_rc = c.sqlite3_step(stmt);
        if (step_rc != c.SQLITE_DONE) return error.StepFailed;
    }

    const retried = try store.reserveNextRoomEventRepairRequest(std.testing.allocator) orelse return error.ExpectedRepairRow;
    defer retried.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("$repair-retry", retried.event_id);
}

test "MatrixStore: getRecentRoomEvents returns ordered results" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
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

test "MatrixStore: getRecentRoomEvents preserves insertion order for equal timestamps" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoom("!room:hs", null, null);
    try store.insertRoomEvent("$ev1", "!room:hs", "@a:hs", "m.room.message", "{}", null, 100);
    try store.insertRoomEvent("$ev2", "!room:hs", "@b:hs", "m.room.message", "{}", null, 100);

    const events = try store.getRecentRoomEvents(std.testing.allocator, "!room:hs", 10);
    defer {
        for (events) |*ev| ev.deinit(std.testing.allocator);
        std.testing.allocator.free(events);
    }

    // Regression: equal origin_server_ts values must keep observed timeline order
    // instead of introducing an arbitrary event_id-based conflict rule.
    try std.testing.expectEqual(@as(usize, 2), events.len);
    try std.testing.expectEqualStrings("$ev1", events[0].event_id);
    try std.testing.expectEqualStrings("$ev2", events[1].event_id);
}

test "MatrixStore: inbox rows round-trip transaction_id and cursor after journal_id" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"one\"}",
        .sync_batch = "sync-1",
        .sync_batch_index = 3,
        .transaction_id = "txn-1",
    });
    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.done",
        .sender = "@alice:hs",
        .content_json = "{\"transaction_id\":\"txn-2\"}",
        .sync_batch = "sync-1",
        .sync_batch_index = 4,
        .transaction_id = "txn-2",
    });

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{});
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expect(rows[0].journal_id < rows[1].journal_id);
    try std.testing.expectEqualStrings("txn-1", rows[0].transaction_id.?);
    try std.testing.expectEqualStrings("txn-2", rows[1].transaction_id.?);

    const cursor_rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, rows[0].journal_id, .{});
    defer {
        for (cursor_rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(cursor_rows);
    }

    try std.testing.expectEqual(@as(usize, 1), cursor_rows.len);
    try std.testing.expectEqualStrings("txn-2", cursor_rows[0].transaction_id.?);
    try std.testing.expectEqualStrings("m.key.verification.done", cursor_rows[0].event_type);
}

test "MatrixStore: inbox replay dedupes on sync batch and index" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"first\"}",
        .sync_batch = "sync-replay",
        .sync_batch_index = 7,
        .transaction_id = "txn-replay",
    });
    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"second\"}",
        .sync_batch = "sync-replay",
        .sync_batch_index = 7,
        .transaction_id = "txn-replay",
    });

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{});
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("{\"key\":\"first\"}", rows[0].content_json);
}

test "MatrixStore: migrates legacy duplicate to-device rows before creating unique index" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "legacy.db" });
    defer std.testing.allocator.free(db_path);

    const db_path_z = try std.testing.allocator.dupeZ(u8, db_path);
    defer std.testing.allocator.free(db_path_z);

    var db: ?*c.sqlite3 = null;
    const open_rc = c.sqlite3_open_v2(
        db_path_z.ptr,
        &db,
        c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE | c.SQLITE_OPEN_FULLMUTEX,
        null,
    );
    try std.testing.expectEqual(c.SQLITE_OK, open_rc);
    if (db) |handle| {
        try execSql(handle, "CREATE TABLE to_device_events (id INTEGER PRIMARY KEY AUTOINCREMENT, event_type TEXT NOT NULL, inner_type TEXT, sender TEXT NOT NULL, content_json TEXT NOT NULL, decrypted_json TEXT, sync_batch TEXT, sync_batch_index INTEGER, transaction_id TEXT, received_at INTEGER NOT NULL)");
        try execSql(handle, "INSERT INTO to_device_events (event_type, inner_type, sender, content_json, decrypted_json, sync_batch, sync_batch_index, transaction_id, received_at) VALUES ('m.key.verification.start', NULL, '@alice:hs', '{\"from_device\":\"ALICEDEV\",\"transaction_id\":\"txn-legacy\"}', NULL, 'sync-legacy', 7, 'txn-legacy', 100)");
        try execSql(handle, "INSERT INTO to_device_events (event_type, inner_type, sender, content_json, decrypted_json, sync_batch, sync_batch_index, transaction_id, received_at) VALUES ('m.key.verification.start', NULL, '@alice:hs', '{\"from_device\":\"ALICEDEV\",\"transaction_id\":\"txn-legacy\"}', NULL, 'sync-legacy', 7, 'txn-legacy', 200)");
        _ = c.sqlite3_close(handle);
        db = null;
    }

    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{});
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("sync-legacy", rows[0].sync_batch.?);
    try std.testing.expectEqual(@as(i64, 7), rows[0].sync_batch_index.?);
}

// Regression: non-sync to-device rows with identical payloads must collapse deterministically.
test "MatrixStore: repeated non-sync to-device writes dedupe with synthetic key" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceEvent(
        "m.d2d",
        null,
        "@alice:hs",
        "{\"task\":\"progress\"}",
        null,
        null,
        null,
    );
    try store.insertToDeviceEvent(
        "m.d2d",
        null,
        "@alice:hs",
        "{\"task\":\"progress\"}",
        null,
        null,
        null,
    );

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{});
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expect(rows[0].sync_batch != null);
    try std.testing.expect(std.mem.startsWith(u8, rows[0].sync_batch.?, TO_DEVICE_SYNTHETIC_NOSYNC_PREFIX));
    try std.testing.expectEqual(@as(i64, 0), rows[0].sync_batch_index.?);
}

// Regression: transaction_id alone must not merge distinct payloads into one inspection row.
test "MatrixStore: transaction id does not collapse distinct non-sync payloads" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.d2d",
        .sender = "@alice:hs",
        .content_json = "{\"task\":\"alpha\"}",
        .transaction_id = "txn-shared",
    });
    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.d2d",
        .sender = "@alice:hs",
        .content_json = "{\"task\":\"beta\"}",
        .transaction_id = "txn-shared",
    });

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{});
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expect(std.mem.startsWith(u8, rows[0].sync_batch.?, TO_DEVICE_SYNTHETIC_TXN_PREFIX));
    try std.testing.expect(std.mem.startsWith(u8, rows[1].sync_batch.?, TO_DEVICE_SYNTHETIC_TXN_PREFIX));
}

// Regression: once the replay index exists, opening the store should not re-enter the write migration.
test "MatrixStore: open skips to-device migration once index is present" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);

    {
        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
    }

    const db_path_z = try std.testing.allocator.dupeZ(u8, db_path);
    defer std.testing.allocator.free(db_path_z);

    var db: ?*c.sqlite3 = null;
    const open_rc = c.sqlite3_open_v2(
        db_path_z.ptr,
        &db,
        c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_FULLMUTEX,
        null,
    );
    try std.testing.expectEqual(c.SQLITE_OK, open_rc);
    defer if (db) |handle| {
        _ = c.sqlite3_close(handle);
    };
    if (db) |handle| {
        try execSql(handle, "BEGIN IMMEDIATE");
        defer _ = c.sqlite3_exec(handle, "ROLLBACK", null, null, null);

        var store = try MatrixStore.open(std.testing.allocator, db_path);
        defer store.close();
    }
}

test "MatrixStore: inbox filters by event type and transaction_id" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"match\"}",
        .sync_batch = "sync-a",
        .sync_batch_index = 1,
        .transaction_id = "txn-a",
    });
    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.done",
        .sender = "@alice:hs",
        .content_json = "{\"transaction_id\":\"txn-a\"}",
        .sync_batch = "sync-a",
        .sync_batch_index = 2,
        .transaction_id = "txn-a",
    });
    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"other\"}",
        .sync_batch = "sync-a",
        .sync_batch_index = 3,
        .transaction_id = "txn-b",
    });

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{
        .event_type = "m.key.verification.key",
        .transaction_id = "txn-a",
    });
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("m.key.verification.key", rows[0].event_type);
    try std.testing.expectEqualStrings("txn-a", rows[0].transaction_id.?);
}

test "MatrixStore: inbox skips non-important EDU via new API" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.typing",
        .sender = "@alice:hs",
        .content_json = "{\"user_ids\":[\"@alice:hs\"]}",
        .sync_batch = "sync-status",
        .sync_batch_index = 9,
        .transaction_id = "txn-status",
    });

    const rows = try store.listInboxToDeviceEventsAfter(std.testing.allocator, null, .{});
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 0), rows.len);
}

test "MatrixStore: to-device inbox filters by inner_type" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .inner_type = "m.room_key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"match\"}",
        .decrypted_json = "{\"type\":\"m.room_key\"}",
        .sync_batch = "sync-a",
        .sync_batch_index = 1,
        .transaction_id = "txn-a",
    });
    try store.insertToDeviceInboxEvent(.{
        .event_type = "m.key.verification.key",
        .inner_type = "m.forwarded_room_key",
        .sender = "@alice:hs",
        .content_json = "{\"key\":\"skip\"}",
        .decrypted_json = "{\"type\":\"m.forwarded_room_key\"}",
        .sync_batch = "sync-a",
        .sync_batch_index = 2,
        .transaction_id = "txn-a",
    });

    const rows = try store.listToDeviceInboxEvents(std.testing.allocator, .{
        .inner_type = "m.room_key",
    });
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("m.room_key", rows[0].inner_type.?);
    try std.testing.expectEqualStrings("txn-a", rows[0].transaction_id.?);
}

test "MatrixStore: room_state rows round-trip for a room" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertRoomState("!ops:hs", "m.room.name", "", "{\"name\":\"Ops\"}");
    try store.upsertRoomState("!ops:hs", "m.room.encryption", "", "{\"algorithm\":\"m.megolm.v1.aes-sha2\"}");
    try store.upsertRoomState("!other:hs", "m.room.name", "", "{\"name\":\"Other\"}");

    const rows = try store.getRoomStateRows(std.testing.allocator, "!ops:hs");
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("m.room.encryption", rows[0].event_type);
    try std.testing.expectEqualStrings("m.room.name", rows[1].event_type);
    try std.testing.expectEqualStrings("{\"name\":\"Ops\"}", rows[1].content_json);
}

test "MatrixStore: account_data rows round-trip for account and room scopes" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(std.testing.allocator, ".");
    defer std.testing.allocator.free(path);
    const db_path = try std.fs.path.join(std.testing.allocator, &.{ path, "test.db" });
    defer std.testing.allocator.free(db_path);
    var store = try MatrixStore.open(std.testing.allocator, db_path);
    defer store.close();

    try store.upsertAccountData("", "m.direct", "{\"@alice:hs\":[\"!ops:hs\"]}");
    try store.upsertAccountData("!ops:hs", "m.tag", "{\"tags\":{\"work\":{\"order\":0.5}}}");

    const rows = try store.getAccountDataRows(std.testing.allocator);
    defer {
        for (rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("", rows[0].room_id);
    try std.testing.expectEqualStrings("m.direct", rows[0].event_type);
    try std.testing.expectEqualStrings("!ops:hs", rows[1].room_id);
    try std.testing.expectEqualStrings("m.tag", rows[1].event_type);
    try std.testing.expectEqualStrings("{\"tags\":{\"work\":{\"order\":0.5}}}", rows[1].content_json);

    try store.upsertAccountData("!ops:hs", "m.tag", "{\"tags\":{\"work\":{\"order\":0.75}}}");
    const updated_rows = try store.getAccountDataRows(std.testing.allocator);
    defer {
        for (updated_rows) |*row| row.deinit(std.testing.allocator);
        std.testing.allocator.free(updated_rows);
    }

    try std.testing.expectEqual(@as(usize, 2), updated_rows.len);
    try std.testing.expectEqualStrings("{\"tags\":{\"work\":{\"order\":0.75}}}", updated_rows[1].content_json);
}
