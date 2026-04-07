const std = @import("std");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn freeOptional(allocator: std.mem.Allocator, value: ?[]u8) void {
    if (value) |slice| allocator.free(slice);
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
    transport_event_type: ?[]u8,
    transport_payload_json: ?[]u8,
    payload: RequestPayload,

    pub fn deinit(self: *ExecutionRequest, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_user_id);
        allocator.free(self.sender_device_id);
        allocator.free(self.agent_id);
        freeOptional(allocator, self.room_id);
        freeOptional(allocator, self.thread_id);
        freeOptional(allocator, self.transport_event_type);
        freeOptional(allocator, self.transport_payload_json);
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
            .transport_event_type = try dupeOptional(allocator, self.transport_event_type),
            .transport_payload_json = try dupeOptional(allocator, self.transport_payload_json),
            .payload = payload,
        };
    }
};

test "ExecutionRequest clone preserves transport-neutral room bindings and passthrough payload" {
    const testing = std.testing;

    var request = ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:test"),
        .thread_id = try testing.allocator.dupe(u8, "$thread"),
        .transport_event_type = try testing.allocator.dupe(u8, "m.room.message"),
        .transport_payload_json = try testing.allocator.dupe(u8, "{\"msgtype\":\"m.text\",\"body\":\"hi\"}"),
        .payload = .{
            .tool_call = .{
                .call_id = try testing.allocator.dupe(u8, "call-1"),
                .tool_name = try testing.allocator.dupe(u8, "shell"),
                .arguments_json = try testing.allocator.dupe(u8, "{\"command\":\"pwd\"}"),
            },
        },
    };
    defer request.deinit(testing.allocator);

    var cloned = try request.clone(testing.allocator);
    defer cloned.deinit(testing.allocator);

    try testing.expectEqualStrings("m.room.message", cloned.transport_event_type.?);
    try testing.expectEqualStrings("{\"msgtype\":\"m.text\",\"body\":\"hi\"}", cloned.transport_payload_json.?);
}
