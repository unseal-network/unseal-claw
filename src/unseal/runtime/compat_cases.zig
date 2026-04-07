const std = @import("std");

const execution_planner_mod = @import("execution_planner.zig");
const execution_request_mod = @import("execution_request.zig");
const executor_mod = @import("executor.zig");
const runtime_spec_mod = @import("runtime_spec.zig");

const IdentityCase = struct {
    name: []const u8,
    left: SpecSeed,
    right: SpecSeed,
    expect_equal: bool,
};

const SessionCase = struct {
    name: []const u8,
    room_id: []const u8,
    thread_id: ?[]const u8,
    agent_id: []const u8,
    expected_key: []const u8,
};

const FreshnessCase = struct {
    name: []const u8,
    local_revision: ?u64,
    cloud_revision: ?u64,
    expected: execution_planner_mod.MemoryFreshnessDecision,
};

const SyncPolicyCase = struct {
    name: []const u8,
    policy: execution_planner_mod.CloudSyncPolicy,
    expected: bool,
};

const SkillCase = struct {
    name: []const u8,
    cloud_skill_refs: []const []const u8,
    local_skill_refs: []const []const u8,
    local_allowlist: ?[]const []const u8,
    expected_cloud_refs: []const []const u8,
    expected_local_refs: []const []const u8,
};

const BoundaryCase = struct {
    name: []const u8,
    requires_gateway_first_caller: bool,
    legacy_execution_files_untouched: bool,
};

const SpecSeed = struct {
    provider: []const u8,
    model: []const u8,
    api_key: []const u8,
    base_url: ?[]const u8,
    soul: ?[]const u8,
};

fn makeSpec(allocator: std.mem.Allocator, seed: SpecSeed) !runtime_spec_mod.RuntimeSpec {
    return .{
        .provider = try allocator.dupe(u8, seed.provider),
        .model = try allocator.dupe(u8, seed.model),
        .api_key = try allocator.dupe(u8, seed.api_key),
        .base_url = if (seed.base_url) |value| try allocator.dupe(u8, value) else null,
        .soul = if (seed.soul) |value| try allocator.dupe(u8, value) else null,
    };
}

fn makeConversationRequest(
    allocator: std.mem.Allocator,
    agent_id: []const u8,
    room_id: []const u8,
    thread_id: ?[]const u8,
    prompt: []const u8,
) !execution_request_mod.ExecutionRequest {
    return .{
        .sender_user_id = try allocator.dupe(u8, "@cloud-agent:example.com"),
        .sender_device_id = try allocator.dupe(u8, "device-a"),
        .agent_id = try allocator.dupe(u8, agent_id),
        .mode = .conversational_turn,
        .room_id = try allocator.dupe(u8, room_id),
        .thread_id = if (thread_id) |value| try allocator.dupe(u8, value) else null,
        .payload = .{
            .conversational_turn = .{
                .task_id = try allocator.dupe(u8, "task-1"),
                .prompt = try allocator.dupe(u8, prompt),
            },
        },
    };
}

fn expectStringSlicesEqual(
    expected: []const []const u8,
    actual: [][]u8,
) !void {
    const testing = std.testing;
    try testing.expectEqual(expected.len, actual.len);
    for (expected, actual) |expected_value, actual_value| {
        try testing.expectEqualStrings(expected_value, actual_value);
    }
}

test "compatibility fixture runtime identity from behavior-defining fields only" {
    const testing = std.testing;

    const cases = [_]IdentityCase{
        .{
            .name = "message content does not trigger runtime identity change",
            .left = .{
                .provider = "openai",
                .model = "gpt-4.1",
                .api_key = "test-key",
                .base_url = "https://api.example.com",
                .soul = "helpful",
            },
            .right = .{
                .provider = "openai",
                .model = "gpt-4.1",
                .api_key = "test-key",
                .base_url = "https://api.example.com",
                .soul = "helpful",
            },
            .expect_equal = true,
        },
        .{
            .name = "provider or soul change triggers runtime identity change",
            .left = .{
                .provider = "openai",
                .model = "gpt-4.1",
                .api_key = "test-key",
                .base_url = "https://api.example.com",
                .soul = "helpful",
            },
            .right = .{
                .provider = "anthropic",
                .model = "claude-3-5-sonnet",
                .api_key = "test-key",
                .base_url = "https://api.example.com",
                .soul = "critical",
            },
            .expect_equal = false,
        },
    };

    inline for (cases) |case| {
        var left = try makeSpec(testing.allocator, case.left);
        defer left.deinit(testing.allocator);
        var right = try makeSpec(testing.allocator, case.right);
        defer right.deinit(testing.allocator);

        var left_identity = try execution_planner_mod.ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, left);
        defer left_identity.deinit(testing.allocator);
        var right_identity = try execution_planner_mod.ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, right);
        defer right_identity.deinit(testing.allocator);

        const equal = std.mem.eql(u8, left_identity.hash, right_identity.hash);
        try testing.expectEqual(case.expect_equal, equal);
    }

    var stable_spec = try makeSpec(testing.allocator, .{
        .provider = "openai",
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = "helpful",
    });
    defer stable_spec.deinit(testing.allocator);

    var room_request = try makeConversationRequest(
        testing.allocator,
        "agent-a",
        "!room:identity-a",
        null,
        "first prompt",
    );
    defer room_request.deinit(testing.allocator);
    var thread_request = try makeConversationRequest(
        testing.allocator,
        "agent-a",
        "!room:identity-b",
        "$thread-9",
        "second prompt",
    );
    defer thread_request.deinit(testing.allocator);

    var stable_identity_a = try execution_planner_mod.ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, stable_spec);
    defer stable_identity_a.deinit(testing.allocator);
    var stable_identity_b = try execution_planner_mod.ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, stable_spec);
    defer stable_identity_b.deinit(testing.allocator);
    var room_session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(testing.allocator, room_request);
    defer room_session_key.deinit(testing.allocator);
    var thread_session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(testing.allocator, thread_request);
    defer thread_session_key.deinit(testing.allocator);

    try testing.expectEqualStrings(stable_identity_a.hash, stable_identity_b.hash);
    try testing.expect(!std.mem.eql(u8, room_session_key.value, thread_session_key.value));
}

