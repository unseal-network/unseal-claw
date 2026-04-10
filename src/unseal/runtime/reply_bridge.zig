const std = @import("std");
const a2d_protocol_mod = @import("a2d_protocol.zig");

pub const ReplyTarget = struct {
    user_id: []const u8,
    device_id: []const u8,
};

pub const SendReplyFn = *const fn (
    ctx: *anyopaque,
    allocator: std.mem.Allocator,
    target: ReplyTarget,
    message_json: []const u8,
) anyerror!void;

/// Borrowed room payload callback.
///
/// The bridge caller retains ownership of the payload and its slices; callbacks
/// may inspect the payload during the call and clone it if they need to retain
/// data after return.
pub const PersistRoomEventFn = *const fn (
    ctx: *anyopaque,
    allocator: std.mem.Allocator,
    payload: *const a2d_protocol_mod.D2DPayload,
) anyerror!void;

pub const ReplyBridge = struct {
    allocator: std.mem.Allocator,
    callback_ctx: *anyopaque,
    send_reply: SendReplyFn,
    persist_room_event: ?PersistRoomEventFn = null,

    pub fn init(
        allocator: std.mem.Allocator,
        callback_ctx: *anyopaque,
        send_reply: SendReplyFn,
        persist_room_event: ?PersistRoomEventFn,
    ) ReplyBridge {
        return .{
            .allocator = allocator,
            .callback_ctx = callback_ctx,
            .send_reply = send_reply,
            .persist_room_event = persist_room_event,
        };
    }

    pub fn sendTaskResult(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.TaskResultContent) !void {
        const message_json = try a2d_protocol_mod.serializeTaskResult(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendTaskProgress(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.TaskProgressContent) !void {
        const message_json = try a2d_protocol_mod.serializeTaskProgress(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendTaskAccepted(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.TaskAcceptedContent) !void {
        const message_json = try a2d_protocol_mod.serializeTaskAccepted(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendToolAccepted(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ToolAcceptedContent) !void {
        const message_json = try a2d_protocol_mod.serializeToolAccepted(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendToolProgress(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ToolProgressContent) !void {
        const message_json = try a2d_protocol_mod.serializeToolProgress(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendToolOutput(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ToolOutputContent) !void {
        const message_json = try a2d_protocol_mod.serializeToolOutput(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendToolResult(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ToolResultContent) !void {
        const message_json = try a2d_protocol_mod.serializeToolResult(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendCapabilityListResult(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.CapabilityListResultContent) !void {
        const message_json = try a2d_protocol_mod.serializeCapabilityListResult(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendCapabilityDescribeResult(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.CapabilityDescribeResultContent) !void {
        const message_json = try a2d_protocol_mod.serializeCapabilityDescribeResult(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    pub fn sendError(self: *ReplyBridge, target: ReplyTarget, content: a2d_protocol_mod.ErrorContent) !void {
        const message_json = try a2d_protocol_mod.serializeError(self.allocator, content);
        defer self.allocator.free(message_json);
        try self.send_reply(self.callback_ctx, self.allocator, target, message_json);
    }

    /// Pass a borrowed payload to the persistence callback.
    /// The callback may inspect the payload during the call and must clone it
    /// if it needs to retain ownership after return.
    pub fn persistRoomPayload(self: *ReplyBridge, payload: *const a2d_protocol_mod.D2DPayload) !void {
        const callback = self.persist_room_event orelse return error.RoomPersistenceNotConfigured;
        try callback(self.callback_ctx, self.allocator, payload);
    }
};

const CaptureState = struct {
    allocator: std.mem.Allocator,
    target: ?ReplyTarget = null,
    message_json: ?[]u8 = null,
    room_id: ?[]u8 = null,
    event_type: ?[]u8 = null,
    content_json: ?[]u8 = null,

    fn deinit(self: *CaptureState) void {
        if (self.message_json) |value| self.allocator.free(value);
        if (self.room_id) |value| self.allocator.free(value);
        if (self.event_type) |value| self.allocator.free(value);
        if (self.content_json) |value| self.allocator.free(value);
    }
};

var send_capture_state: ?*CaptureState = null;
var room_capture_state: ?*CaptureState = null;

fn captureSendReply(_: *anyopaque, allocator: std.mem.Allocator, target: ReplyTarget, message_json: []const u8) !void {
    const state = send_capture_state orelse return error.MissingCaptureState;
    state.target = target;
    if (state.message_json) |value| state.allocator.free(value);
    state.message_json = try state.allocator.dupe(u8, message_json);
    _ = allocator;
}

fn captureRoomPayload(_: *anyopaque, allocator: std.mem.Allocator, payload: *const a2d_protocol_mod.D2DPayload) !void {
    const state = room_capture_state orelse return error.MissingCaptureState;
    const owned = payload.*;
    if (state.room_id) |value| state.allocator.free(value);
    if (state.event_type) |value| state.allocator.free(value);
    if (state.content_json) |value| state.allocator.free(value);

    state.room_id = try state.allocator.dupe(u8, owned.room_id);
    state.event_type = try state.allocator.dupe(u8, owned.event_type);
    state.content_json = try state.allocator.dupe(u8, owned.content_json);
    _ = allocator;
}

fn makeMessageMetaView(id: []const u8, reply_to: []const u8) a2d_protocol_mod.MessageMetaView {
    return .{
        .id = id,
        .agent_id = "@agent:example.com",
        .lease_id = null,
        .reply_to = reply_to,
        .causation_id = reply_to,
        .ts = 1,
        .attempt = 1,
    };
}

test "ReplyBridge serializes task.result to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendTaskResult(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-1", "req-1"),
        .task_id = "task-1",
        .status = .completed,
        .output_text = "all done",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("task.result", obj.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), obj.get("v").?.integer);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-1", content.get("task_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("all done", content.get("output_text").?.string);
    try testing.expect(obj.get("lease_id") == null);
}

test "ReplyBridge serializes task.progress to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendTaskProgress(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-2", "req-2"),
        .task_id = "task-2",
        .state = "running",
        .percent = 45,
        .message = "halfway",
        .structured_state = null,
        .eta_ms = null,
    });

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("task.progress", obj.get("msgtype").?.string);
    try testing.expectEqual(@as(i64, 1), obj.get("v").?.integer);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-2", content.get("task_id").?.string);
    try testing.expectEqualStrings("running", content.get("state").?.string);
    try testing.expectEqual(@as(i64, 45), content.get("percent").?.integer);
    try testing.expectEqualStrings("halfway", content.get("message").?.string);
}

test "ReplyBridge serializes task.accepted to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendTaskAccepted(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-3", "req-3"),
        .task_id = "task-1",
    });

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("task.accepted", obj.get("msgtype").?.string);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("task-1", content.get("task_id").?.string);
    try testing.expectEqualStrings("accepted", content.get("state").?.string);
}

test "ReplyBridge serializes tool.accepted to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendToolAccepted(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-4", "req-4"),
        .call_id = "call-1",
    });

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("tool.accepted", obj.get("msgtype").?.string);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("call-1", content.get("call_id").?.string);
    try testing.expectEqualStrings("accepted", content.get("state").?.string);
}

test "ReplyBridge serializes tool.result to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendToolResult(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-5", "req-5"),
        .call_id = "call-2",
        .status = .completed,
        .output_text = "pwd output",
        .structured_output = null,
        .error_code = null,
        .error_message = null,
    });

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("tool.result", obj.get("msgtype").?.string);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("call-2", content.get("call_id").?.string);
    try testing.expectEqualStrings("completed", content.get("status").?.string);
    try testing.expectEqualStrings("pwd output", content.get("output_text").?.string);
}

