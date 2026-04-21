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

pub const MatrixRuntimeConfidenceStatus = struct {
    sync_token_snapshot: ?[]u8,
    last_successful_sync_at_ms: ?i64,
    last_sync_failure_at_ms: ?i64,
    last_sync_failure_error_name: ?[]u8,
    last_sync_failure_error_message: ?[]u8,
    consecutive_sync_failures: u32,
    last_recovery_at_ms: ?i64,
    daemon_start_at_ms: ?i64,
    continuity_generation: ?i64,

    pub fn deinit(self: MatrixRuntimeConfidenceStatus, allocator: std.mem.Allocator) void {
        if (self.sync_token_snapshot) |value| allocator.free(value);
        if (self.last_sync_failure_error_name) |value| allocator.free(value);
        if (self.last_sync_failure_error_message) |value| allocator.free(value);
    }
};

pub const MatrixRuntimeConfidenceStatusInput = struct {
    sync_token_snapshot: ?[]const u8,
    last_successful_sync_at_ms: ?i64,
    last_sync_failure_at_ms: ?i64,
    last_sync_failure_error_name: ?[]const u8,
    last_sync_failure_error_message: ?[]const u8,
    consecutive_sync_failures: u32,
    last_recovery_at_ms: ?i64,
    daemon_start_at_ms: ?i64,
    continuity_generation: ?i64,
};

pub fn buildMatrixRuntimeConfidenceStatus(
    allocator: std.mem.Allocator,
    input: MatrixRuntimeConfidenceStatusInput,
) !MatrixRuntimeConfidenceStatus {
    const sync_token_snapshot = if (input.sync_token_snapshot) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (sync_token_snapshot) |value| allocator.free(value);
    const last_sync_failure_error_name = if (input.last_sync_failure_error_name) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (last_sync_failure_error_name) |value| allocator.free(value);
    const last_sync_failure_error_message = if (input.last_sync_failure_error_message) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (last_sync_failure_error_message) |value| allocator.free(value);

    return .{
        .sync_token_snapshot = sync_token_snapshot,
        .last_successful_sync_at_ms = input.last_successful_sync_at_ms,
        .last_sync_failure_at_ms = input.last_sync_failure_at_ms,
        .last_sync_failure_error_name = last_sync_failure_error_name,
        .last_sync_failure_error_message = last_sync_failure_error_message,
        .consecutive_sync_failures = input.consecutive_sync_failures,
        .last_recovery_at_ms = input.last_recovery_at_ms,
        .daemon_start_at_ms = input.daemon_start_at_ms,
        .continuity_generation = input.continuity_generation,
    };
}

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
    lifecycle_state: []u8,
    name: ?[]u8,
    encryption_algorithm: ?[]u8,

    pub fn deinit(self: RoomSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.lifecycle_state);
        if (self.name) |value| allocator.free(value);
        if (self.encryption_algorithm) |value| allocator.free(value);
    }
};

pub const RoomSummaryInput = struct {
    room_id: []const u8,
    lifecycle_state: []const u8,
    name: ?[]const u8,
    encryption_algorithm: ?[]const u8,
};

pub fn buildRoomSummary(
    allocator: std.mem.Allocator,
    input: RoomSummaryInput,
) !RoomSummary {
    const room_id = try allocator.dupe(u8, input.room_id);
    errdefer allocator.free(room_id);
    const lifecycle_state = try allocator.dupe(u8, input.lifecycle_state);
    errdefer allocator.free(lifecycle_state);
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
        .lifecycle_state = lifecycle_state,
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

pub const DeviceSummary = struct {
    user_id: []u8,
    device_id: []u8,
    identity_key: []u8,
    signing_key: []u8,
    verified: bool,
    is_current_device: bool,

    pub fn deinit(self: DeviceSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.user_id);
        allocator.free(self.device_id);
        allocator.free(self.identity_key);
        allocator.free(self.signing_key);
    }
};

pub const DeviceSummaryInput = struct {
    user_id: []const u8,
    device_id: []const u8,
    identity_key: []const u8,
    signing_key: []const u8,
    verified: bool,
    is_current_device: bool,
};

