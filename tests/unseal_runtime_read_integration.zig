const std = @import("std");

const runtime_read_mod = @import("unseal_runtime_read");
const store_mod = @import("unseal_runtime_matrix_store");

test "Matrix read runtime helpers normalize SQLite-backed room state" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(base_path);
    const db_path = try std.fs.path.join(allocator, &.{ base_path, "matrix.db" });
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
            "{\"body\":\"raw\",\"msgtype\":\"m.notice\"}",
            "{\"body\":\"hello\",\"msgtype\":\"m.text\"}",
            100,
        );
        try store.setSyncTokenAt("s-integration", 1_000);
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const rooms = try runtime_read_mod.listJoinedRooms(&reopened, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("Alpha", rooms[0].name.?);
    try std.testing.expectEqualStrings("m.megolm.v1.aes-sha2", rooms[0].encryption_algorithm.?);

    const members = try runtime_read_mod.listRoomMembers(&reopened, allocator, "!alpha:hs");
    defer {
        for (members) |*member| member.deinit(allocator);
        allocator.free(members);
    }
    try std.testing.expectEqual(@as(usize, 1), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice", members[0].display_name.?);

    const events = try runtime_read_mod.readNormalizedRoomHistory(&reopened, allocator, "!alpha:hs", 10);
    defer {
        for (events) |*event| event.deinit(allocator);
        allocator.free(events);
    }
    try std.testing.expectEqual(@as(usize, 1), events.len);
    try std.testing.expectEqualStrings("$ev1", events[0].event_id);
    try std.testing.expectEqualStrings("@alice:hs", events[0].sender);
    try std.testing.expectEqualStrings("{\"body\":\"hello\",\"msgtype\":\"m.text\"}", events[0].decrypted_json.?);
    try std.testing.expectEqualStrings("hello", events[0].body.?);
    try std.testing.expectEqualStrings("m.text", events[0].msgtype.?);
}

test "Matrix read runtime helpers read SQLite-backed runtime status" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const base_path = try tmp.dir.realpathAlloc(allocator, ".");
    defer allocator.free(base_path);
    const db_path = try std.fs.path.join(allocator, &.{ base_path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();
        try store.setSyncTokenAt("s-status", 1_000);
        try store.recordSyncFailure("TestError", "syncOnce: TestError");
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const status = try runtime_read_mod.readRuntimeStatusAt(&reopened, allocator, 1_500);
    defer status.deinit(allocator);

    try std.testing.expectEqualStrings("s-status", status.sync_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 500), status.sync_status.freshness_age_ms.?);
    try std.testing.expectEqual(runtime_read_mod.MatrixRuntimeReadinessState.degraded, status.readiness.state);
    try std.testing.expectEqual(runtime_read_mod.MatrixRuntimeHealthState.degraded, status.readiness.health.state);
    try std.testing.expectEqualStrings("TestError", status.readiness.health.failure_error_name.?);
    try std.testing.expectEqualStrings("syncOnce: TestError", status.readiness.health.failure_error_message.?);
}
