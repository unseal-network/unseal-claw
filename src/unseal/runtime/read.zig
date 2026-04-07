const std = @import("std");

const store_mod = @import("../matrix/store.zig");

pub const SyncStatus = struct {
    sync_token: ?[]u8,
    last_successful_sync_at_ms: ?i64,
    freshness_age_ms: ?i64,

    pub fn deinit(self: SyncStatus, allocator: std.mem.Allocator) void {
        if (self.sync_token) |token| allocator.free(token);
    }
};

pub const MatrixRuntimeHealthState = enum {
    unknown,
    healthy,
    degraded,
};

pub const MatrixRuntimeReadinessState = enum {
    not_ready,
    stale,
    degraded,
    ready,
};

pub const MatrixRuntimeFreshnessState = enum {
    unknown,
    fresh,
    stale,
};

/// A success older than this is considered stale for local guardrails.
pub const MAX_SYNC_SUCCESS_AGE_MS: i64 = 24 * 60 * 60 * std.time.ms_per_s;

pub const MatrixRuntimeHealth = struct {
    state: MatrixRuntimeHealthState,
    last_sync_success_at: ?i64,
    last_sync_failure_at: ?i64,
    consecutive_sync_failures: u32,
    failure_error_name: ?[]u8,
    failure_error_message: ?[]u8,

    pub fn deinit(self: MatrixRuntimeHealth, allocator: std.mem.Allocator) void {
        if (self.failure_error_name) |value| allocator.free(value);
        if (self.failure_error_message) |value| allocator.free(value);
    }
};

pub const MatrixRuntimeReadiness = struct {
    state: MatrixRuntimeReadinessState,
    freshness_state: MatrixRuntimeFreshnessState,
    health: MatrixRuntimeHealth,

    pub fn deinit(self: MatrixRuntimeReadiness, allocator: std.mem.Allocator) void {
        self.health.deinit(allocator);
    }
};

fn classifySyncFreshness(now_ms: i64, last_success_at: ?i64) MatrixRuntimeFreshnessState {
    return if (last_success_at) |last_success_ms| blk: {
        if (now_ms < last_success_ms) break :blk .unknown;
        if (now_ms - last_success_ms > MAX_SYNC_SUCCESS_AGE_MS) break :blk .stale;
        break :blk .fresh;
    } else .unknown;
}

fn classifySyncHealthState(now_ms: i64, snapshot: store_mod.SyncHealthSnapshot) MatrixRuntimeHealthState {
    if (snapshot.consecutive_failures > 0 or snapshot.last_failure_at != null) return .degraded;
    return if (snapshot.last_success_at) |last_success_ms| blk: {
        if (now_ms - last_success_ms > MAX_SYNC_SUCCESS_AGE_MS) break :blk .degraded;
        break :blk .healthy;
    } else .unknown;
}

pub fn listJoinedRooms(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
) ![]store_mod.RoomRow {
    return try store.getRooms(allocator);
}

pub fn listRoomMembers(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
    room_id: []const u8,
) ![]store_mod.RoomMemberRow {
    return try store.getRoomMembers(allocator, room_id);
}

pub fn readRecentRoomHistory(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]store_mod.StoredEvent {
    return try store.getRecentRoomEvents(allocator, room_id, limit);
}

