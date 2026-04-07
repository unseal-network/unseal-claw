const std = @import("std");
const runtime_spec_mod = @import("runtime_spec.zig");
const execution_request_mod = @import("execution_request.zig");

fn isAllowedSkill(allowlist: []const []const u8, skill: []const u8) bool {
    for (allowlist) |allowed| {
        if (std.mem.eql(u8, allowed, skill)) return true;
    }
    return false;
}

fn validateSkillRefs(skills: []const []const u8) !void {
    for (skills) |skill| {
        if (skill.len == 0) return error.InvalidSkillVisibilityInput;
    }
}

fn freeClonedStringListPrefix(allocator: std.mem.Allocator, values: [][]u8, prefix_len: usize) void {
    for (values[0..prefix_len]) |value| allocator.free(value);
    allocator.free(values);
}

fn cloneStringList(allocator: std.mem.Allocator, values: []const []const u8) ![][]u8 {
    var cloned = try allocator.alloc([]u8, values.len);
    var index: usize = 0;
    errdefer freeClonedStringListPrefix(allocator, cloned, index);

    for (values) |value| {
        cloned[index] = try allocator.dupe(u8, value);
        index += 1;
    }

    return cloned;
}

fn freeStringList(allocator: std.mem.Allocator, values: [][]u8) void {
    for (values) |value| allocator.free(value);
    allocator.free(values);
}

pub const RuntimeIdentity = struct {
    hash: []u8,

    pub fn deinit(self: *RuntimeIdentity, allocator: std.mem.Allocator) void {
        allocator.free(self.hash);
        self.* = .{ .hash = &.{} };
    }
};

pub const SessionKey = struct {
    value: []u8,

    pub fn deinit(self: *SessionKey, allocator: std.mem.Allocator) void {
        allocator.free(self.value);
        self.* = .{ .value = &.{} };
    }
};

pub const WorkingMemoryScope = struct {
    value: []u8,

    pub fn deinit(self: *WorkingMemoryScope, allocator: std.mem.Allocator) void {
        allocator.free(self.value);
        self.* = .{ .value = &.{} };
    }
};

pub const RuntimeReuseDecision = enum {
    reuse,
    reload,
};

pub const MemoryFreshnessDecision = enum {
    local_authoritative,
    cloud_newer,
};

pub const CloudSyncPolicy = enum {
    local_only,
    cloud_summary_only,
    cloud_structured_state,
    cloud_full,
};

pub const SkillVisibilityInput = struct {
    cloud_skill_refs: []const []const u8,
    local_skill_refs: []const []const u8,
    local_allowlist: ?[]const []const u8 = null,
};

pub const VisibleSkillCatalog = struct {
    cloud_skill_refs: [][]u8,
    local_skill_refs: [][]u8,

    pub fn deinit(self: *VisibleSkillCatalog, allocator: std.mem.Allocator) void {
        freeStringList(allocator, self.cloud_skill_refs);
        freeStringList(allocator, self.local_skill_refs);
        self.* = .{
            .cloud_skill_refs = &.{},
            .local_skill_refs = &.{},
        };
    }
};

