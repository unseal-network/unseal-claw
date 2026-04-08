const std = @import("std");

pub const SyncStatus = struct {
    sync_token: ?[]u8,
    last_successful_sync_at_ms: ?i64,
    freshness_age_ms: ?i64,

    pub fn deinit(self: SyncStatus, allocator: std.mem.Allocator) void {
        if (self.sync_token) |value| allocator.free(value);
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

pub const RoomSummary = struct {
    room_id: []u8,
    name: ?[]u8,
    encryption_algorithm: ?[]u8,

    pub fn deinit(self: RoomSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        if (self.name) |value| allocator.free(value);
        if (self.encryption_algorithm) |value| allocator.free(value);
    }
};

pub const MemberSummary = struct {
    user_id: []u8,
    membership: []u8,
    display_name: ?[]u8,

    pub fn deinit(self: MemberSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        allocator.free(self.membership);
        if (self.display_name) |value| allocator.free(value);
    }
};

pub const HistoryEvent = struct {
    event_id: []u8,
    sender: []u8,
    event_type: []u8,
    content_json: []u8,
    decrypted_json: ?[]u8,
    body: ?[]u8,
    msgtype: ?[]u8,
    origin_server_ts: i64,

    pub fn deinit(self: HistoryEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
        if (self.decrypted_json) |value| allocator.free(value);
        if (self.body) |value| allocator.free(value);
        if (self.msgtype) |value| allocator.free(value);
    }
};

pub const RuntimeStatus = struct {
    sync_status: SyncStatus,
    readiness: MatrixRuntimeReadiness,

    pub fn deinit(self: RuntimeStatus, allocator: std.mem.Allocator) void {
        self.sync_status.deinit(allocator);
        self.readiness.deinit(allocator);
    }
};

pub const SendResult = struct {
    event_id: []u8,

    pub fn deinit(self: SendResult, allocator: std.mem.Allocator) void {
        allocator.free(self.event_id);
    }
};

pub const RoomSummaryInput = struct {
    room_id: []const u8,
    name: ?[]const u8,
    encryption_algorithm: ?[]const u8,
};

pub const MemberSummaryInput = struct {
    user_id: []const u8,
    membership: []const u8,
    display_name: ?[]const u8,
};

pub const HistoryEventInput = struct {
    event_id: []const u8,
    sender: []const u8,
    event_type: []const u8,
    content_json: []const u8,
    decrypted_json: ?[]const u8,
    body: ?[]const u8,
    msgtype: ?[]const u8,
    origin_server_ts: i64,
};

pub fn buildRoomSummary(
    allocator: std.mem.Allocator,
    input: RoomSummaryInput,
) !RoomSummary {
    return .{
        .room_id = try allocator.dupe(u8, input.room_id),
        .name = if (input.name) |value| try allocator.dupe(u8, value) else null,
        .encryption_algorithm = if (input.encryption_algorithm) |value| try allocator.dupe(u8, value) else null,
    };
}

pub fn buildMemberSummary(
    allocator: std.mem.Allocator,
    input: MemberSummaryInput,
) !MemberSummary {
    return .{
        .user_id = try allocator.dupe(u8, input.user_id),
        .membership = try allocator.dupe(u8, input.membership),
        .display_name = if (input.display_name) |value| try allocator.dupe(u8, value) else null,
    };
}

pub fn buildHistoryEvent(
    allocator: std.mem.Allocator,
    input: HistoryEventInput,
) !HistoryEvent {
    return .{
        .event_id = try allocator.dupe(u8, input.event_id),
        .sender = try allocator.dupe(u8, input.sender),
        .event_type = try allocator.dupe(u8, input.event_type),
        .content_json = try allocator.dupe(u8, input.content_json),
        .decrypted_json = if (input.decrypted_json) |value| try allocator.dupe(u8, value) else null,
        .body = if (input.body) |value| try allocator.dupe(u8, value) else null,
        .msgtype = if (input.msgtype) |value| try allocator.dupe(u8, value) else null,
        .origin_server_ts = input.origin_server_ts,
    };
}

pub fn buildRuntimeStatus(sync_status: SyncStatus, readiness: MatrixRuntimeReadiness) RuntimeStatus {
    return .{
        .sync_status = sync_status,
        .readiness = readiness,
    };
}
