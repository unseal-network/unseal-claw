//! Matrix /sync compatibility wrapper.
//!
//! The full parser and owned result representation live in `client.zig`.
//! This module preserves the legacy sync entrypoints while delegating to the
//! shared parser so account-data handling exists in one place only.

const std = @import("std");
const client_mod = @import("client.zig");

pub const ToDeviceEvent = client_mod.ToDeviceEvent;
pub const OtkCounts = client_mod.OtkCounts;
pub const StateEvent = client_mod.StateEvent;
pub const TimelineEvent = client_mod.TimelineEvent;
pub const JoinedRoom = client_mod.JoinedRoom;
pub const InvitedRoom = client_mod.InvitedRoom;
pub const LeftRoom = client_mod.LeftRoom;
pub const AccountDataEvent = client_mod.AccountDataEvent;
pub const ReceiptEvent = client_mod.ReceiptEvent;
pub const SyncResult = client_mod.SyncResult;
pub const FullSyncResult = client_mod.SyncResult;

pub fn parseFullSyncResponse(allocator: std.mem.Allocator, body: []const u8) !FullSyncResult {
    return client_mod.parseSyncResponse(allocator, body);
}

pub fn parseSyncResponse(allocator: std.mem.Allocator, body: []const u8) !SyncResult {
    return client_mod.parseSyncResponse(allocator, body);
}

test "sync.parseSyncResponse delegates account data to client parser" {
    const result = try parseSyncResponse(
        std.testing.allocator,
        "{\"next_batch\":\"s2\",\"account_data\":{\"events\":[{\"type\":\"m.push_rules\",\"content\":{\"global\":{\"override\":[{\"rule_id\":\"mute\"}]}}}]},\"rooms\":{\"join\":{\"!r:hs\":{\"timeline\":{\"events\":[]},\"state\":{\"events\":[]},\"account_data\":{\"events\":[{\"type\":\"m.tag\",\"content\":{\"tags\":{\"work\":{\"order\":0.5}}}}]}}},\"invite\":{\"!i:hs\":{\"invite_state\":{\"events\":[]},\"account_data\":{\"events\":[{\"type\":\"m.tag\",\"content\":{\"tags\":{\"work\":{\"order\":0.25}}}}]}}},\"leave\":{\"!l:hs\":{\"timeline\":{\"events\":[]},\"state\":{\"events\":[]},\"account_data\":{\"events\":[{\"type\":\"m.tag\",\"content\":{\"tags\":{\"done\":{\"order\":1}}}}]}}}},\"device_lists\":{}}",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("s2", result.next_batch);
    try std.testing.expectEqual(@as(usize, 1), result.account_data.len);
    try std.testing.expectEqualStrings("m.push_rules", result.account_data[0].event_type);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].account_data.len);
    try std.testing.expectEqual(@as(usize, 1), result.invited_rooms.len);
    try std.testing.expectEqual(@as(usize, 1), result.invited_rooms[0].account_data.len);
    try std.testing.expectEqual(@as(usize, 1), result.left_rooms.len);
    try std.testing.expectEqual(@as(usize, 1), result.left_rooms[0].account_data.len);
}

test "sync.parseSyncResponse projects m.receipt ephemeral events" {
    const result = try parseSyncResponse(
        std.testing.allocator,
        "{\"next_batch\":\"s3\",\"rooms\":{\"join\":{\"!room:hs\":{\"timeline\":{\"events\":[]},\"state\":{\"events\":[]},\"ephemeral\":{\"events\":[{\"type\":\"m.receipt\",\"content\":{\"$event-1\":{\"m.read\":{\"@alice:hs\":{\"ts\":1234}},\"m.read.private\":{\"@bob:hs\":{\"ts\":5678}}},\"$event-2\":{\"m.read\":{\"@carol:hs\":{\"ts\":4321}}}}}]}}}},\"device_lists\":{}}",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("s3", result.next_batch);
    try std.testing.expectEqual(@as(usize, 3), result.receipt_events.len);
    try std.testing.expectEqualStrings("!room:hs", result.receipt_events[0].room_id);
    try std.testing.expectEqualStrings("$event-1", result.receipt_events[0].event_id);
    try std.testing.expectEqualStrings("@alice:hs", result.receipt_events[0].user_id);
    try std.testing.expectEqualStrings("m.read", result.receipt_events[0].receipt_type);
    try std.testing.expectEqual(@as(i64, 1234), result.receipt_events[0].receipt_ts.?);
    try std.testing.expectEqualStrings("m.read.private", result.receipt_events[1].receipt_type);
    try std.testing.expectEqualStrings("$event-2", result.receipt_events[2].event_id);
    try std.testing.expectEqualStrings("@carol:hs", result.receipt_events[2].user_id);
}

test "sync.parseFullSyncResponse preserves empty sync compatibility" {
    const result = try parseFullSyncResponse(
        std.testing.allocator,
        "{\"next_batch\":\"s-empty\",\"device_lists\":{}}",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("s-empty", result.next_batch);
    try std.testing.expectEqual(@as(usize, 0), result.account_data.len);
    try std.testing.expectEqual(@as(usize, 0), result.joined_rooms.len);
    try std.testing.expectEqual(@as(usize, 0), result.invited_rooms.len);
    try std.testing.expectEqual(@as(usize, 0), result.left_rooms.len);
}
