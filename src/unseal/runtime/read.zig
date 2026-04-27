const std = @import("std");
const std_compat = @import("compat");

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
pub const MatrixRuntimeOperatorStatus = ops_models_mod.MatrixRuntimeOperatorStatus;
pub const RuntimeStatus = ops_models_mod.RuntimeStatus;
pub const AccountDataSummary = ops_models_mod.AccountDataSummary;

fn accountDataScopeForRoomId(room_id: []const u8) struct {
    scope: []const u8,
    room_id: ?[]const u8,
} {
    if (room_id.len == 0) {
        return .{
            .scope = "account",
            .room_id = null,
        };
    }

    return .{
        .scope = "room",
        .room_id = room_id,
    };
}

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
    return try listRoomsByLifecycleState(store, allocator, "join");
}

pub inline fn listInvitedRooms(
    store: anytype,
    allocator: std.mem.Allocator,
) ![]ops_models_mod.RoomSummary {
    return try listRoomsByLifecycleState(store, allocator, "invite");
}

pub inline fn listLeftRooms(
    store: anytype,
    allocator: std.mem.Allocator,
) ![]ops_models_mod.RoomSummary {
    return try listRoomsByLifecycleState(store, allocator, "leave");
}

pub inline fn listRoomsByLifecycleState(
    store: anytype,
    allocator: std.mem.Allocator,
    lifecycle_state: []const u8,
) ![]ops_models_mod.RoomSummary {
    const rooms = try store.getRoomsByLifecycleState(allocator, lifecycle_state);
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
            .lifecycle_state = room.lifecycle_state,
            .name = room.name,
            .encryption_algorithm = room.encryption_algorithm,
        });
        try normalized.append(allocator, normalized_room);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn listRooms(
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
            .lifecycle_state = room.lifecycle_state,
            .name = room.name,
            .encryption_algorithm = room.encryption_algorithm,
        });
        try normalized.append(allocator, normalized_room);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn listAccountData(
    store: anytype,
    allocator: std.mem.Allocator,
) ![]ops_models_mod.AccountDataSummary {
    const rows = try store.getAccountDataRows(allocator);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    var normalized: std.ArrayListUnmanaged(ops_models_mod.AccountDataSummary) = .empty;
    errdefer {
        for (normalized.items) |*row| row.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rows) |row| {
        const scope = accountDataScopeForRoomId(row.room_id);
        const normalized_row = try ops_models_mod.buildAccountDataSummary(allocator, .{
            .scope = scope.scope,
            .room_id = scope.room_id,
            .event_type = row.event_type,
            .content_json = row.content_json,
        });
        try normalized.append(allocator, normalized_row);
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

pub inline fn listKnownDevices(
    store: anytype,
    allocator: std.mem.Allocator,
) ![]ops_models_mod.DeviceSummary {
    const profile = (try store.loadProfileScope(allocator)) orelse return error.MissingProfileScope;
    defer profile.deinit(allocator);

    const rows = try store.listDeviceKeysForUser(allocator, profile.user_id);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    var normalized: std.ArrayListUnmanaged(ops_models_mod.DeviceSummary) = .empty;
    errdefer {
        for (normalized.items) |*row| row.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rows) |row| {
        const normalized_row = try ops_models_mod.buildDeviceSummary(allocator, .{
            .user_id = profile.user_id,
            .device_id = row.device_id,
            .identity_key = row.identity_key,
            .signing_key = row.signing_key,
            .verified = row.verified,
            .is_current_device = std.mem.eql(u8, row.device_id, profile.device_id),
        });
        try normalized.append(allocator, normalized_row);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn listToDeviceEvents(
    store: anytype,
    allocator: std.mem.Allocator,
    filter: store_mod.ToDeviceInboxFilter,
) ![]ops_models_mod.ToDeviceSummary {
    const rows = try store.listToDeviceInboxEvents(allocator, filter);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    var normalized: std.ArrayListUnmanaged(ops_models_mod.ToDeviceSummary) = .empty;
    errdefer {
        for (normalized.items) |*row| row.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rows) |row| {
        const sync_batch = if (row.sync_batch) |value| blk: {
            if (store_mod.isSyntheticToDeviceReplayBatch(value)) break :blk null;
            break :blk value;
        } else null;
        const normalized_row = try ops_models_mod.buildToDeviceSummary(allocator, .{
            .event_type = row.event_type,
            .inner_type = row.inner_type,
            .sender = row.sender,
            .has_decrypted_payload = row.decrypted_json != null,
            .sync_batch = sync_batch,
            .transaction_id = row.transaction_id,
        });
        try normalized.append(allocator, normalized_row);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn readRoomState(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
) ![]ops_models_mod.RoomStateSummary {
    const rooms = try listRooms(store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }

    var lifecycle_state: []const u8 = "unknown";
    for (rooms) |room| {
        if (std.mem.eql(u8, room.room_id, room_id)) {
            lifecycle_state = room.lifecycle_state;
            break;
        }
    }

    const rows = try store.getRoomStateRows(allocator, room_id);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    var normalized: std.ArrayListUnmanaged(ops_models_mod.RoomStateSummary) = .empty;
    errdefer {
        for (normalized.items) |*row| row.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (rows) |row| {
        const normalized_row = try ops_models_mod.buildRoomStateSummary(allocator, .{
            .room_id = row.room_id,
            .lifecycle_state = lifecycle_state,
            .event_type = row.event_type,
            .state_key = row.state_key,
            .content_json = row.content_json,
        });
        try normalized.append(allocator, normalized_row);
    }

    return try normalized.toOwnedSlice(allocator);
}

pub inline fn readVerificationStatus(
    store: anytype,
    allocator: std.mem.Allocator,
) !ops_models_mod.VerificationStatus {
    const markers = try store.loadVerificationMarkers(allocator);
    defer markers.deinit(allocator);

    const profile = (try store.loadProfileScope(allocator)) orelse return error.MissingProfileScope;
    defer profile.deinit(allocator);

    const current_device = try store.loadDeviceKey(allocator, profile.user_id, profile.device_id);
    defer if (current_device) |device| device.deinit(allocator);

    return try ops_models_mod.buildVerificationStatus(allocator, .{
        .current_device_is_cross_signed = if (current_device) |device| device.verified else false,
        .ssss_default_key_present = markers.ssss_default_key_present,
        .recovery_key_path_available = markers.recovery_key_path_available,
        .last_verification_method = markers.last_verified_method,
        .last_verified_at_ms = markers.last_verified_at_ms,
    });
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

fn extractEventContentObject(root: std.json.ObjectMap) std.json.ObjectMap {
    if (root.get("content")) |content_value| {
        if (content_value == .object) return content_value.object;
    }
    return root;
}

fn parseRelationSummaryInput(root: std.json.ObjectMap) ?ops_models_mod.RelationSummaryInput {
    const content = extractEventContentObject(root);

    if (content.get("m.relates_to")) |relates_value| {
        if (relates_value == .object) {
            const relates = relates_value.object;
            if (relates.get("rel_type")) |rel_type_value| {
                if (rel_type_value == .string and std.mem.eql(u8, rel_type_value.string, "m.replace")) {
                    if (relates.get("event_id")) |event_id_value| {
                        if (event_id_value == .string) {
                            return .{
                                .kind = "edit",
                                .related_event_id = event_id_value.string,
                            };
                        }
                    }
                }
            }
            if (relates.get("m.in_reply_to")) |reply_value| {
                if (reply_value == .object) {
                    const reply = reply_value.object;
                    if (reply.get("event_id")) |event_id_value| {
                        if (event_id_value == .string) {
                            return .{
                                .kind = "reply",
                                .related_event_id = event_id_value.string,
                            };
                        }
                    }
                }
            }
        }
    }

    if (content.get("m.in_reply_to")) |reply_value| {
        if (reply_value == .object) {
            const reply = reply_value.object;
            if (reply.get("event_id")) |event_id_value| {
                if (event_id_value == .string) {
                    return .{
                        .kind = "reply",
                        .related_event_id = event_id_value.string,
                    };
                }
            }
        }
    }

    return null;
}

fn buildHistoryEventFromStoredEvent(
    allocator: std.mem.Allocator,
    room_id: []const u8,
    event: store_mod.StoredEvent,
    receipt_rows: []const store_mod.RoomReceiptRow,
) !ops_models_mod.HistoryEvent {
    const normalized_content_json = event.decrypted_json orelse event.content_json;
    const receipt_summary = if (receipt_rows.len > 0) blk: {
        break :blk ops_models_mod.ReceiptSummaryInput{
            .receipt_count = @intCast(receipt_rows.len),
            .latest_user_id = receipt_rows[0].user_id,
            .latest_receipt_type = receipt_rows[0].receipt_type,
            .latest_receipt_ts = receipt_rows[0].receipt_ts,
        };
    } else null;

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
                .receipt_summary = receipt_summary,
            });
        },
    };
    defer parsed.deinit();

    var body_value: ?[]const u8 = null;
    var message_type_value: ?[]const u8 = null;
    if (expectObjectValue(parsed.value)) |root| {
        const content = extractEventContentObject(root);
        if (content.get("body")) |body_json| {
            body_value = expectStringValue(body_json) catch null;
        }
        if (content.get("msgtype")) |msgtype_json| {
            message_type_value = expectStringValue(msgtype_json) catch null;
        }
    } else |_| {}

    var relation_summary: ?ops_models_mod.RelationSummaryInput = null;
    if (expectObjectValue(parsed.value)) |root| {
        relation_summary = parseRelationSummaryInput(root);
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
        .receipt_summary = receipt_summary,
        .relation_summary = relation_summary,
    });
}

const ReceiptRange = struct {
    start: usize,
    len: usize,
};

fn buildRoomReceiptIndex(
    allocator: std.mem.Allocator,
    receipt_rows: []const store_mod.RoomReceiptRow,
) !std.StringHashMapUnmanaged(ReceiptRange) {
    var receipt_index: std.StringHashMapUnmanaged(ReceiptRange) = .empty;
    errdefer receipt_index.deinit(allocator);

    var i: usize = 0;
    while (i < receipt_rows.len) {
        const event_id = receipt_rows[i].event_id;
        const start = i;
        i += 1;
        while (i < receipt_rows.len and std.mem.eql(u8, receipt_rows[i].event_id, event_id)) {
            i += 1;
        }
        try receipt_index.put(allocator, event_id, .{
            .start = start,
            .len = i - start,
        });
    }

    return receipt_index;
}

fn normalizeRoomHistoryFromEvents(
    store: anytype,
    allocator: std.mem.Allocator,
    room_id: []const u8,
    events: []const store_mod.StoredEvent,
) ![]ops_models_mod.HistoryEvent {
    const receipt_rows = try store.getRoomReceiptRowsForRoom(allocator, room_id);
    defer {
        for (receipt_rows) |*row| row.deinit(allocator);
        allocator.free(receipt_rows);
    }

    var receipt_index = try buildRoomReceiptIndex(allocator, receipt_rows);
    defer receipt_index.deinit(allocator);

    var normalized: std.ArrayListUnmanaged(ops_models_mod.HistoryEvent) = .empty;
    errdefer {
        for (normalized.items) |*event| event.deinit(allocator);
        normalized.deinit(allocator);
    }

    for (events) |event| {
        const receipt_rows_for_event = if (receipt_index.get(event.event_id)) |range|
            receipt_rows[range.start .. range.start + range.len]
        else
            receipt_rows[0..0];

        const normalized_event = try buildHistoryEventFromStoredEvent(allocator, room_id, event, receipt_rows_for_event);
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

    const normalized = try normalizeRoomHistoryFromEvents(store, allocator, room_id, events);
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

    const operator_status = try readRuntimeOperatorStatus(store, allocator);
    errdefer operator_status.deinit(allocator);

    return ops_models_mod.buildRuntimeStatus(sync_status, readiness, operator_status);
}

pub inline fn readRuntimeOperatorStatus(
    store: anytype,
    allocator: std.mem.Allocator,
) !MatrixRuntimeOperatorStatus {
    const verification_status = try readVerificationStatus(store, allocator);
    errdefer verification_status.deinit(allocator);

    const recovery_mode_markers = try store.loadRecoveryModeMarkers(allocator);
    defer recovery_mode_markers.deinit(allocator);

    const confidence_markers = try store.loadRuntimeConfidenceMarkers(allocator);
    defer confidence_markers.deinit(allocator);

    const device_key_refresh_failure_markers = try store.loadDeviceKeyRefreshFailure(allocator);
    defer device_key_refresh_failure_markers.deinit(allocator);

    const room_key_backup_status_markers = try store.loadRoomKeyBackupStatus(allocator);
    defer room_key_backup_status_markers.deinit(allocator);

    const room_key_activity_markers = try store.loadRoomKeyActivityMarkers();
    const pending_undecryptable_room_events = try store.countPendingUndecryptableRoomEvents();
    const pending_to_device_key_events = try store.countToDeviceKeyMaterialEvents();
    const receipt_count = try store.countRoomReceipts();
    const latest_receipt = try store.loadLatestRoomReceipt(allocator);
    defer if (latest_receipt) |receipt| receipt.deinit(allocator);
    const confidence = try ops_models_mod.buildMatrixRuntimeConfidenceStatus(allocator, .{
        .sync_token_snapshot = confidence_markers.sync_token_snapshot,
        .last_successful_sync_at_ms = confidence_markers.last_successful_sync_at_ms,
        .last_sync_failure_at_ms = confidence_markers.last_sync_failure_at_ms,
        .last_sync_failure_error_name = confidence_markers.last_sync_failure_error_name,
        .last_sync_failure_error_message = confidence_markers.last_sync_failure_error_message,
        .consecutive_sync_failures = confidence_markers.consecutive_sync_failures,
        .last_recovery_at_ms = confidence_markers.last_recovery_at_ms,
        .daemon_start_at_ms = confidence_markers.daemon_start_at_ms,
        .continuity_generation = confidence_markers.continuity_generation,
    });
    errdefer confidence.deinit(allocator);
    const recovery_status = try ops_models_mod.buildMatrixRuntimeRecoveryStatus(allocator, .{
        .recovery_needed = recovery_mode_markers.recovery_needed,
        .recovery_reason = recovery_mode_markers.recovery_reason,
    });
    errdefer recovery_status.deinit(allocator);
    const room_key_backup_status = try ops_models_mod.buildMatrixRuntimeRoomKeyBackupStatus(allocator, .{
        .version = room_key_backup_status_markers.version,
        .public_key = room_key_backup_status_markers.public_key,
        .trusted = room_key_backup_status_markers.trusted,
        .enabled = room_key_backup_status_markers.enabled,
        .last_error = room_key_backup_status_markers.last_error,
    });
    errdefer room_key_backup_status.deinit(allocator);
    const device_key_refresh_failure = try ops_models_mod.buildMatrixRuntimeDeviceKeyRefreshFailureStatus(allocator, .{
        .last_failed_at_ms = device_key_refresh_failure_markers.last_failed_at_ms,
        .user_id = device_key_refresh_failure_markers.user_id,
        .error_name = device_key_refresh_failure_markers.error_name,
        .error_message = device_key_refresh_failure_markers.error_message,
    });
    errdefer device_key_refresh_failure.deinit(allocator);
    const receipt_status = try ops_models_mod.buildMatrixRuntimeReceiptStatus(allocator, .{
        .receipt_count = receipt_count,
        .latest_room_id = if (latest_receipt) |receipt| receipt.room_id else null,
        .latest_event_id = if (latest_receipt) |receipt| receipt.event_id else null,
        .latest_user_id = if (latest_receipt) |receipt| receipt.user_id else null,
        .latest_receipt_type = if (latest_receipt) |receipt| receipt.receipt_type else null,
        .latest_receipt_ts = if (latest_receipt) |receipt| receipt.receipt_ts else null,
    });
    errdefer receipt_status.deinit(allocator);

    return .{
        .verification_status = verification_status,
        .recovery_status = recovery_status,
        .room_key_backup_status = room_key_backup_status,
        .confidence = confidence,
        .pending_undecryptable_room_events = pending_undecryptable_room_events,
        .pending_to_device_key_events = pending_to_device_key_events,
        .device_key_refresh_failure = device_key_refresh_failure,
        .room_key_activity = .{
            .last_import_at_ms = room_key_activity_markers.last_import_at_ms,
            .last_request_at_ms = room_key_activity_markers.last_request_at_ms,
            .last_withheld_at_ms = room_key_activity_markers.last_withheld_at_ms,
        },
        .receipt_status = receipt_status,
    };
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
    return try readMatrixRuntimeHealthAt(store, allocator, std_compat.time.milliTimestamp());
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
    return try readMatrixRuntimeReadinessAt(store, allocator, std_compat.time.milliTimestamp());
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
    to_device_rows: []store_mod.ToDeviceInboxRow = &[_]store_mod.ToDeviceInboxRow{},
    room_state_rows: []store_mod.RoomStateRow = &[_]store_mod.RoomStateRow{},
    account_data_rows: []store_mod.AccountDataRow = &[_]store_mod.AccountDataRow{},
    receipt_rows: []store_mod.RoomReceiptRow = &[_]store_mod.RoomReceiptRow{},
    receipt_room_query_count: usize = 0,
    profile_scope: ?store_mod.ProfileScope,
    device_keys: []store_mod.UserDeviceKeyRow,
    verification_markers: store_mod.VerificationMarkers,
    recovery_mode_markers: store_mod.RecoveryModeMarkers = .{
        .recovery_needed = false,
        .recovery_reason = null,
    },
    device_key_refresh_failure: store_mod.DeviceKeyRefreshFailureMarkers = .{
        .last_failed_at_ms = null,
        .user_id = null,
        .error_name = null,
        .error_message = null,
    },
    room_key_backup_status: store_mod.RoomKeyBackupStatus = .{
        .version = null,
        .public_key = null,
        .trusted = false,
        .enabled = false,
        .last_error = null,
    },
    room_key_activity: store_mod.RoomKeyActivityMarkers = .{
        .last_import_at_ms = null,
        .last_request_at_ms = null,
        .last_withheld_at_ms = null,
    },
    runtime_confidence: store_mod.RuntimeConfidenceSnapshot = .{
        .sync_token_snapshot = null,
        .last_successful_sync_at_ms = null,
        .last_sync_failure_at_ms = null,
        .last_sync_failure_error_name = null,
        .last_sync_failure_error_message = null,
        .consecutive_sync_failures = 0,
        .last_recovery_at_ms = null,
        .daemon_start_at_ms = null,
        .continuity_generation = null,
    },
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
        for (self.to_device_rows) |*row| row.deinit(self.allocator);
        self.allocator.free(self.to_device_rows);
        for (self.room_state_rows) |*row| row.deinit(self.allocator);
        self.allocator.free(self.room_state_rows);
        for (self.account_data_rows) |*row| row.deinit(self.allocator);
        self.allocator.free(self.account_data_rows);
        for (self.receipt_rows) |*row| row.deinit(self.allocator);
        self.allocator.free(self.receipt_rows);
        if (self.profile_scope) |*scope| scope.deinit(self.allocator);
        for (self.device_keys) |*device| device.deinit(self.allocator);
        self.allocator.free(self.device_keys);
        self.verification_markers.deinit(self.allocator);
        self.recovery_mode_markers.deinit(self.allocator);
        self.device_key_refresh_failure.deinit(self.allocator);
        self.room_key_backup_status.deinit(self.allocator);
        self.runtime_confidence.deinit(self.allocator);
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
            .lifecycle_state = try self.allocator.dupe(u8, room.lifecycle_state),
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

    fn cloneToDeviceRow(self: *FakeRuntimeStore, row: store_mod.ToDeviceInboxRow) !store_mod.ToDeviceInboxRow {
        const event_type = try self.allocator.dupe(u8, row.event_type);
        errdefer self.allocator.free(event_type);
        const inner_type = if (row.inner_type) |value| blk: {
            const copy = try self.allocator.dupe(u8, value);
            break :blk copy;
        } else null;
        errdefer if (inner_type) |value| self.allocator.free(value);
        const sender = try self.allocator.dupe(u8, row.sender);
        errdefer self.allocator.free(sender);
        const content_json = try self.allocator.dupe(u8, row.content_json);
        errdefer self.allocator.free(content_json);
        const decrypted_json = if (row.decrypted_json) |value| blk: {
            const copy = try self.allocator.dupe(u8, value);
            break :blk copy;
        } else null;
        errdefer if (decrypted_json) |value| self.allocator.free(value);
        const sync_batch = if (row.sync_batch) |value| blk: {
            const copy = try self.allocator.dupe(u8, value);
            break :blk copy;
        } else null;
        errdefer if (sync_batch) |value| self.allocator.free(value);
        const transaction_id = if (row.transaction_id) |value| blk: {
            const copy = try self.allocator.dupe(u8, value);
            break :blk copy;
        } else null;
        errdefer if (transaction_id) |value| self.allocator.free(value);

        return .{
            .journal_id = row.journal_id,
            .event_type = event_type,
            .inner_type = inner_type,
            .sender = sender,
            .content_json = content_json,
            .decrypted_json = decrypted_json,
            .sync_batch = sync_batch,
            .sync_batch_index = row.sync_batch_index,
            .received_at = row.received_at,
            .transaction_id = transaction_id,
        };
    }

    fn cloneRoomState(self: *FakeRuntimeStore, row: store_mod.RoomStateRow) !store_mod.RoomStateRow {
        const room_id = try self.allocator.dupe(u8, row.room_id);
        errdefer self.allocator.free(room_id);
        const event_type = try self.allocator.dupe(u8, row.event_type);
        errdefer self.allocator.free(event_type);
        const state_key = try self.allocator.dupe(u8, row.state_key);
        errdefer self.allocator.free(state_key);
        const content_json = try self.allocator.dupe(u8, row.content_json);
        errdefer self.allocator.free(content_json);

        return .{
            .room_id = room_id,
            .event_type = event_type,
            .state_key = state_key,
            .content_json = content_json,
        };
    }

    fn cloneAccountData(self: *FakeRuntimeStore, row: store_mod.AccountDataRow) !store_mod.AccountDataRow {
        const room_id = try self.allocator.dupe(u8, row.room_id);
        errdefer self.allocator.free(room_id);
        const event_type = try self.allocator.dupe(u8, row.event_type);
        errdefer self.allocator.free(event_type);
        const content_json = try self.allocator.dupe(u8, row.content_json);
        errdefer self.allocator.free(content_json);

        return .{
            .room_id = room_id,
            .event_type = event_type,
            .content_json = content_json,
        };
    }

    fn cloneReceiptRow(self: *FakeRuntimeStore, row: store_mod.RoomReceiptRow) !store_mod.RoomReceiptRow {
        const room_id = try self.allocator.dupe(u8, row.room_id);
        errdefer self.allocator.free(room_id);
        const event_id = try self.allocator.dupe(u8, row.event_id);
        errdefer self.allocator.free(event_id);
        const user_id = try self.allocator.dupe(u8, row.user_id);
        errdefer self.allocator.free(user_id);
        const receipt_type = try self.allocator.dupe(u8, row.receipt_type);
        errdefer self.allocator.free(receipt_type);
        return .{
            .room_id = room_id,
            .event_id = event_id,
            .user_id = user_id,
            .receipt_type = receipt_type,
            .receipt_ts = row.receipt_ts,
            .received_at_ms = row.received_at_ms,
        };
    }

    fn cloneDeviceKey(self: *FakeRuntimeStore, device: store_mod.UserDeviceKeyRow) !store_mod.UserDeviceKeyRow {
        const device_id = try self.allocator.dupe(u8, device.device_id);
        errdefer self.allocator.free(device_id);
        const identity_key = try self.allocator.dupe(u8, device.identity_key);
        errdefer self.allocator.free(identity_key);
        const signing_key = try self.allocator.dupe(u8, device.signing_key);
        errdefer self.allocator.free(signing_key);
        const keys_json = try self.allocator.dupe(u8, device.keys_json);
        errdefer self.allocator.free(keys_json);
        return .{
            .device_id = device_id,
            .identity_key = identity_key,
            .signing_key = signing_key,
            .keys_json = keys_json,
            .verified = device.verified,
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

    fn getRoomsByLifecycleState(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        lifecycle_state: []const u8,
    ) ![]store_mod.RoomRow {
        var rooms: std.ArrayListUnmanaged(store_mod.RoomRow) = .empty;
        errdefer {
            for (rooms.items) |*room| room.deinit(allocator);
            rooms.deinit(allocator);
        }

        for (self.rooms) |room| {
            if (!std.mem.eql(u8, room.lifecycle_state, lifecycle_state)) continue;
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

    fn listToDeviceInboxEvents(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        filter: store_mod.ToDeviceInboxFilter,
    ) ![]store_mod.ToDeviceInboxRow {
        var rows: std.ArrayListUnmanaged(store_mod.ToDeviceInboxRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        for (self.to_device_rows) |row| {
            if (filter.event_type) |event_type| {
                if (!std.mem.eql(u8, event_type, row.event_type)) continue;
            }
            if (filter.transaction_id) |transaction_id| {
                if (row.transaction_id == null or !std.mem.eql(u8, transaction_id, row.transaction_id.?)) continue;
            }
            if (filter.sender) |sender| {
                if (!std.mem.eql(u8, sender, row.sender)) continue;
            }
            if (filter.inner_type) |inner_type| {
                if (row.inner_type == null or !std.mem.eql(u8, inner_type, row.inner_type.?)) continue;
            }
            try rows.append(allocator, try self.cloneToDeviceRow(row));
        }

        return try rows.toOwnedSlice(allocator);
    }

    fn getRoomStateRows(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) ![]store_mod.RoomStateRow {
        var rows: std.ArrayListUnmanaged(store_mod.RoomStateRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        for (self.room_state_rows) |row| {
            if (!std.mem.eql(u8, room_id, row.room_id)) continue;
            try rows.append(allocator, try self.cloneRoomState(row));
        }

        return try rows.toOwnedSlice(allocator);
    }

    fn getRoomReceiptRowsForEvent(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
        event_id: []const u8,
    ) ![]store_mod.RoomReceiptRow {
        var rows: std.ArrayListUnmanaged(store_mod.RoomReceiptRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        for (self.receipt_rows) |row| {
            if (!std.mem.eql(u8, room_id, row.room_id)) continue;
            if (!std.mem.eql(u8, event_id, row.event_id)) continue;
            try rows.append(allocator, try self.cloneReceiptRow(row));
        }

        return try rows.toOwnedSlice(allocator);
    }

    fn getRoomReceiptRowsForRoom(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        room_id: []const u8,
    ) ![]store_mod.RoomReceiptRow {
        self.receipt_room_query_count += 1;
        var rows: std.ArrayListUnmanaged(store_mod.RoomReceiptRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        for (self.receipt_rows) |row| {
            if (!std.mem.eql(u8, room_id, row.room_id)) continue;
            try rows.append(allocator, try self.cloneReceiptRow(row));
        }

        return try rows.toOwnedSlice(allocator);
    }

    fn loadLatestRoomReceipt(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !?store_mod.RoomReceiptRow {
        _ = allocator;
        if (self.receipt_rows.len == 0) return null;
        var latest: store_mod.RoomReceiptRow = self.receipt_rows[0];
        for (self.receipt_rows[1..]) |row| {
            if (row.receipt_ts > latest.receipt_ts or
                (row.receipt_ts == latest.receipt_ts and row.received_at_ms > latest.received_at_ms))
            {
                latest = row;
            }
        }
        return try self.cloneReceiptRow(latest);
    }

    fn countRoomReceipts(self: *FakeRuntimeStore) !u32 {
        return @as(u32, @intCast(self.receipt_rows.len));
    }

    fn getAccountDataRows(self: *FakeRuntimeStore, allocator: std.mem.Allocator) ![]store_mod.AccountDataRow {
        var rows: std.ArrayListUnmanaged(store_mod.AccountDataRow) = .empty;
        errdefer {
            for (rows.items) |*row| row.deinit(allocator);
            rows.deinit(allocator);
        }

        for (self.account_data_rows) |row| {
            try rows.append(allocator, try self.cloneAccountData(row));
        }

        return try rows.toOwnedSlice(allocator);
    }

    fn loadProfileScope(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !?store_mod.ProfileScope {
        return if (self.profile_scope) |scope| blk: {
            const homeserver = try allocator.dupe(u8, scope.homeserver);
            errdefer allocator.free(homeserver);
            const user_id = try allocator.dupe(u8, scope.user_id);
            errdefer allocator.free(user_id);
            const device_id = try allocator.dupe(u8, scope.device_id);
            errdefer allocator.free(device_id);
            break :blk .{
                .homeserver = homeserver,
                .user_id = user_id,
                .device_id = device_id,
            };
        } else null;
    }

    fn listDeviceKeysForUser(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        user_id: []const u8,
    ) ![]store_mod.UserDeviceKeyRow {
        _ = user_id;
        var device_keys: std.ArrayListUnmanaged(store_mod.UserDeviceKeyRow) = .empty;
        errdefer {
            for (device_keys.items) |*device| device.deinit(allocator);
            device_keys.deinit(allocator);
        }

        for (self.device_keys) |device| {
            try device_keys.append(allocator, try self.cloneDeviceKey(device));
        }

        return try device_keys.toOwnedSlice(allocator);
    }

    fn loadDeviceKey(
        self: *FakeRuntimeStore,
        allocator: std.mem.Allocator,
        user_id: []const u8,
        device_id: []const u8,
    ) !?store_mod.DeviceKeyRow {
        _ = user_id;
        for (self.device_keys) |device| {
            if (!std.mem.eql(u8, device.device_id, device_id)) continue;
            const identity_key = try allocator.dupe(u8, device.identity_key);
            errdefer allocator.free(identity_key);
            const signing_key = try allocator.dupe(u8, device.signing_key);
            errdefer allocator.free(signing_key);
            const keys_json = try allocator.dupe(u8, device.keys_json);
            errdefer allocator.free(keys_json);
            return .{
                .identity_key = identity_key,
                .signing_key = signing_key,
                .keys_json = keys_json,
                .verified = device.verified,
            };
        }
        return null;
    }

    fn loadVerificationMarkers(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.VerificationMarkers {
        return .{
            .last_verified_method = if (self.verification_markers.last_verified_method) |value| try allocator.dupe(u8, value) else null,
            .last_verified_at_ms = self.verification_markers.last_verified_at_ms,
            .ssss_default_key_present = self.verification_markers.ssss_default_key_present,
            .recovery_key_path_available = self.verification_markers.recovery_key_path_available,
        };
    }

    fn loadRecoveryModeMarkers(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.RecoveryModeMarkers {
        return .{
            .recovery_needed = self.recovery_mode_markers.recovery_needed,
            .recovery_reason = if (self.recovery_mode_markers.recovery_reason) |value| try allocator.dupe(u8, value) else null,
        };
    }

    fn loadDeviceKeyRefreshFailure(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.DeviceKeyRefreshFailureMarkers {
        return .{
            .last_failed_at_ms = self.device_key_refresh_failure.last_failed_at_ms,
            .user_id = if (self.device_key_refresh_failure.user_id) |value| try allocator.dupe(u8, value) else null,
            .error_name = if (self.device_key_refresh_failure.error_name) |value| try allocator.dupe(u8, value) else null,
            .error_message = if (self.device_key_refresh_failure.error_message) |value| try allocator.dupe(u8, value) else null,
        };
    }

    fn loadRoomKeyBackupStatus(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.RoomKeyBackupStatus {
        return .{
            .version = if (self.room_key_backup_status.version) |value| try allocator.dupe(u8, value) else null,
            .public_key = if (self.room_key_backup_status.public_key) |value| try allocator.dupe(u8, value) else null,
            .trusted = self.room_key_backup_status.trusted,
            .enabled = self.room_key_backup_status.enabled,
            .last_error = if (self.room_key_backup_status.last_error) |value| try allocator.dupe(u8, value) else null,
        };
    }

    fn loadRoomKeyActivityMarkers(self: *FakeRuntimeStore) !store_mod.RoomKeyActivityMarkers {
        return self.room_key_activity;
    }

    fn countPendingUndecryptableRoomEvents(self: *FakeRuntimeStore) !u32 {
        var count: u32 = 0;
        for (self.events) |event| {
            if (!std.mem.eql(u8, event.event_type, "m.room.encrypted")) continue;
            if (event.decrypted_json != null) continue;
            count += 1;
        }
        return count;
    }

    fn countToDeviceKeyMaterialEvents(self: *FakeRuntimeStore) !u32 {
        var count: u32 = 0;
        for (self.to_device_rows) |row| {
            const is_key_event = std.mem.eql(u8, row.event_type, "m.room_key") or
                std.mem.eql(u8, row.event_type, "m.forwarded_room_key") or
                (row.inner_type != null and (std.mem.eql(u8, row.inner_type.?, "m.room_key") or std.mem.eql(u8, row.inner_type.?, "m.forwarded_room_key")));
            if (is_key_event and row.decrypted_json == null) count += 1;
        }
        return count;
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

    fn loadRuntimeConfidenceMarkers(self: *FakeRuntimeStore, allocator: std.mem.Allocator) !store_mod.RuntimeConfidenceSnapshot {
        return .{
            .sync_token_snapshot = if (self.runtime_confidence.sync_token_snapshot) |value| try allocator.dupe(u8, value) else null,
            .last_successful_sync_at_ms = self.runtime_confidence.last_successful_sync_at_ms,
            .last_sync_failure_at_ms = self.runtime_confidence.last_sync_failure_at_ms,
            .last_sync_failure_error_name = if (self.runtime_confidence.last_sync_failure_error_name) |value| try allocator.dupe(u8, value) else null,
            .last_sync_failure_error_message = if (self.runtime_confidence.last_sync_failure_error_message) |value| try allocator.dupe(u8, value) else null,
            .consecutive_sync_failures = self.runtime_confidence.consecutive_sync_failures,
            .last_recovery_at_ms = self.runtime_confidence.last_recovery_at_ms,
            .daemon_start_at_ms = self.runtime_confidence.daemon_start_at_ms,
            .continuity_generation = self.runtime_confidence.continuity_generation,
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
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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

test "Matrix read runtime helpers attach reply and receipt summaries to history" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = try allocator.alloc(store_mod.StoredEvent, 2),
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
        .sync_token = null,
        .last_successful_sync_at_ms = null,
        .health = .{
            .last_success_at = null,
            .last_failure_at = null,
            .failure_error_name = null,
            .failure_error_message = null,
            .consecutive_failures = 0,
        },
        .receipt_rows = try allocator.alloc(store_mod.RoomReceiptRow, 1),
    };
    defer fake_store.deinit();

    fake_store.events[0] = .{
        .event_id = try allocator.dupe(u8, "$ev1"),
        .sender = try allocator.dupe(u8, "@alice:hs"),
        .event_type = try allocator.dupe(u8, "m.room.message"),
        .content_json = try allocator.dupe(u8, "{\"body\":\"hello\",\"msgtype\":\"m.text\",\"m.relates_to\":{\"m.in_reply_to\":{\"event_id\":\"$root\"}}}"),
        .decrypted_json = null,
        .origin_server_ts = 100,
    };
    fake_store.events[1] = .{
        .event_id = try allocator.dupe(u8, "$ev2"),
        .sender = try allocator.dupe(u8, "@carol:hs"),
        .event_type = try allocator.dupe(u8, "m.room.message"),
        .content_json = try allocator.dupe(u8, "{\"body\":\"second\",\"msgtype\":\"m.text\"}"),
        .decrypted_json = null,
        .origin_server_ts = 200,
    };
    fake_store.receipt_rows[0] = .{
        .room_id = try allocator.dupe(u8, "!alpha:hs"),
        .event_id = try allocator.dupe(u8, "$ev1"),
        .user_id = try allocator.dupe(u8, "@bob:hs"),
        .receipt_type = try allocator.dupe(u8, "m.read"),
        .receipt_ts = 1234,
        .received_at_ms = 1235,
    };

    const history = try readNormalizedRoomHistory(&fake_store, allocator, "!alpha:hs", 10);
    defer {
        for (history) |*event| event.deinit(allocator);
        allocator.free(history);
    }

    try std.testing.expectEqual(@as(usize, 2), history.len);
    try std.testing.expectEqual(@as(usize, 1), fake_store.receipt_room_query_count);

    var saw_ev1 = false;
    var saw_ev2 = false;
    for (history) |event| {
        if (std.mem.eql(u8, event.event_id, "$ev1")) {
            saw_ev1 = true;
            try std.testing.expectEqualStrings("reply", event.relation_summary.kind.?);
            try std.testing.expectEqualStrings("$root", event.relation_summary.related_event_id.?);
            try std.testing.expectEqual(@as(u32, 1), event.receipt_summary.receipt_count);
            try std.testing.expectEqualStrings("@bob:hs", event.receipt_summary.latest_user_id.?);
            try std.testing.expectEqualStrings("m.read", event.receipt_summary.latest_receipt_type.?);
            try std.testing.expectEqual(@as(i64, 1234), event.receipt_summary.latest_receipt_ts.?);
        } else if (std.mem.eql(u8, event.event_id, "$ev2")) {
            saw_ev2 = true;
            try std.testing.expectEqual(@as(u32, 0), event.receipt_summary.receipt_count);
            try std.testing.expect(event.relation_summary.kind == null);
            try std.testing.expect(event.relation_summary.related_event_id == null);
        }
    }
    try std.testing.expect(saw_ev1);
    try std.testing.expect(saw_ev2);
}

test "Matrix read runtime helpers normalize room and member summaries" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = try allocator.alloc(store_mod.RoomRow, 3),
        .members = try allocator.alloc(store_mod.RoomMemberRow, 1),
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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
        .lifecycle_state = try allocator.dupe(u8, "join"),
        .name = try allocator.dupe(u8, "Alpha"),
        .encryption_algorithm = try allocator.dupe(u8, "m.megolm.v1.aes-sha2"),
    };
    fake_store.rooms[1] = .{
        .room_id = try allocator.dupe(u8, "!beta:hs"),
        .lifecycle_state = try allocator.dupe(u8, "invite"),
        .name = try allocator.dupe(u8, "Beta"),
        .encryption_algorithm = null,
    };
    fake_store.rooms[2] = .{
        .room_id = try allocator.dupe(u8, "!gamma:hs"),
        .lifecycle_state = try allocator.dupe(u8, "leave"),
        .name = null,
        .encryption_algorithm = null,
    };
    fake_store.members[0] = .{
        .user_id = try allocator.dupe(u8, "@alice:hs"),
        .membership = try allocator.dupe(u8, "join"),
        .display_name = try allocator.dupe(u8, "Alice"),
    };

    const rooms = try listRooms(&fake_store, allocator);
    defer {
        for (rooms) |*room| room.deinit(allocator);
        allocator.free(rooms);
    }
    try std.testing.expectEqual(@as(usize, 3), rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", rooms[0].room_id);
    try std.testing.expectEqualStrings("join", rooms[0].lifecycle_state);
    try std.testing.expectEqualStrings("Alpha", rooms[0].name.?);
    try std.testing.expectEqualStrings("m.megolm.v1.aes-sha2", rooms[0].encryption_algorithm.?);
    try std.testing.expectEqualStrings("!beta:hs", rooms[1].room_id);
    try std.testing.expectEqualStrings("invite", rooms[1].lifecycle_state);
    try std.testing.expectEqualStrings("!gamma:hs", rooms[2].room_id);
    try std.testing.expectEqualStrings("leave", rooms[2].lifecycle_state);

    const joined_rooms = try listJoinedRooms(&fake_store, allocator);
    defer {
        for (joined_rooms) |*room| room.deinit(allocator);
        allocator.free(joined_rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), joined_rooms.len);
    try std.testing.expectEqualStrings("!alpha:hs", joined_rooms[0].room_id);

    const invited_rooms = try listInvitedRooms(&fake_store, allocator);
    defer {
        for (invited_rooms) |*room| room.deinit(allocator);
        allocator.free(invited_rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), invited_rooms.len);
    try std.testing.expectEqualStrings("!beta:hs", invited_rooms[0].room_id);

    const left_rooms = try listLeftRooms(&fake_store, allocator);
    defer {
        for (left_rooms) |*room| room.deinit(allocator);
        allocator.free(left_rooms);
    }
    try std.testing.expectEqual(@as(usize, 1), left_rooms.len);
    try std.testing.expectEqualStrings("!gamma:hs", left_rooms[0].room_id);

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

test "Matrix read runtime helpers normalize account data rows" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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

    fake_store.account_data_rows = try allocator.alloc(store_mod.AccountDataRow, 2);
    fake_store.account_data_rows[0] = .{
        .room_id = try allocator.dupe(u8, ""),
        .event_type = try allocator.dupe(u8, "m.direct"),
        .content_json = try allocator.dupe(u8, "{\"@alice:hs\":[\"!ops:hs\"]}"),
    };
    fake_store.account_data_rows[1] = .{
        .room_id = try allocator.dupe(u8, "!ops:hs"),
        .event_type = try allocator.dupe(u8, "m.tag"),
        .content_json = try allocator.dupe(u8, "{\"tags\":{\"work\":{\"order\":0.5}}}"),
    };

    const rows = try listAccountData(&fake_store, allocator);
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("account", rows[0].scope);
    try std.testing.expect(rows[0].room_id == null);
    try std.testing.expectEqualStrings("room", rows[1].scope);
    try std.testing.expectEqualStrings("!ops:hs", rows[1].room_id.?);
    try std.testing.expectEqualStrings("m.tag", rows[1].event_type);
}

test "Matrix read runtime helpers normalize filtered to-device inbox rows" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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

    fake_store.to_device_rows = try allocator.alloc(store_mod.ToDeviceInboxRow, 2);
    fake_store.to_device_rows[0] = .{
        .journal_id = 1,
        .event_type = try allocator.dupe(u8, "m.key.verification.key"),
        .inner_type = try allocator.dupe(u8, "m.room_key"),
        .sender = try allocator.dupe(u8, "@alice:hs"),
        .content_json = try allocator.dupe(u8, "{\"ciphertext\":\"one\"}"),
        .decrypted_json = try allocator.dupe(u8, "{\"type\":\"m.room_key\"}"),
        .sync_batch = try allocator.dupe(u8, "sync-1"),
        .sync_batch_index = 1,
        .received_at = 100,
        .transaction_id = try allocator.dupe(u8, "txn-1"),
    };
    fake_store.to_device_rows[1] = .{
        .journal_id = 2,
        .event_type = try allocator.dupe(u8, "m.key.verification.key"),
        .inner_type = try allocator.dupe(u8, "m.forwarded_room_key"),
        .sender = try allocator.dupe(u8, "@alice:hs"),
        .content_json = try allocator.dupe(u8, "{\"ciphertext\":\"two\"}"),
        .decrypted_json = null,
        .sync_batch = try allocator.dupe(u8, "sync-1"),
        .sync_batch_index = 2,
        .received_at = 200,
        .transaction_id = try allocator.dupe(u8, "txn-2"),
    };

    const rows = try listToDeviceEvents(&fake_store, allocator, .{ .inner_type = "m.room_key" });
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("m.key.verification.key", rows[0].event_type);
    try std.testing.expectEqualStrings("m.room_key", rows[0].inner_type.?);
    try std.testing.expect(rows[0].has_decrypted_payload);
    try std.testing.expectEqualStrings("txn-1", rows[0].transaction_id.?);
}

test "Matrix read runtime helpers hide synthetic to-device replay keys" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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

    fake_store.to_device_rows = try allocator.alloc(store_mod.ToDeviceInboxRow, 1);
    fake_store.to_device_rows[0] = .{
        .journal_id = 1,
        .event_type = try allocator.dupe(u8, "m.d2d"),
        .inner_type = null,
        .sender = try allocator.dupe(u8, "@alice:hs"),
        .content_json = try allocator.dupe(u8, "{\"task\":\"progress\"}"),
        .decrypted_json = null,
        .sync_batch = try allocator.dupe(u8, "__nosync__:abc123"),
        .sync_batch_index = 0,
        .received_at = 100,
        .transaction_id = null,
    };

    const rows = try listToDeviceEvents(&fake_store, allocator, .{});
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expect(rows[0].sync_batch == null);
}

test "Matrix read runtime helpers normalize room state rows" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = try allocator.alloc(store_mod.RoomRow, 1),
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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
        .room_id = try allocator.dupe(u8, "!ops:hs"),
        .lifecycle_state = try allocator.dupe(u8, "leave"),
        .name = try allocator.dupe(u8, "Ops"),
        .encryption_algorithm = null,
    };
    fake_store.room_state_rows = try allocator.alloc(store_mod.RoomStateRow, 2);
    fake_store.room_state_rows[0] = .{
        .room_id = try allocator.dupe(u8, "!ops:hs"),
        .event_type = try allocator.dupe(u8, "m.room.encryption"),
        .state_key = try allocator.dupe(u8, ""),
        .content_json = try allocator.dupe(u8, "{\"algorithm\":\"m.megolm.v1.aes-sha2\"}"),
    };
    fake_store.room_state_rows[1] = .{
        .room_id = try allocator.dupe(u8, "!ops:hs"),
        .event_type = try allocator.dupe(u8, "m.room.name"),
        .state_key = try allocator.dupe(u8, ""),
        .content_json = try allocator.dupe(u8, "{\"name\":\"Ops\"}"),
    };

    const rows = try readRoomState(&fake_store, allocator, "!ops:hs");
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 2), rows.len);
    try std.testing.expectEqualStrings("leave", rows[0].lifecycle_state);
    try std.testing.expectEqualStrings("m.room.encryption", rows[0].event_type);
    try std.testing.expectEqualStrings("leave", rows[1].lifecycle_state);
    try std.testing.expectEqualStrings("m.room.name", rows[1].event_type);
    try std.testing.expectEqualStrings("{\"name\":\"Ops\"}", rows[1].content_json);
}

test "Matrix read runtime helpers mark missing room lifecycle as unknown" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = null,
        .device_keys = &[_]store_mod.UserDeviceKeyRow{},
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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

    fake_store.room_state_rows = try allocator.alloc(store_mod.RoomStateRow, 1);
    fake_store.room_state_rows[0] = .{
        .room_id = try allocator.dupe(u8, "!missing:hs"),
        .event_type = try allocator.dupe(u8, "m.room.member"),
        .state_key = try allocator.dupe(u8, "@alice:hs"),
        .content_json = try allocator.dupe(u8, "{\"membership\":\"leave\"}"),
    };

    const rows = try readRoomState(&fake_store, allocator, "!missing:hs");
    defer {
        for (rows) |*row| row.deinit(allocator);
        allocator.free(rows);
    }

    try std.testing.expectEqual(@as(usize, 1), rows.len);
    try std.testing.expectEqualStrings("unknown", rows[0].lifecycle_state);
}

test "Matrix read runtime helpers return consolidated runtime status" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = try allocator.alloc(store_mod.StoredEvent, 1),
        .profile_scope = .{
            .homeserver = try allocator.dupe(u8, "https://example.com"),
            .user_id = try allocator.dupe(u8, "@alice:example.com"),
            .device_id = try allocator.dupe(u8, "DEV_A"),
        },
        .device_keys = try allocator.alloc(store_mod.UserDeviceKeyRow, 1),
        .verification_markers = .{
            .last_verified_method = try allocator.dupe(u8, "recovery_key"),
            .last_verified_at_ms = 2_000,
            .ssss_default_key_present = true,
            .recovery_key_path_available = false,
        },
        .device_key_refresh_failure = .{
            .last_failed_at_ms = 3_000,
            .user_id = try allocator.dupe(u8, "@bob:example.com"),
            .error_name = try allocator.dupe(u8, "TestRefreshFailure"),
            .error_message = try allocator.dupe(u8, "refreshDeviceKeysForUser failed"),
        },
        .room_key_backup_status = .{
            .version = try allocator.dupe(u8, "7"),
            .public_key = try allocator.dupe(u8, "pub"),
            .trusted = true,
            .enabled = true,
            .last_error = null,
        },
        .room_key_activity = .{
            .last_import_at_ms = 4_000,
            .last_request_at_ms = 5_000,
            .last_withheld_at_ms = 6_000,
        },
        .runtime_confidence = .{
            .sync_token_snapshot = try allocator.dupe(u8, "s1"),
            .last_successful_sync_at_ms = 1_000,
            .last_sync_failure_at_ms = null,
            .last_sync_failure_error_name = null,
            .last_sync_failure_error_message = null,
            .consecutive_sync_failures = 0,
            .last_recovery_at_ms = 1_250,
            .daemon_start_at_ms = 900,
            .continuity_generation = 7,
        },
        .sync_token = try allocator.dupe(u8, "s1"),
        .last_successful_sync_at_ms = 1_000,
        .health = .{
            .last_success_at = 1_000,
            .last_failure_at = null,
            .failure_error_name = null,
            .failure_error_message = null,
            .consecutive_failures = 0,
        },
        .receipt_rows = try allocator.alloc(store_mod.RoomReceiptRow, 1),
    };
    defer fake_store.deinit();

    fake_store.events[0] = .{
        .event_id = try allocator.dupe(u8, "$event"),
        .sender = try allocator.dupe(u8, "@alice:example.com"),
        .event_type = try allocator.dupe(u8, "m.room.encrypted"),
        .content_json = try allocator.dupe(u8, "{\"ciphertext\":\"one\"}"),
        .decrypted_json = null,
        .origin_server_ts = 42,
    };

    fake_store.device_keys[0] = .{
        .device_id = try allocator.dupe(u8, "DEV_A"),
        .identity_key = try allocator.dupe(u8, "curve-a"),
        .signing_key = try allocator.dupe(u8, "sign-a"),
        .keys_json = try allocator.dupe(u8, "{\"device_id\":\"DEV_A\"}"),
        .verified = true,
    };

    fake_store.to_device_rows = try allocator.alloc(store_mod.ToDeviceInboxRow, 1);
    fake_store.to_device_rows[0] = .{
        .journal_id = 1,
        .event_type = try allocator.dupe(u8, "m.key.verification.key"),
        .inner_type = try allocator.dupe(u8, "m.room_key"),
        .sender = try allocator.dupe(u8, "@alice:example.com"),
        .content_json = try allocator.dupe(u8, "{\"type\":\"m.room_key\"}"),
        .decrypted_json = null,
        .sync_batch = try allocator.dupe(u8, "sync-1"),
        .sync_batch_index = 1,
        .received_at = 2,
        .transaction_id = try allocator.dupe(u8, "txn-1"),
    };
    fake_store.receipt_rows[0] = .{
        .room_id = try allocator.dupe(u8, "!alpha:example.com"),
        .event_id = try allocator.dupe(u8, "$receipt"),
        .user_id = try allocator.dupe(u8, "@bob:example.com"),
        .receipt_type = try allocator.dupe(u8, "m.read"),
        .receipt_ts = 2_500,
        .received_at_ms = 2_600,
    };

    const status = try readRuntimeStatus(&fake_store, allocator, 1_500);
    defer status.deinit(allocator);

    try std.testing.expectEqualStrings("s1", status.sync_status.sync_token.?);
    try std.testing.expectEqual(@as(i64, 1_000), status.sync_status.last_successful_sync_at_ms.?);
    try std.testing.expectEqual(@as(i64, 500), status.sync_status.freshness_age_ms.?);
    try std.testing.expectEqual(MatrixRuntimeReadinessState.ready, status.readiness.state);
    try std.testing.expectEqual(MatrixRuntimeHealthState.healthy, status.readiness.health.state);
    try std.testing.expect(status.operator_status.verification_status.current_device_is_cross_signed);
    try std.testing.expectEqual(@as(u32, 1), status.operator_status.pending_undecryptable_room_events);
    try std.testing.expectEqual(@as(u32, 1), status.operator_status.pending_to_device_key_events);
    try std.testing.expectEqualStrings("s1", status.operator_status.confidence.sync_token_snapshot.?);
    try std.testing.expectEqual(@as(i64, 1_000), status.operator_status.confidence.last_successful_sync_at_ms.?);
    try std.testing.expect(status.operator_status.confidence.last_sync_failure_at_ms == null);
    try std.testing.expect(status.operator_status.confidence.last_sync_failure_error_name == null);
    try std.testing.expect(status.operator_status.confidence.last_sync_failure_error_message == null);
    try std.testing.expectEqual(@as(u32, 0), status.operator_status.confidence.consecutive_sync_failures);
    try std.testing.expectEqual(@as(i64, 1_250), status.operator_status.confidence.last_recovery_at_ms.?);
    try std.testing.expectEqual(@as(i64, 900), status.operator_status.confidence.daemon_start_at_ms.?);
    try std.testing.expectEqual(@as(i64, 7), status.operator_status.confidence.continuity_generation.?);
    try std.testing.expect(!status.operator_status.recovery_status.recovery_needed);
    try std.testing.expect(status.operator_status.recovery_status.recovery_reason == null);
    try std.testing.expect(status.operator_status.room_key_backup_status.enabled);
    try std.testing.expect(status.operator_status.room_key_backup_status.trusted);
    try std.testing.expectEqualStrings("7", status.operator_status.room_key_backup_status.version.?);
    try std.testing.expectEqualStrings("pub", status.operator_status.room_key_backup_status.public_key.?);
    try std.testing.expect(status.operator_status.room_key_backup_status.last_error == null);
    try std.testing.expectEqual(@as(i64, 3_000), status.operator_status.device_key_refresh_failure.last_failed_at_ms.?);
    try std.testing.expectEqualStrings("@bob:example.com", status.operator_status.device_key_refresh_failure.user_id.?);
    try std.testing.expectEqual(@as(i64, 4_000), status.operator_status.room_key_activity.last_import_at_ms.?);
    try std.testing.expectEqual(@as(i64, 5_000), status.operator_status.room_key_activity.last_request_at_ms.?);
    try std.testing.expectEqual(@as(i64, 6_000), status.operator_status.room_key_activity.last_withheld_at_ms.?);
    try std.testing.expectEqual(@as(u32, 1), status.operator_status.receipt_status.receipt_count);
    try std.testing.expectEqualStrings("!alpha:example.com", status.operator_status.receipt_status.latest_room_id.?);
    try std.testing.expectEqualStrings("$receipt", status.operator_status.receipt_status.latest_event_id.?);
    try std.testing.expectEqualStrings("@bob:example.com", status.operator_status.receipt_status.latest_user_id.?);
    try std.testing.expectEqualStrings("m.read", status.operator_status.receipt_status.latest_receipt_type.?);
    try std.testing.expectEqual(@as(i64, 2_500), status.operator_status.receipt_status.latest_receipt_ts.?);
}

test "Matrix read runtime helpers normalize known device summaries" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = .{
            .homeserver = try allocator.dupe(u8, "https://example.com"),
            .user_id = try allocator.dupe(u8, "@alice:example.com"),
            .device_id = try allocator.dupe(u8, "DEV_A"),
        },
        .device_keys = try allocator.alloc(store_mod.UserDeviceKeyRow, 2),
        .verification_markers = .{
            .last_verified_method = null,
            .last_verified_at_ms = null,
            .ssss_default_key_present = false,
            .recovery_key_path_available = false,
        },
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

    fake_store.device_keys[0] = .{
        .device_id = try allocator.dupe(u8, "DEV_A"),
        .identity_key = try allocator.dupe(u8, "curve-a"),
        .signing_key = try allocator.dupe(u8, "sign-a"),
        .keys_json = try allocator.dupe(u8, "{\"device_id\":\"DEV_A\"}"),
        .verified = true,
    };
    fake_store.device_keys[1] = .{
        .device_id = try allocator.dupe(u8, "DEV_B"),
        .identity_key = try allocator.dupe(u8, "curve-b"),
        .signing_key = try allocator.dupe(u8, "sign-b"),
        .keys_json = try allocator.dupe(u8, "{\"device_id\":\"DEV_B\"}"),
        .verified = false,
    };

    const devices = try listKnownDevices(&fake_store, allocator);
    defer {
        for (devices) |*device| device.deinit(allocator);
        allocator.free(devices);
    }

    try std.testing.expectEqual(@as(usize, 2), devices.len);
    try std.testing.expectEqualStrings("@alice:example.com", devices[0].user_id);
    try std.testing.expectEqualStrings("DEV_A", devices[0].device_id);
    try std.testing.expectEqualStrings("curve-a", devices[0].identity_key);
    try std.testing.expectEqualStrings("sign-a", devices[0].signing_key);
    try std.testing.expect(devices[0].verified);
    try std.testing.expect(devices[0].is_current_device);

    try std.testing.expectEqualStrings("DEV_B", devices[1].device_id);
    try std.testing.expect(!devices[1].verified);
    try std.testing.expect(!devices[1].is_current_device);
}

test "Matrix read runtime helpers normalize verification markers for current device" {
    const allocator = std.testing.allocator;
    var fake_store = FakeRuntimeStore{
        .allocator = allocator,
        .rooms = &[_]store_mod.RoomRow{},
        .members = &[_]store_mod.RoomMemberRow{},
        .events = &[_]store_mod.StoredEvent{},
        .profile_scope = .{
            .homeserver = try allocator.dupe(u8, "https://example.com"),
            .user_id = try allocator.dupe(u8, "@alice:example.com"),
            .device_id = try allocator.dupe(u8, "DEV_A"),
        },
        .device_keys = try allocator.alloc(store_mod.UserDeviceKeyRow, 1),
        .verification_markers = .{
            .last_verified_method = try allocator.dupe(u8, "recovery_key"),
            .last_verified_at_ms = 1_234_567,
            .ssss_default_key_present = true,
            .recovery_key_path_available = false,
        },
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

    fake_store.device_keys[0] = .{
        .device_id = try allocator.dupe(u8, "DEV_A"),
        .identity_key = try allocator.dupe(u8, "curve-a"),
        .signing_key = try allocator.dupe(u8, "sign-a"),
        .keys_json = try allocator.dupe(u8, "{\"device_id\":\"DEV_A\"}"),
        .verified = true,
    };

    const status = try readVerificationStatus(&fake_store, allocator);
    defer status.deinit(allocator);

    try std.testing.expect(status.current_device_is_cross_signed);
    try std.testing.expect(status.ssss_default_key_present);
    try std.testing.expect(!status.recovery_key_path_available);
    try std.testing.expectEqualStrings("recovery_key", status.last_verification_method.?);
    try std.testing.expectEqual(@as(i64, 1_234_567), status.last_verified_at_ms.?);
}