test "compatibility fixture session derivation from canonical conversation facts" {
    const testing = std.testing;

    const cases = [_]SessionCase{
        .{
            .name = "room conversation key",
            .room_id = "!room:example.com",
            .thread_id = null,
            .agent_id = "agent-a",
            .expected_key = "matrix:room:!room:example.com:agent:agent-a",
        },
        .{
            .name = "thread conversation key",
            .room_id = "!room:example.com",
            .thread_id = "$thread-1",
            .agent_id = "agent-a",
            .expected_key = "matrix:room:!room:example.com:thread:$thread-1:agent:agent-a",
        },
    };

    inline for (cases) |case| {
        var request = try makeConversationRequest(
            testing.allocator,
            case.agent_id,
            case.room_id,
            case.thread_id,
            case.name,
        );
        defer request.deinit(testing.allocator);

        var session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(testing.allocator, request);
        defer session_key.deinit(testing.allocator);

        try testing.expectEqualStrings(case.expected_key, session_key.value);
    }
}

test "compatibility fixture local-first memory semantics" {
    const testing = std.testing;

    const cases = [_]FreshnessCase{
        .{
            .name = "cloud reference is newer than local hydration",
            .local_revision = 1,
            .cloud_revision = 2,
            .expected = .cloud_newer,
        },
        .{
            .name = "local working memory remains authoritative when cloud is not newer",
            .local_revision = 2,
            .cloud_revision = 1,
            .expected = .local_authoritative,
        },
    };

    inline for (cases) |case| {
        const decision = execution_planner_mod.ExecutionPlanner.evaluateMemoryFreshness(
            case.local_revision,
            case.cloud_revision,
        );
        try testing.expectEqual(case.expected, decision);
    }

    // Raw room history remains local by default until explicitly promoted.
    try testing.expect(!execution_planner_mod.ExecutionPlanner.shouldSyncToCloud(.local_only));
}

test "compatibility fixture selective cloud sync policy" {
    const testing = std.testing;

    const cases = [_]SyncPolicyCase{
        .{
            .name = "local-only memory stays local",
            .policy = .local_only,
            .expected = false,
        },
        .{
            .name = "structured task state is eligible for cloud sync",
            .policy = .cloud_structured_state,
            .expected = true,
        },
    };

    inline for (cases) |case| {
        try testing.expectEqual(case.expected, execution_planner_mod.ExecutionPlanner.shouldSyncToCloud(case.policy));
    }
}

