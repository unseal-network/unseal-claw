const std = @import("std");

const ops_models_mod = @import("ops_models.zig");

pub const OutputMode = enum {
    text,
    json,
};

fn writeJsonString(writer: anytype, value: []const u8) !void {
    try writer.print("{f}", .{std.json.fmt(value, .{})});
}

fn writeJsonOptionalString(writer: anytype, value: ?[]const u8) !void {
    if (value) |string| {
        try writeJsonString(writer, string);
    } else {
        try writer.writeAll("null");
    }
}

fn writeJsonOptionalI64(writer: anytype, value: ?i64) !void {
    if (value) |number| {
        try writer.print("{d}", .{number});
    } else {
        try writer.writeAll("null");
    }
}

fn renderRoomSummaryText(writer: anytype, room: ops_models_mod.RoomSummary) !void {
    try writer.print("{s}", .{room.room_id});
    try writer.print("\t{s}", .{room.lifecycle_state});
    if (room.name) |value| {
        try writer.print("\t{s}", .{value});
    } else {
        try writer.writeAll("\t<none>");
    }
    if (room.encryption_algorithm) |value| {
        try writer.print("\t{s}", .{value});
    } else {
        try writer.writeAll("\t<none>");
    }
    try writer.writeByte('\n');
}

fn renderMemberSummaryText(writer: anytype, member: ops_models_mod.MemberSummary) !void {
    try writer.print("{s}\t{s}", .{ member.user_id, member.membership });
    if (member.display_name) |value| try writer.print("\t{s}", .{value});
    try writer.writeByte('\n');
}

fn renderDeviceSummaryText(writer: anytype, device: ops_models_mod.DeviceSummary) !void {
    try writer.print("{s}\t{s}\t{s}\t{s}\t{}\t{}\n", .{
        device.user_id,
        device.device_id,
        device.identity_key,
        device.signing_key,
        device.verified,
        device.is_current_device,
    });
}

