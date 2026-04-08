const std = @import("std");

const store_mod = @import("../matrix/store.zig");
const ops_models_mod = @import("ops_models.zig");

pub const matrix_store = store_mod;

pub const SyncStatus = ops_models_mod.SyncStatus;
pub const MatrixRuntimeHealthState = ops_models_mod.MatrixRuntimeHealthState;
pub const MatrixRuntimeReadinessState = ops_models_mod.MatrixRuntimeReadinessState;
pub const MatrixRuntimeFreshnessState = ops_models_mod.MatrixRuntimeFreshnessState;

/// A success older than this is considered stale for local guardrails.
pub const MAX_SYNC_SUCCESS_AGE_MS: i64 = 24 * 60 * 60 * std.time.ms_per_s;
pub const MatrixRuntimeHealth = ops_models_mod.MatrixRuntimeHealth;
pub const MatrixRuntimeReadiness = ops_models_mod.MatrixRuntimeReadiness;
pub const RuntimeStatus = ops_models_mod.RuntimeStatus;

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

pub inline fn listJoinedRooms(
    store: anytype,
    allocator: std.mem.Allocator,
) ![]ops_models_mod.RoomSummary {
    const rooms = try store.getRooms(allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }

    var normalized: std.ArrayListUnmanaged(ops_models_mod.RoomSummary) = .empty;
    errdefer {
        for (normalized.items) |*room| room.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rooms) |room| {
        const normalized_room = try ops_models_mod.buildRoomSummary(allocator, .{
            .room_id = room.room_id,
            .name = room.name,
            .encryption_algorithm = room.encryption_algorithm,
        });
        try normalized.append(allocator, normalized_room);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn listRoomMembers(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
) ![]ops_models_mod.MemberSummary {
    const rows = try store.getRoomMembers(allocator, room_id);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    var normalized: std.ArrayListUnmanaged(ops_models_mod.MemberSummary) = .empty;
    errdefer {
        for (normalized.items) |*row| row.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rows) |row| {
        const normalized_row = try ops_models_mod.buildMemberSummary(allocator, .{
            .user_id = row.user_id,
            .membership = row.membership,
            .display_name = row.display_name,
        });
        try normalized.append(allocator, normalized_row);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn readRecentRoomHistory(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]store_mod.StoredEvent {
    return try store.getRecentRoomEvents(allocator, room_id, limit);
}

fn expectObjectValue(value: std.json.Value) !std.json.ObjectMap {
    return switch (value) {
        .object => |object| object,
        else => error.ExpectedJsonObject,
    };
}

fn expectStringValue(value: std.json.Value) ![]const u8 {
    return switch (value) {
        .string => |string| string,
        else => error.ExpectedJsonString,
    };
}

fn buildHistoryEventFromStoredEvent(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    event: store_mod.StoredEvent,
) !ops_models_mod.HistoryEvent {
    const normalized_content_json = event.decrypted_json orelse event.content_json;
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, normalized_content_json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            return try ops_models_mod.buildHistoryEvent(allocator, .{
                .room_id = room_id,
                .event_order = event.event_order,
                .event_id = event.event_id,
                .sender = event.sender,
                .event_type = event.event_type,
                .origin_server_ts = event.origin_server_ts,
                .body = null,
                .message_type = null,
                .is_encrypted = event.decrypted_json != null or std.mem.eql(u8, event.event_type, "m.room.encrypted"),
                .is_decrypted = event.decrypted_json != null,
                .raw_content_json = event.content_json,
                .normalized_content_json = normalized_content_json,
            });
        },
    };
    defer parsed.deinit();

    var body_value: ?[]const u8 = null;
    var message_type_value: ?[]const u8 = null;
    if (expectObjectValue(parsed.value)) |root| {
        if (root.get("body")) |body_json| {
            body_value = expectStringValue(body_json) catch null;
        }
        if (root.get("msgtype")) |msgtype_json| {
            message_type_value = expectStringValue(msgtype_json) catch null;
        }
    } else |_| {}

    return try ops_models_mod.buildHistoryEvent(allocator, .{
        .room_id = room_id,
        .event_order = event.event_order,
        .event_id = event.event_id,
        .sender = event.sender,
        .event_type = event.event_type,
        .origin_server_ts = event.origin_server_ts,
        .body = body_value,
        .message_type = message_type_value,
        .is_encrypted = event.decrypted_json != null or std.mem.eql(u8, event.event_type, "m.room.encrypted"),
        .is_decrypted = event.decrypted_json != null,
        .raw_content_json = event.content_json,
        .normalized_content_json = normalized_content_json,
    });
}

fn normalizeRoomHistoryFromEvents(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    events: []const store_mod.StoredEvent,
) ![]ops_models_mod.HistoryEvent {
    var normalized: std.ArrayListUnmanaged(ops_models_mod.HistoryEvent) = .empty;
    errdefer {
        for (normalized.items) |*event| event.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (events) |event| {
        const normalized_event = try buildHistoryEventFromStoredEvent(allocator, room_id, event);
        try normalized.append(allocator, normalized_event);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn readNormalizedRoomHistory(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]ops_models_mod.HistoryEvent {
    const events = try store.getRecentRoomEvents(allocator, room_id, limit);
    errdefer {
        for (events) |*event| event.deinit(allocator);
        allocator.free(events);
    }

    const normalized = try normalizeRoomHistoryFromEvents(allocator, room_id, events);
    for (events) |*event| event.deinit(allocator);
    allocator.free(events);
    return normalized;
}

pub inline fn readRuntimeStatus(
    store: anytype,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !RuntimeStatus {
    const sync_status = try readSyncStatus(store, allocator, now_ms);
    errdefer sync_status.deinit(allocator);

    const readiness = try readMatrixRuntimeReadinessAt(store, allocator, now_ms);
    errdefer readiness.deinit(allocator);

    return ops_models_mod.buildRuntimeStatus(sync_status, readiness);
}

pub inline fn readSyncStatus(
    store: anytype,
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

pub inline fn readMatrixRuntimeHealth(
    store: anytype,
    allocator: std.mem.Allocator,
) !MatrixRuntimeHealth {
    return try readMatrixRuntimeHealthAt(store, allocator, std.time.milliTimestamp());
}

pub inline fn readMatrixRuntimeHealthAt(
    store: anytype,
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

pub inline fn readMatrixRuntimeReadiness(
    store: anytype,
    allocator: std.mem.Allocator,
) !MatrixRuntimeReadiness {
    return try readMatrixRuntimeReadinessAt(store, allocator, std.time.milliTimestamp());
}

pub inline fn readMatrixRuntimeReadinessAt(
    store: anytype,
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

const FakeRuntimeStore = struct {
    allocator: std.mem.Allocator,
    rooms: []store_mod.RoomRow,
    members: []store_mod.RoomMemberRow,
    events: []store_mod.StoredEvent,
    sync_token: ?[]u8,
    last_successful_sync_at_ms: ?i64,
    health: store_mod.SyncHealthSnapshot,

    fn deinit(self: *FakeRuntimeStore) void {
        for (self.rooms) |*room| room.deinit(self.allocator);
        self.allocator.free(self.rooms);
        for (self.members) |*member| member.deinit(self.allocator);
        self.allocator.free(self.members);
        for (self.events) |*event| event.deinit(self.allocator);
        self.allocator.free(self.events);
        if (self.sync_token) |value| self.allocator.free(value);
        self.health.deinit(self.allocator);
    }

    fn cloneEvent(self: *FakeRuntimeStore, event: store_mod.StoredEvent) !store_mod.StoredEvent {
        return .{
            .event_id = try self.allocator.dupe(u8, event.event_id),
            .sender = try self.allocator.dupe(u8, event.sender),
            .event_type = try self.allocator.dupe(u8, event.event_type),
            .content_json = try self.allocator.dupe(u8, event.content_json),
            .decrypted_json = if (event.decrypted_json) |value| try self.allocator.dupe(u8, value) else null,
            .origin_server_ts = event.origin_server_ts,
        };
    }

    fn cloneRoom(self: *FakeRuntimeStore, room: store_mod.RoomRow) !store_mod.RoomRow {
        return .{
            .room_id = try self.allocator.dupe(u8, room.room_id),
            .name = if (room.name) |value| try self.allocator.dupe(u8, value) else null,
            .encryption_algorithm = if (room.encryption_algorithm) |value| try self.allocator.dupe(u8, value) else null,
        };
    }

    fn cloneMember(self: *FakeRuntimeStore, member: store_mod.RoomMemberRow) !store_mod.RoomMemberRow {
        return .{
            .user_id = try self.allocator.dupe(u8, member.user_id),
            .membership = try self.allocator.dupe(u8, member.membership),
            .display_name = if (member.display_name) |value| try self.allocator.dupe(u8, value) else null,
        };
    }

    fn getRooms(self: *FakeRuntimeStore, allocator: std.mem.Allocator) ![]store_mod.RoomRow {
        var rooms: std.ArrayListUnmanaged(store_mod.RoomRow) = .empty;
        errdefer {
            for (rooms.items) |*room| room.deinit(allocator);
            rooms.deinit(allocator);
        }

        for (self.rooms) |room| {
            try rooms.append(allocator, try self.cloneRoom(room));
        }

        return try rooms.toOwnedSlice(allocator);
    }

    fn getRoomMembers(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) ![]store_mod.RoomMemberRow {
        _ = room_id;
        var members: std.ArrayListUnmanaged(store_mod.RoomMemberRow) = .empty;
        errdefer {
            for (members.items) |*member| member.deinit(allocator);
            members.deinit(allocator);
        }

        for (self.members) |member| {
            try members.append(allocator, try self.cloneMember(member));
        }

        return try members.toOwnedSlice(allocator);
    }

    fn getRecentRoomEvents(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        limit: u32,
    ) ![]store_mod.StoredEvent {
        _ = room_id;
        _ = limit;
        var events: std.ArrayListUnmanaged(store_mod.StoredEvent) = .empty;
        errdefer {
            for (events.items) |*event| event.deinit(allocator);
            events.deinit(allocator);
        }

        for (self.events) |event| {
            try events.append(allocator, try self.cloneEvent(event));
        }

        return try events.toOwnedSlice(allocator);
    }

    fn getSyncStatus(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.SyncStatusRow {
        return .{
            .sync_token = if (self.sync_token) |value| try allocator.dupe(u8, value) else null,
            .last_successful_sync_at_ms = self.last_successful_sync_at_ms,
        };
    }

    fn loadSyncHealth(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.SyncHealthSnapshot {
        return .{
            .last_success_at = self.health.last_success_at,
            .last_failure_at = self.health.last_failure_at,
            .failure_error_name = if (self.health.failure_error_name) |value| try allocator.dupe(u8, value) else null,
            .failure_error_message = if (self.health.failure_error_message) |value| try allocator.dupe(u8, value) else null,
            .consecutive_failures = self.health.consecutive_failures,
        };
    }
};

test "Matrix read runtime helpers prefer decrypted room message bodies" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = try allocator.alloc(store_mod.StoredEvent, 1),
        .sync_token = null,
        .last_successful_sync_at_ms = null,
        .health = .{
            .last_success_at = null,
            .last_failure_at = null,
            .failure_error_name = null,
            .failure_error_message = null,
            .consecutive_failures = 0,
        },
    };
    defer fake_store.deinit();

    fake_store.events[0] = .{
        .event_id = try allocator.dupe(u8, "$ev1"),
        .sender = try allocator.dupe(u8, "@alice:hs"),
        .event_type = try allocator.dupe(u8, "m.room.encrypted"),
        .content_json = try allocator.dupe(u8, "{\"ciphertext\":\"encrypted\"}"),
        .decrypted_json = try allocator.dupe(u8, "{\"body\":\"hello\",\"msgtype\":\"m.text\"}"),
        .origin_server_ts = 100,
    };

    const history = try readNormalizedRoomHistory(&fake_store, allocator, "!alpha:hs", 10);
    defer {
        for (history) |*event| event.deinit(allocator);
        allocator.free(history);
    }

    try std.testing.expectEqual(@as(usize, 1), history.len);
    try std.testing.expectEqualStrings("$ev1", history[0].event_id);
    try std.testing.expect(history[0].is_encrypted);
    try std.testing.expect(history[0].is_decrypted);
    try std.testing.expectEqualStrings("hello", history[0].body.?);
    try std.testing.expectEqualStrings("m.text", history[0].message_type.?);
}

test "Matrix read runtime helpers normalize room and member summaries" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = try allocator.alloc(store_mod.RoomRow, 1),
        .members = try allocator.alloc(store_mod.RoomMemberRow, 1),
        .events = &[_]store_mod.StoredEvent{},
        .sync_token = null,
        .last_successful_sync_at_ms = null,
        .health = .{
            .last_success_at = null,
            .last_failure_at = null,
            .failure_error_name = null,
            .failure_error_message = null,
            .consecutive_failures = 0,
        },
    };
    defer fake_store.deinit();

    fake_store.rooms[0] = .{
        .room_id = try allocator.dupe(u8, "!alpha:hs"),
        .name = try allocator.dupe(u8, "Alpha"),
        .encryption_algorithm = try allocator.dupe(u8, "m.megolm.v1.aes-sha2"),
    };
    fake_store.members[0] = .{
        .user_id = try allocator.dupe(u8, "@alice:hs"),
        .membership = try allocator.dupe(u8, "join"),
        .display_name = try allocator.dupe(u8, "Alice"),
    };

    const rooms = try listJoinedRooms(&fake_store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("Alpha", rooms[0].name.?);
    try std.testing.expectEqualStrings("m.megolm.v1.aes-sha2", rooms[0].encryption_algorithm.?);

    const members = try listRoomMembers(&fake_store, allocator, "!alpha:hs");
    defer {
        for (members) |*member| member.deinit(allocator);
        allocator.free(members);
    }
    try std.testing.expectEqual(@as(usize, 1), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice", members[0].display_name.?);
}

test "Matrix read runtime helpers return consolidated runtime status" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .sync_token = try allocator.dupe(u8, "s1"),
        .last_successful_sync_at_ms = 1_000,
        .health = .{
            .last_success_at = 1_000,
            .last_failure_at = null,
            .failure_error_name = null,
            .failure_error_message = null,
            .consecutive_failures = 0,
        },
    };
    defer fake_store.deinit();

    const status = try readRuntimeStatus(&fake_store, allocator, 1_500);
    defer status.deinit(allocator);

    try std.testing.expectEqualStrings("s1", status.sync_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 1_000), status.sync_status.last_successful_sync_at_ms.?);
    try std.testing.expectEqual(@as(i64, 500), status.sync_status.freshness_age_ms.?);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.ready, status.readiness.state);
    try std.testing.expectEqual(MatrixRuntimeHealthState.healthy, status.readiness.health.state);
}
