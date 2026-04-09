//! Matrix /sync parser and owned result types.

const std = @import("std");
const client_mod = @import("client.zig");

pub const ToDeviceEvent = client_mod.ToDeviceEvent;
pub const OtkCounts = client_mod.OtkCounts;
pub const StateEvent = client_mod.StateEvent;
pub const TimelineEvent = client_mod.TimelineEvent;
pub const JoinedRoom = client_mod.JoinedRoom;
pub const InvitedRoom = client_mod.InvitedRoom;
pub const LeftRoom = client_mod.LeftRoom;
pub const SyncResult = client_mod.SyncResult;
pub const FullSyncResult = client_mod.SyncResult;

pub fn parseFullSyncResponse(allocator: std.mem.Allocator, body: []const u8) !FullSyncResult {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, body, .{});
    defer parsed.deinit();

    const root = try expectObjectValue(parsed.value);
    const next_batch = try allocator.dupe(
        u8,
        try expectStringValue(root.get("next_batch") orelse return error.MissingNextBatch),
    );
    errdefer allocator.free(next_batch);

    var events: std.ArrayListUnmanaged(ToDeviceEvent) = .empty;
    errdefer {
        for (events.items) |event| {
            allocator.free(event.event_type);
            allocator.free(event.sender);
            allocator.free(event.content_json);
        }
        events.deinit(allocator);
    }
    if (root.get("to_device")) |to_device| {
        const to_device_obj = try expectObjectValue(to_device);
        if (to_device_obj.get("events")) |events_val| {
            const event_items = try expectArrayValue(events_val);
            for (event_items.items) |event| {
                const event_obj = try expectObjectValue(event);
                const event_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(event_type);
                const sender = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("sender") orelse return error.MissingSender),
                );
                errdefer allocator.free(sender);
                const content = event_obj.get("content") orelse return error.MissingContent;
                const content_json = try std.json.Stringify.valueAlloc(allocator, content, .{});
                errdefer allocator.free(content_json);
                try events.append(allocator, .{
                    .event_type = event_type,
                    .sender = sender,
                    .content_json = content_json,
                });
            }
        }
    }

    var joined_rooms: std.ArrayListUnmanaged(JoinedRoom) = .empty;
    errdefer {
        for (joined_rooms.items) |*room| room.deinit(allocator);
        joined_rooms.deinit(allocator);
    }
    var invited_rooms: std.ArrayListUnmanaged(InvitedRoom) = .empty;
    errdefer {
        for (invited_rooms.items) |*room| room.deinit(allocator);
        invited_rooms.deinit(allocator);
    }
    var left_rooms: std.ArrayListUnmanaged(LeftRoom) = .empty;
    errdefer {
        for (left_rooms.items) |*room| room.deinit(allocator);
        left_rooms.deinit(allocator);
    }
    if (root.get("rooms")) |rooms_val| {
        const rooms_obj = try expectObjectValue(rooms_val);
        if (rooms_obj.get("join")) |join_val| {
            const joined_obj = try expectObjectValue(join_val);
            var iterator = joined_obj.iterator();
            while (iterator.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = try expectObjectValue(entry.value_ptr.*);
                const owned_timeline = try parseRoomTimelineEvents(allocator, room_obj);
                errdefer freeTimelineEvents(allocator, owned_timeline);
                const owned_state = try parseRoomStateEvents(allocator, room_obj, "state");
                errdefer freeStateEvents(allocator, owned_state);

                try joined_rooms.append(allocator, .{
                    .room_id = room_id,
                    .timeline = owned_timeline,
                    .state = owned_state,
                });
            }
        }
        if (rooms_obj.get("invite")) |invite_val| {
            const invited_obj = try expectObjectValue(invite_val);
            var iterator = invited_obj.iterator();
            while (iterator.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = try expectObjectValue(entry.value_ptr.*);
                const owned_state = try parseRoomStateEvents(allocator, room_obj, "invite_state");
                errdefer freeStateEvents(allocator, owned_state);

                try invited_rooms.append(allocator, .{
                    .room_id = room_id,
                    .state = owned_state,
                });
            }
        }
        if (rooms_obj.get("leave")) |leave_val| {
            const left_obj = try expectObjectValue(leave_val);
            var iterator = left_obj.iterator();
            while (iterator.next()) |entry| {
                const room_id = try allocator.dupe(u8, entry.key_ptr.*);
                errdefer allocator.free(room_id);
                const room_obj = try expectObjectValue(entry.value_ptr.*);
                const owned_timeline = try parseRoomTimelineEvents(allocator, room_obj);
                errdefer freeTimelineEvents(allocator, owned_timeline);
                const owned_state = try parseRoomStateEvents(allocator, room_obj, "state");
                errdefer freeStateEvents(allocator, owned_state);

                try left_rooms.append(allocator, .{
                    .room_id = room_id,
                    .timeline = owned_timeline,
                    .state = owned_state,
                });
            }
        }
    }

    var device_lists_changed: std.ArrayListUnmanaged([]u8) = .empty;
    errdefer {
        for (device_lists_changed.items) |user_id| allocator.free(user_id);
        device_lists_changed.deinit(allocator);
    }
    if (root.get("device_lists")) |device_lists_val| {
        const device_lists_obj = try expectObjectValue(device_lists_val);
        if (device_lists_obj.get("changed")) |changed_val| {
            const changed_items = try expectArrayValue(changed_val);
            for (changed_items.items) |user_id| {
                const owned_user_id = try allocator.dupe(u8, try expectStringValue(user_id));
                errdefer allocator.free(owned_user_id);
                try device_lists_changed.append(allocator, owned_user_id);
            }
        }
    }

    var otk_counts: ?OtkCounts = null;
    if (root.get("device_one_time_keys_count")) |otk_counts_val| {
        const counts_obj = try expectObjectValue(otk_counts_val);
        var counts = OtkCounts{};
        if (counts_obj.get("curve25519")) |value| counts.curve25519 = try expectNonNegativeU32(value);
        if (counts_obj.get("signed_curve25519")) |value| counts.signed_curve25519 = try expectNonNegativeU32(value);
        otk_counts = counts;
    }

    const owned_events = try events.toOwnedSlice(allocator);
    errdefer freeToDeviceEvents(allocator, owned_events);

    const owned_joined_rooms = try joined_rooms.toOwnedSlice(allocator);
    errdefer freeJoinedRooms(allocator, owned_joined_rooms);

    const owned_invited_rooms = try invited_rooms.toOwnedSlice(allocator);
    errdefer freeInvitedRooms(allocator, owned_invited_rooms);

    const owned_left_rooms = try left_rooms.toOwnedSlice(allocator);
    errdefer freeJoinedRooms(allocator, owned_left_rooms);

    const owned_device_lists_changed = try device_lists_changed.toOwnedSlice(allocator);
    errdefer freeOwnedStrings(allocator, owned_device_lists_changed);

    return .{
        .next_batch = next_batch,
        .to_device_events = owned_events,
        .joined_rooms = owned_joined_rooms,
        .invited_rooms = owned_invited_rooms,
        .left_rooms = owned_left_rooms,
        .device_lists_changed = owned_device_lists_changed,
        .otk_counts = otk_counts,
    };
}

