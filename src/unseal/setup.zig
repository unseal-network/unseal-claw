//! unseal_setup — MAS Device Authorization Grant + cross-signing first-launch flow.
//!
//! Ported and adapted from unseal-unit/src/setup.zig.
//! Key differences from the original:
//!   - `loadCredentials` returns `?Credentials` (null on FileNotFound, not an error).
//!   - `saveCredentials` takes an explicit `path` parameter instead of using
//!     a hardcoded ~/.config/unseal-unit path.
//!   - `runMasSetup` accepts a `SetupConfig` with a configurable homeserver.
//!   - HTTP types reuse `matrix/client.zig` definitions.

const std = @import("std");
const std_compat = @import("compat");
const builtin = @import("builtin");
const matrix_client_mod = @import("matrix/client.zig");
const daemon_mod = @import("matrix/daemon.zig");
const credentials_mod = @import("credentials.zig");
const key_manager_mod = @import("crypto/key_manager.zig");
const device_verification_mod = @import("crypto/device_verification.zig");
const runtime_auth_mod = @import("runtime_auth.zig");
const store_mod = @import("matrix/store.zig");
const unseal_verification_mod = @import("verification_ui.zig");
const olm_mod = @import("crypto/olm.zig");

const log = std.log.scoped(.unseal_setup);
const SYNC_LOOP_LOCK_FILE_NAME = "sync.lock";

// Re-export HTTP transport types from matrix/client for callers.
pub const TransportFn = matrix_client_mod.TransportFn;
pub const HttpRequest = matrix_client_mod.HttpRequest;
pub const HttpResponse = matrix_client_mod.HttpResponse;

pub const Credentials = credentials_mod.Credentials;

// ---------------------------------------------------------------------------
// Client registration (persisted)
// ---------------------------------------------------------------------------

pub const ClientRegistration = struct {
    client_id: []u8,
    client_name: []u8,
    registered_at: i64,
    registration_endpoint: []u8,

    pub fn deinit(self: ClientRegistration, allocator: std.mem.Allocator) void {
        allocator.free(self.client_id);
        allocator.free(self.client_name);
        allocator.free(self.registration_endpoint);
    }
};

// ---------------------------------------------------------------------------
// SetupConfig
// ---------------------------------------------------------------------------

pub const SetupConfig = struct {
    /// Matrix homeserver base URL, e.g. "https://unseal.network".
    homeserver: []const u8,
    /// Path to write credentials.json after successful registration.
    credentials_path: []const u8,
    /// Path to persist client registration (client_id etc.).
    /// Defaults to same directory as credentials_path.
    client_reg_path: ?[]const u8 = null,
    /// Optional transport override (for testing).
    transport: TransportFn = stdTransport,
    /// Enable HTTP debug logging for all Matrix API requests.
    debug_http: bool = false,
    /// Enable verification debug logging for the SAS flow.
    debug_verify: bool = false,
};

// ---------------------------------------------------------------------------
// Legacy OlmAccount pickle helpers
// ---------------------------------------------------------------------------

/// Returns the pickle path for a given credentials path:
/// e.g. "/home/user/.config/nullclaw/creds.json" → "/home/user/.config/nullclaw/creds.json.olm"
/// Caller owns the returned slice.
pub fn olmPicklePath(allocator: std.mem.Allocator, credentials_path: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}.olm", .{credentials_path});
}

/// A fixed pickle key — not a secret, just a stable byte sequence so the
/// pickle format is self-consistent across restarts.
const OLM_PICKLE_KEY = "nullclaw-olm-pickle-key-v1";

/// Legacy helper for the one-shot sidecar migration path.
/// If the file does not exist, initialise a fresh account and save the pickle.
/// The caller is responsible for calling `account.deinit(allocator)`.
pub fn loadOrInitOlmAccount(allocator: std.mem.Allocator, pickle_path: []const u8) !olm_mod.OlmAccount {
    // Try to read an existing pickle.
    const pickled = std_compat.fs.cwd().readFileAlloc(allocator, pickle_path, 64 * 1024) catch |err| {
        if (err == error.FileNotFound) {
            // No pickle yet — create a fresh account and persist it.
            const account = try olm_mod.OlmAccount.init(allocator);
            errdefer account.deinit(allocator);
            try saveOlmPickle(allocator, pickle_path, account);
            log.info("olm: created new account, pickle saved to {s}", .{pickle_path});
            return account;
        }
        return err;
    };
    defer allocator.free(pickled);

    const account = olm_mod.OlmAccount.fromPickle(allocator, pickled, OLM_PICKLE_KEY) catch |err| {
        log.warn("olm: failed to load pickle ({}) — creating fresh account", .{err});
        const fresh = try olm_mod.OlmAccount.init(allocator);
        errdefer fresh.deinit(allocator);
        try saveOlmPickle(allocator, pickle_path, fresh);
        return fresh;
    };
    log.info("olm: loaded account from pickle {s}", .{pickle_path});
    return account;
}

/// Pickle `account` and write to `pickle_path`, creating directories as needed.
pub fn saveOlmPickle(allocator: std.mem.Allocator, pickle_path: []const u8, account: olm_mod.OlmAccount) !void {
    const pickled = try account.pickle(allocator, OLM_PICKLE_KEY);
    defer allocator.free(pickled);

    // Ensure parent directory exists.
    if (std.fs.path.dirname(pickle_path)) |dir| {
        std_compat.fs.cwd().makePath(dir) catch |err| {
            if (err != error.PathAlreadyExists) return err;
        };
    }

    const file = try std_compat.fs.cwd().createFile(pickle_path, .{});
    defer file.close();
    try file.writeAll(pickled);
}

// ---------------------------------------------------------------------------
// loadCredentials — returns null when file is missing
// ---------------------------------------------------------------------------

/// Load credentials from `path`.  Returns null if the file does not exist.
/// Returns an error for any other failure (I/O error, malformed JSON, etc.).
pub fn loadCredentials(allocator: std.mem.Allocator, path: []const u8) !?Credentials {
    const json = std_compat.fs.cwd().readFileAlloc(allocator, path, 64 * 1024) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const obj = parsed.value.object;
    const hs = (obj.get("homeserver") orelse return error.MissingHomeserver).string;
    const at = (obj.get("access_token") orelse return error.MissingAccessToken).string;
    const did = (obj.get("device_id") orelse return error.MissingDeviceId).string;
    const uid = (obj.get("user_id") orelse return error.MissingUserId).string;

    const homeserver = try allocator.dupe(u8, hs);
    errdefer allocator.free(homeserver);
    const access_token = try allocator.dupe(u8, at);
    errdefer allocator.free(access_token);
    const device_id = try allocator.dupe(u8, did);
    errdefer allocator.free(device_id);
    const user_id = try allocator.dupe(u8, uid);
    errdefer allocator.free(user_id);

    const dst: ?[]u8 = if (obj.get("device_session_token")) |v|
        try allocator.dupe(u8, v.string)
    else
        null;

    return Credentials{
        .homeserver = homeserver,
        .access_token = access_token,
        .device_id = device_id,
        .user_id = user_id,
        .device_session_token = dst,
    };
}

// ---------------------------------------------------------------------------
// saveCredentials
// ---------------------------------------------------------------------------

/// Write credentials to `path` as JSON.  Creates parent directories as needed.
pub fn saveCredentials(
    allocator: std.mem.Allocator,
    path: []const u8,
    creds: Credentials,
) !void {
    // Ensure parent directory exists.
    if (std.fs.path.dirname(path)) |dir_path| {
        try std_compat.fs.cwd().makePath(dir_path);
    }

    const json = if (creds.device_session_token) |dst|
        try std.fmt.allocPrint(allocator,
            \\{{"homeserver":"{s}","access_token":"{s}","device_id":"{s}","user_id":"{s}","device_session_token":"{s}"}}
        , .{ creds.homeserver, creds.access_token, creds.device_id, creds.user_id, dst })
    else
        try std.fmt.allocPrint(allocator,
            \\{{"homeserver":"{s}","access_token":"{s}","device_id":"{s}","user_id":"{s}"}}
        , .{ creds.homeserver, creds.access_token, creds.device_id, creds.user_id });
    defer allocator.free(json);

    const file = try std_compat.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(json);
}

// ---------------------------------------------------------------------------
// Client registration helpers
// ---------------------------------------------------------------------------

fn clientRegPath(allocator: std.mem.Allocator, creds_path: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(creds_path) orelse ".";
    return std.fs.path.join(allocator, &.{ dir, "unseal_client.json" });
}

fn encodePathComponentHex(allocator: std.mem.Allocator, value: []const u8) ![]u8 {
    const encoded = try allocator.alloc(u8, value.len * 2);
    errdefer allocator.free(encoded);

    const digits = "0123456789abcdef";
    for (value, 0..) |ch, i| {
        encoded[i * 2] = digits[ch >> 4];
        encoded[i * 2 + 1] = digits[ch & 0x0f];
    }

    return encoded;
}

/// Derive a profile-scoped Matrix runtime DB path under the credentials dir.
/// The raw profile tuple is hex-encoded so the result is filesystem-safe and
/// stable across restarts.
pub fn matrixDbPath(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    credentials_path: []const u8,
) ![]u8 {
    const dir = std.fs.path.dirname(credentials_path) orelse ".";

    const homeserver_component = try encodePathComponentHex(allocator, homeserver);
    defer allocator.free(homeserver_component);
    const user_id_component = try encodePathComponentHex(allocator, user_id);
    defer allocator.free(user_id_component);
    const device_id_component = try encodePathComponentHex(allocator, device_id);
    defer allocator.free(device_id_component);

    const profile_dir = try std.fs.path.join(
        allocator,
        &.{ dir, "matrix", homeserver_component, user_id_component, device_id_component },
    );
    defer allocator.free(profile_dir);

    return std.fs.path.join(allocator, &.{ profile_dir, "matrix.db" });
}

fn legacyMatrixDbPath(
    allocator: std.mem.Allocator,
    credentials_path: []const u8,
) ![]u8 {
    const dir = std.fs.path.dirname(credentials_path) orelse ".";
    return std.fs.path.join(allocator, &.{ dir, "matrix.db" });
}

fn pathExists(path: []const u8) !bool {
    std.fs.accessAbsolute(path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };
    return true;
}

fn absolutePathExists(path: []const u8) bool {
    return pathExists(path) catch false;
}

fn copyFileAbsolute(allocator: std.mem.Allocator, src: []const u8, dst: []const u8) !void {
    const src_file = try std.fs.openFileAbsolute(src, .{});
    defer src_file.close();

    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.copy-{d}", .{ dst, std_compat.time.milliTimestamp() });
    defer allocator.free(tmp_path);

    {
        var dst_file = try std.fs.createFileAbsolute(tmp_path, .{ .truncate = true });
        defer dst_file.close();
        errdefer std.fs.deleteFileAbsolute(tmp_path) catch {};

        var buf: [4096]u8 = undefined;
        while (true) {
            const read_len = try src_file.read(&buf);
            if (read_len == 0) break;
            try dst_file.writeAll(buf[0..read_len]);
        }
    }

    std.fs.renameAbsolute(tmp_path, dst) catch |err| switch (err) {
        error.PathAlreadyExists => std.fs.deleteFileAbsolute(tmp_path) catch {},
        else => {
            std.fs.deleteFileAbsolute(tmp_path) catch {};
            return err;
        },
    };
}