fn renderVerificationStatusText(writer: anytype, status: ops_models_mod.VerificationStatus) !void {
    try writer.print("current_device_is_cross_signed\t{}\n", .{status.current_device_is_cross_signed});
    try writer.print("ssss_default_key_present\t{}\n", .{status.ssss_default_key_present});
    try writer.print("recovery_key_path_available\t{}\n", .{status.recovery_key_path_available});
    if (status.last_verification_method) |value| {
        try writer.print("last_verification_method\t{s}\n", .{value});
    } else {
        try writer.writeAll("last_verification_method\t<none>\n");
    }
    if (status.last_verified_at_ms) |value| {
        try writer.print("last_verified_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("last_verified_at_ms\t<never>\n");
    }
}

fn renderRecoveryStatusText(writer: anytype, status: ops_models_mod.MatrixRuntimeRecoveryStatus) !void {
    try writer.print("recovery_needed\t{}\n", .{status.recovery_needed});
    if (status.recovery_reason) |value| {
        try writer.print("recovery_reason\t{s}\n", .{value});
    } else {
        try writer.writeAll("recovery_reason\t<none>\n");
    }
}

fn renderMatrixRuntimeRoomKeyBackupStatusText(writer: anytype, status: ops_models_mod.MatrixRuntimeRoomKeyBackupStatus) !void {
    try writer.print("room_key_backup.enabled\t{}\n", .{status.enabled});
    try writer.print("room_key_backup.trusted\t{}\n", .{status.trusted});
    if (status.version) |value| {
        try writer.print("room_key_backup.version\t{s}\n", .{value});
    } else {
        try writer.writeAll("room_key_backup.version\t<none>\n");
    }
    if (status.public_key) |value| {
        try writer.print("room_key_backup.public_key\t{s}\n", .{value});
    } else {
        try writer.writeAll("room_key_backup.public_key\t<none>\n");
    }
    if (status.last_error) |value| {
        try writer.print("room_key_backup.last_error\t{s}\n", .{value});
    } else {
        try writer.writeAll("room_key_backup.last_error\t<none>\n");
    }
}

fn renderToDeviceSummaryText(writer: anytype, row: ops_models_mod.ToDeviceSummary) !void {
    try writer.print("{s}\t", .{row.event_type});
    if (row.inner_type) |value| {
        try writer.print("{s}\t", .{value});
    } else {
        try writer.writeAll("<none>\t");
    }
    try writer.print("{s}\t{}\t", .{ row.sender, row.has_decrypted_payload });
    if (row.sync_batch) |value| {
        try writer.print("{s}\t", .{value});
    } else {
        try writer.writeAll("<none>\t");
    }
    if (row.transaction_id) |value| {
        try writer.print("{s}", .{value});
    } else {
        try writer.writeAll("<none>");
    }
    try writer.writeByte('\n');
}

fn renderRoomStateSummaryText(writer: anytype, row: ops_models_mod.RoomStateSummary) !void {
    try writer.print("{s}\t{s}\t{s}\t{s}\t{s}\n", .{ row.room_id, row.lifecycle_state, row.event_type, row.state_key, row.content_json });
}

fn renderAccountDataSummaryText(writer: anytype, row: ops_models_mod.AccountDataSummary) !void {
    try writer.print("{s}\t", .{row.scope});
    if (row.room_id) |value| {
        try writer.print("{s}\t", .{value});
    } else {
        try writer.writeAll("<account>\t");
    }
    try writer.print("{s}\t{s}\n", .{ row.event_type, row.content_json });
}

fn historyEventTextPayload(event: ops_models_mod.HistoryEvent) []const u8 {
    if (event.body) |body| return body;
    if (event.is_encrypted and !event.is_decrypted) return "encrypted message (not decrypted)";
    return event.normalized_content_json;
}

fn renderHistoryEventText(writer: anytype, event: ops_models_mod.HistoryEvent) !void {
    const payload = historyEventTextPayload(event);
    try writer.print("{d}\t{s}\t{s}\t{s}\t", .{
        event.origin_server_ts,
        event.event_id,
        event.sender,
        payload,
    });
    if (event.relation_summary.kind) |kind| {
        try writer.print("{s}\t", .{kind});
    } else {
        try writer.writeAll("<none>\t");
    }
    if (event.relation_summary.related_event_id) |related_event_id| {
        try writer.print("{s}\t", .{related_event_id});
    } else {
        try writer.writeAll("<none>\t");
    }
    try writer.print("{d}\t", .{event.receipt_summary.receipt_count});
    if (event.receipt_summary.latest_user_id) |value| {
        try writer.print("{s}\t", .{value});
    } else {
        try writer.writeAll("<none>\t");
    }
    if (event.receipt_summary.latest_receipt_type) |value| {
        try writer.print("{s}\t", .{value});
    } else {
        try writer.writeAll("<none>\t");
    }
    if (event.receipt_summary.latest_receipt_ts) |value| {
        try writer.print("{d}", .{value});
    } else {
        try writer.writeAll("<never>");
    }
    try writer.writeByte('\n');
}

fn renderSyncStatusText(writer: anytype, status: ops_models_mod.SyncStatus) !void {
    if (status.sync_token) |value| {
        try writer.print("sync_token\t{s}\n", .{value});
    } else {
        try writer.writeAll("sync_token\t<none>\n");
    }

    if (status.last_successful_sync_at_ms) |value| {
        try writer.print("last_successful_sync_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("last_successful_sync_at_ms\t<never>\n");
    }

    if (status.freshness_age_ms) |value| {
        try writer.print("sync_age_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("sync_age_ms\t<unknown>\n");
    }
}

fn renderMatrixRuntimeHealthStateText(
    writer: anytype,
    state: ops_models_mod.MatrixRuntimeHealthState,
) !void {
    try writer.print("{s}", .{switch (state) {
        .unknown => "unknown",
        .healthy => "healthy",
        .degraded => "degraded",
    }});
}

fn renderMatrixRuntimeFreshnessStateText(
    writer: anytype,
    state: ops_models_mod.MatrixRuntimeFreshnessState,
) !void {
    try writer.print("{s}", .{switch (state) {
        .unknown => "unknown",
        .fresh => "fresh",
        .stale => "stale",
    }});
}

fn renderMatrixRuntimeReadinessStateText(
    writer: anytype,
    state: ops_models_mod.MatrixRuntimeReadinessState,
) !void {
    try writer.print("{s}", .{switch (state) {
        .not_ready => "not-ready",
        .stale => "stale",
        .degraded => "degraded",
        .ready => "ready",
    }});
}

fn renderRuntimeHealthText(writer: anytype, health: ops_models_mod.MatrixRuntimeHealth) !void {
    try writer.print("status: ", .{});
    try renderMatrixRuntimeHealthStateText(writer, health.state);
    try writer.writeByte('\n');

    if (health.last_sync_success_at) |value| {
        try writer.print("last_sync_success_at: {d}\n", .{value});
    }
    if (health.last_sync_failure_at) |value| {
        try writer.print("last_sync_failure_at: {d}\n", .{value});
    }
    if (health.failure_error_name) |value| {
        try writer.print("last_sync_failure_error_name: {s}\n", .{value});
    }
    if (health.failure_error_message) |value| {
        try writer.print("last_sync_failure_error_message: {s}\n", .{value});
    }
    try writer.print("consecutive_sync_failures: {d}\n", .{health.consecutive_sync_failures});
}

fn renderMatrixRuntimeConfidenceText(
    writer: anytype,
    confidence: ops_models_mod.MatrixRuntimeConfidenceStatus,
) !void {
    if (confidence.sync_token_snapshot) |value| {
        try writer.print("runtime_confidence.sync_token_snapshot\t{s}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.sync_token_snapshot\t<none>\n");
    }
    if (confidence.last_successful_sync_at_ms) |value| {
        try writer.print("runtime_confidence.last_successful_sync_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.last_successful_sync_at_ms\t<never>\n");
    }
    if (confidence.last_sync_failure_at_ms) |value| {
        try writer.print("runtime_confidence.last_sync_failure_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.last_sync_failure_at_ms\t<never>\n");
    }
    if (confidence.last_sync_failure_error_name) |value| {
        try writer.print("runtime_confidence.last_sync_failure_error_name\t{s}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.last_sync_failure_error_name\t<none>\n");
    }
    if (confidence.last_sync_failure_error_message) |value| {
        try writer.print("runtime_confidence.last_sync_failure_error_message\t{s}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.last_sync_failure_error_message\t<none>\n");
    }
    try writer.print("runtime_confidence.consecutive_sync_failures\t{d}\n", .{confidence.consecutive_sync_failures});
    if (confidence.last_recovery_at_ms) |value| {
        try writer.print("runtime_confidence.last_recovery_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.last_recovery_at_ms\t<never>\n");
    }
    if (confidence.daemon_start_at_ms) |value| {
        try writer.print("runtime_confidence.daemon_start_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.daemon_start_at_ms\t<never>\n");
    }
    if (confidence.continuity_generation) |value| {
        try writer.print("runtime_confidence.continuity_generation\t{d}\n", .{value});
    } else {
        try writer.writeAll("runtime_confidence.continuity_generation\t<none>\n");
    }
}

fn renderRuntimeReadinessText(writer: anytype, readiness: ops_models_mod.MatrixRuntimeReadiness) !void {
    try writer.print("readiness: ", .{});
    try renderMatrixRuntimeReadinessStateText(writer, readiness.state);
    try writer.writeByte('\n');

    try writer.print("rollout_gate: {s}\n", .{if (readiness.state == .ready) "pass" else "block"});
    try writer.print("sync_health: ", .{});
    try renderMatrixRuntimeHealthStateText(writer, readiness.health.state);
    try writer.writeByte('\n');
    try writer.print("sync_freshness: ", .{});
    try renderMatrixRuntimeFreshnessStateText(writer, readiness.freshness_state);
    try writer.writeByte('\n');
    if (readiness.health.last_sync_success_at) |value| {
        try writer.print("last_sync_success_at: {d}\n", .{value});
    }
    if (readiness.health.last_sync_failure_at) |value| {
        try writer.print("last_sync_failure_at: {d}\n", .{value});
    }
    if (readiness.health.failure_error_name) |value| {
        try writer.print("last_sync_failure_error_name: {s}\n", .{value});
    }
    if (readiness.health.failure_error_message) |value| {
        try writer.print("last_sync_failure_error_message: {s}\n", .{value});
    }
    try writer.print("consecutive_sync_failures: {d}\n", .{readiness.health.consecutive_sync_failures});
}

fn renderMatrixRuntimeDeviceKeyRefreshFailureText(
    writer: anytype,
    failure: ops_models_mod.MatrixRuntimeDeviceKeyRefreshFailureStatus,
) !void {
    if (failure.last_failed_at_ms) |value| {
        try writer.print("device_key_refresh_failure.last_failed_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("device_key_refresh_failure.last_failed_at_ms\t<never>\n");
    }
    if (failure.user_id) |value| {
        try writer.print("device_key_refresh_failure.user_id\t{s}\n", .{value});
    } else {
        try writer.writeAll("device_key_refresh_failure.user_id\t<none>\n");
    }
    if (failure.error_name) |value| {
        try writer.print("device_key_refresh_failure.error_name\t{s}\n", .{value});
    } else {
        try writer.writeAll("device_key_refresh_failure.error_name\t<none>\n");
    }
    if (failure.error_message) |value| {
        try writer.print("device_key_refresh_failure.error_message\t{s}\n", .{value});
    } else {
        try writer.writeAll("device_key_refresh_failure.error_message\t<none>\n");
    }
}

fn renderMatrixRuntimeRoomKeyActivityText(
    writer: anytype,
    activity: ops_models_mod.MatrixRuntimeRoomKeyActivityStatus,
) !void {
    if (activity.last_import_at_ms) |value| {
        try writer.print("room_key_activity.last_import_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("room_key_activity.last_import_at_ms\t<never>\n");
    }
    if (activity.last_request_at_ms) |value| {
        try writer.print("room_key_activity.last_request_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("room_key_activity.last_request_at_ms\t<never>\n");
    }
    if (activity.last_withheld_at_ms) |value| {
        try writer.print("room_key_activity.last_withheld_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("room_key_activity.last_withheld_at_ms\t<never>\n");
    }
}

fn renderMatrixRuntimeReceiptStatusText(
    writer: anytype,
    status: ops_models_mod.MatrixRuntimeReceiptStatus,
) !void {
    try writer.print("receipt_status.receipt_count\t{d}\n", .{status.receipt_count});
    if (status.latest_room_id) |value| {
        try writer.print("receipt_status.latest_room_id\t{s}\n", .{value});
    } else {
        try writer.writeAll("receipt_status.latest_room_id\t<none>\n");
    }
    if (status.latest_event_id) |value| {
        try writer.print("receipt_status.latest_event_id\t{s}\n", .{value});
    } else {
        try writer.writeAll("receipt_status.latest_event_id\t<none>\n");
    }
    if (status.latest_user_id) |value| {
        try writer.print("receipt_status.latest_user_id\t{s}\n", .{value});
    } else {
        try writer.writeAll("receipt_status.latest_user_id\t<none>\n");
    }
    if (status.latest_receipt_type) |value| {
        try writer.print("receipt_status.latest_receipt_type\t{s}\n", .{value});
    } else {
        try writer.writeAll("receipt_status.latest_receipt_type\t<none>\n");
    }
    if (status.latest_receipt_ts) |value| {
        try writer.print("receipt_status.latest_receipt_ts\t{d}\n", .{value});
    } else {
        try writer.writeAll("receipt_status.latest_receipt_ts\t<never>\n");
    }
}

fn renderRuntimeOperatorStatusText(writer: anytype, status: ops_models_mod.MatrixRuntimeOperatorStatus) !void {
    try writer.print("verification_status.current_device_is_cross_signed\t{}\n", .{status.verification_status.current_device_is_cross_signed});
    try writer.print("verification_status.ssss_default_key_present\t{}\n", .{status.verification_status.ssss_default_key_present});
    try writer.print("verification_status.recovery_key_path_available\t{}\n", .{status.verification_status.recovery_key_path_available});
    if (status.verification_status.last_verification_method) |value| {
        try writer.print("verification_status.last_verification_method\t{s}\n", .{value});
    } else {
        try writer.writeAll("verification_status.last_verification_method\t<none>\n");
    }
    if (status.verification_status.last_verified_at_ms) |value| {
        try writer.print("verification_status.last_verified_at_ms\t{d}\n", .{value});
    } else {
        try writer.writeAll("verification_status.last_verified_at_ms\t<never>\n");
    }
    try writer.print("recovery_status.recovery_needed\t{}\n", .{status.recovery_status.recovery_needed});
    if (status.recovery_status.recovery_reason) |value| {
        try writer.print("recovery_status.recovery_reason\t{s}\n", .{value});
    } else {
        try writer.writeAll("recovery_status.recovery_reason\t<none>\n");
    }
    try renderMatrixRuntimeRoomKeyBackupStatusText(writer, status.room_key_backup_status);
    try renderMatrixRuntimeConfidenceText(writer, status.confidence);
    try writer.print("pending_undecryptable_room_events\t{d}\n", .{status.pending_undecryptable_room_events});
    try writer.print("pending_to_device_key_events\t{d}\n", .{status.pending_to_device_key_events});
    try renderMatrixRuntimeDeviceKeyRefreshFailureText(writer, status.device_key_refresh_failure);
    try renderMatrixRuntimeRoomKeyActivityText(writer, status.room_key_activity);
    try renderMatrixRuntimeReceiptStatusText(writer, status.receipt_status);
}

fn renderRuntimeStatusText(writer: anytype, status: ops_models_mod.RuntimeStatus) !void {
    try renderSyncStatusText(writer, status.sync_status);
    try renderRuntimeReadinessText(writer, status.readiness);
    try renderRuntimeOperatorStatusText(writer, status.operator_status);
}

fn renderRoomSummaryJson(writer: anytype, room: ops_models_mod.RoomSummary) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"room_id\":");
    try writeJsonString(writer, room.room_id);
    try writer.writeAll(",\"lifecycle_state\":");
    try writeJsonString(writer, room.lifecycle_state);
    try writer.writeAll(",\"name\":");
    try writeJsonOptionalString(writer, room.name);
    try writer.writeAll(",\"encryption_algorithm\":");
    try writeJsonOptionalString(writer, room.encryption_algorithm);
    try writer.writeByte('}');
}

fn renderMemberSummaryJson(writer: anytype, member: ops_models_mod.MemberSummary) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"user_id\":");
    try writeJsonString(writer, member.user_id);
    try writer.writeAll(",\"membership\":");
    try writeJsonString(writer, member.membership);
    try writer.writeAll(",\"display_name\":");
    try writeJsonOptionalString(writer, member.display_name);
    try writer.writeByte('}');
}

fn renderDeviceSummaryJson(writer: anytype, device: ops_models_mod.DeviceSummary) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"user_id\":");
    try writeJsonString(writer, device.user_id);
    try writer.writeAll(",\"device_id\":");
    try writeJsonString(writer, device.device_id);
    try writer.writeAll(",\"identity_key\":");
    try writeJsonString(writer, device.identity_key);
    try writer.writeAll(",\"signing_key\":");
    try writeJsonString(writer, device.signing_key);
    try writer.writeAll(",\"verified\":");
    try writer.print("{}", .{device.verified});
    try writer.writeAll(",\"is_current_device\":");
    try writer.print("{}", .{device.is_current_device});
    try writer.writeByte('}');
}

fn renderVerificationStatusJson(writer: anytype, status: ops_models_mod.VerificationStatus) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"current_device_is_cross_signed\":");
    try writer.print("{}", .{status.current_device_is_cross_signed});
    try writer.writeAll(",\"ssss_default_key_present\":");
    try writer.print("{}", .{status.ssss_default_key_present});
    try writer.writeAll(",\"recovery_key_path_available\":");
    try writer.print("{}", .{status.recovery_key_path_available});
    try writer.writeAll(",\"last_verification_method\":");
    try writeJsonOptionalString(writer, status.last_verification_method);
    try writer.writeAll(",\"last_verified_at_ms\":");
    try writeJsonOptionalI64(writer, status.last_verified_at_ms);
    try writer.writeByte('}');
}