pub fn buildDeviceSummary(
    allocator: std.mem.Allocator,
    input: DeviceSummaryInput,
) !DeviceSummary {
    const user_id = try allocator.dupe(u8, input.user_id);
    errdefer allocator.free(user_id);
    const device_id = try allocator.dupe(u8, input.device_id);
    errdefer allocator.free(device_id);
    const identity_key = try allocator.dupe(u8, input.identity_key);
    errdefer allocator.free(identity_key);
    const signing_key = try allocator.dupe(u8, input.signing_key);
    errdefer allocator.free(signing_key);
    return .{
        .user_id = user_id,
        .device_id = device_id,
        .identity_key = identity_key,
        .signing_key = signing_key,
        .verified = input.verified,
        .is_current_device = input.is_current_device,
    };
}

pub const ToDeviceSummary = struct {
    event_type: []u8,
    inner_type: ?[]u8,
    sender: []u8,
    has_decrypted_payload: bool,
    sync_batch: ?[]u8,
    transaction_id: ?[]u8,

    pub fn deinit(self: ToDeviceSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.event_type);
        if (self.inner_type) |value| allocator.free(value);
        allocator.free(self.sender);
        if (self.sync_batch) |value| allocator.free(value);
        if (self.transaction_id) |value| allocator.free(value);
    }
};

pub const ToDeviceSummaryInput = struct {
    event_type: []const u8,
    inner_type: ?[]const u8,
    sender: []const u8,
    has_decrypted_payload: bool,
    sync_batch: ?[]const u8,
    transaction_id: ?[]const u8,
};

pub fn buildToDeviceSummary(
    allocator: std.mem.Allocator,
    input: ToDeviceSummaryInput,
) !ToDeviceSummary {
    const event_type = try allocator.dupe(u8, input.event_type);
    errdefer allocator.free(event_type);
    const inner_type = if (input.inner_type) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (inner_type) |value| allocator.free(value);
    const sender = try allocator.dupe(u8, input.sender);
    errdefer allocator.free(sender);
    const sync_batch = if (input.sync_batch) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (sync_batch) |value| allocator.free(value);
    const transaction_id = if (input.transaction_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (transaction_id) |value| allocator.free(value);

    return .{
        .event_type = event_type,
        .inner_type = inner_type,
        .sender = sender,
        .has_decrypted_payload = input.has_decrypted_payload,
        .sync_batch = sync_batch,
        .transaction_id = transaction_id,
    };
}

pub const RoomStateSummary = struct {
    room_id: []u8,
    lifecycle_state: []u8,
    event_type: []u8,
    state_key: []u8,
    content_json: []u8,

    pub fn deinit(self: RoomStateSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.lifecycle_state);
        allocator.free(self.event_type);
        allocator.free(self.state_key);
        allocator.free(self.content_json);
    }
};

pub const RoomStateSummaryInput = struct {
    room_id: []const u8,
    lifecycle_state: []const u8,
    event_type: []const u8,
    state_key: []const u8,
    content_json: []const u8,
};

pub fn buildRoomStateSummary(
    allocator: std.mem.Allocator,
    input: RoomStateSummaryInput,
) !RoomStateSummary {
    const room_id = try allocator.dupe(u8, input.room_id);
    errdefer allocator.free(room_id);
    const lifecycle_state = try allocator.dupe(u8, input.lifecycle_state);
    errdefer allocator.free(lifecycle_state);
    const event_type = try allocator.dupe(u8, input.event_type);
    errdefer allocator.free(event_type);
    const state_key = try allocator.dupe(u8, input.state_key);
    errdefer allocator.free(state_key);
    const content_json = try allocator.dupe(u8, input.content_json);
    errdefer allocator.free(content_json);

    return .{
        .room_id = room_id,
        .lifecycle_state = lifecycle_state,
        .event_type = event_type,
        .state_key = state_key,
        .content_json = content_json,
    };
}