test "ReplyBridge serializes tool.progress to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendToolProgress(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-tool-progress", "req-tool-progress"),
        .call_id = "call-3",
        .state = "running",
        .percent = 10,
        .message = "warming up",
    });

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("tool.progress", parsed.value.object.get("msgtype").?.string);
    try testing.expectEqualStrings("call-3", content.get("call_id").?.string);
    try testing.expectEqualStrings("running", content.get("state").?.string);
    try testing.expectEqual(@as(i64, 10), content.get("percent").?.integer);
    try testing.expectEqualStrings("warming up", content.get("message").?.string);
}

test "ReplyBridge serializes tool.output to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendToolOutput(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-tool-output", "req-tool-output"),
        .call_id = "call-4",
        .seq = 1,
        .data = .{ .json = "{\"line\":\"pwd=/tmp\"}" },
    });

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const content = parsed.value.object.get("content").?.object;
    try testing.expectEqualStrings("tool.output", parsed.value.object.get("msgtype").?.string);
    try testing.expectEqualStrings("call-4", content.get("call_id").?.string);
    try testing.expectEqual(@as(i64, 1), content.get("seq").?.integer);
    try testing.expectEqualStrings("json", content.get("kind").?.string);
    try testing.expectEqualStrings("pwd=/tmp", content.get("data").?.object.get("line").?.string);
}

