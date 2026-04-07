const std = @import("std");
const a2d = @import("a2d_protocol.zig");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn freeOptional(allocator: std.mem.Allocator, value: ?[]u8) void {
    if (value) |slice| allocator.free(slice);
}

fn getStringField(map: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = map.get(key) orelse return null;
    return switch (value) {
        .string => |slice| slice,
        else => null,
    };
}

fn cloneD2DPayload(allocator: std.mem.Allocator, payload: ?a2d.D2DPayload) !?a2d.D2DPayload {
    if (payload) |value| {
        var cloned = a2d.D2DPayload{
            .room_id = try allocator.dupe(u8, value.room_id),
            .event_type = undefined,
            .content_json = undefined,
        };
        errdefer allocator.free(cloned.room_id);
        cloned.event_type = try allocator.dupe(u8, value.event_type);
        errdefer allocator.free(cloned.event_type);
        cloned.content_json = try allocator.dupe(u8, value.content_json);
        return cloned;
    }
    return null;
}

fn deriveThreadId(allocator: std.mem.Allocator, payload: ?a2d.D2DPayload) !?[]u8 {
    const value = payload orelse return null;
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, value.content_json, .{
        .ignore_unknown_fields = true,
    });
    defer parsed.deinit();

    const obj = switch (parsed.value) {
        .object => |map| map,
        else => return null,
    };

    if (getStringField(obj, "thread_id")) |thread_id| return try allocator.dupe(u8, thread_id);
    if (getStringField(obj, "threadId")) |thread_id| return try allocator.dupe(u8, thread_id);
    if (obj.get("m.relates_to")) |relates_to_value| {
        const relates_to = switch (relates_to_value) {
            .object => |map| map,
            else => return null,
        };
        if (getStringField(relates_to, "event_id")) |event_id| return try allocator.dupe(u8, event_id);
    }
    return null;
}

pub const ExecutionMode = enum {
    conversational_turn,
    tool_call,
};

pub const ConversationalTurn = struct {
    task_id: ?[]u8,
    prompt: []u8,

    pub fn deinit(self: *ConversationalTurn, allocator: std.mem.Allocator) void {
        if (self.task_id) |value| allocator.free(value);
        allocator.free(self.prompt);
    }
};

pub const ToolCall = struct {
    call_id: ?[]u8,
    tool_name: []u8,
    arguments_json: []u8,

    pub fn deinit(self: *ToolCall, allocator: std.mem.Allocator) void {
        if (self.call_id) |value| allocator.free(value);
        allocator.free(self.tool_name);
        allocator.free(self.arguments_json);
    }
};

pub const RequestPayload = union(enum) {
    conversational_turn: ConversationalTurn,
    tool_call: ToolCall,

    pub fn deinit(self: *RequestPayload, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .conversational_turn => |*value| value.deinit(allocator),
            .tool_call => |*value| value.deinit(allocator),
        }
    }
};

