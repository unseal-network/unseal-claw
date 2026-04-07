const std = @import("std");

const execution_planner_mod = @import("execution_planner.zig");
const execution_request_mod = @import("execution_request.zig");
const runtime_spec_mod = @import("runtime_spec.zig");

const TurnRecord = struct {
    prompt: []u8,

    fn deinit(self: *TurnRecord, allocator: std.mem.Allocator) void {
        allocator.free(self.prompt);
    }
};

const SessionState = struct {
    session_key: []u8,
    turns: std.ArrayListUnmanaged(TurnRecord) = .empty,

    fn deinit(self: *SessionState, allocator: std.mem.Allocator) void {
        for (self.turns.items) |*turn| {
            turn.deinit(allocator);
        }
        self.turns.deinit(allocator);
        allocator.free(self.session_key);
    }
};

pub const ConversationTurnResult = struct {
    allocator: std.mem.Allocator,
    runtime_identity: []u8,
    session_key: []u8,
    working_memory_scope: []u8,
    assistant_output: []u8,
    session_turn_index: usize,
    room_history_count: usize,

    pub fn deinit(self: *ConversationTurnResult) void {
        self.allocator.free(self.runtime_identity);
        self.allocator.free(self.session_key);
        self.allocator.free(self.working_memory_scope);
        self.allocator.free(self.assistant_output);
        self.* = undefined;
    }
};

fn findSessionIndex(sessions: []const SessionState, session_key: []const u8) ?usize {
    for (sessions, 0..) |session, index| {
        if (std.mem.eql(u8, session.session_key, session_key)) return index;
    }
    return null;
}

fn makeAssistantOutput(
    allocator: std.mem.Allocator,
    runtime_identity: []const u8,
    session_key: []const u8,
    working_memory_scope: []const u8,
    prompt: []const u8,
    turn_index: usize,
    previous_prompt: ?[]const u8,
) ![]u8 {
    return try std.fmt.allocPrint(
        allocator,
        "runtime={s} session={s} scope={s} turn={d} history={d} prompt={s} previous_prompt={s}",
        .{
            runtime_identity,
            session_key,
            working_memory_scope,
            turn_index,
            turn_index,
            prompt,
            previous_prompt orelse "none",
        },
    );
}

pub const Runtime = struct {
    allocator: std.mem.Allocator,
    owned_spec: runtime_spec_mod.RuntimeSpec,
    runtime_identity: []u8,
    sessions: std.ArrayListUnmanaged(SessionState) = .empty,

    pub fn init(allocator: std.mem.Allocator, runtime_spec: runtime_spec_mod.RuntimeSpec) !Runtime {
        var owned_spec = try runtime_spec.clone(allocator);
        errdefer owned_spec.deinit(allocator);

        const runtime_identity = try owned_spec.computeIdentityHash(allocator);
        errdefer allocator.free(runtime_identity);

        return .{
            .allocator = allocator,
            .owned_spec = owned_spec,
            .runtime_identity = runtime_identity,
            .sessions = .empty,
        };
    }

    pub fn deinit(self: *Runtime) void {
        for (self.sessions.items) |*session| {
            session.deinit(self.allocator);
        }
        self.sessions.deinit(self.allocator);
        self.owned_spec.deinit(self.allocator);
        self.allocator.free(self.runtime_identity);
        self.* = undefined;
    }

    pub fn spec(self: *const Runtime) *const runtime_spec_mod.RuntimeSpec {
        return &self.owned_spec;
    }

    pub fn runtimeIdentity(self: *const Runtime) []const u8 {
        return self.runtime_identity;
    }

    fn getOrCreateSession(self: *Runtime, session_key: []const u8) !*SessionState {
        if (findSessionIndex(self.sessions.items, session_key)) |index| {
            return &self.sessions.items[index];
        }

        const session = SessionState{
            .session_key = try self.allocator.dupe(u8, session_key),
        };
        errdefer self.allocator.free(session.session_key);

        try self.sessions.append(self.allocator, session);
        return &self.sessions.items[self.sessions.items.len - 1];
    }

    pub fn executeConversationTurn(
        self: *Runtime,
        request: execution_request_mod.ExecutionRequest,
    ) !ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        try request.validate();

        var session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(self.allocator, request);
        defer session_key.deinit(self.allocator);

        var working_memory_scope = try execution_planner_mod.ExecutionPlanner.deriveWorkingMemoryScope(self.allocator, request);
        defer working_memory_scope.deinit(self.allocator);

        return try self.executeConversationTurnWithPlan(
            self.runtime_identity,
            session_key.value,
            working_memory_scope.value,
            request,
        );
    }

    pub fn executeConversationTurnWithPlan(
        self: *Runtime,
        runtime_identity: []const u8,
        session_key: []const u8,
        working_memory_scope: []const u8,
        request: execution_request_mod.ExecutionRequest,
    ) !ConversationTurnResult {
        if (request.mode != .conversational_turn) return error.UnsupportedExecutionMode;
        if (!std.mem.eql(u8, runtime_identity, self.runtime_identity)) return error.RuntimeIdentityMismatch;
        if (session_key.len == 0) return error.InvalidSessionKey;
        if (working_memory_scope.len == 0) return error.InvalidWorkingMemoryScope;

        const session = try self.getOrCreateSession(session_key);
        const prior_turn_count = session.turns.items.len;
        const previous_prompt = if (prior_turn_count > 0) session.turns.items[prior_turn_count - 1].prompt else null;
        const turn_index = prior_turn_count + 1;

        const runtime_identity_copy = try self.allocator.dupe(u8, self.runtime_identity);
        errdefer self.allocator.free(runtime_identity_copy);
        const session_key_copy = try self.allocator.dupe(u8, session_key);
        errdefer self.allocator.free(session_key_copy);
        const working_memory_scope_copy = try self.allocator.dupe(u8, working_memory_scope);
        errdefer self.allocator.free(working_memory_scope_copy);
        const assistant_output = try makeAssistantOutput(
            self.allocator,
            self.runtime_identity,
            session_key,
            working_memory_scope,
            request.payload.conversational_turn.prompt,
            turn_index,
            previous_prompt,
        );
        errdefer self.allocator.free(assistant_output);

        const prompt_copy = try self.allocator.dupe(u8, request.payload.conversational_turn.prompt);
        errdefer self.allocator.free(prompt_copy);

        try session.turns.append(self.allocator, .{
            .prompt = prompt_copy,
        });

        return .{
            .allocator = self.allocator,
            .runtime_identity = runtime_identity_copy,
            .session_key = session_key_copy,
            .working_memory_scope = working_memory_scope_copy,
            .assistant_output = assistant_output,
            .session_turn_index = turn_index,
            .room_history_count = session.turns.items.len,
        };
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

fn makeRequest(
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

test "runtime one room dialogue turn succeeds" {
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

    var runtime = try Runtime.init(testing.allocator, spec);
    defer runtime.deinit();

    var request = try makeRequest(testing.allocator, "agent-a", "!room:a", "hello there");
    defer request.deinit(testing.allocator);

    var result = try runtime.executeConversationTurn(request);
    defer result.deinit();

    try testing.expectEqual(@as(usize, 1), result.session_turn_index);
    try testing.expectEqual(@as(usize, 1), result.room_history_count);
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "hello there"));
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "previous_prompt=none"));
}

