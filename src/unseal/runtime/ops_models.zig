const std = @import("std");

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

pub const RoomSummaryInput = struct {
    room_id: []const u8,
    name: ?[]const u8,
    encryption_algorithm: ?[]const u8,
};

pub fn buildRoomSummary(
    allocator: std.mem.Allocator,
    input: RoomSummaryInput,
) !RoomSummary {
    const room_id = try allocator.dupe(u8, input.room_id);
    errdefer allocator.free(room_id);
    const name = if (input.name) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (name) |value| allocator.free(value);
    const encryption_algorithm = if (input.encryption_algorithm) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (encryption_algorithm) |value| allocator.free(value);
    return .{
        .room_id = room_id,
        .name = name,
        .encryption_algorithm = encryption_algorithm,
    };
}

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

pub const MemberSummaryInput = struct {
    user_id: []const u8,
    membership: []const u8,
    display_name: ?[]const u8,
};

pub fn buildMemberSummary(
    allocator: std.mem.Allocator,
    input: MemberSummaryInput,
) !MemberSummary {
    const user_id = try allocator.dupe(u8, input.user_id);
    errdefer allocator.free(user_id);
    const membership = try allocator.dupe(u8, input.membership);
    errdefer allocator.free(membership);
    const display_name = if (input.display_name) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (display_name) |value| allocator.free(value);
    return .{
        .user_id = user_id,
        .membership = membership,
        .display_name = display_name,
    };
}

pub const HistoryEvent = struct {
    event_order: i64 = 0,
    room_id: []u8,
    event_id: []u8,
    sender: []u8,
    event_type: []u8,
    origin_server_ts: i64,
    body: ?[]u8,
    message_type: ?[]u8,
    is_encrypted: bool,
    is_decrypted: bool,
    raw_content_json: []u8,
    normalized_content_json: []u8,

    pub fn deinit(self: HistoryEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        if (self.body) |value| allocator.free(value);
        if (self.message_type) |value| allocator.free(value);
        allocator.free(self.raw_content_json);
        allocator.free(self.normalized_content_json);
    }
};

pub const HistoryEventInput = struct {
    event_order: i64 = 0,
    room_id: []const u8,
    event_id: []const u8,
    sender: []const u8,
    event_type: []const u8,
    origin_server_ts: i64,
    body: ?[]const u8,
    message_type: ?[]const u8,
    is_encrypted: bool,
    is_decrypted: bool,
    raw_content_json: []const u8,
    normalized_content_json: []const u8,
};

pub fn buildHistoryEvent(
    allocator: std.mem.Allocator,
    input: HistoryEventInput,
) !HistoryEvent {
    const room_id = try allocator.dupe(u8, input.room_id);
    errdefer allocator.free(room_id);
    const event_id = try allocator.dupe(u8, input.event_id);
    errdefer allocator.free(event_id);
    const sender = try allocator.dupe(u8, input.sender);
    errdefer allocator.free(sender);
    const event_type = try allocator.dupe(u8, input.event_type);
    errdefer allocator.free(event_type);
    const body = if (input.body) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (body) |value| allocator.free(value);
    const message_type = if (input.message_type) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (message_type) |value| allocator.free(value);
    const raw_content_json = try allocator.dupe(u8, input.raw_content_json);
    errdefer allocator.free(raw_content_json);
    const normalized_content_json = try allocator.dupe(u8, input.normalized_content_json);
    errdefer allocator.free(normalized_content_json);

    return .{
        .event_order = input.event_order,
        .room_id = room_id,
        .event_id = event_id,
        .sender = sender,
        .event_type = event_type,
        .origin_server_ts = input.origin_server_ts,
        .body = body,
        .message_type = message_type,
        .is_encrypted = input.is_encrypted,
        .is_decrypted = input.is_decrypted,
        .raw_content_json = raw_content_json,
        .normalized_content_json = normalized_content_json,
    };
}

pub const RuntimeStatus = struct {
    sync_status: SyncStatus,
    readiness: MatrixRuntimeReadiness,

    pub fn deinit(self: RuntimeStatus, allocator: std.mem.Allocator) void {
        self.sync_status.deinit(allocator);
        self.readiness.deinit(allocator);
    }
};

pub fn buildRuntimeStatus(
    sync_status: SyncStatus,
    readiness: MatrixRuntimeReadiness,
) RuntimeStatus {
    return .{
        .sync_status = sync_status,
        .readiness = readiness,
    };
}

pub const SendRouteKind = enum {
    room,
    direct_message,
};

pub const DirectMessageResolution = enum {
    existing,
    created,
};

pub const SendResult = struct {
    destination: []u8,
    event_type: []u8,
    route_kind: SendRouteKind,
    direct_message_resolution: ?DirectMessageResolution,
    target_user_id: ?[]u8,
    event_id: ?[]u8,
    transaction_id: ?[]u8,

    pub fn deinit(self: SendResult, allocator: std.mem.Allocator) void {
        allocator.free(self.destination);
        allocator.free(self.event_type);
        if (self.target_user_id) |value| allocator.free(value);
        if (self.event_id) |value| allocator.free(value);
        if (self.transaction_id) |value| allocator.free(value);
    }
};