test "ReplyBridge serializes error to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendError(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-6", "req-6"),
        .code = "tool.failed",
        .message = "tool execution failed",
        .retryable = false,
        .related_id = "call-3",
        .details = "{\"stderr\":\"denied\"}",
    });

    try testing.expectEqualStrings("@alice:example.com", state.target.?.user_id);
    try testing.expectEqualStrings("DEVICE", state.target.?.device_id);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("error", obj.get("msgtype").?.string);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("tool.failed", content.get("code").?.string);
    try testing.expectEqualStrings("tool execution failed", content.get("message").?.string);
    try testing.expect(!content.get("retryable").?.bool);
    try testing.expectEqualStrings("call-3", content.get("related_id").?.string);
    try testing.expect(content.get("details") != null);
    try testing.expect(content.get("details_json") == null);
    try testing.expectEqualStrings("denied", content.get("details").?.object.get("stderr").?.string);
}

test "ReplyBridge serializes capability.list.result to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendCapabilityListResult(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-7", "req-7"),
        .capabilities = &.{
            .{
                .name = "shell",
                .kind = .tool,
                .summary = "Run shell commands",
                .direct_callable = true,
                .requires_agent = false,
                .parameters_json = "{\"type\":\"object\"}",
            },
        },
    });

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("capability.list.result", obj.get("msgtype").?.string);
}

test "ReplyBridge serializes capability.describe.result to explicit recipient" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    send_capture_state = &state;
    defer send_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, null);
    try bridge.sendCapabilityDescribeResult(.{
        .user_id = "@alice:example.com",
        .device_id = "DEVICE",
    }, .{
        .meta = makeMessageMetaView("reply-8", "req-8"),
        .capability = .{
            .name = "shell",
            .kind = .tool,
            .summary = "Run shell commands",
            .direct_callable = true,
            .requires_agent = false,
            .parameters_json = "{\"type\":\"object\"}",
        },
    });

    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state.message_json.?, .{});
    defer parsed.deinit();
    const obj = parsed.value.object;
    try testing.expectEqualStrings("capability.describe.result", obj.get("msgtype").?.string);
    const content = obj.get("content").?.object;
    try testing.expectEqualStrings("shell", content.get("name").?.string);
    try testing.expect(content.get("capability") == null);
}

test "ReplyBridge persists requested room payload through explicit callback" {
    const testing = std.testing;
    var state = CaptureState{ .allocator = testing.allocator };
    defer state.deinit();
    room_capture_state = &state;
    defer room_capture_state = null;

    var bridge = ReplyBridge.init(testing.allocator, undefined, captureSendReply, captureRoomPayload);
    var payload = a2d_protocol_mod.D2DPayload{
        .room_id = try testing.allocator.dupe(u8, "!room:hs"),
        .event_type = try testing.allocator.dupe(u8, "m.room.message"),
        .content_json = try testing.allocator.dupe(u8, "{\"body\":\"hello\"}"),
    };
    defer payload.deinit(testing.allocator);

    // Regression: room persistence must borrow caller-owned payload data rather
    // than implying ownership transfer across the bridge boundary.
    try bridge.persistRoomPayload(&payload);

    try testing.expectEqualStrings("!room:hs", state.room_id.?);
    try testing.expectEqualStrings("m.room.message", state.event_type.?);
    try testing.expectEqualStrings("{\"body\":\"hello\"}", state.content_json.?);
}
