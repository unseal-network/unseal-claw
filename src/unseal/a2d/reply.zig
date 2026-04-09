const std = @import("std");
const envelope = @import("envelope.zig");
const types = @import("types.zig");

pub const MessageMeta = envelope.MessageMeta;

pub const MessageMetaView = struct {
    id: []const u8,
    agent_id: []const u8,
    lease_id: ?[]const u8 = null,
    reply_to: ?[]const u8 = null,
    causation_id: ?[]const u8 = null,
    ts: i64,
    attempt: u32,
    deadline_ms: ?i64 = null,
};

pub const TaskResultStatus = types.TaskResultStatus;
pub const ToolResultStatus = types.ToolResultStatus;
pub const CapabilityKind = types.CapabilityKind;

pub const ContextRequestContent = struct {
    meta: MessageMetaView,
    reason: ?[]const u8 = null,
    known_lease_id: ?[]const u8 = null,
    want_memory_sync: ?bool = null,
    want_skill_index: ?bool = null,
};

pub const TaskAcceptedContent = struct {
    meta: MessageMetaView,
    task_id: []const u8,
};

pub const ToolAcceptedContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
};

pub const TaskResultContent = struct {
    task_id: []const u8,
    status: TaskResultStatus,
    message: ?[]const u8 = null,
    err: ?[]const u8 = null,
};

pub const TaskProgressContent = struct {
    task_id: []const u8,
    status: []const u8,
    percent: u8,
    message: ?[]const u8 = null,
};

pub const ToolResultContent = struct {
    meta: MessageMetaView,
    call_id: []const u8,
    status: ToolResultStatus,
    output_text: ?[]const u8 = null,
    structured_output: ?[]const u8 = null,
    error_code: ?[]const u8 = null,
    error_message: ?[]const u8 = null,
};

pub const CapabilityDescriptor = struct {
    name: []const u8,
    kind: CapabilityKind,
    summary: []const u8,
    direct_callable: bool,
    requires_agent: bool,
    parameters_json: ?[]const u8 = null,
};

pub const CapabilityListResultContent = struct {
    meta: MessageMetaView,
    capabilities: []const CapabilityDescriptor,
};

pub const CapabilityDescribeResultContent = struct {
    meta: MessageMetaView,
    capability: CapabilityDescriptor,
};

pub const ErrorContent = struct {
    meta: MessageMetaView,
    code: []const u8,
    message: []const u8,
    retryable: bool,
    related_id: ?[]const u8 = null,
    details_json: ?[]const u8 = null,
};

fn writeEnvelopePrefix(writer: anytype, msgtype: []const u8, meta: MessageMetaView) !void {
    try writer.print(
        "{{\"v\":1,\"msgtype\":{f},\"id\":{f},\"agent_id\":{f},\"ts\":{d},\"attempt\":{d}",
        .{
            std.json.fmt(msgtype, .{}),
            std.json.fmt(meta.id, .{}),
            std.json.fmt(meta.agent_id, .{}),
            meta.ts,
            meta.attempt,
        },
    );
    if (meta.lease_id) |value| {
        try writer.print(",\"lease_id\":{f}", .{std.json.fmt(value, .{})});
    }
    if (meta.deadline_ms) |value| {
        try writer.print(",\"deadline_ms\":{d}", .{value});
    }
    if (meta.reply_to) |value| {
        try writer.print(",\"reply_to\":{f}", .{std.json.fmt(value, .{})});
    }
    if (meta.causation_id) |value| {
        try writer.print(",\"causation_id\":{f}", .{std.json.fmt(value, .{})});
    }
}

fn capabilityKindString(kind: CapabilityKind) []const u8 {
    return switch (kind) {
        .tool => "tool",
        .skill => "skill",
        .device => "device",
    };
}