pub const ExecutionPlanner = struct {
    pub fn deriveRuntimeIdentity(
        allocator: std.mem.Allocator,
        runtime_spec: runtime_spec_mod.RuntimeSpec,
    ) !RuntimeIdentity {
        try runtime_spec.validate();
        return .{
            .hash = try runtime_spec.computeIdentityHash(allocator),
        };
    }

    pub fn decideRuntimeReuse(
        previous: runtime_spec_mod.RuntimeSpec,
        next: runtime_spec_mod.RuntimeSpec,
    ) !RuntimeReuseDecision {
        try previous.validate();
        try next.validate();
        return if (previous.eql(next)) .reuse else .reload;
    }

    pub fn deriveSessionKey(
        allocator: std.mem.Allocator,
        request: execution_request_mod.ExecutionRequest,
    ) !SessionKey {
        const room_id = request.room_id orelse return error.UnsupportedSessionShape;
        if (room_id.len == 0) return error.MissingRoomId;
        if (request.agent_id.len == 0) return error.MissingAgentId;

        if (request.thread_id) |thread_id| {
            if (thread_id.len == 0) return error.MissingThreadId;
            return .{
                .value = try std.fmt.allocPrint(
                    allocator,
                    "matrix:room:{s}:thread:{s}:agent:{s}",
                    .{ room_id, thread_id, request.agent_id },
                ),
            };
        }

        return .{
            .value = try std.fmt.allocPrint(
                allocator,
                "matrix:room:{s}:agent:{s}",
                .{ room_id, request.agent_id },
            ),
        };
    }

    pub fn deriveWorkingMemoryScope(
        allocator: std.mem.Allocator,
        request: execution_request_mod.ExecutionRequest,
    ) !WorkingMemoryScope {
        if (request.agent_id.len == 0) return error.MissingAgentId;
        return .{
            .value = try std.fmt.allocPrint(
                allocator,
                "agent:{s}:working-memory",
                .{request.agent_id},
            ),
        };
    }

    pub fn evaluateMemoryFreshness(
        local_revision: ?u64,
        cloud_revision: ?u64,
    ) MemoryFreshnessDecision {
        if (cloud_revision == null) return .local_authoritative;
        if (local_revision == null) return .cloud_newer;
        if (cloud_revision.? > local_revision.?) return .cloud_newer;
        return .local_authoritative;
    }

    pub fn shouldSyncToCloud(policy: CloudSyncPolicy) bool {
        return switch (policy) {
            .local_only => false,
            .cloud_summary_only, .cloud_structured_state, .cloud_full => true,
        };
    }

    pub fn deriveVisibleSkillCatalog(
        allocator: std.mem.Allocator,
        input: SkillVisibilityInput,
    ) !VisibleSkillCatalog {
        try validateSkillRefs(input.cloud_skill_refs);
        try validateSkillRefs(input.local_skill_refs);
        if (input.local_allowlist) |allowlist| try validateSkillRefs(allowlist);

        const cloud_skill_refs = try cloneStringList(allocator, input.cloud_skill_refs);
        errdefer freeStringList(allocator, cloud_skill_refs);

        const local_visible_refs = blk: {
            if (input.local_allowlist) |allowlist| {
                var count: usize = 0;
                for (input.local_skill_refs) |skill| {
                    if (isAllowedSkill(allowlist, skill)) count += 1;
                }
                var refs = try allocator.alloc([]const u8, count);
                errdefer allocator.free(refs);

                var index: usize = 0;
                for (input.local_skill_refs) |skill| {
                    if (!isAllowedSkill(allowlist, skill)) continue;
                    refs[index] = skill;
                    index += 1;
                }
                break :blk refs;
            }
            break :blk try allocator.dupe([]const u8, input.local_skill_refs);
        };
        defer allocator.free(local_visible_refs);

        const local_skill_refs = try cloneStringList(allocator, local_visible_refs);
        errdefer freeStringList(allocator, local_skill_refs);

        return .{
            .cloud_skill_refs = cloud_skill_refs,
            .local_skill_refs = local_skill_refs,
        };
    }
};

// RuntimeSpec is behavior-only. Agent isolation belongs to ExecutionRequest and derived planner keys.
fn makeSpec(
    allocator: std.mem.Allocator,
    provider: []const u8,
    model: []const u8,
    api_key: []const u8,
    base_url: ?[]const u8,
    soul: ?[]const u8,
) !runtime_spec_mod.RuntimeSpec {
    return .{
        .provider = try allocator.dupe(u8, provider),
        .model = try allocator.dupe(u8, model),
        .api_key = try allocator.dupe(u8, api_key),
        .base_url = if (base_url) |value| try allocator.dupe(u8, value) else null,
        .soul = if (soul) |value| try allocator.dupe(u8, value) else null,
    };
}