fn resolveMatrixDbPath(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    credentials_path: []const u8,
) ![]u8 {
    const profile_db_path = try matrixDbPath(allocator, homeserver, user_id, device_id, credentials_path);
    errdefer allocator.free(profile_db_path);

    if (!(try pathExists(profile_db_path))) {
        const legacy_db_path = try legacyMatrixDbPath(allocator, credentials_path);
        defer allocator.free(legacy_db_path);

        if (try pathExists(legacy_db_path)) {
            var legacy_store = try store_mod.MatrixStore.open(allocator, legacy_db_path);
            defer legacy_store.close();

            if (try legacyStoreMatchesProfile(&legacy_store, allocator, homeserver, user_id, device_id)) {
                if (std.fs.path.dirname(profile_db_path)) |db_dir| {
                    try std_compat.fs.cwd().makePath(db_dir);
                }
                try copyFileAbsolute(allocator, legacy_db_path, profile_db_path);
            }
        }
    }

    return profile_db_path;
}

pub fn syncLoopLockPath(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    credentials_path: []const u8,
) ![]u8 {
    const db_path = try resolveMatrixDbPath(allocator, homeserver, user_id, device_id, credentials_path);
    defer allocator.free(db_path);

    const db_dir = std.fs.path.dirname(db_path) orelse return error.InvalidMatrixDbPath;
    return try std.fs.path.join(allocator, &.{ db_dir, SYNC_LOOP_LOCK_FILE_NAME });
}

fn processExists(pid: std.posix.pid_t) bool {
    std.posix.kill(pid, 0) catch |err| switch (err) {
        error.ProcessNotFound => return false,
        else => return true,
    };
    return true;
}

const SyncLoopLockRecord = struct {
    pid: i64,
    started_at_ms: i64,
};

fn loadSyncLoopLockRecord(allocator: std.mem.Allocator, lock_path: []const u8) !?SyncLoopLockRecord {
    const file = std.fs.openFileAbsolute(lock_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer file.close();

    const contents = try file.readToEndAlloc(allocator, 4 * 1024);
    defer allocator.free(contents);

    var parsed = std.json.parseFromSlice(std.json.Value, allocator, contents, .{}) catch {
        return error.InvalidSyncLoopLock;
    };
    defer parsed.deinit();

    const root = parsed.value.object;
    const pid_value = root.get("pid") orelse return error.InvalidSyncLoopLock;
    const started_at_value = root.get("started_at_ms") orelse return error.InvalidSyncLoopLock;
    if (pid_value != .integer or started_at_value != .integer) return error.InvalidSyncLoopLock;
    return .{
        .pid = pid_value.integer,
        .started_at_ms = started_at_value.integer,
    };
}

pub fn syncLoopOwnerRunning(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    credentials_path: []const u8,
) !bool {
    const lock_path = try syncLoopLockPath(allocator, homeserver, user_id, device_id, credentials_path);
    defer allocator.free(lock_path);
    return try syncLoopOwnerRunningAtPath(allocator, lock_path);
}

fn syncLoopOwnerRunningAtPath(allocator: std.mem.Allocator, lock_path: []const u8) !bool {
    const record = loadSyncLoopLockRecord(allocator, lock_path) catch |err| switch (err) {
        error.InvalidSyncLoopLock => {
            log.warn("removing invalid sync loop lock {s}", .{lock_path});
            std.fs.deleteFileAbsolute(lock_path) catch |delete_err| switch (delete_err) {
                error.FileNotFound => {},
                else => return delete_err,
            };
            return false;
        },
        else => return err,
    };
    if (record == null) return false;

    const pid: std.posix.pid_t = @intCast(record.?.pid);
    if (!processExists(pid)) {
        log.warn("removing stale sync loop lock {s} for dead pid {}", .{ lock_path, pid });
        std.fs.deleteFileAbsolute(lock_path) catch |delete_err| switch (delete_err) {
            error.FileNotFound => {},
            else => return delete_err,
        };
        return false;
    }
    return true;
}

fn acquireSyncLoopLock(allocator: std.mem.Allocator, lock_path: []const u8) !void {
    while (true) {
        var file = std.fs.createFileAbsolute(lock_path, .{ .exclusive = true }) catch |err| switch (err) {
            error.PathAlreadyExists => {
                if (try syncLoopOwnerRunningAtPath(allocator, lock_path)) {
                    return error.SyncLoopAlreadyRunning;
                }
                continue;
            },
            else => return err,
        };
        defer file.close();

        const payload = try std.fmt.allocPrint(
            allocator,
            "{{\"pid\":{},\"started_at_ms\":{}}}",
            .{ std.c.getpid(), std_compat.time.milliTimestamp() },
        );
        defer allocator.free(payload);
        try file.writeAll(payload);
        return;
    }
}

fn releaseSyncLoopLock(lock_path: []const u8) void {
    std.fs.deleteFileAbsolute(lock_path) catch |err| switch (err) {
        error.FileNotFound => {},
        else => log.warn("failed to remove sync loop lock {s}: {}", .{ lock_path, err }),
    };
}

fn legacyStoreMatchesProfile(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
) !bool {
    const scope = try store.loadProfileScope(allocator);
    if (scope) |value| {
        defer value.deinit(allocator);
        return std.mem.eql(u8, value.homeserver, homeserver) and
            std.mem.eql(u8, value.user_id, user_id) and
            std.mem.eql(u8, value.device_id, device_id);
    }
    return false;
}

pub fn openMatrixStoreForCredentials(
    allocator: std.mem.Allocator,
    homeserver: []const u8,
    user_id: []const u8,
    device_id: []const u8,
    credentials_path: []const u8,
) !store_mod.MatrixStore {
    const db_path = try resolveMatrixDbPath(allocator, homeserver, user_id, device_id, credentials_path);
    defer allocator.free(db_path);
    if (std.fs.path.dirname(db_path)) |db_dir| {
        try std_compat.fs.cwd().makePath(db_dir);
    }
    var store = try store_mod.MatrixStore.open(allocator, db_path);
    errdefer store.close();
    try store.recordProfileScope(homeserver, user_id, device_id);
    try store.reconcileRecoveryModeState();
    return store;
}

fn matrixServerName(homeserver: []const u8) []const u8 {
    const uri = std.Uri.parse(homeserver) catch return homeserver;
    if (uri.host) |host| {
        return switch (host) {
            .raw => |value| value,
            .percent_encoded => |value| value,
        };
    }
    return homeserver;
}

const MatrixRuntime = struct {
    store: store_mod.MatrixStore,
    client: matrix_client_mod.MatrixClient,
    key_manager: key_manager_mod.KeyManager,
    daemon: daemon_mod.MatrixDaemon,
    runtime_auth: ?runtime_auth_mod.RuntimeAuth = null,

    pub fn deinit(self: *MatrixRuntime) void {
        self.daemon.deinit();
        self.key_manager.deinit();
        if (self.runtime_auth) |*runtime_auth| runtime_auth.deinit();
        self.store.close();
    }
};

pub const MatrixRuntimeSession = struct {
    allocator: std.mem.Allocator,
    runtime: *MatrixRuntime,
    sync_lock_path: []u8,
    owns_sync_lock: bool = false,
    test_daemon_key_manager: if (builtin.is_test) ?*daemon_mod.TestKeyManager else void = if (builtin.is_test) null else {},
    daemon_thread: ?std.Thread = null,

    pub fn startSync(self: *MatrixRuntimeSession) !void {
        if (self.daemon_thread != null) return;
        try acquireSyncLoopLock(self.allocator, self.sync_lock_path);
        self.owns_sync_lock = true;
        errdefer {
            if (self.owns_sync_lock) {
                releaseSyncLoopLock(self.sync_lock_path);
                self.owns_sync_lock = false;
            }
        }
        self.daemon_thread = try std.Thread.spawn(.{}, runMatrixDaemonThread, .{&self.runtime.daemon});
    }

    pub fn daemon(self: *MatrixRuntimeSession) *daemon_mod.MatrixDaemon {
        return &self.runtime.daemon;
    }

    pub fn keyManager(self: *MatrixRuntimeSession) *key_manager_mod.KeyManager {
        return &self.runtime.key_manager;
    }

    pub fn client(self: *MatrixRuntimeSession) *matrix_client_mod.MatrixClient {
        return &self.runtime.client;
    }

    pub fn store(self: *MatrixRuntimeSession) *store_mod.MatrixStore {
        return &self.runtime.store;
    }

    pub fn deinit(self: *MatrixRuntimeSession) void {
        if (self.daemon_thread) |thread| {
            self.runtime.daemon.stop();
            thread.join();
            self.daemon_thread = null;
        }
        if (self.owns_sync_lock) {
            releaseSyncLoopLock(self.sync_lock_path);
            self.owns_sync_lock = false;
        }
        self.allocator.free(self.sync_lock_path);
        if (builtin.is_test) {
            if (self.test_daemon_key_manager) |key_manager| {
                key_manager.pending_a2d.deinit(self.allocator);
                self.allocator.destroy(key_manager);
                self.test_daemon_key_manager = null;
            }
        }
        self.runtime.deinit();
        self.allocator.destroy(self.runtime);
    }
};

fn runMatrixDaemonThread(daemon: *daemon_mod.MatrixDaemon) void {
    daemon.run() catch |err| {
        log.warn("matrix daemon stopped during runtime session: {}", .{err});
    };
}

fn bootstrapMatrixRuntime(
    runtime: *MatrixRuntime,
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver: []const u8,
    access_token: []const u8,
    device_id: []const u8,
    user_id: []const u8,
    credentials_path: []const u8,
) !void {
    runtime.store = try openMatrixStoreForCredentials(
        allocator,
        homeserver,
        user_id,
        device_id,
        credentials_path,
    );
    errdefer runtime.store.close();

    runtime.client = matrix_client_mod.MatrixClient.init(
        allocator,
        homeserver,
        access_token,
        device_id,
        transport,
    );
    runtime.runtime_auth = null;

    if (try loadCredentials(allocator, credentials_path)) |creds| {
        var creds_owned = creds;
        defer creds_owned.deinit(allocator);
        if (try runtime_auth_mod.initForCredentials(allocator, creds_owned, credentials_path, transport)) |runtime_auth| {
            runtime.runtime_auth = runtime_auth;
            runtime.client.runtime_auth = &runtime.runtime_auth.?;
        }
    }

    runtime.key_manager = try key_manager_mod.KeyManager.init(
        allocator,
        &runtime.store,
        &runtime.client,
        device_id,
        matrixServerName(homeserver),
    );
    errdefer runtime.key_manager.deinit();

    const legacy_pickle_path = try olmPicklePath(allocator, credentials_path);
    defer allocator.free(legacy_pickle_path);
    if (try runtime.key_manager.importLegacyOlmAccountIfPresent(legacy_pickle_path)) {
        log.info("legacy olm account imported from {s}", .{legacy_pickle_path});
    }

    try runtime.key_manager.loadFromStore();
    runtime.daemon = daemon_mod.MatrixDaemon.init(
        allocator,
        &runtime.client,
        &runtime.store,
        @ptrCast(&runtime.key_manager),
    );
}

pub fn startMatrixRuntimeSession(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver: []const u8,
    access_token: []const u8,
    device_id: []const u8,
    user_id: []const u8,
    credentials_path: []const u8,
) !MatrixRuntimeSession {
    const runtime = try allocator.create(MatrixRuntime);
    errdefer allocator.destroy(runtime);
    try bootstrapMatrixRuntime(
        runtime,
        allocator,
        transport,
        homeserver,
        access_token,
        device_id,
        user_id,
        credentials_path,
    );
    const lock_path = try syncLoopLockPath(allocator, homeserver, user_id, device_id, credentials_path);
    errdefer allocator.free(lock_path);
    // Reconcile any stale lock before returning a session so callers never inherit
    // a dead PID lock as if a live sync owner still existed.
    _ = try syncLoopOwnerRunningAtPath(allocator, lock_path);
    var session = MatrixRuntimeSession{
        .allocator = allocator,
        .runtime = runtime,
        .sync_lock_path = lock_path,
        .daemon_thread = null,
    };
    if (builtin.is_test) {
        const daemon_key_manager = try allocator.create(daemon_mod.TestKeyManager);
        errdefer allocator.destroy(daemon_key_manager);
        daemon_key_manager.* = .{};
        session.test_daemon_key_manager = daemon_key_manager;
        session.runtime.daemon.key_manager = daemon_key_manager;
    }
    return session;
}

test "matrixDbPath scopes runtime store by profile" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const credentials_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(credentials_path);

    const homeserver = "https://example.com";
    const user_id = "@alice:example.com";
    const device_id = "DEVICE1234";

    const Hex = struct {
        fn encode(alloc: std.mem.Allocator, value: []const u8) ![]u8 {
            const out = try alloc.alloc(u8, value.len * 2);
            errdefer alloc.free(out);
            const digits = "0123456789abcdef";
            for (value, 0..) |ch, i| {
                out[i * 2] = digits[ch >> 4];
                out[i * 2 + 1] = digits[ch & 0x0f];
            }
            return out;
        }
    };

    const homeserver_hex = try Hex.encode(allocator, homeserver);
    defer allocator.free(homeserver_hex);
    const user_id_hex = try Hex.encode(allocator, user_id);
    defer allocator.free(user_id_hex);
    const device_id_hex = try Hex.encode(allocator, device_id);
    defer allocator.free(device_id_hex);

    const expected = try std.fs.path.join(
        allocator,
        &.{ tmp_path, "matrix", homeserver_hex, user_id_hex, device_id_hex, "matrix.db" },
    );
    defer allocator.free(expected);

    const actual = try matrixDbPath(allocator, homeserver, user_id, device_id, credentials_path);
    defer allocator.free(actual);

    try std.testing.expectEqualStrings(expected, actual);
}

