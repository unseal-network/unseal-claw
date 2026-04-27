const std = @import("std");
const compat = @import("compat");

const unseal_test_exports = @import("unseal_test_exports");
const read_mod = unseal_test_exports.runtime_read;
const store_mod = unseal_test_exports.matrix_store;

test "Matrix read runtime helpers integration against SQLite store" {
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const path = try compat.fs.Dir.wrap(tmp.dir).realpathAlloc(allocator, ".");
    defer allocator.free(path);
    const db_path = try std.fs.path.join(allocator, &.{ path, "matrix.db" });
    defer allocator.free(db_path);

    {
        var store = try store_mod.MatrixStore.open(allocator, db_path);
        defer store.close();

        try store.recordProfileScope("https://example.com", "@alice:example.com", "DEVTEST");
        try store.upsertRoom("!alpha:hs", "Alpha", "m.megolm.v1.aes-sha2");
        try store.upsertRoomMember("!alpha:hs", "@alice:hs", "join", "Alice");
        try store.insertRoomEvent(
            "$ev1",
            "!alpha:hs",
            "@alice:hs",
            "m.room.encrypted",
            "{\"ciphertext\":\"encrypted\"}",
            "{\"body\":\"hello\",\"msgtype\":\"m.text\"}",
            100,
        );
        try store.recordSuccessfulSyncAt("s1", 1_000);
    }

    var reopened = try store_mod.MatrixStore.open(allocator, db_path);
    defer reopened.close();

    const rooms = try read_mod.listJoinedRooms(&reopened, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("Alpha", rooms[0].name.?);
    try std.testing.expectEqualStrings("m.megolm.v1.aes-sha2", rooms[0].encryption_algorithm.?);

    const members = try read_mod.listRoomMembers(&reopened, allocator, "!alpha:hs");
    defer {
        for (members) |*member| member.deinit(allocator);
        allocator.free(members);
    }
    try std.testing.expectEqual(@as(usize, 1), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice", members[0].display_name.?);

    const history = try read_mod.readNormalizedRoomHistory(&reopened, allocator, "!alpha:hs", 10);
    defer {
        for (history) |*event| event.deinit(allocator);
        allocator.free(history);
    }
    try std.testing.expectEqual(@as(usize, 1), history.len);
    try std.testing.expectEqualStrings("hello", history[0].body.?);
    try std.testing.expect(history[0].is_decrypted);
    try std.testing.expect(history[0].is_encrypted);

    const sync_status = try read_mod.readSyncStatus(&reopened, allocator, 1_500);
    defer sync_status.deinit(allocator);
    try std.testing.expectEqualStrings("s1", sync_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 1_000), sync_status.last_successful_sync_at_ms.?);
    try std.testing.expectEqual(@as(i64, 500), sync_status.freshness_age_ms.?);

    const health_snapshot = try reopened.loadSyncHealth(allocator);
    defer health_snapshot.deinit(allocator);
    const last_success_at = health_snapshot.last_success_at orelse return error.ExpectedSuccessTimestamp;

    const runtime_status = try read_mod.readRuntimeStatus(&reopened, allocator, last_success_at);
    defer runtime_status.deinit(allocator);
    try std.testing.expectEqual(read_mod.MatrixRuntimeReadinessState.ready, runtime_status.readiness.state);
    try std.testing.expectEqual(read_mod.MatrixRuntimeHealthState.healthy, runtime_status.readiness.health.state);
}