fn makeRequest(
    allocator: std.mem.Allocator,
    agent_id: []const u8,
    room_id: ?[]const u8,
    thread_id: ?[]const u8,
    prompt: []const u8,
) !execution_request_mod.ExecutionRequest {
    return .{
        .sender_user_id = try allocator.dupe(u8, "@alice:example.com"),
        .sender_device_id = try allocator.dupe(u8, "device-a"),
        .agent_id = try allocator.dupe(u8, agent_id),
        .mode = .conversational_turn,
        .room_id = if (room_id) |value| try allocator.dupe(u8, value) else null,
        .thread_id = if (thread_id) |value| try allocator.dupe(u8, value) else null,
        .payload = .{
            .conversational_turn = .{
                .task_id = try allocator.dupe(u8, "task-1"),
                .prompt = try allocator.dupe(u8, prompt),
            },
        },
    };
}

test "ExecutionPlanner derives room session key from canonical room facts" {
    const testing = std.testing;

    var request = try makeRequest(testing.allocator, "agent-a", "!room:test", null, "hello room");
    defer request.deinit(testing.allocator);
    try request.validate();

    var session_key = try ExecutionPlanner.deriveSessionKey(testing.allocator, request);
    defer session_key.deinit(testing.allocator);
    try testing.expectEqualStrings("matrix:room:!room:test:agent:agent-a", session_key.value);
}

test "ExecutionPlanner derives thread session key from canonical room facts" {
    const testing = std.testing;

    var request = try makeRequest(testing.allocator, "agent-a", "!room:test", "$thread", "hello thread");
    defer request.deinit(testing.allocator);
    try request.validate();

    var session_key = try ExecutionPlanner.deriveSessionKey(testing.allocator, request);
    defer session_key.deinit(testing.allocator);
    try testing.expectEqualStrings("matrix:room:!room:test:thread:$thread:agent:agent-a", session_key.value);
}

test "ExecutionPlanner defers session derivation when no room is available" {
    const testing = std.testing;

    var request = try makeRequest(testing.allocator, "agent-a", null, null, "hello room");
    defer request.deinit(testing.allocator);
    try request.validate();

    try testing.expectError(
        error.UnsupportedSessionShape,
        ExecutionPlanner.deriveSessionKey(testing.allocator, request),
    );
}

test "ExecutionPlanner derives agent-scoped working memory scope" {
    const testing = std.testing;

    var request = try makeRequest(testing.allocator, "agent-a", "!room:test", null, "remember this");
    defer request.deinit(testing.allocator);
    try request.validate();

    var scope = try ExecutionPlanner.deriveWorkingMemoryScope(testing.allocator, request);
    defer scope.deinit(testing.allocator);
    try testing.expectEqualStrings("agent:agent-a:working-memory", scope.value);
}

test "ExecutionPlanner rejects invalid runtime specs before identity or reuse decisions" {
    const testing = std.testing;

    var invalid_spec = runtime_spec_mod.RuntimeSpec{
        .provider = &.{},
        .model = try testing.allocator.dupe(u8, "gpt-4.1"),
        .api_key = try testing.allocator.dupe(u8, "test-key"),
        .base_url = null,
        .soul = null,
    };
    defer invalid_spec.deinit(testing.allocator);

    try testing.expectError(error.InvalidRuntimeSpec, ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, invalid_spec));
    try testing.expectError(error.InvalidRuntimeSpec, ExecutionPlanner.decideRuntimeReuse(invalid_spec, invalid_spec));
}

test "ExecutionPlanner reuses runtime when only message and room change" {
    const testing = std.testing;

    var spec_a = try makeSpec(testing.allocator, "openai", "gpt-4.1", "test-key", "https://api.example.com", "helpful");
    defer spec_a.deinit(testing.allocator);
    var spec_b = try makeSpec(testing.allocator, "openai", "gpt-4.1", "test-key", "https://api.example.com", "helpful");
    defer spec_b.deinit(testing.allocator);

    var request_a = try makeRequest(testing.allocator, "agent-a", "!room:a", null, "first turn");
    defer request_a.deinit(testing.allocator);
    var request_b = try makeRequest(testing.allocator, "agent-a", "!room:b", null, "different turn");
    defer request_b.deinit(testing.allocator);
    try request_a.validate();
    try request_b.validate();

    var identity_a = try ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, spec_a);
    defer identity_a.deinit(testing.allocator);
    var identity_b = try ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, spec_b);
    defer identity_b.deinit(testing.allocator);

    try testing.expectEqualStrings(identity_a.hash, identity_b.hash);
    try testing.expectEqual(RuntimeReuseDecision.reuse, try ExecutionPlanner.decideRuntimeReuse(spec_a, spec_b));

    var session_a = try ExecutionPlanner.deriveSessionKey(testing.allocator, request_a);
    defer session_a.deinit(testing.allocator);
    var session_b = try ExecutionPlanner.deriveSessionKey(testing.allocator, request_b);
    defer session_b.deinit(testing.allocator);
    try testing.expect(!std.mem.eql(u8, session_a.value, session_b.value));
}

