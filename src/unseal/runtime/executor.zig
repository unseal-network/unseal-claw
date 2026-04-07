const std = @import("std");

const execution_planner_mod = @import("execution_planner.zig");
const execution_request_mod = @import("execution_request.zig");
const runtime_mod = @import("runtime.zig");
const runtime_spec_mod = @import("runtime_spec.zig");

pub const Executor = struct {
    allocator: std.mem.Allocator,
    runtime: ?runtime_mod.Runtime = null,

    pub fn init(allocator: std.mem.Allocator) Executor {
        return .{
            .allocator = allocator,
            .runtime = null,
        };
    }

    pub fn deinit(self: *Executor) void {
        if (self.runtime) |*owned_runtime| {
            owned_runtime.deinit();
        }
        self.* = undefined;
    }

    fn ensureRuntime(self: *Executor, spec: runtime_spec_mod.RuntimeSpec) !*runtime_mod.Runtime {
        if (self.runtime) |*current| {
            const reuse_decision = try execution_planner_mod.ExecutionPlanner.decideRuntimeReuse(current.spec().*, spec);
            if (reuse_decision == .reuse) {
                return current;
            }

            var next_runtime = try runtime_mod.Runtime.init(self.allocator, spec);
            errdefer next_runtime.deinit();

            current.deinit();
            self.runtime = next_runtime;
            return &self.runtime.?;
        }

        self.runtime = try runtime_mod.Runtime.init(self.allocator, spec);
        return &self.runtime.?;
    }

    pub fn executeConversationTurn(
        self: *Executor,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
    ) !runtime_mod.ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        try spec.validate();
        try request.validate();

        var session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(self.allocator, request);
        defer session_key.deinit(self.allocator);

        var runtime = try self.ensureRuntime(spec);
        return try runtime.executeConversationTurn(request);
    }

    pub fn executeDelegatedTask(
        self: *Executor,
        spec: runtime_spec_mod.RuntimeSpec,
        request: execution_request_mod.ExecutionRequest,
    ) !runtime_mod.ConversationTurnResult {
        try spec.validate();
        try request.validate();
        if (request.mode != .tool_call) return error.UnsupportedExecutionMode;

        _ = self;
        return error.DelegatedTaskDeferred;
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
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "hello runtime"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "previous_prompt=none"));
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
    try testing.expect(std.mem.containsAtLeast(u8, second_result.assistant_output, 1, "previous_prompt=first executor prompt"));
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
    try testing.expect(std.mem.containsAtLeast(u8, result_b.assistant_output, 1, "previous_prompt=none"));
}

test "executor exposes deferred behavior for unimplemented surfaces" {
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

    var tool_request = try makeToolRequest(testing.allocator, "agent-a", "!room:a");
    defer tool_request.deinit(testing.allocator);

    try testing.expectError(error.DelegatedTaskDeferred, executor.executeDelegatedTask(spec, tool_request));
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

    try testing.expectError(error.InvalidRuntimeSpec, executor.executeDelegatedTask(invalid_spec, request));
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

    try testing.expectError(error.MissingToolName, executor.executeDelegatedTask(spec, invalid_request));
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

    try testing.expectError(error.UnsupportedExecutionMode, executor.executeDelegatedTask(spec, request));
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
    try testing.expect(std.mem.containsAtLeast(u8, second_result.assistant_output, 1, "previous_prompt=first prompt"));
}