pub fn parseSyncResponse(allocator: std.mem.Allocator, body: []const u8) !FullSyncResult {
    return parseFullSyncResponse(allocator, body);
}

fn expectObjectValue(value: std.json.Value) !std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => error.ExpectedJsonObject,
    };
}

fn expectArrayValue(value: std.json.Value) !std.json.Array {
    return switch (value) {
        .array => |array| array,
        else => error.ExpectedJsonArray,
    };
}

fn expectStringValue(value: std.json.Value) ![]const u8 {
    return switch (value) {
        .string => |string| string,
        else => error.ExpectedJsonString,
    };
}

fn expectIntegerValue(value: std.json.Value) !i64 {
    return switch (value) {
        .integer => |integer| integer,
        else => error.ExpectedJsonInteger,
    };
}

fn expectNonNegativeU32(value: std.json.Value) !u32 {
    const integer = try expectIntegerValue(value);
    if (integer < 0) return error.ExpectedNonNegativeJsonInteger;
    return std.math.cast(u32, integer) orelse return error.ExpectedNonNegativeJsonInteger;
}

fn parseRoomTimelineEvents(
    allocator: std.mem.Allocator,
    room_obj: std.json.ObjectMap,
) ![]TimelineEvent {
    var timeline: std.ArrayListUnmanaged(TimelineEvent) = .empty;
    errdefer {
        for (timeline.items) |*event| event.deinit(allocator);
        timeline.deinit(allocator);
    }

    if (room_obj.get("timeline")) |timeline_val| {
        const timeline_obj = try expectObjectValue(timeline_val);
        if (timeline_obj.get("events")) |timeline_events_val| {
            const timeline_events = try expectArrayValue(timeline_events_val);
            for (timeline_events.items) |event| {
                const event_obj = try expectObjectValue(event);
                const event_id = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("event_id") orelse return error.MissingEventId),
                );
                errdefer allocator.free(event_id);
                const sender = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("sender") orelse return error.MissingSender),
                );
                errdefer allocator.free(sender);
                const event_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(event_type);
                const content_json = if (event_obj.get("content")) |content|
                    try std.json.Stringify.valueAlloc(allocator, content, .{})
                else
                    try allocator.dupe(u8, "{}");
                errdefer allocator.free(content_json);
                const origin_server_ts: i64 = if (event_obj.get("origin_server_ts")) |timestamp|
                    try expectIntegerValue(timestamp)
                else
                    0;
                try timeline.append(allocator, .{
                    .event_id = event_id,
                    .sender = sender,
                    .event_type = event_type,
                    .content_json = content_json,
                    .origin_server_ts = origin_server_ts,
                });
            }
        }
    }

    return try timeline.toOwnedSlice(allocator);
}