pub fn readSyncStatus(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !SyncStatus {
    const persisted = try store.getSyncStatus(allocator);
    return .{
        .sync_token = persisted.sync_token,
        .last_successful_sync_at_ms = persisted.last_successful_sync_at_ms,
        .freshness_age_ms = if (persisted.last_successful_sync_at_ms) |last_sync_ms| blk: {
            break :blk if (now_ms >= last_sync_ms) now_ms - last_sync_ms else null;
        } else null,
    };
}

pub fn readMatrixRuntimeHealth(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
) !MatrixRuntimeHealth {
    return try readMatrixRuntimeHealthAt(store, allocator, std.time.milliTimestamp());
}

pub fn readMatrixRuntimeHealthAt(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !MatrixRuntimeHealth {
    const snapshot = try store.loadSyncHealth(allocator);
    const state = classifySyncHealthState(now_ms, snapshot);
    return .{
        .state = state,
        .last_sync_success_at = snapshot.last_success_at,
        .last_sync_failure_at = snapshot.last_failure_at,
        .consecutive_sync_failures = snapshot.consecutive_failures,
        .failure_error_name = snapshot.failure_error_name,
        .failure_error_message = snapshot.failure_error_message,
    };
}

pub fn readMatrixRuntimeReadiness(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
) !MatrixRuntimeReadiness {
    return try readMatrixRuntimeReadinessAt(store, allocator, std.time.milliTimestamp());
}

pub fn readMatrixRuntimeReadinessAt(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !MatrixRuntimeReadiness {
    const snapshot = try store.loadSyncHealth(allocator);
    const freshness_state = classifySyncFreshness(now_ms, snapshot.last_success_at);
    const health = MatrixRuntimeHealth{
        .state = classifySyncHealthState(now_ms, snapshot),
        .last_sync_success_at = snapshot.last_success_at,
        .last_sync_failure_at = snapshot.last_failure_at,
        .consecutive_sync_failures = snapshot.consecutive_failures,
        .failure_error_name = snapshot.failure_error_name,
        .failure_error_message = snapshot.failure_error_message,
    };

    const state: MatrixRuntimeReadinessState = switch (health.state) {
        .degraded => if (snapshot.consecutive_failures > 0 or snapshot.last_failure_at != null) .degraded else switch (freshness_state) {
            .stale => .stale,
            .fresh => .ready,
            .unknown => .not_ready,
        },
        .healthy => switch (freshness_state) {
            .fresh => .ready,
            .stale => .stale,
            .unknown => .not_ready,
        },
        .unknown => .not_ready,
    };

    return .{
        .state = state,
        .freshness_state = freshness_state,
        .health = health,
    };
}

test "Matrix read runtime helpers read persisted store state" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();

        try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
        try store.upsertRoomMember("!alpha:hs", "@alice:hs", "join", "Alice");
        try store.insertRoomEvent(
            "$ev1",
            "!alpha:hs",
            "@alice:hs",
            "m.room.message",
            "{\"body\":\"hello\"}",
            null,
            100,
        );
        try store.setSyncTokenAt("s1", 1_000);
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const rooms = try listJoinedRooms(&reopened, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("Alpha", rooms[0].name.?);
    try std.testing.expectEqualStrings("m.megolm.v1.aes-sha2", rooms[0].encryption_algorithm.?);

    const members = try listRoomMembers(&reopened, allocator, "!alpha:hs");
    defer {
        for (members) |*member| member.deinit(allocator);
        allocator.free(members);
    }
    try std.testing.expectEqual(@as(usize, 1), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice", members[0].display_name.?);

    const events = try readRecentRoomHistory(&reopened, allocator, "!alpha:hs", 10);
    defer {
        for (events) |*event| event.deinit(allocator);
        allocator.free(events);
    }
    try std.testing.expectEqual(@as(usize, 1), events.len);
    try std.testing.expectEqualStrings("$ev1", events[0].event_id);
    try std.testing.expectEqualStrings("@alice:hs", events[0].sender);
    try std.testing.expectEqualStrings("{\"body\":\"hello\"}", events[0].content_json);

    const initial_status = try readSyncStatus(&reopened, allocator, 1_500);
    defer initial_status.deinit(allocator);
    try std.testing.expectEqualStrings("s1", initial_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 1_000), initial_status.last_successful_sync_at_ms.?);
    try std.testing.expectEqual(@as(i64, 500), initial_status.freshness_age_ms.?);

    const skewed_status = try readSyncStatus(&reopened, allocator, 900);
    defer skewed_status.deinit(allocator);
    try std.testing.expectEqualStrings("s1", skewed_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 1_000), skewed_status.last_successful_sync_at_ms.?);
    try std.testing.expect(skewed_status.freshness_age_ms == null);

    try reopened.setSyncTokenAt("s2", 2_000);
    reopened.close();

    var reopened_again = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened_again.close();

    const advanced_status = try readSyncStatus(&reopened_again, allocator, 2_500);
    defer advanced_status.deinit(allocator);
    try std.testing.expectEqualStrings("s2", advanced_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 2_000), advanced_status.last_successful_sync_at_ms.?);
    try std.testing.expectEqual(@as(i64, 500), advanced_status.freshness_age_ms.?);
}

test "Matrix read runtime helpers expose persisted sync health" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.recordSyncFailure("TestError", "syncOnce: TestError");
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const degraded = try readMatrixRuntimeHealth(&reopened, allocator);
    defer degraded.deinit(allocator);
    try std.testing.expectEqual(MatrixRuntimeHealthState.degraded, degraded.state);
    try std.testing.expectEqual(@as(u32, 1), degraded.consecutive_sync_failures);
    try std.testing.expectEqualStrings("TestError", degraded.failure_error_name.?);
    try std.testing.expectEqualStrings("syncOnce: TestError", degraded.failure_error_message.?);
}

