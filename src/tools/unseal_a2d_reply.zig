const std = @import("std");
const root = @import("root.zig");
const Tool = root.Tool;
const ToolResult = root.ToolResult;
const JsonObjectMap = root.JsonObjectMap;
const reply_bridge_mod = @import("../unseal/runtime/reply_bridge.zig");
const a2d_protocol_mod = @import("../unseal/runtime/a2d_protocol.zig");

fn isProgressStatus(status: []const u8) bool {
    return std.mem.eql(u8, status, "queued") or
        std.mem.eql(u8, status, "pending") or
        std.mem.eql(u8, status, "running") or
        std.mem.eql(u8, status, "blocked") or
        std.mem.eql(u8, status, "paused") or
        std.mem.eql(u8, status, "waiting_input") or
        std.mem.eql(u8, status, "retrying");
}

pub const UnsealA2DReplyTool = struct {
    reply_bridge: ?*reply_bridge_mod.ReplyBridge = null,
    default_agent_id: ?[]const u8 = null,
    default_lease_id: ?[]const u8 = null,
    default_reply_to: ?[]const u8 = null,
    default_causation_id: ?[]const u8 = null,
    emit_seq: u64 = 0,

    fn buildFallbackMeta(
        self: *@This(),
        allocator: std.mem.Allocator,
        args: JsonObjectMap,
        target_user_id: []const u8,
        entity_id: []const u8,
    ) !a2d_protocol_mod.MessageMetaView {
        self.emit_seq += 1;
        const meta_id = try std.fmt.allocPrint(allocator, "local-{d}-{d}-{s}", .{ std.time.milliTimestamp(), self.emit_seq, entity_id });
        const agent_id = if (root.getString(args, "agent_id")) |value|
        try allocator.dupe(u8, value)
    else if (self.default_agent_id) |value|
        try allocator.dupe(u8, value)
    else
        try allocator.dupe(u8, target_user_id);
        const reply_to = if (root.getString(args, "reply_to")) |value|
        try allocator.dupe(u8, value)
    else if (self.default_reply_to) |value|
        try allocator.dupe(u8, value)
    else
        try allocator.dupe(u8, entity_id);
        const causation_id = if (root.getString(args, "causation_id")) |value|
        try allocator.dupe(u8, value)
    else if (self.default_causation_id) |value|
        try allocator.dupe(u8, value)
    else
        try allocator.dupe(u8, entity_id);
        const lease_id = if (root.getString(args, "lease_id")) |value|
        try allocator.dupe(u8, value)
    else if (self.default_lease_id) |value|
        try allocator.dupe(u8, value)
    else
        null;

        return .{
            .id = meta_id,
            .agent_id = agent_id,
            .lease_id = lease_id,
            .reply_to = reply_to,
            .causation_id = causation_id,
            .ts = std.time.milliTimestamp(),
            .attempt = 1,
        };
    }

    pub const tool_name = "unseal_a2d_reply";
    pub const tool_description = "Send an A2D task.progress or task.result reply to the assigned cloud recipient.";
    pub const tool_params =
        \\{"type":"object","properties":{"kind":{"type":"string","enum":["progress","result"],"description":"Reply type to send"},"target_user_id":{"type":"string","minLength":1,"description":"Target cloud user ID"},"target_device_id":{"type":"string","minLength":1,"description":"Target device ID"},"task_id":{"type":"string","minLength":1,"description":"Task identifier"},"status":{"type":"string","minLength":1,"description":"Reply status"},"percent":{"type":"integer","minimum":0,"maximum":100,"description":"Progress percent for task.progress"},"message":{"type":"string","description":"Optional progress or result message"},"result_json":{"type":"string","description":"JSON text to embed in task.result message"},"error_message":{"type":"string","description":"Error text to embed in task.result"}},"required":["kind","target_user_id","target_device_id","task_id","status"]}
    ;

    pub const vtable = root.ToolVTable(@This());

    pub fn tool(self: *UnsealA2DReplyTool) Tool {
        return .{
            .ptr = @ptrCast(self),
            .vtable = &vtable,
        };
    }

    pub fn execute(self: *UnsealA2DReplyTool, allocator: std.mem.Allocator, args: JsonObjectMap) !ToolResult {
        const kind_raw = root.getString(args, "kind") orelse
            return ToolResult.fail("Missing 'kind' parameter");
        const kind = std.mem.trim(u8, kind_raw, " \t\n\r");
        if (kind.len == 0) return ToolResult.fail("'kind' must not be empty");

        const target_user_id_raw = root.getString(args, "target_user_id") orelse
            return ToolResult.fail("Missing 'target_user_id' parameter");
        const target_user_id = std.mem.trim(u8, target_user_id_raw, " \t\n\r");
        if (target_user_id.len == 0) return ToolResult.fail("'target_user_id' must not be empty");

        const target_device_id_raw = root.getString(args, "target_device_id") orelse
            return ToolResult.fail("Missing 'target_device_id' parameter");
        const target_device_id = std.mem.trim(u8, target_device_id_raw, " \t\n\r");
        if (target_device_id.len == 0) return ToolResult.fail("'target_device_id' must not be empty");

        const task_id_raw = root.getString(args, "task_id") orelse
            return ToolResult.fail("Missing 'task_id' parameter");
        const task_id = std.mem.trim(u8, task_id_raw, " \t\n\r");
        if (task_id.len == 0) return ToolResult.fail("'task_id' must not be empty");

        const status_raw = root.getString(args, "status") orelse
            return ToolResult.fail("Missing 'status' parameter");
        const status = std.mem.trim(u8, status_raw, " \t\n\r");
        if (status.len == 0) return ToolResult.fail("'status' must not be empty");

        const reply_bridge = self.reply_bridge orelse
            return ToolResult.fail("unseal_a2d_reply is not connected to a reply bridge");

        const target = reply_bridge_mod.ReplyTarget{
            .user_id = target_user_id,
            .device_id = target_device_id,
        };

        if (std.mem.eql(u8, kind, "progress")) {
            if (!isProgressStatus(status)) {
                return ToolResult.fail("Invalid progress status");
            }

            const percent = if (root.getInt(args, "percent")) |value| blk: {
                if (value < 0 or value > 100) {
                    return ToolResult.fail("'percent' must be between 0 and 100");
                }
                break :blk @as(u8, @intCast(value));
            } else 0;

            const message = root.getString(args, "message");
            const meta = try self.buildFallbackMeta(allocator, args, target_user_id, task_id);
            defer freeFallbackMeta(allocator, &meta);
            reply_bridge.sendTaskProgress(target, .{
                .meta = meta,
                .task_id = task_id,
                .state = status,
                .percent = percent,
                .message = message,
                .structured_state = null,
                .eta_ms = null,
            }) catch return ToolResult.fail("Failed to send task.progress");

            return ToolResult.ok("task.progress sent");
        }

        if (!std.mem.eql(u8, kind, "result")) {
            return ToolResult.fail("kind must be 'progress' or 'result'");
        }

        const result_status = std.meta.stringToEnum(a2d_protocol_mod.TaskResultStatus, status) orelse
            return ToolResult.fail("Invalid result status");
        const result_json = root.getString(args, "result_json");
        const message = if (result_json != null) result_json else root.getString(args, "message");
        const error_message = root.getString(args, "error_message");
        const meta = try self.buildFallbackMeta(allocator, args, target_user_id, task_id);
        defer freeFallbackMeta(allocator, &meta);

        reply_bridge.sendTaskResult(target, .{
            .meta = meta,
            .task_id = task_id,
            .status = result_status,
            .output_text = if (result_status == .completed) message else null,
            .structured_output = null,
            .error_code = if (result_status == .completed) null else "task_execution_failed",
            .error_message = if (result_status == .completed) null else error_message orelse message,
        }) catch return ToolResult.fail("Failed to send task.result");

        return ToolResult.ok("task.result sent");
    }
};