fn parseRoomStateEvents(
    allocator: std.mem.Allocator,
    room_obj: std.json.ObjectMap,
    state_field: []const u8,
) ![]StateEvent {
    var state: std.ArrayListUnmanaged(StateEvent) = .empty;
    errdefer {
        for (state.items) |*event| event.deinit(allocator);
        state.deinit(allocator);
    }

    if (room_obj.get(state_field)) |state_val| {
        const state_obj = try expectObjectValue(state_val);
        if (state_obj.get("events")) |state_events_val| {
            const state_events = try expectArrayValue(state_events_val);
            for (state_events.items) |event| {
                const event_obj = try expectObjectValue(event);
                const event_type = try allocator.dupe(
                    u8,
                    try expectStringValue(event_obj.get("type") orelse return error.MissingType),
                );
                errdefer allocator.free(event_type);
                const state_key = try allocator.dupe(
                    u8,
                    if (event_obj.get("state_key")) |value| try expectStringValue(value) else "",
                );
                errdefer allocator.free(state_key);
                const content_json = if (event_obj.get("content")) |content|
                    try std.json.Stringify.valueAlloc(allocator, content, .{})
                else
                    try allocator.dupe(u8, "{}");
                errdefer allocator.free(content_json);
                try state.append(allocator, .{
                    .event_type = event_type,
                    .state_key = state_key,
                    .content_json = content_json,
                });
            }
        }
    }

    return try state.toOwnedSlice(allocator);
}

fn freeToDeviceEvents(allocator: std.mem.Allocator, events: []ToDeviceEvent) void {
    for (events) |event| {
        allocator.free(event.event_type);
        allocator.free(event.sender);
        allocator.free(event.content_json);
    }
    allocator.free(events);
}

fn freeTimelineEvents(allocator: std.mem.Allocator, events: []TimelineEvent) void {
    for (events) |*event| event.deinit(allocator);
    allocator.free(events);
}

fn freeStateEvents(allocator: std.mem.Allocator, events: []StateEvent) void {
    for (events) |*event| event.deinit(allocator);
    allocator.free(events);
}

fn freeJoinedRooms(allocator: std.mem.Allocator, rooms: []JoinedRoom) void {
    for (rooms) |*room| room.deinit(allocator);
    allocator.free(rooms);
}

