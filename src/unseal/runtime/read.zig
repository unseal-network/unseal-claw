const std = @import("std");

const ops_models_mod = @import("ops_models.zig");

pub const SyncStatus = ops_models_mod.SyncStatus;
pub const MatrixRuntimeHealthState = ops_models_mod.MatrixRuntimeHealthState;
pub const MatrixRuntimeReadinessState = ops_models_mod.MatrixRuntimeReadinessState;
pub const MatrixRuntimeFreshnessState = ops_models_mod.MatrixRuntimeFreshnessState;
pub const MatrixRuntimeHealth = ops_models_mod.MatrixRuntimeHealth;
pub const MatrixRuntimeReadiness = ops_models_mod.MatrixRuntimeReadiness;
pub const RoomSummary = ops_models_mod.RoomSummary;
pub const MemberSummary = ops_models_mod.MemberSummary;
pub const HistoryEvent = ops_models_mod.HistoryEvent;
pub const RuntimeStatus = ops_models_mod.RuntimeStatus;
pub const SendResult = ops_models_mod.SendResult;

/// A success older than this is considered stale for local guardrails.
pub const MAX_SYNC_SUCCESS_AGE_MS: i64 = 24 * 60 * 60 * std.time.ms_per_s;

fn classifySyncFreshness(now_ms: i64, last_success_at: ?i64) MatrixRuntimeFreshnessState {
    return if (last_success_at) |last_success_ms| blk: {
        if (now_ms < last_success_ms) break :blk .unknown;
        if (now_ms - last_success_ms > MAX_SYNC_SUCCESS_AGE_MS) break :blk .stale;
        break :blk .fresh;
    } else .unknown;
}

fn classifySyncHealthState(now_ms: i64, snapshot: anytype) MatrixRuntimeHealthState {
    if (snapshot.consecutive_failures > 0 or snapshot.last_failure_at != null) return .degraded;
    return if (snapshot.last_success_at) |last_success_ms| blk: {
        if (now_ms - last_success_ms > MAX_SYNC_SUCCESS_AGE_MS) break :blk .degraded;
        break :blk .healthy;
    } else .unknown;
}

fn freeOwnedSlice(allocator: std.mem.Allocator, items: anytype) void {
    const Item = std.meta.Child(@TypeOf(items));
    if (@hasDecl(Item, "deinit")) {
        for (items) |item| item.deinit(allocator);
    }
    allocator.free(items);
}

fn jsonStringField(root: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = root.get(key) orelse return null;
    return if (value == .string) value.string else null;
}

fn buildHistoryEventFromStoredEvent(
    allocator: std.mem.Allocator,
    event: anytype,
) !HistoryEvent {
    const payload = event.decrypted_json orelse event.content_json;
    if (std.json.parseFromSlice(std.json.Value, allocator, payload, .{})) |parsed| {
        defer parsed.deinit();
        var body: ?[]const u8 = null;
        var msgtype: ?[]const u8 = null;
        if (parsed.value == .object) {
            const root = parsed.value.object;
            body = jsonStringField(root, "body");
            msgtype = jsonStringField(root, "msgtype");
        }
        return try ops_models_mod.buildHistoryEvent(allocator, .{
            .event_id = event.event_id,
            .sender = event.sender,
            .event_type = event.event_type,
            .content_json = event.content_json,
            .decrypted_json = event.decrypted_json,
            .body = body,
            .msgtype = msgtype,
            .origin_server_ts = event.origin_server_ts,
        });
    } else |_| {
        return try ops_models_mod.buildHistoryEvent(allocator, .{
            .event_id = event.event_id,
            .sender = event.sender,
            .event_type = event.event_type,
            .content_json = event.content_json,
            .decrypted_json = event.decrypted_json,
            .body = null,
            .msgtype = null,
            .origin_server_ts = event.origin_server_ts,
        });
    }
}