fn renderRecoveryStatusJson(writer: anytype, status: ops_models_mod.MatrixRuntimeRecoveryStatus) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"recovery_needed\":");
    try writer.print("{}", .{status.recovery_needed});
    try writer.writeAll(",\"recovery_reason\":");
    try writeJsonOptionalString(writer, status.recovery_reason);
    try writer.writeByte('}');
}

fn renderMatrixRuntimeRoomKeyBackupStatusJson(
    writer: anytype,
    status: ops_models_mod.MatrixRuntimeRoomKeyBackupStatus,
) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"enabled\":");
    try writer.print("{}", .{status.enabled});
    try writer.writeAll(",\"trusted\":");
    try writer.print("{}", .{status.trusted});
    try writer.writeAll(",\"version\":");
    try writeJsonOptionalString(writer, status.version);
    try writer.writeAll(",\"public_key\":");
    try writeJsonOptionalString(writer, status.public_key);
    try writer.writeAll(",\"last_error\":");
    try writeJsonOptionalString(writer, status.last_error);
    try writer.writeByte('}');
}

fn renderToDeviceSummaryJson(writer: anytype, row: ops_models_mod.ToDeviceSummary) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"event_type\":");
    try writeJsonString(writer, row.event_type);
    try writer.writeAll(",\"inner_type\":");
    try writeJsonOptionalString(writer, row.inner_type);
    try writer.writeAll(",\"sender\":");
    try writeJsonString(writer, row.sender);
    try writer.writeAll(",\"has_decrypted_payload\":");
    try writer.print("{}", .{row.has_decrypted_payload});
    try writer.writeAll(",\"sync_batch\":");
    try writeJsonOptionalString(writer, row.sync_batch);
    try writer.writeAll(",\"transaction_id\":");
    try writeJsonOptionalString(writer, row.transaction_id);
    try writer.writeByte('}');
}