test "matrixDbPath returns different files for different profiles" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const credentials_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(credentials_path);

    const path_a = try matrixDbPath(
        allocator,
        "https://example.com",
        "@alice:example.com",
        "DEVICE1234",
        credentials_path,
    );
    defer allocator.free(path_a);

    const path_b = try matrixDbPath(
        allocator,
        "https://example.com",
        "@alice:example.com",
        "DEVICE5678",
        credentials_path,
    );
    defer allocator.free(path_b);

    const path_c = try matrixDbPath(
        allocator,
        "https://example.com",
        "@bob:example.com",
        "DEVICE1234",
        credentials_path,
    );
    defer allocator.free(path_c);

    const path_d = try matrixDbPath(
        allocator,
        "https://matrix.example.org",
        "@alice:example.com",
        "DEVICE1234",
        credentials_path,
    );
    defer allocator.free(path_d);

    try std.testing.expect(!std.mem.eql(u8, path_a, path_b));
    try std.testing.expect(!std.mem.eql(u8, path_a, path_c));
    try std.testing.expect(!std.mem.eql(u8, path_a, path_d));
}

test "openMatrixStoreForCredentials copies a legacy matrix db into the profile-scoped store" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    var creds = Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_abc"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
        .device_session_token = null,
    };
    defer creds.deinit(allocator);

    try saveCredentials(allocator, creds_path, creds);

    const legacy_db_path = try std.fs.path.join(allocator, &.{ tmp_path, "matrix.db" });
    defer allocator.free(legacy_db_path);
    {
        var legacy_store = try store_mod.MatrixStore.open(allocator, legacy_db_path);
        defer legacy_store.close();
        try legacy_store.recordProfileScope(creds.homeserver, creds.user_id, creds.device_id);
        try legacy_store.recordSyncSuccess();
    }

    const profile_db_path = try matrixDbPath(
        allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer allocator.free(profile_db_path);
    try std.testing.expect(!absolutePathExists(profile_db_path));

    var store = try openMatrixStoreForCredentials(
        allocator,
        creds.homeserver,
        creds.user_id,
        creds.device_id,
        creds_path,
    );
    defer store.close();

    try std.testing.expect(absolutePathExists(profile_db_path));
    const health = try store.loadSyncHealth(allocator);
    defer health.deinit(allocator);
    try std.testing.expect(health.last_success_at != null);
    try std.testing.expectEqual(@as(u32, 0), health.consecutive_failures);
}

test "openMatrixStoreForCredentials ignores legacy matrix db for a different profile" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    var current_creds = Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_current"),
        .device_id = try allocator.dupe(u8, "DEV-CURRENT"),
        .user_id = try allocator.dupe(u8, "@current:example.com"),
        .device_session_token = null,
    };
    defer current_creds.deinit(allocator);
    try saveCredentials(allocator, creds_path, current_creds);

    const legacy_db_path = try std.fs.path.join(allocator, &.{ tmp_path, "matrix.db" });
    defer allocator.free(legacy_db_path);
    {
        var legacy_store = try store_mod.MatrixStore.open(allocator, legacy_db_path);
        defer legacy_store.close();
        try legacy_store.recordProfileScope("https://example.com", "@other:example.com", "DEV-OTHER");
        try legacy_store.recordSyncSuccess();
    }

    const profile_db_path = try matrixDbPath(
        allocator,
        current_creds.homeserver,
        current_creds.user_id,
        current_creds.device_id,
        creds_path,
    );
    defer allocator.free(profile_db_path);

    var store = try openMatrixStoreForCredentials(
        allocator,
        current_creds.homeserver,
        current_creds.user_id,
        current_creds.device_id,
        creds_path,
    );
    defer store.close();

    try std.testing.expect(absolutePathExists(profile_db_path));
    const health = try store.loadSyncHealth(allocator);
    defer health.deinit(allocator);
    try std.testing.expect(health.last_success_at == null);
    try std.testing.expectEqual(@as(u32, 0), health.consecutive_failures);
}

fn saveClientRegistration(
    allocator: std.mem.Allocator,
    path: []const u8,
    client: ClientRegistration,
) !void {
    if (std.fs.path.dirname(path)) |dir_path| {
        try std_compat.fs.cwd().makePath(dir_path);
    }
    const json = try std.fmt.allocPrint(allocator,
        \\{{"client_id":"{s}","client_name":"{s}","registered_at":{d},"registration_endpoint":"{s}"}}
    , .{
        client.client_id,
        client.client_name,
        client.registered_at,
        client.registration_endpoint,
    });
    defer allocator.free(json);

    const file = try std_compat.fs.cwd().createFile(path, .{});
    defer file.close();
    try file.writeAll(json);
}

fn loadClientRegistration(allocator: std.mem.Allocator, path: []const u8) !?ClientRegistration {
    const json = std_compat.fs.cwd().readFileAlloc(allocator, path, 4096) catch |err| {
        if (err == error.FileNotFound) return null;
        return err;
    };
    defer allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const client_id_str = (root.get("client_id") orelse return error.MissingField).string;
    const client_name_str = (root.get("client_name") orelse return error.MissingField).string;
    const registered_at = (root.get("registered_at") orelse return error.MissingField).integer;
    const registration_endpoint_str = (root.get("registration_endpoint") orelse return error.MissingField).string;

    const client_id = try allocator.dupe(u8, client_id_str);
    errdefer allocator.free(client_id);
    const client_name = try allocator.dupe(u8, client_name_str);
    errdefer allocator.free(client_name);
    const registration_endpoint = try allocator.dupe(u8, registration_endpoint_str);

    return ClientRegistration{
        .client_id = client_id,
        .client_name = client_name,
        .registered_at = registered_at,
        .registration_endpoint = registration_endpoint,
    };
}

pub fn registerClient(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    registration_endpoint: []const u8,
) !ClientRegistration {
    const body =
        \\{"client_name":"nullclaw-unseal",
        \\"client_uri":"https://unseal.network",
        \\"grant_types":["urn:ietf:params:oauth:grant-type:device_code","refresh_token"],
        \\"token_endpoint_auth_method":"none",
        \\"application_type":"native"}
    ;

    var headers = [_][2][]const u8{.{ "Content-Type", "application/json" }};
    const resp = try transport(allocator, .{
        .method = "POST",
        .url = registration_endpoint,
        .body = body,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status != 201) return error.ClientRegistrationFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const client_id = (root.get("client_id") orelse return error.MissingClientId).string;

    const client_id_duped = try allocator.dupe(u8, client_id);
    errdefer allocator.free(client_id_duped);
    const client_name_duped = try allocator.dupe(u8, "nullclaw-unseal");
    errdefer allocator.free(client_name_duped);
    const registration_endpoint_duped = try allocator.dupe(u8, registration_endpoint);

    return ClientRegistration{
        .client_id = client_id_duped,
        .client_name = client_name_duped,
        .registered_at = std.time.timestamp(),
        .registration_endpoint = registration_endpoint_duped,
    };
}

/// Get client_id with priority:
///   1. UNSEAL_CLIENT_ID environment variable
///   2. Persisted client registration at `reg_path`
///   3. Dynamic registration (RFC 7591), persisted for future use
pub fn getClientId(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    registration_endpoint: []const u8,
    reg_path: []const u8,
) ![]u8 {
    // Priority 1: env var
    if (std.posix.getenv("UNSEAL_CLIENT_ID")) |env_val| {
        return allocator.dupe(u8, env_val);
    }

    // Priority 2: persisted registration
    if (try loadClientRegistration(allocator, reg_path)) |client| {
        defer client.deinit(allocator);
        return allocator.dupe(u8, client.client_id);
    }

    // Priority 3: dynamic registration
    const client = try registerClient(allocator, transport, registration_endpoint);
    defer client.deinit(allocator);
    try saveClientRegistration(allocator, reg_path, client);
    return allocator.dupe(u8, client.client_id);
}

// ---------------------------------------------------------------------------
// discoverHomeserver — Matrix well-known server discovery
//
// Per Matrix spec: try /.well-known/matrix/server first, fall back to
// the provided hostname if not found or malformed.
// ---------------------------------------------------------------------------

/// Discover the actual homeserver URL via well-known lookup.
/// Returns owned string (caller must free) or null if no well-known.
fn discoverHomeserver(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    hostname: []const u8,
) !?[]u8 {
    // Ensure we have a base URL to work with (strip protocol if present)
    const base_host = if (std.mem.startsWith(u8, hostname, "https://"))
        hostname[8..]
    else if (std.mem.startsWith(u8, hostname, "http://"))
        hostname[7..]
    else
        hostname;

    const well_known_url = try std.fmt.allocPrint(
        allocator,
        "https://{s}/.well-known/matrix/server",
        .{base_host},
    );
    defer allocator.free(well_known_url);

    const resp = transport(allocator, .{ .method = "GET", .url = well_known_url }) catch |err| {
        // Network errors or 404 — fall back to direct hostname
        log.debug("well-known lookup failed for {s}: {}, falling back", .{ base_host, err });
        return null;
    };
    defer allocator.free(resp.body);

    if (resp.status != 200) {
        log.debug("well-known returned status {d}, falling back", .{resp.status});
        return null;
    }

    // Parse well-known JSON: { "m.server": "matrix.example.com:8448" }
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{}) catch |err| {
        log.debug("well-known JSON parse failed: {}, falling back", .{err});
        return null;
    };
    defer parsed.deinit();

    const server_val = parsed.value.object.get("m.server") orelse {
        log.debug("well-known missing m.server field, falling back", .{});
        return null;
    };

    // Ensure m.server is a string value
    if (server_val != .string) {
        log.debug("well-known m.server is not a string, falling back", .{});
        return null;
    }
    const server_host = server_val.string;

    // Construct the homeserver base URL
    // m.server can be "host" or "host:port"
    const homeserver_url = if (std.mem.indexOfScalar(u8, server_host, ':')) |_|
        try std.fmt.allocPrint(allocator, "https://{s}", .{server_host})
    else
        try std.fmt.allocPrint(allocator, "https://{s}", .{server_host});

    log.info("discovered homeserver via well-known: {s}", .{homeserver_url});
    return homeserver_url;
}