pub const AccountDataSummary = struct {
    scope: []u8,
    room_id: ?[]u8,
    event_type: []u8,
    content_json: []u8,

    pub fn deinit(self: AccountDataSummary, allocator: std.mem.Allocator) void {
        allocator.free(self.scope);
        if (self.room_id) |value| allocator.free(value);
        allocator.free(self.event_type);
        allocator.free(self.content_json);
    }
};

pub const AccountDataSummaryInput = struct {
    scope: []const u8,
    room_id: ?[]const u8,
    event_type: []const u8,
    content_json: []const u8,
};

pub fn buildAccountDataSummary(
    allocator: std.mem.Allocator,
    input: AccountDataSummaryInput,
) !AccountDataSummary {
    const scope = try allocator.dupe(u8, input.scope);
    errdefer allocator.free(scope);
    const room_id = if (input.room_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (room_id) |value| allocator.free(value);
    const event_type = try allocator.dupe(u8, input.event_type);
    errdefer allocator.free(event_type);
    const content_json = try allocator.dupe(u8, input.content_json);
    errdefer allocator.free(content_json);

    return .{
        .scope = scope,
        .room_id = room_id,
        .event_type = event_type,
        .content_json = content_json,
    };
}

pub const VerificationStatus = struct {
    current_device_is_cross_signed: bool,
    ssss_default_key_present: bool,
    recovery_key_path_available: bool,
    last_verification_method: ?[]u8,
    last_verified_at_ms: ?i64,

    pub fn deinit(self: VerificationStatus, allocator: std.mem.Allocator) void {
        if (self.last_verification_method) |value| allocator.free(value);
    }
};

pub const VerificationStatusInput = struct {
    current_device_is_cross_signed: bool,
    ssss_default_key_present: bool,
    recovery_key_path_available: bool,
    last_verification_method: ?[]const u8,
    last_verified_at_ms: ?i64,
};

pub fn buildVerificationStatus(
    allocator: std.mem.Allocator,
    input: VerificationStatusInput,
) !VerificationStatus {
    const last_verification_method = if (input.last_verification_method) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (last_verification_method) |value| allocator.free(value);

    return .{
        .current_device_is_cross_signed = input.current_device_is_cross_signed,
        .ssss_default_key_present = input.ssss_default_key_present,
        .recovery_key_path_available = input.recovery_key_path_available,
        .last_verification_method = last_verification_method,
        .last_verified_at_ms = input.last_verified_at_ms,
    };
}

pub const MatrixRuntimeRecoveryStatus = struct {
    recovery_needed: bool,
    recovery_reason: ?[]u8,

    pub fn deinit(self: MatrixRuntimeRecoveryStatus, allocator: std.mem.Allocator) void {
        if (self.recovery_reason) |value| allocator.free(value);
    }
};

pub const MatrixRuntimeRecoveryStatusInput = struct {
    recovery_needed: bool,
    recovery_reason: ?[]const u8,
};

pub fn buildMatrixRuntimeRecoveryStatus(
    allocator: std.mem.Allocator,
    input: MatrixRuntimeRecoveryStatusInput,
) !MatrixRuntimeRecoveryStatus {
    const recovery_reason = if (input.recovery_reason) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (recovery_reason) |value| allocator.free(value);

    return .{
        .recovery_needed = input.recovery_needed,
        .recovery_reason = recovery_reason,
    };
}

pub const MatrixRuntimeRoomKeyBackupStatus = struct {
    version: ?[]u8,
    public_key: ?[]u8,
    trusted: bool,
    enabled: bool,
    last_error: ?[]u8,

    pub fn deinit(self: MatrixRuntimeRoomKeyBackupStatus, allocator: std.mem.Allocator) void {
        if (self.version) |value| allocator.free(value);
        if (self.public_key) |value| allocator.free(value);
        if (self.last_error) |value| allocator.free(value);
    }
};

pub const MatrixRuntimeRoomKeyBackupStatusInput = struct {
    version: ?[]const u8,
    public_key: ?[]const u8,
    trusted: bool,
    enabled: bool,
    last_error: ?[]const u8,
};

pub fn buildMatrixRuntimeRoomKeyBackupStatus(
    allocator: std.mem.Allocator,
    input: MatrixRuntimeRoomKeyBackupStatusInput,
) !MatrixRuntimeRoomKeyBackupStatus {
    const version = if (input.version) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (version) |value| allocator.free(value);
    const public_key = if (input.public_key) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (public_key) |value| allocator.free(value);
    const last_error = if (input.last_error) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (last_error) |value| allocator.free(value);

    return .{
        .version = version,
        .public_key = public_key,
        .trusted = input.trusted,
        .enabled = input.enabled,
        .last_error = last_error,
    };
}

pub const MatrixRuntimeDeviceKeyRefreshFailureStatus = struct {
    last_failed_at_ms: ?i64,
    user_id: ?[]u8,
    error_name: ?[]u8,
    error_message: ?[]u8,

    pub fn deinit(self: MatrixRuntimeDeviceKeyRefreshFailureStatus, allocator: std.mem.Allocator) void {
        if (self.user_id) |value| allocator.free(value);
        if (self.error_name) |value| allocator.free(value);
        if (self.error_message) |value| allocator.free(value);
    }
};

pub const MatrixRuntimeDeviceKeyRefreshFailureStatusInput = struct {
    last_failed_at_ms: ?i64,
    user_id: ?[]const u8,
    error_name: ?[]const u8,
    error_message: ?[]const u8,
};

pub fn buildMatrixRuntimeDeviceKeyRefreshFailureStatus(
    allocator: std.mem.Allocator,
    input: MatrixRuntimeDeviceKeyRefreshFailureStatusInput,
) !MatrixRuntimeDeviceKeyRefreshFailureStatus {
    const user_id = if (input.user_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (user_id) |value| allocator.free(value);
    const error_name = if (input.error_name) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (error_name) |value| allocator.free(value);
    const error_message = if (input.error_message) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (error_message) |value| allocator.free(value);

    return .{
        .last_failed_at_ms = input.last_failed_at_ms,
        .user_id = user_id,
        .error_name = error_name,
        .error_message = error_message,
    };
}

pub const MatrixRuntimeRoomKeyActivityStatus = struct {
    last_import_at_ms: ?i64,
    last_request_at_ms: ?i64,
    last_withheld_at_ms: ?i64,

    pub fn deinit(self: MatrixRuntimeRoomKeyActivityStatus, allocator: std.mem.Allocator) void {
        _ = self;
        _ = allocator;
    }
};

pub const MatrixRuntimeReceiptStatus = struct {
    receipt_count: u32 = 0,
    latest_room_id: ?[]u8 = null,
    latest_event_id: ?[]u8 = null,
    latest_user_id: ?[]u8 = null,
    latest_receipt_type: ?[]u8 = null,
    latest_receipt_ts: ?i64 = null,

    pub fn deinit(self: MatrixRuntimeReceiptStatus, allocator: std.mem.Allocator) void {
        if (self.latest_room_id) |value| allocator.free(value);
        if (self.latest_event_id) |value| allocator.free(value);
        if (self.latest_user_id) |value| allocator.free(value);
        if (self.latest_receipt_type) |value| allocator.free(value);
    }
};

pub const MatrixRuntimeReceiptStatusInput = struct {
    receipt_count: u32,
    latest_room_id: ?[]const u8,
    latest_event_id: ?[]const u8,
    latest_user_id: ?[]const u8,
    latest_receipt_type: ?[]const u8,
    latest_receipt_ts: ?i64,
};

pub fn buildMatrixRuntimeReceiptStatus(
    allocator: std.mem.Allocator,
    input: MatrixRuntimeReceiptStatusInput,
) !MatrixRuntimeReceiptStatus {
    const latest_room_id = if (input.latest_room_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (latest_room_id) |value| allocator.free(value);
    const latest_event_id = if (input.latest_event_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (latest_event_id) |value| allocator.free(value);
    const latest_user_id = if (input.latest_user_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (latest_user_id) |value| allocator.free(value);
    const latest_receipt_type = if (input.latest_receipt_type) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (latest_receipt_type) |value| allocator.free(value);

    return .{
        .receipt_count = input.receipt_count,
        .latest_room_id = latest_room_id,
        .latest_event_id = latest_event_id,
        .latest_user_id = latest_user_id,
        .latest_receipt_type = latest_receipt_type,
        .latest_receipt_ts = input.latest_receipt_ts,
    };
}

pub const ReceiptSummary = struct {
    receipt_count: u32 = 0,
    latest_user_id: ?[]u8 = null,
    latest_receipt_type: ?[]u8 = null,
    latest_receipt_ts: ?i64 = null,

    pub fn deinit(self: ReceiptSummary, allocator: std.mem.Allocator) void {
        if (self.latest_user_id) |value| allocator.free(value);
        if (self.latest_receipt_type) |value| allocator.free(value);
    }
};

pub const ReceiptSummaryInput = struct {
    receipt_count: u32,
    latest_user_id: ?[]const u8,
    latest_receipt_type: ?[]const u8,
    latest_receipt_ts: ?i64,
};

pub fn buildReceiptSummary(
    allocator: std.mem.Allocator,
    input: ReceiptSummaryInput,
) !ReceiptSummary {
    const latest_user_id = if (input.latest_user_id) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (latest_user_id) |value| allocator.free(value);
    const latest_receipt_type = if (input.latest_receipt_type) |value| blk: {
        const copy = try allocator.dupe(u8, value);
        break :blk copy;
    } else null;
    errdefer if (latest_receipt_type) |value| allocator.free(value);

    return .{
        .receipt_count = input.receipt_count,
        .latest_user_id = latest_user_id,
        .latest_receipt_type = latest_receipt_type,
        .latest_receipt_ts = input.latest_receipt_ts,
    };
}

pub const RelationSummary = struct {
    kind: ?[]u8 = null,
    related_event_id: ?[]u8 = null,

    pub fn deinit(self: RelationSummary, allocator: std.mem.Allocator) void {
        if (self.kind) |value| allocator.free(value);
        if (self.related_event_id) |value| allocator.free(value);
    }
};

pub const RelationSummaryInput = struct {
    kind: []const u8,
    related_event_id: []const u8,
};

pub fn buildRelationSummary(
    allocator: std.mem.Allocator,
    input: RelationSummaryInput,
) !RelationSummary {
    const kind = try allocator.dupe(u8, input.kind);
    errdefer allocator.free(kind);
    const related_event_id = try allocator.dupe(u8, input.related_event_id);
    errdefer allocator.free(related_event_id);
    return .{
        .kind = kind,
        .related_event_id = related_event_id,
    };
}

pub const MatrixRuntimeOperatorStatus = struct {
    verification_status: VerificationStatus,
    recovery_status: MatrixRuntimeRecoveryStatus,
    room_key_backup_status: MatrixRuntimeRoomKeyBackupStatus = .{
        .version = null,
        .public_key = null,
        .trusted = false,
        .enabled = false,
        .last_error = null,
    },
    confidence: MatrixRuntimeConfidenceStatus,
    pending_undecryptable_room_events: u32,
    pending_to_device_key_events: u32,
    device_key_refresh_failure: MatrixRuntimeDeviceKeyRefreshFailureStatus,
    room_key_activity: MatrixRuntimeRoomKeyActivityStatus,
    receipt_status: MatrixRuntimeReceiptStatus = .{},

    pub fn deinit(self: MatrixRuntimeOperatorStatus, allocator: std.mem.Allocator) void {
        self.verification_status.deinit(allocator);
        self.recovery_status.deinit(allocator);
        self.room_key_backup_status.deinit(allocator);
        self.confidence.deinit(allocator);
        self.device_key_refresh_failure.deinit(allocator);
        self.room_key_activity.deinit(allocator);
        self.receipt_status.deinit(allocator);
    }
};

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
    receipt_summary: ReceiptSummary = .{},
    relation_summary: RelationSummary = .{},

    pub fn deinit(self: HistoryEvent, allocator: std.mem.Allocator) void {
        allocator.free(self.room_id);
        allocator.free(self.event_id);
        allocator.free(self.sender);
        allocator.free(self.event_type);
        if (self.body) |value| allocator.free(value);
        if (self.message_type) |value| allocator.free(value);
        allocator.free(self.raw_content_json);
        allocator.free(self.normalized_content_json);
        self.receipt_summary.deinit(allocator);
        self.relation_summary.deinit(allocator);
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
    receipt_summary: ?ReceiptSummaryInput = null,
    relation_summary: ?RelationSummaryInput = null,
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
    var receipt_summary: ReceiptSummary = .{};
    if (input.receipt_summary) |value| {
        receipt_summary = try buildReceiptSummary(allocator, value);
    }
    errdefer receipt_summary.deinit(allocator);
    var relation_summary: RelationSummary = .{};
    if (input.relation_summary) |value| {
        relation_summary = try buildRelationSummary(allocator, value);
    }
    errdefer relation_summary.deinit(allocator);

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
        .receipt_summary = receipt_summary,
        .relation_summary = relation_summary,
    };
}

pub const RuntimeStatus = struct {
    sync_status: SyncStatus,
    readiness: MatrixRuntimeReadiness,
    operator_status: MatrixRuntimeOperatorStatus,

    pub fn deinit(self: RuntimeStatus, allocator: std.mem.Allocator) void {
        self.sync_status.deinit(allocator);
        self.readiness.deinit(allocator);
        self.operator_status.deinit(allocator);
    }
};

pub fn buildRuntimeStatus(
    sync_status: SyncStatus,
    readiness: MatrixRuntimeReadiness,
    operator_status: MatrixRuntimeOperatorStatus,
) RuntimeStatus {
    return .{
        .sync_status = sync_status,
        .readiness = readiness,
        .operator_status = operator_status,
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

pub const DirectMessageRoute = struct {
    resolution: DirectMessageResolution,
    last_confirmed_at_ms: ?i64,
};

pub const SendResult = struct {
    destination: []u8,
    event_type: []u8,
    route_kind: SendRouteKind,
    direct_message_resolution: ?DirectMessageResolution = null,
    direct_message_route: ?DirectMessageRoute,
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

pub const MatrixRecoveryKeyTransferSummary = struct {
    format_version: u32,
    has_olm_account: bool,
    olm_session_count: u32,
    pending_olm_session_count: u32,
    megolm_inbound_count: u32,
    megolm_outbound_count: u32,
    device_key_count: u32,
    trust_payloads_present: bool,
};

test "buildRoomSummary preserves lifecycle state labels" {
    const allocator = std.testing.allocator;

    const invited = try buildRoomSummary(allocator, .{
        .room_id = "!invite:hs",
        .lifecycle_state = "invite",
        .name = "Invite Room",
        .encryption_algorithm = null,
    });
    defer invited.deinit(allocator);

    const left = try buildRoomSummary(allocator, .{
        .room_id = "!leave:hs",
        .lifecycle_state = "leave",
        .name = null,
        .encryption_algorithm = null,
    });
    defer left.deinit(allocator);

    try std.testing.expectEqualStrings("invite", invited.lifecycle_state);
    try std.testing.expectEqualStrings("leave", left.lifecycle_state);
    try std.testing.expectEqualStrings("Invite Room", invited.name.?);
}

test "buildAccountDataSummary preserves account and room scopes" {
    const allocator = std.testing.allocator;

    const account = try buildAccountDataSummary(allocator, .{
        .scope = "account",
        .room_id = null,
        .event_type = "m.direct",
        .content_json = "{\"@alice:hs\":[\"!ops:hs\"]}",
    });
    defer account.deinit(allocator);

    const room = try buildAccountDataSummary(allocator, .{
        .scope = "room",
        .room_id = "!ops:hs",
        .event_type = "m.tag",
        .content_json = "{\"tags\":{\"work\":{\"order\":0.5}}}",
    });
    defer room.deinit(allocator);

    try std.testing.expectEqualStrings("account", account.scope);
    try std.testing.expect(account.room_id == null);
    try std.testing.expectEqualStrings("room", room.scope);
    try std.testing.expectEqualStrings("!ops:hs", room.room_id.?);
}
