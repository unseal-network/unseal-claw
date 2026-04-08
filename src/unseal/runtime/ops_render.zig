const std = @import("std");

const ops_models_mod = @import("ops_models.zig");

pub const OutputMode = enum {
    text,
    json,
};

fn jsonLine(writer: anytype, allocator: std.mem.Allocator, value: anytype) !void {
    const rendered = try std.json.Stringify.valueAlloc(allocator, value, .{});
    defer allocator.free(rendered);
    try writer.print("{s}\n", .{rendered});
}

fn roomSummaryPayload(room: ops_models_mod.RoomSummary) []const u8 {
    return room.encryption_algorithm orelse "";
}

pub fn renderRooms(writer: anytype, allocator: std.mem.Allocator, rooms: []const ops_models_mod.RoomSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => {
            for (rooms) |room| {
                try writer.print("{s}", .{room.room_id});
                if (room.name) |value| try writer.print("\t{s}", .{value});
                if (room.encryption_algorithm) |value| try writer.print("\t{s}", .{value});
                try writer.writeByte('\n');
            }
        },
        .json => {
            for (rooms) |room| {
                try jsonLine(writer, allocator, room);
            }
        },
    }
}

pub fn renderMembers(writer: anytype, allocator: std.mem.Allocator, members: []const ops_models_mod.MemberSummary, mode: OutputMode) !void {
    switch (mode) {
        .text => {
            for (members) |member| {
                try writer.print("{s}\t{s}", .{ member.user_id, member.membership });
                if (member.display_name) |value| try writer.print("\t{s}", .{value});
                try writer.writeByte('\n');
            }
        },
        .json => {
            for (members) |member| {
                try jsonLine(writer, allocator, member);
            }
        },
    }
}

fn historyTextPayload(event: ops_models_mod.HistoryEvent) []const u8 {
    return event.body orelse event.decrypted_json orelse event.content_json;
}

pub fn renderHistory(writer: anytype, allocator: std.mem.Allocator, events: []const ops_models_mod.HistoryEvent, mode: OutputMode) !void {
    switch (mode) {
        .text => {
            for (events) |event| {
                try writer.print(
                    "{d}\t{s}\t{s}\t{s}\n",
                    .{ event.origin_server_ts, event.event_id, event.sender, historyTextPayload(event) },
                );
            }
        },
        .json => {
            for (events) |event| {
                try jsonLine(writer, allocator, event);
            }
        },
    }
}

pub fn renderSyncStatus(writer: anytype, allocator: std.mem.Allocator, status: ops_models_mod.SyncStatus, mode: OutputMode) !void {
    switch (mode) {
        .text => {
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
        },
        .json => try jsonLine(writer, allocator, status),
    }
}

fn runtimeHealthStateText(state: ops_models_mod.MatrixRuntimeHealthState) []const u8 {
    return switch (state) {
        .unknown => "unknown",
        .healthy => "healthy",
        .degraded => "degraded",
    };
}

fn runtimeFreshnessStateText(state: ops_models_mod.MatrixRuntimeFreshnessState) []const u8 {
    return switch (state) {
        .unknown => "unknown",
        .fresh => "fresh",
        .stale => "stale",
    };
}

fn runtimeReadinessStateText(state: ops_models_mod.MatrixRuntimeReadinessState) []const u8 {
    return switch (state) {
        .not_ready => "not-ready",
        .stale => "stale",
        .degraded => "degraded",
        .ready => "ready",
    };
}

pub fn renderRuntimeHealth(writer: anytype, allocator: std.mem.Allocator, health: ops_models_mod.MatrixRuntimeHealth, mode: OutputMode) !void {
    switch (mode) {
        .text => {
            try writer.print("status: {s}\n", .{runtimeHealthStateText(health.state)});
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
        },
        .json => try jsonLine(writer, allocator, health),
    }
}

pub fn renderRuntimeReadiness(writer: anytype, allocator: std.mem.Allocator, readiness: ops_models_mod.MatrixRuntimeReadiness, mode: OutputMode) !void {
    switch (mode) {
        .text => {
            try writer.print("readiness: {s}\n", .{runtimeReadinessStateText(readiness.state)});
            try writer.print("rollout_gate: {s}\n", .{if (readiness.state == .ready) "pass" else "block"});
            try writer.print("sync_health: {s}\n", .{runtimeHealthStateText(readiness.health.state)});
            try writer.print("sync_freshness: {s}\n", .{runtimeFreshnessStateText(readiness.freshness_state)});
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
        },
        .json => try jsonLine(writer, allocator, readiness),
    }
}

pub fn renderRuntimeStatus(writer: anytype, allocator: std.mem.Allocator, status: ops_models_mod.RuntimeStatus, mode: OutputMode) !void {
    switch (mode) {
        .text => {
            try renderSyncStatus(writer, allocator, status.sync_status, .text);
            try writer.writeByte('\n');
            try renderRuntimeReadiness(writer, allocator, status.readiness, .text);
        },
        .json => try jsonLine(writer, allocator, status),
    }
}