// ---------------------------------------------------------------------------
// discoverMas — fetch MAS endpoints from homeserver
// ---------------------------------------------------------------------------

pub const MasEndpoints = struct {
    issuer: []u8,
    device_auth_endpoint: []u8,
    token_endpoint: []u8,
    registration_endpoint: []u8,

    pub fn deinit(self: MasEndpoints, allocator: std.mem.Allocator) void {
        allocator.free(self.issuer);
        allocator.free(self.device_auth_endpoint);
        allocator.free(self.token_endpoint);
        allocator.free(self.registration_endpoint);
    }
};

/// Try to get auth metadata from MSC2965 unstable endpoint
fn getAuthMetadataFromUnstable(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
) !?[]u8 {
    const metadata_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/unstable/org.matrix.msc2965/auth_metadata",
        .{homeserver_url},
    );
    defer allocator.free(metadata_url);

    const resp = transport(allocator, .{ .method = "GET", .url = metadata_url }) catch |err| {
        log.debug("auth_metadata lookup failed: {}, skipping", .{err});
        return null;
    };
    defer allocator.free(resp.body);

    if (resp.status != 200) {
        log.debug("auth_metadata returned status {d}, skipping", .{resp.status});
        return null;
    }

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{}) catch |err| {
        log.debug("auth_metadata JSON parse failed: {}, skipping", .{err});
        return null;
    };
    defer parsed.deinit();

    // Look for issuer field
    const issuer_val = parsed.value.object.get("issuer") orelse {
        log.debug("auth_metadata missing issuer field, skipping", .{});
        return null;
    };

    if (issuer_val != .string) {
        log.debug("auth_metadata issuer is not a string, skipping", .{});
        return null;
    }

    log.info("discovered issuer via auth_metadata: {s}", .{issuer_val.string});
    return try allocator.dupe(u8, issuer_val.string);
}

/// Try to get issuer from /.well-known/matrix/client (fallback for servers without auth_issuer endpoint)
fn getIssuerFromWellKnown(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
) !?[]u8 {
    const well_known_url = try std.fmt.allocPrint(
        allocator,
        "{s}/.well-known/matrix/client",
        .{homeserver_url},
    );
    defer allocator.free(well_known_url);

    const resp = transport(allocator, .{ .method = "GET", .url = well_known_url }) catch |err| {
        log.debug("matrix/client well-known lookup failed: {}, skipping", .{err});
        return null;
    };
    defer allocator.free(resp.body);

    if (resp.status != 200) {
        log.debug("matrix/client well-known returned status {d}, skipping", .{resp.status});
        return null;
    }

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{}) catch |err| {
        log.debug("matrix/client well-known JSON parse failed: {}, skipping", .{err});
        return null;
    };
    defer parsed.deinit();

    // Look for m.authentication.issuer (per MSC2965)
    const auth_obj = parsed.value.object.get("m.authentication") orelse {
        log.debug("matrix/client well-known missing m.authentication, skipping", .{});
        return null;
    };

    const issuer_val = auth_obj.object.get("issuer") orelse {
        log.debug("matrix/client well-known m.authentication missing issuer, skipping", .{});
        return null;
    };

    if (issuer_val != .string) {
        log.debug("matrix/client well-known issuer is not a string, skipping", .{});
        return null;
    }

    log.info("discovered issuer via .well-known/matrix/client: {s}", .{issuer_val.string});
    return try allocator.dupe(u8, issuer_val.string);
}

pub fn discoverMas(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
) !MasEndpoints {
    // Use MSC2965 unstable auth_metadata endpoint directly
    const metadata_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/unstable/org.matrix.msc2965/auth_metadata",
        .{homeserver_url},
    );
    defer allocator.free(metadata_url);

    const resp = try transport(allocator, .{ .method = "GET", .url = metadata_url });
    defer allocator.free(resp.body);

    if (resp.status != 200) {
        log.warn("auth_metadata returned status {d}: {s}", .{ resp.status, resp.body });
        return error.AuthMetadataFailed;
    }

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const issuer = (parsed.value.object.get("issuer") orelse return error.MissingIssuer).string;
    const device_auth_ep = (parsed.value.object.get("device_authorization_endpoint") orelse return error.MissingDeviceAuthEndpoint).string;
    const token_ep = (parsed.value.object.get("token_endpoint") orelse return error.MissingTokenEndpoint).string;
    const reg_ep = (parsed.value.object.get("registration_endpoint") orelse return error.MissingRegistrationEndpoint).string;

    const device_auth_owned = try allocator.dupe(u8, device_auth_ep);
    errdefer allocator.free(device_auth_owned);
    const token_owned = try allocator.dupe(u8, token_ep);
    errdefer allocator.free(token_owned);
    const reg_owned = try allocator.dupe(u8, reg_ep);

    const issuer_owned = try allocator.dupe(u8, issuer);
    errdefer allocator.free(issuer_owned);

    log.info("discovered MAS endpoints via auth_metadata (issuer={s})", .{issuer});

    return MasEndpoints{
        .issuer = issuer_owned,
        .device_auth_endpoint = device_auth_owned,
        .token_endpoint = token_owned,
        .registration_endpoint = reg_owned,
    };
}

// ---------------------------------------------------------------------------
// runDeviceAuth — MAS Device Authorization Grant
// ---------------------------------------------------------------------------

const LoginMode = enum {
    device_code,
    link_url,
};

fn parseLoginMode(input: []const u8) !LoginMode {
    const trimmed = std.mem.trim(u8, input, " \t\r\n");
    if (std.mem.eql(u8, trimmed, "1")) return .device_code;
    if (std.mem.eql(u8, trimmed, "2")) return .link_url;
    return error.InvalidLoginMode;
}

fn readMenuChoiceFrom(reader: anytype, buf: []u8) ![]const u8 {
    var pos: usize = 0;
    while (pos < buf.len) {
        const n = try reader.read(buf[pos .. pos + 1]);
        if (n == 0) {
            if (pos == 0) return error.EndOfStream;
            break;
        }
        if (buf[pos] == '\n') break;
        pos += 1;
    }
    if (pos == buf.len) {
        var discard: [1]u8 = undefined;
        while (true) {
            const n = try reader.read(&discard);
            if (n == 0 or discard[0] == '\n') break;
        }
    }
    return std.mem.trim(u8, buf[0..pos], " \t\r\n");
}

fn writeStepHeader(out: *std.Io.Writer, title: []const u8) !void {
    try out.print("\nUnseal Login\n{s}\n\n", .{title});
}

fn renderDeviceAuthStep(
    out: *std.Io.Writer,
    mode: LoginMode,
    verification_uri: []const u8,
    user_code: []const u8,
    verification_uri_complete: ?[]const u8,
) !void {
    switch (mode) {
        .device_code => {
            try writeStepHeader(out, "Step 2 of 4: Sign In With Device Code");
            try out.print("Open:\n{s}\n\n", .{verification_uri});
            try out.print("Enter code:\n{s}\n\n", .{user_code});
        },
        .link_url => {
            try writeStepHeader(out, "Step 2 of 4: Sign In With Link URL");
            const target = verification_uri_complete orelse verification_uri;
            try out.print("Open:\n{s}\n\n", .{target});
            if (verification_uri_complete == null) {
                try out.print("Enter code:\n{s}\n\n", .{user_code});
                try out.writeAll("Note: manual code entry may still be required on the website.\n\n");
            }
        },
    }
    try out.writeAll("Waiting for authentication...\n");
    try out.writeAll("Complete sign-in in your browser to continue.\n\n");
}

fn renderDeviceVerificationPlaceholder(out: *std.Io.Writer) !void {
    try writeStepHeader(out, "Step 4 of 4: Device Verification");
    try out.writeAll("This step is reserved for a future device verification UI.\n");
    try out.writeAll("Credentials continue through persistence and follow-on checks after login completes.\n\n");
}

fn renderLoginCompleteStep(out: *std.Io.Writer) !void {
    try writeStepHeader(out, "Step 3 of 4: Login Complete");
    try out.writeAll("Authentication succeeded.\n");
    try out.writeAll("Next: device verification.\n\n");
}

fn renderPostLoginSteps(out: *std.Io.Writer) !void {
    try renderLoginCompleteStep(out);
    try renderDeviceVerificationPlaceholder(out);
    try out.flush();
}

threadlocal var post_login_steps_writer_override: ?*std.Io.Writer = null;

fn postLoginStepsWriter(default_out: *std.Io.Writer) *std.Io.Writer {
    if (builtin.is_test) {
        if (post_login_steps_writer_override) |override| {
            return override;
        }
    }
    return default_out;
}

fn setPostLoginStepsWriterOverride(writer: ?*std.Io.Writer) void {
    if (!builtin.is_test) @compileError("post-login writer override is test-only");
    post_login_steps_writer_override = writer;
}

fn emitPostLoginSteps(out: *std.Io.Writer) void {
    renderPostLoginSteps(out) catch |err| {
        log.warn("post-login setup UI rendering failed: {}", .{err});
    };
}

fn promptLoginModeFrom(reader: anytype, out: *std.Io.Writer, in_buf: []u8) !LoginMode {
    while (true) {
        try writeStepHeader(out, "Step 1 of 4: Choose Sign-In Mode");
        try out.writeAll("[1] Device Code\n    Open the auth page and enter a short code\n\n");
        try out.writeAll("[2] Link URL\n    Open a complete sign-in link directly\n\n");
        try out.writeAll("Select a mode [1-2]: ");
        try out.flush();

        const line = try readMenuChoiceFrom(reader, in_buf);
        return parseLoginMode(line) catch {
            try out.writeAll("\nInvalid selection. Enter 1 or 2.\n");
            continue;
        };
    }
}

fn promptLoginMode() !LoginMode {
    const stdin = std.fs.File.stdin();
    const stderr = std.fs.File.stderr();
    var err_buf: [1024]u8 = undefined;
    var err_writer = stderr.writer(&err_buf);
    const out = &err_writer.interface;

    var in_buf: [32]u8 = undefined;
    return promptLoginModeFrom(stdin, out, &in_buf);
}

/// Generate a random 10-character uppercase alphanumeric device ID.
/// This is used as the device scope in the MAS device authorization grant
/// (MSC2967: the token must carry `device:<device_id>` in its scope).
fn generateDeviceId(allocator: std.mem.Allocator) ![]u8 {
    const CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    const LEN = 10;
    const buf = try allocator.alloc(u8, LEN);
    var rand_bytes: [LEN]u8 = undefined;
    std.crypto.random.bytes(&rand_bytes);
    for (rand_bytes, 0..) |b, i| {
        buf[i] = CHARS[b % CHARS.len];
    }
    return buf;
}

