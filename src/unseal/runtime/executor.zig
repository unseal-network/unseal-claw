const std = @import("std");

const execution_request_mod = @import("execution_request.zig");
const runtime_manager_mod = @import("runtime_manager.zig");
const runtime_mod = @import("runtime.zig");
const runtime_spec_mod = @import("runtime_spec.zig");
const tool_executor_mod = @import("tool_executor.zig");

pub const Executor = struct {
    allocator: std.mem.Allocator,
    runtime_manager: runtime_manager_mod.RuntimeManager,
    tool_executor: tool_executor_mod.ToolExecutor,

    pub fn init(allocator: std.mem.Allocator) Executor {
        return .{
            .allocator = allocator,
            .runtime_manager = runtime_manager_mod.RuntimeManager.init(allocator),
            .tool_executor = tool_executor_mod.ToolExecutor.init(allocator),
        };
    }

    pub fn deinit(self: *Executor) void {
        self.runtime_manager.deinit();
        self.* = undefined;
    }

    pub fn executeConversationTurn(
        self: *Executor,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
    ) !runtime_mod.ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        try spec.validate();
        try request.validate();
        if (request.room_id == null) return error.UnsupportedSessionShape;

        return try self.runtime_manager.executeConversationTurn(spec, request);
    }

    pub fn warmRuntime(
        self: *Executor,
        spec: runtime_spec_mod.RuntimeSpec,
        sender_user_id: []const u8,
        sender_device_id: []const u8,
        agent_id: []const u8,
    ) !void {
        try spec.validate();
        try self.runtime_manager.warmRuntime(spec, sender_user_id, sender_device_id, agent_id);
    }

    pub fn executeDelegatedTask(
        self: *Executor,
        comptime ToolsApi: type,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
        tools: ?[]const ToolsApi.Tool,
    ) !tool_executor_mod.ToolExecutionResult {
        try spec.validate();
        try request.validate();
        if (request.mode != .tool_call) return error.UnsupportedExecutionMode;
        return try self.tool_executor.execute(ToolsApi, tools orelse &[_]ToolsApi.Tool{}, request);
    }
};

fn makeSpec(
    allocator: std.mem.Allocator,
    provider: []const u8,
    model: []const u8,
    api_key: []const u8,
    base_url: []const u8,
    soul: []const u8,
) !runtime_spec_mod.RuntimeSpec {
    return .{
        .provider = try allocator.dupe(u8, provider),
        .model = try allocator.dupe(u8, model),
        .api_key = try allocator.dupe(u8, api_key),
        .base_url = try allocator.dupe(u8, base_url),
        .soul = try allocator.dupe(u8, soul),
    };
}

fn makeConversationRequest(
    allocator: std.mem.Allocator,
    agent_id: []const u8,
    room_id: []const u8,
    prompt: []const u8,
) !execution_request_mod.ExecutionRequest {
    return .{
        .sender_user_id = try allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try allocator.dupe(u8, "device-a"),
        .agent_id = try allocator.dupe(u8, agent_id),
        .mode = .conversational_turn,
        .room_id = try allocator.dupe(u8, room_id),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try allocator.dupe(u8, prompt),
            },
        },
    };
}

fn makeToolRequest(
    allocator: std.mem.Allocator,
    agent_id: []const u8,
    room_id: []const u8,
) !execution_request_mod.ExecutionRequest {
    return .{
        .sender_user_id = try allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try allocator.dupe(u8, "device-a"),
        .agent_id = try allocator.dupe(u8, agent_id),
        .mode = .tool_call,
        .room_id = try allocator.dupe(u8, room_id),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = null,
                .tool_name = try allocator.dupe(u8, "shell"),
                .arguments_json = try allocator.dupe(u8, "{\"command\":\"pwd\"}"),
            },
        },
    };
}

test "executor routes a room turn without matrix parsing" {
    const testing = std.testing;

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "hello runtime");
    defer request.deinit(testing.allocator);

    var result = try executor.executeConversationTurn(spec, request);
    defer result.deinit();

    try testing.expectEqual(@as(usize, 1), result.session_turn_index);
    try testing.expectEqual(@as(usize, 1), result.room_history_count);
    try testing.expect(std.mem.startsWith(u8, result.assistant_output, "local-runtime:"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "hello runtime"));
}

test "executor preserves continuity on repeated room turns" {
    const testing = std.testing;

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var first_request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "first executor prompt");
    defer first_request.deinit(testing.allocator);
    var second_request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "second executor prompt");
    defer second_request.deinit(testing.allocator);

    var first_result = try executor.executeConversationTurn(spec, first_request);
    defer first_result.deinit();
    var second_result = try executor.executeConversationTurn(spec, second_request);
    defer second_result.deinit();

    try testing.expectEqual(@as(usize, 2), second_result.session_turn_index);
    try testing.expectEqual(@as(usize, 2), second_result.room_history_count);
    try testing.expect(std.mem.startsWith(u8, second_result.assistant_output, "local-runtime:"));
    try testing.expect(std.mem.containsAtLeast(u8, second_result.assistant_output, 1, "second executor prompt"));
}