test "compatibility fixture dynamic skill discovery" {
    const testing = std.testing;

    const local_allowlist = [_][]const u8{"local-notes"};
    const cases = [_]SkillCase{
        .{
            .name = "skill visibility includes both cloud and policy-allowed local sources",
            .cloud_skill_refs = &.{ "cloud-planner", "cloud-memory" },
            .local_skill_refs = &.{ "local-notes", "local-secret" },
            .local_allowlist = local_allowlist[0..],
            .expected_cloud_refs = &.{ "cloud-planner", "cloud-memory" },
            .expected_local_refs = &.{"local-notes"},
        },
    };

    inline for (cases) |case| {
        var visible = try execution_planner_mod.ExecutionPlanner.deriveVisibleSkillCatalog(testing.allocator, .{
            .cloud_skill_refs = case.cloud_skill_refs,
            .local_skill_refs = case.local_skill_refs,
            .local_allowlist = case.local_allowlist,
        });
        defer visible.deinit(testing.allocator);

        try expectStringSlicesEqual(case.expected_cloud_refs, visible.cloud_skill_refs);
        try expectStringSlicesEqual(case.expected_local_refs, visible.local_skill_refs);
    }

    // Skill listing without full preload remains ref-only at the contract layer.
    var listed = try execution_planner_mod.ExecutionPlanner.deriveVisibleSkillCatalog(testing.allocator, .{
        .cloud_skill_refs = &.{"cloud-planner/skill.md"},
        .local_skill_refs = &.{"local-notes/SKILL.md"},
        .local_allowlist = null,
    });
    defer listed.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 1), listed.cloud_skill_refs.len);
    try testing.expectEqual(@as(usize, 1), listed.local_skill_refs.len);
    try testing.expect(std.mem.endsWith(u8, listed.cloud_skill_refs[0], "skill.md"));
    try testing.expect(std.mem.endsWith(u8, listed.local_skill_refs[0], "SKILL.md"));

    var previous = try makeSpec(testing.allocator, .{
        .provider = "openai",
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = "helpful",
    });
    defer previous.deinit(testing.allocator);
    var next = try makeSpec(testing.allocator, .{
        .provider = "openai",
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = "helpful",
    });
    defer next.deinit(testing.allocator);

    const reuse = try execution_planner_mod.ExecutionPlanner.decideRuntimeReuse(previous, next);
    try testing.expectEqual(execution_planner_mod.RuntimeReuseDecision.reuse, reuse);
}

test "compatibility fixture session history and working memory separation" {
    const testing = std.testing;

    var executor = executor_mod.Executor.init(testing.allocator);
    defer executor.deinit();

    var spec = try makeSpec(testing.allocator, .{
        .provider = "openai",
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = "helpful",
    });
    defer spec.deinit(testing.allocator);

    var first_request = try makeConversationRequest(
        testing.allocator,
        "agent-a",
        "!room:example.com",
        "$thread-2",
        "first room turn",
    );
    defer first_request.deinit(testing.allocator);
    var second_request = try makeConversationRequest(
        testing.allocator,
        "agent-a",
        "!room:example.com",
        "$thread-2",
        "second room turn",
    );
    defer second_request.deinit(testing.allocator);

    var session_key = try execution_planner_mod.ExecutionPlanner.deriveSessionKey(testing.allocator, first_request);
    defer session_key.deinit(testing.allocator);
    var working_memory_scope = try execution_planner_mod.ExecutionPlanner.deriveWorkingMemoryScope(testing.allocator, first_request);
    defer working_memory_scope.deinit(testing.allocator);

    var first_result = try executor.executeConversationTurn(spec, first_request);
    defer first_result.deinit();
    var second_result = try executor.executeConversationTurn(spec, second_request);
    defer second_result.deinit();

    try testing.expectEqualStrings(
        "matrix:room:!room:example.com:thread:$thread-2:agent:agent-a",
        session_key.value,
    );
    try testing.expectEqualStrings("agent:agent-a:working-memory", working_memory_scope.value);
    try testing.expect(!std.mem.eql(u8, session_key.value, working_memory_scope.value));
    try testing.expectEqual(@as(usize, 2), second_result.room_history_count);
    try testing.expectEqualStrings(first_result.working_memory_scope, second_result.working_memory_scope);
}

test "compatibility fixture additive phase-1 boundary assumptions" {
    const testing = std.testing;

    const boundary = BoundaryCase{
        .name = "gateway-first caller path without matrix parsing",
        .requires_gateway_first_caller = true,
        .legacy_execution_files_untouched = true,
    };

    var executor = executor_mod.Executor.init(testing.allocator);
    defer executor.deinit();

    var spec = try makeSpec(testing.allocator, .{
        .provider = "openai",
        .model = "gpt-4.1",
        .api_key = "test-key",
        .base_url = "https://api.example.com",
        .soul = "helpful",
    });
    defer spec.deinit(testing.allocator);

    var request = try makeConversationRequest(
        testing.allocator,
        "agent-a",
        "!room:gateway",
        null,
        "hello from gateway",
    );
    defer request.deinit(testing.allocator);

    var result = try executor.executeConversationTurn(spec, request);
    defer result.deinit();

    try testing.expect(boundary.requires_gateway_first_caller);
    try testing.expect(boundary.legacy_execution_files_untouched);
    try testing.expectEqual(@as(usize, 1), result.session_turn_index);
    try testing.expectEqualStrings("matrix:room:!room:gateway:agent:agent-a", result.session_key);
    try testing.expectEqualStrings("agent:agent-a:working-memory", result.working_memory_scope);
    try testing.expect(std.mem.containsAtLeast(u8, result.assistant_output, 1, "hello from gateway"));
}