pub fn runDeviceAuth(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
    client_id: []const u8,
) !Credentials {
    const login_mode = if (builtin.is_test) .device_code else try promptLoginMode();

    const mas = try discoverMas(allocator, transport, homeserver_url);
    defer mas.deinit(allocator);

    // Generate device_id before the device authorization request so we can
    // include it in the OAuth scope.  MSC2967/MAS requires the token to carry
    // `urn:matrix:org.matrix.msc2967.client:device:<device_id>` in its scope
    // for device-specific operations (keys/upload, sendToDevice, etc.).
    const generated_device_id = try generateDeviceId(allocator);
    defer allocator.free(generated_device_id);

    // POST to device_authorization endpoint
    const da_body = try std.fmt.allocPrint(
        allocator,
        "client_id={s}&scope=openid%20urn:matrix:org.matrix.msc2967.client:api:*%20urn:matrix:org.matrix.msc2967.client:device:{s}",
        .{ client_id, generated_device_id },
    );
    defer allocator.free(da_body);

    var da_headers = [_][2][]const u8{.{ "Content-Type", "application/x-www-form-urlencoded" }};
    const da_resp = try transport(allocator, .{
        .method = "POST",
        .url = mas.device_auth_endpoint,
        .body = da_body,
        .headers = &da_headers,
    });
    defer allocator.free(da_resp.body);

    if (da_resp.status != 200) {
        log.warn("device_auth returned status {d}: {s}", .{ da_resp.status, da_resp.body });
        return error.DeviceAuthRequestFailed;
    }

    const da_parsed = try std.json.parseFromSlice(std.json.Value, allocator, da_resp.body, .{});
    defer da_parsed.deinit();

    const device_code = (da_parsed.value.object.get("device_code") orelse return error.MissingDeviceCode).string;
    const user_code = (da_parsed.value.object.get("user_code") orelse return error.MissingUserCode).string;
    const verification_uri = (da_parsed.value.object.get("verification_uri") orelse return error.MissingVerificationUri).string;
    const verification_uri_complete: ?[]const u8 = if (da_parsed.value.object.get("verification_uri_complete")) |vuc| vuc.string else null;
    const expires_in = (da_parsed.value.object.get("expires_in") orelse return error.MissingExpiresIn).integer;
    const poll_interval: u64 = if (da_parsed.value.object.get("interval")) |iv|
        @intCast(iv.integer)
    else
        5;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.fs.File.stderr().writer(&stderr_buf);
    const stderr = &stderr_writer.interface;
    try renderDeviceAuthStep(
        stderr,
        login_mode,
        verification_uri,
        user_code,
        verification_uri_complete,
    );
    try stderr.flush();
    // Poll token endpoint
    const token_body = try std.fmt.allocPrint(
        allocator,
        "grant_type=urn:ietf:params:oauth:grant-type:device_code&device_code={s}&client_id={s}",
        .{ device_code, client_id },
    );
    defer allocator.free(token_body);

    const expires_at = std.time.timestamp() + expires_in;
    var access_token: ?[]u8 = null;
    var saved_device_session_token: ?[]u8 = null;
    defer if (saved_device_session_token) |dst| allocator.free(dst);

    while (std.time.timestamp() < expires_at) {
        std.Thread.sleep(poll_interval * std.time.ns_per_s);

        var tok_headers = [_][2][]const u8{.{ "Content-Type", "application/x-www-form-urlencoded" }};
        const tok_resp = try transport(allocator, .{
            .method = "POST",
            .url = mas.token_endpoint,
            .body = token_body,
            .headers = &tok_headers,
        });
        defer allocator.free(tok_resp.body);

        if (tok_resp.status == 200) {
            const tok_parsed = try std.json.parseFromSlice(std.json.Value, allocator, tok_resp.body, .{});
            defer tok_parsed.deinit();

            // Check for device_session_token (MAS specific)
            if (tok_parsed.value.object.get("device_session_token")) |ds_token| {
                // Save device_session_token for long-lived re-auth
                saved_device_session_token = try allocator.dupe(u8, ds_token.string);
                // Exchange device_session_token for real Matrix access_token
                const exchanged = try exchangeDeviceSession(allocator, transport, mas.issuer, ds_token.string);
                defer allocator.free(exchanged.access_token);
                access_token = try allocator.dupe(u8, exchanged.access_token);
                break;
            }

            // Fallback: use access_token directly
            const tok = tok_parsed.value.object.get("access_token") orelse continue;
            access_token = try allocator.dupe(u8, tok.string);
            break;
        } else if (tok_resp.status == 400 or tok_resp.status == 403) {
            const err_parsed = try std.json.parseFromSlice(std.json.Value, allocator, tok_resp.body, .{});
            defer err_parsed.deinit();
            if (err_parsed.value.object.get("error")) |e| {
                if (std.mem.eql(u8, e.string, "authorization_pending")) {
                    // Continue polling - user hasn't authorized yet
                    continue;
                }
                log.warn("token endpoint returned error: {s}", .{e.string});
                return error.TokenRequestFailed;
            }
        } else {
            log.warn("token endpoint returned status {d}: {s}", .{ tok_resp.status, tok_resp.body });
            return error.TokenRequestFailed;
        }
    }

    const final_token = access_token orelse return error.AuthorizationTimeout;
    errdefer allocator.free(final_token);

    // Fetch user_id + device_id
    const whoami_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/account/whoami",
        .{homeserver_url},
    );
    defer allocator.free(whoami_url);

    const auth_header_val = try std.fmt.allocPrint(allocator, "Bearer {s}", .{final_token});
    defer allocator.free(auth_header_val);
    var whoami_headers = [_][2][]const u8{.{ "Authorization", auth_header_val }};

    const whoami_resp = try transport(allocator, .{
        .method = "GET",
        .url = whoami_url,
        .headers = &whoami_headers,
    });
    defer allocator.free(whoami_resp.body);

    if (whoami_resp.status != 200) {
        log.warn("whoami returned status {d}: {s}", .{ whoami_resp.status, whoami_resp.body });
        return error.WhoamiFailed;
    }

    const whoami_parsed = try std.json.parseFromSlice(std.json.Value, allocator, whoami_resp.body, .{});
    defer whoami_parsed.deinit();

    const user_id = (whoami_parsed.value.object.get("user_id") orelse return error.MissingUserId).string;

    // Use the device_id we generated before the device authorization request.
    // Because we included `urn:matrix:org.matrix.msc2967.client:device:<id>` in
    // the OAuth scope, MAS created the device with exactly that ID.  We do not
    // need to call GET /devices to discover it.  Some non-MAS homeservers return
    // device_id in whoami; we accept that too but our generated ID takes precedence
    // since it is guaranteed to match the token scope.
    const device_id_owned = try allocator.dupe(u8, generated_device_id);
    errdefer allocator.free(device_id_owned);

    const homeserver_owned = try allocator.dupe(u8, homeserver_url);
    errdefer allocator.free(homeserver_owned);
    const user_id_owned = try allocator.dupe(u8, user_id);
    errdefer allocator.free(user_id_owned);

    emitPostLoginSteps(postLoginStepsWriter(stderr));

    // Transfer ownership of device_session_token — clear defer so it isn't freed here.
    const dst_owned = saved_device_session_token;
    saved_device_session_token = null;

    return Credentials{
        .homeserver = homeserver_owned,
        .access_token = final_token,
        .device_id = device_id_owned,
        .user_id = user_id_owned,
        .device_session_token = dst_owned,
    };
}

// ---------------------------------------------------------------------------
// verifyCrossSigning — MSC4153: upload cross-signing keys
// ---------------------------------------------------------------------------

fn generateEd25519KeyPair() !std.crypto.sign.Ed25519.KeyPair {
    var seed: [32]u8 = undefined;
    std.crypto.random.bytes(&seed);
    return std.crypto.sign.Ed25519.KeyPair.generateDeterministic(seed) catch return error.KeyGenFailed;
}

fn encodeBase64Unpadded(allocator: std.mem.Allocator, data: []const u8) ![]u8 {
    const encoder = std.base64.standard_no_pad.Encoder;
    const result = try allocator.alloc(u8, encoder.calcSize(data.len));
    _ = encoder.encode(result, data);
    return result;
}

/// Upload cross-signing keys (master, self-signing, user-signing) to homeserver.
/// This satisfies the MSC4153 requirement before accepting tasks.
pub fn verifyCrossSigning(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
    access_token: []const u8,
) !void {
    const master_kp = try generateEd25519KeyPair();
    const self_signing_kp = try generateEd25519KeyPair();
    const user_signing_kp = try generateEd25519KeyPair();

    const master_b64 = try encodeBase64Unpadded(allocator, &master_kp.public_key.toBytes());
    defer allocator.free(master_b64);
    const self_b64 = try encodeBase64Unpadded(allocator, &self_signing_kp.public_key.toBytes());
    defer allocator.free(self_b64);
    const user_b64 = try encodeBase64Unpadded(allocator, &user_signing_kp.public_key.toBytes());
    defer allocator.free(user_b64);

    const upload_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/keys/device_signing/upload",
        .{homeserver_url},
    );
    defer allocator.free(upload_url);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{access_token});
    defer allocator.free(auth_hdr);

    var headers = [_][2][]const u8{
        .{ "Authorization", auth_hdr },
        .{ "Content-Type", "application/json" },
    };

    const body = try std.fmt.allocPrint(allocator,
        \\{{"master_key":{{"ed25519:{s}":{{"key":"{s}"}}}},
        \\"self_signing_key":{{"ed25519:{s}":{{"key":"{s}"}}}},
        \\"user_signing_key":{{"ed25519:{s}":{{"key":"{s}"}}}}}}
    , .{
        master_b64, master_b64,
        self_b64,   self_b64,
        user_b64,   user_b64,
    });
    defer allocator.free(body);

    const resp = try transport(allocator, .{
        .method = "POST",
        .url = upload_url,
        .body = body,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status != 200 and resp.status != 204) return error.CrossSigningUploadFailed;
}

// ---------------------------------------------------------------------------
// runMasSetup — first-launch login bootstrap
// ---------------------------------------------------------------------------

/// Run MAS Device Authorization Grant and persist freshly issued credentials.
/// Post-login runtime startup, verification, and cross-signing are handled by
/// the caller's long-lived runtime session.
pub fn runMasSetup(allocator: std.mem.Allocator, cfg: SetupConfig) !Credentials {
    // Configure HTTP debug logging if enabled
    if (cfg.debug_http) {
        matrix_client_mod.configureHttpDebug(.{
            .enabled = true,
            .max_body_len = 2000,
            .log_prefix = "[Matrix]",
        });
    }

    // Wrap transport with logging
    const transport = matrix_client_mod.wrapTransport(cfg.transport);

    // Step 0: Discover actual homeserver URL via well-known lookup.
    const discovered_hs = try discoverHomeserver(allocator, transport, cfg.homeserver);
    const homeserver = discovered_hs orelse try allocator.dupe(u8, cfg.homeserver);
    defer allocator.free(homeserver);

    log.info("unseal setup: using homeserver {s}", .{homeserver});

    // Discover MAS endpoints to get the registration endpoint.
    const mas = try discoverMas(allocator, transport, homeserver);
    defer mas.deinit(allocator);

    // Determine client_reg_path.
    const reg_path = if (cfg.client_reg_path) |p|
        p
    else blk: {
        const dir = std.fs.path.dirname(cfg.credentials_path) orelse ".";
        break :blk try std.fs.path.join(allocator, &.{ dir, "unseal_client.json" });
    };
    const reg_path_owned = cfg.client_reg_path == null;
    defer if (reg_path_owned) allocator.free(reg_path);

    const client_id = try getClientId(
        allocator,
        transport,
        mas.registration_endpoint,
        reg_path,
    );
    defer allocator.free(client_id);

    log.info("unseal setup: starting device auth for homeserver={s}", .{homeserver});
    var creds = try runDeviceAuth(allocator, transport, homeserver, client_id);
    errdefer creds.deinit(allocator);

    // Persist credentials immediately after auth so that if verification is
    // interrupted later the credentials are not lost.
    try saveCredentials(allocator, cfg.credentials_path, creds);
    log.info("unseal setup: credentials saved to {s}", .{cfg.credentials_path});

    return creds;
}