test "runtime preserves continuity across turns in the same room" {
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

    var runtime = try Runtime.init(testing.allocator, spec);
    defer runtime.deinit();

    var first_request = try makeRequest(testing.allocator, "agent-a", "!room:a", "first prompt");
    defer first_request.deinit(testing.allocator);
    var second_request = try makeRequest(testing.allocator, "agent-a", "!room:a", "second prompt");
    defer second_request.deinit(testing.allocator);

    var first_result = try runtime.executeConversationTurn(first_request);
    defer first_result.deinit();
    var second_result = try runtime.executeConversationTurn(second_request);
    defer second_result.deinit();

    try testing.expectEqual(@as(usize, 1), first_result.session_turn_index);
    try testing.expectEqual(@as(usize, 2), second_result.session_turn_index);
    try testing.expectEqual(@as(usize, 2), second_result.room_history_count);
    try testing.expect(std.mem.containsAtLeast(u8, second_result.assistant_output, 1, "previous_prompt=first prompt"));
}

test "runtime isolates distinct runtime identities" {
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

    var runtime_a = try Runtime.init(testing.allocator, spec_a);
    defer runtime_a.deinit();
    var runtime_b = try Runtime.init(testing.allocator, spec_b);
    defer runtime_b.deinit();

    var request_a = try makeRequest(testing.allocator, "agent-a", "!room:a", "alpha prompt");
    defer request_a.deinit(testing.allocator);
    var request_b = try makeRequest(testing.allocator, "agent-a", "!room:a", "beta prompt");
    defer request_b.deinit(testing.allocator);

    var result_a = try runtime_a.executeConversationTurn(request_a);
    defer result_a.deinit();
    var result_b = try runtime_b.executeConversationTurn(request_b);
    defer result_b.deinit();

    try testing.expect(!std.mem.eql(u8, result_a.runtime_identity, result_b.runtime_identity));
    try testing.expectEqual(@as(usize, 1), result_a.room_history_count);
    try testing.expectEqual(@as(usize, 1), result_b.room_history_count);
    try testing.expect(std.mem.containsAtLeast(u8, result_b.assistant_output, 1, "previous_prompt=none"));
}

test "runtime rejects unsupported execution modes explicitly" {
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

    var runtime = try Runtime.init(testing.allocator, spec);
    defer runtime.deinit();

    var request = execution_request_mod.ExecutionRequest{
        .sender_user_id = try testing.allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try testing.allocator.dupe(u8, "device-a"),
        .agent_id = try testing.allocator.dupe(u8, "agent-a"),
        .mode = .tool_call,
        .room_id = try testing.allocator.dupe(u8, "!room:a"),
        .thread_id = null,
        .payload = .{
            .tool_call = .{
                .call_id = null,
                .tool_name = try testing.allocator.dupe(u8, "shell"),
                .arguments_json = try testing.allocator.dupe(u8, "{\"command\":\"pwd\"}"),
            },
        },
    };
    defer request.deinit(testing.allocator);

    try testing.expectError(error.UnsupportedExecutionMode, runtime.executeConversationTurn(request));
}