test "executor isolates distinct runtime identities" {
    const testing = std.testing;

    var spec_a = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key-a",
        "https://api.example.com",
        "helpful",
    );
    defer spec_a.deinit(testing.allocator);
    var spec_b = try makeSpec(
        testing.allocator,
        "anthropic",
        "claude-3-5-sonnet",
        "test-key-b",
        "https://api.other.example",
        "critical",
    );
    defer spec_b.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var request_a = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "alpha executor prompt");
    defer request_a.deinit(testing.allocator);
    var request_b = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "beta executor prompt");
    defer request_b.deinit(testing.allocator);

    var result_a = try executor.executeConversationTurn(spec_a, request_a);
    defer result_a.deinit();
    var result_b = try executor.executeConversationTurn(spec_b, request_b);
    defer result_b.deinit();

    try testing.expect(!std.mem.eql(u8, result_a.runtime_identity, result_b.runtime_identity));
    try testing.expectEqual(@as(usize, 1), result_b.room_history_count);
    try testing.expect(std.mem.startsWith(u8, result_b.assistant_output, "local-runtime:"));
}

test "executor isolates runtimes by sender user id for identical specs" {
    const testing = std.testing;

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var request_a = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "first sender prompt"),
            },
        },
    };
    defer request_a.deinit(testing.allocator);

    var request_b = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@bob:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-b"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .conversational_turn,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .conversational_turn = .{
                .task_id = null,
                .prompt = try testing.allocator.dupe(u8, "second sender prompt"),
            },
        },
    };
    defer request_b.deinit(testing.allocator);

    var result_a = try executor.executeConversationTurn(spec, request_a);
    defer result_a.deinit();
    var result_b = try executor.executeConversationTurn(spec, request_b);
    defer result_b.deinit();

    try testing.expectEqual(@as(usize, 1), result_a.session_turn_index);
    try testing.expectEqual(@as(usize, 1), result_b.session_turn_index);
    try testing.expect(std.mem.startsWith(u8, result_b.assistant_output, "local-runtime:"));
}

test "executor executes delegated task directly when tool is configured" {
    const testing = std.testing;

    const EchoTool = struct {
        const Self = @This();
        pub const tool_name = "echo";
        pub const tool_description = "echo";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{\"message\":{\"type\":\"string\"}},\"required\":[\"message\"]}";
        pub const vtable = tool_executor_mod.SharedTools.ToolVTable(Self);

        fn tool(self: *Self) tool_executor_mod.SharedTools.Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, allocator: std.mem.Allocator, args: tool_executor_mod.SharedTools.JsonObjectMap) !tool_executor_mod.SharedTools.ToolResult {
            const message = tool_executor_mod.SharedTools.getString(args, "message") orelse return tool_executor_mod.SharedTools.ToolResult.fail("Missing 'message' parameter");
            return .{
                .success = true,
                .output = try std.fmt.allocPrint(allocator, "echo:{s}", .{message}),
            };
        }
    };

    var tool_state = EchoTool{};
    const tools = [_]tool_executor_mod.SharedTools.Tool{tool_state.tool()};

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var tool_request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = try testing.allocator.dupe(u8, "call-1"),
                .tool_name = try testing.allocator.dupe(u8, "ECHO"),
                .arguments_json = try testing.allocator.dupe(u8, "{\"message\":\"/tmp\"}"),
            },
        },
    };
    defer tool_request.deinit(testing.allocator);

    var result = try executor.executeDelegatedTask(tool_executor_mod.SharedTools, spec, tool_request, &tools);
    defer result.deinit();

    try testing.expect(result.success);
    try testing.expectEqualStrings("echo", result.tool_name);
    try testing.expectEqualStrings("echo:/tmp", result.output);
}

test "executor delegated task rejects invalid spec before deferral" {
    const testing = std.testing;

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    const invalid_spec = runtime_spec_mod.RuntimeSpec{
        .provider = &.{},
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = null,
    };

    var request = try makeToolRequest(testing.allocator, "agent-a", "!room:a");
    defer request.deinit(testing.allocator);

    try testing.expectError(error.InvalidRuntimeSpec, executor.executeDelegatedTask(tool_executor_mod.SharedTools, invalid_spec, request, null));
}