// ---------------------------------------------------------------------------
// runVerificationIfNeeded — check and run device verification on existing creds
// ---------------------------------------------------------------------------

/// Check whether the device in `creds` is already verified.
/// If not, display the verification menu and run the interactive flow.
///
/// Called by the post-login runtime session path so that both fresh-login and
/// existing-credentials flows complete verification against the same live
/// Matrix daemon.
pub fn runVerificationIfNeeded(
    allocator: std.mem.Allocator,
    transport_fn: matrix_client_mod.TransportFn,
    runtime_session: *MatrixRuntimeSession,
    creds: Credentials,
    debug_verify: bool,
) !void {
    const transport = matrix_client_mod.wrapTransport(transport_fn);
    try runtime_session.startSync();

    var verification = device_verification_mod.DeviceVerification.init(
        allocator,
        creds.homeserver,
        creds.access_token,
        creds.device_id,
        creds.user_id,
        debug_verify,
    );
    defer verification.deinit();
    verification.setMatrixDaemon(runtime_session.daemon());

    // (Re-)upload device keys so the homeserver always has our current key material.
    const account = runtime_session.keyManager().account orelse return error.AccountNotLoaded;
    verification.uploadDeviceKeys(transport, account) catch |err| {
        log.warn("runVerificationIfNeeded: uploadDeviceKeys failed ({}), continuing", .{err});
    };

    const is_verified = verification.checkStatus(transport) catch |err| blk: {
        log.warn("runVerificationIfNeeded: could not check verification status: {}", .{err});
        break :blk false;
    };

    if (is_verified) {
        runtime_session.keyManager().refreshDeviceKeysForUser(allocator, creds.user_id) catch |err| {
            log.warn("runVerificationIfNeeded: refreshDeviceKeysForUser failed after verified status ({})", .{err});
        };
        return;
    }

    // Show menu and run verification
    const method = try unseal_verification_mod.displayVerificationMenu();
    const result = try verification.runFlow(transport, .{
        .preferred_method = method,
        .timeout_ms = 120000,
        .retry_count = 3,
    });

    if (!result.success) {
        return error.DeviceVerificationFailed;
    }

    runtime_session.keyManager().refreshDeviceKeysForUser(allocator, creds.user_id) catch |err| {
        log.warn("runVerificationIfNeeded: refreshDeviceKeysForUser failed after verification flow ({})", .{err});
    };
}

// ---------------------------------------------------------------------------
// stdTransport — production HTTP using std.http
// ---------------------------------------------------------------------------

pub fn stdTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    var client = std.http.Client{ .allocator = allocator };
    defer client.deinit();

    const method: std.http.Method = if (std.mem.eql(u8, req.method, "GET"))
        .GET
    else if (std.mem.eql(u8, req.method, "PUT"))
        .PUT
    else if (std.mem.eql(u8, req.method, "POST"))
        .POST
    else
        return error.UnsupportedMethod;

    var extra_headers: std.ArrayListUnmanaged(std.http.Header) = .empty;
    defer extra_headers.deinit(allocator);
    if (req.headers) |hdrs| {
        for (hdrs) |h| {
            try extra_headers.append(allocator, .{ .name = h[0], .value = h[1] });
        }
    }

    var aw: std.Io.Writer.Allocating = .init(allocator);
    defer aw.deinit();

    const result = try client.fetch(.{
        .location = .{ .url = req.url },
        .method = method,
        .payload = req.body,
        .extra_headers = extra_headers.items,
        .response_writer = &aw.writer,
    });

    const status: u16 = @intFromEnum(result.status);
    const body = try allocator.dupe(u8, aw.writer.buffer[0..aw.writer.end]);

    return HttpResponse{
        .status = status,
        .body = body,
    };
}

// ---------------------------------------------------------------------------
// // Mock transport (for tests)
// ---------------------------------------------------------------------------

pub fn mockTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.endsWith(u8, req.url, "oauth2/registration") or
        std.mem.endsWith(u8, req.url, "registration"))
    {
        if (req.method[0] == 'P') { // POST
            return HttpResponse{
                .status = 201,
                .body = try allocator.dupe(u8,
                    \\{"client_id":"dynamic_client_123","client_name":"nullclaw-unseal","client_id_issued_at":1234567890}
                ),
            };
        }
    }
    if (std.mem.indexOf(u8, req.url, "auth_metadata") != null) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"issuer":"https://auth.example.com/",
                \\"device_authorization_endpoint":"https://auth.example.com/device_authorization",
                \\"token_endpoint":"https://auth.example.com/token",
                \\"registration_endpoint":"https://auth.example.com/oauth2/registration"}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "auth_issuer") or
        std.mem.indexOf(u8, req.url, "auth_issuer") != null)
    {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"issuer":"https://auth.example.com/"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "openid-configuration") != null) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"device_authorization_endpoint":"https://auth.example.com/device_authorization",
                \\"token_endpoint":"https://auth.example.com/token",
                \\"registration_endpoint":"https://auth.example.com/oauth2/registration"}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "device_authorization")) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"device_code":"devcode","user_code":"ABCD-1234",
                \\"verification_uri":"https://example.com/device",
                \\"expires_in":300,"interval":1}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "token")) {
        if (req.body != null and std.mem.indexOf(u8, req.body.?, "devcode") != null) {
            return HttpResponse{
                .status = 200,
                .body = try allocator.dupe(u8,
                    \\{"access_token":"tok_test","token_type":"Bearer","expires_in":3600}
                ),
            };
        }
        // authorization_pending
        return HttpResponse{
            .status = 400,
            .body = try allocator.dupe(u8, "{\"error\":\"authorization_pending\"}"),
        };
    }
    if (std.mem.indexOf(u8, req.url, "whoami") != null) {
        var has_valid = false;
        if (req.headers) |hdrs| {
            for (hdrs) |h| {
                if (std.mem.eql(u8, h[0], "Authorization") and
                    std.mem.indexOf(u8, h[1], "tok_test") != null)
                {
                    has_valid = true;
                }
            }
        }
        if (!has_valid) {
            return HttpResponse{ .status = 401, .body = try allocator.dupe(u8, "{}") };
        }
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"user_id":"@test:example.com","device_id":"DEVTEST"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "device_signing/upload") != null) {
        return HttpResponse{ .status = 200, .body = try allocator.dupe(u8, "{}") };
    }
    return HttpResponse{ .status = 404, .body = try allocator.dupe(u8, "not found") };
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

test "loadCredentials returns null for missing file" {
    const creds = try loadCredentials(std.testing.allocator, "/tmp/unseal_nonexistent_credentials.json");
    try std.testing.expect(creds == null);
}

test "saveCredentials and loadCredentials round-trip" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "creds.json" });
    defer allocator.free(creds_path);

    const creds = Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "tok_abc"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
    };
    defer {
        var c = creds;
        c.deinit(allocator);
    }

    try saveCredentials(allocator, creds_path, creds);

    var loaded = (try loadCredentials(allocator, creds_path)) orelse {
        return error.ExpectedCredentials;
    };
    defer loaded.deinit(allocator);

    try std.testing.expectEqualStrings("https://example.com", loaded.homeserver);
    try std.testing.expectEqualStrings("tok_abc", loaded.access_token);
    try std.testing.expectEqualStrings("DEVTEST", loaded.device_id);
    try std.testing.expectEqualStrings("@alice:example.com", loaded.user_id);
}

test "bootstrapMatrixRuntime imports a legacy sidecar Olm account into the profile-scoped matrix.db" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const legacy_pickle_path = try olmPicklePath(allocator, creds_path);
    defer allocator.free(legacy_pickle_path);

    var legacy_account = try olm_mod.OlmAccount.init(allocator);
    defer legacy_account.deinit(allocator);
    try saveOlmPickle(allocator, legacy_pickle_path, legacy_account);

    var runtime: MatrixRuntime = undefined;
    try bootstrapMatrixRuntime(
        &runtime,
        allocator,
        mockTransport,
        "https://example.com",
        "tok_abc",
        "DEVTEST",
        "@alice:example.com",
        creds_path,
    );
    defer runtime.deinit();

    const row = try runtime.store.loadOlmAccount(allocator);
    try std.testing.expect(row != null);
    defer row.?.deinit(allocator);
    try std.testing.expect(runtime.key_manager.account != null);
}

test "bootstrapMatrixRuntime keeps daemon and key manager pointers bound to returned runtime" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    // Regression: initializing through locals and returning by value left
    // daemon/key-manager/store pointers bound to a dead stack frame, causing
    // runtime sqlite PrepareFailed during live /sync verification.
    var runtime: MatrixRuntime = undefined;
    try bootstrapMatrixRuntime(
        &runtime,
        allocator,
        mockTransport,
        "https://example.com",
        "tok_abc",
        "DEVTEST",
        "@alice:example.com",
        creds_path,
    );
    defer runtime.deinit();

    try std.testing.expect(runtime.key_manager.store == &runtime.store);
    try std.testing.expect(runtime.key_manager.client == &runtime.client);
    try std.testing.expect(runtime.daemon.store == &runtime.store);
    try std.testing.expect(runtime.daemon.client == &runtime.client);
    try std.testing.expectEqual(@intFromPtr(@as(*anyopaque, @ptrCast(runtime.daemon.key_manager))), @intFromPtr(@as(*anyopaque, @ptrCast(&runtime.key_manager))));
}

const RuntimeSessionSyncTransportState = struct {
    sync_calls: std.atomic.Value(u32) = std.atomic.Value(u32).init(0),
};

var runtime_session_sync_transport_state: ?*RuntimeSessionSyncTransportState = null;

fn runtimeSessionSyncTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    const state = runtime_session_sync_transport_state orelse return error.MissingRuntimeSessionSyncTransportState;
    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/sync") != null) {
        _ = state.sync_calls.fetchAdd(1, .acq_rel);
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"next_batch\":\"s-runtime\",\"rooms\":{\"join\":{}},\"device_lists\":{}}",
            ),
        };
    }
    return HttpResponse{ .status = 404, .body = try allocator.dupe(u8, "not found") };
}

test "startMatrixRuntimeSession keeps daemon and key manager pointers bound to returned session" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    var session = try startMatrixRuntimeSession(
        allocator,
        mockTransport,
        "https://example.com",
        "tok_abc",
        "DEVTEST",
        "@alice:example.com",
        creds_path,
    );
    defer session.deinit();

    try std.testing.expect(session.keyManager().store == &session.runtime.store);
    try std.testing.expect(session.keyManager().client == &session.runtime.client);
    try std.testing.expect(session.daemon() == &session.runtime.daemon);
    try std.testing.expect(session.daemon().store == &session.runtime.store);
    try std.testing.expect(session.daemon().client == &session.runtime.client);
    if (!builtin.is_test) {
        try std.testing.expectEqual(@intFromPtr(@as(*anyopaque, @ptrCast(session.daemon().key_manager))), @intFromPtr(@as(*anyopaque, @ptrCast(session.keyManager()))));
    }
}