fn normalizeRoomHistoryFromEvents(
    allocator: std.mem.Allocator,
    events: anytype,
) ![]HistoryEvent {
    var normalized: std.ArrayListUnmanaged(HistoryEvent) = .empty;
    errdefer {
        for (normalized.items) |*event| event.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (events) |event| {
        try normalized.append(allocator, try buildHistoryEventFromStoredEvent(allocator, event));
    }
    return try normalized.toOwnedSlice(allocator);
}

fn normalizeRoomSummaries(
    allocator: std.mem.Allocator,
    rooms: anytype,
) ![]RoomSummary {
    var normalized: std.ArrayListUnmanaged(RoomSummary) = .empty;
    errdefer {
        for (normalized.items) |*room| room.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rooms) |room| {
        try normalized.append(allocator, try ops_models_mod.buildRoomSummary(allocator, .{
            .room_id = room.room_id,
            .name = room.name,
            .encryption_algorithm = room.encryption_algorithm,
        }));
    }
    return try normalized.toOwnedSlice(allocator);
}

fn normalizeMemberSummaries(
    allocator: std.mem.Allocator,
    members: anytype,
) ![]MemberSummary {
    var normalized: std.ArrayListUnmanaged(MemberSummary) = .empty;
    errdefer {
        for (normalized.items) |*member| member.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (members) |member| {
        try normalized.append(allocator, try ops_models_mod.buildMemberSummary(allocator, .{
            .user_id = member.user_id,
            .membership = member.membership,
            .display_name = member.display_name,
        }));
    }
    return try normalized.toOwnedSlice(allocator);
}

pub fn listJoinedRooms(
    store: anytype,
    allocator: std.mem.Allocator,
) ![]RoomSummary {
    const rooms = try store.getRooms(allocator);
    defer freeOwnedSlice(allocator, rooms);
    return try normalizeRoomSummaries(allocator, rooms);
}

pub fn listRoomMembers(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
) ![]MemberSummary {
    const members = try store.getRoomMembers(allocator, room_id);
    defer freeOwnedSlice(allocator, members);
    return try normalizeMemberSummaries(allocator, members);
}

pub fn readRecentRoomHistory(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]HistoryEvent {
    const events = try store.getRecentRoomEvents(allocator, room_id, limit);
    defer freeOwnedSlice(allocator, events);
    return try normalizeRoomHistoryFromEvents(allocator, events);
}

pub fn readNormalizedRoomHistory(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]HistoryEvent {
    return try readRecentRoomHistory(store, allocator, room_id, limit);
}

pub fn readSyncStatus(
    store: anytype,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !SyncStatus {
    var persisted = try store.getSyncStatus(allocator);
    const sync_token = persisted.sync_token;
    persisted.sync_token = null;
    defer persisted.deinit(allocator);

    return .{
        .sync_token = sync_token,
        .last_successful_sync_at_ms = persisted.last_successful_sync_at_ms,
        .freshness_age_ms = if (persisted.last_successful_sync_at_ms) |last_sync_ms| blk: {
            break :blk if (now_ms >= last_sync_ms) now_ms - last_sync_ms else null;
        } else null,
    };
}

pub fn readMatrixRuntimeHealth(
    store: anytype,
    allocator: std.mem.Allocator,
) !MatrixRuntimeHealth {
    return try readMatrixRuntimeHealthAt(store, allocator, std.time.milliTimestamp());
}

pub fn readMatrixRuntimeHealthAt(
    store: anytype,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !MatrixRuntimeHealth {
    var snapshot = try store.loadSyncHealth(allocator);
    const failure_error_name = snapshot.failure_error_name;
    snapshot.failure_error_name = null;
    const failure_error_message = snapshot.failure_error_message;
    snapshot.failure_error_message = null;
    defer snapshot.deinit(allocator);
    const state = classifySyncHealthState(now_ms, snapshot);
    return .{
        .state = state,
        .last_sync_success_at = snapshot.last_success_at,
        .last_sync_failure_at = snapshot.last_failure_at,
        .consecutive_sync_failures = snapshot.consecutive_failures,
        .failure_error_name = failure_error_name,
        .failure_error_message = failure_error_message,
    };
}

pub fn readMatrixRuntimeReadiness(
    store: anytype,
    allocator: std.mem.Allocator,
) !MatrixRuntimeReadiness {
    return try readMatrixRuntimeReadinessAt(store, allocator, std.time.milliTimestamp());
}

pub fn readMatrixRuntimeReadinessAt(
    store: anytype,
    allocator: std.mem.Allocator,
    now_ms: i64,
) !MatrixRuntimeReadiness {
    var snapshot = try store.loadSyncHealth(allocator);
    const failure_error_name = snapshot.failure_error_name;
    snapshot.failure_error_name = null;
    const failure_error_message = snapshot.failure_error_message;
    snapshot.failure_error_message = null;
    defer snapshot.deinit(allocator);
    const freshness_state = classifySyncFreshness(now_ms, snapshot.last_success_at);
    const health = MatrixRuntimeHealth{
        .state = classifySyncHealthState(now_ms, snapshot),
        .last_sync_success_at = snapshot.last_success_at,
        .last_sync_failure_at = snapshot.last_failure_at,
        .consecutive_sync_failures = snapshot.consecutive_failures,
        .failure_error_name = failure_error_name,
        .failure_error_message = failure_error_message,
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

pub fn readRuntimeStatus(
    store: anytype,
    allocator: std.mem.Allocator,
) !RuntimeStatus {
    return try readRuntimeStatusAt(store, allocator, std.time.milliTimestamp());
}

pub fn readRuntimeStatusAt(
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

pub fn readNormalizedRoomHistoryFromRecentEvents(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    limit: u32,
) ![]HistoryEvent {
    return try readRecentRoomHistory(store, allocator, room_id, limit);
}

test "Matrix read runtime helpers prefer decrypted room message bodies" {
    const allocator = std.testing.allocator;
    var store = FakeRuntimeStore{
        .rooms = &.{
            .{ .room_id = "!alpha:hs", .name = "Alpha", .encryption_algorithm = "m.megolm.v1.aes-sha2" },
        },
        .members = &.{
            .{ .user_id = "@alice:hs", .membership = "join", .display_name = "Alice" },
        },
        .events = &.{
            .{
                .event_id = "$ev1",
                .sender = "@alice:hs",
                .event_type = "m.room.message",
                .content_json = "{\"body\":\"raw\",\"msgtype\":\"m.notice\"}",
                .decrypted_json = "{\"body\":\"hello\",\"msgtype\":\"m.text\"}",
                .origin_server_ts = 100,
            },
        },
        .sync_token = "s1",
        .last_successful_sync_at_ms = 1_000,
        .health = .{
            .last_success_at = 1_000,
            .last_failure_at = 1_250,
            .failure_error_name = "TestError",
            .failure_error_message = "syncOnce: TestError",
            .consecutive_failures = 1,
        },
    };

    const rooms = try listJoinedRooms(&store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("Alpha", rooms[0].name.?);
    try std.testing.expectEqualStrings("m.megolm.v1.aes-sha2", rooms[0].encryption_algorithm.?);

    const members = try listRoomMembers(&store, allocator, "!alpha:hs");
    defer {
        for (members) |*member| member.deinit(allocator);
        allocator.free(members);
    }
    try std.testing.expectEqual(@as(usize, 1), members.len);
    try std.testing.expectEqualStrings("@alice:hs", members[0].user_id);
    try std.testing.expectEqualStrings("join", members[0].membership);
    try std.testing.expectEqualStrings("Alice", members[0].display_name.?);

    const events = try readNormalizedRoomHistory(&store, allocator, "!alpha:hs", 10);
    defer {
        for (events) |*event| event.deinit(allocator);
        allocator.free(events);
    }
    try std.testing.expectEqual(@as(usize, 1), events.len);
    try std.testing.expectEqualStrings("$ev1", events[0].event_id);
    try std.testing.expectEqualStrings("@alice:hs", events[0].sender);
    try std.testing.expectEqualStrings("{\"body\":\"raw\",\"msgtype\":\"m.notice\"}", events[0].content_json);
    try std.testing.expectEqualStrings("{\"body\":\"hello\",\"msgtype\":\"m.text\"}", events[0].decrypted_json.?);
    try std.testing.expectEqualStrings("hello", events[0].body.?);
    try std.testing.expectEqualStrings("m.text", events[0].msgtype.?);

    const status = try readRuntimeStatus(&store, allocator);
    defer status.deinit(allocator);
    try std.testing.expectEqualStrings("s1", status.sync_status.sync_token.?);
    try std.testing.expect(status.sync_status.freshness_age_ms.? > 0);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.degraded, status.readiness.state);
    try std.testing.expectEqual(MatrixRuntimeHealthState.degraded, status.readiness.health.state);
    try std.testing.expectEqualStrings("TestError", status.readiness.health.failure_error_name.?);
}

test "Matrix read runtime helpers normalize room and member summaries" {
    const allocator = std.testing.allocator;
    var store = FakeRuntimeStore{
        .rooms = &.{
            .{ .room_id = "!beta:hs", .name = null, .encryption_algorithm = null },
        },
        .members = &.{
            .{ .user_id = "@bob:hs", .membership = "invite", .display_name = null },
        },
        .events = &.{},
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

    const rooms = try listJoinedRooms(&store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), rooms.len);
    try std.testing.expectEqualStrings("!beta:hs", rooms[0].room_id);
    try std.testing.expect(rooms[0].name == null);

    const members = try listRoomMembers(&store, allocator, "!beta:hs");
    defer {
        for (members) |*member| member.deinit(allocator);
        allocator.free(members);
    }
    try std.testing.expectEqual(@as(usize, 1), members.len);
    try std.testing.expectEqualStrings("@bob:hs", members[0].user_id);
    try std.testing.expectEqualStrings("invite", members[0].membership);
    try std.testing.expect(members[0].display_name == null);
}

test "Matrix read runtime helpers return consolidated runtime status" {
    const allocator = std.testing.allocator;
    var store = FakeRuntimeStore{
        .rooms = &.{},
        .members = &.{},
        .events = &.{},
        .sync_token = "s2",
        .last_successful_sync_at_ms = 2_000,
        .health = .{
            .last_success_at = 2_000,
            .last_failure_at = null,
            .failure_error_name = null,
            .failure_error_message = null,
            .consecutive_failures = 0,
        },
    };

    const status = try readRuntimeStatusAt(&store, allocator, 2_000);
    defer status.deinit(allocator);

    try std.testing.expectEqualStrings("s2", status.sync_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 0), status.sync_status.freshness_age_ms.?);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.ready, status.readiness.state);
    try std.testing.expectEqual(MatrixRuntimeFreshnessState.fresh, status.readiness.freshness_state);
    try std.testing.expectEqual(MatrixRuntimeHealthState.healthy, status.readiness.health.state);
}

const FakeRoomRow = struct {
    room_id: []const u8,
    name: ?[]const u8,
    encryption_algorithm: ?[]const u8,

    pub fn deinit(self: FakeRoomRow, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        if (self.name) |value| allocator.free(value);
        if (self.encryption_algorithm) |value| allocator.free(value);
    }
};

const FakeMemberRow = struct {
    user_id: []const u8,
    membership: []const u8,
    display_name: ?[]const u8,

    pub fn deinit(self: FakeMemberRow, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        allocator.free(self.membership);
        if (self.display_name) |value| allocator.free(value);
    }
};

const FakeStoredEvent = struct {
    event_id: []const u8,
    sender: []const u8,
    event_type: []const u8,
    content_json: []const u8,
    decrypted_json: ?[]const u8,
    origin_server_ts: i64,

    pub fn deinit(self: FakeStoredEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
        if (self.decrypted_json) |value| allocator.free(value);
    }
};

const FakeSyncHealthSeed = struct {
    last_success_at: ?i64,
    last_failure_at: ?i64,
    failure_error_name: ?[]const u8,
    failure_error_message: ?[]const u8,
    consecutive_failures: u32,
};

const FakeSyncHealthSnapshot = struct {
    last_success_at: ?i64,
    last_failure_at: ?i64,
    failure_error_name: ?[]u8,
    failure_error_message: ?[]u8,
    consecutive_failures: u32,

    pub fn deinit(self: FakeSyncHealthSnapshot, allocator: std.mem.Allocator) void {
        if (self.failure_error_name) |value| allocator.free(value);
        if (self.failure_error_message) |value| allocator.free(value);
    }
};

const FakeRuntimeStore = struct {
    rooms: []const FakeRoomRow,
    members: []const FakeMemberRow,
    events: []const FakeStoredEvent,
    sync_token: ?[]const u8,
    last_successful_sync_at_ms: ?i64,
    health: FakeSyncHealthSeed,

    fn cloneRoom(allocator: std.mem.Allocator, room: FakeRoomRow) !FakeRoomRow {
        return .{
            .room_id = try allocator.dupe(u8, room.room_id),
            .name = if (room.name) |value| try allocator.dupe(u8, value) else null,
            .encryption_algorithm = if (room.encryption_algorithm) |value| try allocator.dupe(u8, value) else null,
        };
    }

    fn cloneMember(allocator: std.mem.Allocator, member: FakeMemberRow) !FakeMemberRow {
        return .{
            .user_id = try allocator.dupe(u8, member.user_id),
            .membership = try allocator.dupe(u8, member.membership),
            .display_name = if (member.display_name) |value| try allocator.dupe(u8, value) else null,
        };
    }

    fn cloneEvent(allocator: std.mem.Allocator, event: FakeStoredEvent) !FakeStoredEvent {
        return .{
            .event_id = try allocator.dupe(u8, event.event_id),
            .sender = try allocator.dupe(u8, event.sender),
            .event_type = try allocator.dupe(u8, event.event_type),
            .content_json = try allocator.dupe(u8, event.content_json),
            .decrypted_json = if (event.decrypted_json) |value| try allocator.dupe(u8, value) else null,
            .origin_server_ts = event.origin_server_ts,
        };
    }

    pub fn getRooms(self: *FakeRuntimeStore, allocator: std.mem.Allocator) ![]FakeRoomRow {
        var rows: std.ArrayListUnmanaged(FakeRoomRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }
        for (self.rooms) |room| {
            try rows.append(allocator, try cloneRoom(allocator, room));
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn getRoomMembers(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) ![]FakeMemberRow {
        _ = room_id;
        var rows: std.ArrayListUnmanaged(FakeMemberRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }
        for (self.members) |member| {
            try rows.append(allocator, try cloneMember(allocator, member));
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn getRecentRoomEvents(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        limit: u32,
    ) ![]FakeStoredEvent {
        _ = room_id;
        var rows: std.ArrayListUnmanaged(FakeStoredEvent) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }
        const capped = @min(@as(usize, self.events.len), @as(usize, limit));
        for (self.events[0..capped]) |event| {
            try rows.append(allocator, try cloneEvent(allocator, event));
        }
        return try rows.toOwnedSlice(allocator);
    }

    pub fn getSyncStatus(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !SyncStatus {
        return .{
            .sync_token = if (self.sync_token) |value| try allocator.dupe(u8, value) else null,
            .last_successful_sync_at_ms = self.last_successful_sync_at_ms,
            .freshness_age_ms = null,
        };
    }

    pub fn loadSyncHealth(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !FakeSyncHealthSnapshot {
        return .{
            .last_success_at = self.health.last_success_at,
            .last_failure_at = self.health.last_failure_at,
        .failure_error_name = if (self.health.failure_error_name) |value| try allocator.dupe(u8, value) else null,
        .failure_error_message = if (self.health.failure_error_message) |value| try allocator.dupe(u8, value) else null,
        .consecutive_failures = self.health.consecutive_failures,
    };
    }
};