test "ExecutionPlanner reloads when behavior-defining runtime fields change" {
    const testing = std.testing;

    var spec_a = try makeSpec(testing.allocator, "openai", "gpt-4.1", "test-key", "https://api.example.com", "helpful");
    defer spec_a.deinit(testing.allocator);
    var spec_b = try makeSpec(testing.allocator, "anthropic", "claude-opus-4-5", "test-key", "https://api.example.com", "helpful");
    defer spec_b.deinit(testing.allocator);

    var identity_a = try ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, spec_a);
    defer identity_a.deinit(testing.allocator);
    var identity_b = try ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, spec_b);
    defer identity_b.deinit(testing.allocator);

    try testing.expect(!std.mem.eql(u8, identity_a.hash, identity_b.hash));
    try testing.expectEqual(RuntimeReuseDecision.reload, try ExecutionPlanner.decideRuntimeReuse(spec_a, spec_b));
}

test "ExecutionPlanner evaluates memory freshness matrix" {
    const testing = std.testing;

    const cases = [_]struct {
        local_revision: ?u64,
        cloud_revision: ?u64,
        expected: MemoryFreshnessDecision,
    }{
        .{ .local_revision = null, .cloud_revision = null, .expected = .local_authoritative },
        .{ .local_revision = null, .cloud_revision = 10, .expected = .cloud_newer },
        .{ .local_revision = 10, .cloud_revision = null, .expected = .local_authoritative },
        .{ .local_revision = 10, .cloud_revision = 11, .expected = .cloud_newer },
        .{ .local_revision = 10, .cloud_revision = 10, .expected = .local_authoritative },
        .{ .local_revision = 11, .cloud_revision = 10, .expected = .local_authoritative },
    };

    for (cases) |case| {
        try testing.expectEqual(case.expected, ExecutionPlanner.evaluateMemoryFreshness(case.local_revision, case.cloud_revision));
    }
}

test "ExecutionPlanner sync policy local_only versus structured_state" {
    const testing = std.testing;

    try testing.expect(!ExecutionPlanner.shouldSyncToCloud(.local_only));
    try testing.expect(ExecutionPlanner.shouldSyncToCloud(.cloud_summary_only));
    try testing.expect(ExecutionPlanner.shouldSyncToCloud(.cloud_structured_state));
    try testing.expect(ExecutionPlanner.shouldSyncToCloud(.cloud_full));
}