test "executor delegated task rejects invalid request before deferral" {
    const testing = std.testing;

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    const invalid_request = execution_request_mod.ExecutionRequest{
        .sender_user_id = @constCast("@alice:example.com"),
        .sender_device_id = @constCast("device-a"),
        .agent_id = @constCast("agent-a"),
        .mode = .tool_call,
        .room_id = @constCast("!room:a"),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = null,
                .tool_name = @constCast(""),
                .arguments_json = @constCast("{\"command\":\"pwd\"}"),
            },
        },
    };

    try testing.expectError(error.MissingToolName, executor.executeDelegatedTask(tool_executor_mod.SharedTools, spec, invalid_request, null));
}

test "executor delegated task rejects unsupported request modes explicitly" {
    const testing = std.testing;

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "prompt");
    defer request.deinit(testing.allocator);

    try testing.expectError(error.UnsupportedExecutionMode, executor.executeDelegatedTask(tool_executor_mod.SharedTools, spec, request, null));
}

test "executor delegated task rejects unknown tools explicitly" {
    const testing = std.testing;

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var request = try makeToolRequest(testing.allocator, "agent-a", "!room:a");
    defer request.deinit(testing.allocator);

    try testing.expectError(error.UnknownTool, executor.executeDelegatedTask(tool_executor_mod.SharedTools, spec, request, &[_]tool_executor_mod.SharedTools.Tool{}));
}

test "executor delegated task rejects invalid tool arguments explicitly" {
    const testing = std.testing;

    const NoopTool = struct {
        const Self = @This();
        pub const tool_name = "noop";
        pub const tool_description = "noop";
        pub const tool_params = "{\"type\":\"object\",\"properties\":{}}";
        pub const vtable = tool_executor_mod.SharedTools.ToolVTable(Self);

        fn tool(self: *Self) tool_executor_mod.SharedTools.Tool {
            return .{ .ptr = @ptrCast(self), .vtable = &vtable };
        }

        pub fn execute(_: *Self, _: std.mem.Allocator, _: tool_executor_mod.SharedTools.JsonObjectMap) !tool_executor_mod.SharedTools.ToolResult {
            return tool_executor_mod.SharedTools.ToolResult.ok("noop");
        }
    };

    var spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var tool_state = NoopTool{};
    const tools = [_]tool_executor_mod.SharedTools.Tool{tool_state.tool()};

    var request = try makeToolRequest(testing.allocator, "agent-a", "!room:a");
    defer request.deinit(testing.allocator);
    testing.allocator.free(request.payload.tool_call.tool_name);
    request.payload.tool_call.tool_name = try testing.allocator.dupe(u8, "noop");
    testing.allocator.free(request.payload.tool_call.arguments_json);
    request.payload.tool_call.arguments_json = try testing.allocator.dupe(u8, "not-json");

    try testing.expectError(error.InvalidToolArguments, executor.executeDelegatedTask(tool_executor_mod.SharedTools, spec, request, &tools));
}

test "executor invalid conversation turn does not replace cached runtime" {
    const testing = std.testing;

    var original_spec = try makeSpec(
        testing.allocator,
        "openai",
        "gpt-4.1",
        "test-key",
        "https://api.example.com",
        "helpful",
    );
    defer original_spec.deinit(testing.allocator);

    var changed_spec = try makeSpec(
        testing.allocator,
        "anthropic",
        "claude-3-5-sonnet",
        "test-key-b",
        "https://api.other.example",
        "critical",
    );
    defer changed_spec.deinit(testing.allocator);

    var executor = Executor.init(testing.allocator);
    defer executor.deinit();

    var first_request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "first prompt");
    defer first_request.deinit(testing.allocator);
    var first_result = try executor.executeConversationTurn(original_spec, first_request);
    defer first_result.deinit();
    try testing.expectEqual(@as(usize, 1), first_result.session_turn_index);

    var invalid_request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "invalid prompt");
    defer invalid_request.deinit(testing.allocator);
    testing.allocator.free(invalid_request.room_id.?);
    invalid_request.room_id = null;

    try testing.expectError(
        error.UnsupportedSessionShape,
        executor.executeConversationTurn(changed_spec, invalid_request),
    );

    var second_request = try makeConversationRequest(testing.allocator, "agent-a", "!room:a", "second prompt");
    defer second_request.deinit(testing.allocator);
    var second_result = try executor.executeConversationTurn(original_spec, second_request);
    defer second_result.deinit();

    try testing.expectEqual(@as(usize, 2), second_result.session_turn_index);
    try testing.expectEqual(@as(usize, 2), second_result.room_history_count);
    try testing.expect(std.mem.startsWith(u8, second_result.assistant_output, "local-runtime:"));
    try testing.expect(std.mem.containsAtLeast(u8, second_result.assistant_output, 1, "second prompt"));
}
