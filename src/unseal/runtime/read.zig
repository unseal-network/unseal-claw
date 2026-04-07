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