test "Matrix read runtime helpers treat stale successes as degraded" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.recordSyncSuccess();
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const snapshot = try reopened.loadSyncHealth(allocator);
    defer snapshot.deinit(allocator);
    const last_success_at = snapshot.last_success_at orelse return error.ExpectedSuccessTimestamp;
    const stale_now = last_success_at + MAX_SYNC_SUCCESS_AGE_MS + 1;

    const health = try readMatrixRuntimeHealthAt(&reopened, allocator, stale_now);
    defer health.deinit(allocator);
    try std.testing.expectEqual(MatrixRuntimeHealthState.degraded, health.state);
    try std.testing.expectEqual(last_success_at, health.last_sync_success_at.?);
}

test "Matrix readiness helpers mark fresh healthy state ready" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.recordSyncSuccess();
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const snapshot = try reopened.loadSyncHealth(allocator);
    defer snapshot.deinit(allocator);
    const last_success_at = snapshot.last_success_at orelse return error.ExpectedSuccessTimestamp;

    const readiness = try readMatrixRuntimeReadinessAt(&reopened, allocator, last_success_at);
    defer readiness.deinit(allocator);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.ready, readiness.state);
}

test "Matrix readiness helpers mark stale success stale" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.recordSyncSuccess();
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const snapshot = try reopened.loadSyncHealth(allocator);
    defer snapshot.deinit(allocator);
    const last_success_at = snapshot.last_success_at orelse return error.ExpectedSuccessTimestamp;
    const stale_now = last_success_at + MAX_SYNC_SUCCESS_AGE_MS + 1;

    const readiness = try readMatrixRuntimeReadinessAt(&reopened, allocator, stale_now);
    defer readiness.deinit(allocator);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.stale, readiness.state);
}

test "Matrix readiness helpers treat future success as not ready" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.recordSyncSuccess();
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const snapshot = try reopened.loadSyncHealth(allocator);
    defer snapshot.deinit(allocator);
    const last_success_at = snapshot.last_success_at orelse return error.ExpectedSuccessTimestamp;
    const future_now = last_success_at - 1;

    const readiness = try readMatrixRuntimeReadinessAt(&reopened, allocator, future_now);
    defer readiness.deinit(allocator);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.not_ready, readiness.state);
    try std.testing.expectEqual(MatrixRuntimeFreshnessState.unknown, readiness.freshness_state);
}

test "Matrix readiness helpers mark recent failures degraded" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.recordSyncFailure("TestError", "syncOnce: TestError");
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const readiness = try readMatrixRuntimeReadiness(&reopened, allocator);
    defer readiness.deinit(allocator);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.degraded, readiness.state);
    try std.testing.expectEqualStrings("TestError", readiness.health.failure_error_name.?);
}