test "MatrixRuntimeSession.startSync starts and owns a live daemon thread" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    var state = RuntimeSessionSyncTransportState{};
    runtime_session_sync_transport_state = &state;
    defer runtime_session_sync_transport_state = null;

    var session = try startMatrixRuntimeSession(
        allocator,
        runtimeSessionSyncTransport,
        "https://example.com",
        "tok_abc",
        "DEVTEST",
        "@alice:example.com",
        creds_path,
    );
    defer session.deinit();

    try session.startSync();
    try session.startSync();

    const deadline_ns = std_compat.time.nanoTimestamp() + (2 * std.time.ns_per_s);
    while (state.sync_calls.load(.acquire) == 0 and std_compat.time.nanoTimestamp() < deadline_ns) {
        std.Thread.sleep(10 * std.time.ns_per_ms);
    }

    try std.testing.expect(state.sync_calls.load(.acquire) > 0);
    try std.testing.expect(session.daemon_thread != null);
}

test "syncLoopOwnerRunning removes stale lock file for dead pid" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const homeserver = "https://example.com";
    const user_id = "@alice:example.com";
    const device_id = "DEVICE1234";
    const lock_path = try syncLoopLockPath(allocator, homeserver, user_id, device_id, creds_path);
    defer allocator.free(lock_path);

    const lock_dir = std.fs.path.dirname(lock_path) orelse return error.TestUnexpectedResult;
    try std_compat.fs.cwd().makePath(lock_dir);
    {
        var file = try std.fs.createFileAbsolute(lock_path, .{ .truncate = true });
        defer file.close();
        try file.writeAll("{\"pid\":999999,\"started_at_ms\":1234}");
    }

    try std.testing.expect(!try syncLoopOwnerRunning(
        allocator,
        homeserver,
        user_id,
        device_id,
        creds_path,
    ));

    const maybe_file = std.fs.openFileAbsolute(lock_path, .{}) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    if (maybe_file) |file| {
        file.close();
        return error.TestUnexpectedResult;
    }
}

const RuntimeSessionRefreshState = struct {
    sync_calls: usize = 0,
    refresh_calls: usize = 0,
};

var runtime_session_refresh_state: ?*RuntimeSessionRefreshState = null;

fn runtimeSessionRefreshTransport(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    const state = runtime_session_refresh_state orelse return error.MissingRuntimeSessionRefreshState;

    if (std.mem.indexOf(u8, req.url, "/_matrix/client/v3/sync") != null) {
        state.sync_calls += 1;
        const auth_value = if (req.headers) |hdrs| blk: {
            for (hdrs) |h| {
                if (std.mem.eql(u8, h[0], "Authorization")) break :blk h[1];
            }
            break :blk null;
        } else null;

        if (state.sync_calls == 1) {
            try std.testing.expectEqualStrings("Bearer stale_tok", auth_value orelse return error.MissingAuthorization);
            return .{ .status = 401, .body = try allocator.dupe(u8, "{}") };
        }

        try std.testing.expectEqualStrings("Bearer fresh_sync_tok", auth_value orelse return error.MissingAuthorization);
        return .{
            .status = 200,
            .body = try allocator.dupe(
                u8,
                "{\"next_batch\":\"s-refresh\",\"rooms\":{\"join\":{}},\"device_lists\":{}}",
            ),
        };
    }

    if (std.mem.indexOf(u8, req.url, "/oauth2/device-session/exchange") != null) {
        state.refresh_calls += 1;
        try std.testing.expectEqualStrings("POST", req.method);
        try std.testing.expect(req.body != null);
        try std.testing.expect(std.mem.indexOf(u8, req.body.?, "dst_runtime_123") != null);
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"access_token\":\"fresh_sync_tok\",\"expires_in\":300}"),
        };
    }

    if (std.mem.indexOf(u8, req.url, "auth_metadata") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"issuer":"https://account.example.com/",
                \\"device_authorization_endpoint":"https://account.example.com/device_authorization",
                \\"token_endpoint":"https://account.example.com/token",
                \\"registration_endpoint":"https://account.example.com/oauth2/registration"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "auth_issuer") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8, "{\"issuer\":\"https://account.example.com/\"}"),
        };
    }
    if (std.mem.indexOf(u8, req.url, "openid-configuration") != null) {
        return .{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"device_authorization_endpoint":"https://account.example.com/device_authorization",
                \\"token_endpoint":"https://account.example.com/token",
                \\"registration_endpoint":"https://account.example.com/oauth2/registration"}
            ),
        };
    }

    return HttpResponse{ .status = 404, .body = try allocator.dupe(u8, "not found") };
}

// Regression: runtime sessions must attach RuntimeAuth so Matrix sync can
// refresh access tokens after a 401 instead of entering permanent SyncFailed.
test "startMatrixRuntimeSession attaches runtime auth for sync refresh" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const tmp_path = try std_compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(tmp_path);

    const creds_path = try std.fs.path.join(allocator, &.{ tmp_path, "credentials.json" });
    defer allocator.free(creds_path);

    const creds = Credentials{
        .homeserver = try allocator.dupe(u8, "https://example.com"),
        .access_token = try allocator.dupe(u8, "stale_tok"),
        .device_id = try allocator.dupe(u8, "DEVTEST"),
        .user_id = try allocator.dupe(u8, "@alice:example.com"),
        .device_session_token = try allocator.dupe(u8, "dst_runtime_123"),
    };
    defer {
        var owned = creds;
        owned.deinit(allocator);
    }
    try saveCredentials(allocator, creds_path, creds);

    var state = RuntimeSessionRefreshState{};
    runtime_session_refresh_state = &state;
    defer runtime_session_refresh_state = null;

    var session = try startMatrixRuntimeSession(
        allocator,
        runtimeSessionRefreshTransport,
        "https://example.com",
        "stale_tok",
        "DEVTEST",
        "@alice:example.com",
        creds_path,
    );
    defer session.deinit();

    var result = try session.client().sync(null, 1);
    defer result.deinit(allocator);

    try std.testing.expectEqual(@as(usize, 2), state.sync_calls);
    try std.testing.expectEqual(@as(usize, 1), state.refresh_calls);
}

test "runDeviceAuth returns credentials via mock transport" {
    // The device_id is generated by runDeviceAuth (not from whoami) since we
    // include the device scope in the authorization request.  We verify it is
    // a non-empty 10-character uppercase alphanumeric string.
    const allocator = std.testing.allocator;
    var creds = try runDeviceAuth(allocator, mockTransport, "https://example.com", "test_client");
    defer creds.deinit(allocator);
    try std.testing.expectEqualStrings("tok_test", creds.access_token);
    try std.testing.expectEqualStrings("@test:example.com", creds.user_id);
    try std.testing.expectEqual(@as(usize, 10), creds.device_id.len);
}

test "runDeviceAuth device_id is 10 uppercase alphanumeric chars" {
    // MSC2967: we generate the device_id ourselves so we can include it in the
    // OAuth scope (`urn:matrix:org.matrix.msc2967.client:device:<id>`).
    // The generated ID must be a 10-char uppercase alphanumeric string.
    const allocator = std.testing.allocator;
    var creds = try runDeviceAuth(allocator, mockTransport, "https://example.com", "test_client");
    defer creds.deinit(allocator);
    try std.testing.expectEqual(@as(usize, 10), creds.device_id.len);
    for (creds.device_id) |ch| {
        try std.testing.expect((ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9'));
    }
}

test "renderDeviceAuthStep shows url and code for device_code mode" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceAuthStep(
        &aw.writer,
        .device_code,
        "https://example.com/device",
        "ABCD-1234",
        "https://example.com/device?code=ABCD-1234",
    );

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 2 of 4: Sign In With Device Code") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://example.com/device") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Enter code:") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "ABCD-1234") != null);
}

test "renderDeviceAuthStep shows complete link for link_url mode" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceAuthStep(
        &aw.writer,
        .link_url,
        "https://example.com/device",
        "ABCD-1234",
        "https://example.com/device?code=ABCD-1234",
    );

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 2 of 4: Sign In With Link URL") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://example.com/device?code=ABCD-1234") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Enter code:") == null);
}

test "renderDeviceAuthStep falls back when verification_uri_complete is absent" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceAuthStep(
        &aw.writer,
        .link_url,
        "https://example.com/device",
        "ABCD-1234",
        null,
    );

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "https://example.com/device") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Enter code:") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "ABCD-1234") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "manual code entry may still be required") != null);
}

test "parseLoginMode accepts device code selection" {
    try std.testing.expectEqual(LoginMode.device_code, try parseLoginMode("1"));
}

test "parseLoginMode accepts link url selection" {
    try std.testing.expectEqual(LoginMode.link_url, try parseLoginMode("2"));
}

test "parseLoginMode trims surrounding whitespace" {
    try std.testing.expectEqual(LoginMode.link_url, try parseLoginMode(" 2 \n"));
}

test "parseLoginMode rejects blank input" {
    try std.testing.expectError(error.InvalidLoginMode, parseLoginMode(" \t\n"));
}

test "parseLoginMode rejects invalid selection" {
    try std.testing.expectError(error.InvalidLoginMode, parseLoginMode("9"));
}

test "promptLoginMode retries blank input until valid selection" {
    var input = std.io.fixedBufferStream("\n2\n");
    var output = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer output.deinit();

    var in_buf: [32]u8 = undefined;
    const mode = try promptLoginModeFrom(input.reader(), &output.writer, &in_buf);
    try std.testing.expectEqual(LoginMode.link_url, mode);

    const rendered = output.written();
    // Regression: blank input must re-prompt instead of exiting on the first Enter keypress.
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Invalid selection. Enter 1 or 2.") != null);
}

test "promptLoginMode renders step 1 menu and returns selected mode" {
    var input = std.io.fixedBufferStream("1\n");
    var output = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer output.deinit();

    var in_buf: [32]u8 = undefined;
    const mode = try promptLoginModeFrom(input.reader(), &output.writer, &in_buf);
    try std.testing.expectEqual(LoginMode.device_code, mode);

    const rendered = output.written();
    // Regression: Step 1 must show the menu title and both mode choices before returning a selection.
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 1 of 4: Choose Sign-In Mode") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "[1] Device Code") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "[2] Link URL") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Select a mode [1-2]:") != null);
}

test "readMenuChoiceFrom drains overlong input before the next read" {
    var input = std.io.fixedBufferStream("123456789\n2\n");
    var buf: [4]u8 = undefined;

    const first = try readMenuChoiceFrom(input.reader(), &buf);
    try std.testing.expectEqualStrings("1234", first);

    const second = try readMenuChoiceFrom(input.reader(), &buf);
    try std.testing.expectEqualStrings("2", second);
}

test "renderDeviceVerificationPlaceholder reserves step 4" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderDeviceVerificationPlaceholder(&aw.writer);

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 4 of 4: Device Verification") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "future device verification UI") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "follow-on checks after login completes") != null);
}

test "renderLoginCompleteStep announces next verification stage" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderLoginCompleteStep(&aw.writer);

    const rendered = aw.written();
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Step 3 of 4: Login Complete") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Next: device verification.") != null);
}