test "ExecutionPlanner derives visible skill catalog without affecting runtime identity" {
    const testing = std.testing;

    var spec_a = try makeSpec(testing.allocator, "openai", "gpt-4.1", "test-key", "https://api.example.com", "helpful");
    defer spec_a.deinit(testing.allocator);
    var spec_b = try makeSpec(testing.allocator, "openai", "gpt-4.1", "test-key", "https://api.example.com", "helpful");
    defer spec_b.deinit(testing.allocator);

    var identity_a = try ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, spec_a);
    defer identity_a.deinit(testing.allocator);
    var identity_b = try ExecutionPlanner.deriveRuntimeIdentity(testing.allocator, spec_b);
    defer identity_b.deinit(testing.allocator);

    var catalog_a = try ExecutionPlanner.deriveVisibleSkillCatalog(testing.allocator, .{
        .cloud_skill_refs = &.{ "cloud-a", "cloud-b" },
        .local_skill_refs = &.{ "local-a", "local-b" },
        .local_allowlist = &.{"local-b"},
    });
    defer catalog_a.deinit(testing.allocator);

    var catalog_b = try ExecutionPlanner.deriveVisibleSkillCatalog(testing.allocator, .{
        .cloud_skill_refs = &.{ "cloud-a", "cloud-c" },
        .local_skill_refs = &.{"local-c"},
        .local_allowlist = null,
    });
    defer catalog_b.deinit(testing.allocator);

    try testing.expectEqualStrings(identity_a.hash, identity_b.hash);
    try testing.expectEqual(RuntimeReuseDecision.reuse, try ExecutionPlanner.decideRuntimeReuse(spec_a, spec_b));

    try testing.expectEqual(@as(usize, 2), catalog_a.cloud_skill_refs.len);
    try testing.expectEqual(@as(usize, 1), catalog_a.local_skill_refs.len);
    try testing.expectEqualStrings("cloud-a", catalog_a.cloud_skill_refs[0]);
    try testing.expectEqualStrings("cloud-b", catalog_a.cloud_skill_refs[1]);
    try testing.expectEqualStrings("local-b", catalog_a.local_skill_refs[0]);

    try testing.expectEqual(@as(usize, 2), catalog_b.cloud_skill_refs.len);
    try testing.expectEqual(@as(usize, 1), catalog_b.local_skill_refs.len);
    try testing.expectEqualStrings("cloud-a", catalog_b.cloud_skill_refs[0]);
    try testing.expectEqualStrings("cloud-c", catalog_b.cloud_skill_refs[1]);
    try testing.expectEqualStrings("local-c", catalog_b.local_skill_refs[0]);
}

test "ExecutionPlanner rejects invalid skill visibility inputs" {
    const testing = std.testing;

    try testing.expectError(error.InvalidSkillVisibilityInput, ExecutionPlanner.deriveVisibleSkillCatalog(testing.allocator, .{
        .cloud_skill_refs = &.{"cloud-a"},
        .local_skill_refs = &.{ "local-a", "" },
        .local_allowlist = null,
    }));
}

fn visibleSkillCatalogFailureImpl(allocator: std.mem.Allocator) !void {
    const testing = std.testing;

    var catalog = try ExecutionPlanner.deriveVisibleSkillCatalog(allocator, .{
        .cloud_skill_refs = &.{ "cloud-a", "cloud-b", "cloud-c" },
        .local_skill_refs = &.{ "local-a", "local-b", "local-c" },
        .local_allowlist = &.{ "local-b", "local-c" },
    });
    defer catalog.deinit(allocator);

    try testing.expectEqual(@as(usize, 3), catalog.cloud_skill_refs.len);
    try testing.expectEqual(@as(usize, 2), catalog.local_skill_refs.len);
}

test "ExecutionPlanner releases visible skill catalog allocations on failure" {
    const testing = std.testing;
    try testing.checkAllAllocationFailures(testing.allocator, visibleSkillCatalogFailureImpl, .{});
}

test "ExecutionPlanner derives planner-owned keys from canonical request facts only" {
    comptime {
        if (@hasField(execution_request_mod.ExecutionRequest, "session_key")) {
            @compileError("ExecutionRequest must not expose session_key");
        }
        if (@hasField(execution_request_mod.ExecutionRequest, "working_memory_scope")) {
            @compileError("ExecutionRequest must not expose working_memory_scope");
        }
    }

    const testing = std.testing;

    var request = try makeRequest(testing.allocator, "agent-a", "!room:test", "$thread", "planner-owned");
    defer request.deinit(testing.allocator);
    try request.validate();

    var session_key = try ExecutionPlanner.deriveSessionKey(testing.allocator, request);
    defer session_key.deinit(testing.allocator);
    try testing.expectEqualStrings("matrix:room:!room:test:thread:$thread:agent:agent-a", session_key.value);

    var scope = try ExecutionPlanner.deriveWorkingMemoryScope(testing.allocator, request);
    defer scope.deinit(testing.allocator);
    try testing.expectEqualStrings("agent:agent-a:working-memory", scope.value);
}