fn freeFallbackMeta(allocator: std.mem.Allocator, meta: *const a2d_protocol_mod.MessageMetaView) void {
    allocator.free(meta.id);
    allocator.free(meta.agent_id);
    if (meta.lease_id) |value| allocator.free(value);
    if (meta.reply_to) |value| allocator.free(value);
    if (meta.causation_id) |value| allocator.free(value);
}

const testing = std.testing;

const CaptureState = struct {
    allocator: std.mem.Allocator,
    target: ?reply_bridge_mod.ReplyTarget = null,
    message_json: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.message_json) |value| self.allocator.free(value);
    }
};

var send_capture_state: ?*CaptureState = null;

fn captureSendReply(_: *anyopaque, allocator: std.mem.Allocator, target: reply_bridge_mod.ReplyTarget, message_json: []const u8) !void {
    const state = send_capture_state orelse return error.MissingCaptureState;
    state.target = target;
    if (state.message_json) |value| state.allocator.free(value);
    state.message_json = try state.allocator.dupe(u8, message_json);
    _ = allocator;
}

test "unseal_a2d_reply tool metadata" {
    var tool = UnsealA2DReplyTool{};
    const t = tool.tool();
    try testing.expectEqualStrings("unseal_a2d_reply", t.name());
    try testing.expect(t.description().len > 0);
    try testing.expect(t.parametersJson().len > 0);
}