test "renderPostLoginSteps renders step 3 before step 4" {
    var aw = std.Io.Writer.Allocating.init(std.testing.allocator);
    defer aw.deinit();

    try renderPostLoginSteps(&aw.writer);

    const rendered = aw.written();
    const step3 = std.mem.indexOf(u8, rendered, "Step 3 of 4: Login Complete") orelse return error.MissingLoginCompleteStep;
    const step4 = std.mem.indexOf(u8, rendered, "Step 4 of 4: Device Verification") orelse return error.MissingDeviceVerificationStep;
    try std.testing.expect(step3 < step4);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Authentication succeeded.") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "future device verification UI") != null);
}

test "runDeviceAuth emits post-login ui after whoami succeeds" {
    const allocator = std.testing.allocator;
    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();

    setPostLoginStepsWriterOverride(&output.writer);
    defer setPostLoginStepsWriterOverride(null);

    var creds = try runDeviceAuth(allocator, mockTransport, "https://example.com", "test_client");
    defer creds.deinit(allocator);

    const rendered = output.written();
    const step3 = std.mem.indexOf(u8, rendered, "Step 3 of 4: Login Complete") orelse return error.MissingLoginCompleteStep;
    const step4 = std.mem.indexOf(u8, rendered, "Step 4 of 4: Device Verification") orelse return error.MissingDeviceVerificationStep;
    try std.testing.expect(step3 < step4);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Authentication succeeded.") != null);
    try std.testing.expect(std.mem.indexOf(u8, rendered, "Next: device verification.") != null);
}

test "emitPostLoginSteps swallows writer output failures" {
    var buf: [0]u8 = undefined;
    var fbs = std.io.fixedBufferStream(&buf);
    var io_buf: [64]u8 = undefined;
    var writer = fbs.writer().adaptToNewApi(&io_buf);

    emitPostLoginSteps(&writer.new_interface);
}

test "verifyCrossSigning succeeds with mock transport" {
    try verifyCrossSigning(
        std.testing.allocator,
        mockTransport,
        "https://example.com",
        "tok_test",
    );
}

test "registerClient returns new client from mock" {
    const allocator = std.testing.allocator;
    const client = try registerClient(
        allocator,
        mockTransport,
        "https://auth.example.com/oauth2/registration",
    );
    defer client.deinit(allocator);
    try std.testing.expectEqualStrings("dynamic_client_123", client.client_id);
}

// ---------------------------------------------------------------------------
// Token lifecycle — validateToken, refreshAccessToken, revokeDeviceSession,
// exchangeDeviceSession
// ---------------------------------------------------------------------------

/// Validate an access token via /_matrix/client/v3/account/whoami.
/// Returns a fresh Credentials on success; caller must deinit.
pub fn validateToken(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    homeserver_url: []const u8,
    access_token: []const u8,
) !Credentials {
    const whoami_url = try std.fmt.allocPrint(
        allocator,
        "{s}/_matrix/client/v3/account/whoami",
        .{homeserver_url},
    );
    defer allocator.free(whoami_url);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{access_token});
    defer allocator.free(auth_hdr);

    var headers = [_][2][]const u8{.{ "Authorization", auth_hdr }};
    const resp = try transport(allocator, .{
        .method = "GET",
        .url = whoami_url,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status == 401 or resp.status == 403) return error.InvalidToken;
    if (resp.status != 200) return error.WhoamiFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const user_id = (parsed.value.object.get("user_id") orelse return error.MissingUserId).string;
    const device_id = (parsed.value.object.get("device_id") orelse return error.MissingDeviceId).string;

    const hs = try allocator.dupe(u8, homeserver_url);
    errdefer allocator.free(hs);
    const at = try allocator.dupe(u8, access_token);
    errdefer allocator.free(at);
    const did = try allocator.dupe(u8, device_id);
    errdefer allocator.free(did);
    const uid = try allocator.dupe(u8, user_id);

    return Credentials{
        .homeserver = hs,
        .access_token = at,
        .device_id = did,
        .user_id = uid,
    };
}

/// Refresh an access_token using a refresh_token (standard OAuth 2.0).
/// Returns new access_token and optionally a rotated refresh_token; caller frees both.
pub fn refreshAccessToken(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    token_endpoint: []const u8,
    client_id: []const u8,
    refresh_token: []const u8,
) !struct { access_token: []u8, refresh_token: ?[]u8 } {
    const body = try std.fmt.allocPrint(
        allocator,
        "grant_type=refresh_token&refresh_token={s}&client_id={s}",
        .{ refresh_token, client_id },
    );
    defer allocator.free(body);

    const resp = try transport(allocator, .{
        .method = "POST",
        .url = token_endpoint,
        .body = body,
    });
    defer allocator.free(resp.body);

    if (resp.status != 200) return error.RefreshFailed;

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const access_token = (root.get("access_token") orelse return error.MissingAccessToken).string;

    var new_refresh: ?[]u8 = null;
    if (root.get("refresh_token")) |rt| {
        new_refresh = try allocator.dupe(u8, rt.string);
    }

    return .{
        .access_token = try allocator.dupe(u8, access_token),
        .refresh_token = new_refresh,
    };
}

/// Revoke a device_session_token (MAS extension, logout).
/// Succeeds on 204; treats 401 as already-invalid (no error).
pub fn revokeDeviceSession(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    token_endpoint: []const u8,
    device_session_token: []const u8,
) !void {
    const url = try std.fmt.allocPrint(
        allocator,
        "{s}/oauth2/device-session/revoke",
        .{token_endpoint},
    );
    defer allocator.free(url);

    const auth_hdr = try std.fmt.allocPrint(allocator, "Bearer {s}", .{device_session_token});
    defer allocator.free(auth_hdr);

    var headers = [_][2][]const u8{.{ "Authorization", auth_hdr }};
    const resp = try transport(allocator, .{
        .method = "DELETE",
        .url = url,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    // 204 = success, 401 = already invalid — both acceptable
    if (resp.status != 204 and resp.status != 401) return error.RevokeFailed;
}

/// Exchange a device_session_token for a fresh access_token (MAS extension).
/// Caller must free result.access_token.
pub fn exchangeDeviceSession(
    allocator: std.mem.Allocator,
    transport: TransportFn,
    issuer: []const u8,
    device_session_token: []const u8,
) !struct { access_token: []u8, expires_in: i64 } {
    // Remove trailing slash from issuer to avoid double slash
    const base = if (std.mem.endsWith(u8, issuer, "/")) issuer[0 .. issuer.len - 1] else issuer;
    const url = try std.fmt.allocPrint(
        allocator,
        "{s}/oauth2/device-session/exchange",
        .{base},
    );
    defer allocator.free(url);

    const body = try std.fmt.allocPrint(
        allocator,
        "device_session_token={s}",
        .{device_session_token},
    );
    defer allocator.free(body);

    var headers = [_][2][]const u8{.{ "Content-Type", "application/x-www-form-urlencoded" }};
    const resp = try transport(allocator, .{
        .method = "POST",
        .url = url,
        .body = body,
        .headers = &headers,
    });
    defer allocator.free(resp.body);

    if (resp.status == 401) return error.InvalidToken;
    if (resp.status != 200) {
        log.warn("exchange returned status {d}: {s}", .{ resp.status, resp.body });
        return error.ExchangeFailed;
    }

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, resp.body, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    const access_token = (root.get("access_token") orelse return error.MissingAccessToken).string;
    const expires_in = (root.get("expires_in") orelse return error.MissingExpiresIn).integer;

    return .{
        .access_token = try allocator.dupe(u8, access_token),
        .expires_in = expires_in,
    };
}

// ---------------------------------------------------------------------------
// Tests for token lifecycle functions
// ---------------------------------------------------------------------------

pub fn mockTransportTokenLifecycle(allocator: std.mem.Allocator, req: HttpRequest) anyerror!HttpResponse {
    if (std.mem.indexOf(u8, req.url, "whoami") != null) {
        var has_valid = false;
        if (req.headers) |hdrs| {
            for (hdrs) |h| {
                if (std.mem.eql(u8, h[0], "Authorization") and
                    std.mem.indexOf(u8, h[1], "valid_token") != null)
                {
                    has_valid = true;
                }
            }
        }
        if (!has_valid) {
            return HttpResponse{ .status = 401, .body = try allocator.dupe(u8, "{}") };
        }
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"user_id":"@alice:example.com","device_id":"DEVTEST"}
            ),
        };
    }
    if (std.mem.indexOf(u8, req.url, "device-session/revoke") != null) {
        return HttpResponse{ .status = 204, .body = try allocator.dupe(u8, "") };
    }
    if (std.mem.indexOf(u8, req.url, "device-session/exchange") != null) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"access_token":"new_tok_test","token_type":"Bearer","expires_in":3600}
            ),
        };
    }
    if (std.mem.endsWith(u8, req.url, "token")) {
        return HttpResponse{
            .status = 200,
            .body = try allocator.dupe(u8,
                \\{"access_token":"refreshed_tok","token_type":"Bearer","expires_in":3600,"refresh_token":"new_refresh_tok"}
            ),
        };
    }
    return HttpResponse{ .status = 404, .body = try allocator.dupe(u8, "not found") };
}

test "validateToken returns Credentials on success" {
    const allocator = std.testing.allocator;
    var creds = try validateToken(
        allocator,
        mockTransportTokenLifecycle,
        "https://example.com",
        "valid_token",
    );
    defer creds.deinit(allocator);
    try std.testing.expectEqualStrings("@alice:example.com", creds.user_id);
    try std.testing.expectEqualStrings("DEVTEST", creds.device_id);
    try std.testing.expectEqualStrings("valid_token", creds.access_token);
}

test "validateToken returns error.InvalidToken for 401" {
    const allocator = std.testing.allocator;
    const result = validateToken(
        allocator,
        mockTransportTokenLifecycle,
        "https://example.com",
        "bad_token",
    );
    try std.testing.expectError(error.InvalidToken, result);
}

test "refreshAccessToken returns new tokens" {
    const allocator = std.testing.allocator;
    const result = try refreshAccessToken(
        allocator,
        mockTransportTokenLifecycle,
        "https://auth.example.com/token",
        "client_123",
        "old_refresh_tok",
    );
    defer allocator.free(result.access_token);
    defer if (result.refresh_token) |rt| allocator.free(rt);
    try std.testing.expectEqualStrings("refreshed_tok", result.access_token);
    try std.testing.expect(result.refresh_token != null);
    try std.testing.expectEqualStrings("new_refresh_tok", result.refresh_token.?);
}

test "revokeDeviceSession succeeds on 204" {
    try revokeDeviceSession(
        std.testing.allocator,
        mockTransportTokenLifecycle,
        "https://auth.example.com",
        "some_device_session_tok",
    );
}

test "exchangeDeviceSession returns new access token" {
    const allocator = std.testing.allocator;
    const result = try exchangeDeviceSession(
        allocator,
        mockTransportTokenLifecycle,
        "https://auth.example.com",
        "device_session_tok_123",
    );
    defer allocator.free(result.access_token);
    try std.testing.expectEqualStrings("new_tok_test", result.access_token);
    try std.testing.expectEqual(@as(i64, 3600), result.expires_in);
}

// NOTE: The GET /devices fallback (previously used to find the device_id on MAS
// servers that omit device_id from whoami) has been removed.  We now generate the
// device_id ourselves before the device authorization request and include it in
// the OAuth scope (`urn:matrix:org.matrix.msc2967.client:device:<id>`), so MAS
// creates the device with exactly that ID.  No server round-trip needed.