pub const ExecutionRequest = struct {
    sender_user_id: []u8,
    sender_device_id: []u8,
    agent_id: []u8,
    mode: ExecutionMode,
    room_id: ?[]u8,
    thread_id: ?[]u8,
    d2d_payload: ?a2d.D2DPayload,
    payload: RequestPayload,

    pub fn deinit(self: *ExecutionRequest, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_user_id);
        allocator.free(self.sender_device_id);
        allocator.free(self.agent_id);
        freeOptional(allocator, self.room_id);
        freeOptional(allocator, self.thread_id);
        if (self.d2d_payload) |*payload| payload.deinit(allocator);
        self.payload.deinit(allocator);
    }

    pub fn validate(self: ExecutionRequest) !void {
        if (self.sender_user_id.len == 0) return error.MissingSenderUserId;
        if (self.sender_device_id.len == 0) return error.MissingSenderDeviceId;
        if (self.agent_id.len == 0) return error.MissingAgentId;

        switch (self.mode) {
            .conversational_turn => switch (self.payload) {
                .conversational_turn => |turn| {
                    if (turn.prompt.len == 0) return error.MissingPrompt;
                },
                else => return error.InvalidPayloadForMode,
            },
            .tool_call => switch (self.payload) {
                .tool_call => |call| {
                    if (call.tool_name.len == 0) return error.MissingToolName;
                    if (call.arguments_json.len == 0) return error.MissingToolArguments;
                    const parsed = try std.json.parseFromSlice(std.json.Value, std.heap.page_allocator, call.arguments_json, .{
                        .ignore_unknown_fields = true,
                    });
                    defer parsed.deinit();
                    switch (parsed.value) {
                        .object, .array, .null => {},
                        .string, .bool, .integer, .float, .number_string => return error.InvalidToolArguments,
                    }
                },
                else => return error.InvalidPayloadForMode,
            },
        }
    }

    pub fn clone(self: ExecutionRequest, allocator: std.mem.Allocator) !ExecutionRequest {
        var payload = switch (self.payload) {
            .conversational_turn => |turn| RequestPayload{
                .conversational_turn = .{
                    .task_id = if (turn.task_id) |value| try allocator.dupe(u8, value) else null,
                    .prompt = try allocator.dupe(u8, turn.prompt),
                },
            },
            .tool_call => |call| RequestPayload{
                .tool_call = .{
                    .call_id = if (call.call_id) |value| try allocator.dupe(u8, value) else null,
                    .tool_name = try allocator.dupe(u8, call.tool_name),
                    .arguments_json = try allocator.dupe(u8, call.arguments_json),
                },
            },
        };
        errdefer payload.deinit(allocator);

        return .{
            .sender_user_id = try allocator.dupe(u8, self.sender_user_id),
            .sender_device_id = try allocator.dupe(u8, self.sender_device_id),
            .agent_id = try allocator.dupe(u8, self.agent_id),
            .mode = self.mode,
            .room_id = try dupeOptional(allocator, self.room_id),
            .thread_id = try dupeOptional(allocator, self.thread_id),
            .d2d_payload = if (self.d2d_payload) |payload_value| .{
                .room_id = try allocator.dupe(u8, payload_value.room_id),
                .event_type = try allocator.dupe(u8, payload_value.event_type),
                .content_json = try allocator.dupe(u8, payload_value.content_json),
            } else null,
            .payload = payload,
        };
    }

    pub fn fromTaskExecute(
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        content: a2d.TaskExecuteContent,
    ) !ExecutionRequest {
        var request = ExecutionRequest{
            .sender_user_id = try allocator.dupe(u8, sender_user_id),
            .sender_device_id = try allocator.dupe(u8, sender_device_id),
            .agent_id = try allocator.dupe(u8, agent_id),
            .mode = .conversational_turn,
            .room_id = if (content.d2d_payload) |payload| try allocator.dupe(u8, payload.room_id) else null,
            .thread_id = try deriveThreadId(allocator, content.d2d_payload),
            .d2d_payload = try cloneD2DPayload(allocator, content.d2d_payload),
            .payload = .{
                .conversational_turn = .{
                    .task_id = if (content.task_id) |task_id| try allocator.dupe(u8, task_id) else null,
                    .prompt = try allocator.dupe(u8, content.prompt),
                },
            },
        };
        errdefer request.deinit(allocator);
        try request.validate();
        return request;
    }

    pub fn fromToolExecute(
        allocator: std.mem.Allocator,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
        content: a2d.ToolExecuteContent,
    ) !ExecutionRequest {
        var request = ExecutionRequest{
            .sender_user_id = try allocator.dupe(u8, sender_user_id),
            .sender_device_id = try allocator.dupe(u8, sender_device_id),
            .agent_id = try allocator.dupe(u8, agent_id),
            .mode = .tool_call,
            .room_id = if (content.d2d_payload) |payload| try allocator.dupe(u8, payload.room_id) else null,
            .thread_id = try deriveThreadId(allocator, content.d2d_payload),
            .d2d_payload = try cloneD2DPayload(allocator, content.d2d_payload),
            .payload = .{
                .tool_call = .{
                    .call_id = try allocator.dupe(u8, content.call_id),
                    .tool_name = try allocator.dupe(u8, content.tool_name),
                    .arguments_json = try allocator.dupe(u8, content.arguments_json),
                },
            },
        };
        errdefer request.deinit(allocator);
        try request.validate();
        return request;
    }
};