fn writeCapabilityDescriptor(writer: anytype, descriptor: CapabilityDescriptor) !void {
    try writer.print(
        "{{\"name\":{f},\"kind\":{f},\"summary\":{f},\"direct_callable\":{},\"requires_agent\":{}",
        .{
            std.json.fmt(descriptor.name, .{}),
            std.json.fmt(capabilityKindString(descriptor.kind), .{}),
            std.json.fmt(descriptor.summary, .{}),
            descriptor.direct_callable,
            descriptor.requires_agent,
        },
    );
    if (descriptor.parameters_json) |value| {
        try writer.print(",\"parameters_json\":{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("}");
}

fn taskResultStatusString(status: TaskResultStatus) []const u8 {
    return switch (status) {
        .completed => "completed",
        .failed => "failed",
    };
}

fn toolResultStatusString(status: ToolResultStatus) []const u8 {
    return switch (status) {
        .completed => "completed",
        .failed => "failed",
    };
}

fn eventMetaView(meta: types.EventMeta) MessageMetaView {
    return .{
        .id = meta.message_id,
        .agent_id = meta.agent_id,
        .lease_id = meta.lease_id,
        .reply_to = meta.reply_to,
        .causation_id = meta.causation_id,
        .ts = meta.ts,
        .attempt = meta.attempt,
        .deadline_ms = meta.deadline_ms,
    };
}

pub fn serializeContextRequest(allocator: std.mem.Allocator, content: ContextRequestContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "context.request", content.meta);
    try writer.writeAll(",\"content\":{");

    var wrote_field = false;
    if (content.reason) |value| {
        try writer.print("\"reason\":{f}", .{std.json.fmt(value, .{})});
        wrote_field = true;
    }
    if (content.known_lease_id) |value| {
        if (wrote_field) try writer.writeAll(",");
        try writer.print("\"known_lease_id\":{f}", .{std.json.fmt(value, .{})});
        wrote_field = true;
    }
    if (content.want_memory_sync) |value| {
        if (wrote_field) try writer.writeAll(",");
        try writer.print("\"want_memory_sync\":{}", .{value});
        wrote_field = true;
    }
    if (content.want_skill_index) |value| {
        if (wrote_field) try writer.writeAll(",");
        try writer.print("\"want_skill_index\":{}", .{value});
    }

    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeTaskAccepted(allocator: std.mem.Allocator, content: TaskAcceptedContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "task.accepted", content.meta);
    try writer.writeAll(",\"content\":{\"task_id\":");
    try writer.print("{f}", .{std.json.fmt(content.task_id, .{})});
    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeToolAccepted(allocator: std.mem.Allocator, content: ToolAcceptedContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "tool.accepted", content.meta);
    try writer.writeAll(",\"content\":{\"call_id\":");
    try writer.print("{f}", .{std.json.fmt(content.call_id, .{})});
    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeToolResult(allocator: std.mem.Allocator, content: ToolResultContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "tool.result", content.meta);
    try writer.print(",\"content\":{{\"call_id\":{f},\"status\":{f}", .{
        std.json.fmt(content.call_id, .{}),
        std.json.fmt(toolResultStatusString(content.status), .{}),
    });
    if (content.output_text) |value| {
        try writer.print(",\"output_text\":{f}", .{std.json.fmt(value, .{})});
    }
    if (content.structured_output) |value| {
        try writer.print(",\"structured_output\":{f}", .{std.json.fmt(value, .{})});
    }
    if (content.error_code) |value| {
        try writer.print(",\"error_code\":{f}", .{std.json.fmt(value, .{})});
    }
    if (content.error_message) |value| {
        try writer.print(",\"error_message\":{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeCapabilityListResult(allocator: std.mem.Allocator, content: CapabilityListResultContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "capability.list.result", content.meta);
    try writer.writeAll(",\"content\":{\"capabilities\":[");
    for (content.capabilities, 0..) |descriptor, index| {
        if (index != 0) try writer.writeAll(",");
        try writeCapabilityDescriptor(writer, descriptor);
    }
    try writer.writeAll("]}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeCapabilityDescribeResult(allocator: std.mem.Allocator, content: CapabilityDescribeResultContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "capability.describe.result", content.meta);
    try writer.writeAll(",\"content\":{\"capability\":");
    try writeCapabilityDescriptor(writer, content.capability);
    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeError(allocator: std.mem.Allocator, content: ErrorContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writeEnvelopePrefix(writer, "error", content.meta);
    try writer.writeAll(",\"content\":{\"code\":");
    try writer.print("{f}", .{std.json.fmt(content.code, .{})});
    try writer.writeAll(",\"message\":");
    try writer.print("{f}", .{std.json.fmt(content.message, .{})});
    try writer.print(",\"retryable\":{}", .{content.retryable});
    if (content.related_id) |value| {
        try writer.print(",\"related_id\":{f}", .{std.json.fmt(value, .{})});
    }
    if (content.details_json) |value| {
        try writer.print(",\"details_json\":{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeTaskResult(allocator: std.mem.Allocator, content: TaskResultContent) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writer.writeAll("{\"msgtype\":\"task.result\",\"content\":{\"task_id\":");
    try writer.print("{f}", .{std.json.fmt(content.task_id, .{})});
    try writer.writeAll(",\"status\":");
    try writer.print("{f}", .{std.json.fmt(taskResultStatusString(content.status), .{})});
    if (content.message) |value| {
        try writer.print(",\"message\":{f}", .{std.json.fmt(value, .{})});
    }
    if (content.err) |value| {
        try writer.print(",\"error\":{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("}}");
    return buf.toOwnedSlice(allocator);
}

const VALID_TASK_PROGRESS_STATUSES = [_][]const u8{
    "pending",
    "running",
    "paused",
    "retrying",
};

fn isValidTaskProgressStatus(status: []const u8) bool {
    for (VALID_TASK_PROGRESS_STATUSES) |allowed| {
        if (std.mem.eql(u8, status, allowed)) return true;
    }
    return false;
}

pub fn serializeTaskProgress(allocator: std.mem.Allocator, content: TaskProgressContent) ![]u8 {
    if (!isValidTaskProgressStatus(content.status)) return error.InvalidTaskProgressStatus;
    if (content.percent > 100) return error.InvalidTaskProgressPercent;

    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(allocator);
    const writer = buf.writer(allocator);

    try writer.writeAll("{\"msgtype\":\"task.progress\",\"content\":{\"task_id\":");
    try writer.print("{f}", .{std.json.fmt(content.task_id, .{})});
    try writer.writeAll(",\"status\":");
    try writer.print("{f}", .{std.json.fmt(content.status, .{})});
    try writer.print(",\"progress\":{{\"percent\":{d}", .{content.percent});
    if (content.message) |value| {
        try writer.print(",\"message\":{f}", .{std.json.fmt(value, .{})});
    }
    try writer.writeAll("}}}");
    return buf.toOwnedSlice(allocator);
}

pub fn serializeEvent(allocator: std.mem.Allocator, event: types.BusinessEvent) ![]u8 {
    return switch (event.payload) {
        .task_accepted => |value| serializeTaskAccepted(allocator, .{
            .meta = eventMetaView(event.meta),
            .task_id = value.task_id,
        }),
        .task_progress => |value| blk: {
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            errdefer buf.deinit(allocator);
            const writer = buf.writer(allocator);
            try writeEnvelopePrefix(writer, "task.progress", eventMetaView(event.meta));
            try writer.writeAll(",\"content\":{\"task_id\":");
            try writer.print("{f}", .{std.json.fmt(value.task_id, .{})});
            try writer.writeAll(",\"status\":");
            try writer.print("{f}", .{std.json.fmt(value.status, .{})});
            try writer.print(",\"progress\":{{\"percent\":{d}", .{value.percent});
            if (value.message) |message| {
                try writer.print(",\"message\":{f}", .{std.json.fmt(message, .{})});
            }
            try writer.writeAll("}}}");
            break :blk buf.toOwnedSlice(allocator);
        },
        .task_result => |value| blk: {
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            errdefer buf.deinit(allocator);
            const writer = buf.writer(allocator);
            try writeEnvelopePrefix(writer, "task.result", eventMetaView(event.meta));
            try writer.writeAll(",\"content\":{\"task_id\":");
            try writer.print("{f}", .{std.json.fmt(value.task_id, .{})});
            try writer.writeAll(",\"status\":");
            try writer.print("{f}", .{std.json.fmt(taskResultStatusString(value.status), .{})});
            if (value.output_text) |output_text| {
                try writer.print(",\"output_text\":{f}", .{std.json.fmt(output_text, .{})});
            }
            if (value.structured_output) |structured_output| {
                try writer.print(",\"structured_output\":{f}", .{std.json.fmt(structured_output, .{})});
            }
            if (value.error_code) |error_code| {
                try writer.print(",\"error_code\":{f}", .{std.json.fmt(error_code, .{})});
            }
            if (value.error_message) |error_message| {
                try writer.print(",\"error_message\":{f}", .{std.json.fmt(error_message, .{})});
            }
            try writer.writeAll("}}");
            break :blk buf.toOwnedSlice(allocator);
        },
        .tool_accepted => |value| serializeToolAccepted(allocator, .{
            .meta = eventMetaView(event.meta),
            .call_id = value.call_id,
        }),
        .tool_progress => |value| blk: {
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            errdefer buf.deinit(allocator);
            const writer = buf.writer(allocator);
            try writeEnvelopePrefix(writer, "tool.progress", eventMetaView(event.meta));
            try writer.writeAll(",\"content\":{\"call_id\":");
            try writer.print("{f}", .{std.json.fmt(value.call_id, .{})});
            try writer.writeAll(",\"status\":");
            try writer.print("{f}", .{std.json.fmt(value.status, .{})});
            try writer.print(",\"progress\":{{\"percent\":{d}", .{value.percent});
            if (value.message) |message| {
                try writer.print(",\"message\":{f}", .{std.json.fmt(message, .{})});
            }
            try writer.writeAll("}}}");
            break :blk buf.toOwnedSlice(allocator);
        },
        .tool_output => |value| blk: {
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            errdefer buf.deinit(allocator);
            const writer = buf.writer(allocator);
            try writeEnvelopePrefix(writer, "tool.output", eventMetaView(event.meta));
            try writer.writeAll(",\"content\":{\"call_id\":");
            try writer.print("{f}", .{std.json.fmt(value.call_id, .{})});
            if (value.output_text) |output_text| {
                try writer.print(",\"output_text\":{f}", .{std.json.fmt(output_text, .{})});
            }
            if (value.structured_output) |structured_output| {
                try writer.print(",\"structured_output\":{f}", .{std.json.fmt(structured_output, .{})});
            }
            try writer.writeAll("}}");
            break :blk buf.toOwnedSlice(allocator);
        },
        .tool_result => |value| serializeToolResult(allocator, .{
            .meta = eventMetaView(event.meta),
            .call_id = value.call_id,
            .status = value.status,
            .output_text = value.output_text,
            .structured_output = value.structured_output,
            .error_code = value.error_code,
            .error_message = value.error_message,
        }),
        .capability_list_result => |value| blk: {
            var buf: std.ArrayListUnmanaged(CapabilityDescriptor) = .empty;
            defer buf.deinit(allocator);
            try buf.ensureTotalCapacity(allocator, value.capabilities.len);
            for (value.capabilities) |descriptor| {
                buf.appendAssumeCapacity(.{
                    .name = descriptor.name,
                    .kind = descriptor.kind,
                    .summary = descriptor.summary,
                    .direct_callable = descriptor.direct_callable,
                    .requires_agent = descriptor.requires_agent,
                    .parameters_json = descriptor.parameters_json,
                });
            }
            break :blk serializeCapabilityListResult(allocator, .{
                .meta = eventMetaView(event.meta),
                .capabilities = buf.items,
            });
        },
        .capability_describe_result => |value| serializeCapabilityDescribeResult(allocator, .{
            .meta = eventMetaView(event.meta),
            .capability = .{
                .name = value.capability.name,
                .kind = value.capability.kind,
                .summary = value.capability.summary,
                .direct_callable = value.capability.direct_callable,
                .requires_agent = value.capability.requires_agent,
                .parameters_json = value.capability.parameters_json,
            },
        }),
        .protocol_error => |value| serializeError(allocator, .{
            .meta = eventMetaView(event.meta),
            .code = value.code,
            .message = value.message,
            .retryable = value.retryable,
            .related_id = value.related_id,
            .details_json = value.details_json,
        }),
    };
}

test "serializeEvent emits task.result envelope" {
    const testing = std.testing;

    var event = try types.BusinessEvent.initTaskResult(
        testing.allocator,
        "reply-1",
        "@agent:hs",
        "task-1",
        .completed,
        "all done",
        null,
        null,
        null,
    );
    defer event.deinit(testing.allocator);
    event.meta.lease_id = try testing.allocator.dupe(u8, "lease-1");
    event.meta.reply_to = try testing.allocator.dupe(u8, "req-1");
    event.meta.causation_id = try testing.allocator.dupe(u8, "req-1");
    event.meta.ts = 123;
    event.meta.attempt = 2;

    const json = try serializeEvent(testing.allocator, event);
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try testing.expectEqualStrings("task.result", root.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), root.get("v").?.integer);
    try testing.expectEqualStrings("reply-1", root.get("id").?.string);
    try testing.expectEqualStrings("@agent:hs", root.get("agent_id").?.string);
    try testing.expectEqualStrings("lease-1", root.get("lease_id").?.string);
    try testing.expectEqualStrings("req-1", root.get("reply_to").?.string);
    try testing.expectEqualStrings("req-1", root.get("causation_id").?.string);
    try testing.expectEqual(@as(i64, 123), root.get("ts").?.integer);
    try testing.expectEqual(@as(i64, 2), root.get("attempt").?.integer);

    const content = root.get("content").?.object;
    try testing.expectEqualStrings("task-1", content.get("task_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("all done", content.get("output_text").?.string);
}

test "serializeTaskResult keeps runtime compatibility payload shape" {
    const testing = std.testing;

    const json = try serializeTaskResult(testing.allocator, .{
        .task_id = "task-compat-1",
        .status = .completed,
        .message = "done",
        .err = null,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try testing.expectEqualStrings("task.result", root.get("msgtype").?.string);
    const content = root.get("content").?.object;
    try testing.expectEqualStrings("task-compat-1", content.get("task_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("done", content.get("message").?.string);
}

test "serializeTaskProgress keeps runtime compatibility payload shape" {
    const testing = std.testing;

    const json = try serializeTaskProgress(testing.allocator, .{
        .task_id = "task-compat-2",
        .status = "running",
        .percent = 45,
        .message = "halfway",
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try testing.expectEqualStrings("task.progress", root.get("msgtype").?.string);
    const content = root.get("content").?.object;
    try testing.expectEqualStrings("task-compat-2", content.get("task_id").?.string);
    try testing.expectEqualStrings("running", content.get("status").?.string);
    const progress = content.get("progress").?.object;
    try testing.expectEqual(@as(i64, 45), progress.get("percent").?.integer);
    try testing.expectEqualStrings("halfway", progress.get("message").?.string);
}

test "serializeToolResult keeps runtime compatibility envelope shape" {
    const testing = std.testing;

    const json = try serializeToolResult(testing.allocator, .{
        .meta = .{
            .id = "reply-tool-1",
            .agent_id = "@agent:hs",
            .lease_id = "lease-1",
            .reply_to = "req-tool-1",
            .causation_id = "req-tool-1",
            .ts = 10,
            .attempt = 1,
            .deadline_ms = null,
        },
        .call_id = "call-1",
        .status = .completed,
        .output_text = "ok",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try testing.expectEqualStrings("tool.result", root.get("msgtype").?.string);
    try testing.expectEqualStrings("reply-tool-1", root.get("id").?.string);
    try testing.expectEqualStrings("@agent:hs", root.get("agent_id").?.string);
    try testing.expectEqualStrings("lease-1", root.get("lease_id").?.string);
    const content = root.get("content").?.object;
    try testing.expectEqualStrings("call-1", content.get("call_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("ok", content.get("output_text").?.string);
}

fn makeOwnedEventMeta(
    allocator: std.mem.Allocator,
    id: []const u8,
    agent_id: []const u8,
) !types.EventMeta {
    return .{
        .message_id = try allocator.dupe(u8, id),
        .agent_id = try allocator.dupe(u8, agent_id),
        .lease_id = null,
        .reply_to = null,
        .causation_id = null,
        .ts = 1,
        .attempt = 1,
        .deadline_ms = null,
    };
}

test "serializeEvent emits valid task.progress envelope" {
    const testing = std.testing;

    var event = types.BusinessEvent{
        .meta = try makeOwnedEventMeta(testing.allocator, "reply-progress-1", "@agent:hs"),
        .payload = .{ .task_progress = .{
            .task_id = try testing.allocator.dupe(u8, "task-1"),
            .status = try testing.allocator.dupe(u8, "running"),
            .percent = 45,
            .message = try testing.allocator.dupe(u8, "halfway"),
        } },
    };
    defer event.deinit(testing.allocator);

    // Regression: progress event serialization must not over-close the JSON object.
    const json = try serializeEvent(testing.allocator, event);
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try testing.expectEqualStrings("task.progress", root.get("msgtype").?.string);
    const progress = root.get("content").?.object.get("progress").?.object;
    try testing.expectEqual(@as(i64, 45), progress.get("percent").?.integer);
    try testing.expectEqualStrings("halfway", progress.get("message").?.string);
}

test "serializeEvent emits valid tool.progress envelope" {
    const testing = std.testing;

    var event = types.BusinessEvent{
        .meta = try makeOwnedEventMeta(testing.allocator, "reply-progress-2", "@agent:hs"),
        .payload = .{ .tool_progress = .{
            .call_id = try testing.allocator.dupe(u8, "call-1"),
            .status = try testing.allocator.dupe(u8, "running"),
            .percent = 10,
            .message = try testing.allocator.dupe(u8, "starting"),
        } },
    };
    defer event.deinit(testing.allocator);

    // Regression: tool progress event serialization must not over-close the JSON object.
    const json = try serializeEvent(testing.allocator, event);
    defer testing.allocator.free(json);

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();

    const root = parsed.value.object;
    try testing.expectEqualStrings("tool.progress", root.get("msgtype").?.string);
    const progress = root.get("content").?.object.get("progress").?.object;
    try testing.expectEqual(@as(i64, 10), progress.get("percent").?.integer);
    try testing.expectEqualStrings("starting", progress.get("message").?.string);
}