fn renderRoomStateSummaryJson(writer: anytype, row: ops_models_mod.RoomStateSummary) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"room_id\":");
    try writeJsonString(writer, row.room_id);
    try writer.writeAll(",\"lifecycle_state\":");
    try writeJsonString(writer, row.lifecycle_state);
    try writer.writeAll(",\"event_type\":");
    try writeJsonString(writer, row.event_type);
    try writer.writeAll(",\"state_key\":");
    try writeJsonString(writer, row.state_key);
    try writer.writeAll(",\"content_json\":");
    try writeJsonString(writer, row.content_json);
    try writer.writeByte('}');
}

fn renderAccountDataSummaryJson(writer: anytype, row: ops_models_mod.AccountDataSummary) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"scope\":");
    try writeJsonString(writer, row.scope);
    try writer.writeAll(",\"room_id\":");
    try writeJsonOptionalString(writer, row.room_id);
    try writer.writeAll(",\"event_type\":");
    try writeJsonString(writer, row.event_type);
    try writer.writeAll(",\"content_json\":");
    try writeJsonString(writer, row.content_json);
    try writer.writeByte('}');
}

fn renderHistoryEventJson(writer: anytype, event: ops_models_mod.HistoryEvent) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"room_id\":");
    try writeJsonString(writer, event.room_id);
    try writer.writeAll(",\"event_id\":");
    try writeJsonString(writer, event.event_id);
    try writer.writeAll(",\"sender\":");
    try writeJsonString(writer, event.sender);
    try writer.writeAll(",\"event_type\":");
    try writeJsonString(writer, event.event_type);
    try writer.writeAll(",\"origin_server_ts\":");
    try writer.print("{d}", .{event.origin_server_ts});
    try writer.writeAll(",\"body\":");
    try writeJsonOptionalString(writer, event.body);
    try writer.writeAll(",\"message_type\":");
    try writeJsonOptionalString(writer, event.message_type);
    try writer.writeAll(",\"is_encrypted\":");
    try writer.print("{}", .{event.is_encrypted});
    try writer.writeAll(",\"is_decrypted\":");
    try writer.print("{}", .{event.is_decrypted});
    try writer.writeAll(",\"raw_content_json\":");
    try writeJsonString(writer, event.raw_content_json);
    try writer.writeAll(",\"normalized_content_json\":");
    try writeJsonString(writer, event.normalized_content_json);
    try writer.writeAll(",\"receipt_summary\":");
    try writer.writeByte('{');
    try writer.writeAll("\"receipt_count\":");
    try writer.print("{d}", .{event.receipt_summary.receipt_count});
    try writer.writeAll(",\"latest_user_id\":");
    try writeJsonOptionalString(writer, event.receipt_summary.latest_user_id);
    try writer.writeAll(",\"latest_receipt_type\":");
    try writeJsonOptionalString(writer, event.receipt_summary.latest_receipt_type);
    try writer.writeAll(",\"latest_receipt_ts\":");
    try writeJsonOptionalI64(writer, event.receipt_summary.latest_receipt_ts);
    try writer.writeByte('}');
    try writer.writeAll(",\"relation_summary\":");
    try writer.writeByte('{');
    try writer.writeAll("\"kind\":");
    try writeJsonOptionalString(writer, event.relation_summary.kind);
    try writer.writeAll(",\"related_event_id\":");
    try writeJsonOptionalString(writer, event.relation_summary.related_event_id);
    try writer.writeByte('}');
    try writer.writeByte('}');
}

fn renderSyncStatusJson(writer: anytype, status: ops_models_mod.SyncStatus) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"sync_token\":");
    try writeJsonOptionalString(writer, status.sync_token);
    try writer.writeAll(",\"last_successful_sync_at_ms\":");
    try writeJsonOptionalI64(writer, status.last_successful_sync_at_ms);
    try writer.writeAll(",\"freshness_age_ms\":");
    try writeJsonOptionalI64(writer, status.freshness_age_ms);
    try writer.writeByte('}');
}

fn renderRuntimeHealthJson(writer: anytype, health: ops_models_mod.MatrixRuntimeHealth) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"state\":");
    try writeJsonString(writer, switch (health.state) {
        .unknown => "unknown",
        .healthy => "healthy",
        .degraded => "degraded",
    });
    try writer.writeAll(",\"last_sync_success_at\":");
    try writeJsonOptionalI64(writer, health.last_sync_success_at);
    try writer.writeAll(",\"last_sync_failure_at\":");
    try writeJsonOptionalI64(writer, health.last_sync_failure_at);
    try writer.writeAll(",\"consecutive_sync_failures\":");
    try writer.print("{d}", .{health.consecutive_sync_failures});
    try writer.writeAll(",\"failure_error_name\":");
    try writeJsonOptionalString(writer, health.failure_error_name);
    try writer.writeAll(",\"failure_error_message\":");
    try writeJsonOptionalString(writer, health.failure_error_message);
    try writer.writeByte('}');
}

fn renderRuntimeReadinessJson(writer: anytype, readiness: ops_models_mod.MatrixRuntimeReadiness) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"state\":");
    try writeJsonString(writer, switch (readiness.state) {
        .not_ready => "not-ready",
        .stale => "stale",
        .degraded => "degraded",
        .ready => "ready",
    });
    try writer.writeAll(",\"freshness_state\":");
    try writeJsonString(writer, switch (readiness.freshness_state) {
        .unknown => "unknown",
        .fresh => "fresh",
        .stale => "stale",
    });
    try writer.writeAll(",\"health\":");
    try renderRuntimeHealthJson(writer, readiness.health);
    try writer.writeByte('}');
}

fn renderMatrixRuntimeDeviceKeyRefreshFailureJson(
    writer: anytype,
    failure: ops_models_mod.MatrixRuntimeDeviceKeyRefreshFailureStatus,
) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"last_failed_at_ms\":");
    try writeJsonOptionalI64(writer, failure.last_failed_at_ms);
    try writer.writeAll(",\"user_id\":");
    try writeJsonOptionalString(writer, failure.user_id);
    try writer.writeAll(",\"error_name\":");
    try writeJsonOptionalString(writer, failure.error_name);
    try writer.writeAll(",\"error_message\":");
    try writeJsonOptionalString(writer, failure.error_message);
    try writer.writeByte('}');
}