fn freeInvitedRooms(allocator: std.mem.Allocator, rooms: []InvitedRoom) void {
    for (rooms) |*room| room.deinit(allocator);
    allocator.free(rooms);
}

fn freeOwnedStrings(allocator: std.mem.Allocator, items: [][]u8) void {
    for (items) |item| allocator.free(item);
    allocator.free(items);
}

fn parseSyncResponseAllocationTest(allocator: std.mem.Allocator) !void {
    const body =
        \\{"next_batch":"s-alloc",
        \\ "to_device":{"events":[
        \\   {"type":"m.test","sender":"@alice:hs","content":{"k":"v"}}
        \\ ]},
        \\ "rooms":{"join":{"!r:hs":{
        \\   "timeline":{"events":[
        \\     {"event_id":"$e1","type":"m.room.message","sender":"@alice:hs","content":{"body":"hi"},"origin_server_ts":1}
        \\   ]},
        \\   "state":{"events":[
        \\     {"type":"m.room.member","state_key":"@alice:hs","content":{"membership":"join"}}
        \\   ]}},"invite":{"!i:hs":{
        \\   "invite_state":{"events":[
        \\     {"type":"m.room.member","state_key":"@bob:hs","content":{"membership":"invite"}}
        \\   ]}}},"leave":{"!l:hs":{
        \\   "timeline":{"events":[
        \\     {"event_id":"$e2","type":"m.room.member","sender":"@alice:hs","state_key":"@alice:hs","content":{"membership":"leave"},"origin_server_ts":2}
        \\   ]},
        \\   "state":{"events":[
        \\     {"type":"m.room.member","state_key":"@alice:hs","content":{"membership":"leave"}}
        \\   ]}}}},
        \\ "device_lists":{"changed":["@bob:hs"]},
        \\ "device_one_time_keys_count":{"signed_curve25519":1}}
    ;
    const result = try parseSyncResponse(allocator, body);
    defer result.deinit(allocator);
}

test "sync.parseSyncResponse parses joined, invited, and left room sections" {
    const body =
        \\{"next_batch":"s2","to_device":{"events":[
        \\  {"type":"x.unseal.task","sender":"@agent:example.com","content":{"task_id":"task-001","capability":"shell"}}
        \\]},"rooms":{"join":{"!r:hs":{
        \\  "timeline":{"events":[
        \\    {"event_id":"$e1","type":"m.room.message","sender":"@a:hs","content":{"msgtype":"m.text","body":"hi"},"origin_server_ts":1000}
        \\  ]},
        \\  "state":{"events":[
        \\    {"type":"m.room.member","state_key":"@a:hs","content":{"membership":"join"}}
        \\  ]}}}},"device_lists":{"changed":["@b:hs"]},
        \\  "device_one_time_keys_count":{"signed_curve25519":3}}
    ;

    const result = try parseSyncResponse(std.testing.allocator, body);
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("s2", result.next_batch);
    try std.testing.expectEqual(@as(usize, 1), result.to_device_events.len);
    try std.testing.expectEqualStrings("x.unseal.task", result.to_device_events[0].event_type);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqualStrings("!r:hs", result.joined_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].timeline.len);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].state.len);
    try std.testing.expectEqual(@as(usize, 1), result.invited_rooms.len);
    try std.testing.expectEqualStrings("!i:hs", result.invited_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.invited_rooms[0].state.len);
    try std.testing.expectEqual(@as(usize, 1), result.left_rooms.len);
    try std.testing.expectEqualStrings("!l:hs", result.left_rooms[0].room_id);
    try std.testing.expectEqual(@as(usize, 1), result.left_rooms[0].timeline.len);
    try std.testing.expectEqual(@as(usize, 1), result.device_lists_changed.len);
    try std.testing.expectEqualStrings("@b:hs", result.device_lists_changed[0]);
    try std.testing.expect(result.otk_counts != null);
    try std.testing.expectEqual(@as(?u32, 3), result.otk_counts.?.signed_curve25519);
}

