const std = @import("std");

fn dupeOptional(allocator: std.mem.Allocator, value: ?[]const u8) !?[]u8 {
    if (value) |slice| return try allocator.dupe(u8, slice);
    return null;
}

fn freeOptional(allocator: std.mem.Allocator, value: ?[]u8) void {
    if (value) |slice| allocator.free(slice);
}

fn freeStringList(allocator: std.mem.Allocator, values: [][]u8) void {
    for (values) |value| allocator.free(value);
    allocator.free(values);
}

fn cloneStringList(allocator: std.mem.Allocator, values: []const []const u8) ![][]u8 {
    var cloned = try allocator.alloc([]u8, values.len);
    var index: usize = 0;
    errdefer {
        for (cloned[0..index]) |value| allocator.free(value);
        allocator.free(cloned);
    }

    for (values) |value| {
        cloned[index] = try allocator.dupe(u8, value);
        index += 1;
    }

    return cloned;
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

fn emptyRequestPayload() RequestPayload {
    return .{
        .conversational_turn = .{
            .task_id = null,
            .prompt = &.{},
        },
    };
}

fn emptyExecutionRequest() ExecutionRequest {
    return .{
        .sender_user_id = &.{},
        .sender_device_id = &.{},
        .agent_id = &.{},
        .mode = .conversational_turn,
        .room_id = null,
        .thread_id = null,
        .payload = emptyRequestPayload(),
    };
}

fn clonePayload(payload: RequestPayload, allocator: std.mem.Allocator) !RequestPayload {
    return switch (payload) {
        .conversational_turn => |turn| blk: {
            var cloned_turn = ConversationalTurn{
                .task_id = null,
                .prompt = &.{},
            };
            errdefer cloned_turn.deinit(allocator);

            cloned_turn.task_id = if (turn.task_id) |value| try allocator.dupe(u8, value) else null;
            cloned_turn.prompt = try allocator.dupe(u8, turn.prompt);
            break :blk .{ .conversational_turn = cloned_turn };
        },
        .tool_call => |call| blk: {
            var cloned_call = ToolCall{
                .call_id = null,
                .tool_name = &.{},
                .arguments_json = &.{},
            };
            errdefer cloned_call.deinit(allocator);

            cloned_call.call_id = if (call.call_id) |value| try allocator.dupe(u8, value) else null;
            cloned_call.tool_name = try allocator.dupe(u8, call.tool_name);
            cloned_call.arguments_json = try allocator.dupe(u8, call.arguments_json);
            break :blk .{ .tool_call = cloned_call };
        },
    };
}

pub const ExecutionRequest = struct {
    sender_user_id: []u8,
    sender_device_id: []u8,
    agent_id: []u8,
    mode: ExecutionMode,
    room_id: ?[]u8,
    thread_id: ?[]u8,
    extra_skill_roots: [][]u8 = &.{},
    payload: RequestPayload,

    pub fn deinit(self: *ExecutionRequest, allocator: std.mem.Allocator) void {
        allocator.free(self.sender_user_id);
        allocator.free(self.sender_device_id);
        allocator.free(self.agent_id);
        freeOptional(allocator, self.room_id);
        freeOptional(allocator, self.thread_id);
        freeStringList(allocator, self.extra_skill_roots);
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
                },
                else => return error.InvalidPayloadForMode,
            },
        }
    }

    pub fn clone(self: ExecutionRequest, allocator: std.mem.Allocator) !ExecutionRequest {
        var cloned = emptyExecutionRequest();
        errdefer cloned.deinit(allocator);

        cloned.sender_user_id = try allocator.dupe(u8, self.sender_user_id);
        cloned.sender_device_id = try allocator.dupe(u8, self.sender_device_id);
        cloned.agent_id = try allocator.dupe(u8, self.agent_id);
        cloned.mode = self.mode;
        cloned.room_id = try dupeOptional(allocator, self.room_id);
        cloned.thread_id = try dupeOptional(allocator, self.thread_id);
        cloned.extra_skill_roots = try cloneStringList(allocator, self.extra_skill_roots);
        cloned.payload = try clonePayload(self.payload, allocator);
        return cloned;
    }
};

fn cloneFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;

    var request = ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:test"),
        .thread_id = try testing.allocator.dupe(u8, "$thread"),
        .extra_skill_roots = &.{},
        .payload = .{
            .tool_call = .{
                .call_id = try testing.allocator.dupe(u8, "call-1"),
                .tool_name = try testing.allocator.dupe(u8, "shell"),
                .arguments_json = try testing.allocator.dupe(u8, "{\"command\":\"pwd\"}"),
            },
        },
    };
    defer request.deinit(testing.allocator);

    var cloned = try request.clone(allocator);
    defer cloned.deinit(allocator);
}

test "ExecutionRequest clone preserves only canonical execution facts" {
    const testing = std.testing;

    var request = ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:test"),
        .thread_id = try testing.allocator.dupe(u8, "$thread"),
        .extra_skill_roots = &.{},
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

    try testing.expectEqualStrings("!room:test", cloned.room_id.?);
    try testing.expectEqualStrings("$thread", cloned.thread_id.?);
    try testing.expectEqualStrings("agent-a", cloned.agent_id);
}

test "ExecutionRequest clone preserves extra skill roots" {
    const testing = std.testing;

    var request = ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = null,
        .thread_id = null,
        .extra_skill_roots = try testing.allocator.alloc([]u8, 1),
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "hello"),
            },
        },
    };
    request.extra_skill_roots[0] = try testing.allocator.dupe(u8, "/tmp/cloud-skill");
    defer request.deinit(testing.allocator);

    var cloned = try request.clone(testing.allocator);
    defer cloned.deinit(testing.allocator);

    try testing.expectEqual(@as(usize, 1), cloned.extra_skill_roots.len);
    try testing.expectEqualStrings("/tmp/cloud-skill", cloned.extra_skill_roots[0]);
}

test "ExecutionRequest clone releases partial allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, cloneFailureImpl, .{});
}