fn renderMatrixRuntimeRoomKeyActivityJson(
    writer: anytype,
    activity: ops_models_mod.MatrixRuntimeRoomKeyActivityStatus,
) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"last_import_at_ms\":");
    try writeJsonOptionalI64(writer, activity.last_import_at_ms);
    try writer.writeAll(",\"last_request_at_ms\":");
    try writeJsonOptionalI64(writer, activity.last_request_at_ms);
    try writer.writeAll(",\"last_withheld_at_ms\":");
    try writeJsonOptionalI64(writer, activity.last_withheld_at_ms);
    try writer.writeByte('}');
}

fn renderMatrixRuntimeReceiptStatusJson(
    writer: anytype,
    status: ops_models_mod.MatrixRuntimeReceiptStatus,
) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"receipt_count\":");
    try writer.print("{d}", .{status.receipt_count});
    try writer.writeAll(",\"latest_room_id\":");
    try writeJsonOptionalString(writer, status.latest_room_id);
    try writer.writeAll(",\"latest_event_id\":");
    try writeJsonOptionalString(writer, status.latest_event_id);
    try writer.writeAll(",\"latest_user_id\":");
    try writeJsonOptionalString(writer, status.latest_user_id);
    try writer.writeAll(",\"latest_receipt_type\":");
    try writeJsonOptionalString(writer, status.latest_receipt_type);
    try writer.writeAll(",\"latest_receipt_ts\":");
    try writeJsonOptionalI64(writer, status.latest_receipt_ts);
    try writer.writeByte('}');
}

fn renderRuntimeOperatorStatusJson(writer: anytype, status: ops_models_mod.MatrixRuntimeOperatorStatus) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"verification_status\":");
    try renderVerificationStatusJson(writer, status.verification_status);
    try writer.writeAll(",\"recovery_status\":");
    try renderRecoveryStatusJson(writer, status.recovery_status);
    try writer.writeAll(",\"room_key_backup_status\":");
    try renderMatrixRuntimeRoomKeyBackupStatusJson(writer, status.room_key_backup_status);
    try writer.writeAll(",\"confidence\":");
    try renderMatrixRuntimeConfidenceJson(writer, status.confidence);
    try writer.writeAll(",\"pending_undecryptable_room_events\":");
    try writer.print("{d}", .{status.pending_undecryptable_room_events});
    try writer.writeAll(",\"pending_to_device_key_events\":");
    try writer.print("{d}", .{status.pending_to_device_key_events});
    try writer.writeAll(",\"device_key_refresh_failure\":");
    try renderMatrixRuntimeDeviceKeyRefreshFailureJson(writer, status.device_key_refresh_failure);
    try writer.writeAll(",\"room_key_activity\":");
    try renderMatrixRuntimeRoomKeyActivityJson(writer, status.room_key_activity);
    try writer.writeAll(",\"receipt_status\":");
    try renderMatrixRuntimeReceiptStatusJson(writer, status.receipt_status);
    try writer.writeByte('}');
}

fn renderMatrixRuntimeConfidenceJson(
    writer: anytype,
    confidence: ops_models_mod.MatrixRuntimeConfidenceStatus,
) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"sync_token_snapshot\":");
    try writeJsonOptionalString(writer, confidence.sync_token_snapshot);
    try writer.writeAll(",\"last_successful_sync_at_ms\":");
    try writeJsonOptionalI64(writer, confidence.last_successful_sync_at_ms);
    try writer.writeAll(",\"last_sync_failure_at_ms\":");
    try writeJsonOptionalI64(writer, confidence.last_sync_failure_at_ms);
    try writer.writeAll(",\"last_sync_failure_error_name\":");
    try writeJsonOptionalString(writer, confidence.last_sync_failure_error_name);
    try writer.writeAll(",\"last_sync_failure_error_message\":");
    try writeJsonOptionalString(writer, confidence.last_sync_failure_error_message);
    try writer.writeAll(",\"consecutive_sync_failures\":");
    try writer.print("{d}", .{confidence.consecutive_sync_failures});
    try writer.writeAll(",\"last_recovery_at_ms\":");
    try writeJsonOptionalI64(writer, confidence.last_recovery_at_ms);
    try writer.writeAll(",\"daemon_start_at_ms\":");
    try writeJsonOptionalI64(writer, confidence.daemon_start_at_ms);
    try writer.writeAll(",\"continuity_generation\":");
    try writeJsonOptionalI64(writer, confidence.continuity_generation);
    try writer.writeByte('}');
}

fn renderRuntimeStatusJson(writer: anytype, status: ops_models_mod.RuntimeStatus) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"sync_status\":");
    try renderSyncStatusJson(writer, status.sync_status);
    try writer.writeAll(",\"readiness\":");
    try renderRuntimeReadinessJson(writer, status.readiness);
    try writer.writeAll(",\"operator_status\":");
    try renderRuntimeOperatorStatusJson(writer, status.operator_status);
    try writer.writeByte('}');
}

fn renderMatrixRecoveryKeyTransferSummaryText(
    writer: anytype,
    summary: ops_models_mod.MatrixRecoveryKeyTransferSummary,
) !void {
    try writer.print("format_version\t{d}\n", .{summary.format_version});
    try writer.print("has_olm_account\t{}\n", .{summary.has_olm_account});
    try writer.print("olm_session_count\t{d}\n", .{summary.olm_session_count});
    try writer.print("pending_olm_session_count\t{d}\n", .{summary.pending_olm_session_count});
    try writer.print("megolm_inbound_count\t{d}\n", .{summary.megolm_inbound_count});
    try writer.print("megolm_outbound_count\t{d}\n", .{summary.megolm_outbound_count});
    try writer.print("device_key_count\t{d}\n", .{summary.device_key_count});
    try writer.print("trust_payloads_present\t{}\n", .{summary.trust_payloads_present});
}

fn renderMatrixRecoveryKeyTransferSummaryJson(
    writer: anytype,
    summary: ops_models_mod.MatrixRecoveryKeyTransferSummary,
) !void {
    try writer.writeByte('{');
    try writer.writeAll("\"format_version\":");
    try writer.print("{d}", .{summary.format_version});
    try writer.writeAll(",\"has_olm_account\":");
    try writer.print("{}", .{summary.has_olm_account});
    try writer.writeAll(",\"olm_session_count\":");
    try writer.print("{d}", .{summary.olm_session_count});
    try writer.writeAll(",\"pending_olm_session_count\":");
    try writer.print("{d}", .{summary.pending_olm_session_count});
    try writer.writeAll(",\"megolm_inbound_count\":");
    try writer.print("{d}", .{summary.megolm_inbound_count});
    try writer.writeAll(",\"megolm_outbound_count\":");
    try writer.print("{d}", .{summary.megolm_outbound_count});
    try writer.writeAll(",\"device_key_count\":");
    try writer.print("{d}", .{summary.device_key_count});
    try writer.writeAll(",\"trust_payloads_present\":");
    try writer.print("{}", .{summary.trust_payloads_present});
    try writer.writeByte('}');
}