test "sync.parseSyncResponse returns explicit error for malformed next_batch" {
    try std.testing.expectError(
        error.ExpectedJsonString,
        parseSyncResponse(std.testing.allocator, "{\"next_batch\":123,\"rooms\":{\"join\":{}},\"device_lists\":{}}"),
    );
}

test "sync.parseSyncResponse returns explicit error for negative OTK count" {
    try std.testing.expectError(
        error.ExpectedNonNegativeJsonInteger,
        parseSyncResponse(
            std.testing.allocator,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}},\"device_lists\":{},\"device_one_time_keys_count\":{\"curve25519\":-1}}",
        ),
    );
}

test "sync.parseSyncResponse returns explicit error for malformed device_lists changed element" {
    try std.testing.expectError(
        error.ExpectedJsonString,
        parseSyncResponse(std.testing.allocator, "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}},\"device_lists\":{\"changed\":[123]}}"),
    );
}

test "sync.parseSyncResponse returns explicit error for malformed timeline event shape" {
    try std.testing.expectError(
        error.ExpectedJsonObject,
        parseSyncResponse(
            std.testing.allocator,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{\"!r:hs\":{\"timeline\":{\"events\":[123]}}}},\"device_lists\":{}}",
        ),
    );
}

test "sync.parseSyncResponse returns explicit error for malformed to_device event shape" {
    try std.testing.expectError(
        error.ExpectedJsonObject,
        parseSyncResponse(
            std.testing.allocator,
            "{\"next_batch\":\"s1\",\"to_device\":{\"events\":[123]},\"rooms\":{\"join\":{}},\"device_lists\":{}}",
        ),
    );
}

test "sync.parseSyncResponse returns explicit error for malformed state event shape" {
    try std.testing.expectError(
        error.ExpectedJsonObject,
        parseSyncResponse(
            std.testing.allocator,
            "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{\"!r:hs\":{\"state\":{\"events\":[123]}}}},\"device_lists\":{}}",
        ),
    );
}

test "sync.parseSyncResponse frees staged ownership on out-of-memory" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseSyncResponseAllocationTest, .{});
}

test "sync.parseFullSyncResponse handles empty sync without rooms" {
    const result = try parseFullSyncResponse(
        std.testing.allocator,
        "{\"next_batch\":\"s-empty\",\"device_lists\":{}}",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("s-empty", result.next_batch);
    try std.testing.expectEqual(@as(usize, 0), result.to_device_events.len);
    try std.testing.expectEqual(@as(usize, 0), result.joined_rooms.len);
    try std.testing.expectEqual(@as(usize, 0), result.invited_rooms.len);
    try std.testing.expectEqual(@as(usize, 0), result.left_rooms.len);
    try std.testing.expectEqual(@as(usize, 0), result.device_lists_changed.len);
    try std.testing.expect(result.otk_counts == null);
}

test "sync.parseSyncResponse compatibility alias matches FullSyncResult export" {
    const result: SyncResult = try parseSyncResponse(
        std.testing.allocator,
        "{\"next_batch\":\"s-alias\",\"device_lists\":{}}",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("s-alias", result.next_batch);
    try std.testing.expectEqual(@as(usize, 0), result.joined_rooms.len);
}

test "sync.parseFullSyncResponse preserves m.room.encryption state event content" {
    const result = try parseFullSyncResponse(
        std.testing.allocator,
        "{\"next_batch\":\"s-enc\",\"rooms\":{\"join\":{\"!r:hs\":{\"state\":{\"events\":[{\"type\":\"m.room.encryption\",\"state_key\":\"\",\"content\":{\"algorithm\":\"m.megolm.v1.aes-sha2\"}}]}}}},\"device_lists\":{}}",
    );
    defer result.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms.len);
    try std.testing.expectEqual(@as(usize, 1), result.joined_rooms[0].state.len);
    try std.testing.expectEqualStrings("m.room.encryption", result.joined_rooms[0].state[0].event_type);
    try std.testing.expect(std.mem.indexOf(u8, result.joined_rooms[0].state[0].content_json, "\"algorithm\":\"m.megolm.v1.aes-sha2\"") != null);
}
