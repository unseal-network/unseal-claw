const std = @import("std");

const store_mod = @import("../matrix/store.zig");

pub const MatrixRuntimeHealthState = enum {
    unknown,
    healthy,
    degraded,
};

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

pub fn readMatrixRuntimeHealth(
    store: *store_mod.MatrixStore,
    allocator: std.mem.Allocator,
) !MatrixRuntimeHealth {
    const snapshot = try store.loadSyncHealth(allocator);
    return .{
        .state = if (snapshot.consecutive_failures > 0 or snapshot.last_failure_at != null)
            .degraded
        else if (snapshot.last_success_at != null)
            .healthy
        else
            .unknown,
        .last_sync_success_at = snapshot.last_success_at,
        .last_sync_failure_at = snapshot.last_failure_at,
        .consecutive_sync_failures = snapshot.consecutive_failures,
        .failure_error_name = snapshot.failure_error_name,
        .failure_error_message = snapshot.failure_error_message,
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