test "unseal_a2d_reply without bridge fails explicitly" {
    var tool = UnsealA2DReplyTool{};
    const parsed = try root.parseTestArgs(
        "{\"kind\":\"progress\",\"target_user_id\":\"@alice:example.com\",\"target_device_id\":\"DEVICE\",\"task_id\":\"task-1\",\"status\":\"running\"}",
    );
    defer parsed.deinit();

    const result = try tool.execute(testing.allocator, parsed.value.object);
    try testing.expect(!result.success);
    try testing.expectEqualStrings("unseal_a2d_reply is not connected to a reply bridge", result.error_msg.?);
}

test "unseal_a2d_reply sends task.progress through the bridge" {
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = reply_bridge_mod.ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    var tool = UnsealA2DReplyTool{ .reply_bridge = &bridge };

    const parsed = try root.parseTestArgs(
        "{\"kind\":\"progress\",\"target_user_id\":\"@alice:example.com\",\"target_device_id\":\"DEVICE\",\"task_id\":\"task-1\",\"status\":\"running\",\"percent\":42,\"message\":\"halfway\"}",
    );
    defer parsed.deinit();

    const result = try tool.execute(testing.allocator, parsed.value.object);
    try testing.expect(result.success);

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed_message = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed_message.deinit();
    const obj = parsed_message.value.object;
    try testing.expectEqualStrings("task.progress", obj.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), obj.get("v").?.integer);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-1", content.get("task_id").?.string);
    try testing.expectEqualStrings("running", content.get("state").?.string);
    try testing.expectEqual(@as(i64, 42), content.get("percent").?.integer);
    try testing.expectEqualStrings("halfway", content.get("message").?.string);
}

test "unseal_a2d_reply inherits default metadata and emits unique progress ids" {
    var first_state = CaptureState{ .allocator = testing.allocator };
    defer first_state.deinit();
    send_capture_state = &first_state;
    defer send_capture_state = null;

    var bridge = reply_bridge_mod.ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    var tool = UnsealA2DReplyTool{
        .reply_bridge = &bridge,
        .default_agent_id = "agent-a",
        .default_lease_id = "lease-1",
        .default_reply_to = "req-1",
        .default_causation_id = "cause-1",
    };

    const parsed = try root.parseTestArgs(
        "{\"kind\":\"progress\",\"target_user_id\":\"@alice:example.com\",\"target_device_id\":\"DEVICE\",\"task_id\":\"task-1\",\"status\":\"running\",\"percent\":10}",
    );
    defer parsed.deinit();

    const first_result = try tool.execute(testing.allocator, parsed.value.object);
    try testing.expect(first_result.success);

    const first_message = try std.json.parseFromSlice(std.json.Value, testing.allocator, first_state.message_json.?, .{});
    defer first_message.deinit();
    const first_obj = first_message.value.object;
    const first_id = first_obj.get("id").?.string;
    try testing.expectEqualStrings("agent-a", first_obj.get("agent_id").?.string);
    try testing.expectEqualStrings("lease-1", first_obj.get("lease_id").?.string);
    try testing.expectEqualStrings("req-1", first_obj.get("reply_to").?.string);
    try testing.expectEqualStrings("cause-1", first_obj.get("causation_id").?.string);

    var second_state = CaptureState{ .allocator = testing.allocator };
    defer second_state.deinit();
    send_capture_state = &second_state;

    const second_result = try tool.execute(testing.allocator, parsed.value.object);
    try testing.expect(second_result.success);

    const second_message = try std.json.parseFromSlice(std.json.Value, testing.allocator, second_state.message_json.?, .{});
    defer second_message.deinit();
    const second_obj = second_message.value.object;
    try testing.expect(!std.mem.eql(u8, first_id, second_obj.get("id").?.string));
    try testing.expectEqualStrings("req-1", second_obj.get("reply_to").?.string);
    try testing.expectEqualStrings("cause-1", second_obj.get("causation_id").?.string);
}

test "unseal_a2d_reply sends task.result with structured payload" {
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = reply_bridge_mod.ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    var tool = UnsealA2DReplyTool{ .reply_bridge = &bridge };

    const parsed = try root.parseTestArgs(
        "{\"kind\":\"result\",\"target_user_id\":\"@alice:example.com\",\"target_device_id\":\"DEVICE\",\"task_id\":\"task-2\",\"status\":\"completed\",\"result_json\":\"{\\\"ok\\\":true}\"}",
    );
    defer parsed.deinit();

    const result = try tool.execute(testing.allocator, parsed.value.object);
    try testing.expect(result.success);

    const parsed_message = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed_message.deinit();
    const obj = parsed_message.value.object;
    try testing.expectEqualStrings("task.result", obj.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), obj.get("v").?.integer);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-2", content.get("task_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("{\"ok\":true}", content.get("output_text").?.string);
}