pub fn renderRoomSummaries(writer: anytype, rooms: []const ops_models_mod.RoomSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => for (rooms) |room| try renderRoomSummaryText(writer, room),
        .json => {
            try writer.writeByte('[');
            for (rooms, 0..) |room, index| {
                if (index != 0) try writer.writeByte(',');
                try renderRoomSummaryJson(writer, room);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderMemberSummaries(writer: anytype, members: []const ops_models_mod.MemberSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => for (members) |member| try renderMemberSummaryText(writer, member),
        .json => {
            try writer.writeByte('[');
            for (members, 0..) |member, index| {
                if (index != 0) try writer.writeByte(',');
                try renderMemberSummaryJson(writer, member);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderDeviceSummaries(writer: anytype, devices: []const ops_models_mod.DeviceSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => for (devices) |device| try renderDeviceSummaryText(writer, device),
        .json => {
            try writer.writeByte('[');
            for (devices, 0..) |device, index| {
                if (index != 0) try writer.writeByte(',');
                try renderDeviceSummaryJson(writer, device);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderVerificationStatus(writer: anytype, status: ops_models_mod.VerificationStatus, mode: OutputMode) !void {
    switch (mode) {
        .text => try renderVerificationStatusText(writer, status),
        .json => {
            try renderVerificationStatusJson(writer, status);
            try writer.writeByte('\n');
        },
    }
}

pub fn renderToDeviceSummaries(writer: anytype, rows: []const ops_models_mod.ToDeviceSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => for (rows) |row| try renderToDeviceSummaryText(writer, row),
        .json => {
            try writer.writeByte('[');
            for (rows, 0..) |row, index| {
                if (index != 0) try writer.writeByte(',');
                try renderToDeviceSummaryJson(writer, row);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderRoomStateSummaries(writer: anytype, rows: []const ops_models_mod.RoomStateSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => for (rows) |row| try renderRoomStateSummaryText(writer, row),
        .json => {
            try writer.writeByte('[');
            for (rows, 0..) |row, index| {
                if (index != 0) try writer.writeByte(',');
                try renderRoomStateSummaryJson(writer, row);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderAccountDataSummaries(writer: anytype, rows: []const ops_models_mod.AccountDataSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => for (rows) |row| try renderAccountDataSummaryText(writer, row),
        .json => {
            try writer.writeByte('[');
            for (rows, 0..) |row, index| {
                if (index != 0) try writer.writeByte(',');
                try renderAccountDataSummaryJson(writer, row);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderHistoryEvents(writer: anytype, events: []const ops_models_mod.HistoryEvent, mode: OutputMode) !void {
    switch (mode) {
        .text => for (events) |event| try renderHistoryEventText(writer, event),
        .json => {
            try writer.writeByte('[');
            for (events, 0..) |event, index| {
                if (index != 0) try writer.writeByte(',');
                try renderHistoryEventJson(writer, event);
            }
            try writer.writeByte(']');
            try writer.writeByte('\n');
        },
    }
}

pub fn renderSyncStatus(writer: anytype, status: ops_models_mod.SyncStatus, mode: OutputMode) !void {
    switch (mode) {
        .text => try renderSyncStatusText(writer, status),
        .json => {
            try renderSyncStatusJson(writer, status);
            try writer.writeByte('\n');
        },
    }
}

pub fn renderRuntimeHealth(writer: anytype, health: ops_models_mod.MatrixRuntimeHealth, mode: OutputMode) !void {
    switch (mode) {
        .text => try renderRuntimeHealthText(writer, health),
        .json => {
            try renderRuntimeHealthJson(writer, health);
            try writer.writeByte('\n');
        },
    }
}

pub fn renderRuntimeReadiness(writer: anytype, readiness: ops_models_mod.MatrixRuntimeReadiness, mode: OutputMode) !void {
    switch (mode) {
        .text => try renderRuntimeReadinessText(writer, readiness),
        .json => {
            try renderRuntimeReadinessJson(writer, readiness);
            try writer.writeByte('\n');
        },
    }
}

pub fn renderRuntimeStatus(writer: anytype, status: ops_models_mod.RuntimeStatus, mode: OutputMode) !void {
    switch (mode) {
        .text => try renderRuntimeStatusText(writer, status),
        .json => {
            try renderRuntimeStatusJson(writer, status);
            try writer.writeByte('\n');
        },
    }
}

pub fn renderMatrixRecoveryKeyTransferSummary(
    writer: anytype,
    summary: ops_models_mod.MatrixRecoveryKeyTransferSummary,
    mode: OutputMode,
) !void {
    switch (mode) {
        .text => try renderMatrixRecoveryKeyTransferSummaryText(writer, summary),
        .json => {
            try renderMatrixRecoveryKeyTransferSummaryJson(writer, summary);
            try writer.writeByte('\n');
        },
    }
}

test "renderHistoryEvents text hides undecrypted encrypted payloads" {
    // Regression: text history output must not dump ciphertext JSON for undecrypted events.
    const event = try ops_models_mod.buildHistoryEvent(std.testing.allocator, .{
        .room_id = "!room:hs",
        .event_id = "$event",
        .sender = "@alice:hs",
        .event_type = "m.room.encrypted",
        .origin_server_ts = 123,
        .body = null,
        .message_type = null,
        .is_encrypted = true,
        .is_decrypted = false,
        .raw_content_json = "{\"ciphertext\":\"secret\"}",
        .normalized_content_json = "{\"ciphertext\":\"secret\"}",
        .receipt_summary = .{
            .receipt_count = 1,
            .latest_user_id = "@bob:hs",
            .latest_receipt_type = "m.read",
            .latest_receipt_ts = 1234,
        },
        .relation_summary = .{
            .kind = "reply",
            .related_event_id = "$root",
        },
    });
    defer event.deinit(std.testing.allocator);

    var stdout_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer stdout_buf.deinit(std.testing.allocator);

    try renderHistoryEvents(stdout_buf.writer(std.testing.allocator), &.{event}, .text);

    try std.testing.expectEqualStrings(
        "123\t$event\t@alice:hs\tencrypted message (not decrypted)\treply\t$root\t1\t@bob:hs\tm.read\t1234\n",
        stdout_buf.items,
    );
    try std.testing.expect(std.mem.indexOf(u8, stdout_buf.items, "\"ciphertext\":\"secret\"") == null);
}

test "renderDeviceSummaries text and json render normalized device rows" {
    const device_a = try ops_models_mod.buildDeviceSummary(std.testing.allocator, .{
        .user_id = "@alice:hs",
        .device_id = "DEV_A",
        .identity_key = "curve-a",
        .signing_key = "sign-a",
        .verified = true,
        .is_current_device = true,
    });
    defer device_a.deinit(std.testing.allocator);

    const device_b = try ops_models_mod.buildDeviceSummary(std.testing.allocator, .{
        .user_id = "@alice:hs",
        .device_id = "DEV_B",
        .identity_key = "curve-b",
        .signing_key = "sign-b",
        .verified = false,
        .is_current_device = false,
    });
    defer device_b.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderDeviceSummaries(text_buf.writer(std.testing.allocator), &.{ device_a, device_b }, .text);
    try std.testing.expectEqualStrings(
        "@alice:hs\tDEV_A\tcurve-a\tsign-a\ttrue\ttrue\n" ++
            "@alice:hs\tDEV_B\tcurve-b\tsign-b\tfalse\tfalse\n",
        text_buf.items,
    );

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderDeviceSummaries(json_buf.writer(std.testing.allocator), &.{ device_a, device_b }, .json);
    try std.testing.expectEqualStrings(
        "[{\"user_id\":\"@alice:hs\",\"device_id\":\"DEV_A\",\"identity_key\":\"curve-a\",\"signing_key\":\"sign-a\",\"verified\":true,\"is_current_device\":true},{\"user_id\":\"@alice:hs\",\"device_id\":\"DEV_B\",\"identity_key\":\"curve-b\",\"signing_key\":\"sign-b\",\"verified\":false,\"is_current_device\":false}]\n",
        json_buf.items,
    );
}

test "renderVerificationStatus text and json render local markers" {
    const status = try ops_models_mod.buildVerificationStatus(std.testing.allocator, .{
        .current_device_is_cross_signed = true,
        .ssss_default_key_present = true,
        .recovery_key_path_available = false,
        .last_verification_method = "recovery_key",
        .last_verified_at_ms = 1_234_567,
    });
    defer status.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderVerificationStatus(text_buf.writer(std.testing.allocator), status, .text);
    try std.testing.expectEqualStrings(
        "current_device_is_cross_signed\ttrue\n" ++
            "ssss_default_key_present\ttrue\n" ++
            "recovery_key_path_available\tfalse\n" ++
            "last_verification_method\trecovery_key\n" ++
            "last_verified_at_ms\t1234567\n",
        text_buf.items,
    );

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderVerificationStatus(json_buf.writer(std.testing.allocator), status, .json);
    try std.testing.expectEqualStrings(
        "{\"current_device_is_cross_signed\":true,\"ssss_default_key_present\":true,\"recovery_key_path_available\":false,\"last_verification_method\":\"recovery_key\",\"last_verified_at_ms\":1234567}\n",
        json_buf.items,
    );
}

test "renderRuntimeStatus text and json render operator markers" {
    const verification_status = try ops_models_mod.buildVerificationStatus(std.testing.allocator, .{
        .current_device_is_cross_signed = true,
        .ssss_default_key_present = true,
        .recovery_key_path_available = false,
        .last_verification_method = "recovery_key",
        .last_verified_at_ms = 1_234_567,
    });
    errdefer verification_status.deinit(std.testing.allocator);

    const failure_status = try ops_models_mod.buildMatrixRuntimeDeviceKeyRefreshFailureStatus(std.testing.allocator, .{
        .last_failed_at_ms = 9_876_543,
        .user_id = "@alice:hs",
        .error_name = "TestRefreshFailure",
        .error_message = "refreshDeviceKeysForUser failed",
    });
    errdefer failure_status.deinit(std.testing.allocator);

    const confidence_status = try ops_models_mod.buildMatrixRuntimeConfidenceStatus(std.testing.allocator, .{
        .sync_token_snapshot = "s-sync-status",
        .last_successful_sync_at_ms = 1_000,
        .last_sync_failure_at_ms = null,
        .last_sync_failure_error_name = null,
        .last_sync_failure_error_message = null,
        .consecutive_sync_failures = 0,
        .last_recovery_at_ms = 900,
        .daemon_start_at_ms = 800,
        .continuity_generation = 3,
    });
    errdefer confidence_status.deinit(std.testing.allocator);

    const room_key_backup_status = try ops_models_mod.buildMatrixRuntimeRoomKeyBackupStatus(std.testing.allocator, .{
        .version = "7",
        .public_key = "pub",
        .trusted = true,
        .enabled = true,
        .last_error = null,
    });
    errdefer room_key_backup_status.deinit(std.testing.allocator);

    const receipt_status = try ops_models_mod.buildMatrixRuntimeReceiptStatus(std.testing.allocator, .{
        .receipt_count = 1,
        .latest_room_id = "!alpha:hs",
        .latest_event_id = "$receipt",
        .latest_user_id = "@bob:hs",
        .latest_receipt_type = "m.read",
        .latest_receipt_ts = 2_500,
    });
    errdefer receipt_status.deinit(std.testing.allocator);

    const sync_token = try std.testing.allocator.dupe(u8, "s-sync-status");
    errdefer std.testing.allocator.free(sync_token);

    const status = ops_models_mod.buildRuntimeStatus(
        .{
            .sync_token = sync_token,
            .last_successful_sync_at_ms = 1_000,
            .freshness_age_ms = 500,
        },
        .{
            .state = .ready,
            .freshness_state = .fresh,
            .health = .{
                .state = .healthy,
                .last_sync_success_at = 1_000,
                .last_sync_failure_at = null,
                .consecutive_sync_failures = 0,
                .failure_error_name = null,
                .failure_error_message = null,
            },
        },
        .{
            .verification_status = verification_status,
            .recovery_status = .{
                .recovery_needed = false,
                .recovery_reason = null,
            },
            .room_key_backup_status = room_key_backup_status,
            .confidence = confidence_status,
            .pending_undecryptable_room_events = 2,
            .pending_to_device_key_events = 1,
            .device_key_refresh_failure = failure_status,
            .room_key_activity = .{
                .last_import_at_ms = 111,
                .last_request_at_ms = 222,
                .last_withheld_at_ms = 333,
            },
            .receipt_status = receipt_status,
        },
    );
    defer status.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderRuntimeStatus(text_buf.writer(std.testing.allocator), status, .text);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "readiness: ready\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "rollout_gate: pass\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "sync_health: healthy\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "sync_freshness: fresh\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "last_sync_success_at: 1000\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "consecutive_sync_failures: 0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "verification_status.current_device_is_cross_signed\ttrue\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.sync_token_snapshot\ts-sync-status\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.last_successful_sync_at_ms\t1000\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.last_sync_failure_at_ms\t<never>\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.last_sync_failure_error_name\t<none>\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.last_sync_failure_error_message\t<none>\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.consecutive_sync_failures\t0\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.last_recovery_at_ms\t900\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.daemon_start_at_ms\t800\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "runtime_confidence.continuity_generation\t3\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room_key_backup.enabled\ttrue\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room_key_backup.trusted\ttrue\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room_key_backup.version\t7\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room_key_backup.public_key\tpub\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room_key_backup.last_error\t<none>\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "pending_undecryptable_room_events\t2\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "device_key_refresh_failure.user_id\t@alice:hs\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room_key_activity.last_withheld_at_ms\t333\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "receipt_status.receipt_count\t1\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "receipt_status.latest_room_id\t!alpha:hs\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "receipt_status.latest_event_id\t$receipt\n") != null);

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderRuntimeStatus(json_buf.writer(std.testing.allocator), status, .json);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"operator_status\":") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"confidence\":{\"sync_token_snapshot\":\"s-sync-status\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"last_recovery_at_ms\":900") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"daemon_start_at_ms\":800") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"continuity_generation\":3") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"room_key_backup_status\":{\"enabled\":true,\"trusted\":true,\"version\":\"7\",\"public_key\":\"pub\",\"last_error\":null}") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"pending_undecryptable_room_events\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"user_id\":\"@alice:hs\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"receipt_status\":{\"receipt_count\":1,\"latest_room_id\":\"!alpha:hs\",\"latest_event_id\":\"$receipt\",\"latest_user_id\":\"@bob:hs\",\"latest_receipt_type\":\"m.read\",\"latest_receipt_ts\":2500}") != null);
}

test "renderMatrixRecoveryKeyTransferSummary text and json render bounded recovery counts" {
    const summary = ops_models_mod.MatrixRecoveryKeyTransferSummary{
        .format_version = 1,
        .has_olm_account = true,
        .olm_session_count = 2,
        .pending_olm_session_count = 1,
        .megolm_inbound_count = 3,
        .megolm_outbound_count = 4,
        .device_key_count = 5,
        .trust_payloads_present = true,
    };

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderMatrixRecoveryKeyTransferSummary(text_buf.writer(std.testing.allocator), summary, .text);
    try std.testing.expectEqualStrings(
        "format_version\t1\n" ++
            "has_olm_account\ttrue\n" ++
            "olm_session_count\t2\n" ++
            "pending_olm_session_count\t1\n" ++
            "megolm_inbound_count\t3\n" ++
            "megolm_outbound_count\t4\n" ++
            "device_key_count\t5\n" ++
            "trust_payloads_present\ttrue\n",
        text_buf.items,
    );

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderMatrixRecoveryKeyTransferSummary(json_buf.writer(std.testing.allocator), summary, .json);
    try std.testing.expectEqualStrings(
        "{\"format_version\":1,\"has_olm_account\":true,\"olm_session_count\":2,\"pending_olm_session_count\":1,\"megolm_inbound_count\":3,\"megolm_outbound_count\":4,\"device_key_count\":5,\"trust_payloads_present\":true}\n",
        json_buf.items,
    );
}

test "renderToDeviceSummaries text and json render normalized inbox rows" {
    const row = try ops_models_mod.buildToDeviceSummary(std.testing.allocator, .{
        .event_type = "m.key.verification.key",
        .inner_type = "m.room_key",
        .sender = "@alice:hs",
        .has_decrypted_payload = true,
        .sync_batch = "sync-1",
        .transaction_id = "txn-1",
    });
    defer row.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderToDeviceSummaries(text_buf.writer(std.testing.allocator), &.{row}, .text);
    try std.testing.expectEqualStrings(
        "m.key.verification.key\tm.room_key\t@alice:hs\ttrue\tsync-1\ttxn-1\n",
        text_buf.items,
    );

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderToDeviceSummaries(json_buf.writer(std.testing.allocator), &.{row}, .json);
    try std.testing.expectEqualStrings(
        "[{\"event_type\":\"m.key.verification.key\",\"inner_type\":\"m.room_key\",\"sender\":\"@alice:hs\",\"has_decrypted_payload\":true,\"sync_batch\":\"sync-1\",\"transaction_id\":\"txn-1\"}]\n",
        json_buf.items,
    );
}

test "renderRoomStateSummaries text and json render normalized room state rows" {
    const row = try ops_models_mod.buildRoomStateSummary(std.testing.allocator, .{
        .room_id = "!ops:hs",
        .lifecycle_state = "invite",
        .event_type = "m.room.encryption",
        .state_key = "",
        .content_json = "{\"algorithm\":\"m.megolm.v1.aes-sha2\"}",
    });
    defer row.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderRoomStateSummaries(text_buf.writer(std.testing.allocator), &.{row}, .text);
    try std.testing.expectEqualStrings(
        "!ops:hs\tinvite\tm.room.encryption\t\t{\"algorithm\":\"m.megolm.v1.aes-sha2\"}\n",
        text_buf.items,
    );

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderRoomStateSummaries(json_buf.writer(std.testing.allocator), &.{row}, .json);
    try std.testing.expectEqualStrings(
        "[{\"room_id\":\"!ops:hs\",\"lifecycle_state\":\"invite\",\"event_type\":\"m.room.encryption\",\"state_key\":\"\",\"content_json\":\"{\\\"algorithm\\\":\\\"m.megolm.v1.aes-sha2\\\"}\"}]\n",
        json_buf.items,
    );
}

test "renderAccountDataSummaries text and json render normalized scopes" {
    const account = try ops_models_mod.buildAccountDataSummary(std.testing.allocator, .{
        .scope = "account",
        .room_id = null,
        .event_type = "m.direct",
        .content_json = "{\"@alice:hs\":[\"!ops:hs\"]}",
    });
    defer account.deinit(std.testing.allocator);

    const room = try ops_models_mod.buildAccountDataSummary(std.testing.allocator, .{
        .scope = "room",
        .room_id = "!ops:hs",
        .event_type = "m.tag",
        .content_json = "{\"tags\":{\"work\":{\"order\":0.5}}}",
    });
    defer room.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    try renderAccountDataSummaries(text_buf.writer(std.testing.allocator), &.{ account, room }, .text);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "account\t<account>\tm.direct\t{\"@alice:hs\":[\"!ops:hs\"]}\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text_buf.items, "room\t!ops:hs\tm.tag\t{\"tags\":{\"work\":{\"order\":0.5}}}\n") != null);

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderAccountDataSummaries(json_buf.writer(std.testing.allocator), &.{ account, room }, .json);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"scope\":\"account\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"room_id\":null") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"scope\":\"room\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json_buf.items, "\"room_id\":\"!ops:hs\"") != null);
}

test "renderRoomSummaries text and json render lifecycle state labels" {
    const joined = try ops_models_mod.buildRoomSummary(std.testing.allocator, .{
        .room_id = "!join:hs",
        .lifecycle_state = "join",
        .name = "Join Room",
        .encryption_algorithm = null,
    });
    defer joined.deinit(std.testing.allocator);

    const invited = try ops_models_mod.buildRoomSummary(std.testing.allocator, .{
        .room_id = "!invite:hs",
        .lifecycle_state = "invite",
        .name = null,
        .encryption_algorithm = null,
    });
    defer invited.deinit(std.testing.allocator);

    const left = try ops_models_mod.buildRoomSummary(std.testing.allocator, .{
        .room_id = "!leave:hs",
        .lifecycle_state = "leave",
        .name = null,
        .encryption_algorithm = "m.megolm.v1.aes-sha2",
    });
    defer left.deinit(std.testing.allocator);

    var text_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer text_buf.deinit(std.testing.allocator);
    // Regression: room text output must stay fixed-width after lifecycle projection.
    try renderRoomSummaries(text_buf.writer(std.testing.allocator), &.{ joined, invited, left }, .text);
    try std.testing.expectEqualStrings(
        "!join:hs\tjoin\tJoin Room\t<none>\n" ++
            "!invite:hs\tinvite\t<none>\t<none>\n" ++
            "!leave:hs\tleave\t<none>\tm.megolm.v1.aes-sha2\n",
        text_buf.items,
    );

    var json_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer json_buf.deinit(std.testing.allocator);
    try renderRoomSummaries(json_buf.writer(std.testing.allocator), &.{ joined, invited, left }, .json);
    try std.testing.expectEqualStrings(
        "[{\"room_id\":\"!join:hs\",\"lifecycle_state\":\"join\",\"name\":\"Join Room\",\"encryption_algorithm\":null},{\"room_id\":\"!invite:hs\",\"lifecycle_state\":\"invite\",\"name\":null,\"encryption_algorithm\":null},{\"room_id\":\"!leave:hs\",\"lifecycle_state\":\"leave\",\"name\":null,\"encryption_algorithm\":\"m.megolm.v1.aes-sha2\"}]\n",
        json_buf.items,
    );
}
